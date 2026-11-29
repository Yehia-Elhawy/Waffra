-- ═══════════════════════════════════════════════════════════════════
-- WAFRA — Security hardening + demo payment confirmation
-- Safe to re-run. No service-role key is exposed to the client.
-- ═══════════════════════════════════════════════════════════════════

-- 1. Fixed search paths on the legacy role helpers --------------------------
ALTER FUNCTION public.my_partner_id() SET search_path = public;
ALTER FUNCTION public.my_charity_id() SET search_path = public;

-- 2. Revoke every public-schema function from PUBLIC and anon ---------------
--    Access is granted back explicitly below, never implicitly via PUBLIC.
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

-- 3. Scoped user directory ---------------------------------------------------
--    Admins may label any user. Approved partners/charities may only label
--    users linked to their own orders/donations (plus themselves).
CREATE OR REPLACE FUNCTION public.wafra_user_directory(ids uuid[])
RETURNS TABLE (id uuid, name text, email text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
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
            WHERE o.customer_id = u.id AND o.partner_id = public.my_partner_id()
          )
          OR EXISTS (
            SELECT 1 FROM public.donations d
            WHERE d.donor_user_id = u.id AND d.partner_id = public.my_partner_id()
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
            WHERE d.donor_user_id = u.id AND d.charity_id = public.my_charity_id()
          )
        );
  END IF;
  RETURN;
END $$;

-- 4. Sensitive-column guard with INSERT defaults ----------------------------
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
  ELSIF TG_TABLE_NAME IN ('partners', 'charities') THEN
    v_sensitive := NEW.id IS DISTINCT FROM OLD.id
                OR NEW.user_id IS DISTINCT FROM OLD.user_id
                OR NEW.is_verified IS DISTINCT FROM OLD.is_verified;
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

-- 5. Admin-only demo payment confirmation -----------------------------------
CREATE OR REPLACE FUNCTION public.wafra_confirm_payment(payment_id integer, approve boolean)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_status public.payment_status;
  v_order_id integer;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can confirm payments' USING ERRCODE = '42501';
  END IF;
  IF approve IS NULL THEN
    RAISE EXCEPTION 'Approve must be true or false' USING ERRCODE = '22023';
  END IF;

  SELECT p.status, p.order_id INTO v_status, v_order_id
  FROM public.payments p
  WHERE p.id = payment_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Payment not found' USING ERRCODE = 'P0002';
  END IF;
  IF v_status <> 'pending' THEN
    RAISE EXCEPTION 'Only pending payments can be confirmed or rejected' USING ERRCODE = '22023';
  END IF;

  IF approve THEN
    UPDATE public.payments SET status = 'paid', paid_at = now() WHERE id = payment_id;
    UPDATE public.orders SET status = 'confirmed' WHERE id = v_order_id;
  ELSE
    UPDATE public.payments SET status = 'failed' WHERE id = payment_id;
    UPDATE public.orders SET status = 'cancelled' WHERE id = v_order_id;
  END IF;
END $$;

-- 6. Public menu feed: the only anonymous database entry point -------------
--    Returns exactly the columns rendered on public pages, from verified
--    partners only. Runs as the function owner so anon gets no table grants.
CREATE OR REPLACE FUNCTION public.wafra_public_menu()
RETURNS TABLE (
  id integer,
  partner_id integer,
  name text,
  description text,
  price numeric,
  image_url text,
  stock_quantity integer,
  is_available boolean,
  business_name text,
  city text,
  is_verified boolean
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT m.id, m.partner_id, m.name::text, m.description::text, m.price,
         m.image_url, m.stock_quantity, m.is_available,
         p.business_name::text, p.city::text, p.is_verified
  FROM public.menu_items m
  JOIN public.partners p ON p.id = m.partner_id
  WHERE m.is_available AND p.is_verified
  ORDER BY m.id DESC
  LIMIT 24;
$$;
REVOKE ALL ON FUNCTION public.wafra_public_menu() FROM PUBLIC, anon, authenticated;

-- 7. Consolidate RLS policies: one canonical policy per table/action --------
DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT tablename, policyname FROM pg_policies WHERE schemaname = 'public'
  LOOP
    EXECUTE format('DROP POLICY %I ON public.%I', r.policyname, r.tablename);
  END LOOP;
END $$;

-- users
CREATE POLICY wafra_users_select ON public.users FOR SELECT TO authenticated
  USING (id = auth.uid() OR public.is_admin());
CREATE POLICY wafra_users_insert ON public.users FOR INSERT TO authenticated
  WITH CHECK (id = auth.uid());
CREATE POLICY wafra_users_update ON public.users FOR UPDATE TO authenticated
  USING (id = auth.uid() OR public.is_admin())
  WITH CHECK (id = auth.uid() OR public.is_admin());

-- partners
CREATE POLICY wafra_partners_select ON public.partners FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_admin() OR is_verified);
CREATE POLICY wafra_partners_insert ON public.partners FOR INSERT TO authenticated
  WITH CHECK (user_id = auth.uid() AND public.wafra_has_role('partner'));
CREATE POLICY wafra_partners_update ON public.partners FOR UPDATE TO authenticated
  USING (user_id = auth.uid() OR public.is_admin())
  WITH CHECK (user_id = auth.uid() OR public.is_admin());

-- charities
CREATE POLICY wafra_charities_select ON public.charities FOR SELECT TO authenticated
  USING (user_id = auth.uid() OR public.is_admin() OR is_verified);
CREATE POLICY wafra_charities_insert ON public.charities FOR INSERT TO authenticated
  WITH CHECK (user_id = auth.uid() AND public.wafra_has_role('charity'));
CREATE POLICY wafra_charities_update ON public.charities FOR UPDATE TO authenticated
  USING (user_id = auth.uid() OR public.is_admin())
  WITH CHECK (user_id = auth.uid() OR public.is_admin());

-- menu_items: the public feed uses wafra_public_menu() below; these
-- policies continue to govern signed-in customers, partners and admins.
CREATE POLICY wafra_menu_public_select ON public.menu_items FOR SELECT TO anon, authenticated
  USING (is_available AND public.wafra_partner_is_verified(partner_id));
CREATE POLICY wafra_menu_partner_select ON public.menu_items FOR SELECT TO authenticated
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());
CREATE POLICY wafra_menu_admin_select ON public.menu_items FOR SELECT TO authenticated
  USING (public.is_admin());
CREATE POLICY wafra_menu_partner_insert ON public.menu_items FOR INSERT TO authenticated
  WITH CHECK (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());
CREATE POLICY wafra_menu_partner_update ON public.menu_items FOR UPDATE TO authenticated
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner())
  WITH CHECK (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());
CREATE POLICY wafra_menu_partner_delete ON public.menu_items FOR DELETE TO authenticated
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

-- orders
CREATE POLICY wafra_orders_select ON public.orders FOR SELECT TO authenticated
  USING (
    customer_id = auth.uid() OR public.is_admin()
    OR (public.wafra_is_approved_partner()
        AND (partner_id = public.my_partner_id() OR id IN (SELECT public.wafra_partner_order_ids())))
  );
CREATE POLICY wafra_orders_insert ON public.orders FOR INSERT TO authenticated
  WITH CHECK (customer_id = auth.uid() AND public.wafra_has_role('customer'));
CREATE POLICY wafra_orders_update ON public.orders FOR UPDATE TO authenticated
  USING (
    public.is_admin()
    OR (public.wafra_is_approved_partner()
        AND (partner_id = public.my_partner_id() OR id IN (SELECT public.wafra_partner_order_ids())))
  )
  WITH CHECK (
    public.is_admin()
    OR (public.wafra_is_approved_partner()
        AND (partner_id = public.my_partner_id() OR id IN (SELECT public.wafra_partner_order_ids())))
  );

-- order_items
CREATE POLICY wafra_order_items_select ON public.order_items FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (SELECT 1 FROM public.orders o WHERE o.id = order_items.order_id AND o.customer_id = auth.uid())
    OR (public.wafra_is_approved_partner() AND order_id IN (SELECT public.wafra_partner_order_ids()))
  );
CREATE POLICY wafra_order_items_insert ON public.order_items FOR INSERT TO authenticated
  WITH CHECK (
    public.wafra_has_role('customer')
    AND EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = order_items.order_id AND o.customer_id = auth.uid()
    )
  );

-- donations
CREATE POLICY wafra_donations_select ON public.donations FOR SELECT TO authenticated
  USING (
    donor_user_id = auth.uid() OR public.is_admin()
    OR (public.wafra_is_approved_partner() AND id IN (SELECT public.wafra_partner_donation_ids()))
    OR (public.wafra_is_approved_charity() AND charity_id = public.my_charity_id())
  );
CREATE POLICY wafra_donations_insert ON public.donations FOR INSERT TO authenticated
  WITH CHECK (
    donor_user_id = auth.uid()
    AND public.wafra_can_donate()
    AND (partner_id IS NULL OR public.wafra_partner_is_verified(partner_id))
    AND (charity_id IS NULL OR public.wafra_charity_is_verified(charity_id))
  );
CREATE POLICY wafra_donations_update ON public.donations FOR UPDATE TO authenticated
  USING (
    public.is_admin()
    OR (public.wafra_is_approved_partner() AND id IN (SELECT public.wafra_partner_donation_ids()))
    OR (public.wafra_is_approved_charity() AND charity_id = public.my_charity_id())
  )
  WITH CHECK (
    public.is_admin()
    OR (public.wafra_is_approved_partner() AND id IN (SELECT public.wafra_partner_donation_ids()))
    OR (public.wafra_is_approved_charity() AND charity_id = public.my_charity_id())
  );

-- donation_items
CREATE POLICY wafra_donation_items_select ON public.donation_items FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.donations d
      WHERE d.id = donation_items.donation_id AND d.donor_user_id = auth.uid()
    )
    OR (public.wafra_is_approved_partner() AND donation_id IN (SELECT public.wafra_partner_donation_ids()))
    OR (public.wafra_is_approved_charity() AND donation_id IN (SELECT public.wafra_charity_donation_ids()))
  );
CREATE POLICY wafra_donation_items_insert ON public.donation_items FOR INSERT TO authenticated
  WITH CHECK (
    public.wafra_can_donate()
    AND EXISTS (
      SELECT 1 FROM public.donations d
      WHERE d.id = donation_items.donation_id AND d.donor_user_id = auth.uid()
    )
  );

-- deliveries
CREATE POLICY wafra_deliveries_select ON public.deliveries FOR SELECT TO authenticated
  USING (public.is_admin() OR (public.wafra_is_approved_charity() AND charity_id = public.my_charity_id()));
CREATE POLICY wafra_deliveries_insert ON public.deliveries FOR INSERT TO authenticated
  WITH CHECK (
    public.wafra_is_approved_charity()
    AND charity_id = public.my_charity_id()
    AND EXISTS (
      SELECT 1 FROM public.donations d
      WHERE d.id = deliveries.donation_id
        AND d.charity_id = public.my_charity_id()
        AND d.status = 'picked_up'
    )
  );
CREATE POLICY wafra_deliveries_update ON public.deliveries FOR UPDATE TO authenticated
  USING (public.is_admin() OR (public.wafra_is_approved_charity() AND charity_id = public.my_charity_id()))
  WITH CHECK (public.is_admin() OR (public.wafra_is_approved_charity() AND charity_id = public.my_charity_id()));

-- payments: customers see their own payments, partners their own orders,
-- admins see all. Only the admin RPC may change status.
CREATE POLICY wafra_payments_select ON public.payments FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = payments.order_id AND o.customer_id = auth.uid()
    )
    OR (public.wafra_is_approved_partner()
        AND EXISTS (
          SELECT 1 FROM public.orders o
          WHERE o.id = payments.order_id AND o.partner_id = public.my_partner_id()
        ))
  );
CREATE POLICY wafra_payments_insert ON public.payments FOR INSERT TO authenticated
  WITH CHECK (
    public.wafra_has_role('customer')
    AND EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = payments.order_id AND o.customer_id = auth.uid()
    )
  );

-- 8. Table grants: anon has no direct table access at all -------------------
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC, anon;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC, anon;
GRANT USAGE ON SCHEMA public TO anon;

GRANT USAGE ON SCHEMA public TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO authenticated;
GRANT USAGE ON ALL SEQUENCES IN SCHEMA public TO authenticated;

-- 9. Function grants: authenticated helpers + one anon public-menu RPC ------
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
GRANT EXECUTE ON FUNCTION public.wafra_set_order_status(integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_set_donation_status(integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_confirm_payment(integer, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_confirm_payment(integer, boolean) TO service_role;

-- Anonymous visitors may call only the public menu feed. No anon EXECUTE on
-- wafra_user_directory or any role/helper function remains.
GRANT EXECUTE ON FUNCTION public.wafra_public_menu() TO anon;
GRANT EXECUTE ON FUNCTION public.wafra_public_menu() TO authenticated;
