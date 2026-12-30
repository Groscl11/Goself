-- BenefitX gift card price history
-- ---------------------------------------------------------------------------
-- benefitx_gc_rates holds only the current rate for each brand and platform.
-- This migration keeps every recorded rate as well, so the site can show how
-- a gift card's price moved, the lowest in 90 days, and whether today is a
-- good time to buy, from recorded data only.
--
-- One row per brand, platform and day (storage stays bounded): the last rate
-- recorded that day wins. A row is written by a trigger on benefitx_gc_rates
-- whenever a rate is added, re-checked or changed, by the checking agent
-- (benefitx_agent_gc_report) or by a person on the admin screen. The current
-- rate is still kept in benefitx_gc_rates; history never changes it.
--
-- Proposals the agent holds for review are not history: they were never
-- published. An admin can leave a wrong row out of the public history
-- (excluded); it is kept, not deleted, and the change is audit-logged.
--
-- RLS on, no grants: the site reads through benefitx_site_gc_history (site key),
-- admins through benefitx_admin_gc_history and benefitx_admin_gc_history_exclude.
-- Additive only: no existing table or function changes.
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.benefitx_gc_rate_history (
  id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  brand_id     uuid NOT NULL REFERENCES public.benefitx_gc_brands(id) ON DELETE CASCADE,
  platform_id  uuid NOT NULL REFERENCES public.benefitx_gc_platforms(id) ON DELETE CASCADE,
  rate_id      uuid REFERENCES public.benefitx_gc_rates(id) ON DELETE SET NULL,
  day          date NOT NULL,
  discount_pct numeric(5,2) NOT NULL CHECK (discount_pct >= 0 AND discount_pct <= 90),
  fee_pct      numeric(5,2) NOT NULL DEFAULT 0 CHECK (fee_pct >= 0 AND fee_pct <= 20),
  net_pct      numeric(6,2) GENERATED ALWAYS AS (discount_pct - fee_pct) STORED,
  condition    text CHECK (condition IS NULL OR length(condition) <= 160),
  checked_on   date NOT NULL,
  checked_at   timestamptz NOT NULL DEFAULT now(),
  source       text NOT NULL CHECK (source IN ('agent', 'team', 'system', 'backfill', 'sample')),
  excluded     boolean NOT NULL DEFAULT false,
  UNIQUE (brand_id, platform_id, day)
);
CREATE INDEX IF NOT EXISTS benefitx_gc_rate_history_brand_day_idx ON public.benefitx_gc_rate_history (brand_id, day DESC);
CREATE INDEX IF NOT EXISTS benefitx_gc_rate_history_day_idx ON public.benefitx_gc_rate_history (day);
CREATE INDEX IF NOT EXISTS benefitx_gc_rate_history_platform_idx ON public.benefitx_gc_rate_history (platform_id);
CREATE INDEX IF NOT EXISTS benefitx_gc_rate_history_rate_idx ON public.benefitx_gc_rate_history (rate_id);

ALTER TABLE public.benefitx_gc_rate_history ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_gc_rate_history FROM PUBLIC, anon, authenticated;
-- No policies on purpose: nobody reads or writes the table directly; only the functions below do.

-- Records the rate as it stands after an insert or a relevant update.
-- The day is the day the rate was checked when that changed (a re-check), otherwise today (an edit).
CREATE OR REPLACE FUNCTION public.benefitx_gc_record_history()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_day date;
BEGIN
  IF NOT NEW.is_active THEN RETURN NULL; END IF;
  IF TG_OP = 'UPDATE' AND NOT (
       NEW.discount_pct IS DISTINCT FROM OLD.discount_pct OR NEW.fee_pct IS DISTINCT FROM OLD.fee_pct
    OR NEW.condition IS DISTINCT FROM OLD.condition OR NEW.checked_on IS DISTINCT FROM OLD.checked_on
    OR NEW.is_active IS DISTINCT FROM OLD.is_active OR NEW.brand_id IS DISTINCT FROM OLD.brand_id
    OR NEW.platform_id IS DISTINCT FROM OLD.platform_id) THEN
    RETURN NULL;
  END IF;
  v_day := CASE WHEN TG_OP = 'INSERT' OR NEW.checked_on IS DISTINCT FROM OLD.checked_on
                THEN least(NEW.checked_on, current_date) ELSE current_date END;
  INSERT INTO public.benefitx_gc_rate_history
    (brand_id, platform_id, rate_id, day, discount_pct, fee_pct, condition, checked_on, checked_at, source)
  VALUES (NEW.brand_id, NEW.platform_id, NEW.id, v_day, NEW.discount_pct, NEW.fee_pct, NEW.condition, NEW.checked_on, now(),
          CASE WHEN auth.uid() IS NOT NULL THEN 'team' WHEN NEW.checked_by_agent THEN 'agent' ELSE 'system' END)
  ON CONFLICT (brand_id, platform_id, day) DO UPDATE SET
    rate_id = EXCLUDED.rate_id, discount_pct = EXCLUDED.discount_pct, fee_pct = EXCLUDED.fee_pct,
    condition = EXCLUDED.condition, checked_on = EXCLUDED.checked_on, checked_at = EXCLUDED.checked_at,
    source = EXCLUDED.source, excluded = false;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS benefitx_gc_rates_history ON public.benefitx_gc_rates;
CREATE TRIGGER benefitx_gc_rates_history AFTER INSERT OR UPDATE ON public.benefitx_gc_rates
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_gc_record_history();

-- Backfill 1: every rate the audit log saw added or edited, last one per brand, platform and day.
INSERT INTO public.benefitx_gc_rate_history
  (brand_id, platform_id, day, discount_pct, fee_pct, condition, checked_on, checked_at, source)
SELECT DISTINCT ON (x.brand_id, x.platform_id, x.day)
       x.brand_id, x.platform_id, x.day, x.discount_pct, x.fee_pct, x.condition, x.checked_on, x.created_at, 'backfill'
FROM (
  SELECT (l.metadata->>'brand_id')::uuid AS brand_id, (l.metadata->>'platform_id')::uuid AS platform_id,
         least((l.metadata->>'checked_on')::date, l.created_at::date) AS day,
         (l.metadata->>'discount_pct')::numeric AS discount_pct, coalesce((l.metadata->>'fee_pct')::numeric, 0) AS fee_pct,
         left(l.metadata->>'condition', 160) AS condition, (l.metadata->>'checked_on')::date AS checked_on, l.created_at
  FROM public.admin_audit_log l
  WHERE l.target_entity = 'benefitx_gc_rates'
    AND l.action IN ('benefitx.giftcard.rate.added', 'benefitx.giftcard.rate.edited')
    AND coalesce((l.metadata->>'is_active')::boolean, true)
    AND l.metadata ? 'discount_pct' AND l.metadata ? 'checked_on'
) x
JOIN public.benefitx_gc_brands b ON b.id = x.brand_id
JOIN public.benefitx_gc_platforms p ON p.id = x.platform_id
WHERE x.discount_pct BETWEEN 0 AND 90 AND x.fee_pct BETWEEN 0 AND 20
ORDER BY x.brand_id, x.platform_id, x.day, x.created_at DESC
ON CONFLICT (brand_id, platform_id, day) DO NOTHING;

-- Backfill 2: every current rate, on the day it was last checked. It is what stands now, so it wins.
INSERT INTO public.benefitx_gc_rate_history
  (brand_id, platform_id, rate_id, day, discount_pct, fee_pct, condition, checked_on, checked_at, source)
SELECT r.brand_id, r.platform_id, r.id, least(r.checked_on, current_date), r.discount_pct, r.fee_pct, r.condition, r.checked_on,
       r.updated_at, CASE WHEN r.checked_by_agent THEN 'agent' ELSE 'backfill' END
FROM public.benefitx_gc_rates r
WHERE r.is_active
ON CONFLICT (brand_id, platform_id, day) DO UPDATE SET
  rate_id = EXCLUDED.rate_id, discount_pct = EXCLUDED.discount_pct, fee_pct = EXCLUDED.fee_pct,
  condition = EXCLUDED.condition, checked_on = EXCLUDED.checked_on, checked_at = EXCLUDED.checked_at, source = EXCLUDED.source;

-- The site's history: for each active brand (or one, by slug), the recorded rates of the last p_days days
-- on platforms that still list it, oldest first. Excluded rows are left out.
CREATE OR REPLACE FUNCTION public.benefitx_site_gc_history(p_key text, p_brand text DEFAULT NULL, p_days integer DEFAULT 90)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_days integer := greatest(1, least(coalesce(p_days, 90), 400));
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_brand IS NOT NULL AND p_brand !~ '^[a-z0-9]+(-[a-z0-9]+)*$' THEN RETURN '[]'::jsonb; END IF;
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object('slug', x.slug, 'points', x.points) ORDER BY x.slug), '[]'::jsonb) FROM (
      SELECT b.slug, jsonb_agg(jsonb_build_object(
               'platform', p.name, 'platform_slug', p.slug, 'day', h.day, 'discount_pct', h.discount_pct, 'fee_pct', h.fee_pct,
               'net_pct', h.net_pct, 'condition', h.condition, 'checked_on', h.checked_on, 'source', h.source)
             ORDER BY h.day, p.name) AS points
      FROM public.benefitx_gc_rate_history h
      JOIN public.benefitx_gc_brands b ON b.id = h.brand_id AND b.is_active
      JOIN public.benefitx_gc_platforms p ON p.id = h.platform_id AND p.is_active
      WHERE (p_brand IS NULL OR b.slug = p_brand)
        AND h.day > current_date - v_days AND NOT h.excluded
        AND EXISTS (SELECT 1 FROM public.benefitx_gc_rates r
                    WHERE r.brand_id = h.brand_id AND r.platform_id = h.platform_id AND r.is_active)
      GROUP BY b.slug
    ) x);
END;
$$;

-- Admin: one brand's history (excluded rows too), newest first.
CREATE OR REPLACE FUNCTION public.benefitx_admin_gc_history(p_brand uuid, p_days integer DEFAULT 90)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'id', h.id, 'platform_id', h.platform_id, 'platform', p.name, 'rate_id', h.rate_id, 'day', h.day,
             'discount_pct', h.discount_pct, 'fee_pct', h.fee_pct, 'net_pct', h.net_pct, 'condition', h.condition,
             'checked_on', h.checked_on, 'checked_at', h.checked_at, 'source', h.source, 'excluded', h.excluded)
           ORDER BY h.day DESC, p.name), '[]'::jsonb)
    FROM public.benefitx_gc_rate_history h
    JOIN public.benefitx_gc_platforms p ON p.id = h.platform_id
    WHERE h.brand_id = p_brand AND h.day > current_date - greatest(1, least(coalesce(p_days, 90), 400)));
END;
$$;

-- Admin: leave a wrong row out of the public history, or put it back. Audit-logged.
CREATE OR REPLACE FUNCTION public.benefitx_admin_gc_history_exclude(p_id bigint, p_excluded boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  h public.benefitx_gc_rate_history%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  UPDATE public.benefitx_gc_rate_history SET excluded = coalesce(p_excluded, false) WHERE id = p_id RETURNING * INTO h;
  IF NOT FOUND THEN RETURN jsonb_build_object('status', 'gone'); END IF;
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), 'admin', 'benefitx.giftcard.history.' || CASE WHEN h.excluded THEN 'excluded' ELSE 'included' END,
          'benefitx_gc_rate_history', NULL,
          jsonb_build_object('history_id', h.id, 'brand_id', h.brand_id, 'platform_id', h.platform_id, 'day', h.day,
                             'discount_pct', h.discount_pct, 'fee_pct', h.fee_pct));
  RETURN jsonb_build_object('status', 'ok', 'excluded', h.excluded);
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_gc_record_history() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_gc_history(text, text, integer) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_admin_gc_history(uuid, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_gc_history_exclude(bigint, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_gc_history(text, text, integer) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_gc_history(uuid, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_gc_history_exclude(bigint, boolean) TO authenticated;
NOTIFY pgrst, 'reload schema';
