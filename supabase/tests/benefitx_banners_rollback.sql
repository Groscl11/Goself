-- Test for 20261223000060_benefitx_banners.sql. Ends with RAISE EXCEPTION, so everything (including the migration
-- when run in the same batch) is rolled back. Expect the error text 'ALL BANNER TESTS PASSED (rolled back)'.
DO $t$
DECLARE
  k text := repeat('t', 40); adm uuid; usr uuid; a uuid; b uuid; c uuid; j jsonb; ok boolean;
BEGIN
  UPDATE public.benefitx_settings SET value = encode(sha256(convert_to(k, 'UTF8')), 'hex') WHERE name = 'site_key_sha256';
  SELECT id INTO adm FROM public.profiles WHERE role = 'admin' LIMIT 1;
  SELECT id INTO usr FROM public.profiles WHERE role <> 'admin' LIMIT 1;

  -- Wrong key is refused.
  BEGIN PERFORM public.benefitx_site_banners('nope'); RAISE EXCEPTION 'FAIL: bad key accepted';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;

  -- Non-admin cannot write.
  PERFORM set_config('request.jwt.claims', json_build_object('sub', usr, 'role', 'authenticated')::text, true);
  BEGIN PERFORM public.benefitx_admin_banner_save(NULL, 'home_hero', 'Hack', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, true, 'all', NULL);
    RAISE EXCEPTION 'FAIL: non-admin saved';
  EXCEPTION WHEN insufficient_privilege THEN NULL; END;

  PERFORM set_config('request.jwt.claims', json_build_object('sub', adm, 'role', 'authenticated')::text, true);
  a := public.benefitx_admin_banner_save(NULL, 'home_hero', 'Test A', 'Sub', NULL, NULL, '/brands', 'See brands', NULL, NULL, 20, true, 'all', NULL);
  b := public.benefitx_admin_banner_save(NULL, 'home_hero', 'Test B', NULL, NULL, NULL, NULL, NULL, NULL, NULL, 10, true, 'verified', NULL);
  c := public.benefitx_admin_banner_save(NULL, 'home_hero', 'Test C future', NULL, NULL, NULL, NULL, NULL, now() + interval '1 day', NULL, 5, true, 'all', NULL);

  -- Bad image host, missing alt and javascript: link are rejected by checks.
  BEGIN PERFORM public.benefitx_admin_banner_save(NULL, 'home_hero', 'Evil', NULL, 'https://evil.com/x.png', 'alt text', NULL, NULL, NULL, NULL, NULL, true, 'all', NULL);
    RAISE EXCEPTION 'FAIL: foreign image accepted'; EXCEPTION WHEN check_violation THEN NULL; END;
  BEGIN PERFORM public.benefitx_admin_banner_save(NULL, 'home_hero', 'Evil', NULL, '/banners/x.png', NULL, NULL, NULL, NULL, NULL, NULL, true, 'all', NULL);
    RAISE EXCEPTION 'FAIL: image without alt accepted'; EXCEPTION WHEN check_violation THEN NULL; END;
  BEGIN PERFORM public.benefitx_admin_banner_save(NULL, 'home_hero', 'Evil', NULL, NULL, NULL, 'javascript:alert(1)', NULL, NULL, NULL, NULL, true, 'all', NULL);
    RAISE EXCEPTION 'FAIL: js link accepted'; EXCEPTION WHEN check_violation THEN NULL; END;
  BEGIN PERFORM public.benefitx_admin_banner_save(NULL, 'home_hero', 'Evil', NULL, NULL, NULL, '//evil.com/x', NULL, NULL, NULL, NULL, true, 'all', NULL);
    RAISE EXCEPTION 'FAIL: protocol-relative link accepted'; EXCEPTION WHEN check_violation THEN NULL; END;
  BEGIN PERFORM public.benefitx_admin_banner_save(NULL, 'home_hero', 'Emp', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL, true, 'employer', 'no-such-employer-xyz');
    RAISE EXCEPTION 'FAIL: unknown employer accepted'; EXCEPTION WHEN check_violation THEN NULL; END;

  -- Site sees A and B (B first by priority), not the future C.
  j := public.benefitx_site_banners(k, 'home_hero') ;
  SELECT jsonb_agg(x->>'title') INTO j FROM jsonb_array_elements(j) x WHERE x->>'title' LIKE 'Test %';
  IF j <> '["Test B", "Test A"]'::jsonb THEN RAISE EXCEPTION 'FAIL: site list %', j; END IF;

  -- Reorder: A before B.
  PERFORM public.benefitx_admin_banner_reorder('home_hero', ARRAY[a, b]);
  SELECT jsonb_agg(x->>'title') INTO j FROM jsonb_array_elements(public.benefitx_site_banners(k, 'home_hero')) x WHERE x->>'title' LIKE 'Test %';
  IF j <> '["Test A", "Test B"]'::jsonb THEN RAISE EXCEPTION 'FAIL: reorder %', j; END IF;

  -- Tracking: impression counted once per visitor; click counted; future banner ignored.
  PERFORM public.benefitx_site_banner_track(k, a, 'impression', 'abcdef0123456789');
  PERFORM public.benefitx_site_banner_track(k, a, 'impression', 'abcdef0123456789');
  PERFORM public.benefitx_site_banner_track(k, a, 'click', 'abcdef0123456789');
  PERFORM public.benefitx_site_banner_track(k, c, 'impression', 'abcdef0123456789');
  PERFORM public.benefitx_site_banner_track(k, a, 'impression', 'not-hex!');
  IF (SELECT impressions FROM public.benefitx_banners WHERE id = a) <> 1 OR (SELECT clicks FROM public.benefitx_banners WHERE id = a) <> 1
     OR (SELECT impressions FROM public.benefitx_banners WHERE id = c) <> 0 THEN RAISE EXCEPTION 'FAIL: counters'; END IF;

  -- Admin list shows state and CTR.
  SELECT x INTO j FROM jsonb_array_elements(public.benefitx_admin_banners()) x WHERE (x->>'id')::uuid = a;
  IF (j->>'ctr')::numeric <> 100 OR j->>'state' <> 'live' THEN RAISE EXCEPTION 'FAIL: admin list %', j; END IF;
  SELECT x->>'state' = 'scheduled' INTO ok FROM jsonb_array_elements(public.benefitx_admin_banners()) x WHERE (x->>'id')::uuid = c;
  IF NOT ok THEN RAISE EXCEPTION 'FAIL: scheduled state'; END IF;

  -- Pause hides it from the site; delete removes it and its events.
  PERFORM public.benefitx_admin_banner_set_active(a, false);
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(public.benefitx_site_banners(k)) x WHERE (x->>'id')::uuid = a) THEN RAISE EXCEPTION 'FAIL: paused shown'; END IF;
  PERFORM public.benefitx_admin_banner_delete(a);
  IF EXISTS (SELECT 1 FROM public.benefitx_banner_events WHERE banner_id = a) THEN RAISE EXCEPTION 'FAIL: events left'; END IF;

  -- Audit rows written; counter bumps not audited.
  IF (SELECT count(*) FROM public.admin_audit_log WHERE target_id = a) < 3 THEN RAISE EXCEPTION 'FAIL: audit'; END IF;

  -- anon/authenticated have no direct table access.
  IF has_table_privilege('anon', 'public.benefitx_banners', 'SELECT') OR has_table_privilege('authenticated', 'public.benefitx_banners', 'SELECT')
     OR has_table_privilege('anon', 'public.benefitx_banner_events', 'INSERT') THEN RAISE EXCEPTION 'FAIL: table grants'; END IF;
  IF has_function_privilege('anon', 'public.benefitx_admin_banners()', 'EXECUTE') THEN RAISE EXCEPTION 'FAIL: anon can run admin fn'; END IF;

  RAISE EXCEPTION 'ALL BANNER TESTS PASSED (rolled back)';
END $t$;
