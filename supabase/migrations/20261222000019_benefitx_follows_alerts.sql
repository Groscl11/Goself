-- BenefitX: follow brands and categories, alert settings, and the email log for new-offer alerts,
-- "your claimed offer ends soon" reminders and the weekly digest.
-- The site reads and writes through p_key functions; the email sender (a scheduled Netlify function)
-- uses the agent key. Nobody else can read these tables except admins.

-- ── Tables ────────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.benefitx_follows (
  member_id  uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  kind       text NOT NULL CHECK (kind IN ('brand', 'category')),
  target     text NOT NULL CHECK (target ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND length(target) <= 80),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (member_id, kind, target)
);
CREATE INDEX IF NOT EXISTS benefitx_follows_target_idx ON public.benefitx_follows (kind, target);

CREATE TABLE IF NOT EXISTS public.benefitx_alert_prefs (
  member_id      uuid PRIMARY KEY REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  new_offers     boolean NOT NULL DEFAULT true,   -- new offers from what they follow
  company_offers boolean NOT NULL DEFAULT true,   -- new offers only for their employer
  expiring       boolean NOT NULL DEFAULT true,   -- a claimed offer ends in 3 days
  digest         boolean NOT NULL DEFAULT true,   -- weekly round-up
  -- Lets an email's unsubscribe link work without signing in. It can only switch emails off.
  unsub_token    text NOT NULL UNIQUE DEFAULT replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''),
  updated_at     timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.benefitx_mail_log (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  member_id   uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  kind        text NOT NULL CHECK (kind IN ('new_offers', 'expiring', 'digest')),
  listing_ids uuid[] NOT NULL DEFAULT '{}',
  status      text NOT NULL DEFAULT 'queued' CHECK (status IN ('queued', 'sent', 'failed')),
  error       text CHECK (error IS NULL OR length(error) <= 300),
  created_at  timestamptz NOT NULL DEFAULT now(),
  sent_at     timestamptz
);
CREATE INDEX IF NOT EXISTS benefitx_mail_log_member_idx ON public.benefitx_mail_log (member_id, kind, created_at DESC);

ALTER TABLE public.benefitx_follows     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_alert_prefs ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_mail_log    ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_follows, public.benefitx_alert_prefs, public.benefitx_mail_log FROM anon, authenticated;
GRANT SELECT ON public.benefitx_follows, public.benefitx_mail_log TO authenticated;
DROP POLICY IF EXISTS benefitx_follows_admin_read ON public.benefitx_follows;
CREATE POLICY benefitx_follows_admin_read ON public.benefitx_follows FOR SELECT TO authenticated USING (public.is_admin());
DROP POLICY IF EXISTS benefitx_mail_log_admin_read ON public.benefitx_mail_log;
CREATE POLICY benefitx_mail_log_admin_read ON public.benefitx_mail_log FOR SELECT TO authenticated USING (public.is_admin());
-- benefitx_alert_prefs holds unsubscribe tokens: no direct reads at all, admins use the report function.

-- ── Helpers ───────────────────────────────────────────────────────────────────
-- Same rule as the site's page addresses: "Tata CLiQ & Co" -> "tata-cliq-and-co".
CREATE OR REPLACE FUNCTION public.benefitx_slug(p text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = public AS $$
  SELECT btrim(regexp_replace(replace(lower(coalesce(p, '')), '&', ' and '), '[^a-z0-9]+', '-', 'g'), '-');
$$;

-- Listings shown on the site right now: the same rule as benefitx_site_catalogue.
CREATE OR REPLACE FUNCTION public.benefitx_live_listings()
RETURNS TABLE (listing_id uuid, title text, brand_name text, brand_slug text, category text, audience text,
               employer_ids uuid[], went_live_at timestamptz, valid_until timestamptz, reward_type text, discount_value numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT l.id, r.title, coalesce(p.name, bxb.name, c.name), public.benefitx_slug(coalesce(p.name, bxb.name, c.name)),
         l.category, l.audience, l.employer_ids, l.went_live_at, r.valid_until, r.reward_type::text, r.discount_value::numeric
  FROM public.benefitx_listings l
  JOIN public.rewards r ON r.id = l.offer_id
  LEFT JOIN public.partners p ON p.id = r.partner_id
  LEFT JOIN public.brands bxb ON bxb.id = r.brand_id
  LEFT JOIN public.clients c ON c.id = r.owner_client_id
  WHERE l.status = 'live'
    AND r.status = 'active'::public.reward_status
    AND (r.valid_until IS NULL OR r.valid_until > now())
    AND l.verified_on >= current_date - public.benefitx_verification_window_days()
    AND coalesce(p.name, bxb.name, c.name) IS NOT NULL
    AND (l.audience <> 'selected_employers' OR EXISTS (
           SELECT 1 FROM public.benefitx_employers e WHERE e.id = ANY (l.employer_ids) AND e.is_active))
    AND (r.coupon_type <> 'unique'::public.coupon_type OR EXISTS (
           SELECT 1 FROM public.offer_codes oc
           WHERE oc.offer_id = r.id AND oc.status = 'available'
             AND (oc.expires_at IS NULL OR oc.expires_at > now())));
$$;
REVOKE ALL ON FUNCTION public.benefitx_live_listings() FROM PUBLIC, anon, authenticated;

-- One member's live offers worth telling them about: ones they can use, have not claimed,
-- and that match what they follow or are only for their employer. "why" says which.
CREATE OR REPLACE FUNCTION public.benefitx_member_matches(p_member uuid)
RETURNS TABLE (listing_id uuid, why text, went_live_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH m AS (
    SELECT mm.id, mm.employer_id,
           coalesce(ap.new_offers, true) AS new_offers, coalesce(ap.company_offers, true) AS company_offers
    FROM public.benefitx_members mm LEFT JOIN public.benefitx_alert_prefs ap ON ap.member_id = mm.id
    WHERE mm.id = p_member AND mm.verified_at IS NOT NULL
  )
  SELECT x.listing_id,
         CASE WHEN x.audience = 'selected_employers' AND m.company_offers THEN 'company'
              WHEN EXISTS (SELECT 1 FROM public.benefitx_follows f WHERE f.member_id = m.id AND f.kind = 'brand' AND f.target = x.brand_slug) THEN 'brand'
              ELSE 'category' END,
         x.went_live_at
  FROM public.benefitx_live_listings() x, m
  WHERE (x.audience IN ('public', 'all_verified') OR (x.audience = 'selected_employers' AND m.employer_id = ANY (x.employer_ids)))
    AND NOT EXISTS (SELECT 1 FROM public.benefitx_claims cl WHERE cl.member_id = m.id AND cl.listing_id = x.listing_id)
    AND (
      (m.company_offers AND x.audience = 'selected_employers')
      OR (m.new_offers AND EXISTS (
            SELECT 1 FROM public.benefitx_follows f WHERE f.member_id = m.id
              AND ((f.kind = 'brand' AND f.target = x.brand_slug) OR (f.kind = 'category' AND f.target = x.category))))
    );
$$;
REVOKE ALL ON FUNCTION public.benefitx_member_matches(uuid) FROM PUBLIC, anon, authenticated;

-- ── Site functions (site key + signed-in session) ─────────────────────────────
CREATE OR REPLACE FUNCTION public.benefitx_site_follow(p_key text, p_session_hash text, p_kind text, p_target text, p_on boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_member uuid; v_target text := lower(btrim(coalesce(p_target, '')));
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'signed_out'); END IF;
  IF p_kind NOT IN ('brand', 'category') OR v_target !~ '^[a-z0-9]+(-[a-z0-9]+)*$' OR length(v_target) > 80 THEN
    RETURN jsonb_build_object('status', 'invalid');
  END IF;
  IF NOT coalesce(p_on, false) THEN
    DELETE FROM public.benefitx_follows WHERE member_id = v_member AND kind = p_kind AND target = v_target;
    RETURN jsonb_build_object('status', 'ok', 'following', false);
  END IF;
  -- Only things that exist on the site: a brand or category that has had a listing go live.
  IF NOT EXISTS (
    SELECT 1 FROM public.benefitx_listings l
    JOIN public.rewards r ON r.id = l.offer_id
    LEFT JOIN public.partners p ON p.id = r.partner_id LEFT JOIN public.brands bxb ON bxb.id = r.brand_id
    LEFT JOIN public.clients c ON c.id = r.owner_client_id
    WHERE l.went_live_at IS NOT NULL
      AND ((p_kind = 'brand' AND public.benefitx_slug(coalesce(p.name, bxb.name, c.name)) = v_target)
        OR (p_kind = 'category' AND l.category = v_target))) THEN
    RETURN jsonb_build_object('status', 'not_found');
  END IF;
  IF (SELECT count(*) FROM public.benefitx_follows WHERE member_id = v_member) >= 100 THEN
    RETURN jsonb_build_object('status', 'full');
  END IF;
  INSERT INTO public.benefitx_follows (member_id, kind, target) VALUES (v_member, p_kind, v_target) ON CONFLICT DO NOTHING;
  RETURN jsonb_build_object('status', 'ok', 'following', true);
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_site_alerts(p_key text, p_session_hash text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_member uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'signed_out'); END IF;
  RETURN jsonb_build_object(
    'status', 'ok',
    'follows', (SELECT coalesce(jsonb_agg(jsonb_build_object('kind', f.kind, 'target', f.target) ORDER BY f.kind, f.target), '[]'::jsonb)
                FROM public.benefitx_follows f WHERE f.member_id = v_member),
    'prefs', (SELECT jsonb_build_object(
                'new_offers', coalesce(ap.new_offers, true), 'company_offers', coalesce(ap.company_offers, true),
                'expiring', coalesce(ap.expiring, true), 'digest', coalesce(ap.digest, true))
              FROM (SELECT 1) one LEFT JOIN public.benefitx_alert_prefs ap ON ap.member_id = v_member),
    -- New in the last 14 days from what they follow or for their company, newest first.
    'new_for_you', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', x.listing_id, 'why', x.why) ORDER BY x.went_live_at DESC), '[]'::jsonb)
                    FROM (SELECT * FROM public.benefitx_member_matches(v_member)
                          WHERE went_live_at > now() - interval '14 days' ORDER BY went_live_at DESC LIMIT 12) x),
    'last_email', (SELECT max(sent_at) FROM public.benefitx_mail_log WHERE member_id = v_member AND status = 'sent')
  );
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_site_alert_prefs(p_key text, p_session_hash text,
  p_new_offers boolean, p_company_offers boolean, p_expiring boolean, p_digest boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_member uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'signed_out'); END IF;
  IF p_new_offers IS NULL OR p_company_offers IS NULL OR p_expiring IS NULL OR p_digest IS NULL THEN
    RETURN jsonb_build_object('status', 'invalid');
  END IF;
  INSERT INTO public.benefitx_alert_prefs AS ap (member_id, new_offers, company_offers, expiring, digest)
  VALUES (v_member, p_new_offers, p_company_offers, p_expiring, p_digest)
  ON CONFLICT (member_id) DO UPDATE SET new_offers = EXCLUDED.new_offers, company_offers = EXCLUDED.company_offers,
    expiring = EXCLUDED.expiring, digest = EXCLUDED.digest, updated_at = now();
  RETURN jsonb_build_object('status', 'ok');
END $$;

-- From an email's unsubscribe link: no sign-in, the token only switches emails off.
CREATE OR REPLACE FUNCTION public.benefitx_site_unsubscribe(p_key text, p_token text, p_what text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_member uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' OR p_what NOT IN ('all', 'new_offers', 'expiring', 'digest') THEN
    RETURN jsonb_build_object('status', 'invalid');
  END IF;
  SELECT member_id INTO v_member FROM public.benefitx_alert_prefs WHERE unsub_token = p_token;
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'invalid'); END IF;
  UPDATE public.benefitx_alert_prefs SET
    new_offers     = CASE WHEN p_what IN ('all', 'new_offers') THEN false ELSE new_offers END,
    company_offers = CASE WHEN p_what IN ('all', 'new_offers') THEN false ELSE company_offers END,
    expiring       = CASE WHEN p_what IN ('all', 'expiring') THEN false ELSE expiring END,
    digest         = CASE WHEN p_what IN ('all', 'digest') THEN false ELSE digest END,
    updated_at = now()
  WHERE member_id = v_member;
  RETURN jsonb_build_object('status', 'ok', 'what', p_what);
END $$;

-- ── Email sender (agent key) ─────────────────────────────────────────────────
-- Picks who gets which email now, writes a 'queued' log row per email and returns what to send.
-- Rules: new offers at most once a day per person; a reminder once per claimed offer, 3 days
-- before it ends; the digest at most once every 6 days. Nobody verified in the last day gets a digest.
CREATE OR REPLACE FUNCTION public.benefitx_agent_mail_batch(p_key text, p_kind text, p_limit integer DEFAULT 50)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_out jsonb := '[]'::jsonb;
  v_limit int := greatest(1, least(coalesce(p_limit, 50), 200));
  r record; v_ids uuid[]; v_log uuid; v_token text; v_offers jsonb;
BEGIN
  IF NOT public.benefitx_agent_key_ok(p_key) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  IF p_kind NOT IN ('new_offers', 'expiring', 'digest') THEN RAISE EXCEPTION 'Unknown kind'; END IF;

  FOR r IN
    SELECT m.id, m.email, m.verified_at, m.employer_id
    FROM public.benefitx_members m
    LEFT JOIN public.benefitx_alert_prefs ap ON ap.member_id = m.id
    WHERE m.verified_at IS NOT NULL
      AND CASE p_kind
            WHEN 'new_offers' THEN (coalesce(ap.new_offers, true) OR coalesce(ap.company_offers, true))
              AND NOT EXISTS (SELECT 1 FROM public.benefitx_mail_log g WHERE g.member_id = m.id AND g.kind = 'new_offers' AND g.created_at > now() - interval '20 hours')
            WHEN 'expiring' THEN coalesce(ap.expiring, true)
            ELSE coalesce(ap.digest, true) AND m.verified_at < now() - interval '1 day'
              AND NOT EXISTS (SELECT 1 FROM public.benefitx_mail_log g WHERE g.member_id = m.id AND g.kind = 'digest' AND g.created_at > now() - interval '6 days')
          END
    ORDER BY m.verified_at
  LOOP
    EXIT WHEN jsonb_array_length(v_out) >= v_limit;

    IF p_kind = 'new_offers' THEN
      SELECT array_agg(x.listing_id ORDER BY x.went_live_at DESC) INTO v_ids FROM (
        SELECT mm.listing_id, mm.went_live_at FROM public.benefitx_member_matches(r.id) mm
        WHERE mm.went_live_at > greatest(now() - interval '48 hours', r.verified_at,
                coalesce((SELECT max(g.created_at) FROM public.benefitx_mail_log g WHERE g.member_id = r.id AND g.kind = 'new_offers'), '-infinity'))
        ORDER BY mm.went_live_at DESC LIMIT 6) x;
    ELSIF p_kind = 'expiring' THEN
      SELECT array_agg(x.listing_id ORDER BY x.valid_until) INTO v_ids FROM (
        SELECT cl.listing_id, ll.valid_until
        FROM public.benefitx_claims cl
        JOIN public.benefitx_live_listings() ll ON ll.listing_id = cl.listing_id
        WHERE cl.member_id = r.id AND cl.redeemed_at IS NULL
          AND ll.valid_until IS NOT NULL AND ll.valid_until <= now() + interval '3 days'
          AND NOT EXISTS (SELECT 1 FROM public.benefitx_mail_log g
                          WHERE g.member_id = r.id AND g.kind = 'expiring' AND cl.listing_id = ANY (g.listing_ids))
        ORDER BY ll.valid_until LIMIT 6) x;
    ELSE
      -- Followed and company offers first, then other offers they can use; newest first; at most 8.
      SELECT array_agg(x.listing_id ORDER BY x.rank, x.went_live_at DESC) INTO v_ids FROM (
        SELECT ll.listing_id, ll.went_live_at,
               CASE WHEN EXISTS (SELECT 1 FROM public.benefitx_member_matches(r.id) mm WHERE mm.listing_id = ll.listing_id) THEN 0 ELSE 1 END AS rank
        FROM public.benefitx_live_listings() ll
        WHERE (ll.audience IN ('public', 'all_verified') OR (ll.audience = 'selected_employers' AND r.employer_id = ANY (ll.employer_ids)))
          AND NOT EXISTS (SELECT 1 FROM public.benefitx_claims cl WHERE cl.member_id = r.id AND cl.listing_id = ll.listing_id)
        ORDER BY 3, ll.went_live_at DESC LIMIT 8) x;
    END IF;

    CONTINUE WHEN v_ids IS NULL OR cardinality(v_ids) = 0;

    INSERT INTO public.benefitx_alert_prefs (member_id) VALUES (r.id) ON CONFLICT (member_id) DO NOTHING;
    SELECT unsub_token INTO v_token FROM public.benefitx_alert_prefs WHERE member_id = r.id;
    INSERT INTO public.benefitx_mail_log (member_id, kind, listing_ids) VALUES (r.id, p_kind, v_ids) RETURNING id INTO v_log;

    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'id', ll.listing_id, 'title', ll.title, 'brand_name', ll.brand_name, 'brand_slug', ll.brand_slug,
             'audience', ll.audience, 'reward_type', ll.reward_type, 'discount_value', ll.discount_value,
             'ends_on', (ll.valid_until AT TIME ZONE 'Asia/Kolkata')::date)
             ORDER BY array_position(v_ids, ll.listing_id)), '[]'::jsonb)
      INTO v_offers
    FROM public.benefitx_live_listings() ll WHERE ll.listing_id = ANY (v_ids);

    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'log_id', v_log, 'email', r.email, 'unsub_token', v_token, 'offers', v_offers));
  END LOOP;
  RETURN v_out;
END $$;

CREATE OR REPLACE FUNCTION public.benefitx_agent_mail_done(p_key text, p_log uuid, p_ok boolean, p_error text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.benefitx_agent_key_ok(p_key) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  UPDATE public.benefitx_mail_log
     SET status = CASE WHEN p_ok THEN 'sent' ELSE 'failed' END,
         sent_at = CASE WHEN p_ok THEN now() END,
         error = CASE WHEN p_ok THEN NULL ELSE left(coalesce(p_error, 'failed'), 300) END
   WHERE id = p_log AND status = 'queued';
  RETURN jsonb_build_object('status', CASE WHEN FOUND THEN 'ok' ELSE 'not_found' END);
END $$;

-- ── Admin ─────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.benefitx_admin_alert_report(p_days integer DEFAULT 30)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_days int := greatest(1, least(coalesce(p_days, 30), 365));
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  RETURN jsonb_build_object(
    'members_following', (SELECT count(DISTINCT member_id) FROM public.benefitx_follows),
    'follows', (SELECT count(*) FROM public.benefitx_follows),
    'top', (SELECT coalesce(jsonb_agg(t ORDER BY t.n DESC, t.target), '[]'::jsonb) FROM (
              SELECT kind, target, count(*) AS n FROM public.benefitx_follows GROUP BY kind, target ORDER BY count(*) DESC, target LIMIT 10) t),
    'switched_off', (SELECT jsonb_build_object(
              'new_offers', count(*) FILTER (WHERE NOT new_offers), 'company_offers', count(*) FILTER (WHERE NOT company_offers),
              'expiring', count(*) FILTER (WHERE NOT expiring), 'digest', count(*) FILTER (WHERE NOT digest))
            FROM public.benefitx_alert_prefs),
    'emails', (SELECT coalesce(jsonb_object_agg(k, v), '{}'::jsonb) FROM (
              SELECT kind AS k, jsonb_build_object('sent', count(*) FILTER (WHERE status = 'sent'),
                       'failed', count(*) FILTER (WHERE status = 'failed'), 'queued', count(*) FILTER (WHERE status = 'queued')) AS v
              FROM public.benefitx_mail_log WHERE created_at > now() - make_interval(days => v_days) GROUP BY kind) e),
    'days', v_days
  );
END $$;

-- ── Grants ────────────────────────────────────────────────────────────────────
REVOKE ALL ON FUNCTION public.benefitx_slug(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.benefitx_site_follow(text, text, text, text, boolean) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_alerts(text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_alert_prefs(text, text, boolean, boolean, boolean, boolean) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_unsubscribe(text, text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_agent_mail_batch(text, text, integer) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_agent_mail_done(text, uuid, boolean, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_admin_alert_report(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_follow(text, text, text, text, boolean) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_alerts(text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_alert_prefs(text, text, boolean, boolean, boolean, boolean) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_unsubscribe(text, text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_agent_mail_batch(text, text, integer) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_agent_mail_done(text, uuid, boolean, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_alert_report(integer) TO authenticated;
