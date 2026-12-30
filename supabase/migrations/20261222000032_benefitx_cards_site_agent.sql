-- BenefitX: card-wise offers (part 3 of 3: website feed and checking agent)
-- ---------------------------------------------------------------------------
-- Website: benefitx_site_cards (site key) returns live cards and, for each live and checked bank offer,
-- its cards, network and source kind. The offers themselves still come from benefitx_site_extras (0017),
-- so the site shows exactly the offers that are live, unexpired and checked in the last 30 days.
--
-- Agent (agent key): re-checks each live bank or card offer against its source page about once a day.
--   - Offers past their end date are taken down (paused) at once, without opening any page.
--   - Pages are opened only on sites a person has marked "allowed" after reading their terms
--     (benefitx_offer_sources); the agent also obeys robots.txt and reports "blocked" when it may not read.
--   - The agent reports only what the page states. This database decides:
--       confirmed     still listed, and numbers and dates match       -> checked today, by the agent
--       taken_down    the page says it ended, or it is no longer listed on a complete page -> paused
--       needs_review  anything differs, or it could not be found on a partial page -> held for the team
--       not_allowed   the site is not cleared for automated reading, or robots.txt says no -> manual check
--       unreadable / partial  -> a note; the old check date stays, and the 30-day rule still applies
--   Nothing read from a page is published automatically. Takedowns are written to admin_audit_log.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.benefitx_site_cards(p_key text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_today date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN jsonb_build_object(
    'cards', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                'id', c.id, 'slug', c.slug, 'issuer', c.issuer, 'network', c.network, 'kind', c.kind,
                'card_name', c.card_name, 'variant', c.variant, 'official_url', c.official_url)
              ORDER BY c.issuer, c.card_name, c.variant NULLS FIRST), '[]'::jsonb)
              FROM public.benefitx_cards c WHERE c.is_live),
    'offers', (SELECT coalesce(jsonb_agg(jsonb_build_object(
                'id', b.id, 'network', b.network, 'source_kind', b.source_kind,
                'card_ids', (SELECT coalesce(jsonb_agg(l.card_id), '[]'::jsonb)
                             FROM public.benefitx_bank_offer_cards l JOIN public.benefitx_cards c ON c.id = l.card_id AND c.is_live
                             WHERE l.offer_id = b.id))), '[]'::jsonb)
               FROM public.benefitx_bank_offers b
               WHERE b.status = 'live'
                 AND (b.valid_until IS NULL OR b.valid_until >= v_today)
                 AND b.verified_on >= current_date - public.benefitx_verification_window_days()));
END;
$$;

-- An agent takedown: pause the offer and record it in the audit log as the agent.
CREATE OR REPLACE FUNCTION public.benefitx_bank_agent_takedown(p_offer uuid, p_outcome text, p_note text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE public.benefitx_bank_offers SET status = 'paused' WHERE id = p_offer AND status = 'live';
  IF FOUND THEN
    INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
    VALUES (NULL, 'agent', 'benefitx.bank_offer.agent_' || p_outcome, 'benefitx_bank_offers', p_offer, jsonb_build_object('note', left(p_note, 300)));
  END IF;
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_agent_bank_queue(p_key text, p_limit integer DEFAULT 1, p_recheck_hours integer DEFAULT 20)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_today date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
  v_ids   uuid[];
  x       record;
BEGIN
  IF NOT public.benefitx_agent_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;

  -- 1. Hard fact, no page needed: an offer past its end date comes down.
  FOR x IN SELECT id FROM public.benefitx_bank_offers WHERE status = 'live' AND valid_until < v_today FOR UPDATE SKIP LOCKED LOOP
    PERFORM public.benefitx_bank_agent_takedown(x.id, 'expired', 'The offer''s end date has passed.');
    INSERT INTO public.benefitx_bank_agent_state (offer_id, outcome, note, proposal, checked_at, picked_at)
    VALUES (x.id, 'expired', 'The offer''s end date has passed, so it was taken down.', NULL, now(), NULL)
    ON CONFLICT (offer_id) DO UPDATE SET outcome = EXCLUDED.outcome, note = EXCLUDED.note, proposal = NULL, checked_at = now(), picked_at = NULL;
    INSERT INTO public.benefitx_bank_agent_checks (offer_id, outcome, note) VALUES (x.id, 'expired', 'The offer''s end date has passed, so it was taken down.');
  END LOOP;

  -- 2. Live offers on sites not cleared for automated reading: say so once, for the team.
  INSERT INTO public.benefitx_bank_agent_state (offer_id, outcome, note, checked_at)
  SELECT b.id, 'not_allowed', 'This site is not cleared for automated reading (BenefitX > Card offers > Sources). Check it by hand.', now()
  FROM public.benefitx_bank_offers b
  LEFT JOIN public.benefitx_bank_agent_state s ON s.offer_id = b.id
  WHERE b.status = 'live' AND public.benefitx_source_reading(b.source_url) <> 'allowed'
    AND (s.offer_id IS NULL OR (s.outcome IS DISTINCT FROM 'not_allowed' AND s.outcome IS DISTINCT FROM 'reviewed'
                                AND (s.checked_at IS NULL OR s.checked_at < now() - interval '20 hours')))
  ON CONFLICT (offer_id) DO UPDATE SET outcome = EXCLUDED.outcome, note = EXCLUDED.note, checked_at = now();

  -- 3. The next offers due a page check.
  SELECT array_agg(y.id) INTO v_ids FROM (
    SELECT b.id
    FROM public.benefitx_bank_offers b
    LEFT JOIN public.benefitx_bank_agent_state s ON s.offer_id = b.id
    WHERE b.status = 'live'
      AND public.benefitx_source_reading(b.source_url) = 'allowed'
      AND (s.checked_at IS NULL OR s.outcome = 'not_allowed' OR s.checked_at < now() - make_interval(hours => greatest(1, least(coalesce(p_recheck_hours, 20), 720))))
      AND (s.picked_at IS NULL OR s.picked_at < now() - interval '30 minutes')
    ORDER BY s.checked_at NULLS FIRST, b.verified_on NULLS FIRST, b.id
    LIMIT greatest(1, least(coalesce(p_limit, 1), 20))
    FOR UPDATE OF b SKIP LOCKED
  ) y;
  IF v_ids IS NULL THEN RETURN '[]'::jsonb; END IF;
  INSERT INTO public.benefitx_bank_agent_state (offer_id, picked_at) SELECT unnest(v_ids), now()
  ON CONFLICT (offer_id) DO UPDATE SET picked_at = now();

  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', b.id, 'bank', b.bank, 'payment_type', b.payment_type, 'network', b.network, 'card_name', b.card_name,
      'cards', (SELECT coalesce(jsonb_agg(trim(c.issuer || ' ' || c.card_name || coalesce(' ' || c.variant, ''))), '[]'::jsonb)
                FROM public.benefitx_bank_offer_cards l JOIN public.benefitx_cards c ON c.id = l.card_id WHERE l.offer_id = b.id),
      'brand_name', b.brand_name, 'title', b.title, 'discount_kind', b.discount_kind, 'discount_value', b.discount_value,
      'max_discount', b.max_discount, 'min_spend', b.min_spend, 'valid_from', b.valid_from, 'valid_until', b.valid_until,
      'terms', left(b.terms, 1500), 'source_url', b.source_url, 'verified_on', b.verified_on)), '[]'::jsonb)
    FROM public.benefitx_bank_offers b WHERE b.id = ANY (v_ids));
END;
$$;

-- p_read (outcome "read"): {listed, ended, page_complete, discount_kind?, discount_value?, max_discount?, min_spend?, valid_from?, valid_until?}.
-- A missing key means "the page does not state it".
CREATE OR REPLACE FUNCTION public.benefitx_agent_bank_report(
  p_key text, p_offer uuid, p_outcome text, p_note text DEFAULT NULL, p_read jsonb DEFAULT NULL, p_findings jsonb DEFAULT NULL, p_model text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  b         public.benefitx_bank_offers%ROWTYPE;
  v_today   date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
  v_outcome text;
  v_note    text := nullif(left(btrim(coalesce(p_note, '')), 600), '');
  v_new     jsonb := '{}'::jsonb;
  v_old     jsonb := '{}'::jsonb;
  v_num     numeric; v_int integer; v_date date; v_kind text;
BEGIN
  IF NOT public.benefitx_agent_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_outcome IS NULL OR p_outcome NOT IN ('read', 'blocked', 'unreadable', 'partial') THEN
    RAISE EXCEPTION 'Unknown outcome' USING ERRCODE = 'check_violation';
  END IF;
  IF p_findings IS NOT NULL AND pg_column_size(p_findings) > 8000 THEN p_findings := jsonb_build_object('dropped', 'too large'); END IF;
  SELECT * INTO b FROM public.benefitx_bank_offers WHERE id = p_offer FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('status', 'gone'); END IF;
  IF b.status <> 'live' THEN
    UPDATE public.benefitx_bank_agent_state SET picked_at = NULL WHERE offer_id = b.id;
    RETURN jsonb_build_object('status', 'not_live');
  END IF;

  v_outcome := CASE p_outcome WHEN 'blocked' THEN 'not_allowed' WHEN 'unreadable' THEN 'unreadable' ELSE 'partial' END;

  IF p_outcome = 'read' THEN
    IF jsonb_typeof(p_read) IS DISTINCT FROM 'object' OR jsonb_typeof(p_read -> 'listed') IS DISTINCT FROM 'boolean' THEN
      v_outcome := 'partial'; v_note := 'The agent sent a reading without saying whether the offer is listed. It will be retried.';
    ELSIF (p_read ->> 'ended')::boolean IS TRUE THEN
      v_outcome := 'taken_down';
    ELSIF (p_read ->> 'listed')::boolean IS FALSE THEN
      v_outcome := CASE WHEN (p_read ->> 'page_complete')::boolean IS TRUE THEN 'taken_down' ELSE 'needs_review' END;
      IF v_outcome = 'needs_review' THEN v_note := coalesce(v_note || ' ', '') || 'Only part of the page could be read, so it was not taken down.'; END IF;
    ELSE
      -- Every value is range-checked here; anything out of range is ignored rather than trusted.
      v_kind := p_read ->> 'discount_kind';
      IF v_kind IN ('percent','flat','cashback_percent','cashback_flat') AND v_kind <> b.discount_kind THEN
        v_new := v_new || jsonb_build_object('discount_kind', v_kind); v_old := v_old || jsonb_build_object('discount_kind', b.discount_kind);
      END IF;
      IF jsonb_typeof(p_read -> 'discount_value') = 'number' THEN
        v_num := round((p_read ->> 'discount_value')::numeric, 2);
        IF v_num > 0 AND v_num <= 1000000 AND v_num <> b.discount_value THEN
          v_new := v_new || jsonb_build_object('discount_value', v_num); v_old := v_old || jsonb_build_object('discount_value', b.discount_value);
        END IF;
      END IF;
      IF jsonb_typeof(p_read -> 'max_discount') = 'number' THEN
        v_int := round((p_read ->> 'max_discount')::numeric)::integer;
        IF v_int > 0 AND v_int <= 10000000 AND v_int IS DISTINCT FROM b.max_discount THEN
          v_new := v_new || jsonb_build_object('max_discount', v_int); v_old := v_old || jsonb_build_object('max_discount', b.max_discount);
        END IF;
      END IF;
      IF jsonb_typeof(p_read -> 'min_spend') = 'number' THEN
        v_int := round((p_read ->> 'min_spend')::numeric)::integer;
        IF v_int >= 0 AND v_int <= 10000000 AND v_int IS DISTINCT FROM b.min_spend THEN
          v_new := v_new || jsonb_build_object('min_spend', v_int); v_old := v_old || jsonb_build_object('min_spend', b.min_spend);
        END IF;
      END IF;
      IF p_read ->> 'valid_until' ~ '^\d{4}-\d{2}-\d{2}$' THEN
        BEGIN v_date := (p_read ->> 'valid_until')::date; EXCEPTION WHEN OTHERS THEN v_date := NULL; END;
        IF v_date IS NOT NULL AND v_date IS DISTINCT FROM b.valid_until THEN
          v_new := v_new || jsonb_build_object('valid_until', v_date); v_old := v_old || jsonb_build_object('valid_until', b.valid_until);
          IF v_date < v_today THEN v_outcome := 'taken_down'; END IF;
        END IF;
      END IF;
      IF p_read ->> 'valid_from' ~ '^\d{4}-\d{2}-\d{2}$' THEN
        BEGIN v_date := (p_read ->> 'valid_from')::date; EXCEPTION WHEN OTHERS THEN v_date := NULL; END;
        IF v_date IS NOT NULL AND v_date IS DISTINCT FROM b.valid_from THEN
          v_new := v_new || jsonb_build_object('valid_from', v_date); v_old := v_old || jsonb_build_object('valid_from', b.valid_from);
        END IF;
      END IF;
      IF v_outcome IS DISTINCT FROM 'taken_down' THEN
        v_outcome := CASE WHEN v_new = '{}'::jsonb THEN 'confirmed' ELSE 'needs_review' END;
      END IF;
    END IF;
  END IF;

  IF v_outcome = 'confirmed' THEN
    UPDATE public.benefitx_bank_offers SET verified_on = current_date, verified_by = 'agent' WHERE id = b.id;
  ELSIF v_outcome = 'taken_down' THEN
    v_note := coalesce(v_note, 'The source page says the offer has ended or no longer lists it.');
    PERFORM public.benefitx_bank_agent_takedown(b.id, 'taken_down', v_note);
  END IF;

  INSERT INTO public.benefitx_bank_agent_state (offer_id, outcome, note, proposal, checked_at, picked_at)
  VALUES (b.id, v_outcome, v_note, CASE WHEN v_outcome = 'needs_review' AND v_new <> '{}'::jsonb THEN v_new END, now(), NULL)
  ON CONFLICT (offer_id) DO UPDATE SET outcome = EXCLUDED.outcome, note = EXCLUDED.note, checked_at = now(), picked_at = NULL,
    proposal = CASE WHEN EXCLUDED.outcome IN ('unreadable', 'partial', 'not_allowed') THEN public.benefitx_bank_agent_state.proposal ELSE EXCLUDED.proposal END;
  INSERT INTO public.benefitx_bank_agent_checks (offer_id, outcome, note, changes, findings, model)
  VALUES (b.id, v_outcome, v_note, CASE WHEN v_new <> '{}'::jsonb THEN jsonb_build_object('from', v_old, 'to', v_new) END, p_findings, left(p_model, 60));
  RETURN jsonb_build_object('status', 'ok', 'outcome', v_outcome);
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_bank_agent_takedown(uuid, text, text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_cards(text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_agent_bank_queue(text, integer, integer) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_agent_bank_report(text, uuid, text, text, jsonb, jsonb, text) FROM PUBLIC, authenticated;
-- Reachable with the public browser key, but useless without the private site or agent key.
GRANT EXECUTE ON FUNCTION public.benefitx_site_cards(text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_agent_bank_queue(text, integer, integer) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_agent_bank_report(text, uuid, text, text, jsonb, jsonb, text) TO anon;
NOTIFY pgrst, 'reload schema';
