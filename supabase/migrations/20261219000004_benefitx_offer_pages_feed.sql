-- BenefitX site feed: fields for offer detail pages
-- ---------------------------------------------------------------------------
-- Adds the offer's description and terms to the feed, plus a short list of
-- offers that have ended so their public pages can say so instead of vanishing.
-- A shared coupon code is sometimes typed into an offer's description or terms,
-- so it is blanked out here before the text leaves the database.
-- "How to redeem" steps are deliberately not included: they routinely contain
-- the code and are shown only to the member who claims the offer.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.benefitx_redact(p_text text, p_code text)
RETURNS text
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT CASE
    WHEN p_text IS NULL OR btrim(p_text) = '' THEN NULL
    WHEN p_code IS NULL OR length(btrim(p_code)) < 3 THEN left(p_text, 4000)
    ELSE left(regexp_replace(p_text, regexp_replace(btrim(p_code), '([^[:alnum:]])', '\\\1', 'g'), '[code shown after you verify]', 'gi'), 4000)
  END;
$$;
REVOKE ALL ON FUNCTION public.benefitx_redact(text, text) FROM PUBLIC, anon, authenticated;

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
                 'brand_color', CASE WHEN p.id IS NULL THEN c.primary_color END,
                 'description', public.benefitx_redact(r.description, r.generic_coupon_code),
                 'terms', public.benefitx_redact(r.terms_conditions, r.generic_coupon_code),
                 'listed_on', (l.went_live_at AT TIME ZONE 'Asia/Kolkata')::date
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
          -- One-time-code offers disappear from the site once their stock runs out.
          AND (r.coupon_type <> 'unique'::public.coupon_type OR EXISTS (
                 SELECT 1 FROM public.offer_codes oc
                 WHERE oc.offer_id = r.id AND oc.status = 'available'
                   AND (oc.expires_at IS NULL OR oc.expires_at > now())))
      ) o),
    -- Offers that were live once and are not shown now. Their pages stay up and say "ended".
    'ended', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', x.id, 'title', x.title, 'category', x.category, 'brand_name', x.brand_name)), '[]'::jsonb)
      FROM (
        SELECT l.id, r.title, l.category, coalesce(p.name, c.name) AS brand_name
        FROM public.benefitx_listings l
        JOIN public.rewards r ON r.id = l.offer_id
        LEFT JOIN public.partners p ON p.id = r.partner_id
        LEFT JOIN public.clients c ON c.id = r.owner_client_id
        WHERE l.went_live_at IS NOT NULL
          AND coalesce(p.name, c.name) IS NOT NULL
          AND NOT (l.status = 'live'
                   AND r.status = 'active'::public.reward_status
                   AND (r.valid_until IS NULL OR r.valid_until > now())
                   AND l.verified_on >= current_date - public.benefitx_verification_window_days()
                   AND (r.coupon_type <> 'unique'::public.coupon_type OR EXISTS (
                          SELECT 1 FROM public.offer_codes oc
                          WHERE oc.offer_id = r.id AND oc.status = 'available'
                            AND (oc.expires_at IS NULL OR oc.expires_at > now()))))
        ORDER BY l.went_live_at DESC LIMIT 500
      ) x)
  ) INTO result;
  RETURN result;
END;
$$;
