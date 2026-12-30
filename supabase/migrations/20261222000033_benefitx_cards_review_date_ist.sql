-- BenefitX: card-wise offers, fix to 0030.
-- A terms review dated "today" in India was refused between midnight IST and 05:30 IST, because the
-- check compared it with the database's UTC date. Compare with India's date instead.
CREATE OR REPLACE FUNCTION public.benefitx_offer_sources_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  NEW.updated_at := now();
  NEW.host := lower(btrim(NEW.host));
  IF NEW.automated_reading IS DISTINCT FROM (CASE WHEN TG_OP = 'UPDATE' THEN OLD.automated_reading END)
     OR NEW.reviewed_on IS DISTINCT FROM (CASE WHEN TG_OP = 'UPDATE' THEN OLD.reviewed_on END) THEN
    IF NEW.reviewed_on > (now() AT TIME ZONE 'Asia/Kolkata')::date THEN
      RAISE EXCEPTION 'A review cannot be dated in the future' USING ERRCODE = 'check_violation';
    END IF;
    NEW.reviewed_by := CASE WHEN NEW.reviewed_on IS NULL THEN NULL ELSE coalesce(auth.jwt() ->> 'email', auth.uid()::text, NEW.reviewed_by) END;
  ELSIF TG_OP = 'UPDATE' THEN
    NEW.reviewed_by := OLD.reviewed_by;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.benefitx_offer_sources_guard() FROM PUBLIC, anon, authenticated;
