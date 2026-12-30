-- BenefitX: "did it work?" feedback, saved offers and a savings tally
-- ---------------------------------------------------------------------------
-- A verified employee who claimed an offer can say whether it worked, why not, and (optionally)
-- how much they saved. One answer per person per offer; it can be changed.
--   * The site shows "N of M people who claimed it said it worked" only once there are enough
--     answers, so a single person's answer is never shown on its own.
--   * Two or more "did not work" answers in a week, outnumbering "worked", send the listing back
--     to the front of the checking agent's queue. Feedback alone never pauses a listing.
--   * Savings are what the person typed. They are shown to that person and, in total, to the team.
-- Anyone signed in can also save an offer for later.
-- Both tables are reached only through the functions below.
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.benefitx_feedback (
  listing_id   uuid NOT NULL REFERENCES public.benefitx_listings(id) ON DELETE CASCADE,
  member_id    uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  worked       boolean NOT NULL,
  reason       text CHECK (reason IN ('rejected', 'expired', 'terms', 'minimum', 'other')),
  note         text CHECK (note IS NULL OR length(note) <= 300),
  saved_amount integer CHECK (saved_amount IS NULL OR saved_amount BETWEEN 1 AND 200000),
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (listing_id, member_id),
  CHECK (worked OR saved_amount IS NULL),
  CHECK (NOT worked OR reason IS NULL)
);
CREATE INDEX IF NOT EXISTS benefitx_feedback_member_idx ON public.benefitx_feedback (member_id);
CREATE INDEX IF NOT EXISTS benefitx_feedback_recent_idx ON public.benefitx_feedback (updated_at DESC);

CREATE TABLE IF NOT EXISTS public.benefitx_saved (
  member_id  uuid NOT NULL REFERENCES public.benefitx_members(id) ON DELETE CASCADE,
  listing_id uuid NOT NULL REFERENCES public.benefitx_listings(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (member_id, listing_id)
);

ALTER TABLE public.benefitx_feedback ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_saved ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_feedback, public.benefitx_saved FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- website: say whether it worked
CREATE OR REPLACE FUNCTION public.benefitx_site_feedback(p_key text, p_session_hash text, p_listing uuid, p_worked boolean, p_reason text DEFAULT NULL, p_note text DEFAULT NULL, p_saved integer DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_member uuid;
  v_note   text := nullif(left(btrim(regexp_replace(coalesce(p_note, ''), '[[:cntrl:]]+', ' ', 'g')), 300), '');
  v_bad    integer;
  v_good   integer;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'signed_out'); END IF;
  IF p_worked IS NULL THEN RETURN jsonb_build_object('status', 'invalid'); END IF;
  IF NOT p_worked AND (p_reason IS NULL OR p_reason NOT IN ('rejected', 'expired', 'terms', 'minimum', 'other')) THEN
    RETURN jsonb_build_object('status', 'invalid');
  END IF;
  IF p_worked AND p_saved IS NOT NULL AND p_saved NOT BETWEEN 1 AND 200000 THEN
    RETURN jsonb_build_object('status', 'invalid');
  END IF;
  -- Only someone who actually claimed the offer can answer.
  IF NOT EXISTS (SELECT 1 FROM public.benefitx_claims WHERE listing_id = p_listing AND member_id = v_member) THEN
    RETURN jsonb_build_object('status', 'not_claimed');
  END IF;

  INSERT INTO public.benefitx_feedback (listing_id, member_id, worked, reason, note, saved_amount)
  VALUES (p_listing, v_member, p_worked, CASE WHEN p_worked THEN NULL ELSE p_reason END, v_note, CASE WHEN p_worked THEN p_saved END)
  ON CONFLICT (listing_id, member_id) DO UPDATE
    SET worked = EXCLUDED.worked, reason = EXCLUDED.reason, note = EXCLUDED.note, saved_amount = EXCLUDED.saved_amount, updated_at = now();

  IF NOT p_worked THEN
    SELECT count(*) FILTER (WHERE NOT worked), count(*) FILTER (WHERE worked) INTO v_bad, v_good
    FROM public.benefitx_feedback WHERE listing_id = p_listing AND updated_at > now() - interval '7 days';
    IF v_bad >= 2 AND v_bad > v_good THEN
      UPDATE public.benefitx_agent_state SET checked_at = NULL WHERE listing_id = p_listing AND checked_at IS NOT NULL;
    END IF;
  END IF;
  RETURN jsonb_build_object('status', 'ok');
END;
$$;

-- ---------------------------------------------------------------- website: save for later
CREATE OR REPLACE FUNCTION public.benefitx_site_save(p_key text, p_session_hash text, p_listing uuid, p_on boolean)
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
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'signed_out'); END IF;
  IF NOT coalesce(p_on, false) THEN
    DELETE FROM public.benefitx_saved WHERE member_id = v_member AND listing_id = p_listing;
    RETURN jsonb_build_object('status', 'ok', 'saved', false);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.benefitx_listings WHERE id = p_listing AND went_live_at IS NOT NULL) THEN
    RETURN jsonb_build_object('status', 'not_found');
  END IF;
  IF (SELECT count(*) FROM public.benefitx_saved WHERE member_id = v_member) >= 200 THEN
    RETURN jsonb_build_object('status', 'full');
  END IF;
  INSERT INTO public.benefitx_saved (member_id, listing_id) VALUES (v_member, p_listing) ON CONFLICT DO NOTHING;
  RETURN jsonb_build_object('status', 'ok', 'saved', true);
END;
$$;

-- ---------------------------------------------------------------- website: the member's own answers, saved offers and tally
CREATE OR REPLACE FUNCTION public.benefitx_site_mine(p_key text, p_session_hash text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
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
  RETURN jsonb_build_object(
    'saved', (SELECT coalesce(jsonb_agg(s.listing_id ORDER BY s.created_at DESC), '[]'::jsonb) FROM public.benefitx_saved s WHERE s.member_id = v_member),
    'feedback', (SELECT coalesce(jsonb_object_agg(f.listing_id, jsonb_build_object('worked', f.worked, 'reason', f.reason, 'note', f.note, 'saved_amount', f.saved_amount)), '{}'::jsonb)
                 FROM public.benefitx_feedback f WHERE f.member_id = v_member),
    'total_saved', (SELECT coalesce(sum(f.saved_amount), 0) FROM public.benefitx_feedback f WHERE f.member_id = v_member AND f.worked),
    'worked', (SELECT count(*) FROM public.benefitx_feedback f WHERE f.member_id = v_member AND f.worked));
END;
$$;

-- ---------------------------------------------------------------- website: what claimers said, per live offer
-- Counts from the last 90 days, and only for offers with at least 3 answers.
CREATE OR REPLACE FUNCTION public.benefitx_site_offer_signals(p_key text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (
    SELECT coalesce(jsonb_object_agg(x.listing_id, jsonb_build_object('worked', x.good, 'answers', x.total, 'last_worked_on', x.last_good)), '{}'::jsonb)
    FROM (SELECT f.listing_id, count(*) FILTER (WHERE f.worked) AS good, count(*) AS total,
                 (max(f.updated_at) FILTER (WHERE f.worked) AT TIME ZONE 'Asia/Kolkata')::date AS last_good
          FROM public.benefitx_feedback f
          JOIN public.benefitx_listings l ON l.id = f.listing_id AND l.status = 'live'
          WHERE f.updated_at > now() - interval '90 days'
          GROUP BY f.listing_id HAVING count(*) >= 3) x);
END;
$$;

-- ---------------------------------------------------------------- admin
CREATE OR REPLACE FUNCTION public.benefitx_admin_feedback_report()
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
    'by_listing', (
      SELECT coalesce(jsonb_object_agg(x.listing_id, jsonb_build_object(
               'worked', x.good, 'failed', x.bad, 'worked_30d', x.good30, 'failed_30d', x.bad30, 'failed_7d', x.bad7,
               'saved_total', x.saved, 'saves', coalesce(sv.n, 0))), '{}'::jsonb)
      FROM (SELECT listing_id, count(*) FILTER (WHERE worked) AS good, count(*) FILTER (WHERE NOT worked) AS bad,
                   count(*) FILTER (WHERE worked AND updated_at > now() - interval '30 days') AS good30,
                   count(*) FILTER (WHERE NOT worked AND updated_at > now() - interval '30 days') AS bad30,
                   count(*) FILTER (WHERE NOT worked AND updated_at > now() - interval '7 days') AS bad7,
                   coalesce(sum(saved_amount), 0) AS saved
            FROM public.benefitx_feedback GROUP BY listing_id) x
      LEFT JOIN (SELECT listing_id, count(*) AS n FROM public.benefitx_saved GROUP BY listing_id) sv ON sv.listing_id = x.listing_id),
    'saves', (SELECT coalesce(jsonb_object_agg(listing_id, n), '{}'::jsonb) FROM (SELECT listing_id, count(*) AS n FROM public.benefitx_saved GROUP BY listing_id) s),
    'totals', (SELECT jsonb_build_object('answers', count(*), 'worked', count(*) FILTER (WHERE worked), 'saved_total', coalesce(sum(saved_amount), 0),
                                         'claims', (SELECT count(*) FROM public.benefitx_claims)) FROM public.benefitx_feedback),
    'latest', (
      SELECT coalesce(jsonb_agg(jsonb_build_object('listing_id', f.listing_id, 'email', m.email, 'worked', f.worked, 'reason', f.reason, 'note', f.note,
               'saved_amount', f.saved_amount, 'at', f.updated_at) ORDER BY f.updated_at DESC), '[]'::jsonb)
      FROM (SELECT * FROM public.benefitx_feedback ORDER BY updated_at DESC LIMIT 500) f
      JOIN public.benefitx_members m ON m.id = f.member_id));
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_site_feedback(text, text, uuid, boolean, text, text, integer) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_save(text, text, uuid, boolean) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_mine(text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_offer_signals(text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_feedback(text, text, uuid, boolean, text, text, integer) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_save(text, text, uuid, boolean) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_mine(text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_offer_signals(text) TO anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_feedback_report() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_feedback_report() TO authenticated;
NOTIFY pgrst, 'reload schema';
