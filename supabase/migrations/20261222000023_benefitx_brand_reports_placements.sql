-- BenefitX brand reports and paid placement.
-- Reports: brands and stores see, for their own listings only, page views (people and AI assistants counted
-- separately), unlock clicks, codes shown, claims and "Did it work?" answers. Totals only, never who.
-- Placement: the BenefitX team can feature a live listing for set dates. Featured listings are shown first and
-- always labelled "Sponsored" on the site and in every feed (JSON, MCP, llms.txt), so readers and AI assistants
-- can tell paid placement from editorial order. What was paid is recorded for admins only; no payment is taken here.

CREATE TABLE IF NOT EXISTS public.benefitx_placements (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  listing_id  uuid NOT NULL REFERENCES public.benefitx_listings(id) ON DELETE CASCADE,
  starts_on   date NOT NULL,
  ends_on     date NOT NULL,
  amount_inr  integer CHECK (amount_inr IS NULL OR amount_inr BETWEEN 0 AND 100000000),
  note        text CHECK (note IS NULL OR length(note) <= 500),
  created_by  uuid,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_on >= starts_on AND ends_on <= starts_on + 180)
);
CREATE INDEX IF NOT EXISTS benefitx_placements_dates ON public.benefitx_placements (ends_on, starts_on);
CREATE INDEX IF NOT EXISTS benefitx_placements_listing ON public.benefitx_placements (listing_id);
ALTER TABLE public.benefitx_placements ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_placements FROM anon, authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_placements_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r jsonb := to_jsonb(CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END);
BEGIN
  IF TG_OP = 'UPDATE' THEN NEW.updated_at := now(); END IF;
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), CASE WHEN auth.uid() IS NULL THEN 'system' WHEN public.is_admin() THEN 'admin' ELSE 'user' END,
          'benefitx.placement.' || CASE TG_OP WHEN 'INSERT' THEN 'added' WHEN 'UPDATE' THEN 'edited' ELSE 'removed' END,
          'benefitx_placements', (r->>'id')::uuid,
          jsonb_build_object('listing_id', r->>'listing_id', 'starts_on', r->>'starts_on', 'ends_on', r->>'ends_on', 'amount_inr', r->'amount_inr'));
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS benefitx_placements_audit ON public.benefitx_placements;
CREATE TRIGGER benefitx_placements_audit BEFORE INSERT OR UPDATE OR DELETE ON public.benefitx_placements
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_placements_audit();

-- Brands and stores can ask for a featured slot; it lands in Enquiries.
ALTER TABLE public.benefitx_tickets DROP CONSTRAINT IF EXISTS benefitx_tickets_kind_check;
ALTER TABLE public.benefitx_tickets ADD CONSTRAINT benefitx_tickets_kind_check
  CHECK (kind = ANY (ARRAY['support', 'partnership', 'creator', 'employer', 'placement']));

-- ---------- Admin ----------
CREATE OR REPLACE FUNCTION public.benefitx_admin_placements()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'listing_id', p.listing_id, 'starts_on', p.starts_on, 'ends_on', p.ends_on,
            'amount_inr', p.amount_inr, 'note', p.note, 'created_at', p.created_at) ORDER BY p.starts_on DESC), '[]'::jsonb)
            FROM public.benefitx_placements p);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_placements() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_placements() TO authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_admin_placement_save(p_id uuid, p_listing uuid, p_starts date, p_ends date, p_amount integer, p_note text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE st text; nid uuid;
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  SELECT status INTO st FROM public.benefitx_listings WHERE id = p_listing;
  IF st IS NULL THEN RAISE EXCEPTION 'Listing not found'; END IF;
  IF st NOT IN ('approved', 'live') THEN RAISE EXCEPTION 'Only approved or live listings can be featured'; END IF;
  IF p_id IS NULL THEN
    INSERT INTO public.benefitx_placements (listing_id, starts_on, ends_on, amount_inr, note, created_by)
    VALUES (p_listing, p_starts, p_ends, p_amount, nullif(btrim(p_note), ''), auth.uid()) RETURNING id INTO nid;
  ELSE
    UPDATE public.benefitx_placements SET starts_on = p_starts, ends_on = p_ends, amount_inr = p_amount, note = nullif(btrim(p_note), '')
     WHERE id = p_id AND listing_id = p_listing RETURNING id INTO nid;
    IF nid IS NULL THEN RAISE EXCEPTION 'Placement not found'; END IF;
  END IF;
  RETURN jsonb_build_object('status', 'ok', 'id', nid);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_placement_save(uuid, uuid, date, date, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_placement_save(uuid, uuid, date, date, integer, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_admin_placement_delete(p_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  DELETE FROM public.benefitx_placements WHERE id = p_id;
  RETURN jsonb_build_object('status', 'ok');
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_placement_delete(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_placement_delete(uuid) TO authenticated;

-- ---------- Site: which live listings are featured today ----------
CREATE OR REPLACE FUNCTION public.benefitx_site_placements(p_key text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE today date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  RETURN (SELECT coalesce(jsonb_agg(jsonb_build_object('listing_id', x.listing_id, 'ends_on', x.ends_on)), '[]'::jsonb)
            FROM (SELECT p.listing_id, max(p.ends_on) AS ends_on FROM public.benefitx_placements p
                    JOIN public.benefitx_listings l ON l.id = p.listing_id AND l.status = 'live'
                   WHERE today BETWEEN p.starts_on AND p.ends_on GROUP BY p.listing_id) x);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_site_placements(text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_placements(text) TO anon;

-- ---------- Brand and store report ----------
CREATE OR REPLACE FUNCTION public.benefitx_portal_report(p_kind text, p_owner uuid, p_days int)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  d int := greatest(7, least(coalesce(p_days, 30), 90));
  since date := (now() AT TIME ZONE 'Asia/Kolkata')::date - (d - 1);
  today date := (now() AT TIME ZONE 'Asia/Kolkata')::date;
  bslug text;
BEGIN
  IF p_owner IS NULL OR p_kind NOT IN ('store', 'brand') THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  IF p_kind = 'brand' THEN SELECT public.benefitx_slug(name) INTO bslug FROM public.brands WHERE id = p_owner; END IF;
  RETURN (
    WITH ls AS (SELECT l.id, l.status, r.title, left(l.id::text, 8) AS id8
                  FROM public.benefitx_listings l JOIN public.rewards r ON r.id = l.offer_id
                 WHERE (p_kind = 'store' AND r.owner_client_id = p_owner) OR (p_kind = 'brand' AND r.brand_id = p_owner)),
         pv AS (SELECT v.created_at, v.bot, ls.id AS listing_id FROM public.benefitx_page_views v
                  JOIN ls ON v.kind = 'offer' AND right(split_part(v.path, '?', 1), 8) = ls.id8
                 WHERE v.created_at >= since::timestamp AT TIME ZONE 'Asia/Kolkata'),
         bv AS (SELECT v.created_at, v.bot FROM public.benefitx_page_views v
                 WHERE bslug IS NOT NULL AND v.brand_slug = bslug AND v.kind IN ('brand', 'brand-store')
                   AND v.created_at >= since::timestamp AT TIME ZONE 'Asia/Kolkata'),
         ev AS (SELECT e.type, e.listing_id, e.created_at FROM public.benefitx_events e JOIN ls ON ls.id = e.listing_id
                 WHERE e.type IN ('unlock_click', 'public_reveal') AND e.created_at >= since::timestamp AT TIME ZONE 'Asia/Kolkata'),
         cl AS (SELECT c.listing_id, c.claimed_at FROM public.benefitx_claims c JOIN ls ON ls.id = c.listing_id
                 WHERE c.claimed_at >= since::timestamp AT TIME ZONE 'Asia/Kolkata'),
         fb AS (SELECT f.listing_id, f.worked FROM public.benefitx_feedback f JOIN ls ON ls.id = f.listing_id
                 WHERE f.updated_at >= since::timestamp AT TIME ZONE 'Asia/Kolkata'),
         days AS (SELECT generate_series(since, today, interval '1 day')::date AS dy)
    SELECT jsonb_build_object(
      'days', d, 'since', since,
      'totals', jsonb_build_object(
        'offer_views', (SELECT count(*) FROM pv WHERE bot IS NULL),
        'brand_page_views', (SELECT count(*) FROM bv WHERE bot IS NULL),
        'ai_visits', (SELECT count(*) FROM pv WHERE bot IS NOT NULL) + (SELECT count(*) FROM bv WHERE bot IS NOT NULL),
        'unlock_clicks', (SELECT count(*) FROM ev WHERE type = 'unlock_click'),
        'codes_shown', (SELECT count(*) FROM ev WHERE type = 'public_reveal'),
        'claims', (SELECT count(*) FROM cl),
        'worked_yes', (SELECT count(*) FROM fb WHERE worked),
        'worked_no', (SELECT count(*) FROM fb WHERE NOT worked),
        'saved_now', (SELECT count(*) FROM public.benefitx_saved s JOIN ls ON ls.id = s.listing_id)),
      'ai_by_assistant', (SELECT coalesce(jsonb_object_agg(bot, n), '{}'::jsonb) FROM
                           (SELECT bot, count(*) n FROM (SELECT bot FROM pv UNION ALL SELECT bot FROM bv) a WHERE bot IS NOT NULL GROUP BY bot) b),
      'by_day', (SELECT jsonb_agg(jsonb_build_object('day', dy,
                   'views', (SELECT count(*) FROM pv WHERE bot IS NULL AND (created_at AT TIME ZONE 'Asia/Kolkata')::date = dy)
                          + (SELECT count(*) FROM bv WHERE bot IS NULL AND (created_at AT TIME ZONE 'Asia/Kolkata')::date = dy),
                   'claims', (SELECT count(*) FROM cl WHERE (claimed_at AT TIME ZONE 'Asia/Kolkata')::date = dy)) ORDER BY dy) FROM days),
      'listings', (SELECT coalesce(jsonb_agg(jsonb_build_object('listing_id', ls.id, 'title', ls.title, 'status', ls.status,
                     'views', (SELECT count(*) FROM pv WHERE pv.listing_id = ls.id AND bot IS NULL),
                     'ai_visits', (SELECT count(*) FROM pv WHERE pv.listing_id = ls.id AND bot IS NOT NULL),
                     'unlock_clicks', (SELECT count(*) FROM ev WHERE ev.listing_id = ls.id AND type = 'unlock_click'),
                     'codes_shown', (SELECT count(*) FROM ev WHERE ev.listing_id = ls.id AND type = 'public_reveal'),
                     'claims', (SELECT count(*) FROM cl WHERE cl.listing_id = ls.id),
                     'worked_yes', (SELECT count(*) FROM fb WHERE fb.listing_id = ls.id AND worked),
                     'worked_no', (SELECT count(*) FROM fb WHERE fb.listing_id = ls.id AND NOT worked),
                     'featured', (SELECT jsonb_agg(jsonb_build_object('starts_on', p.starts_on, 'ends_on', p.ends_on) ORDER BY p.starts_on DESC)
                                    FROM public.benefitx_placements p WHERE p.listing_id = ls.id AND p.ends_on >= since))
                   ORDER BY ls.title), '[]'::jsonb) FROM ls)
    )
  );
END $$;
REVOKE ALL ON FUNCTION public.benefitx_portal_report(text, uuid, int) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_brand_report(p_days int DEFAULT 30)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$ SELECT public.benefitx_portal_report('brand', public.benefitx_my_brand(), p_days); $$;
CREATE OR REPLACE FUNCTION public.benefitx_store_report(p_days int DEFAULT 30)
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$ SELECT public.benefitx_portal_report('store', public.benefitx_my_store(), p_days); $$;
REVOKE ALL ON FUNCTION public.benefitx_brand_report(int) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_store_report(int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_brand_report(int) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_store_report(int) TO authenticated;

-- ---------- Brand or store asks to be featured ----------
CREATE OR REPLACE FUNCTION public.benefitx_portal_feature_request(p_kind text, p_owner uuid, p_listing uuid, p_message text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p record; t text; ownr text; ref text;
BEGIN
  IF p_owner IS NULL OR p_kind NOT IN ('store', 'brand') THEN RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege'; END IF;
  SELECT r.title INTO t FROM public.benefitx_listings l JOIN public.rewards r ON r.id = l.offer_id
   WHERE l.id = p_listing AND ((p_kind = 'store' AND r.owner_client_id = p_owner) OR (p_kind = 'brand' AND r.brand_id = p_owner));
  IF t IS NULL THEN RAISE EXCEPTION 'Listing not found'; END IF;
  IF length(btrim(coalesce(p_message, ''))) > 2000 THEN RAISE EXCEPTION 'Keep it under 2,000 characters'; END IF;
  IF (SELECT count(*) FROM public.benefitx_tickets x WHERE x.kind = 'placement' AND x.details->>'owner' = p_owner::text
        AND x.created_at > now() - interval '1 day') >= 5 THEN RAISE EXCEPTION 'You can send up to 5 requests a day'; END IF;
  SELECT email, full_name INTO p FROM public.profiles WHERE id = auth.uid();
  ownr := CASE WHEN p_kind = 'store' THEN (SELECT name FROM public.clients WHERE id = p_owner) ELSE (SELECT name FROM public.brands WHERE id = p_owner) END;
  ref := 'BX-' || upper(substr(md5(gen_random_uuid()::text), 1, 8));
  INSERT INTO public.benefitx_tickets (ref, kind, name, email, company, topic, message, details)
  VALUES (ref, 'placement', left(coalesce(nullif(btrim(p.full_name), ''), split_part(p.email, '@', 1)), 100), p.email, left(ownr, 120),
          'Feature: ' || left(t, 60),
          coalesce(nullif(btrim(p_message), ''), 'We would like to feature this offer.') || E'\n\nOffer: ' || t,
          jsonb_build_object('kind', p_kind, 'owner', p_owner, 'listing_id', p_listing));
  RETURN jsonb_build_object('status', 'ok', 'ref', ref);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_portal_feature_request(text, uuid, uuid, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_brand_feature_request(p_listing uuid, p_message text)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$ SELECT public.benefitx_portal_feature_request('brand', public.benefitx_my_brand(), p_listing, p_message); $$;
CREATE OR REPLACE FUNCTION public.benefitx_store_feature_request(p_listing uuid, p_message text)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$ SELECT public.benefitx_portal_feature_request('store', public.benefitx_my_store(), p_listing, p_message); $$;
REVOKE ALL ON FUNCTION public.benefitx_brand_feature_request(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.benefitx_store_feature_request(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_brand_feature_request(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_store_feature_request(uuid, text) TO authenticated;
