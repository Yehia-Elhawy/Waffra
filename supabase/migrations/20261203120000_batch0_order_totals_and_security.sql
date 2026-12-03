-- =====================================================================
-- WAFRA — Batch 0: Server-side order totals & live security cleanup
-- Safe to run multiple times (idempotent). Never re-runs old migrations.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Server-calculated order_items.unit_price & orders.total_amount
-- ---------------------------------------------------------------------

ALTER TABLE public.orders ALTER COLUMN total_amount SET DEFAULT 0;
ALTER TABLE public.order_items ALTER COLUMN unit_price SET DEFAULT 0;

CREATE OR REPLACE FUNCTION public.wafra_order_items_set_price()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_price numeric;
  v_item_partner_id integer;
  v_order_partner_id integer;
BEGIN
  IF NEW.quantity IS NULL OR NEW.quantity < 1 THEN
    RAISE EXCEPTION 'Order item quantity must be at least 1' USING ERRCODE = '22023';
  END IF;

  SELECT m.price, m.partner_id
    INTO v_price, v_item_partner_id
  FROM public.menu_items m
  WHERE m.id = NEW.menu_item_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Menu item not found' USING ERRCODE = 'P0002';
  END IF;

  SELECT o.partner_id
    INTO v_order_partner_id
  FROM public.orders o
  WHERE o.id = NEW.order_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found' USING ERRCODE = 'P0002';
  END IF;

  IF v_order_partner_id IS NOT NULL AND v_item_partner_id IS DISTINCT FROM v_order_partner_id THEN
    RAISE EXCEPTION 'Menu item does not belong to this order''s business' USING ERRCODE = '22023';
  END IF;

  -- Always derive unit_price on the server from menu_items.price.
  NEW.unit_price := v_price;
  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.wafra_recalc_order_total()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_order_id integer;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_order_id := OLD.order_id;
  ELSE
    v_order_id := NEW.order_id;
  END IF;

  IF v_order_id IS NOT NULL THEN
    UPDATE public.orders o
    SET total_amount = COALESCE((
      SELECT SUM(oi.quantity * oi.unit_price)
      FROM public.order_items oi
      WHERE oi.order_id = v_order_id
    ), 0)
    WHERE o.id = v_order_id;
  END IF;

  IF TG_OP = 'UPDATE' AND OLD.order_id IS DISTINCT FROM NEW.order_id AND OLD.order_id IS NOT NULL THEN
    UPDATE public.orders o
    SET total_amount = COALESCE((
      SELECT SUM(oi.quantity * oi.unit_price)
      FROM public.order_items oi
      WHERE oi.order_id = OLD.order_id
    ), 0)
    WHERE o.id = OLD.order_id;
  END IF;

  RETURN NULL;
END $$;

DROP TRIGGER IF EXISTS wafra_order_items_set_price ON public.order_items;
CREATE TRIGGER wafra_order_items_set_price
  BEFORE INSERT ON public.order_items
  FOR EACH ROW
  EXECUTE FUNCTION public.wafra_order_items_set_price();

DROP TRIGGER IF EXISTS wafra_recalc_order_total ON public.order_items;
CREATE TRIGGER wafra_recalc_order_total
  AFTER INSERT OR UPDATE OR DELETE ON public.order_items
  FOR EACH ROW
  EXECUTE FUNCTION public.wafra_recalc_order_total();

-- ---------------------------------------------------------------------
-- 2. Sensitive-column guard (force total_amount = 0 & status = pending
--    on client INSERT; block direct client UPDATE of protected columns)
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, extensions
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.users u
    WHERE u.id = auth.uid() AND u.role::text = 'admin' AND u.is_active
  );
$$;

CREATE OR REPLACE FUNCTION public.wafra_is_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, extensions
AS $$
  SELECT public.is_admin();
$$;

CREATE OR REPLACE FUNCTION public.wafra_protect_sensitive_columns()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, extensions
AS $$
DECLARE
  v_caller text := current_user::text;
  v_jwt_role text := current_setting('request.jwt.claim.role', true);
  v_privileged boolean := v_caller IN ('postgres', 'service_role', 'supabase_admin')
                          OR v_jwt_role = 'service_role'
                          OR public.is_admin();
  v_sensitive boolean := false;
BEGIN
  -- Inserts: clients may create customer/partner users, unverified
  -- partners/charities, and only pending orders (with total_amount = 0),
  -- pending payments (with paid_at = null), and pending donations.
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
      NEW.total_amount := 0;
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

  -- Updates: admin / service_role / privileged SECURITY DEFINER triggers bypass this guard.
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

-- Ensure trigger is attached to all core tables
DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT unnest(ARRAY[
    'users','partners','charities','menu_items','orders','order_items',
    'donations','donation_items','deliveries','payments','partner_documents'
  ])
  LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS wafra_protect_sensitive_columns ON public.%I', t);
    EXECUTE format(
      'CREATE TRIGGER wafra_protect_sensitive_columns BEFORE INSERT OR UPDATE ON public.%I '
      || 'FOR EACH ROW EXECUTE FUNCTION public.wafra_protect_sensitive_columns()', t
    );
  END LOOP;
END $$;

-- ---------------------------------------------------------------------
-- 3. Drop legacy wafra_dash_* policies (canonical wafra_* policies stay)
-- ---------------------------------------------------------------------

DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT tablename, policyname
    FROM pg_policies
    WHERE schemaname = 'public'
      AND policyname LIKE 'wafra_dash_%'
  LOOP
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', r.policyname, r.tablename);
  END LOOP;
END $$;

-- ---------------------------------------------------------------------
-- 4. Scoped wafra_user_directory(uuid[])
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_user_directory(ids uuid[])
RETURNS TABLE (id uuid, name text, email text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
  IF public.is_admin() THEN
    RETURN QUERY
      SELECT u.id, u.name::text, u.email::text
      FROM public.users u
      WHERE u.id = ANY(ids);
  ELSIF public.wafra_is_approved_partner() THEN
    RETURN QUERY
      SELECT u.id, u.name::text, u.email::text
      FROM public.users u
      WHERE u.id = ANY(ids)
        AND (
          u.id = auth.uid()
          OR EXISTS (
            SELECT 1 FROM public.orders o
            WHERE o.customer_id = u.id
              AND (o.partner_id = public.my_partner_id() OR o.id IN (SELECT public.wafra_partner_order_ids()))
          )
          OR EXISTS (
            SELECT 1 FROM public.donations d
            WHERE d.donor_user_id = u.id
              AND (d.partner_id = public.my_partner_id() OR d.id IN (SELECT public.wafra_partner_donation_ids()))
          )
        );
  ELSIF public.wafra_is_approved_charity() THEN
    RETURN QUERY
      SELECT u.id, u.name::text, u.email::text
      FROM public.users u
      WHERE u.id = ANY(ids)
        AND (
          u.id = auth.uid()
          OR EXISTS (
            SELECT 1 FROM public.donations d
            WHERE d.donor_user_id = u.id
              AND d.charity_id = public.my_charity_id()
          )
        );
  END IF;
  RETURN;
END $$;

-- ---------------------------------------------------------------------
-- 5. Tighten table & function privileges (anon gets only public menu/partners)
-- ---------------------------------------------------------------------

REVOKE ALL ON public.recommended_charities FROM PUBLIC, anon;
REVOKE ALL ON SEQUENCE public.recommended_charities_id_seq FROM PUBLIC, anon;

DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT p.oid::regprocedure AS sig
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.prokind IN ('f', 'p')
  LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', r.sig);
  END LOOP;
END $$;

-- Public anonymous RPCs: strictly wafra_public_menu and wafra_public_partners
GRANT EXECUTE ON FUNCTION public.wafra_public_menu() TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_public_partners() TO anon, authenticated;

-- Authenticated-only RPCs & helpers
GRANT EXECUTE ON FUNCTION public.is_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_is_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_has_role(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_partner_is_verified(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_charity_is_verified(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_is_approved_partner() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_is_approved_charity() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_can_donate() TO authenticated;
GRANT EXECUTE ON FUNCTION public.my_partner_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.my_charity_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_partner_order_ids() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_partner_donation_ids() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_charity_donation_ids() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_user_directory(uuid[]) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_set_order_status(integer, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.wafra_set_donation_status(integer, text) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.wafra_confirm_payment(integer, boolean) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.wafra_create_partner_donation(integer, jsonb, boolean, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_claim_open_donation(integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_assign_donation_charity(integer, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_normalize_location(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_set_recommended_charity(text, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_remove_recommended_charity(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_get_recommended_charities() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_public_charities() TO authenticated;

-- Trigger functions are invoked by Postgres directly; clients do not execute them.
REVOKE ALL ON FUNCTION public.wafra_order_items_set_price() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wafra_recalc_order_total() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wafra_protect_sensitive_columns() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wafra_guard_contact_inquiry() FROM PUBLIC, anon, authenticated;
