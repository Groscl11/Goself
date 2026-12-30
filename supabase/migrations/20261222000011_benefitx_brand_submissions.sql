-- BenefitX in the brand login
-- ---------------------------------------------------------------------------
-- A brand login (profile role `brand`, offers in rewards.brand_id) gets the
-- same three abilities a store has: see its offers and where each stands on
-- BenefitX, put one forward for review, and withdraw or take one down.
--
-- The store functions from the previous migration and the new brand functions
-- are now thin wrappers over one shared set, so both follow identical rules.
-- A brand must be approved in RewardHub before it can submit.
--
-- Offers owned by a brand had no name on the BenefitX site (the name came
-- from a partner or the owning store only), so the site, claim, session and
-- agent functions now also read the brand's name.
-- ---------------------------------------------------------------------------

-- Internal: the brand the signed-in user belongs to (any status), or NULL.
CREATE OR REPLACE FUNCTION public.benefitx_my_brand()
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p.brand_id FROM public.profiles p
  JOIN public.brands b ON b.id = p.brand_id
  WHERE p.id = auth.uid() AND p.role = 'brand'::public.user_role;
$$;

-- Internal: does this offer belong to this store or brand?
CREATE OR REPLACE FUNCTION public.benefitx_owns_offer(p_kind text, p_owner uuid, p_offer uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT p_owner IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.rewards r WHERE r.id = p_offer
      AND ((p_kind = 'store' AND r.owner_client_id = p_owner) OR (p_kind = 'brand' AND r.brand_id = p_owner)));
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
               'problem', public.benefitx_offer_problem(r.id),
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
  v_problem := public.benefitx_offer_problem(p_offer);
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

CREATE OR REPLACE FUNCTION public.benefitx_portal_withdraw(p_kind text, p_owner uuid, p_listing uuid)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  l public.benefitx_listings%ROWTYPE;
BEGIN
  IF p_owner IS NULL OR p_kind NOT IN ('store', 'brand') THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO l FROM public.benefitx_listings WHERE id = p_listing FOR UPDATE;
  IF NOT FOUND OR NOT public.benefitx_owns_offer(p_kind, p_owner, l.offer_id) THEN
    RAISE EXCEPTION 'Listing not found' USING ERRCODE = 'no_data_found';
  END IF;

  IF l.source = p_kind AND l.status IN ('submitted', 'rejected') THEN
    DELETE FROM public.benefitx_listings WHERE id = l.id;
    RETURN 'withdrawn';
  ELSIF l.status IN ('live', 'approved') THEN
    UPDATE public.benefitx_listings SET status = 'paused', review_note = 'Taken down by the ' || p_kind WHERE id = l.id;
    RETURN 'paused';
  END IF;
  RAISE EXCEPTION 'This listing is already off BenefitX.' USING ERRCODE = 'check_violation';
END;
$$;

-- What a login calls. Each works out who is signed in; nothing is taken on trust from the caller.
CREATE OR REPLACE FUNCTION public.benefitx_store_overview() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT public.benefitx_portal_overview('store', public.benefitx_my_store()); $$;

CREATE OR REPLACE FUNCTION public.benefitx_store_submit(p_offer uuid, p_category text, p_audience text, p_employers uuid[] DEFAULT '{}', p_comparison text DEFAULT NULL) RETURNS uuid
LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$ SELECT public.benefitx_portal_submit('store', public.benefitx_my_store(), p_offer, p_category, p_audience, p_employers, p_comparison); $$;

CREATE OR REPLACE FUNCTION public.benefitx_store_withdraw(p_listing uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$ SELECT public.benefitx_portal_withdraw('store', public.benefitx_my_store(), p_listing); $$;

CREATE OR REPLACE FUNCTION public.benefitx_brand_overview() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$ SELECT public.benefitx_portal_overview('brand', public.benefitx_my_brand()); $$;

CREATE OR REPLACE FUNCTION public.benefitx_brand_submit(p_offer uuid, p_category text, p_audience text, p_employers uuid[] DEFAULT '{}', p_comparison text DEFAULT NULL) RETURNS uuid
LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$ SELECT public.benefitx_portal_submit('brand', public.benefitx_my_brand(), p_offer, p_category, p_audience, p_employers, p_comparison); $$;

CREATE OR REPLACE FUNCTION public.benefitx_brand_withdraw(p_listing uuid) RETURNS text
LANGUAGE sql SECURITY DEFINER SET search_path = public
AS $$ SELECT public.benefitx_portal_withdraw('brand', public.benefitx_my_brand(), p_listing); $$;

-- Patch the existing functions in place rather than restating several hundred lines:
--   1. wherever an offer's brand name is read, also read rewards.brand_id -> brands.name;
--   2. the audit log records 'brand' as well as 'admin', 'store' and 'system'.
-- Each patch is skipped if it has already been applied, and fails loudly if its target text is missing.
DO $$
DECLARE
  f record;
  d text;
BEGIN
  FOR f IN
    SELECT p.oid, p.proname FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.prokind = 'f'
      AND p.proname IN ('benefitx_site_catalogue', 'benefitx_site_claim', 'benefitx_site_session', 'benefitx_agent_queue')
  LOOP
    d := pg_get_functiondef(f.oid);
    IF d LIKE '%bxb%' THEN CONTINUE; END IF;
    IF d !~ 'LEFT JOIN public\.partners p ON p\.id = \w+\.partner_id' OR d !~ 'coalesce\(p\.name, \w+\.name\)' THEN
      RAISE EXCEPTION 'Cannot add brand names to %: expected text not found', f.proname;
    END IF;
    d := regexp_replace(d, 'LEFT JOIN public\.partners p ON p\.id = (\w+)\.partner_id',
                           'LEFT JOIN public.partners p ON p.id = \1.partner_id LEFT JOIN public.brands bxb ON bxb.id = \1.brand_id', 'g');
    d := regexp_replace(d, 'coalesce\(p\.name, (\w+)\.name\)', 'coalesce(p.name, bxb.name, \1.name)', 'g');
    EXECUTE d;
  END LOOP;

  d := pg_get_functiondef('public.benefitx_audit()'::regprocedure);
  IF d NOT LIKE '%bx_actor_role%' THEN
    IF position('WHEN public.is_admin() THEN ''admin'' ELSE ''store'' END' in d) = 0 THEN
      RAISE EXCEPTION 'Cannot update benefitx_audit: expected text not found';
    END IF;
    EXECUTE replace(d, 'WHEN public.is_admin() THEN ''admin'' ELSE ''store'' END',
      'WHEN public.is_admin() THEN ''admin'' ELSE coalesce((SELECT CASE bx_actor_role.role::text WHEN ''client'' THEN ''store'' ELSE bx_actor_role.role::text END FROM public.profiles bx_actor_role WHERE bx_actor_role.id = auth.uid()), ''user'') END');
  END IF;
END $$;

REVOKE ALL ON FUNCTION public.benefitx_my_brand() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_owns_offer(text, uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_portal_overview(text, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_portal_submit(text, uuid, uuid, text, text, uuid[], text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_portal_withdraw(text, uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_store_overview() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_store_submit(uuid, text, text, uuid[], text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_store_withdraw(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_brand_overview() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_brand_submit(uuid, text, text, uuid[], text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_brand_withdraw(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_store_overview() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_store_submit(uuid, text, text, uuid[], text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_store_withdraw(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_brand_overview() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_brand_submit(uuid, text, text, uuid[], text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_brand_withdraw(uuid) TO authenticated;
NOTIFY pgrst, 'reload schema';
