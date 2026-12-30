-- BenefitX work-email sign-in and code claiming
-- ---------------------------------------------------------------------------
-- All functions here are called only by the BenefitX website's server and
-- require the private site key (see 20261219000002). The database never sees
-- a one-time sign-in code or a session token in the clear: the website sends
-- SHA-256 hashes and this side stores and compares hashes only.
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.benefitx_otps (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email       text NOT NULL,
  code_hash   text NOT NULL,
  visitor     text,
  attempts    integer NOT NULL DEFAULT 0,
  consumed_at timestamptz,
  expires_at  timestamptz NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_benefitx_otps_email ON public.benefitx_otps (email, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_benefitx_otps_visitor ON public.benefitx_otps (visitor, created_at DESC);

CREATE TABLE IF NOT EXISTS public.benefitx_sessions (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  member_id    uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  token_hash   text NOT NULL UNIQUE,
  created_at   timestamptz NOT NULL DEFAULT now(),
  last_seen_at timestamptz NOT NULL DEFAULT now(),
  expires_at   timestamptz NOT NULL,
  revoked_at   timestamptz
);
CREATE INDEX IF NOT EXISTS idx_benefitx_sessions_member ON public.benefitx_sessions (member_id);

ALTER TABLE public.benefitx_otps     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_sessions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_otps, public.benefitx_sessions FROM PUBLIC, anon, authenticated;
-- No policies: reachable only through the definer functions below.

-- Mailbox providers that can never prove where someone works, plus the
-- best-known throwaway services. Not exhaustive: a determined person can still
-- register a domain, which is why negotiated offers are tied to named employers.
CREATE OR REPLACE FUNCTION public.benefitx_is_personal_domain(p_domain text)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT lower(p_domain) = ANY (ARRAY[
    'gmail.com','googlemail.com','yahoo.com','yahoo.in','yahoo.co.in','ymail.com','outlook.com','outlook.in',
    'hotmail.com','live.com','live.in','msn.com','icloud.com','me.com','mac.com','rediffmail.com','rediff.com',
    'protonmail.com','proton.me','pm.me','aol.com','zoho.com','zohomail.in','gmx.com','yandex.com','mail.com',
    'tutanota.com','fastmail.com','hey.com',
    'mailinator.com','yopmail.com','guerrillamail.com','10minutemail.com','tempmail.com','temp-mail.org',
    'trashmail.com','sharklasers.com','getnada.com','dispostable.com','maildrop.cc','throwawaymail.com']);
$$;

-- Step 1: record a sign-in code request. Returns whether the website should
-- send the email. The website generates the code and passes only its hash.
CREATE OR REPLACE FUNCTION public.benefitx_site_otp_start(p_key text, p_email text, p_code_hash text, p_visitor text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_email  text := lower(btrim(coalesce(p_email, '')));
  v_domain text;
  v_emp    text;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF length(v_email) > 200 OR v_email !~ '^[a-z0-9._%+-]+@[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$' THEN
    RETURN jsonb_build_object('status', 'invalid');
  END IF;
  IF p_code_hash IS NULL OR p_code_hash !~ '^[0-9a-f]{64}$' THEN
    RETURN jsonb_build_object('status', 'invalid');
  END IF;
  v_domain := split_part(v_email, '@', 2);
  IF public.benefitx_is_personal_domain(v_domain) THEN
    RETURN jsonb_build_object('status', 'personal');
  END IF;

  -- Limits: 3 codes per address per 15 minutes, 8 per visitor per hour.
  IF (SELECT count(*) FROM public.benefitx_otps WHERE email = v_email AND created_at > now() - interval '15 minutes') >= 3
     OR (p_visitor IS NOT NULL AND
         (SELECT count(*) FROM public.benefitx_otps WHERE visitor = left(p_visitor, 40) AND created_at > now() - interval '1 hour') >= 8) THEN
    RETURN jsonb_build_object('status', 'rate_limited');
  END IF;

  -- A new code replaces any earlier unused one.
  UPDATE public.benefitx_otps SET consumed_at = now() WHERE email = v_email AND consumed_at IS NULL;
  INSERT INTO public.benefitx_otps (email, code_hash, visitor, expires_at)
  VALUES (v_email, p_code_hash, left(p_visitor, 40), now() + interval '10 minutes');

  DELETE FROM public.benefitx_otps WHERE created_at < now() - interval '2 days';

  SELECT e.name INTO v_emp FROM public.benefitx_employers e WHERE e.is_active AND v_domain = ANY (e.domains) LIMIT 1;
  INSERT INTO public.benefitx_events (type, path, visitor) VALUES ('verify_sent', '/verify', left(p_visitor, 40));
  RETURN jsonb_build_object('status', 'send', 'employer', v_emp);
END;
$$;

-- Step 2: check the code. On success the member is marked verified and a
-- session is opened for the token hash the website supplies.
CREATE OR REPLACE FUNCTION public.benefitx_site_otp_verify(p_key text, p_email text, p_code_hash text, p_session_hash text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_email  text := lower(btrim(coalesce(p_email, '')));
  v_domain text := split_part(lower(btrim(coalesce(p_email, ''))), '@', 2);
  v_otp    public.benefitx_otps%ROWTYPE;
  v_member uuid;
  v_emp    uuid;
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

  SELECT e.id INTO v_emp FROM public.benefitx_employers e WHERE e.is_active AND v_domain = ANY (e.domains) LIMIT 1;
  INSERT INTO public.benefitx_members (email, domain, employer_id, verified_at)
  VALUES (v_email, v_domain, v_emp, now())
  ON CONFLICT (email) DO UPDATE SET verified_at = now(), employer_id = EXCLUDED.employer_id, domain = EXCLUDED.domain
  RETURNING id INTO v_member;

  INSERT INTO public.benefitx_sessions (member_id, token_hash, expires_at)
  VALUES (v_member, p_session_hash, now() + interval '30 days');
  DELETE FROM public.benefitx_sessions WHERE expires_at < now() - interval '7 days';

  INSERT INTO public.benefitx_events (type, path, visitor) VALUES ('verified', '/verify', v_otp.visitor);
  RETURN jsonb_build_object('status', 'ok');
END;
$$;

-- Internal: the member behind a live session, or NULL.
CREATE OR REPLACE FUNCTION public.benefitx_session_member(p_session_hash text)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT s.member_id FROM public.benefitx_sessions s
  JOIN public.benefitx_members m ON m.id = s.member_id
  WHERE s.token_hash = p_session_hash AND s.revoked_at IS NULL AND s.expires_at > now() AND m.verified_at IS NOT NULL;
$$;

-- Who is signed in, and what they have claimed. Codes are returned only to
-- the member they were issued to.
CREATE OR REPLACE FUNCTION public.benefitx_site_session(p_key text, p_session_hash text, p_with_claims boolean DEFAULT false)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member uuid;
  result   jsonb;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN NULL; END IF;

  UPDATE public.benefitx_sessions SET last_seen_at = now()
  WHERE token_hash = p_session_hash AND last_seen_at < now() - interval '1 hour';

  SELECT jsonb_build_object(
    'email', m.email, 'domain', m.domain,
    'employer_slug', e.slug, 'employer_name', e.name,
    'claimed', (SELECT coalesce(jsonb_agg(c.listing_id), '[]'::jsonb) FROM public.benefitx_claims c WHERE c.member_id = m.id),
    'claims', CASE WHEN p_with_claims THEN (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'listing_id', c.listing_id, 'claimed_at', c.claimed_at, 'redeemed_at', c.redeemed_at,
               'title', r.title, 'brand_name', coalesce(p.name, cl.name),
               'code', coalesce(oc.code, r.generic_coupon_code),
               'redemption_link', r.redemption_link,
               'expires_on', (coalesce(oc.expires_at, r.valid_until) AT TIME ZONE 'Asia/Kolkata')::date,
               'still_live', l.status = 'live') ORDER BY c.claimed_at DESC), '[]'::jsonb)
      FROM public.benefitx_claims c
      JOIN public.benefitx_listings l ON l.id = c.listing_id
      JOIN public.rewards r ON r.id = l.offer_id
      LEFT JOIN public.offer_codes oc ON oc.id = c.offer_code_id
      LEFT JOIN public.partners p ON p.id = r.partner_id
      LEFT JOIN public.clients cl ON cl.id = r.owner_client_id
      WHERE c.member_id = m.id) END
  ) INTO result
  FROM public.benefitx_members m
  LEFT JOIN public.benefitx_employers e ON e.id = m.employer_id AND e.is_active
  WHERE m.id = v_member;
  RETURN result;
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_site_logout(p_key text, p_session_hash text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  UPDATE public.benefitx_sessions SET revoked_at = now() WHERE token_hash = p_session_hash AND revoked_at IS NULL;
END;
$$;

-- Claim an offer. One claim per member per listing, ever: asking again returns
-- the same code. A one-time code is taken under a row lock, so two people can
-- never receive the same one.
CREATE OR REPLACE FUNCTION public.benefitx_site_claim(p_key text, p_session_hash text, p_listing uuid, p_reveal boolean DEFAULT true)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member  public.benefitx_members%ROWTYPE;
  v_listing public.benefitx_listings%ROWTYPE;
  r         public.rewards%ROWTYPE;
  v_claim   public.benefitx_claims%ROWTYPE;
  v_code_id uuid;
  v_code    text;
  v_exp     timestamptz;
  v_channel uuid;
  v_brand   text;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT m.* INTO v_member FROM public.benefitx_members m WHERE m.id = public.benefitx_session_member(p_session_hash);
  IF NOT FOUND THEN RETURN jsonb_build_object('status', 'signed_out'); END IF;

  SELECT * INTO v_listing FROM public.benefitx_listings WHERE id = p_listing;
  IF NOT FOUND THEN RETURN jsonb_build_object('status', 'not_found'); END IF;
  SELECT * INTO r FROM public.rewards WHERE id = v_listing.offer_id;
  SELECT coalesce(p.name, c.name) INTO v_brand
  FROM public.rewards rw LEFT JOIN public.partners p ON p.id = rw.partner_id LEFT JOIN public.clients c ON c.id = rw.owner_client_id
  WHERE rw.id = r.id;

  -- Serialise this member's claims on this listing.
  PERFORM pg_advisory_xact_lock(hashtextextended(v_member.id::text || ':' || v_listing.id::text, 0));

  SELECT * INTO v_claim FROM public.benefitx_claims WHERE listing_id = v_listing.id AND member_id = v_member.id;
  IF FOUND THEN
    SELECT oc.code, oc.expires_at INTO v_code, v_exp FROM public.benefitx_claims c LEFT JOIN public.offer_codes oc ON oc.id = c.offer_code_id WHERE c.id = v_claim.id;
    RETURN jsonb_build_object('status', 'ok', 'already', true, 'title', r.title, 'brand_name', v_brand,
      'code', coalesce(v_code, r.generic_coupon_code), 'redemption_link', r.redemption_link,
      'steps', r.steps_to_redeem, 'terms', r.terms_conditions,
      'expires_on', (coalesce(v_exp, r.valid_until) AT TIME ZONE 'Asia/Kolkata')::date,
      'claimed_at', v_claim.claimed_at);
  END IF;

  IF v_listing.status <> 'live' OR r.status IS DISTINCT FROM 'active'::public.reward_status
     OR (r.valid_until IS NOT NULL AND r.valid_until <= now())
     OR v_listing.verified_on IS NULL
     OR v_listing.verified_on < current_date - public.benefitx_verification_window_days() THEN
    RETURN jsonb_build_object('status', 'not_live', 'title', r.title, 'brand_name', v_brand);
  END IF;

  IF v_listing.audience = 'selected_employers'
     AND (v_member.employer_id IS NULL OR NOT v_member.employer_id = ANY (v_listing.employer_ids)
          OR NOT EXISTS (SELECT 1 FROM public.benefitx_employers e WHERE e.id = v_member.employer_id AND e.is_active)) THEN
    RETURN jsonb_build_object('status', 'not_eligible', 'title', r.title, 'brand_name', v_brand);
  END IF;

  IF NOT p_reveal THEN
    RETURN jsonb_build_object('status', 'ready', 'title', r.title, 'brand_name', v_brand,
      'one_time_code', r.coupon_type = 'unique'::public.coupon_type);
  END IF;

  SELECT id INTO v_channel FROM public.clients WHERE slug = 'benefitx';

  IF r.coupon_type = 'unique'::public.coupon_type THEN
    UPDATE public.offer_codes oc
    SET status = 'assigned', assigned_at = now(), assignment_channel = 'benefitx',
        distribution_id = v_listing.distribution_id, distributed_by_client_id = v_channel, updated_at = now()
    WHERE oc.id = (
      SELECT cand.id FROM public.offer_codes cand
      WHERE cand.offer_id = r.id AND cand.status = 'available'
        AND (cand.expires_at IS NULL OR cand.expires_at > now())
      ORDER BY cand.created_at ASC LIMIT 1 FOR UPDATE SKIP LOCKED)
    RETURNING oc.id, oc.code, oc.expires_at INTO v_code_id, v_code, v_exp;
    IF v_code_id IS NULL THEN
      RETURN jsonb_build_object('status', 'out_of_codes', 'title', r.title, 'brand_name', v_brand);
    END IF;
  ELSIF coalesce(btrim(r.generic_coupon_code), '') = '' AND coalesce(btrim(r.redemption_link), '') = '' THEN
    RETURN jsonb_build_object('status', 'not_live', 'title', r.title, 'brand_name', v_brand);
  END IF;

  INSERT INTO public.benefitx_claims (listing_id, member_id, offer_code_id)
  VALUES (v_listing.id, v_member.id, v_code_id)
  RETURNING * INTO v_claim;

  IF v_listing.distribution_id IS NOT NULL THEN
    UPDATE public.offer_distributions SET current_issuances = current_issuances + 1, updated_at = now()
    WHERE id = v_listing.distribution_id;
  END IF;
  INSERT INTO public.benefitx_events (type, path, listing_id) VALUES ('claim', '/claim', v_listing.id);

  RETURN jsonb_build_object('status', 'ok', 'already', false, 'title', r.title, 'brand_name', v_brand,
    'code', coalesce(v_code, r.generic_coupon_code), 'redemption_link', r.redemption_link,
    'steps', r.steps_to_redeem, 'terms', r.terms_conditions,
    'expires_on', (coalesce(v_exp, r.valid_until) AT TIME ZONE 'Asia/Kolkata')::date,
    'claimed_at', v_claim.claimed_at);
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_is_personal_domain(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_session_member(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_otp_start(text, text, text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_otp_verify(text, text, text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_session(text, text, boolean) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_logout(text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_claim(text, text, uuid, boolean) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_otp_start(text, text, text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_otp_verify(text, text, text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_session(text, text, boolean) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_logout(text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_claim(text, text, uuid, boolean) TO anon;

-- The site feed now hides one-time-code offers that have no codes left.
CREATE OR REPLACE FUNCTION public.benefitx_site_catalogue(p_key text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  result jsonb;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT jsonb_build_object(
    'employers', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'slug', e.slug, 'name', e.name, 'color', e.color, 'domain', e.domains[1]) ORDER BY e.name), '[]'::jsonb)
      FROM public.benefitx_employers e
      WHERE e.is_active AND cardinality(e.domains) > 0),
    'offers', (
      SELECT coalesce(jsonb_agg(o.obj ORDER BY o.went_live_at DESC, o.id), '[]'::jsonb)
      FROM (
        SELECT l.id, l.went_live_at, jsonb_build_object(
                 'id', l.id,
                 'title', r.title,
                 'reward_type', r.reward_type,
                 'discount_value', r.discount_value,
                 'max_discount_value', r.max_discount_value,
                 'min_purchase_amount', r.min_purchase_amount,
                 'category', l.category,
                 'audience', l.audience,
                 'employers', (SELECT coalesce(jsonb_agg(e.slug), '[]'::jsonb)
                               FROM public.benefitx_employers e
                               WHERE e.id = ANY (l.employer_ids) AND e.is_active),
                 'public_comparison', l.public_comparison,
                 'verified_on', l.verified_on,
                 'verified_by_agent', coalesce(l.verified_by = 'agent', false),
                 'expires_on', (r.valid_until AT TIME ZONE 'Asia/Kolkata')::date,
                 'one_time_codes', r.coupon_type = 'unique'::public.coupon_type,
                 'brand_name', coalesce(p.name, c.name),
                 'brand_color', CASE WHEN p.id IS NULL THEN c.primary_color END
               ) AS obj
        FROM public.benefitx_listings l
        JOIN public.rewards r ON r.id = l.offer_id
        LEFT JOIN public.partners p ON p.id = r.partner_id
        LEFT JOIN public.clients c ON c.id = r.owner_client_id
        WHERE l.status = 'live'
          AND r.status = 'active'::public.reward_status
          AND (r.valid_until IS NULL OR r.valid_until > now())
          -- A live listing whose check has gone stale drops off the site by itself.
          AND l.verified_on >= current_date - public.benefitx_verification_window_days()
          AND coalesce(p.name, c.name) IS NOT NULL
          -- One-time-code offers disappear from the site once their stock runs out.
          AND (r.coupon_type <> 'unique'::public.coupon_type OR EXISTS (
                 SELECT 1 FROM public.offer_codes oc
                 WHERE oc.offer_id = r.id AND oc.status = 'available'
                   AND (oc.expires_at IS NULL OR oc.expires_at > now())))
      ) o)
  ) INTO result;
  RETURN result;
END;
$$;
