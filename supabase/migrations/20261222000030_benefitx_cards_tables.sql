-- BenefitX: card-wise offers (part 1 of 3: tables)
-- ---------------------------------------------------------------------------
-- Extends the existing bank offers model (benefitx_bank_offers, migration 0017) so an offer can be
-- tied to particular credit or debit cards ("Demo Bank One Platinum Rewards: 10% off at Brand X") or
-- to a card network (Visa, Mastercard, RuPay, Amex) rather than building a parallel system.
--
--   benefitx_cards              one row per card product: issuer bank, network, card name, variant, slug.
--                               Never a card number, BIN or any other account detail (checked below).
--   benefitx_bank_offer_cards   which cards an offer applies to (an offer may name several variants).
--   benefitx_bank_offers        + network (an offer for every card on one network), source_kind (where
--                               the offer came from). source_url, valid_from/valid_until and verified_on
--                               (the last-checked date) already exist.
--   benefitx_offer_sources      per website: has a person read its terms, and may the agent read it?
--                               The agent opens a page only when its site is marked "allowed" here AND
--                               the site's robots.txt allows it (checked by the agent at run time).
--   benefitx_bank_agent_state / _checks   the agent's latest result and full history per offer.
--
-- Every table has RLS on and no grants: the dashboard, the site and the agent reach them only through
-- SECURITY DEFINER functions (migrations 0031 and 0032), which check is_admin() or a hashed key.
-- Changes by people are written to admin_audit_log by triggers; the agent's takedowns are logged too.
-- Additive only: nothing existing is dropped or narrowed.
-- ---------------------------------------------------------------------------

-- ---------------------------------------------------------------- cards
CREATE TABLE IF NOT EXISTS public.benefitx_cards (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  slug         text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' AND length(slug) BETWEEN 3 AND 100),
  issuer       text NOT NULL CHECK (length(btrim(issuer)) BETWEEN 2 AND 60),
  network      text NOT NULL CHECK (network IN ('visa','mastercard','rupay','amex','diners','discover','other')),
  kind         text NOT NULL DEFAULT 'credit' CHECK (kind IN ('credit','debit','prepaid')),
  card_name    text NOT NULL CHECK (length(btrim(card_name)) BETWEEN 2 AND 80),
  variant      text CHECK (variant IS NULL OR length(btrim(variant)) BETWEEN 1 AND 60),
  official_url text CHECK (official_url IS NULL OR (official_url ~ '^https://[^\s/]+\.[^\s]+$' AND length(official_url) <= 500)),
  is_live      boolean NOT NULL DEFAULT false,
  created_by   uuid DEFAULT auth.uid(),
  created_at   timestamptz NOT NULL DEFAULT now(),
  updated_at   timestamptz NOT NULL DEFAULT now(),
  -- A card product name never needs 12 or more digits; this keeps card numbers out by construction.
  CHECK (length(regexp_replace(card_name || coalesce(variant, ''), '[^0-9]', '', 'g')) < 12)
);
CREATE INDEX IF NOT EXISTS benefitx_cards_issuer_idx ON public.benefitx_cards (lower(issuer));

-- ---------------------------------------------------------------- bank offers: network and source
ALTER TABLE public.benefitx_bank_offers ADD COLUMN IF NOT EXISTS network text;
ALTER TABLE public.benefitx_bank_offers ADD COLUMN IF NOT EXISTS source_kind text NOT NULL DEFAULT 'admin';
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'benefitx_bank_offers_network_check') THEN
    ALTER TABLE public.benefitx_bank_offers ADD CONSTRAINT benefitx_bank_offers_network_check
      CHECK (network IS NULL OR network IN ('visa','mastercard','rupay','amex','diners','discover','other'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'benefitx_bank_offers_source_kind_check') THEN
    ALTER TABLE public.benefitx_bank_offers ADD CONSTRAINT benefitx_bank_offers_source_kind_check
      CHECK (source_kind IN ('bank_page','network_page','brand_page','brand_submitted','partner_feed','csv_import','admin'));
  END IF;
END $$;

-- ---------------------------------------------------------------- offer <-> card
CREATE TABLE IF NOT EXISTS public.benefitx_bank_offer_cards (
  offer_id uuid NOT NULL REFERENCES public.benefitx_bank_offers(id) ON DELETE CASCADE,
  card_id  uuid NOT NULL REFERENCES public.benefitx_cards(id) ON DELETE CASCADE,
  PRIMARY KEY (offer_id, card_id)
);
CREATE INDEX IF NOT EXISTS benefitx_bank_offer_cards_card_idx ON public.benefitx_bank_offer_cards (card_id);

-- ---------------------------------------------------------------- websites the agent may read
CREATE TABLE IF NOT EXISTS public.benefitx_offer_sources (
  host              text PRIMARY KEY CHECK (host ~ '^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$' AND length(host) <= 200),
  name              text CHECK (name IS NULL OR length(name) <= 80),
  terms_url         text CHECK (terms_url IS NULL OR (terms_url ~ '^https://[^\s/]+\.[^\s]+$' AND length(terms_url) <= 500)),
  automated_reading text NOT NULL DEFAULT 'unreviewed' CHECK (automated_reading IN ('allowed','not_allowed','unreviewed')),
  note              text CHECK (note IS NULL OR length(note) <= 1000),
  reviewed_on       date,
  reviewed_by       text,
  updated_at        timestamptz NOT NULL DEFAULT now(),
  -- "allowed" is a person's decision after reading the site's terms: it needs a date and the terms page.
  CHECK (automated_reading <> 'allowed' OR (reviewed_on IS NOT NULL AND terms_url IS NOT NULL))
);

-- ---------------------------------------------------------------- agent results
CREATE TABLE IF NOT EXISTS public.benefitx_bank_agent_state (
  offer_id   uuid PRIMARY KEY REFERENCES public.benefitx_bank_offers(id) ON DELETE CASCADE,
  outcome    text CHECK (outcome IN ('confirmed','needs_review','taken_down','expired','not_allowed','unreadable','partial','reviewed')),
  note       text CHECK (note IS NULL OR length(note) <= 600),
  proposal   jsonb,
  checked_at timestamptz,
  picked_at  timestamptz
);
CREATE TABLE IF NOT EXISTS public.benefitx_bank_agent_checks (
  id       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  offer_id uuid NOT NULL REFERENCES public.benefitx_bank_offers(id) ON DELETE CASCADE,
  ran_at   timestamptz NOT NULL DEFAULT now(),
  outcome  text NOT NULL,
  note     text,
  changes  jsonb,
  findings jsonb,
  model    text
);
CREATE INDEX IF NOT EXISTS benefitx_bank_agent_checks_offer_idx ON public.benefitx_bank_agent_checks (offer_id, ran_at DESC);

-- ---------------------------------------------------------------- lock down
ALTER TABLE public.benefitx_cards             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_bank_offer_cards  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_offer_sources     ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_bank_agent_state  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.benefitx_bank_agent_checks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.benefitx_cards, public.benefitx_bank_offer_cards, public.benefitx_offer_sources,
              public.benefitx_bank_agent_state, public.benefitx_bank_agent_checks FROM PUBLIC, anon, authenticated;
REVOKE ALL ON SEQUENCE public.benefitx_bank_agent_checks_id_seq FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------- guards
CREATE OR REPLACE FUNCTION public.benefitx_cards_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  NEW.updated_at := now();
  NEW.issuer := btrim(NEW.issuer); NEW.card_name := btrim(NEW.card_name); NEW.variant := nullif(btrim(NEW.variant), '');
  IF TG_OP = 'UPDATE' THEN NEW.created_by := OLD.created_by; NEW.created_at := OLD.created_at; END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS benefitx_cards_guard ON public.benefitx_cards;
CREATE TRIGGER benefitx_cards_guard BEFORE INSERT OR UPDATE ON public.benefitx_cards FOR EACH ROW EXECUTE FUNCTION public.benefitx_cards_guard();

CREATE OR REPLACE FUNCTION public.benefitx_offer_sources_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  NEW.updated_at := now();
  NEW.host := lower(btrim(NEW.host));
  IF NEW.automated_reading IS DISTINCT FROM (CASE WHEN TG_OP = 'UPDATE' THEN OLD.automated_reading END)
     OR NEW.reviewed_on IS DISTINCT FROM (CASE WHEN TG_OP = 'UPDATE' THEN OLD.reviewed_on END) THEN
    IF NEW.reviewed_on > current_date THEN
      RAISE EXCEPTION 'A review cannot be dated in the future' USING ERRCODE = 'check_violation';
    END IF;
    NEW.reviewed_by := CASE WHEN NEW.reviewed_on IS NULL THEN NULL ELSE coalesce(auth.jwt() ->> 'email', auth.uid()::text, NEW.reviewed_by) END;
  ELSIF TG_OP = 'UPDATE' THEN
    NEW.reviewed_by := OLD.reviewed_by;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS benefitx_offer_sources_guard ON public.benefitx_offer_sources;
CREATE TRIGGER benefitx_offer_sources_guard BEFORE INSERT OR UPDATE ON public.benefitx_offer_sources FOR EACH ROW EXECUTE FUNCTION public.benefitx_offer_sources_guard();

-- Every change by a person goes in the audit log (the agent writes its own entries, see 0032).
CREATE OR REPLACE FUNCTION public.benefitx_cards_audit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_row jsonb := to_jsonb(CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END);
  v_entity text := CASE TG_TABLE_NAME WHEN 'benefitx_cards' THEN 'card' WHEN 'benefitx_offer_sources' THEN 'offer_source' ELSE 'bank_offer_card' END;
  v_id uuid := CASE TG_TABLE_NAME WHEN 'benefitx_cards' THEN (v_row ->> 'id')::uuid WHEN 'benefitx_bank_offer_cards' THEN (v_row ->> 'offer_id')::uuid END;
BEGIN
  IF auth.uid() IS NOT NULL THEN
    PERFORM public.benefitx_admin_log('benefitx.' || v_entity || '.' || lower(TG_OP), TG_TABLE_NAME, v_id,
            jsonb_strip_nulls(jsonb_build_object('slug', v_row ->> 'slug', 'issuer', v_row ->> 'issuer', 'card_name', v_row ->> 'card_name',
                                                 'is_live', v_row ->> 'is_live', 'card_id', v_row ->> 'card_id', 'host', v_row ->> 'host',
                                                 'automated_reading', v_row ->> 'automated_reading')));
  END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.benefitx_cards_audit() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_cards_guard() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.benefitx_offer_sources_guard() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS benefitx_cards_audit ON public.benefitx_cards;
CREATE TRIGGER benefitx_cards_audit AFTER INSERT OR UPDATE OR DELETE ON public.benefitx_cards FOR EACH ROW EXECUTE FUNCTION public.benefitx_cards_audit();
DROP TRIGGER IF EXISTS benefitx_bank_offer_cards_audit ON public.benefitx_bank_offer_cards;
CREATE TRIGGER benefitx_bank_offer_cards_audit AFTER INSERT OR DELETE ON public.benefitx_bank_offer_cards FOR EACH ROW EXECUTE FUNCTION public.benefitx_cards_audit();
DROP TRIGGER IF EXISTS benefitx_offer_sources_audit ON public.benefitx_offer_sources;
CREATE TRIGGER benefitx_offer_sources_audit AFTER INSERT OR UPDATE OR DELETE ON public.benefitx_offer_sources FOR EACH ROW EXECUTE FUNCTION public.benefitx_cards_audit();
