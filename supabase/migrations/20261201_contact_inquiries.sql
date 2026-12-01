-- ═══════════════════════════════════════════════════════════════════
-- WAFRA — Contact page inquiries (including Charity inquiries)
-- Safe to re-run. Public may INSERT only; only admins may read/manage.
-- ═══════════════════════════════════════════════════════════════════

CREATE TABLE IF NOT EXISTS public.contact_inquiries (
  id bigserial PRIMARY KEY,
  inquiry_type text NOT NULL CHECK (inquiry_type IN ('individual', 'food_business', 'corporate_partner', 'charity')),
  full_name text NOT NULL CHECK (char_length(trim(full_name)) >= 1 AND char_length(full_name) <= 150),
  email text NOT NULL CHECK (char_length(trim(email)) >= 3 AND char_length(email) <= 254),
  phone text CHECK (phone IS NULL OR char_length(phone) <= 40),
  subject text NOT NULL CHECK (char_length(trim(subject)) >= 1 AND char_length(subject) <= 200),
  message text NOT NULL CHECK (char_length(trim(message)) >= 1 AND char_length(message) <= 4000),
  status text NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'in_progress', 'resolved')),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS contact_inquiries_status_created_idx
  ON public.contact_inquiries (status, created_at DESC);

CREATE OR REPLACE FUNCTION public.wafra_guard_contact_inquiry()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_caller text := current_user::text;
  v_jwt_role text := COALESCE(current_setting('request.jwt.claim.role', true), '');
  v_privileged boolean := (v_caller IN ('postgres', 'service_role') OR v_jwt_role = 'service_role');
BEGIN
  IF NOT COALESCE(v_privileged, false) AND v_caller = 'authenticated' THEN
    v_privileged := COALESCE(public.is_admin(), false);
  END IF;
  IF TG_OP = 'INSERT' THEN
    IF NOT COALESCE(v_privileged, false) THEN
      NEW.status := 'new';
      NEW.created_at := now();
    END IF;
    RETURN NEW;
  END IF;

  IF NOT COALESCE(v_privileged, false) THEN
    RAISE EXCEPTION 'Only admins can update contact inquiries' USING ERRCODE = '42501';
  END IF;

  IF NEW.id IS DISTINCT FROM OLD.id
     OR NEW.inquiry_type IS DISTINCT FROM OLD.inquiry_type
     OR NEW.full_name IS DISTINCT FROM OLD.full_name
     OR NEW.email IS DISTINCT FROM OLD.email
     OR NEW.phone IS DISTINCT FROM OLD.phone
     OR NEW.subject IS DISTINCT FROM OLD.subject
     OR NEW.message IS DISTINCT FROM OLD.message
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'Only inquiry status can be changed' USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS wafra_guard_contact_inquiry ON public.contact_inquiries;
CREATE TRIGGER wafra_guard_contact_inquiry
  BEFORE INSERT OR UPDATE ON public.contact_inquiries
  FOR EACH ROW EXECUTE FUNCTION public.wafra_guard_contact_inquiry();

ALTER TABLE public.contact_inquiries ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS wafra_contact_inquiries_insert ON public.contact_inquiries;
CREATE POLICY wafra_contact_inquiries_insert
  ON public.contact_inquiries FOR INSERT TO anon, authenticated
  WITH CHECK (true);

DROP POLICY IF EXISTS wafra_contact_inquiries_admin_select ON public.contact_inquiries;
CREATE POLICY wafra_contact_inquiries_admin_select
  ON public.contact_inquiries FOR SELECT TO authenticated
  USING (public.is_admin());

DROP POLICY IF EXISTS wafra_contact_inquiries_admin_update ON public.contact_inquiries;
CREATE POLICY wafra_contact_inquiries_admin_update
  ON public.contact_inquiries FOR UPDATE TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

REVOKE ALL ON public.contact_inquiries FROM PUBLIC, anon, authenticated;
GRANT INSERT ON public.contact_inquiries TO anon, authenticated;
GRANT SELECT, UPDATE ON public.contact_inquiries TO authenticated;
GRANT USAGE, SELECT ON SEQUENCE public.contact_inquiries_id_seq TO anon, authenticated;
