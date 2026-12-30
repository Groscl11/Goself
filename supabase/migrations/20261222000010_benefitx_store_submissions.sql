-- BenefitX in the store login
-- ---------------------------------------------------------------------------
-- A store (a `client` login) can put its own RewardHub offers forward for
-- BenefitX, see where each one stands, and take a listing down. The BenefitX
-- team still approves, checks and takes every listing live from the admin.
--
-- A store never touches benefitx_listings directly (that table stays
-- admin-only). It calls the three functions below, each of which works out
-- the store from the signed-in user's profile and only ever acts on offers
-- that store owns.
-- ---------------------------------------------------------------------------

-- Internal: the store the signed-in user belongs to, or NULL.
CREATE OR REPLACE FUNCTION public.benefitx_my_store()
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p.client_id FROM public.profiles p
  JOIN public.clients c ON c.id = p.client_id
  WHERE p.id = auth.uid() AND p.role = 'client'::public.user_role AND c.slug <> 'benefitx';
$$;

-- Internal: why an offer cannot go on BenefitX right now, or NULL if it can.
CREATE OR REPLACE FUNCTION public.benefitx_offer_problem(p_offer uuid)
RETURNS text
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT CASE
    WHEN r.status IS DISTINCT FROM 'active'::public.reward_status THEN 'The offer is not active'
    WHEN r.valid_until IS NOT NULL AND r.valid_until <= now() THEN 'The offer has expired'
    WHEN r.coupon_type = 'unique'::public.coupon_type AND NOT EXISTS (
           SELECT 1 FROM public.offer_codes oc WHERE oc.offer_id = r.id AND oc.status = 'available'
             AND (oc.expires_at IS NULL OR oc.expires_at > now())) THEN 'No unused codes left. Upload codes first.'
    WHEN r.coupon_type IS DISTINCT FROM 'unique'::public.coupon_type
         AND coalesce(btrim(r.generic_coupon_code), '') = '' AND coalesce(btrim(r.redemption_link), '') = '' THEN 'The offer has no code or redemption link'
  END
  FROM public.rewards r WHERE r.id = p_offer;
$$;

-- The store's offers, each with its BenefitX listing (if any) and results.
-- Only grouped numbers: a store never sees who claimed.
CREATE OR REPLACE FUNCTION public.benefitx_store_overview()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_store uuid := public.benefitx_my_store();
BEGIN
  IF v_store IS NULL THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN jsonb_build_object(
    'store', (SELECT name FROM public.clients WHERE id = v_store),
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
      FROM (SELECT * FROM public.rewards WHERE owner_client_id = v_store ORDER BY created_at DESC LIMIT 300) r
      LEFT JOIN public.benefitx_listings l ON l.offer_id = r.id));
END;
$$;

-- Put an offer forward, or change a submission that has not been approved yet.
CREATE OR REPLACE FUNCTION public.benefitx_store_submit(
  p_offer uuid, p_category text, p_audience text, p_employers uuid[] DEFAULT '{}', p_comparison text DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_store   uuid := public.benefitx_my_store();
  v_problem text;
  v_note    text := nullif(left(btrim(coalesce(p_comparison, '')), 160), '');
  l         public.benefitx_listings%ROWTYPE;
  v_id      uuid;
BEGIN
  IF v_store IS NULL THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.rewards WHERE id = p_offer AND owner_client_id = v_store) THEN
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
        WHERE r.owner_client_id = v_store AND x.status = 'submitted') >= 50 THEN
      RAISE EXCEPTION 'You have 50 offers waiting for review. Wait for those before sending more.' USING ERRCODE = 'check_violation';
    END IF;
    INSERT INTO public.benefitx_listings (offer_id, status, source, audience, employer_ids, category, public_comparison)
    VALUES (p_offer, 'submitted', 'store', p_audience, coalesce(p_employers, '{}'), p_category, v_note)
    RETURNING id INTO v_id;
  ELSIF l.source = 'store' AND l.status IN ('submitted', 'rejected') THEN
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

-- Withdraw a submission that is not approved yet, or take a listing down.
-- Taking down pauses it: people who already claimed keep their codes.
CREATE OR REPLACE FUNCTION public.benefitx_store_withdraw(p_listing uuid)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_store uuid := public.benefitx_my_store();
  l       public.benefitx_listings%ROWTYPE;
BEGIN
  IF v_store IS NULL THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT x.* INTO l FROM public.benefitx_listings x JOIN public.rewards r ON r.id = x.offer_id
  WHERE x.id = p_listing AND r.owner_client_id = v_store FOR UPDATE OF x;
  IF NOT FOUND THEN RAISE EXCEPTION 'Listing not found' USING ERRCODE = 'no_data_found'; END IF;

  IF l.source = 'store' AND l.status IN ('submitted', 'rejected') THEN
    DELETE FROM public.benefitx_listings WHERE id = l.id;
    RETURN 'withdrawn';
  ELSIF l.status IN ('live', 'approved') THEN
    UPDATE public.benefitx_listings SET status = 'paused', review_note = 'Taken down by the store' WHERE id = l.id;
    RETURN 'paused';
  END IF;
  RAISE EXCEPTION 'This listing is already off BenefitX.' USING ERRCODE = 'check_violation';
END;
$$;

-- The audit log now says who acted: the BenefitX team, a store, or the system.
CREATE OR REPLACE FUNCTION public.benefitx_audit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  act text;
  meta jsonb;
  row_id uuid;
BEGIN
  IF TG_TABLE_NAME = 'benefitx_listings' THEN
    IF TG_OP = 'DELETE' THEN
      act := 'benefitx.listing.removed'; row_id := OLD.id;
      meta := jsonb_build_object('offer_id', OLD.offer_id, 'status', OLD.status);
    ELSIF TG_OP = 'INSERT' THEN
      act := 'benefitx.listing.added'; row_id := NEW.id;
      meta := jsonb_build_object('offer_id', NEW.offer_id, 'status', NEW.status, 'audience', NEW.audience, 'source', NEW.source);
    ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
      act := 'benefitx.listing.' || NEW.status; row_id := NEW.id;
      meta := jsonb_build_object('offer_id', NEW.offer_id, 'from', OLD.status, 'to', NEW.status, 'note', NEW.review_note);
    ELSIF NEW.verified_on IS DISTINCT FROM OLD.verified_on THEN
      act := 'benefitx.listing.checked'; row_id := NEW.id;
      meta := jsonb_build_object('offer_id', NEW.offer_id, 'verified_on', NEW.verified_on, 'verified_by', NEW.verified_by);
    ELSE
      act := 'benefitx.listing.edited'; row_id := NEW.id;
      meta := jsonb_build_object('offer_id', NEW.offer_id, 'audience', NEW.audience, 'employers', cardinality(NEW.employer_ids));
    END IF;
  ELSE
    IF TG_OP = 'DELETE' THEN
      act := 'benefitx.employer.removed'; row_id := OLD.id; meta := jsonb_build_object('name', OLD.name);
    ELSIF TG_OP = 'INSERT' THEN
      act := 'benefitx.employer.added'; row_id := NEW.id; meta := jsonb_build_object('name', NEW.name, 'domains', NEW.domains);
    ELSE
      act := 'benefitx.employer.edited'; row_id := NEW.id;
      meta := jsonb_build_object('name', NEW.name, 'domains', NEW.domains, 'is_active', NEW.is_active);
    END IF;
  END IF;

  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), CASE WHEN auth.uid() IS NULL THEN 'system' WHEN public.is_admin() THEN 'admin' ELSE 'store' END,
          act, TG_TABLE_NAME, row_id, meta);
  RETURN NULL;
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_my_store() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_offer_problem(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_store_overview() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_store_submit(uuid, text, text, uuid[], text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_store_withdraw(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_store_overview() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_store_submit(uuid, text, text, uuid[], text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_store_withdraw(uuid) TO authenticated;
