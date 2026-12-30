-- BenefitX enquiries (tickets)
-- ---------------------------------------------------------------------------
-- Three public forms on the website write here: customer questions, brand and
-- employer partnership enquiries, and creators / affiliates who want to work
-- with BenefitX. The admin works them as tickets: open -> in progress ->
-- resolved (or spam), with internal notes.
--
-- The forms are open to signed-out visitors by necessity, so the submit
-- function is limited instead: site key, length limits, 5 per visitor per
-- hour, 5 per email per day and 500 a day overall. Tables are closed (RLS on,
-- no policies, no grants); only is_admin() functions read them.
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.benefitx_tickets (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ref         text NOT NULL UNIQUE CHECK (ref ~ '^BX-[0-9A-F]{8}$'),
  kind        text NOT NULL CHECK (kind IN ('support','partnership','creator')),
  name        text NOT NULL CHECK (length(name) BETWEEN 2 AND 100),
  email       text NOT NULL CHECK (length(email) BETWEEN 5 AND 200),
  phone       text CHECK (phone IS NULL OR length(phone) <= 20),
  company     text CHECK (company IS NULL OR length(company) <= 120),
  topic       text CHECK (topic IS NULL OR length(topic) <= 80),
  message     text NOT NULL CHECK (length(message) BETWEEN 10 AND 4000),
  details     jsonb NOT NULL DEFAULT '{}'::jsonb CHECK (jsonb_typeof(details) = 'object' AND octet_length(details::text) <= 2000),
  status      text NOT NULL DEFAULT 'open' CHECK (status IN ('open','in_progress','resolved','spam')),
  resolution  text CHECK (resolution IS NULL OR length(resolution) <= 2000),
  resolved_at timestamptz,
  resolved_by uuid,
  member_id   uuid REFERENCES public.benefitx_members(id) ON DELETE SET NULL,
  visitor     text,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_benefitx_tickets_status ON public.benefitx_tickets (status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_benefitx_tickets_email ON public.benefitx_tickets (email, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_benefitx_tickets_visitor ON public.benefitx_tickets (visitor, created_at DESC);

CREATE TABLE IF NOT EXISTS public.benefitx_ticket_notes (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  ticket_id    uuid NOT NULL REFERENCES public.benefitx_tickets(id) ON DELETE CASCADE,
  author_id    uuid,
  author_email text,
  kind         text NOT NULL DEFAULT 'note' CHECK (kind IN ('note','status')),
  body         text NOT NULL CHECK (length(body) BETWEEN 1 AND 2000),
  created_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_benefitx_ticket_notes_ticket ON public.benefitx_ticket_notes (ticket_id, created_at);

ALTER TABLE public.benefitx_tickets      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_ticket_notes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_tickets, public.benefitx_ticket_notes FROM PUBLIC, anon, authenticated;

-- Website: file an enquiry. Returns a reference the visitor can quote.
CREATE OR REPLACE FUNCTION public.benefitx_site_ticket_submit(
  p_key text, p_kind text, p_name text, p_email text, p_message text,
  p_phone text DEFAULT NULL, p_company text DEFAULT NULL, p_topic text DEFAULT NULL,
  p_details jsonb DEFAULT '{}'::jsonb, p_visitor text DEFAULT NULL, p_session_hash text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_email   text := lower(btrim(coalesce(p_email, '')));
  v_name    text := btrim(coalesce(p_name, ''));
  v_message text := btrim(coalesce(p_message, ''));
  v_details jsonb := coalesce(p_details, '{}'::jsonb);
  v_ref     text;
  v_member  uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_kind IS NULL OR p_kind NOT IN ('support','partnership','creator')
     OR length(v_name) NOT BETWEEN 2 AND 100
     OR length(v_email) > 200 OR v_email !~ '^[^@\s]+@[^@\s]+\.[a-z]{2,}$'
     OR length(v_message) NOT BETWEEN 10 AND 4000
     OR length(coalesce(p_phone, '')) > 20 OR length(coalesce(p_company, '')) > 120 OR length(coalesce(p_topic, '')) > 80
     OR jsonb_typeof(v_details) <> 'object' OR octet_length(v_details::text) > 2000
     OR (p_visitor IS NOT NULL AND p_visitor !~ '^[0-9a-f]{16,64}$') THEN
    RETURN jsonb_build_object('status', 'invalid');
  END IF;

  IF (p_visitor IS NOT NULL AND (SELECT count(*) FROM public.benefitx_tickets WHERE visitor = p_visitor AND created_at > now() - interval '1 hour') >= 5)
     OR (SELECT count(*) FROM public.benefitx_tickets WHERE email = v_email AND created_at > now() - interval '1 day') >= 5
     OR (SELECT count(*) FROM public.benefitx_tickets WHERE created_at > now() - interval '1 day') >= 500 THEN
    RETURN jsonb_build_object('status', 'slow');
  END IF;

  IF p_session_hash IS NOT NULL AND p_session_hash ~ '^[0-9a-f]{64}$' THEN
    v_member := public.benefitx_session_member(p_session_hash);
  END IF;

  LOOP
    v_ref := 'BX-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
    EXIT WHEN NOT EXISTS (SELECT 1 FROM public.benefitx_tickets WHERE ref = v_ref);
  END LOOP;

  INSERT INTO public.benefitx_tickets (ref, kind, name, email, phone, company, topic, message, details, member_id, visitor)
  VALUES (v_ref, p_kind, v_name, v_email, nullif(btrim(coalesce(p_phone, '')), ''), nullif(btrim(coalesce(p_company, '')), ''),
          nullif(btrim(coalesce(p_topic, '')), ''), v_message, v_details, v_member, p_visitor);
  RETURN jsonb_build_object('status', 'ok', 'ref', v_ref);
END;
$$;

-- Admin: the inbox. Counts for every status and type, then the matching rows.
CREATE OR REPLACE FUNCTION public.benefitx_admin_tickets(p_status text DEFAULT NULL, p_kind text DEFAULT NULL, p_search text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_q text := nullif(lower(btrim(coalesce(p_search, ''))), '');
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN jsonb_build_object(
    'counts', jsonb_build_object(
      'open', (SELECT count(*) FROM public.benefitx_tickets WHERE status = 'open'),
      'in_progress', (SELECT count(*) FROM public.benefitx_tickets WHERE status = 'in_progress'),
      'resolved', (SELECT count(*) FROM public.benefitx_tickets WHERE status = 'resolved'),
      'spam', (SELECT count(*) FROM public.benefitx_tickets WHERE status = 'spam'),
      'support', (SELECT count(*) FROM public.benefitx_tickets WHERE kind = 'support' AND status IN ('open','in_progress')),
      'partnership', (SELECT count(*) FROM public.benefitx_tickets WHERE kind = 'partnership' AND status IN ('open','in_progress')),
      'creator', (SELECT count(*) FROM public.benefitx_tickets WHERE kind = 'creator' AND status IN ('open','in_progress')),
      'oldest_open', (SELECT min(created_at) FROM public.benefitx_tickets WHERE status = 'open')),
    'rows', (
      SELECT coalesce(jsonb_agg(jsonb_build_object(
               'id', t.id, 'ref', t.ref, 'kind', t.kind, 'name', t.name, 'email', t.email, 'company', t.company, 'topic', t.topic,
               'excerpt', left(regexp_replace(t.message, '\s+', ' ', 'g'), 160), 'status', t.status,
               'verified', t.member_id IS NOT NULL, 'created_at', t.created_at, 'updated_at', t.updated_at,
               'notes', (SELECT count(*) FROM public.benefitx_ticket_notes n WHERE n.ticket_id = t.id AND n.kind = 'note')
             ) ORDER BY t.created_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM public.benefitx_tickets x
            WHERE (p_status IS NULL OR x.status = p_status OR (p_status = 'active' AND x.status IN ('open','in_progress')))
              AND (p_kind IS NULL OR x.kind = p_kind)
              AND (v_q IS NULL OR lower(x.ref) = v_q OR position(v_q in lower(x.email)) > 0 OR position(v_q in lower(x.name)) > 0
                   OR position(v_q in lower(coalesce(x.company, ''))) > 0 OR position(v_q in lower(x.message)) > 0)
            ORDER BY x.created_at DESC LIMIT 300) t));
END;
$$;

-- Admin: one enquiry in full, with its notes and the sender's other enquiries.
CREATE OR REPLACE FUNCTION public.benefitx_admin_ticket(p_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  t public.benefitx_tickets%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT * INTO t FROM public.benefitx_tickets WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Enquiry not found' USING ERRCODE = 'no_data_found'; END IF;
  RETURN jsonb_build_object(
    'id', t.id, 'ref', t.ref, 'kind', t.kind, 'name', t.name, 'email', t.email, 'phone', t.phone, 'company', t.company,
    'topic', t.topic, 'message', t.message, 'details', t.details, 'status', t.status, 'resolution', t.resolution,
    'resolved_at', t.resolved_at, 'created_at', t.created_at, 'updated_at', t.updated_at,
    'verified_employer', (SELECT e.name FROM public.benefitx_members m LEFT JOIN public.benefitx_employers e ON e.id = m.employer_id WHERE m.id = t.member_id),
    'verified', t.member_id IS NOT NULL,
    'others', (SELECT count(*) FROM public.benefitx_tickets o WHERE o.email = t.email AND o.id <> t.id),
    'notes', (
      SELECT coalesce(jsonb_agg(jsonb_build_object('id', n.id, 'kind', n.kind, 'body', n.body, 'author', n.author_email, 'created_at', n.created_at) ORDER BY n.created_at), '[]'::jsonb)
      FROM public.benefitx_ticket_notes n WHERE n.ticket_id = t.id));
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_ticket_set(p_id uuid, p_status text, p_resolution text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  t       public.benefitx_tickets%ROWTYPE;
  v_note  text := nullif(left(btrim(coalesce(p_resolution, '')), 2000), '');
  v_label text;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_status IS NULL OR p_status NOT IN ('open','in_progress','resolved','spam') THEN
    RAISE EXCEPTION 'Unknown status' USING ERRCODE = 'check_violation';
  END IF;
  IF p_status = 'resolved' AND length(coalesce(v_note, '')) < 3 THEN
    RAISE EXCEPTION 'Say how it was resolved before closing it.' USING ERRCODE = 'check_violation';
  END IF;
  SELECT * INTO t FROM public.benefitx_tickets WHERE id = p_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Enquiry not found' USING ERRCODE = 'no_data_found'; END IF;
  IF t.status = p_status THEN RETURN; END IF;

  UPDATE public.benefitx_tickets
  SET status = p_status, updated_at = now(),
      resolution  = CASE WHEN p_status = 'resolved' THEN v_note ELSE resolution END,
      resolved_at = CASE WHEN p_status = 'resolved' THEN now() WHEN p_status IN ('open','in_progress') THEN NULL ELSE resolved_at END,
      resolved_by = CASE WHEN p_status = 'resolved' THEN auth.uid() WHEN p_status IN ('open','in_progress') THEN NULL ELSE resolved_by END
  WHERE id = p_id;

  v_label := CASE p_status WHEN 'open' THEN 'Reopened' WHEN 'in_progress' THEN 'Marked in progress' WHEN 'resolved' THEN 'Resolved' ELSE 'Marked as spam' END;
  INSERT INTO public.benefitx_ticket_notes (ticket_id, author_id, author_email, kind, body)
  VALUES (p_id, auth.uid(), (SELECT u.email FROM auth.users u WHERE u.id = auth.uid()), 'status',
          v_label || CASE WHEN p_status = 'resolved' THEN ': ' || v_note ELSE '' END);
  PERFORM public.benefitx_admin_log('benefitx.ticket.' || p_status, 'benefitx_tickets', p_id, jsonb_build_object('ref', t.ref, 'from', t.status));
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_ticket_note(p_id uuid, p_body text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_body text := btrim(coalesce(p_body, ''));
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF length(v_body) NOT BETWEEN 1 AND 2000 THEN
    RAISE EXCEPTION 'A note must be between 1 and 2000 characters.' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE public.benefitx_tickets SET updated_at = now() WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Enquiry not found' USING ERRCODE = 'no_data_found'; END IF;
  INSERT INTO public.benefitx_ticket_notes (ticket_id, author_id, author_email, body)
  VALUES (p_id, auth.uid(), (SELECT u.email FROM auth.users u WHERE u.id = auth.uid()), v_body);
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_site_ticket_submit(text, text, text, text, text, text, text, text, jsonb, text, text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_ticket_submit(text, text, text, text, text, text, text, text, jsonb, text, text) TO anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_tickets(text, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_ticket(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_ticket_set(uuid, text, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_ticket_note(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_tickets(text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_ticket(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_ticket_set(uuid, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_ticket_note(uuid, text) TO authenticated;
