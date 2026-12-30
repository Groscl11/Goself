-- BenefitX: emails to members when their cashback is confirmed, paid as points, or not approved.
-- Rides on the existing alert emails (agent/alerts.ts, hourly Netlify schedule, Resend). Nothing is sent
-- until MAIL_API_KEY and MAIL_FROM are set. Members can switch these off on /alerts or from the email;
-- "stop all BenefitX emails" covers them too. Emails never include the commission BenefitX earns.
--
-- Additive: one column on benefitx_alert_prefs (cashback, default on), one on benefitx_cb_txn_events
-- (which email told the member), 'cashback' added to benefitx_mail_log.kind, and new functions.
-- benefitx_site_alerts and benefitx_site_unsubscribe are replaced with the same arguments: the only
-- changes are the 'cashback' key in prefs and accepting 'cashback' as what to stop.
-- If another session redefines benefitx_mail_log_kind_check, keep 'cashback' in the list.

ALTER TABLE public.benefitx_alert_prefs ADD COLUMN IF NOT EXISTS cashback boolean NOT NULL DEFAULT true;
ALTER TABLE public.benefitx_cb_txn_events ADD COLUMN IF NOT EXISTS mailed_log uuid REFERENCES public.benefitx_mail_log(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_benefitx_cb_events_unmailed ON public.benefitx_cb_txn_events (created_at)
  WHERE mailed_log IS NULL AND to_status IN ('confirmed', 'paid', 'rejected');

DO $$
DECLARE c text;
BEGIN
  FOR c IN SELECT conname FROM pg_constraint
           WHERE conrelid = 'public.benefitx_mail_log'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) LIKE '%kind%'
  LOOP EXECUTE format('ALTER TABLE public.benefitx_mail_log DROP CONSTRAINT %I', c); END LOOP;
END $$;
ALTER TABLE public.benefitx_mail_log ADD CONSTRAINT benefitx_mail_log_kind_check
  CHECK (kind IN ('new_offers', 'expiring', 'digest', 'cashback'));

-- The member's alert settings, now with cashback emails.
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
                'expiring', coalesce(ap.expiring, true), 'digest', coalesce(ap.digest, true), 'cashback', coalesce(ap.cashback, true))
              FROM (SELECT 1) one LEFT JOIN public.benefitx_alert_prefs ap ON ap.member_id = v_member),
    'new_for_you', (SELECT coalesce(jsonb_agg(jsonb_build_object('id', x.listing_id, 'why', x.why) ORDER BY x.went_live_at DESC), '[]'::jsonb)
                    FROM (SELECT * FROM public.benefitx_member_matches(v_member)
                          WHERE went_live_at > now() - interval '14 days' ORDER BY went_live_at DESC LIMIT 12) x),
    'last_email', (SELECT max(sent_at) FROM public.benefitx_mail_log WHERE member_id = v_member AND status = 'sent')
  );
END $$;

-- Switch cashback emails on or off for the signed-in member.
CREATE OR REPLACE FUNCTION public.benefitx_site_cashback_mail(p_key text, p_session_hash text, p_on boolean)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_member uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'signed_out'); END IF;
  IF p_on IS NULL THEN RETURN jsonb_build_object('status', 'invalid'); END IF;
  INSERT INTO public.benefitx_alert_prefs AS ap (member_id, cashback) VALUES (v_member, p_on)
  ON CONFLICT (member_id) DO UPDATE SET cashback = EXCLUDED.cashback, updated_at = now();
  RETURN jsonb_build_object('status', 'ok');
END $$;

-- From an email's unsubscribe link: no sign-in, the token only switches emails off. Now also 'cashback'.
CREATE OR REPLACE FUNCTION public.benefitx_site_unsubscribe(p_key text, p_token text, p_what text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_member uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' OR p_what NOT IN ('all', 'new_offers', 'expiring', 'digest', 'cashback') THEN
    RETURN jsonb_build_object('status', 'invalid');
  END IF;
  SELECT member_id INTO v_member FROM public.benefitx_alert_prefs WHERE unsub_token = p_token;
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'invalid'); END IF;
  UPDATE public.benefitx_alert_prefs SET
    new_offers     = CASE WHEN p_what IN ('all', 'new_offers') THEN false ELSE new_offers END,
    company_offers = CASE WHEN p_what IN ('all', 'new_offers') THEN false ELSE company_offers END,
    expiring       = CASE WHEN p_what IN ('all', 'expiring') THEN false ELSE expiring END,
    digest         = CASE WHEN p_what IN ('all', 'digest') THEN false ELSE digest END,
    cashback       = CASE WHEN p_what IN ('all', 'cashback') THEN false ELSE cashback END,
    updated_at = now()
  WHERE member_id = v_member;
  RETURN jsonb_build_object('status', 'ok', 'what', p_what);
END $$;

-- For the alerts agent: members with cashback news since their last cashback email. One email per member
-- lists every order that moved to confirmed, paid or not approved (the latest step of each order only).
-- Each email is logged as queued and its events are marked when handed out, so nothing is sent twice.
-- Only steps from the last 14 days, and at most one cashback email per member every 6 hours.
CREATE OR REPLACE FUNCTION public.benefitx_agent_cb_mail_batch(p_key text, p_limit integer DEFAULT 50)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_out jsonb := '[]'::jsonb;
  v_limit int := greatest(1, least(coalesce(p_limit, 50), 200));
  r record; v_log uuid; v_token text; v_items jsonb; v_events bigint[];
BEGIN
  IF NOT public.benefitx_agent_key_ok(p_key) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;

  FOR r IN
    SELECT m.id, m.email, min(e.created_at) AS first_at
    FROM public.benefitx_cb_txn_events e
    JOIN public.benefitx_cb_transactions t ON t.id = e.transaction_id
    JOIN public.benefitx_members m ON m.id = t.member_id
    LEFT JOIN public.benefitx_alert_prefs ap ON ap.member_id = m.id
    WHERE e.mailed_log IS NULL AND e.to_status IN ('confirmed', 'paid', 'rejected')
      AND e.created_at > now() - interval '14 days'
      AND m.verified_at IS NOT NULL AND coalesce(ap.cashback, true)
      AND NOT EXISTS (SELECT 1 FROM public.benefitx_mail_log g WHERE g.member_id = m.id AND g.kind = 'cashback' AND g.created_at > now() - interval '6 hours')
    GROUP BY m.id, m.email
    ORDER BY first_at
  LOOP
    EXIT WHEN jsonb_array_length(v_out) >= v_limit;

    SELECT array_agg(e.id) INTO v_events
    FROM public.benefitx_cb_txn_events e JOIN public.benefitx_cb_transactions t ON t.id = e.transaction_id
    WHERE t.member_id = r.id AND e.mailed_log IS NULL AND e.to_status IN ('confirmed', 'paid', 'rejected')
      AND e.created_at > now() - interval '14 days';
    CONTINUE WHEN v_events IS NULL;

    -- What each order is now (the newest step). Never the commission.
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'brand', coalesce(t.brand_name, 'Your order'), 'status', t.status, 'points', t.points,
             'amount', t.order_amount, 'ordered', (t.occurred_at AT TIME ZONE 'Asia/Kolkata')::date,
             'note', CASE WHEN t.status = 'rejected' THEN left(t.status_note, 200) END)
             ORDER BY t.occurred_at DESC), '[]'::jsonb)
      INTO v_items
    FROM public.benefitx_cb_transactions t
    WHERE t.id IN (SELECT e.transaction_id FROM public.benefitx_cb_txn_events e WHERE e.id = ANY (v_events))
      AND t.status IN ('confirmed', 'paid', 'rejected');

    INSERT INTO public.benefitx_alert_prefs (member_id) VALUES (r.id) ON CONFLICT (member_id) DO NOTHING;
    SELECT unsub_token INTO v_token FROM public.benefitx_alert_prefs WHERE member_id = r.id;
    INSERT INTO public.benefitx_mail_log (member_id, kind) VALUES (r.id, 'cashback') RETURNING id INTO v_log;
    UPDATE public.benefitx_cb_txn_events SET mailed_log = v_log WHERE id = ANY (v_events);

    -- Nothing left to say (every order moved on to another step since): close the log row, send nothing.
    IF jsonb_array_length(v_items) = 0 THEN
      UPDATE public.benefitx_mail_log SET status = 'failed', error = 'skipped: nothing new to tell' WHERE id = v_log;
      CONTINUE;
    END IF;

    v_out := v_out || jsonb_build_array(jsonb_build_object(
      'log_id', v_log, 'email', r.email, 'unsub_token', v_token, 'items', v_items,
      'balance', public.benefitx_points_balance(r.id)));
  END LOOP;
  RETURN v_out;
END $$;

REVOKE ALL ON FUNCTION public.benefitx_site_alerts(text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_unsubscribe(text, text, text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_cashback_mail(text, text, boolean) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_agent_cb_mail_batch(text, integer) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_alerts(text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_unsubscribe(text, text, text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_cashback_mail(text, text, boolean) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_agent_cb_mail_batch(text, integer) TO anon;
