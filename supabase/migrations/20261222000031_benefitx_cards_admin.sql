-- BenefitX: card-wise offers (part 2 of 3: dashboard functions)
-- ---------------------------------------------------------------------------
-- The Goself dashboard reads and writes cards, card offers and source reviews only through these
-- functions. Each one refuses anyone who is not an admin (is_admin()). Changes are written to
-- admin_audit_log by the table triggers (0017 for bank offers, 0030 for the rest).
-- Imported rows always arrive as drafts with no check date: a person checks each one before it goes live.
-- ---------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.benefitx_admin_require()
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
END;
$$;

-- The site name of an https address, lower case ("https://Offers.Bank.example/x" -> "offers.bank.example").
CREATE OR REPLACE FUNCTION public.benefitx_url_host(p_url text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = public AS $$
  SELECT lower(substring(p_url from '^https://([^/:?#@\s]+)'));
$$;

-- Whether the agent may read this address: its site (or a parent site) is marked "allowed" after a terms review.
CREATE OR REPLACE FUNCTION public.benefitx_source_reading(p_url text)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT coalesce((
    SELECT s.automated_reading FROM public.benefitx_offer_sources s
    WHERE public.benefitx_url_host(p_url) = s.host OR public.benefitx_url_host(p_url) LIKE '%.' || s.host
    ORDER BY (s.automated_reading = 'not_allowed') DESC, length(s.host) DESC
    LIMIT 1), 'unreviewed');
$$;

-- ---------------------------------------------------------------- cards
CREATE OR REPLACE FUNCTION public.benefitx_admin_cards()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_admin_require();
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', c.id, 'slug', c.slug, 'issuer', c.issuer, 'network', c.network, 'kind', c.kind, 'card_name', c.card_name,
      'variant', c.variant, 'official_url', c.official_url, 'is_live', c.is_live, 'updated_at', c.updated_at,
      'offers', (SELECT count(*) FROM public.benefitx_bank_offer_cards l WHERE l.card_id = c.id),
      'live_offers', (SELECT count(*) FROM public.benefitx_bank_offer_cards l JOIN public.benefitx_bank_offers b ON b.id = l.offer_id
                      WHERE l.card_id = c.id AND b.status = 'live'))
      ORDER BY c.issuer, c.card_name, c.variant NULLS FIRST), '[]'::jsonb)
    FROM public.benefitx_cards c);
END;
$$;

-- p_card: {id?, slug, issuer, network, kind, card_name, variant, official_url, is_live}. Returns the id.
CREATE OR REPLACE FUNCTION public.benefitx_admin_card_save(p_card jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_id uuid := nullif(p_card ->> 'id', '')::uuid;
BEGIN
  PERFORM public.benefitx_admin_require();
  IF jsonb_typeof(p_card) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Card details are missing' USING ERRCODE = 'check_violation'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO public.benefitx_cards (slug, issuer, network, kind, card_name, variant, official_url, is_live)
    VALUES (p_card ->> 'slug', p_card ->> 'issuer', p_card ->> 'network', coalesce(p_card ->> 'kind', 'credit'), p_card ->> 'card_name',
            nullif(p_card ->> 'variant', ''), nullif(p_card ->> 'official_url', ''), coalesce((p_card ->> 'is_live')::boolean, false))
    RETURNING id INTO v_id;
  ELSE
    UPDATE public.benefitx_cards SET
      slug = coalesce(p_card ->> 'slug', slug), issuer = coalesce(p_card ->> 'issuer', issuer), network = coalesce(p_card ->> 'network', network),
      kind = coalesce(p_card ->> 'kind', kind), card_name = coalesce(p_card ->> 'card_name', card_name),
      variant = CASE WHEN p_card ? 'variant' THEN nullif(p_card ->> 'variant', '') ELSE variant END,
      official_url = CASE WHEN p_card ? 'official_url' THEN nullif(p_card ->> 'official_url', '') ELSE official_url END,
      is_live = coalesce((p_card ->> 'is_live')::boolean, is_live)
    WHERE id = v_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Card not found' USING ERRCODE = 'no_data_found'; END IF;
  END IF;
  RETURN v_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_card_delete(p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_admin_require();
  DELETE FROM public.benefitx_cards WHERE id = p_id;
END;
$$;

-- ---------------------------------------------------------------- card offers (bank offers with cards)
CREATE OR REPLACE FUNCTION public.benefitx_admin_card_offers()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_admin_require();
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
      'id', b.id, 'bank', b.bank, 'payment_type', b.payment_type, 'card_name', b.card_name, 'network', b.network, 'source_kind', b.source_kind,
      'brand_name', b.brand_name, 'category', b.category, 'title', b.title, 'discount_kind', b.discount_kind, 'discount_value', b.discount_value,
      'max_discount', b.max_discount, 'min_spend', b.min_spend, 'valid_from', b.valid_from, 'valid_until', b.valid_until,
      'how_to', b.how_to, 'terms', b.terms, 'source_url', b.source_url, 'status', b.status, 'verified_on', b.verified_on, 'verified_by', b.verified_by,
      'updated_at', b.updated_at,
      'card_ids', (SELECT coalesce(jsonb_agg(l.card_id), '[]'::jsonb) FROM public.benefitx_bank_offer_cards l WHERE l.offer_id = b.id),
      'source_reading', public.benefitx_source_reading(b.source_url),
      'agent', (SELECT jsonb_build_object('outcome', s.outcome, 'note', s.note, 'proposal', s.proposal, 'checked_at', s.checked_at)
                FROM public.benefitx_bank_agent_state s WHERE s.offer_id = b.id))
      ORDER BY b.status = 'live' DESC, b.bank, b.brand_name), '[]'::jsonb)
    FROM public.benefitx_bank_offers b);
END;
$$;

-- p_offer: the bank offer's fields (id to update). p_card_ids: the cards it applies to (replaces the list).
-- Saving never changes the status or the check date; use the status and "mark checked" functions for those.
CREATE OR REPLACE FUNCTION public.benefitx_admin_card_offer_save(p_offer jsonb, p_card_ids uuid[] DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_id uuid := nullif(p_offer ->> 'id', '')::uuid;
BEGIN
  PERFORM public.benefitx_admin_require();
  IF jsonb_typeof(p_offer) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Offer details are missing' USING ERRCODE = 'check_violation'; END IF;
  IF v_id IS NULL THEN
    INSERT INTO public.benefitx_bank_offers (bank, payment_type, card_name, network, source_kind, brand_name, category, title, discount_kind,
      discount_value, max_discount, min_spend, valid_from, valid_until, how_to, terms, source_url, status)
    VALUES (p_offer ->> 'bank', p_offer ->> 'payment_type', nullif(p_offer ->> 'card_name', ''), nullif(p_offer ->> 'network', ''),
      coalesce(nullif(p_offer ->> 'source_kind', ''), 'admin'), p_offer ->> 'brand_name', coalesce(nullif(p_offer ->> 'category', ''), 'shopping'),
      p_offer ->> 'title', p_offer ->> 'discount_kind', (p_offer ->> 'discount_value')::numeric, nullif(p_offer ->> 'max_discount', '')::integer,
      nullif(p_offer ->> 'min_spend', '')::integer, nullif(p_offer ->> 'valid_from', '')::date, nullif(p_offer ->> 'valid_until', '')::date,
      nullif(p_offer ->> 'how_to', ''), nullif(p_offer ->> 'terms', ''), p_offer ->> 'source_url', 'draft')
    RETURNING id INTO v_id;
  ELSE
    UPDATE public.benefitx_bank_offers SET
      bank = coalesce(p_offer ->> 'bank', bank), payment_type = coalesce(p_offer ->> 'payment_type', payment_type),
      card_name = CASE WHEN p_offer ? 'card_name' THEN nullif(p_offer ->> 'card_name', '') ELSE card_name END,
      network = CASE WHEN p_offer ? 'network' THEN nullif(p_offer ->> 'network', '') ELSE network END,
      source_kind = coalesce(nullif(p_offer ->> 'source_kind', ''), source_kind),
      brand_name = coalesce(p_offer ->> 'brand_name', brand_name), category = coalesce(nullif(p_offer ->> 'category', ''), category),
      title = coalesce(p_offer ->> 'title', title), discount_kind = coalesce(p_offer ->> 'discount_kind', discount_kind),
      discount_value = coalesce((p_offer ->> 'discount_value')::numeric, discount_value),
      max_discount = CASE WHEN p_offer ? 'max_discount' THEN nullif(p_offer ->> 'max_discount', '')::integer ELSE max_discount END,
      min_spend = CASE WHEN p_offer ? 'min_spend' THEN nullif(p_offer ->> 'min_spend', '')::integer ELSE min_spend END,
      valid_from = CASE WHEN p_offer ? 'valid_from' THEN nullif(p_offer ->> 'valid_from', '')::date ELSE valid_from END,
      valid_until = CASE WHEN p_offer ? 'valid_until' THEN nullif(p_offer ->> 'valid_until', '')::date ELSE valid_until END,
      how_to = CASE WHEN p_offer ? 'how_to' THEN nullif(p_offer ->> 'how_to', '') ELSE how_to END,
      terms = CASE WHEN p_offer ? 'terms' THEN nullif(p_offer ->> 'terms', '') ELSE terms END,
      source_url = coalesce(p_offer ->> 'source_url', source_url)
    WHERE id = v_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Offer not found' USING ERRCODE = 'no_data_found'; END IF;
  END IF;
  IF p_card_ids IS NOT NULL THEN
    IF cardinality(p_card_ids) > 50 THEN RAISE EXCEPTION 'An offer can name at most 50 cards' USING ERRCODE = 'check_violation'; END IF;
    DELETE FROM public.benefitx_bank_offer_cards WHERE offer_id = v_id AND card_id <> ALL (p_card_ids);
    INSERT INTO public.benefitx_bank_offer_cards (offer_id, card_id)
    SELECT v_id, c.id FROM public.benefitx_cards c WHERE c.id = ANY (p_card_ids)
    ON CONFLICT DO NOTHING;
  END IF;
  RETURN v_id;
END;
$$;

-- draft / live / paused. Going live runs the existing checks (checked in the last 30 days, not ended).
CREATE OR REPLACE FUNCTION public.benefitx_admin_card_offer_status(p_id uuid, p_status text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_admin_require();
  IF p_status NOT IN ('draft','live','paused') THEN RAISE EXCEPTION 'Unknown status' USING ERRCODE = 'check_violation'; END IF;
  UPDATE public.benefitx_bank_offers SET status = p_status WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Offer not found' USING ERRCODE = 'no_data_found'; END IF;
END;
$$;

-- A person has checked the offer on its source page today. Clears any agent proposal.
CREATE OR REPLACE FUNCTION public.benefitx_admin_card_offer_checked(p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_admin_require();
  UPDATE public.benefitx_bank_offers SET verified_on = current_date WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Offer not found' USING ERRCODE = 'no_data_found'; END IF;
  UPDATE public.benefitx_bank_agent_state SET outcome = 'reviewed', proposal = NULL, note = 'Checked by the team.' WHERE offer_id = p_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_card_offer_delete(p_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_admin_require();
  DELETE FROM public.benefitx_bank_offers WHERE id = p_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_card_offer_history(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_admin_require();
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('ran_at', c.ran_at, 'outcome', c.outcome, 'note', c.note, 'changes', c.changes, 'model', c.model)
                                     ORDER BY c.ran_at DESC), '[]'::jsonb)
          FROM (SELECT * FROM public.benefitx_bank_agent_checks WHERE offer_id = p_id ORDER BY ran_at DESC LIMIT 30) c);
END;
$$;

-- CSV import. p_rows: up to 500 objects with the offer fields plus "cards" (card slugs separated by ";").
-- Every row becomes a draft with no check date. Rows with a problem are skipped and reported back.
CREATE OR REPLACE FUNCTION public.benefitx_admin_card_offers_import(p_rows jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r        jsonb;
  i        integer := 0;
  v_id     uuid;
  v_ids    uuid[];
  v_slugs  text[];
  v_bad    text[];
  v_made   integer := 0;
  v_errors jsonb := '[]'::jsonb;
BEGIN
  PERFORM public.benefitx_admin_require();
  IF jsonb_typeof(p_rows) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Rows are missing' USING ERRCODE = 'check_violation'; END IF;
  IF jsonb_array_length(p_rows) > 500 THEN RAISE EXCEPTION 'Import at most 500 rows at a time' USING ERRCODE = 'check_violation'; END IF;
  FOR r IN SELECT * FROM jsonb_array_elements(p_rows) LOOP
    i := i + 1;
    BEGIN
      v_slugs := ARRAY(SELECT DISTINCT lower(btrim(s)) FROM unnest(string_to_array(coalesce(r ->> 'cards', ''), ';')) s WHERE btrim(s) <> '');
      SELECT array_agg(id) INTO v_ids FROM public.benefitx_cards WHERE slug = ANY (v_slugs);
      v_bad := ARRAY(SELECT s FROM unnest(v_slugs) s WHERE NOT EXISTS (SELECT 1 FROM public.benefitx_cards c WHERE c.slug = s));
      IF cardinality(v_bad) > 0 THEN
        RAISE EXCEPTION 'Unknown card: %', array_to_string(v_bad, ', ') USING ERRCODE = 'check_violation';
      END IF;
      v_id := public.benefitx_admin_card_offer_save((r - 'id' - 'status' - 'verified_on' - 'cards') ||
                jsonb_build_object('source_kind', coalesce(nullif(r ->> 'source_kind', ''), 'csv_import')), coalesce(v_ids, '{}'::uuid[]));
      v_made := v_made + 1;
    EXCEPTION WHEN OTHERS THEN
      v_errors := v_errors || jsonb_build_object('row', i, 'error', left(SQLERRM, 200));
    END;
  END LOOP;
  PERFORM public.benefitx_admin_log('benefitx.card_offer.import', 'benefitx_bank_offers', NULL,
          jsonb_build_object('rows', i, 'created', v_made, 'errors', jsonb_array_length(v_errors)));
  RETURN jsonb_build_object('rows', i, 'created', v_made, 'errors', v_errors);
END;
$$;

-- ---------------------------------------------------------------- websites the agent may read
CREATE OR REPLACE FUNCTION public.benefitx_admin_offer_sources()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_admin_require();
  RETURN jsonb_build_object(
    'sources', (SELECT coalesce(jsonb_agg(to_jsonb(s) ORDER BY s.host), '[]'::jsonb) FROM public.benefitx_offer_sources s),
    -- sites that offers link to but nobody has reviewed yet
    'unreviewed', (SELECT coalesce(jsonb_agg(DISTINCT public.benefitx_url_host(b.source_url)), '[]'::jsonb)
                   FROM public.benefitx_bank_offers b
                   WHERE public.benefitx_source_reading(b.source_url) = 'unreviewed'
                     AND NOT EXISTS (SELECT 1 FROM public.benefitx_offer_sources s WHERE s.host = public.benefitx_url_host(b.source_url))));
END;
$$;

-- p_source: {host, name, terms_url, automated_reading, note, reviewed_on}
CREATE OR REPLACE FUNCTION public.benefitx_admin_offer_source_save(p_source jsonb)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_admin_require();
  INSERT INTO public.benefitx_offer_sources AS s (host, name, terms_url, automated_reading, note, reviewed_on)
  VALUES (lower(btrim(p_source ->> 'host')), nullif(p_source ->> 'name', ''), nullif(p_source ->> 'terms_url', ''),
          coalesce(nullif(p_source ->> 'automated_reading', ''), 'unreviewed'), nullif(p_source ->> 'note', ''),
          nullif(p_source ->> 'reviewed_on', '')::date)
  ON CONFLICT (host) DO UPDATE SET name = EXCLUDED.name, terms_url = EXCLUDED.terms_url, automated_reading = EXCLUDED.automated_reading,
    note = EXCLUDED.note, reviewed_on = EXCLUDED.reviewed_on;
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_admin_offer_source_delete(p_host text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.benefitx_admin_require();
  DELETE FROM public.benefitx_offer_sources WHERE host = lower(btrim(p_host));
END;
$$;

-- ---------------------------------------------------------------- who may call what
REVOKE ALL ON FUNCTION public.benefitx_admin_require() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_url_host(text) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_source_reading(text) FROM PUBLIC, anon, authenticated;
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'benefitx_admin_cards()', 'benefitx_admin_card_save(jsonb)', 'benefitx_admin_card_delete(uuid)',
    'benefitx_admin_card_offers()', 'benefitx_admin_card_offer_save(jsonb, uuid[])', 'benefitx_admin_card_offer_status(uuid, text)',
    'benefitx_admin_card_offer_checked(uuid)', 'benefitx_admin_card_offer_delete(uuid)', 'benefitx_admin_card_offer_history(uuid)',
    'benefitx_admin_card_offers_import(jsonb)', 'benefitx_admin_offer_sources()', 'benefitx_admin_offer_source_save(jsonb)',
    'benefitx_admin_offer_source_delete(text)']
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION public.%s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION public.%s TO authenticated', f);
  END LOOP;
END $$;
NOTIFY pgrst, 'reload schema';
