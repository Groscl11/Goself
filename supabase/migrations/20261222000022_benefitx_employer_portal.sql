-- BenefitX Employer / HR portal, part 2.
-- HR people sign in to the Goself dashboard with role 'employer' and are linked to one BenefitX employer here.
-- They see: a usage report (totals only, never which employee claimed what; any count of 1 or 2 is hidden),
-- an invite kit, announcements shown to their verified staff on the site, and a way to request brands.
-- Everything goes through SECURITY DEFINER functions; the tables have no direct access.

-- ---------- Who is HR for which employer ----------
CREATE TABLE IF NOT EXISTS public.benefitx_employer_hr (
  user_id     uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE,
  employer_id uuid NOT NULL REFERENCES public.benefitx_employers(id) ON DELETE CASCADE,
  added_by    uuid,
  created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS benefitx_employer_hr_employer ON public.benefitx_employer_hr (employer_id);
ALTER TABLE public.benefitx_employer_hr ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_employer_hr FROM anon, authenticated;

-- ---------- Announcements from HR to their staff ----------
CREATE TABLE IF NOT EXISTS public.benefitx_employer_notices (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  employer_id uuid NOT NULL REFERENCES public.benefitx_employers(id) ON DELETE CASCADE,
  title       text NOT NULL CHECK (length(btrim(title)) BETWEEN 3 AND 80),
  body        text NOT NULL CHECK (length(btrim(body)) BETWEEN 10 AND 600),
  link_url    text CHECK (link_url IS NULL OR (link_url ~ '^https://[a-z0-9.-]+\.[a-z]{2,}(/[^\s"''<>]*)?$' AND length(link_url) <= 300)),
  starts_on   date NOT NULL DEFAULT (now() AT TIME ZONE 'Asia/Kolkata')::date,
  ends_on     date NOT NULL,
  is_live     boolean NOT NULL DEFAULT true,
  created_by  uuid,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on AND ends_on <= starts_on + 90)
);
CREATE INDEX IF NOT EXISTS benefitx_employer_notices_employer ON public.benefitx_employer_notices (employer_id, ends_on);
ALTER TABLE public.benefitx_employer_notices ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_employer_notices FROM anon, authenticated;

-- HR requests land in the existing enquiries inbox as kind 'employer'.
ALTER TABLE public.benefitx_tickets DROP CONSTRAINT IF EXISTS benefitx_tickets_kind_check;
ALTER TABLE public.benefitx_tickets ADD CONSTRAINT benefitx_tickets_kind_check CHECK (kind = ANY (ARRAY['support', 'partnership', 'creator', 'employer']));

-- ---------- Audit ----------
CREATE OR REPLACE FUNCTION public.benefitx_employer_portal_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r jsonb := to_jsonb(CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END);
BEGIN
  IF TG_TABLE_NAME = 'benefitx_employer_notices' AND TG_OP = 'UPDATE' THEN NEW.updated_at := now(); END IF;
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(),
          CASE WHEN auth.uid() IS NULL THEN 'system' WHEN public.is_admin() THEN 'admin'
               WHEN EXISTS (SELECT 1 FROM public.benefitx_employer_hr h WHERE h.user_id = auth.uid()) THEN 'employer' ELSE 'user' END,
          CASE TG_TABLE_NAME WHEN 'benefitx_employer_hr' THEN 'benefitx.employer.hr.' ELSE 'benefitx.employer.notice.' END
            || CASE TG_OP WHEN 'INSERT' THEN 'added' WHEN 'UPDATE' THEN 'edited' ELSE 'removed' END,
          TG_TABLE_NAME, coalesce((r->>'id')::uuid, (r->>'user_id')::uuid),
          jsonb_build_object('employer_id', r->>'employer_id') || CASE WHEN TG_TABLE_NAME = 'benefitx_employer_notices'
            THEN jsonb_build_object('title', r->>'title', 'starts_on', r->>'starts_on', 'ends_on', r->>'ends_on', 'live', r->'is_live') ELSE '{}'::jsonb END);
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS benefitx_employer_hr_audit ON public.benefitx_employer_hr;
CREATE TRIGGER benefitx_employer_hr_audit BEFORE INSERT OR UPDATE OR DELETE ON public.benefitx_employer_hr
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_employer_portal_audit();
DROP TRIGGER IF EXISTS benefitx_employer_notices_audit ON public.benefitx_employer_notices;
CREATE TRIGGER benefitx_employer_notices_audit BEFORE INSERT OR UPDATE OR DELETE ON public.benefitx_employer_notices
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_employer_portal_audit();

-- ---------- Helpers ----------
-- The employer the signed-in HR person manages, or an error.
CREATE OR REPLACE FUNCTION public.benefitx_hr_employer()
RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE e uuid;
BEGIN
  SELECT h.employer_id INTO e FROM public.benefitx_employer_hr h
    JOIN public.profiles p ON p.id = h.user_id
    JOIN public.benefitx_employers x ON x.id = h.employer_id
   WHERE h.user_id = auth.uid() AND p.role = 'employer' AND x.is_active;
  IF e IS NULL THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  RETURN e;
END $$;
REVOKE ALL ON FUNCTION public.benefitx_hr_employer() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_hr_employer() TO authenticated;

-- Small counts are hidden so no single employee's activity can be worked out.
CREATE OR REPLACE FUNCTION public.benefitx_hr_k(n bigint)
RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$ SELECT CASE WHEN n BETWEEN 1 AND 2 THEN 'null'::jsonb ELSE to_jsonb(n) END $$;

-- ---------- Admin: link and unlink HR people ----------
CREATE OR REPLACE FUNCTION public.benefitx_admin_employer_hr(p_employer_id uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('user_id', h.user_id, 'employer_id', h.employer_id, 'email', p.email,
            'full_name', p.full_name, 'role', p.role, 'added_at', h.created_at) ORDER BY p.email), '[]'::jsonb)
            FROM public.benefitx_employer_hr h JOIN public.profiles p ON p.id = h.user_id
           WHERE p_employer_id IS NULL OR h.employer_id = p_employer_id);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_employer_hr(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_employer_hr(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_admin_employer_hr_link(p_user_id uuid, p_employer_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p record; e record;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  SELECT id, email, role INTO p FROM public.profiles WHERE id = p_user_id;
  SELECT id, name, domains INTO e FROM public.benefitx_employers WHERE id = p_employer_id;
  IF p.id IS NULL THEN RAISE EXCEPTION 'User not found'; END IF;
  IF e.id IS NULL THEN RAISE EXCEPTION 'Employer not found'; END IF;
  IF p.role <> 'employer' THEN RAISE EXCEPTION 'Set this user''s role to Employer (HR) first'; END IF;
  -- HR must use a work email on one of the employer's domains.
  IF NOT (lower(split_part(p.email, '@', 2)) = ANY (SELECT lower(d) FROM unnest(e.domains) d)) THEN
    RAISE EXCEPTION 'The email must be on one of % domains: %', e.name, array_to_string(e.domains, ', ');
  END IF;
  INSERT INTO public.benefitx_employer_hr (user_id, employer_id, added_by) VALUES (p_user_id, p_employer_id, auth.uid())
  ON CONFLICT (user_id) DO UPDATE SET employer_id = EXCLUDED.employer_id, added_by = EXCLUDED.added_by
  WHERE public.benefitx_employer_hr.employer_id IS DISTINCT FROM EXCLUDED.employer_id;
  RETURN jsonb_build_object('status', 'ok');
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_employer_hr_link(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_employer_hr_link(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_admin_employer_hr_unlink(p_user_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  DELETE FROM public.benefitx_employer_hr WHERE user_id = p_user_id;
  RETURN jsonb_build_object('status', 'ok');
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_employer_hr_unlink(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_employer_hr_unlink(uuid) TO authenticated;

-- ---------- HR: who am I ----------
CREATE OR REPLACE FUNCTION public.benefitx_hr_me()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE e uuid := public.benefitx_hr_employer();
BEGIN
  RETURN (SELECT jsonb_build_object('employer_id', x.id, 'slug', x.slug, 'name', x.name, 'domains', x.domains, 'logo_url', x.logo_url,
            'email', (SELECT email FROM public.profiles WHERE id = auth.uid()),
            'colleagues', (SELECT coalesce(jsonb_agg(p.email ORDER BY p.email), '[]'::jsonb) FROM public.benefitx_employer_hr h
                             JOIN public.profiles p ON p.id = h.user_id WHERE h.employer_id = e))
            FROM public.benefitx_employers x WHERE x.id = e);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_hr_me() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_hr_me() TO authenticated;

-- ---------- HR: usage report ----------
CREATE OR REPLACE FUNCTION public.benefitx_hr_report(p_months int DEFAULT 6)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  e uuid := public.benefitx_hr_employer();
  m int := greatest(1, least(coalesce(p_months, 6), 12));
  since date := (date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata') - make_interval(months => m - 1))::date;
BEGIN
  RETURN (
    WITH mem AS (SELECT id, verified_at FROM public.benefitx_members WHERE employer_id = e AND verified_at IS NOT NULL),
         cl AS (SELECT c.member_id, c.claimed_at, c.redeemed_at, l.category, coalesce(b.name, 'Other') AS brand
                  FROM public.benefitx_claims c JOIN mem ON mem.id = c.member_id
                  JOIN public.benefitx_listings l ON l.id = c.listing_id
                  LEFT JOIN public.rewards r ON r.id = l.offer_id LEFT JOIN public.brands b ON b.id = r.brand_id
                 WHERE (c.claimed_at AT TIME ZONE 'Asia/Kolkata')::date >= since),
         months AS (SELECT generate_series(since, (now() AT TIME ZONE 'Asia/Kolkata')::date, interval '1 month')::date AS mo)
    SELECT jsonb_build_object(
      'since', since, 'months_back', m, 'hidden_below', 3,
      'staff_verified', public.benefitx_hr_k((SELECT count(*) FROM mem)),
      'new_verified', public.benefitx_hr_k((SELECT count(*) FROM mem WHERE (verified_at AT TIME ZONE 'Asia/Kolkata')::date >= since)),
      'staff_who_claimed', public.benefitx_hr_k((SELECT count(DISTINCT member_id) FROM cl)),
      'offers_unlocked', public.benefitx_hr_k((SELECT count(*) FROM cl)),
      'marked_used', public.benefitx_hr_k((SELECT count(*) FROM cl WHERE redeemed_at IS NOT NULL)),
      'offers_available', (SELECT count(*) FROM public.benefitx_live_listings() x
                            WHERE x.audience = 'all_verified' OR (x.audience = 'selected_employers' AND e = ANY (x.employer_ids))),
      'by_month', (SELECT jsonb_agg(jsonb_build_object('month', to_char(mo, 'YYYY-MM'),
                      'verified', public.benefitx_hr_k((SELECT count(*) FROM mem WHERE date_trunc('month', verified_at AT TIME ZONE 'Asia/Kolkata')::date = mo)),
                      'unlocked', public.benefitx_hr_k((SELECT count(*) FROM cl WHERE date_trunc('month', claimed_at AT TIME ZONE 'Asia/Kolkata')::date = mo)))
                    ORDER BY mo) FROM months),
      'top_brands', (SELECT coalesce(jsonb_agg(jsonb_build_object('name', brand, 'unlocked', n) ORDER BY n DESC, brand), '[]'::jsonb)
                       FROM (SELECT brand, count(*) n FROM cl GROUP BY brand HAVING count(*) >= 3 ORDER BY 2 DESC LIMIT 8) t),
      'top_categories', (SELECT coalesce(jsonb_agg(jsonb_build_object('category', category, 'unlocked', n) ORDER BY n DESC, category), '[]'::jsonb)
                       FROM (SELECT category, count(*) n FROM cl GROUP BY category HAVING count(*) >= 3 ORDER BY 2 DESC LIMIT 8) t)
    )
  );
END $$;
REVOKE ALL ON FUNCTION public.benefitx_hr_report(int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_hr_report(int) TO authenticated;

-- ---------- HR: announcements ----------
CREATE OR REPLACE FUNCTION public.benefitx_hr_notices()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE e uuid := public.benefitx_hr_employer();
BEGIN
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'title', n.title, 'body', n.body, 'link_url', n.link_url,
            'starts_on', n.starts_on, 'ends_on', n.ends_on, 'is_live', n.is_live, 'updated_at', n.updated_at,
            'created_by', (SELECT email FROM public.profiles WHERE id = n.created_by)) ORDER BY n.starts_on DESC, n.created_at DESC), '[]'::jsonb)
            FROM public.benefitx_employer_notices n WHERE n.employer_id = e);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_hr_notices() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_hr_notices() TO authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_hr_notice_save(p_id uuid, p_title text, p_body text, p_link_url text,
  p_starts_on date, p_ends_on date, p_live boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE e uuid := public.benefitx_hr_employer(); nid uuid;
BEGIN
  IF p_id IS NULL THEN
    IF (SELECT count(*) FROM public.benefitx_employer_notices WHERE employer_id = e AND created_at > now() - interval '1 day') >= 10 THEN
      RAISE EXCEPTION 'You can add up to 10 announcements a day';
    END IF;
    INSERT INTO public.benefitx_employer_notices (employer_id, title, body, link_url, starts_on, ends_on, is_live, created_by)
    VALUES (e, btrim(p_title), btrim(p_body), nullif(btrim(p_link_url), ''), p_starts_on, p_ends_on, coalesce(p_live, true), auth.uid())
    RETURNING id INTO nid;
  ELSE
    UPDATE public.benefitx_employer_notices SET title = btrim(p_title), body = btrim(p_body), link_url = nullif(btrim(p_link_url), ''),
           starts_on = p_starts_on, ends_on = p_ends_on, is_live = coalesce(p_live, true)
     WHERE id = p_id AND employer_id = e RETURNING id INTO nid;
    IF nid IS NULL THEN RAISE EXCEPTION 'Announcement not found'; END IF;
  END IF;
  RETURN jsonb_build_object('status', 'ok', 'id', nid);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_hr_notice_save(uuid, text, text, text, date, date, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_hr_notice_save(uuid, text, text, text, date, date, boolean) TO authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_hr_notice_delete(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE e uuid := public.benefitx_hr_employer();
BEGIN
  DELETE FROM public.benefitx_employer_notices WHERE id = p_id AND employer_id = e;
  RETURN jsonb_build_object('status', 'ok');
END $$;
REVOKE ALL ON FUNCTION public.benefitx_hr_notice_delete(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_hr_notice_delete(uuid) TO authenticated;

-- ---------- HR: request brands or categories ----------
CREATE OR REPLACE FUNCTION public.benefitx_hr_request(p_topic text, p_message text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE e uuid := public.benefitx_hr_employer(); p record; x record; ref text;
BEGIN
  IF p_topic NOT IN ('A brand', 'A category', 'Something else') THEN RAISE EXCEPTION 'Pick what you are asking for'; END IF;
  IF length(btrim(coalesce(p_message, ''))) NOT BETWEEN 10 AND 2000 THEN RAISE EXCEPTION 'Write 10 to 2,000 characters'; END IF;
  IF (SELECT count(*) FROM public.benefitx_tickets t WHERE t.kind = 'employer' AND t.details->>'employer_id' = e::text
        AND t.created_at > now() - interval '1 day') >= 20 THEN
    RAISE EXCEPTION 'You can send up to 20 requests a day';
  END IF;
  SELECT email, full_name INTO p FROM public.profiles WHERE id = auth.uid();
  SELECT name, slug INTO x FROM public.benefitx_employers WHERE id = e;
  ref := 'BX-' || upper(substr(md5(gen_random_uuid()::text), 1, 8));
  INSERT INTO public.benefitx_tickets (ref, kind, name, email, company, topic, message, details)
  VALUES (ref, 'employer', left(coalesce(nullif(btrim(p.full_name), ''), split_part(p.email, '@', 1)), 100), p.email, left(x.name, 120),
          'HR request: ' || lower(p_topic), btrim(p_message), jsonb_build_object('employer_id', e, 'employer_slug', x.slug, 'hr_user_id', auth.uid()));
  RETURN jsonb_build_object('status', 'ok', 'ref', ref);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_hr_request(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_hr_request(text, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_hr_requests()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE e uuid := public.benefitx_hr_employer();
BEGIN
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('ref', t.ref, 'topic', t.topic, 'message', t.message, 'status', t.status,
            'resolution', t.resolution, 'created_at', t.created_at, 'by', t.email) ORDER BY t.created_at DESC), '[]'::jsonb)
            FROM public.benefitx_tickets t WHERE t.kind = 'employer' AND t.details->>'employer_id' = e::text);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_hr_requests() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_hr_requests() TO authenticated;

-- ---------- Site: announcements for the signed-in employee ----------
CREATE OR REPLACE FUNCTION public.benefitx_site_notices(p_key text, p_session_hash text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE mid uuid; e uuid; today date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  mid := public.benefitx_session_member(p_session_hash);
  IF mid IS NULL THEN RETURN '[]'::jsonb; END IF;
  SELECT m.employer_id INTO e FROM public.benefitx_members m JOIN public.benefitx_employers x ON x.id = m.employer_id AND x.is_active WHERE m.id = mid;
  IF e IS NULL THEN RETURN '[]'::jsonb; END IF;
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'title', n.title, 'body', n.body, 'link_url', n.link_url, 'starts_on', n.starts_on)
            ORDER BY n.starts_on DESC, n.created_at DESC), '[]'::jsonb)
            FROM (SELECT * FROM public.benefitx_employer_notices WHERE employer_id = e AND is_live AND today BETWEEN starts_on AND ends_on
                   ORDER BY starts_on DESC, created_at DESC LIMIT 5) n);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_site_notices(text, text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_notices(text, text) TO anon;
