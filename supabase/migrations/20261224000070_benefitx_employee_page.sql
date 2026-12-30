-- BenefitX: Employee Offers page redesign and the claimed-code email.
--
-- 1. Banners: new placement 'employee_top' (shown under the hero of /corporate).
-- 2. Top offers: benefitx_site_top_offers(p_key, p_days) gives live listings ranked by unlocks
--    (claims) in the last 7 or 30 days, and the listings that went live in that window.
--    Counts only: no member, email or code ever leaves this function.
-- 3. Claimed-code email: mail log kind 'claim_code'. One email per member per listing, enforced by a
--    unique index. The site reserves a row (benefitx_site_claim_mail_start), sends, then records the
--    result (benefitx_site_claim_mail_done). A failed send can be retried by the next claim request;
--    a sent one never goes out again.
--
-- Keeps every existing mail kind, including 'cashback' (see 20261222000052_benefitx_cashback_emails.sql).

-- 1. Banner placement
ALTER TABLE public.benefitx_banners DROP CONSTRAINT IF EXISTS benefitx_banners_placement_check;
ALTER TABLE public.benefitx_banners ADD CONSTRAINT benefitx_banners_placement_check
  CHECK (placement IN ('home_hero', 'home_strip', 'brands_top', 'deals_top', 'employee_top'));

-- 2. Top offers by unlocks
CREATE INDEX IF NOT EXISTS benefitx_claims_claimed_at_idx ON public.benefitx_claims (claimed_at DESC);

CREATE OR REPLACE FUNCTION public.benefitx_site_top_offers(p_key text, p_days integer)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v_since timestamptz;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  IF p_days IS NULL OR p_days NOT IN (7, 30) THEN
    RETURN jsonb_build_object('ranked', '[]'::jsonb, 'new', '[]'::jsonb);
  END IF;
  v_since := now() - make_interval(days => p_days);
  RETURN jsonb_build_object(
    'ranked', (
      SELECT coalesce(jsonb_agg(jsonb_build_object('id', t.listing_id, 'unlocks', t.n) ORDER BY t.n DESC, t.last DESC), '[]'::jsonb)
        FROM (SELECT c.listing_id, count(*) AS n, max(c.claimed_at) AS last
                FROM public.benefitx_claims c
                JOIN public.benefitx_listings l ON l.id = c.listing_id AND l.status = 'live'
               WHERE c.claimed_at > v_since
               GROUP BY c.listing_id
               ORDER BY n DESC, last DESC
               LIMIT 30) t),
    'new', (
      SELECT coalesce(jsonb_agg(jsonb_build_object('id', l.id, 'live_since', l.went_live_at) ORDER BY l.went_live_at DESC), '[]'::jsonb)
        FROM (SELECT id, went_live_at FROM public.benefitx_listings
               WHERE status = 'live' AND went_live_at > v_since
               ORDER BY went_live_at DESC LIMIT 30) l)
  );
END $$;
REVOKE ALL ON FUNCTION public.benefitx_site_top_offers(text, integer) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_top_offers(text, integer) TO anon;

-- 3. Claimed-code email
ALTER TABLE public.benefitx_mail_log DROP CONSTRAINT IF EXISTS benefitx_mail_log_kind_check;
ALTER TABLE public.benefitx_mail_log ADD CONSTRAINT benefitx_mail_log_kind_check
  CHECK (kind IN ('new_offers', 'expiring', 'digest', 'cashback', 'claim_code'));

-- One claimed-code email per member per listing.
CREATE UNIQUE INDEX IF NOT EXISTS benefitx_mail_log_claim_code_once
  ON public.benefitx_mail_log (member_id, (listing_ids[1])) WHERE kind = 'claim_code';

-- Reserves the email for a claim the signed-in member already holds. Returns the member's verified
-- address only to the server that sends it; the code itself is never stored in the log.
CREATE OR REPLACE FUNCTION public.benefitx_site_claim_mail_start(p_key text, p_session_hash text, p_listing uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_member uuid; v_email text; v_log uuid;
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  v_member := public.benefitx_session_member(p_session_hash);
  IF v_member IS NULL THEN RETURN jsonb_build_object('status', 'signed_out'); END IF;
  IF p_listing IS NULL OR NOT EXISTS (SELECT 1 FROM public.benefitx_claims c WHERE c.listing_id = p_listing AND c.member_id = v_member) THEN
    RETURN jsonb_build_object('status', 'not_claimed');
  END IF;
  SELECT m.email INTO v_email FROM public.benefitx_members m WHERE m.id = v_member;
  IF v_email IS NULL OR v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RETURN jsonb_build_object('status', 'no_email'); END IF;
  INSERT INTO public.benefitx_mail_log AS ml (member_id, kind, listing_ids, status)
  VALUES (v_member, 'claim_code', ARRAY[p_listing], 'queued')
  ON CONFLICT (member_id, (listing_ids[1])) WHERE kind = 'claim_code'
  DO UPDATE SET status = 'queued', error = NULL, created_at = now()
     WHERE ml.status = 'failed' AND ml.created_at < now() - interval '1 minute'
  RETURNING ml.id INTO v_log;
  IF v_log IS NULL THEN RETURN jsonb_build_object('status', 'already'); END IF;
  RETURN jsonb_build_object('status', 'send', 'log_id', v_log, 'email', v_email);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_site_claim_mail_start(text, text, uuid) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_claim_mail_start(text, text, uuid) TO anon;

CREATE OR REPLACE FUNCTION public.benefitx_site_claim_mail_done(p_key text, p_log uuid, p_ok boolean, p_error text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.benefitx_site_key_ok(p_key) THEN
    RAISE EXCEPTION 'Not allowed' USING ERRCODE = 'insufficient_privilege';
  END IF;
  UPDATE public.benefitx_mail_log
     SET status = CASE WHEN p_ok THEN 'sent' ELSE 'failed' END,
         sent_at = CASE WHEN p_ok THEN now() END,
         error = CASE WHEN p_ok THEN NULL ELSE left(coalesce(p_error, 'failed'), 300) END
   WHERE id = p_log AND kind = 'claim_code' AND status = 'queued';
  RETURN jsonb_build_object('status', CASE WHEN FOUND THEN 'ok' ELSE 'not_found' END);
END $$;
REVOKE ALL ON FUNCTION public.benefitx_site_claim_mail_done(text, uuid, boolean, text) FROM PUBLIC, authenticated;
GRANT EXECUTE ON FUNCTION public.benefitx_site_claim_mail_done(text, uuid, boolean, text) TO anon;
