-- BenefitX students group.
-- A student proves a college email the same way an employee proves a work email (6-digit code).
-- College email = a domain ending .ac.in / .edu.in / .edu / .ac.xx / .edu.xx, or one the BenefitX team added
-- (for colleges on other domains). A domain that belongs to an employer on BenefitX counts as work, not college,
-- so university staff listed as an employer stay employees.
-- New listing audience 'students': only verified students can unlock it. 'all_verified' (every verified employee)
-- no longer includes students, so offers negotiated for employees stay with employees.
-- Who-can-unlock is now decided in one place, benefitx_audience_ok, used by claiming and by the alert emails.

-- ---------- College domains added by the team ----------
CREATE TABLE IF NOT EXISTS public.benefitx_student_domains (
  domain      text PRIMARY KEY CHECK (domain = lower(domain) AND domain ~ '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$'),
  institution text NOT NULL CHECK (length(btrim(institution)) BETWEEN 2 AND 120),
  added_by    uuid,
  created_at  timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.benefitx_student_domains ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_student_domains FROM anon, authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_student_domains_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r public.benefitx_student_domains := CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
BEGIN
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), CASE WHEN auth.uid() IS NULL THEN 'system' ELSE 'admin' END,
          'benefitx.student_domain.' || CASE TG_OP WHEN 'INSERT' THEN 'added' WHEN 'UPDATE' THEN 'edited' ELSE 'removed' END,
          'benefitx_student_domains', NULL, jsonb_build_object('domain', r.domain, 'institution', r.institution));
  RETURN r;
END $$;
DROP TRIGGER IF EXISTS benefitx_student_domains_audit ON public.benefitx_student_domains;
CREATE TRIGGER benefitx_student_domains_audit AFTER INSERT OR UPDATE OR DELETE ON public.benefitx_student_domains
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_student_domains_audit();

CREATE OR REPLACE FUNCTION public.benefitx_is_student_domain(p_domain text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT CASE
    WHEN coalesce(p_domain, '') = '' OR public.benefitx_is_personal_domain(p_domain) THEN false
    WHEN EXISTS (SELECT 1 FROM public.benefitx_employers e WHERE e.is_active AND lower(p_domain) = ANY (e.domains)) THEN false
    ELSE lower(p_domain) ~ '\.(ac|edu)\.in$' OR lower(p_domain) ~ '\.edu$' OR lower(p_domain) ~ '\.(ac|edu)\.[a-z]{2}$'
      OR EXISTS (SELECT 1 FROM public.benefitx_student_domains s WHERE lower(p_domain) = s.domain OR lower(p_domain) LIKE '%.' || s.domain)
  END;
$$;
REVOKE ALL ON FUNCTION public.benefitx_is_student_domain(text) FROM PUBLIC, anon, authenticated;

-- ---------- Members ----------
ALTER TABLE public.benefitx_members ADD COLUMN IF NOT EXISTS is_student boolean NOT NULL DEFAULT false;
UPDATE public.benefitx_members SET is_student = public.benefitx_is_student_domain(domain) WHERE is_student IS DISTINCT FROM public.benefitx_is_student_domain(domain);

CREATE OR REPLACE FUNCTION public.benefitx_members_student()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  NEW.is_student := public.benefitx_is_student_domain(NEW.domain);
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS benefitx_members_student ON public.benefitx_members;
CREATE TRIGGER benefitx_members_student BEFORE INSERT OR UPDATE OF domain, verified_at ON public.benefitx_members
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_members_student();

-- ---------- Audience ----------
ALTER TABLE public.benefitx_listings DROP CONSTRAINT IF EXISTS benefitx_listings_audience_check;
ALTER TABLE public.benefitx_listings ADD CONSTRAINT benefitx_listings_audience_check
  CHECK (audience = ANY (ARRAY['all_verified', 'selected_employers', 'public', 'students']));

/** Can a verified member with this employer / student status unlock a listing with this audience? */
CREATE OR REPLACE FUNCTION public.benefitx_audience_ok(p_audience text, p_employer_ids uuid[], p_employer uuid, p_student boolean)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT CASE p_audience
    WHEN 'public' THEN true
    WHEN 'all_verified' THEN NOT coalesce(p_student, false)
    WHEN 'students' THEN coalesce(p_student, false)
    WHEN 'selected_employers' THEN p_employer IS NOT NULL AND p_employer = ANY (p_employer_ids)
      AND EXISTS (SELECT 1 FROM public.benefitx_employers e WHERE e.id = p_employer AND e.is_active)
    ELSE false END;
$$;
REVOKE ALL ON FUNCTION public.benefitx_audience_ok(text, uuid[], uuid, boolean) FROM PUBLIC, anon, authenticated;

-- ---------- Patch existing functions to use it (each edit must match exactly once) ----------
DO $mig$
DECLARE
  f text; def text; a text; b text; edits text[][] := ARRAY[
    ['benefitx_site_claim',
     $a$  IF v_listing.audience = 'selected_employers'
     AND (v_member.employer_id IS NULL OR NOT v_member.employer_id = ANY (v_listing.employer_ids)
          OR NOT EXISTS (SELECT 1 FROM public.benefitx_employers e WHERE e.id = v_member.employer_id AND e.is_active)) THEN$a$,
     $b$  IF NOT public.benefitx_audience_ok(v_listing.audience, v_listing.employer_ids, v_member.employer_id, v_member.is_student) THEN$b$],
    ['benefitx_member_matches',
     $a$SELECT mm.id, mm.employer_id,$a$, $b$SELECT mm.id, mm.employer_id, mm.is_student,$b$],
    ['benefitx_member_matches',
     $a$WHERE (x.audience IN ('public', 'all_verified') OR (x.audience = 'selected_employers' AND m.employer_id = ANY (x.employer_ids)))$a$,
     $b$WHERE public.benefitx_audience_ok(x.audience, x.employer_ids, m.employer_id, m.is_student)$b$],
    ['benefitx_agent_mail_batch',
     $a$SELECT m.id, m.email, m.verified_at, m.employer_id$a$, $b$SELECT m.id, m.email, m.verified_at, m.employer_id, m.is_student$b$],
    ['benefitx_agent_mail_batch',
     $a$WHERE (ll.audience IN ('public', 'all_verified') OR (ll.audience = 'selected_employers' AND r.employer_id = ANY (ll.employer_ids)))$a$,
     $b$WHERE public.benefitx_audience_ok(ll.audience, ll.employer_ids, r.employer_id, r.is_student)$b$],
    ['benefitx_portal_submit',
     $a$p_audience NOT IN ('all_verified', 'selected_employers')$a$, $b$p_audience NOT IN ('all_verified', 'selected_employers', 'students')$b$],
    ['benefitx_site_session',
     $a$'email', m.email, 'domain', m.domain,$a$, $b$'email', m.email, 'domain', m.domain, 'is_student', m.is_student,$b$],
    ['benefitx_site_otp_start',
     $a$RETURN jsonb_build_object('status', 'send', 'employer', v_emp);$a$,
     $b$RETURN jsonb_build_object('status', 'send', 'employer', v_emp, 'student', public.benefitx_is_student_domain(v_domain));$b$]
  ];
  i int;
BEGIN
  FOR i IN 1 .. array_length(edits, 1) LOOP
    f := edits[i][1]; a := edits[i][2]; b := edits[i][3];
    SELECT pg_get_functiondef(p.oid) INTO def FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = 'public' AND p.proname = f;
    IF def IS NULL THEN RAISE EXCEPTION 'Function % not found', f; END IF;
    IF (length(def) - length(replace(def, a, ''))) / length(a) <> 1 THEN
      RAISE EXCEPTION 'Edit % to % did not match exactly once', i, f;
    END IF;
    EXECUTE replace(def, a, b);
  END LOOP;
END $mig$;

-- ---------- Admin: college domains ----------
CREATE OR REPLACE FUNCTION public.benefitx_admin_student_domains()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  RETURN jsonb_build_object(
    'domains', (SELECT coalesce(jsonb_agg(jsonb_build_object('domain', s.domain, 'institution', s.institution, 'created_at', s.created_at,
                  'students', (SELECT count(*) FROM public.benefitx_members m WHERE m.is_student AND m.verified_at IS NOT NULL
                                 AND (m.domain = s.domain OR m.domain LIKE '%.' || s.domain))) ORDER BY s.institution), '[]'::jsonb)
                FROM public.benefitx_student_domains s),
    'students_verified', (SELECT count(*) FROM public.benefitx_members WHERE is_student AND verified_at IS NOT NULL),
    'student_offers_live', (SELECT count(*) FROM public.benefitx_live_listings() x WHERE x.audience = 'students'));
END $$;
CREATE OR REPLACE FUNCTION public.benefitx_admin_student_domain_save(p_domain text, p_institution text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE d text := lower(btrim(coalesce(p_domain, '')));
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  d := regexp_replace(d, '^.*@', '');
  IF public.benefitx_is_personal_domain(d) THEN RAISE EXCEPTION 'That is a personal email provider, not a college.'; END IF;
  IF EXISTS (SELECT 1 FROM public.benefitx_employers e WHERE d = ANY (e.domains)) THEN RAISE EXCEPTION 'That domain belongs to an employer on BenefitX.'; END IF;
  INSERT INTO public.benefitx_student_domains (domain, institution, added_by) VALUES (d, btrim(p_institution), auth.uid())
  ON CONFLICT (domain) DO UPDATE SET institution = EXCLUDED.institution;
  UPDATE public.benefitx_members SET domain = domain WHERE domain = d OR domain LIKE '%.' || d;  -- re-runs the student check
  RETURN jsonb_build_object('status', 'ok');
END $$;
CREATE OR REPLACE FUNCTION public.benefitx_admin_student_domain_remove(p_domain text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  DELETE FROM public.benefitx_student_domains WHERE domain = lower(p_domain);
  UPDATE public.benefitx_members SET domain = domain WHERE domain = lower(p_domain) OR domain LIKE '%.' || lower(p_domain);
  RETURN jsonb_build_object('status', 'ok');
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_student_domains() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_student_domain_save(text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_student_domain_remove(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_student_domains() TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_student_domain_save(text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_student_domain_remove(text) TO authenticated;
