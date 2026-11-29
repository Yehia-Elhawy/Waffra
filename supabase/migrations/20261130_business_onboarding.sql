-- ═══════════════════════════════════════════════════════════════════
-- WAFRA — Business onboarding, approval gate and document review
-- Safe to re-run. No service-role key is exposed to the client.
-- ═══════════════════════════════════════════════════════════════════

-- 1. Extra business-application fields reviewed by the website admin --------
ALTER TABLE public.partners
  ADD COLUMN IF NOT EXISTS legal_name text,
  ADD COLUMN IF NOT EXISTS registration_number text,
  ADD COLUMN IF NOT EXISTS tax_number text,
  ADD COLUMN IF NOT EXISTS registration_date date,
  ADD COLUMN IF NOT EXISTS legal_structure text,
  ADD COLUMN IF NOT EXISTS license_authority text,
  ADD COLUMN IF NOT EXISTS license_issue_date date,
  ADD COLUMN IF NOT EXISTS license_expiry_date date,
  ADD COLUMN IF NOT EXISTS business_category text,
  ADD COLUMN IF NOT EXISTS business_phone text,
  ADD COLUMN IF NOT EXISTS business_email text,
  ADD COLUMN IF NOT EXISTS description text,
  ADD COLUMN IF NOT EXISTS website text,
  ADD COLUMN IF NOT EXISTS social_link text,
  ADD COLUMN IF NOT EXISTS owner_position text,
  ADD COLUMN IF NOT EXISTS reviewed_at timestamptz,
  ADD COLUMN IF NOT EXISTS review_note text;

-- 2. Uploaded verification documents ---------------------------------------
CREATE TABLE IF NOT EXISTS public.partner_documents (
  id bigserial PRIMARY KEY,
  partner_id integer NOT NULL REFERENCES public.partners(id) ON DELETE CASCADE,
  kind text NOT NULL CHECK (kind IN ('registration_certificate', 'operating_license', 'tax_certificate')),
  file_name text,
  storage_path text NOT NULL,
  mime_type text,
  size_bytes bigint,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (partner_id, kind)
);

CREATE INDEX IF NOT EXISTS partner_documents_partner_id_idx
  ON public.partner_documents (partner_id);

ALTER TABLE public.partner_documents ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS wafra_partner_documents_select ON public.partner_documents;
CREATE POLICY wafra_partner_documents_select ON public.partner_documents FOR SELECT TO authenticated
  USING (public.is_admin() OR partner_id = public.my_partner_id());

DROP POLICY IF EXISTS wafra_partner_documents_insert ON public.partner_documents;
CREATE POLICY wafra_partner_documents_insert ON public.partner_documents FOR INSERT TO authenticated
  WITH CHECK (partner_id = public.my_partner_id());

DROP POLICY IF EXISTS wafra_partner_documents_update ON public.partner_documents;
CREATE POLICY wafra_partner_documents_update ON public.partner_documents FOR UPDATE TO authenticated
  USING (public.is_admin() OR partner_id = public.my_partner_id())
  WITH CHECK (public.is_admin() OR partner_id = public.my_partner_id());

DROP POLICY IF EXISTS wafra_partner_documents_delete ON public.partner_documents;
CREATE POLICY wafra_partner_documents_delete ON public.partner_documents FOR DELETE TO authenticated
  USING (public.is_admin() OR partner_id = public.my_partner_id());

REVOKE ALL ON public.partner_documents FROM PUBLIC, anon;
REVOKE REFERENCES, TRIGGER, TRUNCATE ON public.partner_documents FROM authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.partner_documents TO authenticated;
GRANT USAGE, SELECT ON SEQUENCE public.partner_documents_id_seq TO authenticated;

-- 3. Keep approval fields out of partner writes ----------------------------
CREATE OR REPLACE FUNCTION public.wafra_protect_sensitive_columns()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_caller text := current_user::text;
  v_jwt_role text := current_setting('request.jwt.claim.role', true);
  v_privileged boolean := v_caller IN ('postgres', 'service_role')
                          OR v_jwt_role = 'service_role'
                          OR public.is_admin();
  v_sensitive boolean := false;
BEGIN
  -- Inserts: clients may create customer/partner users, unverified
  -- partners/charities, and only pending orders, payments and donations.
  IF TG_OP = 'INSERT' THEN
    IF v_privileged THEN
      RETURN NEW;
    END IF;

    IF TG_TABLE_NAME = 'users' THEN
      IF NEW.role IS NULL OR NEW.role::text NOT IN ('customer', 'partner') THEN
        RAISE EXCEPTION 'This role cannot be assigned by a client' USING ERRCODE = '42501';
      END IF;
    ELSIF TG_TABLE_NAME IN ('partners', 'charities') THEN
      NEW.is_verified := false;
    ELSIF TG_TABLE_NAME = 'orders' THEN
      NEW.status := 'pending'::public.order_status;
    ELSIF TG_TABLE_NAME = 'payments' THEN
      NEW.status := 'pending'::public.payment_status;
      NEW.paid_at := null;
    ELSIF TG_TABLE_NAME = 'donations' THEN
      NEW.status := 'pending'::public.donation_status;
    ELSIF TG_TABLE_NAME = 'partner_documents' THEN
      IF NEW.storage_path IS NULL
         OR NEW.storage_path !~ ('^' || NEW.partner_id::text || '/') THEN
        RAISE EXCEPTION 'Document path does not match the partner' USING ERRCODE = '42501';
      END IF;
    END IF;

    RETURN NEW;
  END IF;

  -- Updates: admin / service_role / privileged RPCs bypass this guard.
  IF v_privileged THEN
    RETURN NEW;
  END IF;

  IF TG_TABLE_NAME = 'users' THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.role IS DISTINCT FROM OLD.role
                OR NEW.is_active IS DISTINCT FROM OLD.is_active
                OR NEW.email IS DISTINCT FROM OLD.email
                OR NEW.created_at IS DISTINCT FROM OLD.created_at;
  ELSIF TG_TABLE_NAME = 'partners' THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.user_id IS DISTINCT FROM OLD.user_id
                OR NEW.is_verified IS DISTINCT FROM OLD.is_verified
                OR NEW.reviewed_at IS DISTINCT FROM OLD.reviewed_at
                OR NEW.review_note IS DISTINCT FROM OLD.review_note;
  ELSIF TG_TABLE_NAME = 'charities' THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.user_id IS DISTINCT FROM OLD.user_id
                OR NEW.is_verified IS DISTINCT FROM OLD.is_verified;
  ELSIF TG_TABLE_NAME = 'partner_documents' THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.partner_id IS DISTINCT FROM OLD.partner_id
                OR NEW.storage_path IS NULL
                OR NEW.storage_path !~ ('^' || NEW.partner_id::text || '/');
  ELSIF TG_TABLE_NAME = 'menu_items' THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.partner_id IS DISTINCT FROM OLD.partner_id;
  ELSIF TG_TABLE_NAME = 'orders' THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.customer_id IS DISTINCT FROM OLD.customer_id
                OR NEW.partner_id IS DISTINCT FROM OLD.partner_id
                OR NEW.order_type IS DISTINCT FROM OLD.order_type
                OR NEW.total_amount IS DISTINCT FROM OLD.total_amount
                OR NEW.status IS DISTINCT FROM OLD.status
                OR NEW.created_at IS DISTINCT FROM OLD.created_at;
  ELSIF TG_TABLE_NAME = 'order_items' THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.order_id IS DISTINCT FROM OLD.order_id
                OR NEW.menu_item_id IS DISTINCT FROM OLD.menu_item_id
                OR NEW.unit_price IS DISTINCT FROM OLD.unit_price;
  ELSIF TG_TABLE_NAME = 'donations' THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.donor_user_id IS DISTINCT FROM OLD.donor_user_id
                OR NEW.partner_id IS DISTINCT FROM OLD.partner_id
                OR NEW.charity_id IS DISTINCT FROM OLD.charity_id
                OR NEW.order_id IS DISTINCT FROM OLD.order_id
                OR NEW.forwarded_from_id IS DISTINCT FROM OLD.forwarded_from_id
                OR NEW.status IS DISTINCT FROM OLD.status
                OR NEW.created_at IS DISTINCT FROM OLD.created_at;
  ELSIF TG_TABLE_NAME = 'donation_items' THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.donation_id IS DISTINCT FROM OLD.donation_id
                OR NEW.menu_item_id IS DISTINCT FROM OLD.menu_item_id;
  ELSIF TG_TABLE_NAME = 'deliveries' THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.donation_id IS DISTINCT FROM OLD.donation_id
                OR NEW.charity_id IS DISTINCT FROM OLD.charity_id
                OR NEW.delivered_at IS DISTINCT FROM OLD.delivered_at;
  ELSIF TG_TABLE_NAME = 'payments' THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.order_id IS DISTINCT FROM OLD.order_id
                OR NEW.amount IS DISTINCT FROM OLD.amount
                OR NEW.status IS DISTINCT FROM OLD.status
                OR NEW.paid_at IS DISTINCT FROM OLD.paid_at
                OR NEW.idempotency_key IS DISTINCT FROM OLD.idempotency_key;
  END IF;

  IF v_sensitive THEN
    RAISE EXCEPTION 'Direct changes to protected columns are not allowed' USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS wafra_protect_sensitive_columns ON public.partner_documents;
CREATE TRIGGER wafra_protect_sensitive_columns
  BEFORE INSERT OR UPDATE ON public.partner_documents
  FOR EACH ROW EXECUTE FUNCTION public.wafra_protect_sensitive_columns();

-- 4. Private document bucket -----------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'partner-documents',
  'partner-documents',
  false,
  5 * 1024 * 1024,
  ARRAY['application/pdf', 'image/jpeg', 'image/png']::text[]
)
ON CONFLICT (id) DO UPDATE
SET public = excluded.public,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

DROP POLICY IF EXISTS "wafra_partner_documents_storage_select" ON storage.objects;
CREATE POLICY "wafra_partner_documents_storage_select"
ON storage.objects FOR SELECT TO authenticated
USING (
  bucket_id = 'partner-documents'
  AND (
    public.is_admin()
    OR (storage.foldername(name))[1] = public.my_partner_id()::text
  )
);

DROP POLICY IF EXISTS "wafra_partner_documents_storage_insert" ON storage.objects;
CREATE POLICY "wafra_partner_documents_storage_insert"
ON storage.objects FOR INSERT TO authenticated
WITH CHECK (
  bucket_id = 'partner-documents'
  AND (storage.foldername(name))[1] = public.my_partner_id()::text
);

DROP POLICY IF EXISTS "wafra_partner_documents_storage_update" ON storage.objects;
CREATE POLICY "wafra_partner_documents_storage_update"
ON storage.objects FOR UPDATE TO authenticated
USING (
  bucket_id = 'partner-documents'
  AND (storage.foldername(name))[1] = public.my_partner_id()::text
)
WITH CHECK (
  bucket_id = 'partner-documents'
  AND (storage.foldername(name))[1] = public.my_partner_id()::text
);

DROP POLICY IF EXISTS "wafra_partner_documents_storage_delete" ON storage.objects;
CREATE POLICY "wafra_partner_documents_storage_delete"
ON storage.objects FOR DELETE TO authenticated
USING (
  bucket_id = 'partner-documents'
  AND (storage.foldername(name))[1] = public.my_partner_id()::text
);
