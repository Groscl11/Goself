-- BenefitX managers, per section. Replaces the three yes/no permissions with a list of sections, so a manager can be
-- given any BenefitX screen on its own.
--
-- Sections and what each one opens (everything else, in BenefitX and in Goself, still needs an admin):
--   offers             benefitx_mgr_offer* (the simple Add offers screen)
--   brands             benefitx_admin_brand_profile*
--   banners            benefitx_admin_banner*, the benefitx-banners bucket; reads employers (for employer-only banners)
--   deals              benefitx_sales, benefitx_sale_listings, benefitx_bank_offers; reads listings and agent state
--   cards              benefitx_admin_card_save / _card_delete / _cards
--   card_offers        benefitx_admin_card_offer*, benefitx_admin_offer_source*; reads cards
--   gift_cards         benefitx_admin_gc_clicks, gift card brands, platforms, rates and agent tables
--   gift_card_history  benefitx_admin_gc_history*; reads gift card brands
--   gift_store         benefitx_admin_gs_*, gift store products and card values
--   cashback           benefitx_admin_cb_*
--   rewards            benefitx_admin_rewards_report, points settings and adjustments, store items, redemptions, contests
--   referrals          benefitx_admin_referral_report, milestones, awards
--   employees          benefitx_admin_members, benefitx_admin_alert_report (personal data)
--   searches           benefitx_admin_search_report
--   overview           benefitx_admin_overview
--   enquiries          benefitx_admin_ticket* (personal data)
--   deals and listings both use benefitx_admin_public_report.
-- Listings and Employers stay admin-only for now. Making someone an employer's HR contact stays admin-only always.

ALTER TABLE public.benefitx_managers ADD COLUMN IF NOT EXISTS sections text[] NOT NULL DEFAULT '{}';
UPDATE public.benefitx_managers SET sections = array_remove(ARRAY[
  CASE WHEN can_offers THEN 'offers' END, CASE WHEN can_brands THEN 'brands' END, CASE WHEN can_banners THEN 'banners' END], NULL);

CREATE OR REPLACE FUNCTION public.benefitx_sections()
RETURNS text[] LANGUAGE sql IMMUTABLE AS $$
  SELECT ARRAY['offers','brands','banners','deals','cards','card_offers','gift_cards','gift_card_history','gift_store',
               'cashback','rewards','referrals','employees','searches','overview','enquiries'];
$$;
ALTER TABLE public.benefitx_managers DROP CONSTRAINT IF EXISTS benefitx_managers_sections_ck;
ALTER TABLE public.benefitx_managers ADD CONSTRAINT benefitx_managers_sections_ck
  CHECK (sections <@ public.benefitx_sections() AND cardinality(sections) > 0);

CREATE OR REPLACE FUNCTION public.benefitx_can(p_scope text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public.is_admin() OR EXISTS (SELECT 1 FROM public.benefitx_managers m WHERE m.user_id = auth.uid() AND p_scope = ANY (m.sections));
$$;

CREATE OR REPLACE FUNCTION public.benefitx_can_any(p_scopes text[])
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT public.is_admin() OR EXISTS (SELECT 1 FROM public.benefitx_managers m WHERE m.user_id = auth.uid() AND m.sections && p_scopes);
$$;
REVOKE ALL ON FUNCTION public.benefitx_can_any(text[]) FROM public;
GRANT EXECUTE ON FUNCTION public.benefitx_can_any(text[]) TO anon, authenticated, service_role;

CREATE OR REPLACE FUNCTION public.benefitx_require_any(p_scopes text[])
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.benefitx_can_any(p_scopes) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.benefitx_require_any(text[]) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_require_any(text[]) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.benefitx_my_access()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT jsonb_build_object('admin', public.is_admin(),
    'sections', CASE WHEN public.is_admin() THEN to_jsonb(public.benefitx_sections())
                     ELSE coalesce((SELECT to_jsonb(m.sections) FROM public.benefitx_managers m WHERE m.user_id = auth.uid()), '[]'::jsonb) END);
$$;

ALTER TABLE public.benefitx_managers DROP COLUMN IF EXISTS can_banners, DROP COLUMN IF EXISTS can_brands, DROP COLUMN IF EXISTS can_offers;

-- ---- Managing managers ----
DROP FUNCTION IF EXISTS public.benefitx_admin_manager_save(text, boolean, boolean, boolean);

CREATE OR REPLACE FUNCTION public.benefitx_admin_managers()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'user_id', m.user_id, 'email', m.email, 'full_name', p.full_name, 'sections', to_jsonb(m.sections),
             'last_sign_in_at', u.last_sign_in_at, 'created_at', m.created_at) ORDER BY m.created_at), '[]'::jsonb)
    FROM public.benefitx_managers m
    JOIN auth.users u ON u.id = m.user_id
    LEFT JOIN public.profiles p ON p.id = m.user_id
  );
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_manager_save(p_email text, p_sections text[])
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_sections text[] := ARRAY(SELECT DISTINCT s FROM unnest(coalesce(p_sections, '{}')) s ORDER BY s);
  v_user uuid;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_email !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$' THEN
    RAISE EXCEPTION 'Enter a valid email address' USING ERRCODE = 'check_violation';
  END IF;
  IF cardinality(v_sections) = 0 THEN
    RAISE EXCEPTION 'Tick at least one section, or remove the manager' USING ERRCODE = 'check_violation';
  END IF;
  IF NOT v_sections <@ public.benefitx_sections() THEN
    RAISE EXCEPTION 'Unknown section' USING ERRCODE = 'check_violation';
  END IF;
  SELECT id INTO v_user FROM auth.users WHERE lower(email) = v_email LIMIT 1;
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'No Goself account uses %. Ask them to sign up first, then add them here.', v_email USING ERRCODE = 'no_data_found';
  END IF;
  INSERT INTO public.benefitx_managers AS t (user_id, email, sections, added_by)
  VALUES (v_user, v_email, v_sections, auth.uid())
  ON CONFLICT (user_id) DO UPDATE SET email = EXCLUDED.email, sections = EXCLUDED.sections, updated_at = now();
  RETURN jsonb_build_object('status', 'ok', 'user_id', v_user);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_manager_save(text, text[]) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_manager_save(text, text[]) TO authenticated, service_role;

-- ---- Gate each admin function by its section ----
-- Functions that check is_admin() directly, and the card and cashback functions that call a shared admin check, get
-- benefitx_require_any / benefitx_can_any with their sections instead.
DO $$
DECLARE
  m jsonb := '{
    "benefitx_admin_overview": ["overview"],
    "benefitx_admin_search_report": ["searches"],
    "benefitx_admin_members": ["employees"],
    "benefitx_admin_alert_report": ["employees"],
    "benefitx_admin_referral_report": ["referrals"], "benefitx_admin_milestone_save": ["referrals"], "benefitx_admin_award_set": ["referrals"],
    "benefitx_admin_rewards_report": ["rewards"], "benefitx_admin_points_adjust": ["rewards"], "benefitx_admin_points_setting": ["rewards"],
    "benefitx_admin_store_item_save": ["rewards"], "benefitx_admin_redemption_set": ["rewards"], "benefitx_admin_contest_save": ["rewards"],
    "benefitx_admin_gc_clicks": ["gift_cards"],
    "benefitx_admin_gc_history": ["gift_card_history"], "benefitx_admin_gc_history_exclude": ["gift_card_history"],
    "benefitx_admin_gs_add_codes": ["gift_store"], "benefitx_admin_gs_order_refunded": ["gift_store"], "benefitx_admin_gs_report": ["gift_store"],
    "benefitx_admin_gs_settings": ["gift_store"], "benefitx_admin_gs_void_stock": ["gift_store"],
    "benefitx_admin_public_report": ["deals"],
    "benefitx_admin_ticket": ["enquiries"], "benefitx_admin_ticket_note": ["enquiries"], "benefitx_admin_ticket_set": ["enquiries"], "benefitx_admin_tickets": ["enquiries"],
    "benefitx_admin_cards": ["cards", "card_offers"], "benefitx_admin_card_save": ["cards"], "benefitx_admin_card_delete": ["cards"],
    "benefitx_admin_card_offers": ["card_offers"], "benefitx_admin_card_offer_save": ["card_offers"], "benefitx_admin_card_offer_delete": ["card_offers"],
    "benefitx_admin_card_offer_checked": ["card_offers"], "benefitx_admin_card_offer_history": ["card_offers"], "benefitx_admin_card_offer_status": ["card_offers"],
    "benefitx_admin_card_offers_import": ["card_offers"], "benefitx_admin_offer_sources": ["card_offers"], "benefitx_admin_offer_source_save": ["card_offers"],
    "benefitx_admin_offer_source_delete": ["card_offers"],
    "benefitx_admin_cb_import": ["cashback"], "benefitx_admin_cb_network_save": ["cashback"], "benefitx_admin_cb_networks": ["cashback"],
    "benefitx_admin_cb_pay_confirmed": ["cashback"], "benefitx_admin_cb_programme_save": ["cashback"], "benefitx_admin_cb_programmes": ["cashback"],
    "benefitx_admin_cb_settings": ["cashback"], "benefitx_admin_cb_transactions": ["cashback"], "benefitx_admin_cb_txn_events": ["cashback"],
    "benefitx_admin_cb_txn_set": ["cashback"]
  }';
  f record; def text; fixed text; arr text;
BEGIN
  FOR f IN
    SELECT p.oid, p.proname FROM pg_proc p
    WHERE p.pronamespace = 'public'::regnamespace AND m ? p.proname
  LOOP
    arr := format('ARRAY[%s]', (SELECT string_agg(quote_literal(x), ',') FROM jsonb_array_elements_text(m -> f.proname) x));
    def := pg_get_functiondef(f.oid);
    -- listings keeps admin-only use of the shared report as well
    IF f.proname = 'benefitx_admin_public_report' THEN arr := 'ARRAY[''deals'',''listings'']'; END IF;
    fixed := replace(def, 'PERFORM public.benefitx_admin_require()', format('PERFORM public.benefitx_require_any(%s)', arr));
    fixed := replace(fixed, 'PERFORM public.benefitx_cb_admin_check()', format('PERFORM public.benefitx_require_any(%s)', arr));
    fixed := regexp_replace(fixed, '(public\.)?is_admin\(\)', format('public.benefitx_can_any(%s)', arr), 'g');
    IF fixed = def THEN
      RAISE EXCEPTION 'No admin check found in %', f.proname;
    END IF;
    EXECUTE fixed;
  END LOOP;
  IF (SELECT count(*) FROM pg_proc p WHERE p.pronamespace = 'public'::regnamespace AND m ? p.proname) <> (SELECT count(*) FROM jsonb_object_keys(m)) THEN
    RAISE EXCEPTION 'Some mapped functions do not exist';
  END IF;
END $$;

-- ---- Tables the section screens read or write directly ----
DO $$
DECLARE
  t record;
BEGIN
  FOR t IN SELECT * FROM (VALUES
    ('benefitx_sales', 'ALL', 'ARRAY[''deals'']'),
    ('benefitx_sale_listings', 'ALL', 'ARRAY[''deals'']'),
    ('benefitx_bank_offers', 'ALL', 'ARRAY[''deals'']'),
    ('benefitx_listings', 'SELECT', 'ARRAY[''deals'']'),
    ('benefitx_agent_state', 'SELECT', 'ARRAY[''deals'']'),
    ('benefitx_employers', 'SELECT', 'ARRAY[''banners'']'),
    ('benefitx_gc_brands', 'ALL', 'ARRAY[''gift_cards'']'),
    ('benefitx_gc_platforms', 'ALL', 'ARRAY[''gift_cards'']'),
    ('benefitx_gc_rates', 'ALL', 'ARRAY[''gift_cards'']'),
    ('benefitx_gc_agent_state', 'ALL', 'ARRAY[''gift_cards'']'),
    ('benefitx_gc_agent_checks', 'SELECT', 'ARRAY[''gift_cards'']'),
    ('benefitx_gs_products', 'ALL', 'ARRAY[''gift_store'']'),
    ('benefitx_gs_denoms', 'ALL', 'ARRAY[''gift_store'']')
  ) AS v(tbl, cmd, scopes)
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', 'benefitx_mgr_' || lower(t.cmd), t.tbl);
    IF t.cmd = 'ALL' THEN
      EXECUTE format('CREATE POLICY %I ON public.%I FOR ALL TO authenticated USING (public.benefitx_can_any(%s)) WITH CHECK (public.benefitx_can_any(%s))',
                     'benefitx_mgr_all', t.tbl, t.scopes, t.scopes);
    ELSE
      EXECUTE format('CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (public.benefitx_can_any(%s))',
                     'benefitx_mgr_select', t.tbl, t.scopes);
    END IF;
  END LOOP;
END $$;
-- Gift card history also reads gift card brands.
DROP POLICY IF EXISTS benefitx_mgr_history_select ON public.benefitx_gc_brands;
CREATE POLICY benefitx_mgr_history_select ON public.benefitx_gc_brands FOR SELECT TO authenticated
  USING (public.benefitx_can_any(ARRAY['gift_card_history']));
