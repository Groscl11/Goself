-- BenefitX referrals and milestones
-- ---------------------------------------------------------------------------
-- A verified employee gets a personal invite link. A referral is credited only
-- when the invited person verifies a work email for the first time, so a link
-- click or an existing member can never earn credit. Milestones ("3 colleagues
-- verified") are set by an admin; reaching one records an award that an admin
-- then marks as given.
--
-- Privacy: the person who invited sees a count only, never who joined.
-- Every table here is closed (RLS on, no policies, no grants). The website
-- reaches them through functions that need the private site key; the admin
-- screen through functions that check is_admin().
-- ---------------------------------------------------------------------------

ALTER TABLE public.benefitx_members ADD COLUMN IF NOT EXISTS ref_code text UNIQUE
  CHECK (ref_code IS NULL OR ref_code ~ '^[A-HJ-NP-Z2-9]{8}$');

CREATE TABLE IF NOT EXISTS public.benefitx_referrals (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  referrer_id uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  -- One credit per invited person, ever.
  referred_id uuid NOT NULL UNIQUE REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  same_domain boolean NOT NULL DEFAULT false,
  created_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (referrer_id <> referred_id)
);
CREATE INDEX IF NOT EXISTS idx_benefitx_referrals_referrer ON public.benefitx_referrals (referrer_id, created_at DESC);

CREATE TABLE IF NOT EXISTS public.benefitx_milestones (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  referrals_needed integer NOT NULL UNIQUE CHECK (referrals_needed BETWEEN 1 AND 10000),
  title            text NOT NULL CHECK (length(btrim(title)) BETWEEN 2 AND 80),
  reward           text NOT NULL CHECK (length(btrim(reward)) BETWEEN 2 AND 200),
  is_active        boolean NOT NULL DEFAULT true,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.benefitx_milestone_awards (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  member_id      uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  milestone_id   uuid NOT NULL REFERENCES public.benefitx_milestones(id) ON DELETE RESTRICT,
  earned_at      timestamptz NOT NULL DEFAULT now(),
  fulfilled_at   timestamptz,
  fulfilled_by   uuid,
  fulfilled_note text CHECK (fulfilled_note IS NULL OR length(fulfilled_note) <= 300),
  UNIQUE (member_id, milestone_id)
);
CREATE INDEX IF NOT EXISTS idx_benefitx_awards_open ON public.benefitx_milestone_awards (earned_at) WHERE fulfilled_at IS NULL;

ALTER TABLE public.benefitx_referrals        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_milestones       ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_milestone_awards ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_referrals, public.benefitx_milestones, public.benefitx_milestone_awards FROM PUBLIC, anon, authenticated;

-- Two new counters: an invite link was opened, and a referral was credited.
ALTER TABLE public.benefitx_events DROP CONSTRAINT IF EXISTS benefitx_events_type_check;
ALTER TABLE public.benefitx_events ADD CONSTRAINT benefitx_events_type_check
  CHECK (type IN ('unlock_click','verify_click','verify_sent','verified','claim','ref_click','referral'));

-- Internal: a new invite code. No 0/O/1/I, so it can be read out loud.
CREATE OR REPLACE FUNCTION public.benefitx_new_ref_code()
RETURNS text
LANGUAGE plpgsql
VOLATILE
SET search_path = public, extensions
AS $$
DECLARE
  alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  bytes bytea;
  code text;
BEGIN
  LOOP
    bytes := gen_random_bytes(8);
    code := '';
    FOR i IN 0..7 LOOP
      code := code || substr(alphabet, (get_byte(bytes, i) % 32) + 1, 1);
    END LOOP;
    EXIT WHEN NOT EXISTS (SELECT 1 FROM public.benefitx_members WHERE ref_code = code);
  END LOOP;
  RETURN code;
END;
$$;

-- An invite link was opened. Returns whether the code is real, so the website
-- only remembers real codes. At most 200 opens are counted per visitor per day.
CREATE OR REPLACE FUNCTION public.benefitx_site_ref_click(p_key text, p_code text, p_visitor text)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_code IS NULL OR p_code !~ '^[A-HJ-NP-Z2-9]{8}$'
     OR NOT EXISTS (SELECT 1 FROM public.benefitx_members WHERE ref_code = p_code AND verified_at IS NOT NULL) THEN
    RETURN false;
  END IF;
  IF p_visitor IS NULL OR (SELECT count(*) FROM public.benefitx_events
       WHERE type = 'ref_click' AND visitor = left(p_visitor, 40) AND created_at > now() - interval '1 day') < 200 THEN
    INSERT INTO public.benefitx_events (type, path, visitor) VALUES ('ref_click', '/r', left(p_visitor, 40));
  END IF;
  RETURN true;
END;
$$;

-- Sign-in step 2, now with an optional invite code. Replaces the 4-argument
-- version; a call without p_ref behaves exactly as before.
DROP FUNCTION IF EXISTS public.benefitx_site_otp_verify(text, text, text, text);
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
  v_count    integer;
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

  -- First time this address has ever been verified? Only that can earn someone a referral.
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
    -- At most 20 credits per person per day, so a burst of made-up mailboxes cannot run up a count.
    IF FOUND AND (SELECT count(*) FROM public.benefitx_referrals
                  WHERE referrer_id = v_referrer.id AND created_at > now() - interval '1 day') < 20 THEN
      INSERT INTO public.benefitx_referrals (referrer_id, referred_id, same_domain)
      VALUES (v_referrer.id, v_member, v_referrer.domain = v_domain)
      ON CONFLICT (referred_id) DO NOTHING;
      IF FOUND THEN
        INSERT INTO public.benefitx_events (type, path, visitor) VALUES ('referral', '/verify', v_otp.visitor);
        SELECT count(*) INTO v_count FROM public.benefitx_referrals WHERE referrer_id = v_referrer.id;
        INSERT INTO public.benefitx_milestone_awards (member_id, milestone_id)
        SELECT v_referrer.id, ms.id FROM public.benefitx_milestones ms
        WHERE ms.is_active AND ms.referrals_needed <= v_count
        ON CONFLICT (member_id, milestone_id) DO NOTHING;
      END IF;
    END IF;
  END IF;

  RETURN jsonb_build_object('status', 'ok');
END;
$$;

-- The signed-in member's invite code, count and milestone progress.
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
    'milestones', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'needed', ms.referrals_needed, 'title', ms.title, 'reward', ms.reward,
               'earned', a.id IS NOT NULL, 'given', a.fulfilled_at IS NOT NULL) ORDER BY ms.referrals_needed), '[]'::jsonb)
      FROM public.benefitx_milestones ms
      LEFT JOIN public.benefitx_milestone_awards a ON a.milestone_id = ms.id AND a.member_id = v_member
      -- A paused milestone still shows to someone who already earned it.
      WHERE ms.is_active OR a.id IS NOT NULL));
END;
$$;

-- Admin: everything the Referrals screen shows.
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
    'totals', jsonb_build_object(
      'clicks', (SELECT count(*) FROM public.benefitx_events WHERE type = 'ref_click' AND created_at >= since),
      'referrals', (SELECT count(*) FROM public.benefitx_referrals WHERE created_at >= since),
      'referrers', (SELECT count(DISTINCT referrer_id) FROM public.benefitx_referrals WHERE created_at >= since),
      'verified', (SELECT count(*) FROM public.benefitx_events WHERE type = 'verified' AND created_at >= since),
      'awards_open', (SELECT count(*) FROM public.benefitx_milestone_awards WHERE fulfilled_at IS NULL),
      'all_time', (SELECT count(*) FROM public.benefitx_referrals)),
    'milestones', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', ms.id, 'needed', ms.referrals_needed, 'title', ms.title, 'reward', ms.reward, 'is_active', ms.is_active,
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

-- Admin: add or change a milestone. People who already qualify for a new or
-- re-activated milestone are awarded it straight away.
CREATE OR REPLACE FUNCTION public.benefitx_admin_milestone_save(p_id uuid, p_needed integer, p_title text, p_reward text, p_active boolean DEFAULT true)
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
  IF p_id IS NULL THEN
    INSERT INTO public.benefitx_milestones (referrals_needed, title, reward, is_active)
    VALUES (p_needed, btrim(p_title), btrim(p_reward), coalesce(p_active, true))
    RETURNING id INTO v_id;
  ELSE
    -- Once someone has earned a milestone its number cannot change, so an award always means what it said.
    IF EXISTS (SELECT 1 FROM public.benefitx_milestone_awards WHERE milestone_id = p_id)
       AND (SELECT referrals_needed FROM public.benefitx_milestones WHERE id = p_id) IS DISTINCT FROM p_needed THEN
      RAISE EXCEPTION 'People have already earned this milestone, so its number cannot change. Pause it and add a new one.' USING ERRCODE = 'check_violation';
    END IF;
    UPDATE public.benefitx_milestones
    SET referrals_needed = p_needed, title = btrim(p_title), reward = btrim(p_reward), is_active = coalesce(p_active, true), updated_at = now()
    WHERE id = p_id RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Milestone not found' USING ERRCODE = 'no_data_found'; END IF;
  END IF;

  IF coalesce(p_active, true) THEN
    INSERT INTO public.benefitx_milestone_awards (member_id, milestone_id)
    SELECT r.referrer_id, v_id FROM public.benefitx_referrals r
    GROUP BY r.referrer_id HAVING count(*) >= p_needed
    ON CONFLICT (member_id, milestone_id) DO NOTHING;
  END IF;

  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), 'admin', CASE WHEN p_id IS NULL THEN 'benefitx.milestone.added' ELSE 'benefitx.milestone.edited' END,
          'benefitx_milestones', v_id, jsonb_build_object('needed', p_needed, 'title', btrim(p_title), 'reward', btrim(p_reward), 'is_active', coalesce(p_active, true)));
  RETURN v_id;
END;
$$;

-- Admin: record that a reward was given (or undo that).
CREATE OR REPLACE FUNCTION public.benefitx_admin_award_set(p_award uuid, p_given boolean, p_note text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  UPDATE public.benefitx_milestone_awards
  SET fulfilled_at = CASE WHEN p_given THEN now() END,
      fulfilled_by = CASE WHEN p_given THEN auth.uid() END,
      fulfilled_note = CASE WHEN p_given THEN nullif(left(btrim(coalesce(p_note, '')), 300), '') END
  WHERE id = p_award;
  IF NOT FOUND THEN RAISE EXCEPTION 'Award not found' USING ERRCODE = 'no_data_found'; END IF;
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), 'admin', CASE WHEN p_given THEN 'benefitx.award.given' ELSE 'benefitx.award.reopened' END,
          'benefitx_milestone_awards', p_award, jsonb_build_object('note', p_note));
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_new_ref_code() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_ref_click(text, text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_otp_verify(text, text, text, text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_referral(text, text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_ref_click(text, text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_otp_verify(text, text, text, text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_referral(text, text) TO anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_referral_report(integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_milestone_save(uuid, integer, text, text, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_award_set(uuid, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_referral_report(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_milestone_save(uuid, integer, text, text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_award_set(uuid, boolean, text) TO authenticated;
