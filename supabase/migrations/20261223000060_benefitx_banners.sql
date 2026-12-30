-- BenefitX marketing banners: rotating hero slides and strips on the public site, managed in the Goself admin.
--
-- * benefitx_banners       one row per banner, per placement (home_hero, home_strip, brands_top, deals_top).
-- * benefitx_banner_events one row per counted impression or click (for rate limiting); totals are kept on the banner.
-- * Storage bucket "benefitx-banners": public read, admin-only write. PNG, JPEG and WebP only (no SVG), 2 MB max.
--
-- Security: RLS on, no policies and no grants on both tables. The site reads through benefitx_site_banners (site key),
-- counts through benefitx_site_banner_track (site key + per-visitor rate limit). Admins use benefitx_admin_banner_* (is_admin()).
-- Banners are marketing copy written by the team: they never create offers, rates or brand partnerships on their own.

CREATE TABLE IF NOT EXISTS public.benefitx_banners (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  placement     text NOT NULL CHECK (placement IN ('home_hero', 'home_strip', 'brands_top', 'deals_top')),
  title         text NOT NULL CHECK (length(btrim(title)) BETWEEN 2 AND 90),
  subtitle      text CHECK (subtitle IS NULL OR length(subtitle) <= 180),
  -- Only this project's public storage, or an image shipped with the site (/banners/...).
  image_url     text CHECK (image_url IS NULL OR image_url ~ '^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/(benefitx-banners|media)/[A-Za-z0-9._/-]{1,200}$'
                                            OR image_url ~ '^/banners/[a-z0-9-]{1,80}\.(png|webp|jpg|jpeg)$'),
  alt_text      text CHECK (alt_text IS NULL OR length(alt_text) <= 160),
  -- A page on the site ("/brands/myntra") or an https address.
  link_url      text CHECK (link_url IS NULL OR (length(link_url) <= 300 AND (link_url ~ '^/([A-Za-z0-9._~?=&%#-][A-Za-z0-9._~/?=&%#-]*)?$' OR link_url ~ '^https://[a-z0-9.-]+\.[a-z]{2,}(/[^\s"''<>]*)?$'))),
  cta_label     text CHECK (cta_label IS NULL OR length(btrim(cta_label)) BETWEEN 2 AND 30),
  starts_at     timestamptz,
  ends_at       timestamptz,
  priority      integer NOT NULL DEFAULT 100 CHECK (priority BETWEEN 0 AND 100000),  -- lower shows first
  is_active     boolean NOT NULL DEFAULT true,
  audience      text NOT NULL DEFAULT 'all' CHECK (audience IN ('all', 'verified', 'employer')),
  employer_slug text CHECK (employer_slug IS NULL OR employer_slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),
  impressions   bigint NOT NULL DEFAULT 0,
  clicks        bigint NOT NULL DEFAULT 0,
  created_by    uuid,
  updated_by    uuid,
  created_at    timestamptz NOT NULL DEFAULT now(),
  updated_at    timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT benefitx_banners_dates CHECK (ends_at IS NULL OR starts_at IS NULL OR ends_at > starts_at),
  CONSTRAINT benefitx_banners_alt CHECK (image_url IS NULL OR length(btrim(coalesce(alt_text, ''))) >= 3),
  CONSTRAINT benefitx_banners_cta CHECK (cta_label IS NULL OR link_url IS NOT NULL),
  CONSTRAINT benefitx_banners_employer CHECK ((audience = 'employer') = (employer_slug IS NOT NULL))
);
CREATE INDEX IF NOT EXISTS benefitx_banners_live ON public.benefitx_banners (placement, priority) WHERE is_active;
ALTER TABLE public.benefitx_banners ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_banners FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS public.benefitx_banner_events (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  banner_id  uuid NOT NULL REFERENCES public.benefitx_banners (id) ON DELETE CASCADE,
  kind       text NOT NULL CHECK (kind IN ('impression', 'click')),
  visitor    text NOT NULL CHECK (length(visitor) BETWEEN 8 AND 40),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS benefitx_banner_events_visitor ON public.benefitx_banner_events (visitor, created_at);
CREATE INDEX IF NOT EXISTS benefitx_banner_events_banner ON public.benefitx_banner_events (banner_id, created_at);
ALTER TABLE public.benefitx_banner_events ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_banner_events FROM PUBLIC, anon, authenticated;

-- Audit every admin change (counter bumps from the tracker are not audited).
CREATE OR REPLACE FUNCTION public.benefitx_banners_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r jsonb := to_jsonb(CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END);
BEGIN
  IF TG_OP = 'UPDATE' AND (to_jsonb(NEW) - 'impressions' - 'clicks' - 'updated_at') = (to_jsonb(OLD) - 'impressions' - 'clicks' - 'updated_at') THEN
    RETURN NEW;
  END IF;
  IF TG_OP <> 'DELETE' THEN NEW.updated_at := now(); END IF;
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), CASE WHEN auth.uid() IS NULL THEN 'system' WHEN public.is_admin() THEN 'admin' ELSE 'user' END,
          'benefitx.banner.' || CASE TG_OP WHEN 'INSERT' THEN 'added' WHEN 'UPDATE' THEN 'edited' ELSE 'removed' END,
          'benefitx_banners', (r->>'id')::uuid,
          jsonb_build_object('placement', r->>'placement', 'title', r->>'title', 'active', r->'is_active',
                             'starts', r->>'starts_at', 'ends', r->>'ends_at', 'audience', r->>'audience'));
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
REVOKE ALL ON FUNCTION public.benefitx_banners_audit() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS benefitx_banners_audit ON public.benefitx_banners;
CREATE TRIGGER benefitx_banners_audit BEFORE INSERT OR UPDATE OR DELETE ON public.benefitx_banners
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_banners_audit();

-- Storage: public read by URL, only admins may upload, replace or remove.
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('benefitx-banners', 'benefitx-banners', true, 2097152, ARRAY['image/png', 'image/jpeg', 'image/webp'])
ON CONFLICT (id) DO UPDATE SET public = true, file_size_limit = 2097152, allowed_mime_types = ARRAY['image/png', 'image/jpeg', 'image/webp'];

DROP POLICY IF EXISTS benefitx_banners_admin_insert ON storage.objects;
CREATE POLICY benefitx_banners_admin_insert ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'benefitx-banners' AND public.is_admin());
DROP POLICY IF EXISTS benefitx_banners_admin_update ON storage.objects;
CREATE POLICY benefitx_banners_admin_update ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'benefitx-banners' AND public.is_admin()) WITH CHECK (bucket_id = 'benefitx-banners' AND public.is_admin());
DROP POLICY IF EXISTS benefitx_banners_admin_delete ON storage.objects;
CREATE POLICY benefitx_banners_admin_delete ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'benefitx-banners' AND public.is_admin());
DROP POLICY IF EXISTS benefitx_banners_admin_select ON storage.objects;
CREATE POLICY benefitx_banners_admin_select ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'benefitx-banners' AND public.is_admin());

-- Site: banners running now, at most 8 per placement, in display order. Public fields only (no counters).
-- Audience is returned so the site can keep 'verified' and 'employer' banners to signed-in members.
CREATE OR REPLACE FUNCTION public.benefitx_site_banners(p_key text, p_placement text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'id', b.id, 'placement', b.placement, 'title', b.title, 'subtitle', b.subtitle,
             'image_url', b.image_url, 'alt_text', b.alt_text, 'link_url', b.link_url, 'cta_label', b.cta_label,
             'audience', b.audience, 'employer_slug', b.employer_slug, 'ends_at', b.ends_at)
             ORDER BY b.placement, b.priority, b.created_at), '[]'::jsonb)
      FROM (SELECT x.*, row_number() OVER (PARTITION BY x.placement ORDER BY x.priority, x.created_at) AS n
              FROM public.benefitx_banners x
             WHERE x.is_active
               AND (x.starts_at IS NULL OR x.starts_at <= now())
               AND (x.ends_at IS NULL OR x.ends_at > now())
               AND (p_placement IS NULL OR x.placement = p_placement)) b
     WHERE b.n <= 8
  );
END $$;
REVOKE ALL ON FUNCTION public.benefitx_site_banners(text, text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_banners(text, text) TO anon;

-- Site: count an impression or a click. Never returns data.
-- Rate limits per anonymous visitor key: one impression per banner per 30 minutes, one click per banner per minute,
-- and at most 60 counted events per visitor per minute. Banners that are not running are ignored.
CREATE OR REPLACE FUNCTION public.benefitx_site_banner_track(p_key text, p_banner uuid, p_kind text, p_visitor text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v text := left(p_visitor, 40);
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_banner IS NULL OR p_kind NOT IN ('impression', 'click') OR v IS NULL OR v !~ '^[a-f0-9]{8,40}$' THEN
    RETURN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.benefitx_banners b WHERE b.id = p_banner AND b.is_active
                   AND (b.starts_at IS NULL OR b.starts_at <= now()) AND (b.ends_at IS NULL OR b.ends_at > now())) THEN
    RETURN;
  END IF;
  IF (SELECT count(*) FROM public.benefitx_banner_events e WHERE e.visitor = v AND e.created_at > now() - interval '1 minute') >= 60 THEN
    RETURN;
  END IF;
  IF EXISTS (SELECT 1 FROM public.benefitx_banner_events e
              WHERE e.visitor = v AND e.banner_id = p_banner AND e.kind = p_kind
                AND e.created_at > now() - CASE p_kind WHEN 'impression' THEN interval '30 minutes' ELSE interval '1 minute' END) THEN
    RETURN;
  END IF;
  INSERT INTO public.benefitx_banner_events (banner_id, kind, visitor) VALUES (p_banner, p_kind, v);
  IF p_kind = 'impression' THEN
    UPDATE public.benefitx_banners SET impressions = impressions + 1 WHERE id = p_banner;
  ELSE
    UPDATE public.benefitx_banners SET clicks = clicks + 1 WHERE id = p_banner;
  END IF;
  -- Keep the events table small: the totals live on the banner; rows are only needed for the rate limits and 30-day stats.
  IF random() < 0.01 THEN
    DELETE FROM public.benefitx_banner_events WHERE created_at < now() - interval '30 days';
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.benefitx_site_banner_track(text, uuid, text, text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_banner_track(text, uuid, text, text) TO anon;

-- Admin: every banner with totals, last-7-day numbers and a state word.
CREATE OR REPLACE FUNCTION public.benefitx_admin_banners()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (
    SELECT coalesce(jsonb_agg(to_jsonb(b) || jsonb_build_object(
             'state', CASE WHEN NOT b.is_active THEN 'paused'
                           WHEN b.ends_at IS NOT NULL AND b.ends_at <= now() THEN 'ended'
                           WHEN b.starts_at IS NOT NULL AND b.starts_at > now() THEN 'scheduled'
                           ELSE 'live' END,
             'impressions_7d', coalesce(s.imp, 0), 'clicks_7d', coalesce(s.clk, 0),
             'ctr', CASE WHEN b.impressions > 0 THEN round(100.0 * b.clicks / b.impressions, 2) END)
             ORDER BY b.placement, b.priority, b.created_at), '[]'::jsonb)
      FROM public.benefitx_banners b
      LEFT JOIN (SELECT banner_id, count(*) FILTER (WHERE kind = 'impression') AS imp, count(*) FILTER (WHERE kind = 'click') AS clk
                   FROM public.benefitx_banner_events WHERE created_at > now() - interval '7 days' GROUP BY banner_id) s ON s.banner_id = b.id
  );
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_banners() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_banners() TO authenticated;

-- Admin: create (p_id NULL) or edit a banner. Returns its id.
CREATE OR REPLACE FUNCTION public.benefitx_admin_banner_save(
  p_id uuid, p_placement text, p_title text, p_subtitle text, p_image_url text, p_alt_text text,
  p_link_url text, p_cta_label text, p_starts_at timestamptz, p_ends_at timestamptz,
  p_priority integer, p_active boolean, p_audience text, p_employer_slug text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_id uuid;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF coalesce(p_audience, 'all') = 'employer' AND NOT EXISTS (SELECT 1 FROM public.benefitx_employers e WHERE e.slug = btrim(p_employer_slug)) THEN
    RAISE EXCEPTION 'Unknown employer' USING ERRCODE = 'check_violation';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO public.benefitx_banners (placement, title, subtitle, image_url, alt_text, link_url, cta_label, starts_at, ends_at,
                                         priority, is_active, audience, employer_slug, created_by, updated_by)
    VALUES (p_placement, btrim(p_title), nullif(btrim(p_subtitle), ''), nullif(btrim(p_image_url), ''), nullif(btrim(p_alt_text), ''),
            nullif(btrim(p_link_url), ''), nullif(btrim(p_cta_label), ''), p_starts_at, p_ends_at,
            coalesce(p_priority, (SELECT coalesce(max(priority), 0) + 10 FROM public.benefitx_banners WHERE placement = p_placement)),
            coalesce(p_active, true), coalesce(p_audience, 'all'),
            CASE WHEN coalesce(p_audience, 'all') = 'employer' THEN btrim(p_employer_slug) END, auth.uid(), auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE public.benefitx_banners SET placement = p_placement, title = btrim(p_title), subtitle = nullif(btrim(p_subtitle), ''),
           image_url = nullif(btrim(p_image_url), ''), alt_text = nullif(btrim(p_alt_text), ''), link_url = nullif(btrim(p_link_url), ''),
           cta_label = nullif(btrim(p_cta_label), ''), starts_at = p_starts_at, ends_at = p_ends_at,
           priority = coalesce(p_priority, priority), is_active = coalesce(p_active, is_active), audience = coalesce(p_audience, 'all'),
           employer_slug = CASE WHEN coalesce(p_audience, 'all') = 'employer' THEN btrim(p_employer_slug) END, updated_by = auth.uid()
     WHERE id = p_id RETURNING id INTO v_id;
    IF v_id IS NULL THEN RAISE EXCEPTION 'Banner not found' USING ERRCODE = 'no_data_found'; END IF;
  END IF;
  RETURN v_id;
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_banner_save(uuid, text, text, text, text, text, text, text, timestamptz, timestamptz, integer, boolean, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_banner_save(uuid, text, text, text, text, text, text, text, timestamptz, timestamptz, integer, boolean, text, text) TO authenticated;

-- Admin: pause or resume.
CREATE OR REPLACE FUNCTION public.benefitx_admin_banner_set_active(p_id uuid, p_active boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  UPDATE public.benefitx_banners SET is_active = coalesce(p_active, false), updated_by = auth.uid() WHERE id = p_id;
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_banner_set_active(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_banner_set_active(uuid, boolean) TO authenticated;

-- Admin: set the display order of a placement. p_ids lists banners of that placement first to last.
CREATE OR REPLACE FUNCTION public.benefitx_admin_banner_reorder(p_placement text, p_ids uuid[])
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  UPDATE public.benefitx_banners b SET priority = o.n * 10, updated_by = auth.uid()
    FROM unnest(p_ids) WITH ORDINALITY AS o(id, n)
   WHERE b.id = o.id AND b.placement = p_placement AND b.priority IS DISTINCT FROM o.n * 10;
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_banner_reorder(text, uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_banner_reorder(text, uuid[]) TO authenticated;

-- Admin: delete. Returns the removed image address so the dashboard can remove the stored file too.
CREATE OR REPLACE FUNCTION public.benefitx_admin_banner_delete(p_id uuid)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_img text;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  DELETE FROM public.benefitx_banners WHERE id = p_id RETURNING image_url INTO v_img;
  RETURN v_img;
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_banner_delete(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_banner_delete(uuid) TO authenticated;
