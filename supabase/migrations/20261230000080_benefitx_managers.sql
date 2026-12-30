-- BenefitX managers: people who may run banners, brand profiles and offers on BenefitX without being Goself admins.
--
-- A manager is an existing Goself sign-in (any role, usually "member") listed in benefitx_managers with one or more
-- of three permissions. Admins add and remove managers. Admins keep every permission.
--   banners  benefitx_admin_banner* functions and the benefitx-banners image bucket
--   brands   benefitx_admin_brand_profile* functions (logos go to the "media" bucket, already open to signed-in users)
--   offers   benefitx_mgr_offer* functions below: add a BenefitX offer, edit it, mark it checked, make it live, pause it
-- Nothing else in Goself or BenefitX opens to managers: every other admin function and policy still checks is_admin().

CREATE TABLE IF NOT EXISTS public.benefitx_managers (
  user_id     uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  email       text NOT NULL,
  can_banners boolean NOT NULL DEFAULT false,
  can_brands  boolean NOT NULL DEFAULT false,
  can_offers  boolean NOT NULL DEFAULT false,
  added_by    uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.benefitx_managers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_managers FROM anon, authenticated;

-- True for admins, and for managers who hold this permission.
CREATE OR REPLACE FUNCTION public.benefitx_can(p_scope text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public.is_admin() OR EXISTS (
    SELECT 1 FROM public.benefitx_managers m
    WHERE m.user_id = auth.uid()
      AND CASE p_scope WHEN 'banners' THEN m.can_banners WHEN 'brands' THEN m.can_brands WHEN 'offers' THEN m.can_offers ELSE false END
  );
$$;
REVOKE ALL ON FUNCTION public.benefitx_can(text) FROM public;
GRANT EXECUTE ON FUNCTION public.benefitx_can(text) TO anon, authenticated, service_role;

-- What the signed-in person may do, for the admin app's menu and route guard.
CREATE OR REPLACE FUNCTION public.benefitx_my_access()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT jsonb_build_object('admin', public.is_admin(), 'banners', public.benefitx_can('banners'),
                            'brands', public.benefitx_can('brands'), 'offers', public.benefitx_can('offers'));
$$;
REVOKE ALL ON FUNCTION public.benefitx_my_access() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_my_access() TO authenticated, service_role;

-- Banner and brand-profile functions: swap their is_admin() check for the matching permission.
DO $$
DECLARE
  f record; def text; fixed text;
BEGIN
  FOR f IN
    SELECT p.oid, p.proname, CASE WHEN p.proname LIKE 'benefitx_admin_banner%' THEN 'banners' ELSE 'brands' END AS scope
    FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND (p.proname LIKE 'benefitx_admin_banner%' OR p.proname IN ('benefitx_admin_brand_profiles', 'benefitx_admin_brand_profile_save'))
  LOOP
    def := pg_get_functiondef(f.oid);
    fixed := replace(def, 'public.is_admin()', format('public.benefitx_can(%L)', f.scope));
    IF fixed = def THEN
      RAISE EXCEPTION 'No is_admin() check found in %', f.proname;
    END IF;
    EXECUTE fixed;
  END LOOP;
END $$;

-- Banner images.
DROP POLICY IF EXISTS benefitx_banners_admin_select ON storage.objects;
DROP POLICY IF EXISTS benefitx_banners_admin_insert ON storage.objects;
DROP POLICY IF EXISTS benefitx_banners_admin_update ON storage.objects;
DROP POLICY IF EXISTS benefitx_banners_admin_delete ON storage.objects;
CREATE POLICY benefitx_banners_admin_select ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'benefitx-banners' AND public.benefitx_can('banners'));
CREATE POLICY benefitx_banners_admin_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'benefitx-banners' AND public.benefitx_can('banners'));
CREATE POLICY benefitx_banners_admin_update ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'benefitx-banners' AND public.benefitx_can('banners'))
  WITH CHECK (bucket_id = 'benefitx-banners' AND public.benefitx_can('banners'));
CREATE POLICY benefitx_banners_admin_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'benefitx-banners' AND public.benefitx_can('banners'));

-- ---- Managing managers (admins only) ----

CREATE OR REPLACE FUNCTION public.benefitx_admin_managers()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'user_id', m.user_id, 'email', m.email, 'full_name', p.full_name,
             'banners', m.can_banners, 'brands', m.can_brands, 'offers', m.can_offers,
             'last_sign_in_at', u.last_sign_in_at, 'created_at', m.created_at) ORDER BY m.created_at), '[]'::jsonb)
    FROM public.benefitx_managers m
    JOIN auth.users u ON u.id = m.user_id
    LEFT JOIN public.profiles p ON p.id = m.user_id
  );
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_manager_save(p_email text, p_banners boolean, p_brands boolean, p_offers boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_user uuid;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_email !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' THEN
    RAISE EXCEPTION 'Enter a valid email address' USING ERRCODE = 'check_violation';
  END IF;
  IF NOT (coalesce(p_banners, false) OR coalesce(p_brands, false) OR coalesce(p_offers, false)) THEN
    RAISE EXCEPTION 'Tick at least one permission, or remove the manager' USING ERRCODE = 'check_violation';
  END IF;
  SELECT id INTO v_user FROM auth.users WHERE lower(email) = v_email LIMIT 1;
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'No Goself account uses %. Ask them to sign up first, then add them here.', v_email USING ERRCODE = 'no_data_found';
  END IF;
  INSERT INTO public.benefitx_managers AS t (user_id, email, can_banners, can_brands, can_offers, added_by)
  VALUES (v_user, v_email, coalesce(p_banners, false), coalesce(p_brands, false), coalesce(p_offers, false), auth.uid())
  ON CONFLICT (user_id) DO UPDATE SET email = EXCLUDED.email, can_banners = EXCLUDED.can_banners,
    can_brands = EXCLUDED.can_brands, can_offers = EXCLUDED.can_offers, updated_at = now();
  RETURN jsonb_build_object('status', 'ok', 'user_id', v_user);
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_manager_remove(p_user_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  DELETE FROM public.benefitx_managers WHERE user_id = p_user_id;
END $$;

-- ---- Offers, for managers with the "offers" permission ----
-- An offer on BenefitX is a RewardHub reward (brand, code or link, terms) plus its benefitx_listings row. Managers only
-- see and touch rewards that are listed on BenefitX. Offers aimed at chosen employers stay with admins.

CREATE OR REPLACE FUNCTION public.benefitx_mgr_offers()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.benefitx_can('offers') THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'id', l.id, 'brand_id', r.brand_id, 'brand', b.name, 'title', r.title, 'code', r.generic_coupon_code,
             'link', r.redemption_link, 'reward_type', r.reward_type, 'value', r.discount_value, 'max', r.max_discount_value,
             'min', r.min_purchase_amount, 'description', r.description, 'terms', r.terms_conditions, 'steps', r.steps_to_redeem,
             'valid_until', r.valid_until, 'coupon_type', r.coupon_type, 'category', l.category, 'audience', l.audience,
             'status', l.status, 'verified_on', l.verified_on, 'verified_by', l.verified_by, 'went_live_at', l.went_live_at,
             'updated_at', greatest(l.updated_at, r.updated_at)) ORDER BY greatest(l.updated_at, r.updated_at) DESC), '[]'::jsonb)
    FROM public.benefitx_listings l
    JOIN public.rewards r ON r.id = l.offer_id
    LEFT JOIN public.brands b ON b.id = r.brand_id
    WHERE l.audience <> 'selected_employers'
  );
END $$;

-- Approved brands to pick from (their names are already public).
CREATE OR REPLACE FUNCTION public.benefitx_mgr_brand_choices()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.benefitx_can('offers') THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', id, 'name', name, 'website_url', website_url) ORDER BY lower(name)), '[]'::jsonb)
          FROM public.brands WHERE status = 'approved'::brand_status);
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_mgr_offer_save(
  p_id uuid, p_brand_id uuid, p_new_brand text, p_new_brand_site text,
  p_title text, p_code text, p_link text, p_reward_type text, p_value numeric, p_max numeric, p_min numeric,
  p_description text, p_terms text, p_steps text, p_valid_until timestamptz, p_category text, p_audience text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_title text := btrim(coalesce(p_title, ''));
  v_code  text := nullif(btrim(coalesce(p_code, '')), '');
  v_link  text := nullif(btrim(coalesce(p_link, '')), '');
  v_site  text := nullif(btrim(coalesce(p_new_brand_site, '')), '');
  v_brand uuid := p_brand_id;
  v_offer uuid;
  v_listing uuid;
  v_aud   text;
BEGIN
  IF NOT public.benefitx_can('offers') THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF length(v_title) < 3 OR length(v_title) > 140 THEN
    RAISE EXCEPTION 'The title must be 3 to 140 characters' USING ERRCODE = 'check_violation';
  END IF;
  IF v_code IS NOT NULL AND v_code !~ '^[A-Za-z0-9._-]{2,40}$' THEN
    RAISE EXCEPTION 'A code can use letters, numbers, dots, dashes and underscores (2 to 40)' USING ERRCODE = 'check_violation';
  END IF;
  IF v_link IS NOT NULL AND (v_link !~ '^https://[a-z0-9.-]+\.[a-z]{2,}(/[^\s"''<>]*)?$' OR length(v_link) > 500) THEN
    RAISE EXCEPTION 'The link must be a full https:// address' USING ERRCODE = 'check_violation';
  END IF;
  IF v_site IS NOT NULL AND v_site !~ '^https://[a-z0-9.-]+\.[a-z]{2,}(/[^\s"''<>]*)?$' THEN
    RAISE EXCEPTION 'The brand website must be a full https:// address' USING ERRCODE = 'check_violation';
  END IF;
  IF v_code IS NULL AND v_link IS NULL THEN
    RAISE EXCEPTION 'Give a code, a link, or both' USING ERRCODE = 'check_violation';
  END IF;
  IF p_reward_type IS NULL OR p_reward_type NOT IN ('flat_discount','percentage_discount','upto_discount','fixed_value','free_item','other') THEN
    RAISE EXCEPTION 'Pick what kind of offer it is' USING ERRCODE = 'check_violation';
  END IF;
  IF p_reward_type = 'percentage_discount' AND (p_value IS NULL OR p_value <= 0 OR p_value > 100) THEN
    RAISE EXCEPTION 'A percentage must be between 1 and 100' USING ERRCODE = 'check_violation';
  END IF;
  IF coalesce(p_value, 0) < 0 OR coalesce(p_max, 0) < 0 OR coalesce(p_min, 0) < 0 THEN
    RAISE EXCEPTION 'Amounts cannot be negative' USING ERRCODE = 'check_violation';
  END IF;
  IF p_category IS NULL OR p_category NOT IN ('shopping','travel','food','electronics','health','finance','other') THEN
    RAISE EXCEPTION 'Pick a category' USING ERRCODE = 'check_violation';
  END IF;
  IF p_audience IS NULL OR p_audience NOT IN ('public','all_verified','students') THEN
    RAISE EXCEPTION 'Pick who can see it' USING ERRCODE = 'check_violation';
  END IF;
  IF length(coalesce(p_description, '')) > 600 OR length(coalesce(p_terms, '')) > 2000 OR length(coalesce(p_steps, '')) > 1000 THEN
    RAISE EXCEPTION 'The description, terms or steps are too long' USING ERRCODE = 'check_violation';
  END IF;

  IF p_id IS NOT NULL THEN
    SELECT l.offer_id, l.audience INTO v_offer, v_aud FROM public.benefitx_listings l WHERE l.id = p_id FOR UPDATE;
    IF v_offer IS NULL THEN
      RAISE EXCEPTION 'That offer no longer exists' USING ERRCODE = 'no_data_found';
    END IF;
    IF v_aud = 'selected_employers' THEN
      RAISE EXCEPTION 'Offers for chosen employers are managed by admins' USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF (SELECT coupon_type FROM public.rewards WHERE id = v_offer) = 'unique'::coupon_type AND v_code IS NOT NULL THEN
      RAISE EXCEPTION 'This offer gives each person their own code, so it has no single code to set' USING ERRCODE = 'check_violation';
    END IF;
    UPDATE public.rewards SET title = v_title, generic_coupon_code = CASE WHEN coupon_type = 'unique'::coupon_type THEN generic_coupon_code ELSE v_code END,
      redemption_link = v_link, reward_type = p_reward_type::reward_type, discount_value = p_value, max_discount_value = p_max,
      min_purchase_amount = p_min, description = nullif(btrim(coalesce(p_description, '')), ''),
      terms_conditions = nullif(btrim(coalesce(p_terms, '')), ''), steps_to_redeem = nullif(btrim(coalesce(p_steps, '')), ''),
      valid_until = p_valid_until, updated_at = now()
    WHERE id = v_offer;
    UPDATE public.benefitx_listings SET category = p_category, audience = p_audience WHERE id = p_id;
    RETURN p_id;
  END IF;

  IF v_brand IS NULL THEN
    IF length(btrim(coalesce(p_new_brand, ''))) < 2 OR length(btrim(p_new_brand)) > 80 THEN
      RAISE EXCEPTION 'Pick a brand, or type the new brand''s name' USING ERRCODE = 'check_violation';
    END IF;
    SELECT id INTO v_brand FROM public.brands WHERE lower(name) = lower(btrim(p_new_brand)) LIMIT 1;
    IF v_brand IS NULL THEN
      INSERT INTO public.brands (name, contact_email, website_url, status)
      VALUES (btrim(p_new_brand), 'benefitx@goself.in', v_site, 'approved') RETURNING id INTO v_brand;
    END IF;
  ELSIF NOT EXISTS (SELECT 1 FROM public.brands WHERE id = v_brand AND status = 'approved'::brand_status) THEN
    RAISE EXCEPTION 'That brand is not available' USING ERRCODE = 'check_violation';
  END IF;

  INSERT INTO public.rewards (title, brand_id, status, coupon_type, generic_coupon_code, reward_type, discount_value, max_discount_value,
                              min_purchase_amount, description, terms_conditions, steps_to_redeem, valid_until, redemption_link, tags)
  VALUES (v_title, v_brand, 'active', 'generic', v_code, p_reward_type::reward_type, p_value, p_max, p_min,
          nullif(btrim(coalesce(p_description, '')), ''), nullif(btrim(coalesce(p_terms, '')), ''), nullif(btrim(coalesce(p_steps, '')), ''),
          p_valid_until, v_link, ARRAY['benefitx-manager'])
  RETURNING id INTO v_offer;
  INSERT INTO public.benefitx_listings (offer_id, status, source, audience, category, created_by)
  VALUES (v_offer, 'approved', 'admin', p_audience, p_category, auth.uid()) RETURNING id INTO v_listing;
  RETURN v_listing;
END $$;

-- checked: record a check today. live: put it on the site (the listing guard still insists on a recent check, an active,
-- unexpired offer and a code or link). pause: take it off the site.
CREATE OR REPLACE FUNCTION public.benefitx_mgr_offer_set(p_id uuid, p_action text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_aud text;
BEGIN
  IF NOT public.benefitx_can('offers') THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT audience INTO v_aud FROM public.benefitx_listings WHERE id = p_id;
  IF v_aud IS NULL THEN
    RAISE EXCEPTION 'That offer no longer exists' USING ERRCODE = 'no_data_found';
  END IF;
  IF v_aud = 'selected_employers' THEN
    RAISE EXCEPTION 'Offers for chosen employers are managed by admins' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_action = 'checked' THEN
    UPDATE public.benefitx_listings SET verified_on = current_date WHERE id = p_id;
  ELSIF p_action = 'live' THEN
    UPDATE public.benefitx_listings SET status = 'live' WHERE id = p_id AND status <> 'live';
  ELSIF p_action = 'pause' THEN
    UPDATE public.benefitx_listings SET status = 'paused' WHERE id = p_id AND status = 'live';
  ELSE
    RAISE EXCEPTION 'Unknown action' USING ERRCODE = 'check_violation';
  END IF;
END $$;

DO $$
DECLARE fn text;
BEGIN
  FOREACH fn IN ARRAY ARRAY['benefitx_admin_managers()', 'benefitx_admin_manager_save(text, boolean, boolean, boolean)',
    'benefitx_admin_manager_remove(uuid)', 'benefitx_mgr_offers()', 'benefitx_mgr_brand_choices()',
    'benefitx_mgr_offer_save(uuid, uuid, text, text, text, text, text, text, numeric, numeric, numeric, text, text, text, timestamptz, text, text)',
    'benefitx_mgr_offer_set(uuid, text)']
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION public.%s FROM public, anon', fn);
    EXECUTE format('GRANT EXECUTE ON FUNCTION public.%s TO authenticated, service_role', fn);
  END LOOP;
END $$;
