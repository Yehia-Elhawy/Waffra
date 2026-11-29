-- ═══════════════════════════════════════════════════════════════════
-- WAFRA — Batch A security migration
-- Safe to re-run. Every object is created only if missing or replaced
-- deterministically. No service-role key is ever exposed to the client.
-- ═══════════════════════════════════════════════════════════════════

-- 1. RLS on EVERY public table ------------------------------------------------
DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'public'
  LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
  END LOOP;
END $$;

-- 2. SECURITY DEFINER role helpers (roles come only from public.users) -------
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.users u
    WHERE u.id = auth.uid() AND u.role::text = 'admin' AND u.is_active
  );
$$;

CREATE OR REPLACE FUNCTION public.wafra_is_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT public.is_admin();
$$;

CREATE OR REPLACE FUNCTION public.wafra_has_role(p_role text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.users u
    WHERE u.id = auth.uid() AND u.role::text = p_role AND u.is_active
  );
$$;

CREATE OR REPLACE FUNCTION public.wafra_partner_is_verified(p_partner_id integer)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.partners p
    WHERE p.id = p_partner_id AND p.is_verified
  );
$$;

CREATE OR REPLACE FUNCTION public.wafra_charity_is_verified(p_charity_id integer)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.charities c
    WHERE c.id = p_charity_id AND c.is_verified
  );
$$;

CREATE OR REPLACE FUNCTION public.wafra_is_approved_partner()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.partners p
    JOIN public.users u ON u.id = p.user_id
    WHERE p.user_id = auth.uid()
      AND p.is_verified
      AND u.role::text = 'partner'
      AND u.is_active
  );
$$;

CREATE OR REPLACE FUNCTION public.wafra_is_approved_charity()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.charities c
    JOIN public.users u ON u.id = c.user_id
    WHERE c.user_id = auth.uid()
      AND c.is_verified
      AND u.role::text = 'charity'
      AND u.is_active
  );
$$;

CREATE OR REPLACE FUNCTION public.wafra_can_donate()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT public.is_admin()
      OR public.wafra_has_role('customer')
      OR public.wafra_is_approved_partner()
      OR public.wafra_is_approved_charity();
$$;

-- 3. Privileged-column guard -------------------------------------------------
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
  -- Inserts: a browser may only create customer/partner users, and partners /
  -- charities always start unverified regardless of what the client sends.
  IF TG_OP = 'INSERT' THEN
    IF v_privileged THEN
      RETURN NEW;
    END IF;

    IF TG_TABLE_NAME = 'users' THEN
      IF NEW.role IS NULL OR NEW.role::text NOT IN ('customer', 'partner') THEN
        RAISE EXCEPTION 'This role cannot be assigned by a client'
          USING ERRCODE = '42501';
      END IF;
    ELSIF TG_TABLE_NAME IN ('partners', 'charities') THEN
      NEW.is_verified := false;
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
    RAISE EXCEPTION 'Direct changes to protected columns are not allowed'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END $$;

DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT unnest(ARRAY[
    'users','partners','charities','menu_items','orders','order_items',
    'donations','donation_items','deliveries','payments'
  ])
  LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS wafra_protect_sensitive_columns ON public.%I', t);
    EXECUTE format(
      'CREATE TRIGGER wafra_protect_sensitive_columns BEFORE INSERT OR UPDATE ON public.%I '
      || 'FOR EACH ROW EXECUTE FUNCTION public.wafra_protect_sensitive_columns()', t
    );
  END LOOP;
END $$;

-- 4. Controlled status transitions (SECURITY DEFINER; direct UPDATE blocked) -
CREATE OR REPLACE FUNCTION public.wafra_set_order_status(p_order_id integer, p_status text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_role text;
  v_partner_id integer;
  v_current public.order_status;
BEGIN
  SELECT u.role::text INTO v_role
  FROM public.users u WHERE u.id = auth.uid() AND u.is_active;

  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Not signed in' USING ERRCODE = '42501';
  END IF;

  IF v_role = 'admin' THEN
    UPDATE public.orders SET status = p_status::public.order_status WHERE id = p_order_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE = 'P0002'; END IF;
    RETURN;
  END IF;

  IF v_role <> 'partner' THEN
    RAISE EXCEPTION 'Not authorised to update orders' USING ERRCODE = '42501';
  END IF;

  SELECT p.id INTO v_partner_id
  FROM public.partners p
  WHERE p.user_id = auth.uid() AND p.is_verified;

  IF v_partner_id IS NULL THEN
    RAISE EXCEPTION 'Partner approval required' USING ERRCODE = '42501';
  END IF;

  SELECT o.status INTO v_current
  FROM public.orders o WHERE o.id = p_order_id AND o.partner_id = v_partner_id;

  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE = 'P0002'; END IF;

  IF NOT (
       (v_current = 'pending'    AND p_status = 'confirmed')
    OR (v_current = 'confirmed'  AND p_status = 'preparing')
    OR (v_current = 'preparing'  AND p_status = 'ready')
    OR (v_current = 'ready'      AND p_status = 'completed')
  ) THEN
    RAISE EXCEPTION 'Invalid order status transition' USING ERRCODE = '22023';
  END IF;

  UPDATE public.orders SET status = p_status::public.order_status
  WHERE id = p_order_id AND partner_id = v_partner_id;
END $$;

CREATE OR REPLACE FUNCTION public.wafra_set_donation_status(p_donation_id integer, p_status text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_role text;
  v_charity_id integer;
  v_current public.donation_status;
BEGIN
  SELECT u.role::text INTO v_role
  FROM public.users u WHERE u.id = auth.uid() AND u.is_active;

  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Not signed in' USING ERRCODE = '42501';
  END IF;

  IF v_role = 'admin' THEN
    UPDATE public.donations SET status = p_status::public.donation_status WHERE id = p_donation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Donation not found' USING ERRCODE = 'P0002'; END IF;
    RETURN;
  END IF;

  IF v_role <> 'charity' THEN
    RAISE EXCEPTION 'Not authorised to update donations' USING ERRCODE = '42501';
  END IF;

  SELECT c.id INTO v_charity_id
  FROM public.charities c
  WHERE c.user_id = auth.uid() AND c.is_verified;

  IF v_charity_id IS NULL THEN
    RAISE EXCEPTION 'Charity approval required' USING ERRCODE = '42501';
  END IF;

  SELECT d.status INTO v_current
  FROM public.donations d WHERE d.id = p_donation_id AND d.charity_id = v_charity_id;

  IF NOT FOUND THEN RAISE EXCEPTION 'Donation not found' USING ERRCODE = 'P0002'; END IF;

  IF NOT (
       (v_current = 'pending'   AND p_status IN ('accepted', 'rejected'))
    OR (v_current = 'accepted'  AND p_status = 'picked_up')
    OR (v_current = 'picked_up' AND p_status = 'delivered')
  ) THEN
    RAISE EXCEPTION 'Invalid donation status transition' USING ERRCODE = '22023';
  END IF;

  UPDATE public.donations SET status = p_status::public.donation_status
  WHERE id = p_donation_id AND charity_id = v_charity_id;
END $$;

REVOKE ALL ON FUNCTION public.wafra_set_order_status(integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_set_order_status(integer, text) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.wafra_set_donation_status(integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_set_donation_status(integer, text) TO authenticated, service_role;

-- 5. users policies ----------------------------------------------------------
DROP POLICY IF EXISTS users_insert_own ON public.users;
CREATE POLICY users_insert_own ON public.users FOR INSERT TO public
  WITH CHECK (id = auth.uid());

DROP POLICY IF EXISTS users_select_own ON public.users;
CREATE POLICY users_select_own ON public.users FOR SELECT TO public
  USING (id = auth.uid());

DROP POLICY IF EXISTS users_update_own ON public.users;
CREATE POLICY users_update_own ON public.users FOR UPDATE TO public
  USING (id = auth.uid()) WITH CHECK (id = auth.uid());

DROP POLICY IF EXISTS wafra_dash_admin_users_update ON public.users;
CREATE POLICY wafra_dash_admin_users_update ON public.users FOR UPDATE TO authenticated
  USING (public.is_admin()) WITH CHECK (public.is_admin());

-- 6. partner / charity policies ---------------------------------------------
DROP POLICY IF EXISTS partners_insert_own ON public.partners;
CREATE POLICY partners_insert_own ON public.partners FOR INSERT TO public
  WITH CHECK (user_id = auth.uid() AND public.wafra_has_role('partner'));

DROP POLICY IF EXISTS partners_select_own ON public.partners;
CREATE POLICY partners_select_own ON public.partners FOR SELECT TO public
  USING (user_id = auth.uid() AND public.wafra_has_role('partner'));

DROP POLICY IF EXISTS partners_update_own ON public.partners;
CREATE POLICY partners_update_own ON public.partners FOR UPDATE TO public
  USING (user_id = auth.uid() AND public.wafra_has_role('partner'))
  WITH CHECK (user_id = auth.uid() AND public.wafra_has_role('partner'));

DROP POLICY IF EXISTS wafra_dash_partner_select_own ON public.partners;
CREATE POLICY wafra_dash_partner_select_own ON public.partners FOR SELECT TO authenticated
  USING (user_id = auth.uid() AND public.wafra_has_role('partner'));

DROP POLICY IF EXISTS wafra_dash_partner_update_own ON public.partners;
CREATE POLICY wafra_dash_partner_update_own ON public.partners FOR UPDATE TO authenticated
  USING (user_id = auth.uid() AND public.wafra_has_role('partner'))
  WITH CHECK (user_id = auth.uid() AND public.wafra_has_role('partner'));

DROP POLICY IF EXISTS charities_insert_own ON public.charities;
CREATE POLICY charities_insert_own ON public.charities FOR INSERT TO public
  WITH CHECK (user_id = auth.uid() AND public.wafra_has_role('charity'));

DROP POLICY IF EXISTS charities_select_own ON public.charities;
CREATE POLICY charities_select_own ON public.charities FOR SELECT TO public
  USING (user_id = auth.uid() AND public.wafra_has_role('charity'));

DROP POLICY IF EXISTS charities_update_own ON public.charities;
CREATE POLICY charities_update_own ON public.charities FOR UPDATE TO public
  USING (user_id = auth.uid() AND public.wafra_has_role('charity'))
  WITH CHECK (user_id = auth.uid() AND public.wafra_has_role('charity'));

DROP POLICY IF EXISTS wafra_dash_charity_select_own ON public.charities;
CREATE POLICY wafra_dash_charity_select_own ON public.charities FOR SELECT TO authenticated
  USING (user_id = auth.uid() AND public.wafra_has_role('charity'));

DROP POLICY IF EXISTS wafra_dash_charity_update_own ON public.charities;
CREATE POLICY wafra_dash_charity_update_own ON public.charities FOR UPDATE TO authenticated
  USING (user_id = auth.uid() AND public.wafra_has_role('charity'))
  WITH CHECK (user_id = auth.uid() AND public.wafra_has_role('charity'));

-- 7. menu visibility: only approved partners may publish menu items ----------
DROP POLICY IF EXISTS menu_items_select_available ON public.menu_items;
CREATE POLICY menu_items_select_available ON public.menu_items FOR SELECT TO public
  USING (is_available AND public.wafra_partner_is_verified(partner_id));

DROP POLICY IF EXISTS wafra_dash_menu_public_read ON public.menu_items;
CREATE POLICY wafra_dash_menu_public_read ON public.menu_items FOR SELECT TO authenticated
  USING (is_available AND public.wafra_partner_is_verified(partner_id));

DROP POLICY IF EXISTS menu_items_select_own ON public.menu_items;
CREATE POLICY menu_items_select_own ON public.menu_items FOR SELECT TO public
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

DROP POLICY IF EXISTS menu_items_insert_own ON public.menu_items;
CREATE POLICY menu_items_insert_own ON public.menu_items FOR INSERT TO public
  WITH CHECK (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

DROP POLICY IF EXISTS menu_items_update_own ON public.menu_items;
CREATE POLICY menu_items_update_own ON public.menu_items FOR UPDATE TO public
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner())
  WITH CHECK (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

DROP POLICY IF EXISTS menu_items_delete_own ON public.menu_items;
CREATE POLICY menu_items_delete_own ON public.menu_items FOR DELETE TO public
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

DROP POLICY IF EXISTS wafra_dash_partner_menu_select ON public.menu_items;
CREATE POLICY wafra_dash_partner_menu_select ON public.menu_items FOR SELECT TO authenticated
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

DROP POLICY IF EXISTS wafra_dash_partner_menu_insert ON public.menu_items;
CREATE POLICY wafra_dash_partner_menu_insert ON public.menu_items FOR INSERT TO authenticated
  WITH CHECK (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

DROP POLICY IF EXISTS wafra_dash_partner_menu_update ON public.menu_items;
CREATE POLICY wafra_dash_partner_menu_update ON public.menu_items FOR UPDATE TO authenticated
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner())
  WITH CHECK (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

-- 8. order policies ----------------------------------------------------------
DROP POLICY IF EXISTS orders_insert_customer ON public.orders;
CREATE POLICY orders_insert_customer ON public.orders FOR INSERT TO public
  WITH CHECK (customer_id = auth.uid() AND public.wafra_has_role('customer'));

DROP POLICY IF EXISTS orders_select_partner ON public.orders;
CREATE POLICY orders_select_partner ON public.orders FOR SELECT TO public
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

DROP POLICY IF EXISTS orders_update_partner ON public.orders;
CREATE POLICY orders_update_partner ON public.orders FOR UPDATE TO public
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner())
  WITH CHECK (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

DROP POLICY IF EXISTS wafra_dash_partner_orders_select ON public.orders;
CREATE POLICY wafra_dash_partner_orders_select ON public.orders FOR SELECT TO authenticated
  USING (
    public.wafra_is_approved_partner()
    AND (partner_id = public.my_partner_id() OR id IN (SELECT public.wafra_partner_order_ids()))
  );

DROP POLICY IF EXISTS wafra_dash_partner_orders_update ON public.orders;
CREATE POLICY wafra_dash_partner_orders_update ON public.orders FOR UPDATE TO authenticated
  USING (
    public.wafra_is_approved_partner()
    AND (partner_id = public.my_partner_id() OR id IN (SELECT public.wafra_partner_order_ids()))
  )
  WITH CHECK (
    public.wafra_is_approved_partner()
    AND (partner_id = public.my_partner_id() OR id IN (SELECT public.wafra_partner_order_ids()))
  );

DROP POLICY IF EXISTS order_items_insert_customer ON public.order_items;
CREATE POLICY order_items_insert_customer ON public.order_items FOR INSERT TO public
  WITH CHECK (
    public.wafra_has_role('customer')
    AND EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = order_items.order_id AND o.customer_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS order_items_select_partner ON public.order_items;
CREATE POLICY order_items_select_partner ON public.order_items FOR SELECT TO public
  USING (
    public.wafra_is_approved_partner()
    AND EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = order_items.order_id AND o.partner_id = public.my_partner_id()
    )
  );

DROP POLICY IF EXISTS wafra_dash_partner_order_items_select ON public.order_items;
CREATE POLICY wafra_dash_partner_order_items_select ON public.order_items FOR SELECT TO authenticated
  USING (
    public.wafra_is_approved_partner()
    AND order_id IN (SELECT public.wafra_partner_order_ids())
  );

-- 9. donation policies -------------------------------------------------------
DROP POLICY IF EXISTS donations_insert_donor ON public.donations;
CREATE POLICY donations_insert_donor ON public.donations FOR INSERT TO public
  WITH CHECK (
    donor_user_id = auth.uid()
    AND public.wafra_can_donate()
    AND (partner_id IS NULL OR public.wafra_partner_is_verified(partner_id))
    AND (charity_id IS NULL OR public.wafra_charity_is_verified(charity_id))
  );

DROP POLICY IF EXISTS donations_select_partner ON public.donations;
CREATE POLICY donations_select_partner ON public.donations FOR SELECT TO public
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

DROP POLICY IF EXISTS donations_select_charity ON public.donations;
CREATE POLICY donations_select_charity ON public.donations FOR SELECT TO public
  USING (charity_id = public.my_charity_id() AND public.wafra_is_approved_charity());

DROP POLICY IF EXISTS donations_update_partner ON public.donations;
CREATE POLICY donations_update_partner ON public.donations FOR UPDATE TO public
  USING (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner())
  WITH CHECK (partner_id = public.my_partner_id() AND public.wafra_is_approved_partner());

DROP POLICY IF EXISTS donations_update_charity ON public.donations;
CREATE POLICY donations_update_charity ON public.donations FOR UPDATE TO public
  USING (charity_id = public.my_charity_id() AND public.wafra_is_approved_charity())
  WITH CHECK (charity_id = public.my_charity_id() AND public.wafra_is_approved_charity());

DROP POLICY IF EXISTS wafra_dash_partner_donations_select ON public.donations;
CREATE POLICY wafra_dash_partner_donations_select ON public.donations FOR SELECT TO authenticated
  USING (public.wafra_is_approved_partner() AND id IN (SELECT public.wafra_partner_donation_ids()));

DROP POLICY IF EXISTS wafra_dash_charity_donations_select ON public.donations;
CREATE POLICY wafra_dash_charity_donations_select ON public.donations FOR SELECT TO authenticated
  USING (charity_id = public.my_charity_id() AND public.wafra_is_approved_charity());

DROP POLICY IF EXISTS wafra_dash_charity_donations_update ON public.donations;
CREATE POLICY wafra_dash_charity_donations_update ON public.donations FOR UPDATE TO authenticated
  USING (charity_id = public.my_charity_id() AND public.wafra_is_approved_charity())
  WITH CHECK (charity_id = public.my_charity_id() AND public.wafra_is_approved_charity());

DROP POLICY IF EXISTS donation_items_insert_donor ON public.donation_items;
CREATE POLICY donation_items_insert_donor ON public.donation_items FOR INSERT TO public
  WITH CHECK (
    public.wafra_can_donate()
    AND EXISTS (
      SELECT 1 FROM public.donations d
      WHERE d.id = donation_items.donation_id AND d.donor_user_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS donation_items_select ON public.donation_items;
CREATE POLICY donation_items_select ON public.donation_items FOR SELECT TO public
  USING (
    EXISTS (
      SELECT 1 FROM public.donations d
      WHERE d.id = donation_items.donation_id AND d.donor_user_id = auth.uid()
    )
    OR (
      public.wafra_is_approved_partner()
      AND donation_id IN (SELECT public.wafra_partner_donation_ids())
    )
    OR (
      public.wafra_is_approved_charity()
      AND donation_id IN (SELECT public.wafra_charity_donation_ids())
    )
  );

DROP POLICY IF EXISTS wafra_dash_partner_donation_items_select ON public.donation_items;
CREATE POLICY wafra_dash_partner_donation_items_select ON public.donation_items FOR SELECT TO authenticated
  USING (
    public.wafra_is_approved_partner()
    AND donation_id IN (SELECT public.wafra_partner_donation_ids())
  );

DROP POLICY IF EXISTS wafra_dash_charity_donation_items_select ON public.donation_items;
CREATE POLICY wafra_dash_charity_donation_items_select ON public.donation_items FOR SELECT TO authenticated
  USING (
    public.wafra_is_approved_charity()
    AND donation_id IN (SELECT public.wafra_charity_donation_ids())
  );

-- 10. deliveries and payments -----------------------------------------------
DROP POLICY IF EXISTS deliveries_insert_charity ON public.deliveries;
CREATE POLICY deliveries_insert_charity ON public.deliveries FOR INSERT TO public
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

DROP POLICY IF EXISTS deliveries_select_charity ON public.deliveries;
CREATE POLICY deliveries_select_charity ON public.deliveries FOR SELECT TO public
  USING (charity_id = public.my_charity_id() AND public.wafra_is_approved_charity());

DROP POLICY IF EXISTS deliveries_update_charity ON public.deliveries;
CREATE POLICY deliveries_update_charity ON public.deliveries FOR UPDATE TO public
  USING (charity_id = public.my_charity_id() AND public.wafra_is_approved_charity())
  WITH CHECK (charity_id = public.my_charity_id() AND public.wafra_is_approved_charity());

DROP POLICY IF EXISTS wafra_dash_charity_deliveries_insert ON public.deliveries;
CREATE POLICY wafra_dash_charity_deliveries_insert ON public.deliveries FOR INSERT TO authenticated
  WITH CHECK (
    public.wafra_is_approved_charity()
    AND charity_id = public.my_charity_id()
    AND donation_id IN (SELECT public.wafra_charity_donation_ids())
  );

DROP POLICY IF EXISTS wafra_dash_charity_deliveries_select ON public.deliveries;
CREATE POLICY wafra_dash_charity_deliveries_select ON public.deliveries FOR SELECT TO authenticated
  USING (charity_id = public.my_charity_id() AND public.wafra_is_approved_charity());

DROP POLICY IF EXISTS payments_insert_customer ON public.payments;
CREATE POLICY payments_insert_customer ON public.payments FOR INSERT TO public
  WITH CHECK (
    public.wafra_has_role('customer')
    AND EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = payments.order_id AND o.customer_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS payments_select_partner ON public.payments;
CREATE POLICY payments_select_partner ON public.payments FOR SELECT TO public
  USING (
    public.wafra_is_approved_partner()
    AND EXISTS (
      SELECT 1 FROM public.orders o
      WHERE o.id = payments.order_id AND o.partner_id = public.my_partner_id()
    )
  );

DROP POLICY IF EXISTS wafra_dash_partner_payments_select ON public.payments;
CREATE POLICY wafra_dash_partner_payments_select ON public.payments FOR SELECT TO authenticated
  USING (
    public.wafra_is_approved_partner()
    AND order_id IN (SELECT public.wafra_partner_order_ids())
  );

-- 11. Grants (policies still apply) ------------------------------------------
GRANT USAGE ON SCHEMA public TO anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO anon, authenticated;

-- Status RPCs are authenticated-only (granted explicitly above).
REVOKE ALL ON FUNCTION public.wafra_set_order_status(integer, text) FROM anon;
REVOKE ALL ON FUNCTION public.wafra_set_donation_status(integer, text) FROM anon;
