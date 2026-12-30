-- BenefitX gift card comparison (model 1)
-- ---------------------------------------------------------------------------
-- For each gift card brand, the BenefitX team records what each platform
-- charges for it: the discount, any condition, how fast it is delivered, how
-- long it stays valid, and the day the team last checked. The public site
-- ranks them so a visitor can see the cheapest place to buy and how long
-- delivery takes. BenefitX sells nothing here; the visitor buys on the
-- platform. (The own gifting store, paid with points or money, is a later
-- stage and is not part of this migration.)
--
-- Only admins can read or change these tables. The site reads them through
-- one function gated by the private site key, and counts outbound clicks
-- through another.
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.benefitx_gc_brands (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug        text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND length(slug) <= 60),
  name        text NOT NULL CHECK (length(btrim(name)) BETWEEN 2 AND 80),
  category    text NOT NULL DEFAULT 'shopping' CHECK (category IN ('shopping','travel','food','electronics','health','finance','other')),
  about       text CHECK (about IS NULL OR length(about) <= 300),
  where_used  text CHECK (where_used IS NULL OR length(where_used) <= 200),
  is_active   boolean NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.benefitx_gc_platforms (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug        text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND length(slug) <= 60),
  name        text NOT NULL CHECK (length(btrim(name)) BETWEEN 2 AND 80),
  url         text NOT NULL CHECK (url ~ '^https://[^\s]+$' AND length(url) <= 300),
  note        text CHECK (note IS NULL OR length(note) <= 200),
  is_active   boolean NOT NULL DEFAULT true,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.benefitx_gc_rates (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  brand_id        uuid NOT NULL REFERENCES public.benefitx_gc_brands(id) ON DELETE CASCADE,
  platform_id     uuid NOT NULL REFERENCES public.benefitx_gc_platforms(id) ON DELETE CASCADE,
  discount_pct    numeric(5,2) NOT NULL CHECK (discount_pct >= 0 AND discount_pct <= 90),
  fee_pct         numeric(5,2) NOT NULL DEFAULT 0 CHECK (fee_pct >= 0 AND fee_pct <= 20),
  condition       text CHECK (condition IS NULL OR length(condition) <= 160),
  min_value       integer CHECK (min_value IS NULL OR min_value > 0),
  max_value       integer CHECK (max_value IS NULL OR max_value > 0),
  delivery        text NOT NULL CHECK (delivery IN ('instant','hours','same_day','days_1_2','physical')),
  delivery_note   text CHECK (delivery_note IS NULL OR length(delivery_note) <= 160),
  validity_months integer CHECK (validity_months IS NULL OR validity_months BETWEEN 1 AND 120),
  url             text NOT NULL CHECK (url ~ '^https://[^\s]+$' AND length(url) <= 500),
  checked_on      date NOT NULL DEFAULT current_date CHECK (checked_on <= current_date + 1),
  checked_by      uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  is_active       boolean NOT NULL DEFAULT true,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (brand_id, platform_id),
  CHECK (min_value IS NULL OR max_value IS NULL OR min_value <= max_value)
);
CREATE INDEX IF NOT EXISTS benefitx_gc_rates_brand_idx ON public.benefitx_gc_rates (brand_id);

CREATE TABLE IF NOT EXISTS public.benefitx_gc_clicks (
  id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  rate_id    uuid NOT NULL REFERENCES public.benefitx_gc_rates(id) ON DELETE CASCADE,
  visitor    text CHECK (visitor IS NULL OR length(visitor) <= 64),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS benefitx_gc_clicks_rate_idx ON public.benefitx_gc_clicks (rate_id, created_at);
CREATE INDEX IF NOT EXISTS benefitx_gc_clicks_visitor_idx ON public.benefitx_gc_clicks (visitor, created_at);

ALTER TABLE public.benefitx_gc_brands    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_gc_platforms ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_gc_rates     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_gc_clicks    ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.benefitx_gc_brands, public.benefitx_gc_platforms, public.benefitx_gc_rates, public.benefitx_gc_clicks FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.benefitx_gc_brands, public.benefitx_gc_platforms, public.benefitx_gc_rates TO authenticated;

DROP POLICY IF EXISTS "Admins manage gift card brands" ON public.benefitx_gc_brands;
CREATE POLICY "Admins manage gift card brands" ON public.benefitx_gc_brands
  FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
DROP POLICY IF EXISTS "Admins manage gift card platforms" ON public.benefitx_gc_platforms;
CREATE POLICY "Admins manage gift card platforms" ON public.benefitx_gc_platforms
  FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());
DROP POLICY IF EXISTS "Admins manage gift card rates" ON public.benefitx_gc_rates;
CREATE POLICY "Admins manage gift card rates" ON public.benefitx_gc_rates
  FOR ALL TO authenticated USING (public.is_admin()) WITH CHECK (public.is_admin());

-- Keeps updated_at current, stamps who checked a rate, and writes the audit log.
CREATE OR REPLACE FUNCTION public.benefitx_gc_touch()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  NEW.updated_at := now();
  -- Nested on purpose: only the rates table has checked_on, and PL/pgSQL evaluates a whole condition at once.
  IF TG_TABLE_NAME = 'benefitx_gc_rates' THEN
    IF TG_OP = 'INSERT' THEN
      NEW.checked_by := auth.uid();
    ELSIF NEW.checked_on IS DISTINCT FROM OLD.checked_on THEN
      NEW.checked_by := auth.uid();
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.benefitx_gc_audit()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  what text := CASE TG_TABLE_NAME WHEN 'benefitx_gc_brands' THEN 'brand' WHEN 'benefitx_gc_platforms' THEN 'platform' ELSE 'rate' END;
  r    jsonb := to_jsonb(CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END);
BEGIN
  INSERT INTO public.admin_audit_log (actor_user_id, actor_role, action, target_entity, target_id, metadata)
  VALUES (auth.uid(), CASE WHEN auth.uid() IS NULL THEN 'system' WHEN public.is_admin() THEN 'admin' ELSE 'user' END,
          'benefitx.giftcard.' || what || '.' || CASE TG_OP WHEN 'INSERT' THEN 'added' WHEN 'UPDATE' THEN 'edited' ELSE 'removed' END,
          TG_TABLE_NAME, (r->>'id')::uuid,
          r - 'created_at' - 'updated_at' - 'about' - 'where_used' - 'note');
  RETURN NULL;
END;
$$;

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['benefitx_gc_brands', 'benefitx_gc_platforms', 'benefitx_gc_rates'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS %I ON public.%I', t || '_touch', t);
    EXECUTE format('CREATE TRIGGER %I BEFORE INSERT OR UPDATE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.benefitx_gc_touch()', t || '_touch', t);
    EXECUTE format('DROP TRIGGER IF EXISTS %I ON public.%I', t || '_audit', t);
    EXECUTE format('CREATE TRIGGER %I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.benefitx_gc_audit()', t || '_audit', t);
  END LOOP;
END $$;

-- The site's feed: active brands, each with its active rates on active platforms.
-- A rate checked more than 30 days ago is still listed but marked stale, and the site does not rank it as cheapest.
CREATE OR REPLACE FUNCTION public.benefitx_site_gift_cards(p_key text)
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
    SELECT coalesce(jsonb_agg(x.j ORDER BY x.name), '[]'::jsonb) FROM (
      SELECT b.name, jsonb_build_object(
        'slug', b.slug, 'name', b.name, 'category', b.category, 'about', b.about, 'where_used', b.where_used,
        'rates', (SELECT jsonb_agg(jsonb_build_object(
                    'id', r.id, 'platform', p.name, 'platform_slug', p.slug,
                    'discount_pct', r.discount_pct, 'fee_pct', r.fee_pct, 'condition', r.condition,
                    'min_value', r.min_value, 'max_value', r.max_value,
                    'delivery', r.delivery, 'delivery_note', r.delivery_note, 'validity_months', r.validity_months,
                    'checked_on', r.checked_on, 'stale', r.checked_on < current_date - 30)
                    ORDER BY (r.checked_on < current_date - 30), (r.discount_pct - r.fee_pct) DESC, p.name)
                  FROM public.benefitx_gc_rates r JOIN public.benefitx_gc_platforms p ON p.id = r.platform_id
                  WHERE r.brand_id = b.id AND r.is_active AND p.is_active)) AS j
      FROM public.benefitx_gc_brands b
      WHERE b.is_active AND EXISTS (
        SELECT 1 FROM public.benefitx_gc_rates r JOIN public.benefitx_gc_platforms p ON p.id = r.platform_id
        WHERE r.brand_id = b.id AND r.is_active AND p.is_active)
    ) x);
END;
$$;

-- Outbound click: returns the platform address for one rate and counts the click.
-- The address always comes from this table, never from the visitor, so it cannot be used to redirect anywhere else.
CREATE OR REPLACE FUNCTION public.benefitx_site_gc_go(p_key text, p_rate uuid, p_visitor text DEFAULT NULL, p_count boolean DEFAULT true)
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_url text;
  v_visitor text := nullif(left(coalesce(p_visitor, ''), 64), '');
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  SELECT r.url INTO v_url
  FROM public.benefitx_gc_rates r
  JOIN public.benefitx_gc_platforms p ON p.id = r.platform_id
  JOIN public.benefitx_gc_brands b ON b.id = r.brand_id
  WHERE r.id = p_rate AND r.is_active AND p.is_active AND b.is_active;
  IF v_url IS NULL THEN RETURN NULL; END IF;
  -- Count it unless this visitor has already made 30 clicks in the last hour.
  IF p_count AND (v_visitor IS NULL OR (SELECT count(*) FROM public.benefitx_gc_clicks c
                                         WHERE c.visitor = v_visitor AND c.created_at > now() - interval '1 hour') < 30) THEN
    INSERT INTO public.benefitx_gc_clicks (rate_id, visitor) VALUES (p_rate, v_visitor);
  END IF;
  RETURN v_url;
END;
$$;

-- Admin: click totals per rate, for the Gift cards screen.
CREATE OR REPLACE FUNCTION public.benefitx_admin_gc_clicks()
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
  RETURN (SELECT coalesce(jsonb_object_agg(x.rate_id, jsonb_build_object('total', x.total, 'd30', x.d30)), '{}'::jsonb)
          FROM (SELECT rate_id, count(*) AS total, count(*) FILTER (WHERE created_at > now() - interval '30 days') AS d30
                FROM public.benefitx_gc_clicks GROUP BY rate_id) x);
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_gc_touch() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_gc_audit() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_gift_cards(text) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_site_gc_go(text, uuid, text, boolean) FROM PUBLIC, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_admin_gc_clicks() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_gift_cards(text) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_site_gc_go(text, uuid, text, boolean) TO anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_gc_clicks() TO authenticated;
NOTIFY pgrst, 'reload schema';
