-- BenefitX rewards store, points and contests
-- ---------------------------------------------------------------------------
-- Three things an admin can switch on, separately or together:
--   1. Points: each credited invite earns points; a milestone can add a bonus.
--   2. Store: rewards an employee redeems. Each reward has a points cost (0 =
--      free) and, optionally, a number of verified colleagues needed to unlock
--      it. So a reward can be points-only, milestone-only, or both.
--   3. Contests: a dated leaderboard of invites with a stated prize.
--
-- A store reward is either a code from a RewardHub offer (issued at once, under
-- a row lock, exactly like an offer claim) or one the team sends by hand.
-- Points are a ledger: a balance is always the sum of its rows.
-- All tables are closed (RLS on, no policies, no grants); the website uses
-- site-key functions and the admin uses is_admin() functions.
-- ---------------------------------------------------------------------------

INSERT INTO public.benefitx_settings (name, value) VALUES ('points_per_invite', '0') ON CONFLICT (name) DO NOTHING;

ALTER TABLE public.benefitx_milestones ADD COLUMN IF NOT EXISTS bonus_points integer NOT NULL DEFAULT 0
  CHECK (bonus_points BETWEEN 0 AND 1000000);

CREATE TABLE IF NOT EXISTS public.benefitx_points (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  member_id  uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  delta      integer NOT NULL CHECK (delta <> 0 AND delta BETWEEN -10000000 AND 10000000),
  reason     text NOT NULL CHECK (reason IN ('invite','milestone','redeem','refund','adjust')),
  ref_id     uuid,
  note       text CHECK (note IS NULL OR length(note) <= 300),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_benefitx_points_member ON public.benefitx_points (member_id);

CREATE TABLE IF NOT EXISTS public.benefitx_store_items (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title          text NOT NULL CHECK (length(btrim(title)) BETWEEN 2 AND 80),
  description    text CHECK (description IS NULL OR length(description) <= 400),
  cost_points    integer NOT NULL DEFAULT 0 CHECK (cost_points BETWEEN 0 AND 10000000),
  unlock_invites integer NOT NULL DEFAULT 0 CHECK (unlock_invites BETWEEN 0 AND 10000),
  kind           text NOT NULL CHECK (kind IN ('code','manual')),
  offer_id       uuid REFERENCES public.rewards(id) ON DELETE RESTRICT,
  stock          integer CHECK (stock IS NULL OR stock BETWEEN 0 AND 1000000),
  per_member     integer NOT NULL DEFAULT 1 CHECK (per_member BETWEEN 1 AND 100),
  is_active      boolean NOT NULL DEFAULT true,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CHECK ((kind = 'code') = (offer_id IS NOT NULL))
);

CREATE TABLE IF NOT EXISTS public.benefitx_store_redemptions (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id       uuid NOT NULL REFERENCES public.benefitx_store_items(id) ON DELETE RESTRICT,
  member_id     uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  cost_points   integer NOT NULL CHECK (cost_points >= 0),
  offer_code_id uuid REFERENCES public.offer_codes(id) ON DELETE SET NULL,
  status        text NOT NULL CHECK (status IN ('issued','pending','sent','cancelled')),
  note          text CHECK (note IS NULL OR length(note) <= 300),
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_benefitx_redemptions_member ON public.benefitx_store_redemptions (member_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_benefitx_redemptions_item ON public.benefitx_store_redemptions (item_id);

CREATE TABLE IF NOT EXISTS public.benefitx_contests (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title      text NOT NULL CHECK (length(btrim(title)) BETWEEN 2 AND 80),
  prize      text NOT NULL CHECK (length(btrim(prize)) BETWEEN 2 AND 200),
  winners    integer NOT NULL DEFAULT 3 CHECK (winners BETWEEN 1 AND 100),
  starts_at  timestamptz NOT NULL,
  ends_at    timestamptz NOT NULL,
  is_active  boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at > starts_at)
);

ALTER TABLE public.benefitx_points            ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_store_items       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_store_redemptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_contests          ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_points, public.benefitx_store_items, public.benefitx_store_redemptions, public.benefitx_contests FROM PUBLIC, anon, authenticated;

-- Internal helpers --------------------------------------------------------

CREATE OR REPLACE FUNCTION public.benefitx_points_per_invite()
RETURNS integer
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT coalesce((SELECT CASE WHEN value ~ '^[0-9]{1,7}$' THEN value::integer END
                   FROM public.benefitx_settings WHERE name = 'points_per_invite'), 0);
$$;

CREATE OR REPLACE FUNCTION public.benefitx_points_balance(p_member uuid)
RETURNS integer
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT coalesce(sum(delta), 0)::integer FROM public.benefitx_points WHERE member_id = p_member;
$$;

-- Give a member every active milestone their invite count has reached, with
-- its bonus points. Safe to call repeatedly: an award is recorded once.
CREATE OR REPLACE FUNCTION public.benefitx_award_milestones(p_member uuid)
RETURNS void
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_count integer;
BEGIN
  SELECT count(*) INTO v_count FROM public.benefitx_referrals WHERE referrer_id = p_member;
  WITH won AS (
    INSERT INTO public.benefitx_milestone_awards (member_id, milestone_id)
    SELECT p_member, ms.id FROM public.benefitx_milestones ms
    WHERE ms.is_active AND ms.referrals_needed <= v_count
    ON CONFLICT (member_id, milestone_id) DO NOTHING
    RETURNING milestone_id)
  INSERT INTO public.benefitx_points (member_id, delta, reason, ref_id)
  SELECT p_member, ms.bonus_points, 'milestone', ms.id
  FROM won JOIN public.benefitx_milestones ms ON ms.id = won.milestone_id
  WHERE ms.bonus_points > 0;
END;
$$;

-- Sign-in step 2 again: the only change is that a credited invite now also
-- earns points and uses the shared milestone helper.
CREATE OR REPLACE FUNCTION public.benefitx_site_otp_verify(p_key text, p_email text, p_code_hash text, p_session_hash text, p_ref text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_email    text := lower(btrim(coalesce(p_email, '')));
  v_domain   text := split_part(lower(btrim(coalesce(p_email, ''))), '@', 2);
  v_otp      public.benefitx_otps%ROWTYPE;
  v_member   uuid;
  v_emp      uuid;
  v_first    boolean;
  v_referrer public.benefitx_members%ROWTYPE;
  v_ref      uuid;
  v_points   integer;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_session_hash IS NULL OR p_session_hash !~ '^[0-9a-f]{64}$' OR p_code_hash IS NULL THEN
    RETURN jsonb_build_object('status', 'invalid');
  END IF;

  SELECT * INTO v_otp FROM public.benefitx_otps
  WHERE email = v_email AND consumed_at IS NULL
  ORDER BY created_at DESC LIMIT 1 FOR UPDATE;

  IF NOT FOUND OR v_otp.expires_at <= now() THEN
    RETURN jsonb_build_object('status', 'expired');
  END IF;
  IF v_otp.attempts >= 5 THEN
    UPDATE public.benefitx_otps SET consumed_at = now() WHERE id = v_otp.id;
    RETURN jsonb_build_object('status', 'locked');
  END IF;
  IF v_otp.code_hash <> p_code_hash THEN
    UPDATE public.benefitx_otps SET attempts = attempts + 1 WHERE id = v_otp.id;
    RETURN jsonb_build_object('status', 'wrong', 'left', greatest(0, 4 - v_otp.attempts));
  END IF;

  UPDATE public.benefitx_otps SET consumed_at = now() WHERE id = v_otp.id;

  v_first := NOT EXISTS (SELECT 1 FROM public.benefitx_members WHERE email = v_email AND verified_at IS NOT NULL);

  SELECT e.id INTO v_emp FROM public.benefitx_employers e WHERE e.is_active AND v_domain = ANY (e.domains) LIMIT 1;
  INSERT INTO public.benefitx_members (email, domain, employer_id, verified_at)
  VALUES (v_email, v_domain, v_emp, now())
  ON CONFLICT (email) DO UPDATE SET verified_at = now(), employer_id = EXCLUDED.employer_id, domain = EXCLUDED.domain
  RETURNING id INTO v_member;

  INSERT INTO public.benefitx_sessions (member_id, token_hash, expires_at)
  VALUES (v_member, p_session_hash, now() + interval '30 days');
  DELETE FROM public.benefitx_sessions WHERE expires_at < now() - interval '7 days';

  INSERT INTO public.benefitx_events (type, path, visitor) VALUES ('verified', '/verify', v_otp.visitor);

  IF v_first AND p_ref IS NOT NULL AND p_ref ~ '^[A-HJ-NP-Z2-9]{8}$' THEN
    SELECT * INTO v_referrer FROM public.benefitx_members
    WHERE ref_code = p_ref AND verified_at IS NOT NULL AND id <> v_member FOR UPDATE;
    IF FOUND AND (SELECT count(*) FROM public.benefitx_referrals
                  WHERE referrer_id = v_referrer.id AND created_at > now() - interval '1 day') < 20 THEN
      INSERT INTO public.benefitx_referrals (referrer_id, referred_id, same_domain)
      VALUES (v_referrer.id, v_member, v_referrer.domain = v_domain)
      ON CONFLICT (referred_id) DO NOTHING
      RETURNING id INTO v_ref;
      IF v_ref IS NOT NULL THEN
        INSERT INTO public.benefitx_events (type, path, visitor) VALUES ('referral', '/verify', v_otp.visitor);
        v_points := public.benefitx_points_per_invite();
        IF v_points > 0 THEN
          INSERT INTO public.benefitx_points (member_id, delta, reason, ref_id) VALUES (v_referrer.id, v_points, 'invite', v_ref);
        END IF;
        PERFORM public.benefitx_award_milestones(v_referrer.id);
      END IF;
    END IF;
  END IF;

  RETURN jsonb_build_object('status', 'ok');
END;
$$;

-- The invite page now also shows the points balance and each milestone's bonus.
CREATE OR REPLACE FUNCTION public.benefitx_site_referral(p_key text, p_session_hash text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member uuid;
  v_code   text;
  v_count  integer;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN NULL; END IF;

  SELECT ref_code INTO v_code FROM public.benefitx_members WHERE id = v_member FOR UPDATE;
  IF v_code IS NULL THEN
    v_code := public.benefitx_new_ref_code();
    UPDATE public.benefitx_members SET ref_code = v_code WHERE id = v_member;
  END IF;
  SELECT count(*) INTO v_count FROM public.benefitx_referrals WHERE referrer_id = v_member;

  RETURN jsonb_build_object(
    'code', v_code,
    'count', v_count,
    'points', public.benefitx_points_balance(v_member),
    'points_per_invite', public.benefitx_points_per_invite(),
    'store_open', EXISTS (SELECT 1 FROM public.benefitx_store_items WHERE is_active),
    'milestones', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'needed', ms.referrals_needed, 'title', ms.title, 'reward', ms.reward, 'bonus', ms.bonus_points,
               'earned', a.id IS NOT NULL, 'given', a.fulfilled_at IS NOT NULL) ORDER BY ms.referrals_needed), '[]'::jsonb)
      FROM public.benefitx_milestones ms
      LEFT JOIN public.benefitx_milestone_awards a ON a.milestone_id = ms.id AND a.member_id = v_member
      WHERE ms.is_active OR a.id IS NOT NULL));
END;
$$;

-- Internal: how many of a store reward are left. NULL = no limit.
CREATE OR REPLACE FUNCTION public.benefitx_store_left(p_item uuid)
RETURNS integer
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT CASE
    WHEN i.kind = 'manual' THEN
      CASE WHEN i.stock IS NULL THEN NULL
           ELSE greatest(0, i.stock - (SELECT count(*) FROM public.benefitx_store_redemptions d WHERE d.item_id = i.id AND d.status <> 'cancelled'))::integer END
    WHEN r.status IS DISTINCT FROM 'active'::public.reward_status OR (r.valid_until IS NOT NULL AND r.valid_until <= now()) THEN 0
    WHEN r.coupon_type = 'unique'::public.coupon_type THEN
      (SELECT count(*) FROM public.offer_codes oc WHERE oc.offer_id = r.id AND oc.status = 'available'
         AND (oc.expires_at IS NULL OR oc.expires_at > now()))::integer
    WHEN coalesce(btrim(r.generic_coupon_code), '') = '' AND coalesce(btrim(r.redemption_link), '') = '' THEN 0
    ELSE NULL END
  FROM public.benefitx_store_items i LEFT JOIN public.rewards r ON r.id = i.offer_id
  WHERE i.id = p_item;
$$;

-- The store, live contests and (when signed in) the member's own balance,
-- redemptions and contest rank. Codes are returned only to their owner.
CREATE OR REPLACE FUNCTION public.benefitx_site_store(p_key text, p_session_hash text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member uuid;
  v_me     jsonb;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_session_hash IS NOT NULL THEN
    v_member := public.benefitx_session_member(p_session_hash);
  END IF;

  IF v_member IS NOT NULL THEN
    v_me := jsonb_build_object(
      'points', public.benefitx_points_balance(v_member),
      'invites', (SELECT count(*) FROM public.benefitx_referrals WHERE referrer_id = v_member),
      'redemptions', (
        SELECT coalesce(jsonb_agg(jsonb_build_object(
                 'id', d.id, 'title', i.title, 'cost', d.cost_points, 'status', d.status, 'created_at', d.created_at,
                 'code', CASE WHEN d.status = 'issued' THEN coalesce(oc.code, r.generic_coupon_code) END,
                 'redemption_link', CASE WHEN d.status = 'issued' THEN r.redemption_link END,
                 'expires_on', CASE WHEN d.status = 'issued' THEN (coalesce(oc.expires_at, r.valid_until) AT TIME ZONE 'Asia/Kolkata')::date END
               ) ORDER BY d.created_at DESC), '[]'::jsonb)
        FROM public.benefitx_store_redemptions d
        JOIN public.benefitx_store_items i ON i.id = d.item_id
        LEFT JOIN public.rewards r ON r.id = i.offer_id
        LEFT JOIN public.offer_codes oc ON oc.id = d.offer_code_id
        WHERE d.member_id = v_member));
  END IF;

  RETURN jsonb_build_object(
    'points_per_invite', public.benefitx_points_per_invite(),
    'me', v_me,
    'items', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', i.id, 'title', i.title, 'description', i.description, 'cost', i.cost_points,
               'unlock', i.unlock_invites, 'kind', i.kind, 'per_member', i.per_member,
               'left', public.benefitx_store_left(i.id),
               'mine', CASE WHEN v_member IS NULL THEN 0 ELSE
                 (SELECT count(*) FROM public.benefitx_store_redemptions d WHERE d.item_id = i.id AND d.member_id = v_member AND d.status <> 'cancelled') END
             ) ORDER BY i.unlock_invites, i.cost_points, i.created_at), '[]'::jsonb)
      FROM public.benefitx_store_items i WHERE i.is_active),
    'contests', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', c.id, 'title', c.title, 'prize', c.prize, 'winners', c.winners,
               'starts_at', c.starts_at, 'ends_at', c.ends_at,
               'state', CASE WHEN now() < c.starts_at THEN 'upcoming' WHEN now() >= c.ends_at THEN 'ended' ELSE 'live' END,
               'leaders', (
                 SELECT coalesce(jsonb_agg(jsonb_build_object(
                          'rank', b.rank, 'invites', b.invites, 'you', coalesce(b.member_id = v_member, false),
                          -- An initial and the employer's name only: never an address.
                          'label', upper(left(m.email, 1)) || '•••' || coalesce(' · ' || e.name, '')) ORDER BY b.rank), '[]'::jsonb)
                 FROM (SELECT r.referrer_id AS member_id, count(*) AS invites,
                              row_number() OVER (ORDER BY count(*) DESC, max(r.created_at)) AS rank
                       FROM public.benefitx_referrals r
                       WHERE r.created_at >= c.starts_at AND r.created_at < c.ends_at
                       GROUP BY r.referrer_id) b
                 JOIN public.benefitx_members m ON m.id = b.member_id
                 LEFT JOIN public.benefitx_employers e ON e.id = m.employer_id AND e.is_active
                 WHERE b.rank <= 10),
               'my_invites', CASE WHEN v_member IS NULL THEN NULL ELSE
                 (SELECT count(*) FROM public.benefitx_referrals r
                  WHERE r.referrer_id = v_member AND r.created_at >= c.starts_at AND r.created_at < c.ends_at) END,
               'my_rank', CASE WHEN v_member IS NULL THEN NULL ELSE
                 (SELECT b.rank FROM (SELECT r.referrer_id, row_number() OVER (ORDER BY count(*) DESC, max(r.created_at)) AS rank
                                      FROM public.benefitx_referrals r
                                      WHERE r.created_at >= c.starts_at AND r.created_at < c.ends_at
                                      GROUP BY r.referrer_id) b WHERE b.referrer_id = v_member) END
             ) ORDER BY c.ends_at), '[]'::jsonb)
      -- Upcoming and live contests, and ones that ended in the last 14 days.
      FROM public.benefitx_contests c WHERE c.is_active AND c.ends_at > now() - interval '14 days'));
END;
$$;

-- Redeem a store reward. Checks, in order: signed in, reward is on, unlocked,
-- under the per-person limit, in stock, enough points. Everything happens in
-- one transaction, so points are never taken without the reward being recorded.
CREATE OR REPLACE FUNCTION public.benefitx_site_store_redeem(p_key text, p_session_hash text, p_item uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member  uuid;
  i         public.benefitx_store_items%ROWTYPE;
  r         public.rewards%ROWTYPE;
  v_code_id uuid;
  v_code    text;
  v_exp     timestamptz;
  v_id      uuid;
  v_channel uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'signed_out'); END IF;

  -- One redemption at a time per member (protects the balance), then lock the reward (protects its stock).
  PERFORM pg_advisory_xact_lock(hashtextextended('bx-store:' || v_member::text, 0));
  SELECT * INTO i FROM public.benefitx_store_items WHERE id = p_item FOR UPDATE;
  IF NOT FOUND OR NOT i.is_active THEN RETURN jsonb_build_object('status', 'not_found'); END IF;

  IF (SELECT count(*) FROM public.benefitx_referrals WHERE referrer_id = v_member) < i.unlock_invites THEN
    RETURN jsonb_build_object('status', 'locked', 'needed', i.unlock_invites);
  END IF;
  IF (SELECT count(*) FROM public.benefitx_store_redemptions
      WHERE item_id = i.id AND member_id = v_member AND status <> 'cancelled') >= i.per_member THEN
    RETURN jsonb_build_object('status', 'limit');
  END IF;
  IF public.benefitx_store_left(i.id) = 0 THEN
    RETURN jsonb_build_object('status', 'out_of_stock');
  END IF;
  IF public.benefitx_points_balance(v_member) < i.cost_points THEN
    RETURN jsonb_build_object('status', 'points', 'cost', i.cost_points);
  END IF;

  IF i.kind = 'code' THEN
    SELECT * INTO r FROM public.rewards WHERE id = i.offer_id;
    IF r.coupon_type = 'unique'::public.coupon_type THEN
      SELECT id INTO v_channel FROM public.clients WHERE slug = 'benefitx';
      UPDATE public.offer_codes oc
      SET status = 'assigned', assigned_at = now(), assignment_channel = 'benefitx',
          distributed_by_client_id = v_channel, updated_at = now()
      WHERE oc.id = (
        SELECT cand.id FROM public.offer_codes cand
        WHERE cand.offer_id = r.id AND cand.status = 'available'
          AND (cand.expires_at IS NULL OR cand.expires_at > now())
        ORDER BY cand.created_at ASC LIMIT 1 FOR UPDATE SKIP LOCKED)
      RETURNING oc.id, oc.code, oc.expires_at INTO v_code_id, v_code, v_exp;
      IF v_code_id IS NULL THEN RETURN jsonb_build_object('status', 'out_of_stock'); END IF;
    END IF;
  END IF;

  INSERT INTO public.benefitx_store_redemptions (item_id, member_id, cost_points, offer_code_id, status)
  VALUES (i.id, v_member, i.cost_points, v_code_id, CASE WHEN i.kind = 'code' THEN 'issued' ELSE 'pending' END)
  RETURNING id INTO v_id;
  IF i.cost_points > 0 THEN
    INSERT INTO public.benefitx_points (member_id, delta, reason, ref_id) VALUES (v_member, -i.cost_points, 'redeem', v_id);
  END IF;

  RETURN jsonb_build_object('status', 'ok', 'kind', i.kind, 'title', i.title,
    'code', CASE WHEN i.kind = 'code' THEN coalesce(v_code, r.generic_coupon_code) END,
    'redemption_link', CASE WHEN i.kind = 'code' THEN r.redemption_link END,
    'expires_on', CASE WHEN i.kind = 'code' THEN (coalesce(v_exp, r.valid_until) AT TIME ZONE 'Asia/Kolkata')::date END,
    'points', public.benefitx_points_balance(v_member));
END;
$$;

-- Admin ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.benefitx_admin_log(p_action text, p_entity text, p_id uuid, p_meta jsonb)
RETURNS void
LANGUAGE sql
SET search_path = public
AS $$
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), 'admin', p_action, p_entity, p_id, p_meta);
$$;

-- Milestones gain bonus points. Replaces the 5-argument version.
DROP FUNCTION IF EXISTS public.benefitx_admin_milestone_save(uuid, integer, text, text, boolean);
CREATE OR REPLACE FUNCTION public.benefitx_admin_milestone_save(p_id uuid, p_needed integer, p_title text, p_reward text, p_active boolean DEFAULT true, p_bonus integer DEFAULT 0)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id uuid;
  m    record;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO public.benefitx_milestones (referrals_needed, title, reward, is_active, bonus_points)
    VALUES (p_needed, btrim(p_title), btrim(p_reward), coalesce(p_active, true), coalesce(p_bonus, 0))
    RETURNING id INTO v_id;
  ELSE
    -- Once someone has earned a milestone its number and bonus are fixed, so an award always means what it said.
    IF EXISTS (SELECT 1 FROM public.benefitx_milestone_awards WHERE milestone_id = p_id)
       AND EXISTS (SELECT 1 FROM public.benefitx_milestones WHERE id = p_id
                   AND (referrals_needed IS DISTINCT FROM p_needed OR bonus_points IS DISTINCT FROM coalesce(p_bonus, 0))) THEN
      RAISE EXCEPTION 'People have already earned this milestone, so its number and bonus points cannot change. Pause it and add a new one.' USING ERRCODE = 'check_violation';
    END IF;
    UPDATE public.benefitx_milestones
    SET referrals_needed = p_needed, title = btrim(p_title), reward = btrim(p_reward), is_active = coalesce(p_active, true),
        bonus_points = coalesce(p_bonus, 0), updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Milestone not found' USING ERRCODE = 'no_data_found'; END IF;
  END IF;

  IF coalesce(p_active, true) THEN
    FOR m IN SELECT referrer_id FROM public.benefitx_referrals GROUP BY referrer_id HAVING count(*) >= p_needed LOOP
      PERFORM public.benefitx_award_milestones(m.referrer_id);
    END LOOP;
  END IF;

  PERFORM public.benefitx_admin_log(CASE WHEN p_id IS NULL THEN 'benefitx.milestone.added' ELSE 'benefitx.milestone.edited' END,
    'benefitx_milestones', v_id, jsonb_build_object('needed', p_needed, 'title', btrim(p_title), 'reward', btrim(p_reward),
      'bonus_points', coalesce(p_bonus, 0), 'is_active', coalesce(p_active, true)));
  RETURN v_id;
END;
$$;

-- The referral report now carries each milestone's bonus.
CREATE OR REPLACE FUNCTION public.benefitx_admin_referral_report(p_days integer DEFAULT 30)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  since timestamptz := now() - make_interval(days => greatest(1, least(coalesce(p_days, 30), 365)));
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN jsonb_build_object(
    'points_per_invite', public.benefitx_points_per_invite(),
    'totals', jsonb_build_object(
      'clicks', (SELECT count(*) FROM public.benefitx_events WHERE type = 'ref_click' AND created_at >= since),
      'referrals', (SELECT count(*) FROM public.benefitx_referrals WHERE created_at >= since),
      'referrers', (SELECT count(DISTINCT referrer_id) FROM public.benefitx_referrals WHERE created_at >= since),
      'verified', (SELECT count(*) FROM public.benefitx_events WHERE type = 'verified' AND created_at >= since),
      'awards_open', (SELECT count(*) FROM public.benefitx_milestone_awards WHERE fulfilled_at IS NULL),
      'all_time', (SELECT count(*) FROM public.benefitx_referrals)),
    'milestones', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', ms.id, 'needed', ms.referrals_needed, 'title', ms.title, 'reward', ms.reward, 'bonus', ms.bonus_points, 'is_active', ms.is_active,
               'earned', (SELECT count(*) FROM public.benefitx_milestone_awards a WHERE a.milestone_id = ms.id),
               'given', (SELECT count(*) FROM public.benefitx_milestone_awards a WHERE a.milestone_id = ms.id AND a.fulfilled_at IS NOT NULL)
             ) ORDER BY ms.referrals_needed), '[]'::jsonb)
      FROM public.benefitx_milestones ms),
    'top', (
      SELECT coalesce(jsonb_agg(t.obj ORDER BY t.total DESC, t.last_at DESC), '[]'::jsonb)
      FROM (
        SELECT count(*) AS total, max(r.created_at) AS last_at, jsonb_build_object(
                 'member_id', m.id, 'email', m.email, 'employer', e.name,
                 'total', count(*), 'in_period', count(*) FILTER (WHERE r.created_at >= since),
                 'same_domain', count(*) FILTER (WHERE r.same_domain),
                 'domains', (SELECT count(DISTINCT rm.domain) FROM public.benefitx_referrals r2
                             JOIN public.benefitx_members rm ON rm.id = r2.referred_id WHERE r2.referrer_id = m.id),
                 'points', public.benefitx_points_balance(m.id),
                 'last_at', max(r.created_at)) AS obj
        FROM public.benefitx_referrals r
        JOIN public.benefitx_members m ON m.id = r.referrer_id
        LEFT JOIN public.benefitx_employers e ON e.id = m.employer_id
        GROUP BY m.id, m.email, e.name
        ORDER BY count(*) DESC, max(r.created_at) DESC
        LIMIT 100) t),
    'awards', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', a.id, 'email', m.email, 'title', ms.title, 'reward', ms.reward, 'needed', ms.referrals_needed,
               'earned_at', a.earned_at, 'fulfilled_at', a.fulfilled_at, 'note', a.fulfilled_note
             ) ORDER BY (a.fulfilled_at IS NOT NULL), a.earned_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM public.benefitx_milestone_awards ORDER BY (fulfilled_at IS NOT NULL), earned_at DESC LIMIT 200) a
      JOIN public.benefitx_members m ON m.id = a.member_id
      JOIN public.benefitx_milestones ms ON ms.id = a.milestone_id));
END;
$$;

-- Everything the admin Rewards screen shows. Codes themselves are never included.
CREATE OR REPLACE FUNCTION public.benefitx_admin_rewards_report()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN jsonb_build_object(
    'points_per_invite', public.benefitx_points_per_invite(),
    'points', jsonb_build_object(
      'earned', (SELECT coalesce(sum(delta), 0) FROM public.benefitx_points WHERE delta > 0 AND reason IN ('invite','milestone')),
      'spent', (SELECT coalesce(-sum(delta), 0) FROM public.benefitx_points WHERE reason IN ('redeem','refund')),
      'outstanding', (SELECT coalesce(sum(delta), 0) FROM public.benefitx_points),
      'holders', (SELECT count(*) FROM (SELECT member_id FROM public.benefitx_points GROUP BY member_id HAVING sum(delta) > 0) h)),
    'items', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', i.id, 'title', i.title, 'description', i.description, 'cost', i.cost_points, 'unlock', i.unlock_invites,
               'kind', i.kind, 'offer_id', i.offer_id, 'offer_title', r.title, 'stock', i.stock, 'per_member', i.per_member,
               'is_active', i.is_active, 'left', public.benefitx_store_left(i.id),
               'redeemed', (SELECT count(*) FROM public.benefitx_store_redemptions d WHERE d.item_id = i.id AND d.status <> 'cancelled'),
               'to_send', (SELECT count(*) FROM public.benefitx_store_redemptions d WHERE d.item_id = i.id AND d.status = 'pending')
             ) ORDER BY i.is_active DESC, i.unlock_invites, i.cost_points, i.created_at), '[]'::jsonb)
      FROM public.benefitx_store_items i LEFT JOIN public.rewards r ON r.id = i.offer_id),
    'redemptions', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', d.id, 'email', m.email, 'title', i.title, 'kind', i.kind, 'cost', d.cost_points,
               'status', d.status, 'note', d.note, 'created_at', d.created_at
             ) ORDER BY (d.status = 'pending') DESC, d.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM public.benefitx_store_redemptions ORDER BY (status = 'pending') DESC, created_at DESC LIMIT 200) d
      JOIN public.benefitx_members m ON m.id = d.member_id
      JOIN public.benefitx_store_items i ON i.id = d.item_id),
    'contests', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', c.id, 'title', c.title, 'prize', c.prize, 'winners', c.winners,
               'starts_at', c.starts_at, 'ends_at', c.ends_at, 'is_active', c.is_active,
               'state', CASE WHEN now() < c.starts_at THEN 'upcoming' WHEN now() >= c.ends_at THEN 'ended' ELSE 'live' END,
               'entrants', (SELECT count(DISTINCT r.referrer_id) FROM public.benefitx_referrals r WHERE r.created_at >= c.starts_at AND r.created_at < c.ends_at),
               'leaders', (
                 SELECT coalesce(jsonb_agg(jsonb_build_object('rank', b.rank, 'email', m.email, 'invites', b.invites, 'domains', b.domains) ORDER BY b.rank), '[]'::jsonb)
                 FROM (SELECT r.referrer_id AS member_id, count(*) AS invites, count(DISTINCT rm.domain) AS domains,
                              row_number() OVER (ORDER BY count(*) DESC, max(r.created_at)) AS rank
                       FROM public.benefitx_referrals r JOIN public.benefitx_members rm ON rm.id = r.referred_id
                       WHERE r.created_at >= c.starts_at AND r.created_at < c.ends_at
                       GROUP BY r.referrer_id) b
                 JOIN public.benefitx_members m ON m.id = b.member_id
                 WHERE b.rank <= greatest(c.winners, 10))
             ) ORDER BY c.ends_at DESC), '[]'::jsonb)
      FROM public.benefitx_contests c));
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_points_setting(p_points integer)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_points IS NULL OR p_points < 0 OR p_points > 100000 THEN
    RAISE EXCEPTION 'Points per invite must be between 0 and 100000.' USING ERRCODE = 'check_violation';
  END IF;
  INSERT INTO public.benefitx_settings (name, value) VALUES ('points_per_invite', p_points::text)
  ON CONFLICT (name) DO UPDATE SET value = EXCLUDED.value, updated_at = now();
  PERFORM public.benefitx_admin_log('benefitx.points.per_invite', 'benefitx_settings', NULL, jsonb_build_object('points', p_points));
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_store_item_save(
  p_id uuid, p_title text, p_description text, p_cost integer, p_unlock integer, p_kind text,
  p_offer uuid, p_stock integer, p_per_member integer, p_active boolean DEFAULT true)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id uuid;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_kind = 'code' AND NOT EXISTS (SELECT 1 FROM public.rewards WHERE id = p_offer) THEN
    RAISE EXCEPTION 'Choose the RewardHub offer whose codes this reward gives out.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO public.benefitx_store_items (title, description, cost_points, unlock_invites, kind, offer_id, stock, per_member, is_active)
    VALUES (btrim(p_title), nullif(btrim(coalesce(p_description, '')), ''), coalesce(p_cost, 0), coalesce(p_unlock, 0), p_kind,
            CASE WHEN p_kind = 'code' THEN p_offer END, CASE WHEN p_kind = 'manual' THEN p_stock END,
            coalesce(p_per_member, 1), coalesce(p_active, true))
    RETURNING id INTO v_id;
  ELSE
    UPDATE public.benefitx_store_items
    SET title = btrim(p_title), description = nullif(btrim(coalesce(p_description, '')), ''), cost_points = coalesce(p_cost, 0),
        unlock_invites = coalesce(p_unlock, 0), kind = p_kind, offer_id = CASE WHEN p_kind = 'code' THEN p_offer END,
        stock = CASE WHEN p_kind = 'manual' THEN p_stock END, per_member = coalesce(p_per_member, 1),
        is_active = coalesce(p_active, true), updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Reward not found' USING ERRCODE = 'no_data_found'; END IF;
  END IF;
  PERFORM public.benefitx_admin_log(CASE WHEN p_id IS NULL THEN 'benefitx.store.added' ELSE 'benefitx.store.edited' END,
    'benefitx_store_items', v_id, jsonb_build_object('title', btrim(p_title), 'cost', p_cost, 'unlock', p_unlock, 'kind', p_kind,
      'offer_id', p_offer, 'stock', p_stock, 'per_member', p_per_member, 'is_active', coalesce(p_active, true)));
  RETURN v_id;
END;
$$;

-- Hand-sent rewards: mark as sent, put back on the to-send list, or cancel.
-- Cancelling returns the points. A code that was already issued cannot be cancelled.
CREATE OR REPLACE FUNCTION public.benefitx_admin_redemption_set(p_id uuid, p_status text, p_note text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  d public.benefitx_store_redemptions%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_status NOT IN ('sent', 'pending', 'cancelled') THEN
    RAISE EXCEPTION 'Unknown status' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO d FROM public.benefitx_store_redemptions WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Redemption not found' USING ERRCODE = 'no_data_found'; END IF;
  IF d.status = 'issued' THEN
    RAISE EXCEPTION 'This reward was a code and has already been given to the employee, so it cannot be changed.' USING ERRCODE = 'check_violation';
  END IF;
  IF d.status = 'cancelled' THEN
    RAISE EXCEPTION 'This redemption was cancelled and its points returned. The employee can redeem again.' USING ERRCODE = 'check_violation';
  END IF;
  IF d.status = p_status THEN RETURN; END IF;

  UPDATE public.benefitx_store_redemptions
  SET status = p_status, note = nullif(left(btrim(coalesce(p_note, '')), 300), ''), updated_at = now()
  WHERE id = p_id;
  IF p_status = 'cancelled' AND d.cost_points > 0 THEN
    INSERT INTO public.benefitx_points (member_id, delta, reason, ref_id, note) VALUES (d.member_id, d.cost_points, 'refund', d.id, 'Redemption cancelled');
  END IF;
  PERFORM public.benefitx_admin_log('benefitx.redemption.' || p_status, 'benefitx_store_redemptions', p_id, jsonb_build_object('note', p_note, 'points', d.cost_points));
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_contest_save(
  p_id uuid, p_title text, p_prize text, p_winners integer, p_starts timestamptz, p_ends timestamptz, p_active boolean DEFAULT true)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_id uuid;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_starts IS NULL OR p_ends IS NULL OR p_ends <= p_starts THEN
    RAISE EXCEPTION 'The contest must end after it starts.' USING ERRCODE = 'check_violation';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO public.benefitx_contests (title, prize, winners, starts_at, ends_at, is_active)
    VALUES (btrim(p_title), btrim(p_prize), coalesce(p_winners, 3), p_starts, p_ends, coalesce(p_active, true))
    RETURNING id INTO v_id;
  ELSE
    UPDATE public.benefitx_contests
    SET title = btrim(p_title), prize = btrim(p_prize), winners = coalesce(p_winners, 3), starts_at = p_starts, ends_at = p_ends,
        is_active = coalesce(p_active, true), updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Contest not found' USING ERRCODE = 'no_data_found'; END IF;
  END IF;
  PERFORM public.benefitx_admin_log(CASE WHEN p_id IS NULL THEN 'benefitx.contest.added' ELSE 'benefitx.contest.edited' END,
    'benefitx_contests', v_id, jsonb_build_object('title', btrim(p_title), 'prize', btrim(p_prize), 'winners', p_winners,
      'starts_at', p_starts, 'ends_at', p_ends, 'is_active', coalesce(p_active, true)));
  RETURN v_id;
END;
$$;

-- Add or take away points by hand, with a reason. For corrections and abuse.
CREATE OR REPLACE FUNCTION public.benefitx_admin_points_adjust(p_email text, p_delta integer, p_note text)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member uuid;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_delta IS NULL OR p_delta = 0 OR abs(p_delta) > 1000000 THEN
    RAISE EXCEPTION 'Enter a number of points other than zero.' USING ERRCODE = 'check_violation';
  END IF;
  IF length(btrim(coalesce(p_note, ''))) < 3 THEN
    RAISE EXCEPTION 'Give a reason for the change.' USING ERRCODE = 'check_violation';
  END IF;
  SELECT id INTO v_member FROM public.benefitx_members WHERE email = lower(btrim(p_email)) AND verified_at IS NOT NULL;
  IF v_member IS NULL THEN RAISE EXCEPTION 'No verified employee has that email address.' USING ERRCODE = 'no_data_found'; END IF;
  INSERT INTO public.benefitx_points (member_id, delta, reason, note) VALUES (v_member, p_delta, 'adjust', left(btrim(p_note), 300));
  PERFORM public.benefitx_admin_log('benefitx.points.adjusted', 'benefitx_members', v_member, jsonb_build_object('delta', p_delta, 'note', btrim(p_note)));
  RETURN public.benefitx_points_balance(v_member);
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_points_per_invite() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_points_balance(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_award_milestones(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_store_left(uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_admin_log(text, text, uuid, jsonb) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_store(text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_store_redeem(text, text, uuid) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_store(text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_store_redeem(text, text, uuid) TO anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_milestone_save(uuid, integer, text, text, boolean, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_rewards_report() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_points_setting(integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_store_item_save(uuid, text, text, integer, integer, text, uuid, integer, integer, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_redemption_set(uuid, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_contest_save(uuid, text, text, integer, timestamptz, timestamptz, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_points_adjust(text, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_milestone_save(uuid, integer, text, text, boolean, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_rewards_report() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_points_setting(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_store_item_save(uuid, text, text, integer, integer, text, uuid, integer, integer, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_redemption_set(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_contest_save(uuid, text, text, integer, timestamptz, timestamptz, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_points_adjust(text, integer, text) TO authenticated;
