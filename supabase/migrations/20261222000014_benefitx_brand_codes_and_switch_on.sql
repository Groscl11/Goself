-- BenefitX brand portal: code upload and switching an offer on
-- ---------------------------------------------------------------------------
-- Two gaps left by the brand login:
--  1. A brand's offer is saved as "pending" and only an admin can make it active, so a brand
--     could never send one to BenefitX. Now a brand may send a pending offer for review, and the
--     BenefitX team switches it on from the Listings screen (benefitx_admin_offer_switch_on).
--     Nothing can go live while the offer is off: the listings guard still checks that.
--  2. Brands had no way to add one-time codes. benefitx_brand_add_codes (and the same for
--     stores) adds codes to an offer the caller owns. Codes go in; they are never returned.
-- ---------------------------------------------------------------------------

-- Same checks as benefitx_offer_problem. With p_allow_waiting, an offer that is still waiting to
-- be switched on (pending or draft) is not treated as a problem.
CREATE OR REPLACE FUNCTION public.benefitx_offer_blocker(p_offer uuid, p_allow_waiting boolean)
RETURNS text
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT CASE
    WHEN r.status IS DISTINCT FROM 'active'::public.reward_status
         AND NOT (coalesce(p_allow_waiting, false) AND r.status IN ('pending'::public.reward_status, 'draft'::public.reward_status)) THEN 'The offer is not active'
    WHEN r.valid_until IS NOT NULL AND r.valid_until <= now() THEN 'The offer has expired'
    WHEN r.coupon_type = 'unique'::public.coupon_type AND NOT EXISTS (
           SELECT 1 FROM public.offer_codes oc WHERE oc.offer_id = r.id AND oc.status = 'available'
             AND (oc.expires_at IS NULL OR oc.expires_at > now())) THEN 'No unused codes left. Upload codes first.'
    WHEN r.coupon_type IS DISTINCT FROM 'unique'::public.coupon_type
         AND coalesce(btrim(r.generic_coupon_code), '') = '' AND coalesce(btrim(r.redemption_link), '') = '' THEN 'The offer has no code or redemption link'
  END
  FROM public.rewards r WHERE r.id = p_offer;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_portal_overview(p_kind text, p_owner uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF p_owner IS NULL OR p_kind NOT IN ('store', 'brand') THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN jsonb_build_object(
    'name', CASE WHEN p_kind = 'store' THEN (SELECT name FROM public.clients WHERE id = p_owner)
                 ELSE (SELECT name FROM public.brands WHERE id = p_owner) END,
    'approved', p_kind = 'store' OR EXISTS (SELECT 1 FROM public.brands WHERE id = p_owner AND status = 'approved'::public.brand_status),
    'employers', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', e.id, 'name', e.name) ORDER BY e.name), '[]'::jsonb)
                  FROM public.benefitx_employers e WHERE e.is_active),
    'offers', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'offer_id', r.id, 'title', r.title, 'coupon_type', r.coupon_type, 'status', r.status, 'valid_until', r.valid_until,
               'codes_left', CASE WHEN r.coupon_type = 'unique'::public.coupon_type THEN
                 (SELECT count(*) FROM public.offer_codes oc WHERE oc.offer_id = r.id AND oc.status = 'available'
                    AND (oc.expires_at IS NULL OR oc.expires_at > now())) END,
               'problem', public.benefitx_offer_blocker(r.id, p_kind = 'brand'),
               'listing', CASE WHEN l.id IS NULL THEN NULL ELSE jsonb_build_object(
                 'id', l.id, 'status', l.status, 'source', l.source, 'audience', l.audience, 'employer_ids', l.employer_ids,
                 'category', l.category, 'public_comparison', l.public_comparison, 'review_note', l.review_note,
                 'verified_on', l.verified_on, 'went_live_at', l.went_live_at, 'submitted_at', l.created_at,
                 'claims', (SELECT count(*) FROM public.benefitx_claims c WHERE c.listing_id = l.id),
                 'claims_30d', (SELECT count(*) FROM public.benefitx_claims c WHERE c.listing_id = l.id AND c.claimed_at > now() - interval '30 days')) END
             ) ORDER BY (l.id IS NULL), r.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM public.rewards x
            WHERE (p_kind = 'store' AND x.owner_client_id = p_owner) OR (p_kind = 'brand' AND x.brand_id = p_owner)
            ORDER BY x.created_at DESC LIMIT 300) r
      LEFT JOIN public.benefitx_listings l ON l.offer_id = r.id));
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_portal_submit(
  p_kind text, p_owner uuid, p_offer uuid, p_category text, p_audience text, p_employers uuid[], p_comparison text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_problem text;
  v_note    text := nullif(left(btrim(coalesce(p_comparison, '')), 160), '');
  l         public.benefitx_listings%ROWTYPE;
  v_id      uuid;
BEGIN
  IF p_owner IS NULL OR p_kind NOT IN ('store', 'brand') THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_kind = 'brand' AND NOT EXISTS (SELECT 1 FROM public.brands WHERE id = p_owner AND status = 'approved'::public.brand_status) THEN
    RAISE EXCEPTION 'Your brand has not been approved yet, so offers cannot be sent to BenefitX.' USING ERRCODE = 'check_violation';
  END IF;
  IF NOT public.benefitx_owns_offer(p_kind, p_owner, p_offer) THEN
    RAISE EXCEPTION 'Offer not found' USING ERRCODE = 'no_data_found';
  END IF;
  IF p_category IS NULL OR p_category NOT IN ('shopping','travel','food','electronics','health','finance','other') THEN
    RAISE EXCEPTION 'Choose a category.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_audience IS NULL OR p_audience NOT IN ('all_verified', 'selected_employers') THEN
    RAISE EXCEPTION 'Choose who the offer is for.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_audience = 'selected_employers' AND coalesce(cardinality(p_employers), 0) = 0 THEN
    RAISE EXCEPTION 'Pick at least one employer, or open it to all verified employees.' USING ERRCODE = 'check_violation';
  END IF;
  IF coalesce(cardinality(p_employers), 0) > 200 THEN
    RAISE EXCEPTION 'Too many employers selected.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_audience = 'selected_employers' AND EXISTS (
       SELECT 1 FROM unnest(p_employers) AS x(id)
       WHERE NOT EXISTS (SELECT 1 FROM public.benefitx_employers e WHERE e.id = x.id AND e.is_active)) THEN
    RAISE EXCEPTION 'One of the selected employers is no longer available.' USING ERRCODE = 'check_violation';
  END IF;
  -- A brand's new offer waits for the BenefitX team to switch it on; that alone does not stop a submission.
  v_problem := public.benefitx_offer_blocker(p_offer, p_kind = 'brand');
  IF v_problem IS NOT NULL THEN
    RAISE EXCEPTION '%', v_problem USING ERRCODE = 'check_violation';
  END IF;

  SELECT * INTO l FROM public.benefitx_listings WHERE offer_id = p_offer FOR UPDATE;
  IF NOT FOUND THEN
    IF (SELECT count(*) FROM public.benefitx_listings x JOIN public.rewards r ON r.id = x.offer_id
        WHERE x.status = 'submitted'
          AND ((p_kind = 'store' AND r.owner_client_id = p_owner) OR (p_kind = 'brand' AND r.brand_id = p_owner))) >= 50 THEN
      RAISE EXCEPTION 'You have 50 offers waiting for review. Wait for those before sending more.' USING ERRCODE = 'check_violation';
    END IF;
    INSERT INTO public.benefitx_listings (offer_id, status, source, audience, employer_ids, category, public_comparison)
    VALUES (p_offer, 'submitted', p_kind, p_audience, coalesce(p_employers, '{}'), p_category, v_note)
    RETURNING id INTO v_id;
  ELSIF l.source = p_kind AND l.status IN ('submitted', 'rejected') THEN
    UPDATE public.benefitx_listings
    SET status = 'submitted', audience = p_audience, employer_ids = coalesce(p_employers, '{}'), category = p_category,
        public_comparison = v_note, review_note = NULL
    WHERE id = l.id RETURNING id INTO v_id;
  ELSE
    RAISE EXCEPTION 'This offer is already with BenefitX. To change who it is for, take it down and ask the BenefitX team.' USING ERRCODE = 'check_violation';
  END IF;
  RETURN v_id;
END;
$$;

-- Add one-time codes to an offer the caller owns. Returns counts only.
CREATE OR REPLACE FUNCTION public.benefitx_portal_add_codes(p_kind text, p_owner uuid, p_offer uuid, p_codes text[], p_expires timestamptz)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_type    public.coupon_type;
  v_sent    integer := coalesce(cardinality(p_codes), 0);
  v_clean   text[];
  v_added   integer;
  v_have    integer;
  v_valid   integer;
BEGIN
  IF p_owner IS NULL OR p_kind NOT IN ('store', 'brand') THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT public.benefitx_owns_offer(p_kind, p_owner, p_offer) THEN
    RAISE EXCEPTION 'Offer not found' USING ERRCODE = 'no_data_found';
  END IF;
  SELECT coupon_type INTO v_type FROM public.rewards WHERE id = p_offer FOR UPDATE;   -- one upload at a time per offer
  IF v_type IS DISTINCT FROM 'unique'::public.coupon_type THEN
    RAISE EXCEPTION 'This offer uses a shared code or link, so it does not take one-time codes.' USING ERRCODE = 'check_violation';
  END IF;
  IF v_sent = 0 THEN
    RAISE EXCEPTION 'Add at least one code.' USING ERRCODE = 'check_violation';
  END IF;
  IF v_sent > 2000 THEN
    RAISE EXCEPTION 'Add at most 2,000 codes at a time.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_expires IS NOT NULL AND p_expires <= now() THEN
    RAISE EXCEPTION 'The expiry date must be in the future.' USING ERRCODE = 'check_violation';
  END IF;
  -- Letters, digits, dash and underscore only: a code is shown on a page and typed at a checkout.
  SELECT coalesce(array_agg(DISTINCT c), '{}'), count(*) INTO v_clean, v_valid
  FROM (SELECT btrim(x) AS c FROM unnest(p_codes) AS x) t
  WHERE c ~ '^[A-Za-z0-9][A-Za-z0-9_-]{2,63}$';
  SELECT count(*) INTO v_have FROM public.offer_codes WHERE offer_id = p_offer;
  IF v_have + cardinality(v_clean) > 200000 THEN
    RAISE EXCEPTION 'This offer already holds the most codes it can.' USING ERRCODE = 'check_violation';
  END IF;
  WITH ins AS (
    INSERT INTO public.offer_codes (offer_id, code, status, expires_at)
    SELECT p_offer, c, 'available', p_expires FROM unnest(v_clean) AS c
    WHERE NOT EXISTS (SELECT 1 FROM public.offer_codes oc WHERE oc.offer_id = p_offer AND oc.code = c)
    RETURNING 1)
  SELECT count(*) INTO v_added FROM ins;
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), p_kind, 'benefitx.offer.codes_added', 'rewards', p_offer, jsonb_build_object('added', v_added, 'sent', v_sent));
  RETURN jsonb_build_object(
    'added', v_added,
    'already_there', cardinality(v_clean) - v_added,
    'not_valid', v_sent - v_valid,
    'repeated', v_valid - cardinality(v_clean),
    'codes_left', (SELECT count(*) FROM public.offer_codes oc WHERE oc.offer_id = p_offer AND oc.status = 'available'
                     AND (oc.expires_at IS NULL OR oc.expires_at > now())));
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_brand_add_codes(p_offer uuid, p_codes text[], p_expires timestamptz DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$ SELECT public.benefitx_portal_add_codes('brand', public.benefitx_my_brand(), p_offer, p_codes, p_expires); $$;

CREATE OR REPLACE FUNCTION public.benefitx_store_add_codes(p_offer uuid, p_codes text[], p_expires timestamptz DEFAULT NULL)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$ SELECT public.benefitx_portal_add_codes('store', public.benefitx_my_store(), p_offer, p_codes, p_expires); $$;

-- The BenefitX team switches on an offer that a listing points at. Only offers already sent to
-- BenefitX can be switched on here, and only from "waiting" or "off"; an expired offer stays off.
CREATE OR REPLACE FUNCTION public.benefitx_admin_offer_switch_on(p_listing uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r public.rewards%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT x.* INTO r FROM public.rewards x JOIN public.benefitx_listings l ON l.offer_id = x.id WHERE l.id = p_listing FOR UPDATE OF x;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Listing not found' USING ERRCODE = 'no_data_found';
  END IF;
  IF r.status = 'active'::public.reward_status THEN RETURN; END IF;
  IF r.status = 'expired'::public.reward_status OR (r.valid_until IS NOT NULL AND r.valid_until <= now()) THEN
    RAISE EXCEPTION 'The offer has expired. Ask the owner to extend it first.' USING ERRCODE = 'check_violation';
  END IF;
  IF r.brand_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM public.brands b WHERE b.id = r.brand_id AND b.status = 'approved'::public.brand_status) THEN
    RAISE EXCEPTION 'Approve the brand first.' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE public.rewards SET status = 'active'::public.reward_status WHERE id = r.id;
  PERFORM public.benefitx_admin_log('benefitx.offer.switched_on', 'rewards', r.id, jsonb_build_object('from', r.status, 'listing_id', p_listing));
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_offer_blocker(uuid, boolean) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_portal_overview(text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_portal_submit(text, uuid, uuid, text, text, uuid[], text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_portal_add_codes(text, uuid, uuid, text[], timestamptz) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_brand_add_codes(uuid, text[], timestamptz) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_store_add_codes(uuid, text[], timestamptz) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_offer_switch_on(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_brand_add_codes(uuid, text[], timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_store_add_codes(uuid, text[], timestamptz) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_offer_switch_on(uuid) TO authenticated;
NOTIFY pgrst, 'reload schema';
