-- BenefitX admin foundation
-- ---------------------------------------------------------------------------
-- BenefitX is a channel on top of RewardHub: it lists offers that already
-- live in `rewards` (with their code pools in `offer_codes`) for verified
-- corporate employees. Nothing here changes an existing Goself table; it adds
-- `benefitx_*` tables, one inactive channel client, and admin-only functions.
--
-- Access model (this migration): platform admins only. Store, brand and the
-- BenefitX site get their own narrowly scoped access in later migrations.
-- ---------------------------------------------------------------------------

-- 1. Channel client ---------------------------------------------------------
-- Offers are handed out through `offer_distributions`, keyed by a client. The
-- BenefitX channel is that client. It stays inactive so it never appears in
-- public client lookups or store pickers.
INSERT INTO public.clients (name, slug, description, contact_email, is_active, registration_enabled)
SELECT 'BenefitX', 'benefitx', 'Corporate-employee offers channel (internal)', 'benefitx@goself.in', false, false
WHERE NOT EXISTS (SELECT 1 FROM public.clients WHERE slug = 'benefitx');

-- 2. Employers --------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.benefitx_employers (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug        text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  name        text NOT NULL CHECK (length(btrim(name)) BETWEEN 2 AND 80),
  domains     text[] NOT NULL DEFAULT '{}',
  color       text CHECK (color IS NULL OR color ~ '^#[0-9a-fA-F]{6}$'),
  logo_url    text,
  is_active   boolean NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE OR REPLACE FUNCTION public.benefitx_employers_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  d text;
  cleaned text[] := '{}';
  clash text;
BEGIN
  FOREACH d IN ARRAY coalesce(NEW.domains, '{}') LOOP
    d := lower(btrim(d));
    d := regexp_replace(d, '^@', '');
    IF d = '' THEN CONTINUE; END IF;
    IF d !~ '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$' THEN
      RAISE EXCEPTION '"%" is not a valid email domain', d USING ERRCODE = 'check_violation';
    END IF;
    -- A personal mailbox provider can never prove where someone works.
    IF d = ANY (ARRAY['gmail.com','googlemail.com','yahoo.com','yahoo.in','yahoo.co.in','outlook.com',
                      'hotmail.com','live.com','msn.com','icloud.com','me.com','rediffmail.com',
                      'protonmail.com','proton.me','aol.com','zoho.com','gmx.com','yandex.com','mail.com']) THEN
      RAISE EXCEPTION '"%" is a personal email provider and cannot be an employer domain', d USING ERRCODE = 'check_violation';
    END IF;
    IF NOT d = ANY (cleaned) THEN cleaned := cleaned || d; END IF;
  END LOOP;

  SELECT e.name INTO clash
  FROM public.benefitx_employers e
  WHERE e.id <> NEW.id AND e.domains && cleaned
  LIMIT 1;
  IF clash IS NOT NULL THEN
    RAISE EXCEPTION 'One of these domains already belongs to %', clash USING ERRCODE = 'unique_violation';
  END IF;

  NEW.domains := cleaned;
  NEW.name := btrim(NEW.name);
  NEW.updated_at := now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_benefitx_employers_guard ON public.benefitx_employers;
CREATE TRIGGER trg_benefitx_employers_guard
  BEFORE INSERT OR UPDATE ON public.benefitx_employers
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_employers_guard();

CREATE INDEX IF NOT EXISTS idx_benefitx_employers_domains ON public.benefitx_employers USING gin (domains);

-- 3. Listings ---------------------------------------------------------------
-- One row per RewardHub offer shown on BenefitX. The offer itself (title,
-- value, codes, validity) stays in `rewards`; this row only holds what is
-- specific to BenefitX: who may unlock it, review state and verification.
CREATE TABLE IF NOT EXISTS public.benefitx_listings (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  offer_id          uuid NOT NULL UNIQUE REFERENCES public.rewards(id) ON DELETE CASCADE,
  status            text NOT NULL DEFAULT 'approved'
                    CHECK (status IN ('submitted','approved','live','paused','rejected')),
  source            text NOT NULL DEFAULT 'admin' CHECK (source IN ('admin','store','brand')),
  audience          text NOT NULL DEFAULT 'all_verified'
                    CHECK (audience IN ('all_verified','selected_employers','public')),
  employer_ids      uuid[] NOT NULL DEFAULT '{}',
  category          text NOT NULL DEFAULT 'shopping'
                    CHECK (category IN ('shopping','travel','food','electronics','health','finance','other')),
  public_comparison text CHECK (public_comparison IS NULL OR length(public_comparison) <= 160),
  verified_on       date,
  verified_by       text,
  review_note       text CHECK (review_note IS NULL OR length(review_note) <= 500),
  reviewed_by       uuid,
  reviewed_at       timestamptz,
  went_live_at      timestamptz,
  distribution_id   uuid REFERENCES public.offer_distributions(id) ON DELETE SET NULL,
  created_by        uuid,
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_benefitx_listings_status ON public.benefitx_listings (status);

-- How long a "checked" stamp stays good enough to take a listing live.
CREATE OR REPLACE FUNCTION public.benefitx_verification_window_days()
RETURNS integer LANGUAGE sql IMMUTABLE SET search_path = public AS $$ SELECT 30 $$;

CREATE OR REPLACE FUNCTION public.benefitx_listings_guard()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  r           public.rewards%ROWTYPE;
  channel_id  uuid;
  going_live  boolean;
  leaving_live boolean;
  codes_left  integer;
  missing     integer;
BEGIN
  NEW.updated_at := now();

  IF TG_OP = 'INSERT' THEN
    NEW.created_by := coalesce(NEW.created_by, auth.uid());
    IF NEW.status = 'live' THEN
      RAISE EXCEPTION 'A listing cannot be created live. Add it, check it, then make it live.' USING ERRCODE = 'check_violation';
    END IF;
  ELSE
    NEW.offer_id := OLD.offer_id;       -- a listing never changes which offer it points at
    NEW.created_by := OLD.created_by;
    NEW.created_at := OLD.created_at;
  END IF;

  -- Selected employers must exist.
  IF NEW.audience <> 'selected_employers' THEN
    NEW.employer_ids := '{}';
  ELSE
    SELECT count(*) INTO missing
    FROM unnest(NEW.employer_ids) AS x(id)
    WHERE NOT EXISTS (SELECT 1 FROM public.benefitx_employers e WHERE e.id = x.id);
    IF missing > 0 THEN
      RAISE EXCEPTION 'One of the selected employers no longer exists' USING ERRCODE = 'foreign_key_violation';
    END IF;
  END IF;

  -- Verification stamp: a signed-in person can only sign as themselves.
  -- Only the server (no signed-in user) may record an agent check.
  IF NEW.verified_on IS DISTINCT FROM (CASE WHEN TG_OP = 'UPDATE' THEN OLD.verified_on END) THEN
    IF NEW.verified_on IS NOT NULL AND NEW.verified_on > current_date THEN
      RAISE EXCEPTION 'A check cannot be dated in the future' USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.verified_on IS NULL THEN
      NEW.verified_by := NULL;
    ELSIF auth.uid() IS NOT NULL THEN
      NEW.verified_by := coalesce(auth.jwt() ->> 'email', auth.uid()::text);
    ELSE
      NEW.verified_by := coalesce(NEW.verified_by, 'agent');
    END IF;
  ELSIF TG_OP = 'UPDATE' THEN
    NEW.verified_by := OLD.verified_by;
  END IF;

  going_live   := NEW.status = 'live' AND (TG_OP = 'INSERT' OR OLD.status <> 'live');
  leaving_live := TG_OP = 'UPDATE' AND OLD.status = 'live' AND NEW.status <> 'live';

  IF TG_OP = 'UPDATE' AND NEW.status IS DISTINCT FROM OLD.status THEN
    IF NEW.status IN ('approved','rejected') THEN
      NEW.reviewed_by := auth.uid();
      NEW.reviewed_at := now();
    END IF;
    IF NEW.status = 'rejected' AND coalesce(btrim(NEW.review_note), '') = '' THEN
      RAISE EXCEPTION 'Give a reason when rejecting a listing' USING ERRCODE = 'check_violation';
    END IF;
  END IF;

  IF going_live THEN
    IF OLD.status NOT IN ('approved','paused') THEN
      RAISE EXCEPTION 'Approve this listing before making it live' USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.verified_on IS NULL
       OR NEW.verified_on < current_date - public.benefitx_verification_window_days() THEN
      RAISE EXCEPTION 'Check this offer first: it has no check in the last % days', public.benefitx_verification_window_days()
        USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.audience = 'selected_employers' AND cardinality(NEW.employer_ids) = 0 THEN
      RAISE EXCEPTION 'Pick at least one employer, or open it to all verified employees' USING ERRCODE = 'check_violation';
    END IF;

    SELECT * INTO r FROM public.rewards WHERE id = NEW.offer_id;
    IF r.status IS DISTINCT FROM 'active'::public.reward_status THEN
      RAISE EXCEPTION 'The offer is not active in RewardHub' USING ERRCODE = 'check_violation';
    END IF;
    IF r.valid_until IS NOT NULL AND r.valid_until <= now() THEN
      RAISE EXCEPTION 'The offer has expired in RewardHub' USING ERRCODE = 'check_violation';
    END IF;
    IF r.coupon_type = 'unique'::public.coupon_type THEN
      SELECT count(*) INTO codes_left FROM public.offer_codes oc
      WHERE oc.offer_id = NEW.offer_id AND oc.status = 'available'
        AND (oc.expires_at IS NULL OR oc.expires_at > now());
      IF codes_left = 0 THEN
        RAISE EXCEPTION 'No unused codes left for this offer. Upload codes first.' USING ERRCODE = 'check_violation';
      END IF;
    ELSIF coalesce(btrim(r.generic_coupon_code), '') = '' AND coalesce(btrim(r.redemption_link), '') = '' THEN
      RAISE EXCEPTION 'The offer has no code or redemption link' USING ERRCODE = 'check_violation';
    END IF;

    NEW.went_live_at := coalesce(NEW.went_live_at, now());

    -- Record BenefitX as a distributor of this offer, the same way a store
    -- adopting a marketplace offer is recorded.
    SELECT id INTO channel_id FROM public.clients WHERE slug = 'benefitx';
    IF channel_id IS NULL THEN
      RAISE EXCEPTION 'BenefitX channel is not set up' USING ERRCODE = 'check_violation';
    END IF;
    IF NEW.distribution_id IS NULL THEN
      SELECT d.id INTO NEW.distribution_id FROM public.offer_distributions d
      WHERE d.offer_id = NEW.offer_id AND d.distributing_client_id = channel_id LIMIT 1;
    END IF;
    IF NEW.distribution_id IS NULL THEN
      INSERT INTO public.offer_distributions (offer_id, distributing_client_id, access_type, max_per_member, is_active)
      VALUES (NEW.offer_id, channel_id, 'benefitx', 1, true)
      RETURNING id INTO NEW.distribution_id;
    ELSE
      UPDATE public.offer_distributions SET is_active = true, updated_at = now() WHERE id = NEW.distribution_id;
    END IF;
  ELSIF leaving_live AND NEW.distribution_id IS NOT NULL THEN
    UPDATE public.offer_distributions SET is_active = false, updated_at = now() WHERE id = NEW.distribution_id;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_benefitx_listings_guard ON public.benefitx_listings;
CREATE TRIGGER trg_benefitx_listings_guard
  BEFORE INSERT OR UPDATE ON public.benefitx_listings
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_listings_guard();

-- Every change to a listing or employer is written to the existing audit log.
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
      meta := jsonb_build_object('offer_id', NEW.offer_id, 'status', NEW.status, 'audience', NEW.audience);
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
  VALUES (auth.uid(), CASE WHEN auth.uid() IS NULL THEN 'system' ELSE 'admin' END, act, TG_TABLE_NAME, row_id, meta);
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_benefitx_listings_audit ON public.benefitx_listings;
CREATE TRIGGER trg_benefitx_listings_audit
  AFTER INSERT OR UPDATE OR DELETE ON public.benefitx_listings
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_audit();

DROP TRIGGER IF EXISTS trg_benefitx_employers_audit ON public.benefitx_employers;
CREATE TRIGGER trg_benefitx_employers_audit
  AFTER INSERT OR UPDATE OR DELETE ON public.benefitx_employers
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_audit();

-- An employer that listings still point at cannot be deleted; hide it instead.
CREATE OR REPLACE FUNCTION public.benefitx_employers_block_delete()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.benefitx_listings l WHERE OLD.id = ANY (l.employer_ids)) THEN
    RAISE EXCEPTION 'Listings still target %. Hide the employer instead of deleting it.', OLD.name USING ERRCODE = 'foreign_key_violation';
  END IF;
  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS trg_benefitx_employers_block_delete ON public.benefitx_employers;
CREATE TRIGGER trg_benefitx_employers_block_delete
  BEFORE DELETE ON public.benefitx_employers
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_employers_block_delete();

-- 4. Employees, claims, traffic ----------------------------------------------
-- Written by the BenefitX site (server side) in a later step; read-only here.
CREATE TABLE IF NOT EXISTS public.benefitx_members (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  email          text NOT NULL UNIQUE CHECK (email = lower(email) AND email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  domain         text NOT NULL,
  employer_id    uuid REFERENCES public.benefitx_employers(id) ON DELETE SET NULL,
  member_user_id uuid REFERENCES public.member_users(id) ON DELETE SET NULL,
  verified_at    timestamptz,
  created_at     timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_benefitx_members_employer ON public.benefitx_members (employer_id);

CREATE TABLE IF NOT EXISTS public.benefitx_claims (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  listing_id        uuid NOT NULL REFERENCES public.benefitx_listings(id) ON DELETE CASCADE,
  member_id         uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  offer_code_id     uuid REFERENCES public.offer_codes(id) ON DELETE SET NULL,
  claimed_at        timestamptz NOT NULL DEFAULT now(),
  redeemed_at       timestamptz,
  redemption_source text,
  UNIQUE (listing_id, member_id)
);
CREATE INDEX IF NOT EXISTS idx_benefitx_claims_member ON public.benefitx_claims (member_id);

CREATE TABLE IF NOT EXISTS public.benefitx_page_views (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  path          text NOT NULL CHECK (length(path) <= 300),
  kind          text NOT NULL DEFAULT 'other',
  employer_slug text,
  brand_slug    text,
  source        text NOT NULL DEFAULT 'direct',
  referrer_host text,
  device        text,
  bot           text,
  visitor       text,
  created_at    timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_benefitx_page_views_created ON public.benefitx_page_views (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_benefitx_page_views_path ON public.benefitx_page_views (path, created_at DESC);

CREATE TABLE IF NOT EXISTS public.benefitx_events (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  type        text NOT NULL CHECK (type IN ('unlock_click','verify_click','verify_sent','verified','claim')),
  path        text CHECK (path IS NULL OR length(path) <= 300),
  listing_id  uuid REFERENCES public.benefitx_listings(id) ON DELETE SET NULL,
  visitor     text,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_benefitx_events_created ON public.benefitx_events (created_at DESC);

-- 5. Row-level security: admins only ------------------------------------------
ALTER TABLE public.benefitx_employers  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_listings   ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_members    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_claims     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_page_views ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_events     ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.benefitx_employers, public.benefitx_listings, public.benefitx_members,
              public.benefitx_claims, public.benefitx_page_views, public.benefitx_events
  FROM PUBLIC, anon, authenticated;

GRANT SELECT, INSERT, UPDATE, DELETE ON public.benefitx_employers, public.benefitx_listings TO authenticated;
GRANT SELECT ON public.benefitx_claims, public.benefitx_page_views, public.benefitx_events TO authenticated;
-- benefitx_members: no direct access for signed-in users at all. Admins read
-- it only through benefitx_admin_members(), which masks the address.

DROP POLICY IF EXISTS "Admins manage BenefitX employers" ON public.benefitx_employers;
CREATE POLICY "Admins manage BenefitX employers" ON public.benefitx_employers
  FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());

DROP POLICY IF EXISTS "Admins manage BenefitX listings" ON public.benefitx_listings;
CREATE POLICY "Admins manage BenefitX listings" ON public.benefitx_listings
  FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());

DROP POLICY IF EXISTS "Admins read BenefitX claims" ON public.benefitx_claims;
CREATE POLICY "Admins read BenefitX claims" ON public.benefitx_claims
  FOR SELECT TO authenticated USING (public.is_admin());

DROP POLICY IF EXISTS "Admins read BenefitX page views" ON public.benefitx_page_views;
CREATE POLICY "Admins read BenefitX page views" ON public.benefitx_page_views
  FOR SELECT TO authenticated USING (public.is_admin());

DROP POLICY IF EXISTS "Admins read BenefitX events" ON public.benefitx_events;
CREATE POLICY "Admins read BenefitX events" ON public.benefitx_events
  FOR SELECT TO authenticated USING (public.is_admin());

-- 6. Admin read functions ------------------------------------------------------
-- Code counts per listed offer. Never returns a code.
CREATE OR REPLACE FUNCTION public.benefitx_admin_code_stats()
RETURNS TABLE (offer_id uuid, total bigint, available bigint, assigned bigint, redeemed bigint)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN QUERY
  SELECT oc.offer_id,
         count(*),
         count(*) FILTER (WHERE oc.status = 'available' AND (oc.expires_at IS NULL OR oc.expires_at > now())),
         count(*) FILTER (WHERE oc.status = 'assigned'),
         count(*) FILTER (WHERE oc.status IN ('redeemed','used') OR oc.redeemed_at IS NOT NULL)
  FROM public.offer_codes oc
  WHERE oc.offer_id IN (SELECT l.offer_id FROM public.benefitx_listings l)
  GROUP BY oc.offer_id;
END;
$$;

-- Verified employees with the address masked (a***@company.com).
CREATE OR REPLACE FUNCTION public.benefitx_admin_members(p_limit integer DEFAULT 200)
RETURNS TABLE (id uuid, email_masked text, domain text, employer_id uuid, employer_name text,
               verified_at timestamptz, created_at timestamptz, claims bigint)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN QUERY
  SELECT m.id,
         left(m.email, 1) || '***@' || m.domain,
         m.domain, m.employer_id, e.name, m.verified_at, m.created_at,
         (SELECT count(*) FROM public.benefitx_claims c WHERE c.member_id = m.id)
  FROM public.benefitx_members m
  LEFT JOIN public.benefitx_employers e ON e.id = m.employer_id
  ORDER BY m.created_at DESC
  LIMIT least(greatest(coalesce(p_limit, 200), 1), 1000);
END;
$$;

-- Headline numbers for the BenefitX overview.
CREATE OR REPLACE FUNCTION public.benefitx_admin_overview(p_days integer DEFAULT 30)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  d integer := least(greatest(coalesce(p_days, 30), 1), 365);
  since timestamptz := now() - make_interval(days => d);
  result jsonb;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;

  SELECT jsonb_build_object(
    'days', d,
    'listings', (SELECT coalesce(jsonb_object_agg(s, c), '{}'::jsonb)
                 FROM (SELECT status AS s, count(*) AS c FROM public.benefitx_listings GROUP BY status) x),
    'stale_live', (SELECT count(*) FROM public.benefitx_listings
                   WHERE status = 'live'
                     AND (verified_on IS NULL OR verified_on < current_date - public.benefitx_verification_window_days())),
    'employers', (SELECT count(*) FROM public.benefitx_employers WHERE is_active),
    'members_total', (SELECT count(*) FROM public.benefitx_members),
    'members_verified', (SELECT count(*) FROM public.benefitx_members WHERE verified_at IS NOT NULL),
    'members_new', (SELECT count(*) FROM public.benefitx_members WHERE created_at >= since),
    'claims', (SELECT count(*) FROM public.benefitx_claims WHERE claimed_at >= since),
    'redeemed', (SELECT count(*) FROM public.benefitx_claims WHERE redeemed_at >= since),
    'views', (SELECT count(*) FROM public.benefitx_page_views WHERE created_at >= since AND bot IS NULL),
    'visitors', (SELECT count(DISTINCT visitor) FROM public.benefitx_page_views WHERE created_at >= since AND bot IS NULL),
    'unlock_clicks', (SELECT count(*) FROM public.benefitx_events WHERE created_at >= since AND type = 'unlock_click'),
    'sources', (SELECT coalesce(jsonb_agg(jsonb_build_object('source', source, 'views', c) ORDER BY c DESC), '[]'::jsonb)
                FROM (SELECT source, count(*) AS c FROM public.benefitx_page_views
                      WHERE created_at >= since AND bot IS NULL GROUP BY source) x),
    'crawlers', (SELECT coalesce(jsonb_agg(jsonb_build_object('bot', bot, 'hits', c) ORDER BY c DESC), '[]'::jsonb)
                 FROM (SELECT bot, count(*) AS c FROM public.benefitx_page_views
                       WHERE created_at >= since AND bot IS NOT NULL GROUP BY bot) x),
    'top_pages', (SELECT coalesce(jsonb_agg(jsonb_build_object('path', path, 'views', c, 'visitors', v) ORDER BY c DESC), '[]'::jsonb)
                  FROM (SELECT path, count(*) AS c, count(DISTINCT visitor) AS v FROM public.benefitx_page_views
                        WHERE created_at >= since AND bot IS NULL GROUP BY path ORDER BY count(*) DESC LIMIT 15) x),
    'per_day', (SELECT coalesce(jsonb_agg(jsonb_build_object('day', day, 'views', c) ORDER BY day), '[]'::jsonb)
                FROM (SELECT (created_at AT TIME ZONE 'Asia/Kolkata')::date AS day, count(*) AS c
                      FROM public.benefitx_page_views
                      WHERE created_at >= since AND bot IS NULL GROUP BY 1) x)
  ) INTO result;
  RETURN result;
END;
$$;

-- Functions are callable by signed-in users only; each one checks is_admin().
REVOKE ALL ON FUNCTION public.benefitx_admin_code_stats()            FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_members(integer)        FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_overview(integer)       FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_code_stats()         TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_members(integer)     TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_overview(integer)    TO authenticated;

-- Trigger functions are never meant to be called directly.
REVOKE ALL ON FUNCTION public.benefitx_employers_guard()             FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_listings_guard()              FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_audit()                       FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_employers_block_delete()      FROM PUBLIC, anon, authenticated;
