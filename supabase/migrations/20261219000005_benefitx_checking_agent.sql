-- BenefitX checking agent
-- ---------------------------------------------------------------------------
-- A scheduled job (it lives with the BenefitX website) re-checks every approved
-- or live listing. This file is the RewardHub side: what the agent may read,
-- what it may write, and a history of every check.
--
-- The agent has its own private key, separate from the website's, because it
-- can do something the website cannot: stamp a listing "verified by agent".
-- Only the key's SHA-256 is stored (benefitx_settings.agent_key_sha256), and
-- it is set per environment outside this file.
--
-- What the agent can change, and nothing else:
--   * pass  -> verified_on = today, verified_by = 'agent'
--   * hard database facts fail (offer inactive, expired, no codes left, nothing
--     to redeem) -> a live listing is paused, with the reason
--   * anything it only suspects (page unreachable, terms look inconsistent,
--     public offer looks better) -> a flag for the team. Never an automatic pause.
-- The hard facts are re-read here, inside the database; the caller's word for
-- them is not trusted.
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.benefitx_agent_state (
  listing_id  uuid PRIMARY KEY REFERENCES public.benefitx_listings(id) ON DELETE CASCADE,
  outcome     text CHECK (outcome IN ('passed','flagged','unreachable','partial')),
  note        text CHECK (note IS NULL OR length(note) <= 600),
  checked_at  timestamptz,
  picked_at   timestamptz
);

CREATE TABLE IF NOT EXISTS public.benefitx_agent_checks (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  listing_id  uuid NOT NULL REFERENCES public.benefitx_listings(id) ON DELETE CASCADE,
  ran_at      timestamptz NOT NULL DEFAULT now(),
  outcome     text NOT NULL CHECK (outcome IN ('passed','flagged','unreachable','partial')),
  note        text CHECK (note IS NULL OR length(note) <= 600),
  findings    jsonb NOT NULL DEFAULT '{}'::jsonb,
  model       text,
  action      text CHECK (action IN ('stamped','paused'))
);
CREATE INDEX IF NOT EXISTS idx_benefitx_agent_checks_listing ON public.benefitx_agent_checks (listing_id, ran_at DESC);

ALTER TABLE public.benefitx_agent_state  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_agent_checks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_agent_state, public.benefitx_agent_checks FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.benefitx_agent_state, public.benefitx_agent_checks TO authenticated;

DROP POLICY IF EXISTS benefitx_agent_state_admin_read ON public.benefitx_agent_state;
CREATE POLICY benefitx_agent_state_admin_read ON public.benefitx_agent_state
  FOR SELECT TO authenticated USING (public.is_admin());
DROP POLICY IF EXISTS benefitx_agent_checks_admin_read ON public.benefitx_agent_checks;
CREATE POLICY benefitx_agent_checks_admin_read ON public.benefitx_agent_checks
  FOR SELECT TO authenticated USING (public.is_admin());

CREATE OR REPLACE FUNCTION public.benefitx_agent_key_ok(p_key text)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT coalesce(
    length(p_key) >= 32
    AND EXISTS (
      SELECT 1 FROM public.benefitx_settings s
      WHERE s.name = 'agent_key_sha256'
        AND s.value = encode(sha256(convert_to(p_key, 'UTF8')), 'hex')
    ),
    false);
$$;

-- The hard facts about a listing's offer, read fresh. NULL problem = all good.
CREATE OR REPLACE FUNCTION public.benefitx_listing_problem(p_listing uuid)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r public.rewards%ROWTYPE;
BEGIN
  SELECT rw.* INTO r FROM public.benefitx_listings l JOIN public.rewards rw ON rw.id = l.offer_id WHERE l.id = p_listing;
  IF NOT FOUND THEN RETURN 'The offer no longer exists in RewardHub.'; END IF;
  IF r.status IS DISTINCT FROM 'active'::public.reward_status THEN RETURN 'The offer is no longer active in RewardHub.'; END IF;
  IF r.valid_until IS NOT NULL AND r.valid_until <= now() THEN RETURN 'The offer has expired.'; END IF;
  IF r.coupon_type = 'unique'::public.coupon_type THEN
    IF NOT EXISTS (SELECT 1 FROM public.offer_codes oc WHERE oc.offer_id = r.id AND oc.status = 'available'
                   AND (oc.expires_at IS NULL OR oc.expires_at > now())) THEN
      RETURN 'No unused codes are left.';
    END IF;
  ELSIF coalesce(btrim(r.generic_coupon_code), '') = '' AND coalesce(btrim(r.redemption_link), '') = '' THEN
    RETURN 'The offer has no code and no redemption link.';
  END IF;
  RETURN NULL;
END;
$$;

-- Hand the agent the next listings to check: never checked first, then the
-- oldest check. A picked listing is not handed out again for 30 minutes, so
-- two overlapping runs do not check the same one. Coupon codes are never sent.
CREATE OR REPLACE FUNCTION public.benefitx_agent_queue(p_key text, p_limit integer DEFAULT 1, p_recheck_hours integer DEFAULT 20)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  result jsonb;
BEGIN
  IF NOT public.benefitx_agent_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;

  WITH due AS (
    SELECT l.id
    FROM public.benefitx_listings l
    LEFT JOIN public.benefitx_agent_state s ON s.listing_id = l.id
    WHERE l.status IN ('approved', 'live')
      AND (s.checked_at IS NULL OR s.checked_at < now() - make_interval(hours => greatest(1, least(coalesce(p_recheck_hours, 20), 720))))
      AND (s.picked_at IS NULL OR s.picked_at < now() - interval '30 minutes')
    ORDER BY s.checked_at ASC NULLS FIRST, l.created_at ASC
    LIMIT greatest(1, least(coalesce(p_limit, 1), 10))
    FOR UPDATE OF l SKIP LOCKED
  ), picked AS (
    INSERT INTO public.benefitx_agent_state (listing_id, picked_at)
    SELECT id, now() FROM due
    ON CONFLICT (listing_id) DO UPDATE SET picked_at = now()
    RETURNING listing_id
  )
  SELECT coalesce(jsonb_agg(jsonb_build_object(
           'id', l.id,
           'status', l.status,
           'title', r.title,
           'brand_name', coalesce(p.name, c.name),
           'brand_website', p.website_url,
           'reward_type', r.reward_type,
           'discount_value', r.discount_value,
           'max_discount_value', r.max_discount_value,
           'min_purchase_amount', r.min_purchase_amount,
           'description', public.benefitx_redact(r.description, r.generic_coupon_code),
           'terms', public.benefitx_redact(r.terms_conditions, r.generic_coupon_code),
           'expires_on', (r.valid_until AT TIME ZONE 'Asia/Kolkata')::date,
           'public_comparison', l.public_comparison,
           'page_url', nullif(btrim(r.redemption_link), ''),
           'one_time_codes', r.coupon_type = 'unique'::public.coupon_type,
           'problem', public.benefitx_listing_problem(l.id))), '[]'::jsonb)
  INTO result
  FROM picked k
  JOIN public.benefitx_listings l ON l.id = k.listing_id
  JOIN public.rewards r ON r.id = l.offer_id
  LEFT JOIN public.partners p ON p.id = r.partner_id
  LEFT JOIN public.clients c ON c.id = r.owner_client_id;
  RETURN result;
END;
$$;

-- Record one check and act on it.
CREATE OR REPLACE FUNCTION public.benefitx_agent_report(
  p_key text, p_listing uuid, p_outcome text, p_note text DEFAULT NULL,
  p_findings jsonb DEFAULT '{}'::jsonb, p_model text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_listing public.benefitx_listings%ROWTYPE;
  v_problem text;
  v_outcome text := p_outcome;
  v_note    text := left(nullif(btrim(coalesce(p_note, '')), ''), 600);
  v_action  text;
BEGIN
  IF NOT public.benefitx_agent_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_outcome IS NULL OR p_outcome NOT IN ('passed','flagged','unreachable','partial') THEN
    RAISE EXCEPTION 'Unknown outcome' USING ERRCODE = 'check_violation';
  END IF;
  IF pg_column_size(coalesce(p_findings, '{}'::jsonb)) > 20000 THEN
    RAISE EXCEPTION 'Findings are too large' USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO v_listing FROM public.benefitx_listings WHERE id = p_listing FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('status', 'not_found'); END IF;
  IF v_listing.status NOT IN ('approved', 'live') THEN
    RETURN jsonb_build_object('status', 'skipped');
  END IF;

  -- Hard facts are read here, not taken from the caller.
  v_problem := public.benefitx_listing_problem(p_listing);
  IF v_problem IS NOT NULL THEN
    v_outcome := 'flagged';
    v_note := v_problem;
    IF v_listing.status = 'live' THEN
      UPDATE public.benefitx_listings
      SET status = 'paused', review_note = left('Paused by the checking agent: ' || v_problem, 500)
      WHERE id = p_listing;
      v_action := 'paused';
    END IF;
  ELSIF v_outcome = 'passed' THEN
    UPDATE public.benefitx_listings SET verified_on = current_date, verified_by = 'agent' WHERE id = p_listing;
    v_action := 'stamped';
  END IF;

  INSERT INTO public.benefitx_agent_state (listing_id, outcome, note, checked_at, picked_at)
  VALUES (p_listing, v_outcome, v_note, now(), NULL)
  ON CONFLICT (listing_id) DO UPDATE SET outcome = EXCLUDED.outcome, note = EXCLUDED.note, checked_at = now(), picked_at = NULL;

  INSERT INTO public.benefitx_agent_checks (listing_id, outcome, note, findings, model, action)
  VALUES (p_listing, v_outcome, v_note, coalesce(p_findings, '{}'::jsonb), left(p_model, 60), v_action);
  DELETE FROM public.benefitx_agent_checks WHERE ran_at < now() - interval '180 days';

  RETURN jsonb_build_object('status', 'recorded', 'outcome', v_outcome, 'action', v_action);
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_agent_key_ok(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_listing_problem(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_agent_queue(text, integer, integer) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_agent_report(text, uuid, text, text, jsonb, text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_agent_queue(text, integer, integer) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_agent_report(text, uuid, text, text, jsonb, text) TO anon;
