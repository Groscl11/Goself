-- BenefitX cashback groundwork
-- ---------------------------------------------------------------------------
-- Affiliate cashback, ready for real networks to be plugged in later:
--   networks        an affiliate network (or "manual" / "demo"), and how the site talks to it
--   programmes      one brand on one network: the tracking link and the cashback rate shown to members
--   clicks          every "Shop with cashback" press by a signed-in member. click_id is random and
--                   unguessable; it is the only thing sent to the network (as its sub-ID).
--   transactions    what the network reports back: pending -> confirmed -> paid (as BenefitX points), or rejected
--   txn events      the audit trail of every status change
--
-- Cashback is paid only as BenefitX points, through the existing benefitx_points ledger
-- (new reason 'cashback', one ledger row per transaction at most). No bank payouts or withdrawals.
--
-- Everything is closed (RLS on, no policies, no grants). The website uses benefitx_site_* functions
-- that check the private site key; the dashboard uses benefitx_admin_* functions that check is_admin().
-- The site checks a network's postback secret or signature itself (env vars) before calling RewardHub.
-- Purely additive: new tables and functions, and one wider CHECK on benefitx_points.reason.
-- ---------------------------------------------------------------------------

INSERT INTO public.benefitx_settings (name, value) VALUES ('cashback_points_per_rupee', '1') ON CONFLICT (name) DO NOTHING;

-- The points ledger learns one new reason. Same list as before plus 'cashback'.
ALTER TABLE public.benefitx_points DROP CONSTRAINT IF EXISTS benefitx_points_reason_check;
ALTER TABLE public.benefitx_points ADD CONSTRAINT benefitx_points_reason_check
  CHECK (reason IN ('invite','milestone','redeem','refund','adjust','cashback'));
-- A cashback transaction can be paid once, ever.
CREATE UNIQUE INDEX IF NOT EXISTS uq_benefitx_points_cashback ON public.benefitx_points (ref_id) WHERE reason = 'cashback';

CREATE TABLE IF NOT EXISTS public.benefitx_cb_networks (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug          text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND length(slug) <= 40),
  name          text NOT NULL CHECK (length(btrim(name)) BETWEEN 2 AND 60),
  -- Which adapter in the site's lib/cashback/ handles it ("manual", "demo", later e.g. "cuelinks").
  adapter       text NOT NULL CHECK (adapter ~ '^[a-z0-9_]{2,30}$'),
  -- Postbacks from this network are accepted only when this is on AND its secret is set on the site.
  postback_on   boolean NOT NULL DEFAULT false,
  is_demo       boolean NOT NULL DEFAULT false,
  is_active     boolean NOT NULL DEFAULT true,
  notes         text CHECK (notes IS NULL OR length(notes) <= 500),
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.benefitx_cb_programmes (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id    uuid NOT NULL REFERENCES public.benefitx_cb_networks(id) ON DELETE RESTRICT,
  brand_name    text NOT NULL CHECK (length(btrim(brand_name)) BETWEEN 2 AND 80),
  brand_slug    text NOT NULL CHECK (brand_slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND length(brand_slug) <= 80),
  -- The network's tracking link with {click_id} where the network wants the sub-ID.
  -- https only; a demo network may instead use the site's own /cashback/demo page.
  tracking_url  text NOT NULL CHECK (length(tracking_url) <= 1000 AND tracking_url !~ '\s'
                                     AND (tracking_url ~ '^https://[a-z0-9.-]+\.[a-z]{2,}(/|\?)' OR tracking_url ~ '^/cashback/demo/\{click_id\}$')
                                     AND tracking_url LIKE '%{click_id}%'),
  -- What members are told they get: a percent of the order or a flat amount, as points.
  rate_type     text NOT NULL CHECK (rate_type IN ('percent','flat')),
  rate_value    numeric(10,2) NOT NULL CHECK (rate_value > 0 AND rate_value <= 100000),
  rate_upto     boolean NOT NULL DEFAULT false,
  valid_from    date NOT NULL DEFAULT current_date,
  valid_until   date,
  terms         text CHECK (terms IS NULL OR length(terms) <= 1500),
  is_active     boolean NOT NULL DEFAULT true,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CHECK (rate_type = 'flat' OR rate_value <= 100),
  CHECK (valid_until IS NULL OR valid_until >= valid_from),
  UNIQUE (network_id, brand_slug)
);
CREATE INDEX IF NOT EXISTS idx_benefitx_cb_programmes_brand ON public.benefitx_cb_programmes (brand_slug);

CREATE TABLE IF NOT EXISTS public.benefitx_cb_clicks (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  -- 32 lowercase hex characters (128 random bits). Sent to the network as the sub-ID. Never an email or member id.
  click_id      text NOT NULL UNIQUE CHECK (click_id ~ '^[0-9a-f]{32}$'),
  member_id     uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  programme_id  uuid NOT NULL REFERENCES public.benefitx_cb_programmes(id) ON DELETE CASCADE,
  visitor       text CHECK (visitor IS NULL OR length(visitor) <= 64),
  created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_benefitx_cb_clicks_member ON public.benefitx_cb_clicks (member_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_benefitx_cb_clicks_programme ON public.benefitx_cb_clicks (programme_id, created_at DESC);

CREATE TABLE IF NOT EXISTS public.benefitx_cb_transactions (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  network_id      uuid NOT NULL REFERENCES public.benefitx_cb_networks(id) ON DELETE RESTRICT,
  -- The network's own id for the order/conversion. (network, id) is unique: replays change nothing.
  network_txn_id  text NOT NULL CHECK (network_txn_id ~ '^[A-Za-z0-9._:-]{1,100}$'),
  click_id        text REFERENCES public.benefitx_cb_clicks(click_id) ON DELETE SET NULL,
  member_id       uuid REFERENCES public.benefitx_members(id) ON DELETE SET NULL,
  programme_id    uuid REFERENCES public.benefitx_cb_programmes(id) ON DELETE SET NULL,
  brand_name      text CHECK (brand_name IS NULL OR length(brand_name) <= 80),
  order_amount    numeric(12,2) CHECK (order_amount IS NULL OR order_amount BETWEEN 0 AND 10000000),
  -- What the network pays BenefitX. Admin-only; never shown on the site.
  commission      numeric(12,2) CHECK (commission IS NULL OR commission BETWEEN 0 AND 10000000),
  points          integer NOT NULL DEFAULT 0 CHECK (points BETWEEN 0 AND 1000000),
  status          text NOT NULL CHECK (status IN ('pending','confirmed','paid','rejected')),
  status_note     text CHECK (status_note IS NULL OR length(status_note) <= 300),
  source          text NOT NULL CHECK (source IN ('postback','manual','csv','demo')),
  occurred_at     timestamptz NOT NULL DEFAULT now(),
  confirmed_at    timestamptz,
  paid_at         timestamptz,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (network_id, network_txn_id),
  CHECK (status <> 'paid' OR (member_id IS NOT NULL AND paid_at IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS idx_benefitx_cb_txn_member ON public.benefitx_cb_transactions (member_id, occurred_at DESC);
CREATE INDEX IF NOT EXISTS idx_benefitx_cb_txn_status ON public.benefitx_cb_transactions (status, occurred_at DESC);
CREATE INDEX IF NOT EXISTS idx_benefitx_cb_txn_click ON public.benefitx_cb_transactions (click_id);
CREATE INDEX IF NOT EXISTS idx_benefitx_cb_txn_programme ON public.benefitx_cb_transactions (programme_id);

CREATE TABLE IF NOT EXISTS public.benefitx_cb_txn_events (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  transaction_id uuid NOT NULL REFERENCES public.benefitx_cb_transactions(id) ON DELETE CASCADE,
  from_status    text,
  to_status      text NOT NULL,
  points         integer,
  actor          text NOT NULL CHECK (actor IN ('network','admin','system')),
  actor_user     uuid,
  source         text,
  note           text CHECK (note IS NULL OR length(note) <= 300),
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_benefitx_cb_events_txn ON public.benefitx_cb_txn_events (transaction_id, created_at);

-- Postbacks received, for the team to see that a network is talking to us. Outcome only, no payload.
CREATE TABLE IF NOT EXISTS public.benefitx_cb_postback_log (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  network_id  uuid REFERENCES public.benefitx_cb_networks(id) ON DELETE CASCADE,
  outcome     text NOT NULL CHECK (length(outcome) <= 40),
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_benefitx_cb_postback_log ON public.benefitx_cb_postback_log (network_id, created_at DESC);

ALTER TABLE public.benefitx_cb_networks      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_cb_programmes    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_cb_clicks        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_cb_transactions  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_cb_txn_events    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_cb_postback_log  ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_cb_networks, public.benefitx_cb_programmes, public.benefitx_cb_clicks,
              public.benefitx_cb_transactions, public.benefitx_cb_txn_events, public.benefitx_cb_postback_log
  FROM PUBLIC, anon, authenticated;

-- updated_at, and an admin_audit_log row for every change to networks and programmes.
CREATE OR REPLACE FUNCTION public.benefitx_cb_config_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r jsonb := to_jsonb(CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END);
BEGIN
  IF TG_OP = 'UPDATE' THEN NEW.updated_at := now(); END IF;
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), CASE WHEN auth.uid() IS NULL THEN 'system' ELSE 'admin' END,
          'benefitx.cashback.' || TG_ARGV[0] || '.' || CASE TG_OP WHEN 'INSERT' THEN 'added' WHEN 'UPDATE' THEN 'edited' ELSE 'removed' END,
          TG_TABLE_NAME, (r->>'id')::uuid, r - 'tracking_url' - 'notes' - 'terms');
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS benefitx_cb_networks_audit ON public.benefitx_cb_networks;
CREATE TRIGGER benefitx_cb_networks_audit BEFORE INSERT OR UPDATE OR DELETE ON public.benefitx_cb_networks
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_cb_config_audit('network');
DROP TRIGGER IF EXISTS benefitx_cb_programmes_audit ON public.benefitx_cb_programmes;
CREATE TRIGGER benefitx_cb_programmes_audit BEFORE INSERT OR UPDATE OR DELETE ON public.benefitx_cb_programmes
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_cb_config_audit('programme');

-- Internal helpers ----------------------------------------------------------

CREATE OR REPLACE FUNCTION public.benefitx_cb_points_per_rupee()
RETURNS numeric LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT coalesce((SELECT CASE WHEN value ~ '^[0-9]{1,4}(\.[0-9]{1,2})?$' THEN value::numeric END
                   FROM public.benefitx_settings WHERE name = 'cashback_points_per_rupee'), 1);
$$;

-- Points a member earns for an order on a programme: percent of the order, or a flat amount, times points per rupee.
CREATE OR REPLACE FUNCTION public.benefitx_cb_points_for(p_programme uuid, p_amount numeric)
RETURNS integer LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT least(1000000, greatest(0, floor(
           CASE WHEN p.rate_type = 'flat' THEN p.rate_value ELSE coalesce(p_amount, 0) * p.rate_value / 100 END
           * public.benefitx_cb_points_per_rupee())))::integer
  FROM public.benefitx_cb_programmes p WHERE p.id = p_programme;
$$;

-- Programmes members can use today.
CREATE OR REPLACE FUNCTION public.benefitx_cb_live_programmes()
RETURNS SETOF public.benefitx_cb_programmes LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p.* FROM public.benefitx_cb_programmes p JOIN public.benefitx_cb_networks n ON n.id = p.network_id
  WHERE p.is_active AND n.is_active AND p.valid_from <= current_date AND (p.valid_until IS NULL OR p.valid_until >= current_date);
$$;

-- Record one conversion. The single place where transactions are created and moved along.
-- Idempotent: the same (network, network_txn_id) with the same status changes nothing.
-- Allowed moves: new -> pending|confirmed|rejected; pending -> confirmed|rejected; confirmed -> rejected (a network
-- reversal before points were paid). Paid is final: a later network reversal is only noted for the team.
-- Returns one word: created, updated, unchanged, paid_already, not_allowed, invalid.
CREATE OR REPLACE FUNCTION public.benefitx_cb_record(
  p_network uuid, p_txn text, p_click text, p_status text, p_amount numeric, p_commission numeric,
  p_points integer, p_occurred timestamptz, p_source text, p_actor text, p_note text DEFAULT NULL,
  p_member uuid DEFAULT NULL, p_programme uuid DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_t      public.benefitx_cb_transactions%ROWTYPE;
  v_click  public.benefitx_cb_clicks%ROWTYPE;
  v_member uuid := p_member;
  v_prog   uuid := p_programme;
  v_points integer;
  v_brand  text;
  v_note   text := nullif(left(btrim(coalesce(p_note, '')), 300), '');
BEGIN
  IF p_network IS NULL OR p_txn IS NULL OR p_txn !~ '^[A-Za-z0-9._:-]{1,100}$'
     OR p_status NOT IN ('pending','confirmed','rejected')
     OR (p_amount IS NOT NULL AND (p_amount < 0 OR p_amount > 10000000))
     OR (p_commission IS NOT NULL AND (p_commission < 0 OR p_commission > 10000000))
     OR (p_points IS NOT NULL AND (p_points < 0 OR p_points > 1000000))
     OR (p_click IS NOT NULL AND p_click !~ '^[0-9a-f]{32}$') THEN
    RETURN 'invalid';
  END IF;

  IF p_click IS NOT NULL THEN
    SELECT * INTO v_click FROM public.benefitx_cb_clicks WHERE click_id = p_click;
    IF FOUND THEN
      -- The click must have been for a programme on this same network.
      IF NOT EXISTS (SELECT 1 FROM public.benefitx_cb_programmes WHERE id = v_click.programme_id AND network_id = p_network) THEN
        RETURN 'invalid';
      END IF;
      v_member := v_click.member_id; v_prog := v_click.programme_id;
    END IF;
  END IF;
  IF v_prog IS NOT NULL THEN SELECT brand_name INTO v_brand FROM public.benefitx_cb_programmes WHERE id = v_prog; END IF;

  SELECT * INTO v_t FROM public.benefitx_cb_transactions WHERE network_id = p_network AND network_txn_id = p_txn FOR UPDATE;

  IF NOT FOUND THEN
    v_points := coalesce(p_points, CASE WHEN v_prog IS NOT NULL THEN public.benefitx_cb_points_for(v_prog, p_amount) END, 0);
    INSERT INTO public.benefitx_cb_transactions (network_id, network_txn_id, click_id, member_id, programme_id, brand_name,
      order_amount, commission, points, status, status_note, source, occurred_at, confirmed_at)
    VALUES (p_network, p_txn, CASE WHEN v_click.id IS NOT NULL THEN p_click END, v_member, v_prog, v_brand,
      p_amount, p_commission, v_points, p_status, v_note, p_source, coalesce(least(p_occurred, now()), now()),
      CASE WHEN p_status = 'confirmed' THEN now() END)
    RETURNING * INTO v_t;
    INSERT INTO public.benefitx_cb_txn_events (transaction_id, from_status, to_status, points, actor, actor_user, source, note)
    VALUES (v_t.id, NULL, p_status, v_points, p_actor, auth.uid(), p_source,
            coalesce(v_note, CASE WHEN p_click IS NOT NULL AND v_click.id IS NULL THEN 'Click id not found' END));
    RETURN 'created';
  END IF;

  IF v_t.status = 'paid' THEN
    IF p_status = 'rejected' THEN
      INSERT INTO public.benefitx_cb_txn_events (transaction_id, from_status, to_status, actor, actor_user, source, note)
      VALUES (v_t.id, 'paid', 'paid', p_actor, auth.uid(), p_source, 'Network reported rejected after points were paid: check by hand');
    END IF;
    RETURN 'paid_already';
  END IF;

  IF v_t.status = p_status THEN
    -- Same status again. While pending, a corrected amount may still update the points.
    IF v_t.status = 'pending' AND p_amount IS NOT NULL AND p_amount IS DISTINCT FROM v_t.order_amount THEN
      v_points := coalesce(p_points, CASE WHEN v_t.programme_id IS NOT NULL THEN public.benefitx_cb_points_for(v_t.programme_id, p_amount) END, v_t.points);
      UPDATE public.benefitx_cb_transactions SET order_amount = p_amount, commission = coalesce(p_commission, commission),
        points = v_points, updated_at = now() WHERE id = v_t.id;
      INSERT INTO public.benefitx_cb_txn_events (transaction_id, from_status, to_status, points, actor, actor_user, source, note)
      VALUES (v_t.id, 'pending', 'pending', v_points, p_actor, auth.uid(), p_source, 'Amount changed');
      RETURN 'updated';
    END IF;
    RETURN 'unchanged';
  END IF;

  IF NOT ((v_t.status = 'pending' AND p_status IN ('confirmed','rejected')) OR (v_t.status = 'confirmed' AND p_status = 'rejected')) THEN
    RETURN 'not_allowed';
  END IF;

  v_points := coalesce(p_points, CASE WHEN p_amount IS NOT NULL AND v_t.programme_id IS NOT NULL
                                      THEN public.benefitx_cb_points_for(v_t.programme_id, p_amount) END, v_t.points);
  UPDATE public.benefitx_cb_transactions SET
    status = p_status, status_note = coalesce(v_note, status_note),
    order_amount = coalesce(p_amount, order_amount), commission = coalesce(p_commission, commission), points = v_points,
    confirmed_at = CASE WHEN p_status = 'confirmed' THEN now() ELSE confirmed_at END, updated_at = now()
  WHERE id = v_t.id;
  INSERT INTO public.benefitx_cb_txn_events (transaction_id, from_status, to_status, points, actor, actor_user, source, note)
  VALUES (v_t.id, v_t.status, p_status, v_points, p_actor, auth.uid(), p_source, v_note);
  RETURN 'updated';
END $$;

-- Pay a confirmed transaction as points. Exactly one ledger row per transaction (unique index above).
CREATE OR REPLACE FUNCTION public.benefitx_cb_pay(p_txn uuid, p_note text DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_t public.benefitx_cb_transactions%ROWTYPE;
BEGIN
  SELECT * INTO v_t FROM public.benefitx_cb_transactions WHERE id = p_txn FOR UPDATE;
  IF NOT FOUND THEN RETURN 'not_found'; END IF;
  IF v_t.status = 'paid' THEN RETURN 'paid_already'; END IF;
  IF v_t.status <> 'confirmed' THEN RETURN 'not_confirmed'; END IF;
  IF v_t.member_id IS NULL THEN RETURN 'no_member'; END IF;
  IF v_t.points > 0 THEN
    INSERT INTO public.benefitx_points (member_id, delta, reason, ref_id, note)
    VALUES (v_t.member_id, v_t.points, 'cashback', v_t.id, left('Cashback' || coalesce(': ' || v_t.brand_name, ''), 300))
    ON CONFLICT DO NOTHING;
  END IF;
  UPDATE public.benefitx_cb_transactions SET status = 'paid', paid_at = now(), updated_at = now() WHERE id = v_t.id;
  INSERT INTO public.benefitx_cb_txn_events (transaction_id, from_status, to_status, points, actor, actor_user, source, note)
  VALUES (v_t.id, 'confirmed', 'paid', v_t.points, 'admin', auth.uid(), 'manual', nullif(left(btrim(coalesce(p_note, '')), 300), ''));
  RETURN 'paid';
END $$;

-- Website functions (site key) -----------------------------------------------

-- Live programmes for brand pages, the JSON feed, MCP and llms.txt. No tracking links, no network names.
CREATE OR REPLACE FUNCTION public.benefitx_site_cb_programmes(p_key text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id, 'brand', p.brand_name, 'slug', p.brand_slug, 'rate_type', p.rate_type, 'rate_value', p.rate_value,
      'upto', p.rate_upto, 'valid_until', p.valid_until, 'terms', p.terms, 'demo', n.is_demo,
      'points_per_rupee', public.benefitx_cb_points_per_rupee()) ORDER BY p.brand_name), '[]'::jsonb)
    FROM public.benefitx_cb_live_programmes() p JOIN public.benefitx_cb_networks n ON n.id = p.network_id);
END $$;

-- A signed-in member pressed "Shop with cashback". Records a click and returns where to send them.
-- {status: signin} when not signed in, {status: gone} when the programme is not live, {status: busy} past
-- 40 clicks an hour, else {status: ok, url, click_id}. The member is identified only through the session.
CREATE OR REPLACE FUNCTION public.benefitx_site_cb_go(p_key text, p_session_hash text, p_programme uuid, p_visitor text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_member uuid;
  v_url    text;
  v_click  text;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT tracking_url INTO v_url FROM public.benefitx_cb_live_programmes() WHERE id = p_programme;
  IF v_url IS NULL THEN RETURN jsonb_build_object('status', 'gone'); END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'signin'); END IF;
  IF (SELECT count(*) FROM public.benefitx_cb_clicks WHERE member_id = v_member AND created_at > now() - interval '1 hour') >= 40 THEN
    RETURN jsonb_build_object('status', 'busy');
  END IF;
  v_click := encode(extensions.gen_random_bytes(16), 'hex');
  INSERT INTO public.benefitx_cb_clicks (click_id, member_id, programme_id, visitor)
  VALUES (v_click, v_member, p_programme, nullif(left(coalesce(p_visitor, ''), 64), ''));
  RETURN jsonb_build_object('status', 'ok', 'click_id', v_click, 'url', replace(v_url, '{click_id}', v_click));
END $$;

-- A member's own cashback: totals in points and the last 50 transactions. Never commission or network ids.
CREATE OR REPLACE FUNCTION public.benefitx_site_cb_mine(p_key text, p_session_hash text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_member uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN NULL; END IF;
  RETURN jsonb_build_object(
    'pending',   (SELECT coalesce(sum(points), 0) FROM public.benefitx_cb_transactions WHERE member_id = v_member AND status = 'pending'),
    'confirmed', (SELECT coalesce(sum(points), 0) FROM public.benefitx_cb_transactions WHERE member_id = v_member AND status = 'confirmed'),
    'paid',      (SELECT coalesce(sum(points), 0) FROM public.benefitx_cb_transactions WHERE member_id = v_member AND status = 'paid'),
    'balance',   public.benefitx_points_balance(v_member),
    'trips',     (SELECT count(*) FROM public.benefitx_cb_clicks WHERE member_id = v_member AND created_at > now() - interval '30 days'),
    'items', (SELECT coalesce(jsonb_agg(x ORDER BY x->>'at' DESC), '[]'::jsonb) FROM (
      SELECT jsonb_build_object('brand', coalesce(t.brand_name, 'Order'), 'status', t.status, 'points', t.points,
                                'amount', t.order_amount, 'at', t.occurred_at, 'note', CASE WHEN t.status = 'rejected' THEN t.status_note END) AS x
      FROM public.benefitx_cb_transactions t WHERE t.member_id = v_member ORDER BY t.occurred_at DESC LIMIT 50) s));
END $$;

-- A network's postback, already checked by the site (secret or signature). Only for an active network with
-- postbacks switched on. Returns the outcome word from benefitx_cb_record, or 'off' / 'invalid'.
CREATE OR REPLACE FUNCTION public.benefitx_site_cb_postback(
  p_key text, p_network text, p_txn text, p_click text, p_status text, p_amount numeric, p_commission numeric, p_occurred timestamptz DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_net public.benefitx_cb_networks%ROWTYPE;
  v_out text;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO v_net FROM public.benefitx_cb_networks WHERE slug = p_network;
  IF NOT FOUND OR NOT v_net.is_active OR NOT v_net.postback_on THEN RETURN 'off'; END IF;
  -- Keep the log small: at most 5,000 rows an hour per network are written.
  v_out := public.benefitx_cb_record(v_net.id, p_txn, p_click, p_status, p_amount, p_commission, NULL, p_occurred,
                                     CASE WHEN v_net.is_demo THEN 'demo' ELSE 'postback' END, 'network');
  IF (SELECT count(*) FROM public.benefitx_cb_postback_log WHERE network_id = v_net.id AND created_at > now() - interval '1 hour') < 5000 THEN
    INSERT INTO public.benefitx_cb_postback_log (network_id, outcome) VALUES (v_net.id, v_out);
  END IF;
  DELETE FROM public.benefitx_cb_postback_log WHERE created_at < now() - interval '90 days';
  RETURN v_out;
END $$;

-- Admin functions (is_admin) ---------------------------------------------------

CREATE OR REPLACE FUNCTION public.benefitx_cb_admin_check()
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_cb_networks()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_cb_admin_check();
  RETURN jsonb_build_object(
    'points_per_rupee', public.benefitx_cb_points_per_rupee(),
    'networks', (SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', n.id, 'slug', n.slug, 'name', n.name, 'adapter', n.adapter, 'postback_on', n.postback_on, 'is_demo', n.is_demo,
      'is_active', n.is_active, 'notes', n.notes, 'updated_at', n.updated_at,
      'programmes', (SELECT count(*) FROM public.benefitx_cb_programmes p WHERE p.network_id = n.id),
      'pending', (SELECT count(*) FROM public.benefitx_cb_transactions t WHERE t.network_id = n.id AND t.status = 'pending'),
      'postbacks_24h', (SELECT count(*) FROM public.benefitx_cb_postback_log l WHERE l.network_id = n.id AND l.created_at > now() - interval '24 hours'),
      'last_postback', (SELECT max(created_at) FROM public.benefitx_cb_postback_log l WHERE l.network_id = n.id)
    ) ORDER BY n.name), '[]'::jsonb) FROM public.benefitx_cb_networks n));
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_cb_network_save(
  p_id uuid, p_slug text, p_name text, p_adapter text, p_postback_on boolean, p_is_demo boolean, p_active boolean, p_notes text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid;
BEGIN
  PERFORM public.benefitx_cb_admin_check();
  IF p_id IS NULL THEN
    INSERT INTO public.benefitx_cb_networks (slug, name, adapter, postback_on, is_demo, is_active, notes)
    VALUES (lower(btrim(p_slug)), btrim(p_name), lower(btrim(p_adapter)), coalesce(p_postback_on, false), coalesce(p_is_demo, false),
            coalesce(p_active, true), nullif(btrim(coalesce(p_notes, '')), ''))
    RETURNING id INTO v_id;
  ELSE
    UPDATE public.benefitx_cb_networks SET slug = lower(btrim(p_slug)), name = btrim(p_name), adapter = lower(btrim(p_adapter)),
      postback_on = coalesce(p_postback_on, false), is_demo = coalesce(p_is_demo, false), is_active = coalesce(p_active, true),
      notes = nullif(btrim(coalesce(p_notes, '')), '')
    WHERE id = p_id RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'That network no longer exists.' USING ERRCODE = 'no_data_found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_cb_settings(p_points_per_rupee numeric)
RETURNS numeric LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_cb_admin_check();
  IF p_points_per_rupee IS NULL OR p_points_per_rupee <= 0 OR p_points_per_rupee > 1000 THEN
    RAISE EXCEPTION 'Points per rupee must be more than 0 and at most 1000.' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO public.benefitx_settings (name, value) VALUES ('cashback_points_per_rupee', round(p_points_per_rupee, 2)::text)
  ON CONFLICT (name) DO UPDATE SET value = EXCLUDED.value;
  PERFORM public.benefitx_admin_log('benefitx.cashback.settings', 'benefitx_settings', NULL, jsonb_build_object('points_per_rupee', p_points_per_rupee));
  RETURN public.benefitx_cb_points_per_rupee();
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_cb_programmes()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_cb_admin_check();
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', p.id, 'network_id', p.network_id, 'network', n.name, 'network_demo', n.is_demo, 'brand_name', p.brand_name, 'brand_slug', p.brand_slug,
      'tracking_url', p.tracking_url, 'rate_type', p.rate_type, 'rate_value', p.rate_value, 'rate_upto', p.rate_upto,
      'valid_from', p.valid_from, 'valid_until', p.valid_until, 'terms', p.terms, 'is_active', p.is_active,
      'live', EXISTS (SELECT 1 FROM public.benefitx_cb_live_programmes() l WHERE l.id = p.id),
      'clicks_30d', (SELECT count(*) FROM public.benefitx_cb_clicks c WHERE c.programme_id = p.id AND c.created_at > now() - interval '30 days'),
      'txns', (SELECT count(*) FROM public.benefitx_cb_transactions t WHERE t.programme_id = p.id)
    ) ORDER BY p.brand_name, n.name), '[]'::jsonb)
    FROM public.benefitx_cb_programmes p JOIN public.benefitx_cb_networks n ON n.id = p.network_id);
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_cb_programme_save(
  p_id uuid, p_network uuid, p_brand text, p_tracking_url text, p_rate_type text, p_rate_value numeric, p_upto boolean,
  p_from date, p_until date, p_terms text, p_active boolean)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid; v_demo boolean;
BEGIN
  PERFORM public.benefitx_cb_admin_check();
  SELECT is_demo INTO v_demo FROM public.benefitx_cb_networks WHERE id = p_network;
  IF v_demo IS NULL THEN RAISE EXCEPTION 'Pick a network.' USING ERRCODE = 'check_violation'; END IF;
  IF btrim(coalesce(p_tracking_url, '')) LIKE '/%' AND NOT v_demo THEN
    RAISE EXCEPTION 'Only a demo network can use the site''s demo page.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO public.benefitx_cb_programmes (network_id, brand_name, brand_slug, tracking_url, rate_type, rate_value, rate_upto, valid_from, valid_until, terms, is_active)
    VALUES (p_network, btrim(p_brand), public.benefitx_slug(p_brand), btrim(p_tracking_url), p_rate_type, p_rate_value, coalesce(p_upto, false),
            coalesce(p_from, current_date), p_until, nullif(btrim(coalesce(p_terms, '')), ''), coalesce(p_active, true))
    RETURNING id INTO v_id;
  ELSE
    UPDATE public.benefitx_cb_programmes SET network_id = p_network, brand_name = btrim(p_brand), brand_slug = public.benefitx_slug(p_brand),
      tracking_url = btrim(p_tracking_url), rate_type = p_rate_type, rate_value = p_rate_value, rate_upto = coalesce(p_upto, false),
      valid_from = coalesce(p_from, valid_from), valid_until = p_until, terms = nullif(btrim(coalesce(p_terms, '')), ''), is_active = coalesce(p_active, true)
    WHERE id = p_id RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'That programme no longer exists.' USING ERRCODE = 'no_data_found'; END IF;
  END IF;
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_cb_transactions(p_status text DEFAULT NULL, p_limit integer DEFAULT 200)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_cb_admin_check();
  RETURN jsonb_build_object(
    'counts', (SELECT coalesce(jsonb_object_agg(status, n), '{}'::jsonb) FROM (SELECT status, count(*) n FROM public.benefitx_cb_transactions GROUP BY status) s),
    'points', (SELECT coalesce(jsonb_object_agg(status, n), '{}'::jsonb) FROM (SELECT status, sum(points) n FROM public.benefitx_cb_transactions GROUP BY status) s),
    'items', (SELECT coalesce(jsonb_agg(x ORDER BY (x->>'occurred_at') DESC), '[]'::jsonb) FROM (
      SELECT jsonb_build_object('id', t.id, 'network', n.name, 'network_demo', n.is_demo, 'network_txn_id', t.network_txn_id, 'click_id', t.click_id,
        'member_email', m.email, 'brand_name', t.brand_name, 'order_amount', t.order_amount, 'commission', t.commission, 'points', t.points,
        'status', t.status, 'status_note', t.status_note, 'source', t.source, 'occurred_at', t.occurred_at,
        'confirmed_at', t.confirmed_at, 'paid_at', t.paid_at) AS x
      FROM public.benefitx_cb_transactions t JOIN public.benefitx_cb_networks n ON n.id = t.network_id
      LEFT JOIN public.benefitx_members m ON m.id = t.member_id
      WHERE p_status IS NULL OR t.status = p_status
      ORDER BY t.occurred_at DESC LIMIT least(greatest(coalesce(p_limit, 200), 1), 1000)) s));
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_cb_txn_events(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_cb_admin_check();
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('from', e.from_status, 'to', e.to_status, 'points', e.points, 'actor', e.actor,
      'by', u.email, 'source', e.source, 'note', e.note, 'at', e.created_at) ORDER BY e.created_at, e.id), '[]'::jsonb)
    FROM public.benefitx_cb_txn_events e LEFT JOIN public.profiles u ON u.id = e.actor_user WHERE e.transaction_id = p_id);
END $$;

-- Confirm, reject or pay one transaction. Paying credits the member's points once.
CREATE OR REPLACE FUNCTION public.benefitx_admin_cb_txn_set(p_id uuid, p_action text, p_note text DEFAULT NULL, p_points integer DEFAULT NULL)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_t public.benefitx_cb_transactions%ROWTYPE; v_out text;
BEGIN
  PERFORM public.benefitx_cb_admin_check();
  SELECT * INTO v_t FROM public.benefitx_cb_transactions WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'That transaction no longer exists.' USING ERRCODE = 'no_data_found'; END IF;
  IF p_action = 'reject' AND length(btrim(coalesce(p_note, ''))) < 3 THEN
    RAISE EXCEPTION 'Give a reason; the member sees it.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_action IN ('confirm','reject') THEN
    v_out := public.benefitx_cb_record(v_t.network_id, v_t.network_txn_id, NULL, CASE p_action WHEN 'confirm' THEN 'confirmed' ELSE 'rejected' END,
                                       NULL, NULL, p_points, NULL, 'manual', 'admin', p_note);
  ELSIF p_action = 'pay' THEN
    v_out := public.benefitx_cb_pay(p_id, p_note);
  ELSE
    RAISE EXCEPTION 'Unknown action.' USING ERRCODE = 'check_violation';
  END IF;
  PERFORM public.benefitx_admin_log('benefitx.cashback.txn.' || p_action, 'benefitx_cb_transactions', p_id, jsonb_build_object('outcome', v_out, 'note', p_note));
  RETURN v_out;
END $$;

-- Pay every confirmed transaction that has a member. Returns how many were paid.
CREATE OR REPLACE FUNCTION public.benefitx_admin_cb_pay_confirmed()
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r record; v_n integer := 0;
BEGIN
  PERFORM public.benefitx_cb_admin_check();
  FOR r IN SELECT id FROM public.benefitx_cb_transactions WHERE status = 'confirmed' AND member_id IS NOT NULL ORDER BY occurred_at LOOP
    IF public.benefitx_cb_pay(r.id, 'Paid with all confirmed') = 'paid' THEN v_n := v_n + 1; END IF;
  END LOOP;
  PERFORM public.benefitx_admin_log('benefitx.cashback.txn.pay_all', 'benefitx_cb_transactions', NULL, jsonb_build_object('paid', v_n));
  RETURN v_n;
END $$;

-- Manual entry and CSV import (manual adapter). p_rows is an array of objects:
--   {txn, click?, email?, status, amount?, commission?, points?, date?, note?}
-- A row finds its member by click id, or by the verified member's email when there is no click.
-- Returns counts per outcome and the first 20 problems with their row number. At most 2,000 rows.
CREATE OR REPLACE FUNCTION public.benefitx_admin_cb_import(p_network uuid, p_rows jsonb, p_source text DEFAULT 'csv')
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r jsonb; i integer := 0; v_out text; v_member uuid; v_prog uuid; v_brand text;
  v_counts jsonb := '{}'::jsonb; v_problems jsonb := '[]'::jsonb;
  v_amount numeric; v_commission numeric; v_points integer; v_date timestamptz;
BEGIN
  PERFORM public.benefitx_cb_admin_check();
  IF NOT EXISTS (SELECT 1 FROM public.benefitx_cb_networks WHERE id = p_network) THEN
    RAISE EXCEPTION 'Pick a network.' USING ERRCODE = 'check_violation';
  END IF;
  IF jsonb_typeof(p_rows) <> 'array' OR jsonb_array_length(p_rows) = 0 OR jsonb_array_length(p_rows) > 2000 THEN
    RAISE EXCEPTION 'Give between 1 and 2,000 rows.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_source NOT IN ('csv','manual') THEN p_source := 'csv'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    i := i + 1; v_member := NULL; v_prog := NULL;
    BEGIN
      v_amount := nullif(r->>'amount', '')::numeric;
      v_commission := nullif(r->>'commission', '')::numeric;
      v_points := nullif(r->>'points', '')::integer;
      v_date := nullif(r->>'date', '')::timestamptz;
    EXCEPTION WHEN others THEN
      v_counts := jsonb_set(v_counts, '{invalid}', to_jsonb(coalesce((v_counts->>'invalid')::int, 0) + 1));
      IF jsonb_array_length(v_problems) < 20 THEN v_problems := v_problems || jsonb_build_object('row', i, 'problem', 'A number or date could not be read'); END IF;
      CONTINUE;
    END;
    IF nullif(r->>'click', '') IS NULL AND nullif(r->>'email', '') IS NOT NULL THEN
      SELECT id INTO v_member FROM public.benefitx_members WHERE email = lower(btrim(r->>'email')) AND verified_at IS NOT NULL;
      IF v_member IS NULL THEN
        v_counts := jsonb_set(v_counts, '{invalid}', to_jsonb(coalesce((v_counts->>'invalid')::int, 0) + 1));
        IF jsonb_array_length(v_problems) < 20 THEN v_problems := v_problems || jsonb_build_object('row', i, 'problem', 'No verified member has that email'); END IF;
        CONTINUE;
      END IF;
      v_brand := nullif(btrim(coalesce(r->>'brand', '')), '');
      IF v_brand IS NOT NULL THEN
        SELECT id INTO v_prog FROM public.benefitx_cb_programmes WHERE network_id = p_network AND brand_slug = public.benefitx_slug(v_brand);
      END IF;
    END IF;
    v_out := public.benefitx_cb_record(p_network, btrim(coalesce(r->>'txn', '')), nullif(lower(btrim(coalesce(r->>'click', ''))), ''),
                                       lower(btrim(coalesce(r->>'status', 'pending'))), v_amount, v_commission, v_points, v_date,
                                       p_source, 'admin', r->>'note', v_member, v_prog);
    v_counts := jsonb_set(v_counts, ARRAY[v_out], to_jsonb(coalesce((v_counts->>v_out)::int, 0) + 1));
    IF v_out IN ('invalid','not_allowed') AND jsonb_array_length(v_problems) < 20 THEN
      v_problems := v_problems || jsonb_build_object('row', i, 'problem',
        CASE v_out WHEN 'invalid' THEN 'Check the transaction id, status (pending, confirmed, rejected), click id and numbers'
                   ELSE 'That status change is not allowed (for example rejected back to pending)' END);
    END IF;
  END LOOP;
  PERFORM public.benefitx_admin_log('benefitx.cashback.import', 'benefitx_cb_networks', p_network, jsonb_build_object('rows', i, 'counts', v_counts));
  RETURN jsonb_build_object('rows', i, 'counts', v_counts, 'problems', v_problems);
END $$;

-- Grants: internal helpers for nobody, site functions for anon (they check the site key), admin functions for signed-in users (they check is_admin).
REVOKE ALL ON FUNCTION public.benefitx_cb_config_audit() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_cb_points_per_rupee() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_cb_points_for(uuid, numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_cb_live_programmes() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_cb_record(uuid, text, text, text, numeric, numeric, integer, timestamptz, text, text, text, uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_cb_pay(uuid, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_cb_admin_check() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.benefitx_site_cb_programmes(text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_cb_go(text, text, uuid, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_cb_mine(text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_cb_postback(text, text, text, text, text, numeric, numeric, timestamptz) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_cb_programmes(text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_cb_go(text, text, uuid, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_cb_mine(text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_cb_postback(text, text, text, text, text, numeric, numeric, timestamptz) TO anon;

REVOKE ALL ON FUNCTION public.benefitx_admin_cb_networks() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_cb_network_save(uuid, text, text, text, boolean, boolean, boolean, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_cb_settings(numeric) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_cb_programmes() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_cb_programme_save(uuid, uuid, text, text, text, numeric, boolean, date, date, text, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_cb_transactions(text, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_cb_txn_events(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_cb_txn_set(uuid, text, text, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_cb_pay_confirmed() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_cb_import(uuid, jsonb, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_cb_networks() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_cb_network_save(uuid, text, text, text, boolean, boolean, boolean, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_cb_settings(numeric) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_cb_programmes() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_cb_programme_save(uuid, uuid, text, text, text, numeric, boolean, date, date, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_cb_transactions(text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_cb_txn_events(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_cb_txn_set(uuid, text, text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_cb_pay_confirmed() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_cb_import(uuid, jsonb, text) TO authenticated;
