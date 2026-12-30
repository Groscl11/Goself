-- BenefitX search log
-- ---------------------------------------------------------------------------
-- Records what people (and AI assistants) ask BenefitX for, so the team can see
-- demand, the searches that find nothing, and which searches lead to an unlock.
--
-- Privacy: a search is free text, so before it is stored email addresses and
-- long numbers are removed and it is cut to 160 characters. The visitor value is
-- the same anonymous daily key the page counter uses; it cannot be turned back
-- into a person or an IP address. Rows are deleted after 400 days.
-- ---------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.benefitx_queries (
  id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  created_at    timestamptz NOT NULL DEFAULT now(),
  source        text NOT NULL CHECK (source IN ('site', 'mcp', 'api')),
  query         text NOT NULL CHECK (length(query) <= 160),
  norm          text NOT NULL CHECK (length(norm) <= 160),
  results       integer NOT NULL DEFAULT 0 CHECK (results >= 0),
  employer_slug text,
  category      text,
  brand_slug    text,
  visitor       text,
  client        text
);
CREATE INDEX IF NOT EXISTS idx_benefitx_queries_created ON public.benefitx_queries (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_benefitx_queries_visitor ON public.benefitx_queries (visitor, created_at DESC);

ALTER TABLE public.benefitx_queries ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_queries FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.benefitx_queries TO authenticated;
DROP POLICY IF EXISTS benefitx_queries_admin_read ON public.benefitx_queries;
CREATE POLICY benefitx_queries_admin_read ON public.benefitx_queries
  FOR SELECT TO authenticated USING (public.is_admin());

CREATE OR REPLACE FUNCTION public.benefitx_site_search_log(
  p_key text, p_query text, p_source text DEFAULT 'site', p_results integer DEFAULT 0,
  p_employer text DEFAULT NULL, p_category text DEFAULT NULL, p_brand text DEFAULT NULL,
  p_visitor text DEFAULT NULL, p_client text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  q text;
  n text;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_source IS NULL OR p_source NOT IN ('site', 'mcp', 'api') OR p_visitor IS NULL THEN RETURN; END IF;

  -- Remove anything that could identify a person, then tidy.
  q := regexp_replace(coalesce(p_query, ''), '[^\s@]+@[^\s@]+', ' ', 'g');
  q := regexp_replace(q, '\d[\d\s\-]{5,}\d', ' ', 'g');
  q := left(btrim(regexp_replace(q, '[\s[:cntrl:]]+', ' ', 'g')), 160);
  n := btrim(regexp_replace(regexp_replace(lower(q), '[^a-z0-9₹% ]+', ' ', 'g'), '\s+', ' ', 'g'));
  IF length(n) < 2 THEN RETURN; END IF;

  -- One visitor cannot flood the log, and neither can everyone together.
  IF (SELECT count(*) FROM public.benefitx_queries WHERE visitor = left(p_visitor, 40) AND created_at > now() - interval '10 minutes') >= 30 THEN RETURN; END IF;
  IF (SELECT count(*) FROM public.benefitx_queries WHERE created_at > now() - interval '1 day') >= 20000 THEN RETURN; END IF;

  INSERT INTO public.benefitx_queries (source, query, norm, results, employer_slug, category, brand_slug, visitor, client)
  VALUES (p_source, q, n, greatest(0, least(coalesce(p_results, 0), 1000)),
          left(p_employer, 60), left(p_category, 30), left(p_brand, 60), left(p_visitor, 40), left(p_client, 40));

  IF random() < 0.01 THEN
    DELETE FROM public.benefitx_queries WHERE created_at < now() - interval '400 days';
  END IF;
END;
$$;

-- What the admin's Searches screen shows. Admins only.
CREATE OR REPLACE FUNCTION public.benefitx_admin_search_report(p_days integer DEFAULT 30)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  since timestamptz := now() - make_interval(days => greatest(1, least(coalesce(p_days, 30), 365)));
  result jsonb;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;

  WITH q AS (
    SELECT * FROM public.benefitx_queries WHERE created_at >= since
  ), led AS (
    -- A search "led to an unlock" when the same anonymous visitor pressed Unlock within a day of it.
    SELECT DISTINCT q.id
    FROM q JOIN public.benefitx_events e
      ON e.visitor = q.visitor AND e.type = 'unlock_click'
     AND e.created_at >= q.created_at AND e.created_at < q.created_at + interval '1 day'
  ), grouped AS (
    SELECT q.norm,
           (array_agg(q.query ORDER BY q.created_at DESC))[1] AS sample,
           count(*) AS searches,
           count(DISTINCT q.visitor) AS visitors,
           round(avg(q.results), 1) AS avg_results,
           count(*) FILTER (WHERE q.results = 0) AS zero,
           count(*) FILTER (WHERE q.source = 'mcp') AS from_ai,
           count(l.id) AS led_to_unlock,
           max(q.created_at) AS last_at
    FROM q LEFT JOIN led l ON l.id = q.id
    GROUP BY q.norm
  )
  SELECT jsonb_build_object(
    'totals', (SELECT jsonb_build_object(
        'searches', count(*), 'visitors', count(DISTINCT visitor),
        'zero_results', count(*) FILTER (WHERE results = 0),
        'from_site', count(*) FILTER (WHERE source = 'site'),
        'from_ai', count(*) FILTER (WHERE source = 'mcp'),
        'from_api', count(*) FILTER (WHERE source = 'api'),
        'led_to_unlock', (SELECT count(*) FROM led)) FROM q),
    'top', coalesce((SELECT jsonb_agg(to_jsonb(g) ORDER BY g.searches DESC, g.last_at DESC)
                     FROM (SELECT * FROM grouped ORDER BY searches DESC, last_at DESC LIMIT 100) g), '[]'::jsonb),
    'gaps', coalesce((SELECT jsonb_agg(to_jsonb(g) ORDER BY g.zero DESC, g.last_at DESC)
                      FROM (SELECT * FROM grouped WHERE zero > 0 ORDER BY zero DESC, last_at DESC LIMIT 50) g), '[]'::jsonb)
  ) INTO result;
  RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.benefitx_site_search_log(text, text, text, integer, text, text, text, text, text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_search_log(text, text, text, integer, text, text, text, text, text) TO anon;
REVOKE ALL ON FUNCTION public.benefitx_admin_search_report(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.benefitx_admin_search_report(integer) TO authenticated;
