-- Rolled-back test for 20261224000070_benefitx_employee_page.sql.
-- Run it in one batch after the migration, inside BEGIN ... ROLLBACK. It ends by raising
-- 'ALL EMPLOYEE PAGE TESTS PASSED (rolled back)', so nothing it creates is kept.
DO $t$
DECLARE
  k text := repeat('t', 40); h text := repeat('a', 64); h2 text := repeat('b', 64);
  mem uuid; other uuid; lst uuid; unclaimed uuid; j jsonb; log1 uuid; log2 uuid; n int;
BEGIN
  UPDATE public.benefitx_settings SET value = encode(sha256(convert_to(k, 'UTF8')), 'hex') WHERE name = 'site_key_sha256';

  -- A verified member with a claim on a live listing, and a second verified member with none.
  SELECT c.member_id, c.listing_id INTO mem, lst FROM public.benefitx_claims c
    JOIN public.benefitx_listings l ON l.id = c.listing_id AND l.status = 'live'
    JOIN public.benefitx_members m ON m.id = c.member_id AND m.verified_at IS NOT NULL LIMIT 1;
  IF mem IS NULL THEN RAISE EXCEPTION 'SETUP: no claim on a live listing to test with'; END IF;
  SELECT m.id INTO other FROM public.benefitx_members m WHERE m.verified_at IS NOT NULL AND m.id <> mem
    AND NOT EXISTS (SELECT 1 FROM public.benefitx_claims c WHERE c.member_id = m.id AND c.listing_id = lst) LIMIT 1;
  SELECT l.id INTO unclaimed FROM public.benefitx_listings l WHERE l.status = 'live'
    AND NOT EXISTS (SELECT 1 FROM public.benefitx_claims c WHERE c.listing_id = l.id AND c.member_id = mem) LIMIT 1;
  INSERT INTO public.benefitx_sessions (member_id, token_hash, expires_at) VALUES (mem, h, now() + interval '1 hour');
  IF other IS NOT NULL THEN
    INSERT INTO public.benefitx_sessions (member_id, token_hash, expires_at) VALUES (other, h2, now() + interval '1 hour');
  END IF;

  -- Site key is required everywhere.
  BEGIN PERFORM public.benefitx_site_top_offers('nope', 7); RAISE EXCEPTION 'FAIL: top offers bad key';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN PERFORM public.benefitx_site_claim_mail_start('nope', h, lst); RAISE EXCEPTION 'FAIL: mail start bad key';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  BEGIN PERFORM public.benefitx_site_claim_mail_done('nope', gen_random_uuid(), true); RAISE EXCEPTION 'FAIL: mail done bad key';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;

  -- Top offers: only 7 or 30 days; counts only; a fresh claim moves its listing up.
  j := public.benefitx_site_top_offers(k, 3);
  IF j <> '{"ranked": [], "new": []}'::jsonb THEN RAISE EXCEPTION 'FAIL: odd window %', j; END IF;
  j := public.benefitx_site_top_offers(k, 30);
  IF jsonb_typeof(j->'ranked') <> 'array' OR jsonb_typeof(j->'new') <> 'array' THEN RAISE EXCEPTION 'FAIL: shape %', j; END IF;
  IF j::text ~* '(email|member|code)' THEN RAISE EXCEPTION 'FAIL: top offers leaks more than counts %', j; END IF;
  UPDATE public.benefitx_claims SET claimed_at = now() WHERE member_id = mem AND listing_id = lst;
  j := public.benefitx_site_top_offers(k, 7);
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(j->'ranked') x WHERE (x->>'id')::uuid = lst AND (x->>'unlocks')::int >= 1) THEN
    RAISE EXCEPTION 'FAIL: claimed listing not ranked %', j; END IF;
  UPDATE public.benefitx_listings SET went_live_at = now() - interval '2 days' WHERE id = lst;
  j := public.benefitx_site_top_offers(k, 7);
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(j->'new') x WHERE (x->>'id')::uuid = lst) THEN RAISE EXCEPTION 'FAIL: new list %', j; END IF;
  UPDATE public.benefitx_listings SET status = 'approved' WHERE id = lst;
  j := public.benefitx_site_top_offers(k, 7);
  IF j::text LIKE '%' || lst::text || '%' THEN RAISE EXCEPTION 'FAIL: non-live listing shown'; END IF;
  UPDATE public.benefitx_listings SET status = 'live' WHERE id = lst;

  -- Claimed-code email: signed out, not claimed, then exactly once.
  j := public.benefitx_site_claim_mail_start(k, repeat('z', 64), lst);
  IF j->>'status' <> 'signed_out' THEN RAISE EXCEPTION 'FAIL: signed out %', j; END IF;
  IF unclaimed IS NOT NULL THEN
    j := public.benefitx_site_claim_mail_start(k, h, unclaimed);
    IF j->>'status' <> 'not_claimed' THEN RAISE EXCEPTION 'FAIL: unclaimed listing %', j; END IF;
  END IF;
  IF other IS NOT NULL THEN
    j := public.benefitx_site_claim_mail_start(k, h2, lst);
    IF j->>'status' <> 'not_claimed' THEN RAISE EXCEPTION 'FAIL: another member''s claim %', j; END IF;
  END IF;
  j := public.benefitx_site_claim_mail_start(k, h, lst);
  IF j->>'status' <> 'send' OR (j->>'email') IS NULL THEN RAISE EXCEPTION 'FAIL: first start %', j->>'status'; END IF;
  log1 := (j->>'log_id')::uuid;
  j := public.benefitx_site_claim_mail_start(k, h, lst);
  IF j->>'status' <> 'already' THEN RAISE EXCEPTION 'FAIL: second start while queued %', j->>'status'; END IF;

  -- A failed send can be retried (after a minute); a sent one never goes again.
  j := public.benefitx_site_claim_mail_done(k, log1, false, repeat('x', 400));
  IF j->>'status' <> 'ok' OR (SELECT length(error) FROM public.benefitx_mail_log WHERE id = log1) <> 300 THEN RAISE EXCEPTION 'FAIL: failed done'; END IF;
  j := public.benefitx_site_claim_mail_start(k, h, lst);
  IF j->>'status' <> 'already' THEN RAISE EXCEPTION 'FAIL: retried within a minute %', j->>'status'; END IF;
  UPDATE public.benefitx_mail_log SET created_at = now() - interval '2 minutes' WHERE id = log1;
  j := public.benefitx_site_claim_mail_start(k, h, lst);
  IF j->>'status' <> 'send' THEN RAISE EXCEPTION 'FAIL: retry after failure %', j->>'status'; END IF;
  log2 := (j->>'log_id')::uuid;
  IF log2 <> log1 THEN RAISE EXCEPTION 'FAIL: retry made a second row'; END IF;
  j := public.benefitx_site_claim_mail_done(k, log2, true);
  IF (SELECT status FROM public.benefitx_mail_log WHERE id = log2) <> 'sent' THEN RAISE EXCEPTION 'FAIL: sent status'; END IF;
  j := public.benefitx_site_claim_mail_done(k, log2, false, 'late');
  IF j->>'status' <> 'not_found' THEN RAISE EXCEPTION 'FAIL: sent row changed again'; END IF;
  UPDATE public.benefitx_mail_log SET created_at = now() - interval '1 day' WHERE id = log2;
  j := public.benefitx_site_claim_mail_start(k, h, lst);
  IF j->>'status' <> 'already' THEN RAISE EXCEPTION 'FAIL: sent twice %', j->>'status'; END IF;
  SELECT count(*) INTO n FROM public.benefitx_mail_log WHERE member_id = mem AND kind = 'claim_code' AND listing_ids[1] = lst;
  IF n <> 1 THEN RAISE EXCEPTION 'FAIL: % rows for one claim', n; END IF;

  -- mail_done only touches claim_code rows.
  INSERT INTO public.benefitx_mail_log (member_id, kind, listing_ids, status) VALUES (mem, 'cashback', ARRAY[]::uuid[], 'queued') RETURNING id INTO log1;
  j := public.benefitx_site_claim_mail_done(k, log1, true);
  IF j->>'status' <> 'not_found' THEN RAISE EXCEPTION 'FAIL: done touched a cashback row'; END IF;

  -- Existing mail kinds still allowed; unknown ones are not.
  INSERT INTO public.benefitx_mail_log (member_id, kind, listing_ids, status) VALUES (mem, 'digest', ARRAY[]::uuid[], 'queued'), (mem, 'expiring', ARRAY[]::uuid[], 'queued'), (mem, 'new_offers', ARRAY[]::uuid[], 'queued');
  BEGIN INSERT INTO public.benefitx_mail_log (member_id, kind, listing_ids, status) VALUES (mem, 'spam', ARRAY[]::uuid[], 'queued');
    RAISE EXCEPTION 'FAIL: unknown kind accepted'; EXCEPTION WHEN check_violation THEN NULL; END;

  -- New banner placement, and an unknown one still refused.
  INSERT INTO public.benefitx_banners (placement, title) VALUES ('employee_top', 'Test employee banner');
  BEGIN INSERT INTO public.benefitx_banners (placement, title) VALUES ('nowhere', 'Bad');
    RAISE EXCEPTION 'FAIL: unknown placement accepted'; EXCEPTION WHEN check_violation THEN NULL; END;
  IF NOT EXISTS (SELECT 1 FROM jsonb_array_elements(public.benefitx_site_banners(k, 'employee_top')) x WHERE x->>'title' = 'Test employee banner') THEN
    RAISE EXCEPTION 'FAIL: employee_top banner not served'; END IF;

  -- Grants: only the site's anon role, never signed-in users.
  IF has_function_privilege('authenticated', 'public.benefitx_site_top_offers(text, integer)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.benefitx_site_claim_mail_start(text, text, uuid)', 'EXECUTE')
     OR has_function_privilege('authenticated', 'public.benefitx_site_claim_mail_done(text, uuid, boolean, text)', 'EXECUTE')
     OR NOT has_function_privilege('anon', 'public.benefitx_site_claim_mail_start(text, text, uuid)', 'EXECUTE') THEN
    RAISE EXCEPTION 'FAIL: grants'; END IF;

  RAISE EXCEPTION 'ALL EMPLOYEE PAGE TESTS PASSED (rolled back)';
END $t$;
