-- BenefitX gift card agent
-- ---------------------------------------------------------------------------
-- The checking agent re-reads every gift card rate about once a day, so the
-- comparison feed stays current without the team re-checking each rate by hand.
--
-- The agent only reports what it read. This database decides what happens:
--   confirmed     the platform page states the same discount  -> stamped as checked today, by the agent
--   updated       a small change to numbers or delivery        -> applied and stamped
--   needs_review  a large change, or any change to the wording of a condition -> held for the team, not published
--   unreadable    the page could not be opened or does not state the discount -> a note; the old date stays
--   partial       the check could not finish (no AI key, out of time)         -> a note; retried
-- A rate that is not stamped still goes out of date after 30 days, so a platform the agent
-- cannot read drops out of the ranking unless a person checks it.
--
-- Text read from a platform's page never reaches the public site on its own: only numbers and a
-- fixed delivery choice can be applied automatically.
-- ---------------------------------------------------------------------------

ALTER TABLE public.benefitx_gc_rates ADD COLUMN IF NOT EXISTS checked_by_agent boolean NOT NULL DEFAULT false;

CREATE TABLE IF NOT EXISTS public.benefitx_gc_agent_state (
  rate_id    uuid PRIMARY KEY REFERENCES public.benefitx_gc_rates(id) ON DELETE CASCADE,
  outcome    text CHECK (outcome IN ('confirmed','updated','needs_review','unreadable','partial')),
  note       text CHECK (note IS NULL OR length(note) <= 600),
  proposal   jsonb,
  checked_at timestamptz,
  picked_at  timestamptz
);

CREATE TABLE IF NOT EXISTS public.benefitx_gc_agent_checks (
  id       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rate_id  uuid NOT NULL REFERENCES public.benefitx_gc_rates(id) ON DELETE CASCADE,
  ran_at   timestamptz NOT NULL DEFAULT now(),
  outcome  text NOT NULL,
  note     text,
  changes  jsonb,
  findings jsonb,
  model    text
);
CREATE INDEX IF NOT EXISTS benefitx_gc_agent_checks_rate_idx ON public.benefitx_gc_agent_checks (rate_id, ran_at DESC);

ALTER TABLE public.benefitx_gc_agent_state  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_gc_agent_checks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_gc_agent_state, public.benefitx_gc_agent_checks FROM PUBLIC, anon, authenticated;
GRANT SELECT, UPDATE ON public.benefitx_gc_agent_state TO authenticated;
GRANT SELECT ON public.benefitx_gc_agent_checks TO authenticated;
DROP POLICY IF EXISTS "Admins manage gift card agent state" ON public.benefitx_gc_agent_state;
CREATE POLICY "Admins manage gift card agent state" ON public.benefitx_gc_agent_state
  FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
DROP POLICY IF EXISTS "Admins read gift card agent checks" ON public.benefitx_gc_agent_checks;
CREATE POLICY "Admins read gift card agent checks" ON public.benefitx_gc_agent_checks
  FOR SELECT TO authenticated USING (public.is_admin());

-- A person stamping or editing a rate makes it "checked by the team" again.
CREATE OR REPLACE FUNCTION public.benefitx_gc_touch()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  NEW.updated_at := now();
  -- Nested on purpose: only the rates table has these columns, and PL/pgSQL evaluates a whole condition at once.
  IF TG_TABLE_NAME = 'benefitx_gc_rates' THEN
    IF TG_OP = 'INSERT' THEN
      NEW.checked_by := auth.uid();
      NEW.checked_by_agent := false;
    ELSIF auth.uid() IS NOT NULL THEN
      IF NEW.checked_on IS DISTINCT FROM OLD.checked_on OR NEW.discount_pct IS DISTINCT FROM OLD.discount_pct
         OR NEW.fee_pct IS DISTINCT FROM OLD.fee_pct OR NEW.delivery IS DISTINCT FROM OLD.delivery THEN
        NEW.checked_by := auth.uid();
        NEW.checked_by_agent := false;
      END IF;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

-- The agent's next rates: active ones not checked in the last p_recheck_hours, oldest first.
CREATE OR REPLACE FUNCTION public.benefitx_agent_gc_queue(p_key text, p_limit integer DEFAULT 1, p_recheck_hours integer DEFAULT 20)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ids uuid[];
BEGIN
  IF NOT public.benefitx_agent_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT array_agg(x.id) INTO v_ids FROM (
    SELECT r.id
    FROM public.benefitx_gc_rates r
    JOIN public.benefitx_gc_platforms p ON p.id = r.platform_id AND p.is_active
    JOIN public.benefitx_gc_brands b ON b.id = r.brand_id AND b.is_active
    LEFT JOIN public.benefitx_gc_agent_state s ON s.rate_id = r.id
    WHERE r.is_active
      AND (s.checked_at IS NULL OR s.checked_at < now() - make_interval(hours => greatest(1, least(coalesce(p_recheck_hours, 20), 720))))
      AND (s.picked_at IS NULL OR s.picked_at < now() - interval '30 minutes')
    ORDER BY s.checked_at NULLS FIRST, r.checked_on, r.id
    LIMIT greatest(1, least(coalesce(p_limit, 1), 20))
    FOR UPDATE OF r SKIP LOCKED
  ) x;
  IF v_ids IS NULL THEN RETURN '[]'::jsonb; END IF;
  INSERT INTO public.benefitx_gc_agent_state (rate_id, picked_at)
  SELECT unnest(v_ids), now()
  ON CONFLICT (rate_id) DO UPDATE SET picked_at = now();
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', r.id, 'brand', b.name, 'platform', p.name, 'platform_site', p.url, 'url', r.url,
      'discount_pct', r.discount_pct, 'fee_pct', r.fee_pct, 'condition', r.condition,
      'min_value', r.min_value, 'max_value', r.max_value, 'delivery', r.delivery, 'validity_months', r.validity_months,
      'checked_on', r.checked_on)), '[]'::jsonb)
    FROM public.benefitx_gc_rates r
    JOIN public.benefitx_gc_platforms p ON p.id = r.platform_id
    JOIN public.benefitx_gc_brands b ON b.id = r.brand_id
    WHERE r.id = ANY (v_ids));
END;
$$;

-- The agent's report for one rate. p_read holds only what the page clearly stated; a missing key means "not stated".
CREATE OR REPLACE FUNCTION public.benefitx_agent_gc_report(
  p_key text, p_rate uuid, p_outcome text, p_note text DEFAULT NULL, p_read jsonb DEFAULT NULL, p_findings jsonb DEFAULT NULL, p_model text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r         public.benefitx_gc_rates%ROWTYPE;
  v_outcome text := p_outcome;
  v_note    text := nullif(left(btrim(coalesce(p_note, '')), 600), '');
  v_new     jsonb := '{}'::jsonb;   -- validated values that differ from what we hold
  v_old     jsonb := '{}'::jsonb;
  v_disc    numeric; v_fee numeric; v_min integer; v_max integer; v_val integer; v_del text; v_cond text;
  v_big     boolean := false;
BEGIN
  IF NOT public.benefitx_agent_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_outcome IS NULL OR p_outcome NOT IN ('read', 'unreadable', 'partial') THEN
    RAISE EXCEPTION 'Unknown outcome' USING ERRCODE = 'check_violation';
  END IF;
  IF p_findings IS NOT NULL AND pg_column_size(p_findings) > 8000 THEN p_findings := jsonb_build_object('dropped', 'too large'); END IF;
  SELECT * INTO r FROM public.benefitx_gc_rates WHERE id = p_rate FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('status', 'gone'); END IF;

  IF p_outcome = 'read' THEN
    IF p_read IS NULL OR jsonb_typeof(p_read) <> 'object' OR jsonb_typeof(p_read->'discount_pct') IS DISTINCT FROM 'number' THEN
      v_outcome := 'partial'; v_note := 'The agent sent a reading without a discount. It will be retried.';
    ELSE
      -- Every value is range-checked here. Anything out of range is ignored rather than trusted.
      v_disc := round((p_read->>'discount_pct')::numeric, 2);
      IF v_disc < 0 OR v_disc > 90 THEN
        v_outcome := 'partial'; v_note := 'The agent read a discount outside 0 to 90%. It will be retried.';
      ELSE
        IF v_disc <> r.discount_pct THEN
          v_new := v_new || jsonb_build_object('discount_pct', v_disc); v_old := v_old || jsonb_build_object('discount_pct', r.discount_pct);
          IF abs(v_disc - r.discount_pct) > 3 THEN v_big := true; END IF;
        END IF;
        IF jsonb_typeof(p_read->'fee_pct') = 'number' THEN
          v_fee := round((p_read->>'fee_pct')::numeric, 2);
          IF v_fee >= 0 AND v_fee <= 20 AND v_fee <> r.fee_pct THEN
            v_new := v_new || jsonb_build_object('fee_pct', v_fee); v_old := v_old || jsonb_build_object('fee_pct', r.fee_pct);
            IF abs(v_fee - r.fee_pct) > 2 THEN v_big := true; END IF;
          END IF;
        END IF;
        IF jsonb_typeof(p_read->'delivery') = 'string' THEN
          v_del := p_read->>'delivery';
          IF v_del IN ('instant','hours','same_day','days_1_2','physical') AND v_del <> r.delivery THEN
            v_new := v_new || jsonb_build_object('delivery', v_del); v_old := v_old || jsonb_build_object('delivery', r.delivery);
          END IF;
        END IF;
        IF jsonb_typeof(p_read->'min_value') = 'number' THEN
          v_min := round((p_read->>'min_value')::numeric)::integer;
          IF v_min > 0 AND v_min <= 1000000 AND v_min IS DISTINCT FROM r.min_value THEN
            v_new := v_new || jsonb_build_object('min_value', v_min); v_old := v_old || jsonb_build_object('min_value', r.min_value);
          END IF;
        END IF;
        IF jsonb_typeof(p_read->'max_value') = 'number' THEN
          v_max := round((p_read->>'max_value')::numeric)::integer;
          IF v_max > 0 AND v_max <= 1000000 AND v_max IS DISTINCT FROM r.max_value THEN
            v_new := v_new || jsonb_build_object('max_value', v_max); v_old := v_old || jsonb_build_object('max_value', r.max_value);
          END IF;
        END IF;
        IF jsonb_typeof(p_read->'validity_months') = 'number' THEN
          v_val := round((p_read->>'validity_months')::numeric)::integer;
          IF v_val BETWEEN 1 AND 120 AND v_val IS DISTINCT FROM r.validity_months THEN
            v_new := v_new || jsonb_build_object('validity_months', v_val); v_old := v_old || jsonb_build_object('validity_months', r.validity_months);
          END IF;
        END IF;
        IF coalesce((v_new->>'min_value')::integer, r.min_value) > coalesce((v_new->>'max_value')::integer, r.max_value) THEN
          v_new := v_new - 'min_value' - 'max_value'; v_old := v_old - 'min_value' - 'max_value';
        END IF;
        -- A condition is free text from someone else's page: it is never published without a person reading it.
        IF p_read ? 'condition' THEN
          v_cond := nullif(left(btrim(coalesce(p_read->>'condition', '')), 160), '');
          IF v_cond IS DISTINCT FROM r.condition AND lower(coalesce(v_cond, '')) <> lower(coalesce(r.condition, '')) THEN
            v_new := v_new || jsonb_build_object('condition', v_cond); v_old := v_old || jsonb_build_object('condition', r.condition);
            v_big := true;
          END IF;
        END IF;

        IF v_new = '{}'::jsonb THEN
          v_outcome := 'confirmed';
          UPDATE public.benefitx_gc_rates SET checked_on = current_date, checked_by = NULL, checked_by_agent = true WHERE id = r.id;
        ELSIF v_big THEN
          v_outcome := 'needs_review';
        ELSE
          v_outcome := 'updated';
          UPDATE public.benefitx_gc_rates SET
            discount_pct = coalesce((v_new->>'discount_pct')::numeric, discount_pct),
            fee_pct = coalesce((v_new->>'fee_pct')::numeric, fee_pct),
            delivery = coalesce(v_new->>'delivery', delivery),
            min_value = coalesce((v_new->>'min_value')::integer, min_value),
            max_value = coalesce((v_new->>'max_value')::integer, max_value),
            validity_months = coalesce((v_new->>'validity_months')::integer, validity_months),
            checked_on = current_date, checked_by = NULL, checked_by_agent = true
          WHERE id = r.id;
        END IF;
      END IF;
    END IF;
  END IF;

  INSERT INTO public.benefitx_gc_agent_state (rate_id, outcome, note, proposal, checked_at, picked_at)
  VALUES (r.id, v_outcome, v_note, CASE WHEN v_outcome = 'needs_review' THEN v_new END, now(), NULL)
  ON CONFLICT (rate_id) DO UPDATE SET outcome = EXCLUDED.outcome, note = EXCLUDED.note, checked_at = now(), picked_at = NULL,
    -- an unanswered proposal is kept if a later run could not read the page
    proposal = CASE WHEN EXCLUDED.outcome IN ('unreadable', 'partial') THEN public.benefitx_gc_agent_state.proposal ELSE EXCLUDED.proposal END;
  INSERT INTO public.benefitx_gc_agent_checks (rate_id, outcome, note, changes, findings, model)
  VALUES (r.id, v_outcome, v_note, CASE WHEN v_new <> '{}'::jsonb THEN jsonb_build_object('from', v_old, 'to', v_new) END, p_findings, left(p_model, 60));
  RETURN jsonb_build_object('status', 'ok', 'outcome', v_outcome, 'changes', CASE WHEN v_new <> '{}'::jsonb THEN v_new END);
END;
$$;

-- The site's feed now also says whether the agent or the team made the last check.
CREATE OR REPLACE FUNCTION public.benefitx_site_gift_cards(p_key text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (
    SELECT coalesce(jsonb_agg(x.j ORDER BY x.name), '[]'::jsonb) FROM (
      SELECT b.name, jsonb_build_object(
        'slug', b.slug, 'name', b.name, 'category', b.category, 'about', b.about, 'where_used', b.where_used,
        'rates', (SELECT jsonb_agg(jsonb_build_object(
                    'id', r.id, 'platform', p.name, 'platform_slug', p.slug,
                    'discount_pct', r.discount_pct, 'fee_pct', r.fee_pct, 'condition', r.condition,
                    'min_value', r.min_value, 'max_value', r.max_value,
                    'delivery', r.delivery, 'delivery_note', r.delivery_note, 'validity_months', r.validity_months,
                    'checked_on', r.checked_on, 'checked_by_agent', r.checked_by_agent, 'stale', r.checked_on < current_date - 30)
                    ORDER BY (r.checked_on < current_date - 30), (r.discount_pct - r.fee_pct) DESC, p.name)
                  FROM public.benefitx_gc_rates r JOIN public.benefitx_gc_platforms p ON p.id = r.platform_id
                  WHERE r.brand_id = b.id AND r.is_active AND p.is_active)) AS j
      FROM public.benefitx_gc_brands b
      WHERE b.is_active AND EXISTS (
        SELECT 1 FROM public.benefitx_gc_rates r JOIN public.benefitx_gc_platforms p ON p.id = r.platform_id
        WHERE r.brand_id = b.id AND r.is_active AND p.is_active)
    ) x);
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_gc_touch() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_agent_gc_queue(text, integer, integer) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_agent_gc_report(text, uuid, text, text, jsonb, jsonb, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_gift_cards(text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_agent_gc_queue(text, integer, integer) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_agent_gc_report(text, uuid, text, text, jsonb, jsonb, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_gift_cards(text) TO anon;
NOTIFY pgrst, 'reload schema';
