-- BenefitX gift card store (model 2)
-- ---------------------------------------------------------------------------
-- BenefitX sells gift cards itself. A verified employee pays with points, with money
-- (Razorpay, handled by the website), or a mix, under rules the team sets:
--   gs_open              0/1   the store is open
--   gs_money_on          0/1   money payments are accepted
--   gs_points_per_rupee  how many points equal Rs 1
--   gs_max_points_pct    the largest share of a price that points may cover (a product can override)
--   gs_month_cap         the most face value one person may buy in a calendar month
-- Codes are uploaded by the team for now (an API supplier comes later). The codes table has no
-- grants and no policies: a code leaves the database only inside benefitx_site_gs_orders, to the
-- member who bought it. Admin screens see counts, never codes.
-- The website verifies Razorpay's signature before it calls benefitx_site_gs_paid; this side then
-- checks the amount and delivers. A payment that cannot be delivered is marked "refund_due".
-- All amounts are whole rupees.
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.benefitx_gs_products (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug             text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND length(slug) <= 60),
  brand            text NOT NULL CHECK (length(btrim(brand)) BETWEEN 2 AND 80),
  category         text NOT NULL DEFAULT 'shopping' CHECK (category IN ('shopping','travel','food','electronics','health','finance','other')),
  about            text CHECK (about IS NULL OR length(about) <= 400),
  how_to_use       text CHECK (how_to_use IS NULL OR length(how_to_use) <= 600),
  terms            text CHECK (terms IS NULL OR length(terms) <= 800),
  validity_months  integer CHECK (validity_months IS NULL OR validity_months BETWEEN 1 AND 120),
  pay_with         text NOT NULL DEFAULT 'both' CHECK (pay_with IN ('both','points','money')),
  max_points_pct   integer CHECK (max_points_pct IS NULL OR max_points_pct BETWEEN 0 AND 100),
  per_member_month integer NOT NULL DEFAULT 5 CHECK (per_member_month BETWEEN 1 AND 100),
  is_active        boolean NOT NULL DEFAULT true,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.benefitx_gs_denoms (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  product_id uuid NOT NULL REFERENCES public.benefitx_gs_products(id) ON DELETE CASCADE,
  face_value integer NOT NULL CHECK (face_value BETWEEN 10 AND 100000),
  price      integer NOT NULL CHECK (price >= 1),
  is_active  boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (product_id, face_value),
  CHECK (price <= face_value)
);

CREATE TABLE IF NOT EXISTS public.benefitx_gs_orders (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  member_id    uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE RESTRICT,
  denom_id     uuid NOT NULL REFERENCES public.benefitx_gs_denoms(id) ON DELETE RESTRICT,
  brand        text NOT NULL,
  face_value   integer NOT NULL,
  price        integer NOT NULL,
  points_used  integer NOT NULL DEFAULT 0 CHECK (points_used >= 0),
  points_worth integer NOT NULL DEFAULT 0 CHECK (points_worth >= 0),
  amount_due   integer NOT NULL CHECK (amount_due >= 0),
  status       text NOT NULL CHECK (status IN ('awaiting_payment','delivered','expired','cancelled','refund_due','refunded')),
  pay_ref      text UNIQUE,
  payment_id   text UNIQUE,
  hold_until   timestamptz,
  paid_at      timestamptz,
  delivered_at timestamptz,
  note         text CHECK (note IS NULL OR length(note) <= 300),
  created_at   timestamptz NOT NULL DEFAULT now(),
  CHECK (price = points_worth + amount_due)
);
CREATE INDEX IF NOT EXISTS benefitx_gs_orders_member_idx ON public.benefitx_gs_orders (member_id, created_at DESC);
CREATE INDEX IF NOT EXISTS benefitx_gs_orders_open_idx ON public.benefitx_gs_orders (hold_until) WHERE status = 'awaiting_payment';

CREATE TABLE IF NOT EXISTS public.benefitx_gs_codes (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  denom_id   uuid NOT NULL REFERENCES public.benefitx_gs_denoms(id) ON DELETE RESTRICT,
  code       text NOT NULL,
  pin        text,
  expires_on date,
  status     text NOT NULL DEFAULT 'available' CHECK (status IN ('available','held','sold','void')),
  order_id   uuid REFERENCES public.benefitx_gs_orders(id) ON DELETE SET NULL,
  added_by   uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (denom_id, code)
);
CREATE INDEX IF NOT EXISTS benefitx_gs_codes_pick_idx ON public.benefitx_gs_codes (denom_id, created_at) WHERE status = 'available';
CREATE INDEX IF NOT EXISTS benefitx_gs_codes_order_idx ON public.benefitx_gs_codes (order_id) WHERE order_id IS NOT NULL;

ALTER TABLE public.benefitx_gs_products ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_gs_denoms   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_gs_orders   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_gs_codes    ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_gs_products, public.benefitx_gs_denoms, public.benefitx_gs_orders, public.benefitx_gs_codes FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.benefitx_gs_products, public.benefitx_gs_denoms TO authenticated;
DROP POLICY IF EXISTS "Admins manage gift store products" ON public.benefitx_gs_products;
CREATE POLICY "Admins manage gift store products" ON public.benefitx_gs_products
  FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
DROP POLICY IF EXISTS "Admins manage gift store card values" ON public.benefitx_gs_denoms;
CREATE POLICY "Admins manage gift store card values" ON public.benefitx_gs_denoms
  FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
-- Orders and codes: no policies and no grants. Reached only through the functions below.

CREATE OR REPLACE FUNCTION public.benefitx_gs_touch()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF TG_OP <> 'DELETE' THEN NEW.updated_at := now(); END IF;
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), 'admin',
    'benefitx.giftstore.' || CASE TG_TABLE_NAME WHEN 'benefitx_gs_products' THEN 'product' ELSE 'card_value' END || '.' ||
      CASE TG_OP WHEN 'INSERT' THEN 'added' WHEN 'UPDATE' THEN 'edited' ELSE 'removed' END,
    TG_TABLE_NAME, CASE WHEN TG_OP = 'DELETE' THEN OLD.id ELSE NEW.id END,
    CASE WHEN TG_OP = 'DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END - 'about' - 'how_to_use' - 'terms');
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END;
$$;
DROP TRIGGER IF EXISTS trg_benefitx_gs_products_touch ON public.benefitx_gs_products;
CREATE TRIGGER trg_benefitx_gs_products_touch BEFORE INSERT OR UPDATE OR DELETE ON public.benefitx_gs_products
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_gs_touch();
DROP TRIGGER IF EXISTS trg_benefitx_gs_denoms_touch ON public.benefitx_gs_denoms;
CREATE TRIGGER trg_benefitx_gs_denoms_touch BEFORE INSERT OR UPDATE OR DELETE ON public.benefitx_gs_denoms
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_gs_touch();

-- ---------------------------------------------------------------- rules
CREATE OR REPLACE FUNCTION public.benefitx_gs_setting(p_name text, p_default integer)
RETURNS integer
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT coalesce((SELECT CASE WHEN value ~ '^[0-9]{1,9}$' THEN value::integer END FROM public.benefitx_settings WHERE name = p_name), p_default);
$$;

-- How many usable codes a card value has. A code within a week of its end date is not sold.
CREATE OR REPLACE FUNCTION public.benefitx_gs_stock(p_denom uuid)
RETURNS integer
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT count(*)::integer FROM public.benefitx_gs_codes
  WHERE denom_id = p_denom AND status = 'available' AND (expires_on IS NULL OR expires_on > current_date + 7);
$$;

-- Undo an unpaid order: the code goes back on the shelf and the points go back to the member.
CREATE OR REPLACE FUNCTION public.benefitx_gs_release(p_order uuid, p_status text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o public.benefitx_gs_orders%ROWTYPE;
BEGIN
  UPDATE public.benefitx_gs_orders SET status = p_status, hold_until = NULL
  WHERE id = p_order AND status = 'awaiting_payment' RETURNING * INTO o;
  IF NOT FOUND THEN RETURN; END IF;
  UPDATE public.benefitx_gs_codes SET status = 'available', order_id = NULL WHERE order_id = o.id AND status = 'held';
  IF o.points_used > 0 THEN
    INSERT INTO public.benefitx_points (member_id, delta, reason, ref_id, note) VALUES (o.member_id, o.points_used, 'refund', o.id, 'Gift card order not completed');
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_gs_sweep()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id uuid;
BEGIN
  FOR v_id IN SELECT id FROM public.benefitx_gs_orders WHERE status = 'awaiting_payment' AND hold_until < now() LIMIT 50 FOR UPDATE SKIP LOCKED LOOP
    PERFORM public.benefitx_gs_release(v_id, 'expired');
  END LOOP;
END;
$$;

-- ---------------------------------------------------------------- website: catalogue
CREATE OR REPLACE FUNCTION public.benefitx_site_gift_store(p_key text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_open boolean := public.benefitx_gs_setting('gs_open', 0) = 1;
  v_pct  integer := least(100, public.benefitx_gs_setting('gs_max_points_pct', 100));
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN jsonb_build_object(
    'open', v_open,
    'money_on', public.benefitx_gs_setting('gs_money_on', 0) = 1,
    'points_per_rupee', greatest(1, public.benefitx_gs_setting('gs_points_per_rupee', 1)),
    'month_cap', public.benefitx_gs_setting('gs_month_cap', 10000),
    'products', CASE WHEN NOT v_open THEN '[]'::jsonb ELSE (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
        'slug', p.slug, 'brand', p.brand, 'category', p.category, 'about', p.about, 'how_to_use', p.how_to_use, 'terms', p.terms,
        'validity_months', p.validity_months, 'pay_with', p.pay_with, 'per_member_month', p.per_member_month,
        'max_points_pct', CASE p.pay_with WHEN 'money' THEN 0 WHEN 'points' THEN 100 ELSE coalesce(p.max_points_pct, v_pct) END,
        'values', (SELECT jsonb_agg(jsonb_build_object('id', d.id, 'face_value', d.face_value, 'price', d.price,
                                     'in_stock', public.benefitx_gs_stock(d.id) > 0) ORDER BY d.face_value)
                   FROM public.benefitx_gs_denoms d WHERE d.product_id = p.id AND d.is_active)) ORDER BY p.brand), '[]'::jsonb)
      FROM public.benefitx_gs_products p
      WHERE p.is_active AND EXISTS (SELECT 1 FROM public.benefitx_gs_denoms d WHERE d.product_id = p.id AND d.is_active)) END);
END;
$$;

-- The signed-in member's side of the store: balance, what is left of this month's limit, and their orders.
-- This is the only place a gift card code leaves the database.
CREATE OR REPLACE FUNCTION public.benefitx_site_gs_orders(p_key text, p_session_hash text, p_with_codes boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN NULL; END IF;
  PERFORM public.benefitx_gs_sweep();
  RETURN jsonb_build_object(
    'points', public.benefitx_points_balance(v_member),
    'month_left', greatest(0, public.benefitx_gs_setting('gs_month_cap', 10000) - (
      SELECT coalesce(sum(face_value), 0) FROM public.benefitx_gs_orders
      WHERE member_id = v_member AND status IN ('awaiting_payment','delivered','refund_due')
        AND created_at >= date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata') AT TIME ZONE 'Asia/Kolkata')),
    'orders', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', o.id, 'brand', o.brand, 'face_value', o.face_value, 'price', o.price, 'points_used', o.points_used,
        'amount_due', o.amount_due, 'status', o.status, 'created_at', o.created_at, 'delivered_at', o.delivered_at,
        'slug', p.slug, 'how_to_use', p.how_to_use,
        'code', CASE WHEN p_with_codes AND o.status = 'delivered' THEN c.code END,
        'pin', CASE WHEN p_with_codes AND o.status = 'delivered' THEN c.pin END,
        'expires_on', CASE WHEN o.status = 'delivered' THEN c.expires_on END) ORDER BY o.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM public.benefitx_gs_orders WHERE member_id = v_member ORDER BY created_at DESC LIMIT 100) o
      JOIN public.benefitx_gs_denoms d ON d.id = o.denom_id
      JOIN public.benefitx_gs_products p ON p.id = d.product_id
      LEFT JOIN public.benefitx_gs_codes c ON c.order_id = o.id AND c.status = 'sold'));
END;
$$;

-- ---------------------------------------------------------------- website: buying
-- Start an order. Points are taken and one code is held straight away. If nothing is left to pay
-- the card is delivered at once; otherwise the order waits 20 minutes for the payment.
CREATE OR REPLACE FUNCTION public.benefitx_site_gs_checkout(p_key text, p_session_hash text, p_value uuid, p_points integer, p_money_ok boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member uuid;
  d        public.benefitx_gs_denoms%ROWTYPE;
  p        public.benefitx_gs_products%ROWTYPE;
  v_ppr    integer := greatest(1, public.benefitx_gs_setting('gs_points_per_rupee', 1));
  v_pct    integer;
  v_money  boolean;
  v_bal    integer;
  v_off    integer;
  v_due    integer;
  v_cap    integer := public.benefitx_gs_setting('gs_month_cap', 10000);
  v_month  timestamptz := date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata') AT TIME ZONE 'Asia/Kolkata';
  v_spent  integer;
  v_order  uuid;
  v_code   uuid;
  v_old    uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'signed_out'); END IF;
  IF public.benefitx_gs_setting('gs_open', 0) <> 1 THEN RETURN jsonb_build_object('status', 'closed'); END IF;

  -- One purchase at a time per member; the same lock the rewards store uses, so the balance cannot be spent twice.
  PERFORM pg_advisory_xact_lock(hashtextextended('bx-store:' || v_member::text, 0));
  PERFORM public.benefitx_gs_sweep();
  -- A new order replaces the member's unpaid one.
  FOR v_old IN SELECT id FROM public.benefitx_gs_orders WHERE member_id = v_member AND status = 'awaiting_payment' LOOP
    PERFORM public.benefitx_gs_release(v_old, 'cancelled');
  END LOOP;

  SELECT * INTO d FROM public.benefitx_gs_denoms WHERE id = p_value AND is_active;
  IF NOT FOUND THEN RETURN jsonb_build_object('status', 'not_found'); END IF;
  SELECT * INTO p FROM public.benefitx_gs_products WHERE id = d.product_id AND is_active;
  IF NOT FOUND THEN RETURN jsonb_build_object('status', 'not_found'); END IF;

  IF (SELECT count(*) FROM public.benefitx_gs_orders o JOIN public.benefitx_gs_denoms x ON x.id = o.denom_id
      WHERE o.member_id = v_member AND x.product_id = p.id AND o.status IN ('delivered','refund_due') AND o.created_at >= v_month) >= p.per_member_month THEN
    RETURN jsonb_build_object('status', 'limit', 'per_month', p.per_member_month);
  END IF;
  SELECT coalesce(sum(face_value), 0) INTO v_spent FROM public.benefitx_gs_orders
  WHERE member_id = v_member AND status IN ('delivered','refund_due') AND created_at >= v_month;
  IF v_spent + d.face_value > v_cap THEN
    RETURN jsonb_build_object('status', 'cap', 'left', greatest(0, v_cap - v_spent));
  END IF;

  v_money := coalesce(p_money_ok, false) AND public.benefitx_gs_setting('gs_money_on', 0) = 1 AND p.pay_with <> 'points';
  v_pct := CASE p.pay_with WHEN 'money' THEN 0 WHEN 'points' THEN 100
           ELSE coalesce(p.max_points_pct, least(100, public.benefitx_gs_setting('gs_max_points_pct', 100))) END;
  v_bal := public.benefitx_points_balance(v_member);
  v_off := least(greatest(coalesce(p_points, 0), 0) / v_ppr, (d.price * v_pct) / 100, greatest(v_bal, 0) / v_ppr, d.price);
  v_due := d.price - v_off;
  IF v_due > 0 AND NOT v_money THEN
    RETURN jsonb_build_object('status', CASE WHEN v_pct < 100 AND p.pay_with <> 'points' THEN 'money_off' ELSE 'need_points' END,
      'points_needed', d.price * v_ppr, 'points', v_bal);
  END IF;

  INSERT INTO public.benefitx_gs_orders (member_id, denom_id, brand, face_value, price, points_used, points_worth, amount_due, status, hold_until)
  VALUES (v_member, d.id, p.brand, d.face_value, d.price, v_off * v_ppr, v_off, v_due, 'awaiting_payment', now() + interval '20 minutes')
  RETURNING id INTO v_order;
  UPDATE public.benefitx_gs_codes c SET status = 'held', order_id = v_order
  WHERE c.id = (SELECT x.id FROM public.benefitx_gs_codes x
                WHERE x.denom_id = d.id AND x.status = 'available' AND (x.expires_on IS NULL OR x.expires_on > current_date + 7)
                ORDER BY x.expires_on NULLS LAST, x.created_at LIMIT 1 FOR UPDATE SKIP LOCKED)
  RETURNING c.id INTO v_code;
  IF v_code IS NULL THEN
    DELETE FROM public.benefitx_gs_orders WHERE id = v_order;
    RETURN jsonb_build_object('status', 'out_of_stock');
  END IF;
  IF v_off > 0 THEN
    INSERT INTO public.benefitx_points (member_id, delta, reason, ref_id, note) VALUES (v_member, -(v_off * v_ppr), 'redeem', v_order, 'Gift card: ' || left(p.brand, 60));
  END IF;

  IF v_due = 0 THEN
    UPDATE public.benefitx_gs_codes SET status = 'sold' WHERE id = v_code;
    UPDATE public.benefitx_gs_orders SET status = 'delivered', delivered_at = now(), hold_until = NULL WHERE id = v_order;
    RETURN jsonb_build_object('status', 'delivered', 'order', v_order, 'points_used', v_off * v_ppr);
  END IF;
  RETURN jsonb_build_object('status', 'pay', 'order', v_order, 'amount_due', v_due, 'points_used', v_off * v_ppr,
    'brand', p.brand, 'face_value', d.face_value);
END;
$$;

-- Record the payment provider's order reference on an unpaid order.
CREATE OR REPLACE FUNCTION public.benefitx_site_gs_attach(p_key text, p_session_hash text, p_order uuid, p_pay_ref text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL OR p_pay_ref IS NULL OR p_pay_ref !~ '^order_[A-Za-z0-9]{6,40}$' THEN RETURN false; END IF;
  UPDATE public.benefitx_gs_orders SET pay_ref = p_pay_ref
  WHERE id = p_order AND member_id = v_member AND status = 'awaiting_payment' AND pay_ref IS NULL;
  RETURN FOUND;
END;
$$;

-- The member gives up an unpaid order (or the payment window was closed).
CREATE OR REPLACE FUNCTION public.benefitx_site_gs_cancel(p_key text, p_session_hash text, p_order uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN false; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('bx-store:' || v_member::text, 0));
  IF NOT EXISTS (SELECT 1 FROM public.benefitx_gs_orders WHERE id = p_order AND member_id = v_member AND status = 'awaiting_payment') THEN RETURN false; END IF;
  PERFORM public.benefitx_gs_release(p_order, 'cancelled');
  RETURN true;
END;
$$;

-- A payment the website has already verified with the provider. Safe to call more than once.
-- If the card cannot be delivered (wrong amount, or the order lapsed and cannot be rebuilt) the
-- order becomes refund_due for the team to refund.
CREATE OR REPLACE FUNCTION public.benefitx_site_gs_paid(p_key text, p_pay_ref text, p_payment_id text, p_amount_paise integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o      public.benefitx_gs_orders%ROWTYPE;
  v_mem  uuid;
  v_code uuid;
  v_pay  text := CASE WHEN p_payment_id ~ '^pay_[A-Za-z0-9]{6,40}$' THEN p_payment_id END;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT member_id INTO v_mem FROM public.benefitx_gs_orders WHERE pay_ref = p_pay_ref;
  IF NOT FOUND THEN RETURN jsonb_build_object('status', 'not_found'); END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('bx-store:' || v_mem::text, 0));
  SELECT * INTO o FROM public.benefitx_gs_orders WHERE pay_ref = p_pay_ref FOR UPDATE;
  IF o.status IN ('delivered', 'refund_due', 'refunded') THEN
    RETURN jsonb_build_object('status', o.status, 'order', o.id);
  END IF;
  IF v_pay IS NOT NULL AND EXISTS (SELECT 1 FROM public.benefitx_gs_orders WHERE payment_id = v_pay AND id <> o.id) THEN
    RETURN jsonb_build_object('status', 'not_found');
  END IF;

  IF p_amount_paise IS DISTINCT FROM o.amount_due * 100 THEN
    PERFORM public.benefitx_gs_release(o.id, 'cancelled');
    UPDATE public.benefitx_gs_orders SET status = 'refund_due', payment_id = v_pay, paid_at = now(),
      note = 'Paid amount does not match the order. Refund the payment.' WHERE id = o.id;
    RETURN jsonb_build_object('status', 'refund_due', 'order', o.id);
  END IF;

  IF o.status = 'awaiting_payment' THEN
    UPDATE public.benefitx_gs_codes SET status = 'sold' WHERE order_id = o.id AND status = 'held' RETURNING id INTO v_code;
  ELSE
    -- The order lapsed before the payment arrived: the code and points were given back. Try to rebuild it.
    IF o.points_used = 0 OR public.benefitx_points_balance(o.member_id) >= o.points_used THEN
      UPDATE public.benefitx_gs_codes c SET status = 'sold', order_id = o.id
      WHERE c.id = (SELECT x.id FROM public.benefitx_gs_codes x
                    WHERE x.denom_id = o.denom_id AND x.status = 'available' AND (x.expires_on IS NULL OR x.expires_on > current_date + 7)
                    ORDER BY x.expires_on NULLS LAST, x.created_at LIMIT 1 FOR UPDATE SKIP LOCKED)
      RETURNING c.id INTO v_code;
      IF v_code IS NOT NULL AND o.points_used > 0 THEN
        INSERT INTO public.benefitx_points (member_id, delta, reason, ref_id, note) VALUES (o.member_id, -o.points_used, 'redeem', o.id, 'Gift card: ' || left(o.brand, 60));
      END IF;
    END IF;
  END IF;

  IF v_code IS NULL THEN
    UPDATE public.benefitx_gs_orders SET status = 'refund_due', payment_id = v_pay, paid_at = now(), hold_until = NULL,
      note = 'Paid, but the card could not be delivered. Refund the payment.' WHERE id = o.id;
    RETURN jsonb_build_object('status', 'refund_due', 'order', o.id);
  END IF;
  UPDATE public.benefitx_gs_orders SET status = 'delivered', payment_id = v_pay, paid_at = now(), delivered_at = now(), hold_until = NULL WHERE id = o.id;
  RETURN jsonb_build_object('status', 'delivered', 'order', o.id);
END;
$$;

-- ---------------------------------------------------------------- admin
CREATE OR REPLACE FUNCTION public.benefitx_admin_gs_settings(p_open boolean, p_money_on boolean, p_points_per_rupee integer, p_max_points_pct integer, p_month_cap integer)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_points_per_rupee IS NULL OR p_points_per_rupee NOT BETWEEN 1 AND 10000 THEN
    RAISE EXCEPTION 'Points for Rs 1 must be between 1 and 10,000.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_max_points_pct IS NULL OR p_max_points_pct NOT BETWEEN 0 AND 100 THEN
    RAISE EXCEPTION 'The share points can cover must be between 0 and 100%%.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_month_cap IS NULL OR p_month_cap NOT BETWEEN 100 AND 1000000 THEN
    RAISE EXCEPTION 'The monthly limit must be between Rs 100 and Rs 10,00,000.' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO public.benefitx_settings (name, value, updated_at) VALUES
    ('gs_open', CASE WHEN coalesce(p_open, false) THEN '1' ELSE '0' END, now()),
    ('gs_money_on', CASE WHEN coalesce(p_money_on, false) THEN '1' ELSE '0' END, now()),
    ('gs_points_per_rupee', p_points_per_rupee::text, now()),
    ('gs_max_points_pct', p_max_points_pct::text, now()),
    ('gs_month_cap', p_month_cap::text, now())
  ON CONFLICT (name) DO UPDATE SET value = EXCLUDED.value, updated_at = now();
  PERFORM public.benefitx_admin_log('benefitx.giftstore.rules', 'benefitx_settings', NULL, jsonb_build_object(
    'open', p_open, 'money_on', p_money_on, 'points_per_rupee', p_points_per_rupee, 'max_points_pct', p_max_points_pct, 'month_cap', p_month_cap));
END;
$$;

-- Add codes for one card value. p_codes is a list of {"code": "...", "pin": "..."}; pin is optional.
CREATE OR REPLACE FUNCTION public.benefitx_admin_gs_add_codes(p_value uuid, p_codes jsonb, p_expires date DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_sent  integer;
  v_good  integer;
  v_added integer;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.benefitx_gs_denoms WHERE id = p_value) THEN
    RAISE EXCEPTION 'Card value not found' USING ERRCODE = 'no_data_found';
  END IF;
  IF p_codes IS NULL OR jsonb_typeof(p_codes) <> 'array' OR jsonb_array_length(p_codes) = 0 THEN
    RAISE EXCEPTION 'Add at least one code.' USING ERRCODE = 'check_violation';
  END IF;
  v_sent := jsonb_array_length(p_codes);
  IF v_sent > 2000 THEN
    RAISE EXCEPTION 'Add at most 2,000 codes at a time.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_expires IS NOT NULL AND p_expires <= current_date + 7 THEN
    RAISE EXCEPTION 'Codes must be valid for more than a week from today.' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM 1 FROM public.benefitx_gs_denoms WHERE id = p_value FOR UPDATE;
  WITH parsed AS (
    SELECT DISTINCT ON (c) c, nullif(pn, '') AS pn
    FROM (SELECT btrim(coalesce(e->>'code', '')) AS c, btrim(coalesce(e->>'pin', '')) AS pn FROM jsonb_array_elements(p_codes) e) t
    WHERE c ~ '^[A-Za-z0-9][A-Za-z0-9-]{3,63}$' AND pn ~ '^[A-Za-z0-9]{0,32}$'
    ORDER BY c),
  ins AS (
    INSERT INTO public.benefitx_gs_codes (denom_id, code, pin, expires_on, added_by)
    SELECT p_value, c, pn, p_expires, auth.uid() FROM parsed
    ON CONFLICT (denom_id, code) DO NOTHING RETURNING 1)
  SELECT (SELECT count(*) FROM parsed), (SELECT count(*) FROM ins) INTO v_good, v_added;
  PERFORM public.benefitx_admin_log('benefitx.giftstore.codes_added', 'benefitx_gs_denoms', p_value, jsonb_build_object('added', v_added, 'sent', v_sent));
  RETURN jsonb_build_object('added', v_added, 'already_there', v_good - v_added, 'not_valid_or_repeated', v_sent - v_good,
    'in_stock', public.benefitx_gs_stock(p_value));
END;
$$;

-- Take unsold codes of one card value off the shelf (for example when a supplier recalls a batch).
CREATE OR REPLACE FUNCTION public.benefitx_admin_gs_void_stock(p_value uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_n integer;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  WITH u AS (UPDATE public.benefitx_gs_codes SET status = 'void' WHERE denom_id = p_value AND status = 'available' RETURNING 1)
  SELECT count(*) INTO v_n FROM u;
  PERFORM public.benefitx_admin_log('benefitx.giftstore.stock_removed', 'benefitx_gs_denoms', p_value, jsonb_build_object('removed', v_n));
  RETURN v_n;
END;
$$;

-- Close an order as refunded. For a paid order the team refunds the money at the payment provider first;
-- this records it, gives the points back and retires the code.
CREATE OR REPLACE FUNCTION public.benefitx_admin_gs_order_refunded(p_order uuid, p_note text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  o      public.benefitx_gs_orders%ROWTYPE;
  v_note text := nullif(left(btrim(coalesce(p_note, '')), 300), '');
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF v_note IS NULL OR length(v_note) < 3 THEN
    RAISE EXCEPTION 'Add a short note saying what was refunded.' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO o FROM public.benefitx_gs_orders WHERE id = p_order FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE = 'no_data_found'; END IF;
  IF o.status NOT IN ('delivered', 'refund_due') THEN
    RAISE EXCEPTION 'Only a delivered order, or one waiting for a refund, can be closed as refunded.' USING ERRCODE = 'check_violation';
  END IF;
  IF o.status = 'delivered' THEN
    UPDATE public.benefitx_gs_codes SET status = 'void' WHERE order_id = o.id AND status = 'sold';
    IF o.points_used > 0 THEN
      INSERT INTO public.benefitx_points (member_id, delta, reason, ref_id, note) VALUES (o.member_id, o.points_used, 'refund', o.id, 'Gift card order refunded');
    END IF;
  END IF;
  UPDATE public.benefitx_gs_orders SET status = 'refunded', note = v_note WHERE id = o.id;
  PERFORM public.benefitx_admin_log('benefitx.giftstore.order_refunded', 'benefitx_gs_orders', o.id, jsonb_build_object('from', o.status, 'amount', o.amount_due, 'points', o.points_used, 'note', v_note));
END;
$$;

-- Everything the admin screen needs besides the product tables: rules, stock counts, orders, totals. Never a code.
CREATE OR REPLACE FUNCTION public.benefitx_admin_gs_report()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  PERFORM public.benefitx_gs_sweep();
  RETURN jsonb_build_object(
    'rules', jsonb_build_object(
      'open', public.benefitx_gs_setting('gs_open', 0) = 1, 'money_on', public.benefitx_gs_setting('gs_money_on', 0) = 1,
      'points_per_rupee', greatest(1, public.benefitx_gs_setting('gs_points_per_rupee', 1)),
      'max_points_pct', least(100, public.benefitx_gs_setting('gs_max_points_pct', 100)),
      'month_cap', public.benefitx_gs_setting('gs_month_cap', 10000)),
    'stock', (
      SELECT coalesce(jsonb_object_agg(s.denom_id, jsonb_build_object('in_stock', s.in_stock, 'held', s.held, 'sold', s.sold, 'removed', s.removed, 'ending_soon', s.ending_soon)), '{}'::jsonb)
      FROM (SELECT denom_id,
              count(*) FILTER (WHERE status = 'available' AND (expires_on IS NULL OR expires_on > current_date + 7)) AS in_stock,
              count(*) FILTER (WHERE status = 'held') AS held, count(*) FILTER (WHERE status = 'sold') AS sold,
              count(*) FILTER (WHERE status = 'void') AS removed,
              count(*) FILTER (WHERE status = 'available' AND expires_on IS NOT NULL AND expires_on <= current_date + 30) AS ending_soon
            FROM public.benefitx_gs_codes GROUP BY denom_id) s),
    'totals', (
      SELECT jsonb_build_object(
        'delivered', count(*) FILTER (WHERE status = 'delivered'),
        'delivered_30d', count(*) FILTER (WHERE status = 'delivered' AND delivered_at > now() - interval '30 days'),
        'money', coalesce(sum(amount_due) FILTER (WHERE status = 'delivered'), 0),
        'points', coalesce(sum(points_used) FILTER (WHERE status = 'delivered'), 0),
        'face_value', coalesce(sum(face_value) FILTER (WHERE status = 'delivered'), 0),
        'refund_due', count(*) FILTER (WHERE status = 'refund_due'),
        'awaiting', count(*) FILTER (WHERE status = 'awaiting_payment'))
      FROM public.benefitx_gs_orders),
    'orders', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
        'id', o.id, 'created_at', o.created_at, 'email', m.email, 'brand', o.brand, 'face_value', o.face_value, 'price', o.price,
        'points_used', o.points_used, 'amount_due', o.amount_due, 'status', o.status, 'pay_ref', o.pay_ref, 'payment_id', o.payment_id,
        'note', o.note) ORDER BY (o.status = 'refund_due') DESC, o.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM public.benefitx_gs_orders ORDER BY (status = 'refund_due') DESC, created_at DESC LIMIT 300) o
      JOIN public.benefitx_members m ON m.id = o.member_id));
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_gs_touch() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_gs_setting(text, integer) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_gs_stock(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_gs_release(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_gs_sweep() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_gift_store(text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_gs_orders(text, text, boolean) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_gs_checkout(text, text, uuid, integer, boolean) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_gs_attach(text, text, uuid, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_gs_cancel(text, text, uuid) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_gs_paid(text, text, text, integer) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_gift_store(text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_gs_orders(text, text, boolean) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_gs_checkout(text, text, uuid, integer, boolean) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_gs_attach(text, text, uuid, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_gs_cancel(text, text, uuid) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_gs_paid(text, text, text, integer) TO anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_gs_settings(boolean, boolean, integer, integer, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_gs_add_codes(uuid, jsonb, date) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_gs_void_stock(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_gs_order_refunded(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_gs_report() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_gs_settings(boolean, boolean, integer, integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_gs_add_codes(uuid, jsonb, date) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_gs_void_stock(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_gs_order_refunded(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_gs_report() TO authenticated;
NOTIFY pgrst, 'reload schema';
