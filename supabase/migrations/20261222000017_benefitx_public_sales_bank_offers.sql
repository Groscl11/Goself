-- BenefitX: offers open to everyone, sale events and bank/card offers
-- ---------------------------------------------------------------------------
-- 1. Listings with audience 'public' are open to everyone. A visitor presses "Show code" and gets
--    the shared code without signing in. Each reveal is logged (to show brands what converts) and
--    limited per visitor. Offers with one-time codes still need a verified work email.
-- 2. Sale events (e.g. a festive sale): a dated page grouping live offers and bank offers.
-- 3. Bank and card offers: payment offers ("10% off with X bank credit cards at Y"). They are
--    entered and checked by the team, need a link to the bank's or brand's own page, and leave the
--    site when they end or their check is older than the verification window.
-- Nothing here is readable directly by the site: only through the functions below.
-- ---------------------------------------------------------------------------

ALTER TABLE public.benefitx_events DROP CONSTRAINT IF EXISTS benefitx_events_type_check;
ALTER TABLE public.benefitx_events ADD CONSTRAINT benefitx_events_type_check
  CHECK (type = ANY (ARRAY['unlock_click','verify_click','verify_sent','verified','claim','ref_click','referral','public_reveal','bank_click']));
CREATE INDEX IF NOT EXISTS benefitx_events_visitor_recent_idx ON public.benefitx_events (visitor, created_at DESC) WHERE visitor IS NOT NULL;

-- ---------------------------------------------------------------- sale events
CREATE TABLE IF NOT EXISTS public.benefitx_sales (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug       text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND length(slug) <= 80),
  name       text NOT NULL CHECK (length(btrim(name)) BETWEEN 3 AND 100),
  summary    text CHECK (summary IS NULL OR length(summary) <= 300),
  details    text CHECK (details IS NULL OR length(details) <= 4000),
  starts_on  date NOT NULL,
  ends_on    date NOT NULL,
  is_live    boolean NOT NULL DEFAULT false,
  created_by uuid DEFAULT auth.uid(),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on AND ends_on <= starts_on + 120)
);

CREATE TABLE IF NOT EXISTS public.benefitx_sale_listings (
  sale_id    uuid NOT NULL REFERENCES public.benefitx_sales(id) ON DELETE CASCADE,
  listing_id uuid NOT NULL REFERENCES public.benefitx_listings(id) ON DELETE CASCADE,
  PRIMARY KEY (sale_id, listing_id)
);

-- ---------------------------------------------------------------- bank and card offers
CREATE TABLE IF NOT EXISTS public.benefitx_bank_offers (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bank           text NOT NULL CHECK (length(btrim(bank)) BETWEEN 2 AND 60),
  payment_type   text NOT NULL CHECK (payment_type IN ('credit_card','debit_card','credit_emi','debit_emi','upi','wallet','netbanking')),
  card_name      text CHECK (card_name IS NULL OR length(card_name) <= 80),
  brand_name     text NOT NULL CHECK (length(btrim(brand_name)) BETWEEN 2 AND 80),
  category       text NOT NULL DEFAULT 'shopping' CHECK (category IN ('shopping','travel','food','electronics','health','finance','other')),
  title          text NOT NULL CHECK (length(btrim(title)) BETWEEN 5 AND 140),
  discount_kind  text NOT NULL CHECK (discount_kind IN ('percent','flat','cashback_percent','cashback_flat')),
  discount_value numeric(10,2) NOT NULL CHECK (discount_value > 0),
  max_discount   integer CHECK (max_discount IS NULL OR max_discount > 0),
  min_spend      integer CHECK (min_spend IS NULL OR min_spend >= 0),
  valid_from     date,
  valid_until    date,
  how_to         text CHECK (how_to IS NULL OR length(how_to) <= 1000),
  terms          text CHECK (terms IS NULL OR length(terms) <= 4000),
  source_url     text NOT NULL CHECK (source_url ~ '^https://[^\s/]+\.[^\s]+$' AND length(source_url) <= 500),
  sale_id        uuid REFERENCES public.benefitx_sales(id) ON DELETE SET NULL,
  status         text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','live','paused')),
  verified_on    date,
  verified_by    text,
  created_by     uuid DEFAULT auth.uid(),
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CHECK (discount_kind NOT IN ('percent','cashback_percent') OR discount_value <= 100),
  CHECK (valid_until IS NULL OR valid_from IS NULL OR valid_until >= valid_from)
);
CREATE INDEX IF NOT EXISTS benefitx_bank_offers_live_idx ON public.benefitx_bank_offers (status, valid_until);
CREATE INDEX IF NOT EXISTS benefitx_bank_offers_sale_idx ON public.benefitx_bank_offers (sale_id);

ALTER TABLE public.benefitx_sales ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_sale_listings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_bank_offers ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_sales, public.benefitx_sale_listings, public.benefitx_bank_offers FROM PUBLIC, anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.benefitx_sales, public.benefitx_sale_listings, public.benefitx_bank_offers TO authenticated;
DROP POLICY IF EXISTS "Admins manage BenefitX sales" ON public.benefitx_sales;
CREATE POLICY "Admins manage BenefitX sales" ON public.benefitx_sales FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
DROP POLICY IF EXISTS "Admins manage BenefitX sale listings" ON public.benefitx_sale_listings;
CREATE POLICY "Admins manage BenefitX sale listings" ON public.benefitx_sale_listings FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
DROP POLICY IF EXISTS "Admins manage BenefitX bank offers" ON public.benefitx_bank_offers;
CREATE POLICY "Admins manage BenefitX bank offers" ON public.benefitx_bank_offers FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());

-- ---------------------------------------------------------------- guards and audit
CREATE OR REPLACE FUNCTION public.benefitx_sales_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  NEW.updated_at := now();
  NEW.name := btrim(NEW.name);
  IF TG_OP = 'UPDATE' THEN NEW.created_by := OLD.created_by; NEW.created_at := OLD.created_at; END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS benefitx_sales_guard ON public.benefitx_sales;
CREATE TRIGGER benefitx_sales_guard BEFORE INSERT OR UPDATE ON public.benefitx_sales FOR EACH ROW EXECUTE FUNCTION public.benefitx_sales_guard();

CREATE OR REPLACE FUNCTION public.benefitx_bank_offers_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  NEW.updated_at := now();
  NEW.bank := btrim(NEW.bank); NEW.brand_name := btrim(NEW.brand_name); NEW.title := btrim(NEW.title);
  IF TG_OP = 'UPDATE' THEN NEW.created_by := OLD.created_by; NEW.created_at := OLD.created_at; END IF;

  -- Who checked it, and when. A check cannot be dated in the future.
  IF NEW.verified_on IS DISTINCT FROM (CASE WHEN TG_OP = 'UPDATE' THEN OLD.verified_on END) THEN
    IF NEW.verified_on > current_date THEN
      RAISE EXCEPTION 'A check cannot be dated in the future' USING ERRCODE = 'check_violation';
    END IF;
    NEW.verified_by := CASE WHEN NEW.verified_on IS NULL THEN NULL
                            ELSE coalesce(auth.jwt() ->> 'email', auth.uid()::text, NEW.verified_by, 'agent') END;
  ELSIF TG_OP = 'UPDATE' THEN
    NEW.verified_by := OLD.verified_by;
  END IF;

  IF NEW.status = 'live' AND (TG_OP = 'INSERT' OR OLD.status <> 'live' OR NEW.valid_until IS DISTINCT FROM OLD.valid_until OR NEW.verified_on IS DISTINCT FROM OLD.verified_on) THEN
    IF NEW.verified_on IS NULL OR NEW.verified_on < current_date - public.benefitx_verification_window_days() THEN
      RAISE EXCEPTION 'Check this bank offer on the bank''s or brand''s page first: it has no check in the last % days', public.benefitx_verification_window_days()
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.valid_until IS NOT NULL AND NEW.valid_until < current_date THEN
      RAISE EXCEPTION 'This bank offer has already ended' USING ERRCODE = 'check_violation';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS benefitx_bank_offers_guard ON public.benefitx_bank_offers;
CREATE TRIGGER benefitx_bank_offers_guard BEFORE INSERT OR UPDATE ON public.benefitx_bank_offers FOR EACH ROW EXECUTE FUNCTION public.benefitx_bank_offers_guard();

-- Every change by the team goes in the audit log.
CREATE OR REPLACE FUNCTION public.benefitx_sales_bank_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_row jsonb := to_jsonb(CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END);
  v_entity text := CASE TG_TABLE_NAME WHEN 'benefitx_sales' THEN 'sale' WHEN 'benefitx_bank_offers' THEN 'bank_offer' ELSE 'sale_listing' END;
  v_id uuid := coalesce((v_row ->> 'id')::uuid, (v_row ->> 'sale_id')::uuid);
BEGIN
  IF auth.uid() IS NOT NULL THEN
    PERFORM public.benefitx_admin_log('benefitx.' || v_entity || '.' || lower(TG_OP), TG_TABLE_NAME, v_id,
            jsonb_strip_nulls(jsonb_build_object('name', v_row ->> 'name', 'title', v_row ->> 'title', 'status', v_row ->> 'status',
                                                 'is_live', v_row ->> 'is_live', 'listing_id', v_row ->> 'listing_id')));
  END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.benefitx_sales_bank_audit() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS benefitx_sales_audit ON public.benefitx_sales;
CREATE TRIGGER benefitx_sales_audit AFTER INSERT OR UPDATE OR DELETE ON public.benefitx_sales FOR EACH ROW EXECUTE FUNCTION public.benefitx_sales_bank_audit();
DROP TRIGGER IF EXISTS benefitx_sale_listings_audit ON public.benefitx_sale_listings;
CREATE TRIGGER benefitx_sale_listings_audit AFTER INSERT OR DELETE ON public.benefitx_sale_listings FOR EACH ROW EXECUTE FUNCTION public.benefitx_sales_bank_audit();
DROP TRIGGER IF EXISTS benefitx_bank_offers_audit ON public.benefitx_bank_offers;
CREATE TRIGGER benefitx_bank_offers_audit AFTER INSERT OR UPDATE OR DELETE ON public.benefitx_bank_offers FOR EACH ROW EXECUTE FUNCTION public.benefitx_sales_bank_audit();

-- ---------------------------------------------------------------- website: sales and bank offers
CREATE OR REPLACE FUNCTION public.benefitx_site_extras(p_key text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_today date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN jsonb_build_object(
    'today', v_today,
    'sales', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', s.id, 'slug', s.slug, 'name', s.name, 'summary', s.summary, 'details', s.details,
               'starts_on', s.starts_on, 'ends_on', s.ends_on,
               'listing_ids', (SELECT coalesce(jsonb_agg(sl.listing_id), '[]'::jsonb) FROM public.benefitx_sale_listings sl WHERE sl.sale_id = s.id))
             ORDER BY s.starts_on DESC), '[]'::jsonb)
      FROM public.benefitx_sales s
      WHERE s.is_live AND s.ends_on >= v_today - 400),
    'bank_offers', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', b.id, 'bank', b.bank, 'payment_type', b.payment_type, 'card_name', b.card_name, 'brand_name', b.brand_name,
               'category', b.category, 'title', b.title, 'discount_kind', b.discount_kind, 'discount_value', b.discount_value,
               'max_discount', b.max_discount, 'min_spend', b.min_spend, 'valid_from', b.valid_from, 'valid_until', b.valid_until,
               'how_to', b.how_to, 'terms', b.terms, 'source_url', b.source_url, 'sale_id', b.sale_id,
               'verified_on', b.verified_on, 'verified_by_agent', coalesce(b.verified_by = 'agent', false))
             ORDER BY b.bank, b.brand_name, b.discount_value DESC), '[]'::jsonb)
      FROM public.benefitx_bank_offers b
      WHERE b.status = 'live'
        AND (b.valid_until IS NULL OR b.valid_until >= v_today)
        AND b.verified_on >= current_date - public.benefitx_verification_window_days()));
END;
$$;

-- ---------------------------------------------------------------- website: show the code of an offer open to everyone
CREATE OR REPLACE FUNCTION public.benefitx_site_public_reveal(p_key text, p_listing uuid, p_visitor text, p_session_hash text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_listing public.benefitx_listings%ROWTYPE;
  r         public.rewards%ROWTYPE;
  v_member  uuid;
  v_recent  integer;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_visitor IS NULL OR p_visitor !~ '^[0-9a-f]{16,64}$' THEN RETURN jsonb_build_object('status', 'invalid'); END IF;

  SELECT * INTO v_listing FROM public.benefitx_listings WHERE id = p_listing;
  IF NOT FOUND OR v_listing.audience <> 'public' THEN RETURN jsonb_build_object('status', 'not_found'); END IF;
  SELECT * INTO r FROM public.rewards WHERE id = v_listing.offer_id;

  IF v_listing.status <> 'live' OR r.status IS DISTINCT FROM 'active'::public.reward_status
     OR (r.valid_until IS NOT NULL AND r.valid_until <= now())
     OR v_listing.verified_on IS NULL
     OR v_listing.verified_on < current_date - public.benefitx_verification_window_days() THEN
    RETURN jsonb_build_object('status', 'not_live');
  END IF;
  -- One-time codes are never handed out without a verified person behind them.
  IF r.coupon_type = 'unique'::public.coupon_type THEN RETURN jsonb_build_object('status', 'needs_sign_in'); END IF;
  IF coalesce(btrim(r.generic_coupon_code), '') = '' AND coalesce(btrim(r.redemption_link), '') = '' THEN
    RETURN jsonb_build_object('status', 'not_live');
  END IF;

  SELECT count(*) INTO v_recent FROM public.benefitx_events
  WHERE visitor = p_visitor AND type = 'public_reveal' AND created_at > now() - interval '1 hour';
  IF v_recent >= 40 THEN RETURN jsonb_build_object('status', 'slow_down'); END IF;

  INSERT INTO public.benefitx_events (type, path, listing_id, visitor) VALUES ('public_reveal', '/offers', v_listing.id, p_visitor);

  -- A signed-in employee gets it under My offers too, so they can say whether it worked.
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NOT NULL THEN
    INSERT INTO public.benefitx_claims (listing_id, member_id) VALUES (v_listing.id, v_member) ON CONFLICT (listing_id, member_id) DO NOTHING;
  END IF;

  RETURN jsonb_build_object('status', 'ok',
    'code', nullif(btrim(r.generic_coupon_code), ''), 'redemption_link', nullif(btrim(r.redemption_link), ''),
    'steps', r.steps_to_redeem, 'saved_to_my_offers', v_member IS NOT NULL);
END;
$$;

-- ---------------------------------------------------------------- website: a click through to a bank offer's source page
CREATE OR REPLACE FUNCTION public.benefitx_site_bank_click(p_key text, p_offer uuid, p_visitor text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_url text;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT source_url INTO v_url FROM public.benefitx_bank_offers
  WHERE id = p_offer AND status = 'live' AND (valid_until IS NULL OR valid_until >= (now() AT TIME ZONE 'Asia/Kolkata')::date);
  IF v_url IS NULL THEN RETURN NULL; END IF;
  IF p_visitor ~ '^[0-9a-f]{16,64}$' AND (SELECT count(*) FROM public.benefitx_events WHERE visitor = p_visitor AND type = 'bank_click' AND created_at > now() - interval '1 hour') < 60 THEN
    INSERT INTO public.benefitx_events (type, path, visitor) VALUES ('bank_click', left('/bank-offers/' || p_offer::text, 300), p_visitor);
  END IF;
  RETURN v_url;
END;
$$;

-- ---------------------------------------------------------------- admin: what each public offer, sale and bank offer brought
CREATE OR REPLACE FUNCTION public.benefitx_admin_public_report(p_days integer DEFAULT 30)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_since timestamptz := now() - make_interval(days => greatest(1, least(coalesce(p_days, 30), 365)));
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN jsonb_build_object(
    'reveals', (SELECT coalesce(jsonb_object_agg(listing_id, n), '{}'::jsonb)
                FROM (SELECT listing_id, count(*) n FROM public.benefitx_events WHERE type = 'public_reveal' AND created_at >= v_since GROUP BY listing_id) x),
    'bank_clicks', (SELECT coalesce(jsonb_object_agg(id, n), '{}'::jsonb)
                    FROM (SELECT substring(path from '/bank-offers/(.*)$') id, count(*) n FROM public.benefitx_events
                          WHERE type = 'bank_click' AND created_at >= v_since GROUP BY 1) x WHERE id IS NOT NULL));
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_site_extras(text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_public_reveal(text, uuid, text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_bank_click(text, uuid, text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_extras(text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_public_reveal(text, uuid, text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_bank_click(text, uuid, text) TO anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_public_report(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_public_report(integer) TO authenticated;
NOTIFY pgrst, 'reload schema';
