-- BenefitX brand profiles: logo, one-line tagline, short "about" and website for each brand on the site.
-- Brands on BenefitX come from four places (offers, gift card comparison, gift store, bank offers) and are
-- matched by name. A profile is keyed by that same slug. Where no profile is set, the RewardHub brand
-- record (brands.logo_url / website_url / description) of the same name is used.
--
-- Logos are only accepted from public storage ("media", where the dashboard uploads to benefitx/brand-logos/, or "client-assets") or from
-- images shipped with the BenefitX site (/brand-logos/...), so visitors never load images from other hosts.

CREATE TABLE IF NOT EXISTS public.benefitx_brand_profiles (
  slug        text PRIMARY KEY CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND length(slug) <= 80),
  name        text NOT NULL CHECK (length(btrim(name)) BETWEEN 2 AND 80),
  logo_url    text CHECK (logo_url IS NULL OR logo_url ~ '^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/(media|client-assets)/[A-Za-z0-9._/-]{1,200}$'
                                         OR logo_url ~ '^/brand-logos/[a-z0-9-]{1,80}\.(svg|png|webp|jpg)$'),
  website_url text CHECK (website_url IS NULL OR (website_url ~ '^https://[a-z0-9.-]+\.[a-z]{2,}(/[^\s"''<>]*)?$' AND length(website_url) <= 300)),
  tagline     text CHECK (tagline IS NULL OR length(tagline) <= 120),
  about       text CHECK (about IS NULL OR length(about) <= 800),
  is_active   boolean NOT NULL DEFAULT true,
  updated_by  uuid,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.benefitx_brand_profiles ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS benefitx_brand_profiles_admin_read ON public.benefitx_brand_profiles;
CREATE POLICY benefitx_brand_profiles_admin_read ON public.benefitx_brand_profiles FOR SELECT TO authenticated USING (public.is_admin());
REVOKE ALL ON public.benefitx_brand_profiles FROM anon;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.benefitx_brand_profiles FROM authenticated;  -- writes only via benefitx_admin_brand_profile_save

CREATE OR REPLACE FUNCTION public.benefitx_brand_profiles_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r jsonb := to_jsonb(CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END);
BEGIN
  IF TG_OP <> 'DELETE' THEN NEW.updated_at := now(); END IF;
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), CASE WHEN auth.uid() IS NULL THEN 'system' WHEN public.is_admin() THEN 'admin' ELSE 'user' END,
          'benefitx.brand_profile.' || CASE TG_OP WHEN 'INSERT' THEN 'added' WHEN 'UPDATE' THEN 'edited' ELSE 'removed' END,
          'benefitx_brand_profiles', NULL, jsonb_build_object('slug', r->>'slug', 'name', r->>'name', 'logo', r->>'logo_url', 'website', r->>'website_url', 'active', r->'is_active'));
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS benefitx_brand_profiles_audit ON public.benefitx_brand_profiles;
CREATE TRIGGER benefitx_brand_profiles_audit BEFORE INSERT OR UPDATE OR DELETE ON public.benefitx_brand_profiles
  FOR EACH ROW EXECUTE FUNCTION public.benefitx_brand_profiles_audit();

-- "Myntra e-Gift Card" -> "Myntra" (gift card names), then the site's slug rule.
CREATE OR REPLACE FUNCTION public.benefitx_card_brand_slug(p text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = public AS $$
  SELECT public.benefitx_slug(regexp_replace(coalesce(p, ''), '\s*[-–]?\s*(e-?)?gift\s*(card|voucher)s?\s*$', '', 'i'));
$$;

-- Every brand the site can show, with where it appears. Internal helper.
CREATE OR REPLACE FUNCTION public.benefitx_known_brands()
RETURNS TABLE (slug text, name text, offers int, gift_cards int, store int, bank int)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH src AS (
    SELECT public.benefitx_slug(b.name) AS slug, b.name, 'offer' AS kind
      FROM public.benefitx_listings l JOIN public.rewards r ON r.id = l.offer_id JOIN public.brands b ON b.id = r.brand_id
     WHERE l.status = 'live'
    UNION ALL SELECT public.benefitx_card_brand_slug(g.name), regexp_replace(g.name, '\s*[-–]?\s*(e-?)?gift\s*(card|voucher)s?\s*$', '', 'i'), 'gift'
      FROM public.benefitx_gc_brands g WHERE g.is_active
    UNION ALL SELECT public.benefitx_slug(p.brand), p.brand, 'store' FROM public.benefitx_gs_products p WHERE p.is_active
    UNION ALL SELECT public.benefitx_slug(o.brand_name), o.brand_name, 'bank' FROM public.benefitx_bank_offers o WHERE o.status = 'live'
  )
  SELECT slug, min(name), count(*) FILTER (WHERE kind = 'offer')::int, count(*) FILTER (WHERE kind = 'gift')::int,
         count(*) FILTER (WHERE kind = 'store')::int, count(*) FILTER (WHERE kind = 'bank')::int
    FROM src WHERE slug <> '' GROUP BY slug;
$$;
REVOKE ALL ON FUNCTION public.benefitx_known_brands() FROM PUBLIC, anon, authenticated;

-- The RewardHub brand record of the same name, for fallback logo/website/description.
CREATE OR REPLACE FUNCTION public.benefitx_brand_fallback()
RETURNS TABLE (slug text, logo_url text, website_url text, about text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT DISTINCT ON (public.benefitx_slug(b.name)) public.benefitx_slug(b.name),
         CASE WHEN b.logo_url ~ '^https://[a-z0-9]+\.supabase\.co/storage/v1/object/public/' THEN b.logo_url END,
         CASE WHEN b.website_url ~ '^https://[a-z0-9.-]+\.[a-z]{2,}(/[^\s"''<>]*)?$' THEN b.website_url END,
         left(nullif(btrim(coalesce(b.tagline, b.description)), ''), 800)
    FROM public.brands b
   WHERE coalesce(b.status::text, '') NOT IN ('rejected', 'suspended')
   ORDER BY public.benefitx_slug(b.name), b.updated_at DESC NULLS LAST;
$$;
REVOKE ALL ON FUNCTION public.benefitx_brand_fallback() FROM PUBLIC, anon, authenticated;

-- Site: profiles of brands the site can show. Fields the site shows publicly only.
CREATE OR REPLACE FUNCTION public.benefitx_site_brand_profiles(p_key text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'slug', k.slug,
             'logo_url', CASE WHEN p.is_active IS DISTINCT FROM false THEN coalesce(p.logo_url, f.logo_url) END,
             'website_url', CASE WHEN p.is_active IS DISTINCT FROM false THEN coalesce(p.website_url, f.website_url) END,
             'tagline', CASE WHEN p.is_active IS DISTINCT FROM false THEN p.tagline END,
             'about', CASE WHEN p.is_active IS DISTINCT FROM false THEN coalesce(p.about, f.about) END) ORDER BY k.slug), '[]'::jsonb)
      FROM public.benefitx_known_brands() k
      LEFT JOIN public.benefitx_brand_profiles p ON p.slug = k.slug
      LEFT JOIN public.benefitx_brand_fallback() f ON f.slug = k.slug
     WHERE (p.slug IS NOT NULL AND p.is_active) OR f.logo_url IS NOT NULL OR f.website_url IS NOT NULL OR f.about IS NOT NULL
  );
END $$;
REVOKE ALL ON FUNCTION public.benefitx_site_brand_profiles(text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_brand_profiles(text) TO anon;

-- Admin: every brand the site can show, with its profile (if any) and what RewardHub already has.
CREATE OR REPLACE FUNCTION public.benefitx_admin_brand_profiles()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  RETURN (
    SELECT coalesce(jsonb_agg(jsonb_build_object(
             'slug', coalesce(k.slug, p.slug), 'name', coalesce(p.name, k.name),
             'offers', coalesce(k.offers, 0), 'gift_cards', coalesce(k.gift_cards, 0), 'store', coalesce(k.store, 0), 'bank', coalesce(k.bank, 0),
             'on_site', k.slug IS NOT NULL,
             'profile', CASE WHEN p.slug IS NULL THEN NULL ELSE jsonb_build_object('logo_url', p.logo_url, 'website_url', p.website_url,
                          'tagline', p.tagline, 'about', p.about, 'is_active', p.is_active, 'updated_at', p.updated_at) END,
             'fallback', CASE WHEN f.slug IS NULL THEN NULL ELSE jsonb_build_object('logo_url', f.logo_url, 'website_url', f.website_url, 'about', f.about) END
           ) ORDER BY lower(coalesce(p.name, k.name))), '[]'::jsonb)
      FROM public.benefitx_known_brands() k
      FULL JOIN public.benefitx_brand_profiles p ON p.slug = k.slug
      LEFT JOIN public.benefitx_brand_fallback() f ON f.slug = coalesce(k.slug, p.slug)
  );
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_brand_profiles() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_brand_profiles() TO authenticated;

CREATE OR REPLACE FUNCTION public.benefitx_admin_brand_profile_save(
  p_slug text, p_name text, p_logo_url text, p_website_url text, p_tagline text, p_about text, p_active boolean DEFAULT true)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  INSERT INTO public.benefitx_brand_profiles AS t (slug, name, logo_url, website_url, tagline, about, is_active, updated_by)
  VALUES (btrim(p_slug), btrim(p_name), nullif(btrim(p_logo_url), ''), nullif(btrim(p_website_url), ''),
          nullif(btrim(p_tagline), ''), nullif(btrim(p_about), ''), coalesce(p_active, true), auth.uid())
  ON CONFLICT (slug) DO UPDATE SET name = EXCLUDED.name, logo_url = EXCLUDED.logo_url, website_url = EXCLUDED.website_url,
    tagline = EXCLUDED.tagline, about = EXCLUDED.about, is_active = EXCLUDED.is_active, updated_by = EXCLUDED.updated_by;
  RETURN jsonb_build_object('status', 'ok');
END $$;
REVOKE ALL ON FUNCTION public.benefitx_admin_brand_profile_save(text, text, text, text, text, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_brand_profile_save(text, text, text, text, text, text, boolean) TO authenticated;
