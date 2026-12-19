-- BenefitX site feed
-- ---------------------------------------------------------------------------
-- The BenefitX website (a separate Next.js app) reads live listings and
-- records page views through two functions. Both require a private site key
-- that only the website's server holds, so nothing BenefitX in this database
-- answers an anonymous caller. The key itself is never stored here: only its
-- SHA-256 fingerprint is, in benefitx_settings (name = 'site_key_sha256'),
-- inserted by hand per environment and deliberately not part of this file.
--
-- The feed never returns coupon codes, redemption links or employee data.
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.benefitx_settings (
  name       text PRIMARY KEY,
  value      text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.benefitx_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_settings FROM PUBLIC, anon, authenticated;
-- No policies: readable only by the definer functions below.

CREATE OR REPLACE FUNCTION public.benefitx_site_key_ok(p_key text)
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
      WHERE s.name = 'site_key_sha256'
        AND s.value = encode(sha256(convert_to(p_key, 'UTF8')), 'hex')
    ),
    false);
$$;

CREATE OR REPLACE FUNCTION public.benefitx_site_catalogue(p_key text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  result jsonb;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT jsonb_build_object(
    'employers', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'slug', e.slug, 'name', e.name, 'color', e.color, 'domain', e.domains[1]) ORDER BY e.name), '[]'::jsonb)
      FROM public.benefitx_employers e
      WHERE e.is_active AND cardinality(e.domains) > 0),
    'offers', (
      SELECT coalesce(jsonb_agg(o.obj ORDER BY o.went_live_at DESC, o.id), '[]'::jsonb)
      FROM (
        SELECT l.id, l.went_live_at, jsonb_build_object(
                 'id', l.id,
                 'title', r.title,
                 'reward_type', r.reward_type,
                 'discount_value', r.discount_value,
                 'max_discount_value', r.max_discount_value,
                 'min_purchase_amount', r.min_purchase_amount,
                 'category', l.category,
                 'audience', l.audience,
                 'employers', (SELECT coalesce(jsonb_agg(e.slug), '[]'::jsonb)
                               FROM public.benefitx_employers e
                               WHERE e.id = ANY (l.employer_ids) AND e.is_active),
                 'public_comparison', l.public_comparison,
                 'verified_on', l.verified_on,
                 'verified_by_agent', coalesce(l.verified_by = 'agent', false),
                 'expires_on', (r.valid_until AT TIME ZONE 'Asia/Kolkata')::date,
                 'one_time_codes', r.coupon_type = 'unique'::public.coupon_type,
                 'brand_name', coalesce(p.name, c.name),
                 'brand_color', CASE WHEN p.id IS NULL THEN c.primary_color END
               ) AS obj
        FROM public.benefitx_listings l
        JOIN public.rewards r ON r.id = l.offer_id
        LEFT JOIN public.partners p ON p.id = r.partner_id
        LEFT JOIN public.clients c ON c.id = r.owner_client_id
        WHERE l.status = 'live'
          AND r.status = 'active'::public.reward_status
          AND (r.valid_until IS NULL OR r.valid_until > now())
          -- A live listing whose check has gone stale drops off the site by itself.
          AND l.verified_on >= current_date - public.benefitx_verification_window_days()
          AND coalesce(p.name, c.name) IS NOT NULL
      ) o)
  ) INTO result;
  RETURN result;
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_site_track(
  p_key text,
  p_type text,
  p_path text,
  p_kind text DEFAULT 'other',
  p_employer text DEFAULT NULL,
  p_brand text DEFAULT NULL,
  p_source text DEFAULT 'direct',
  p_referrer_host text DEFAULT NULL,
  p_device text DEFAULT NULL,
  p_bot text DEFAULT NULL,
  p_visitor text DEFAULT NULL,
  p_listing uuid DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_path IS NULL OR p_path !~ '^/[a-z0-9./-]{0,118}$' THEN
    RETURN;
  END IF;

  IF p_type = 'view' THEN
    -- Per-visitor (or per-crawler) ceiling so one client cannot flood the table.
    IF p_bot IS NULL THEN
      IF p_visitor IS NULL OR (SELECT count(*) FROM public.benefitx_page_views
                               WHERE visitor = left(p_visitor, 40) AND created_at > now() - interval '1 minute') >= 40 THEN
        RETURN;
      END IF;
    ELSIF (SELECT count(*) FROM public.benefitx_page_views
           WHERE bot = left(p_bot, 60) AND created_at > now() - interval '1 minute') >= 600 THEN
      RETURN;
    END IF;
    INSERT INTO public.benefitx_page_views (path, kind, employer_slug, brand_slug, source, referrer_host, device, bot, visitor)
    VALUES (p_path, left(coalesce(p_kind, 'other'), 30), left(p_employer, 60), left(p_brand, 60),
            left(coalesce(p_source, 'direct'), 20), left(p_referrer_host, 80), left(p_device, 10),
            left(p_bot, 60), left(p_visitor, 40));
  ELSIF p_type IN ('unlock_click', 'verify_click') THEN
    IF p_visitor IS NULL OR (SELECT count(*) FROM public.benefitx_events
                             WHERE visitor = left(p_visitor, 40) AND created_at > now() - interval '1 minute') >= 40 THEN
      RETURN;
    END IF;
    INSERT INTO public.benefitx_events (type, path, listing_id, visitor)
    VALUES (p_type, p_path,
            (SELECT l.id FROM public.benefitx_listings l WHERE l.id = p_listing),
            left(p_visitor, 40));
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_site_key_ok(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_catalogue(text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_track(text, text, text, text, text, text, text, text, text, text, text, uuid) FROM PUBLIC, authenticated;
-- Reachable with the public browser key, but useless without the private site key.
GRANT EXECUTE ON FUNCTION public.benefitx_site_catalogue(text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_track(text, text, text, text, text, text, text, text, text, text, text, uuid) TO anon;
