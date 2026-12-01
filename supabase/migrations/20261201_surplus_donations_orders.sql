-- ═══════════════════════════════════════════════════════════════════
-- WAFRA — Partner surplus donations, open charity pool & order status simplification
-- Safe to re-run. No service-role key is exposed to the client.
-- ═══════════════════════════════════════════════════════════════════

-- 1. Partner surplus donation creation (atomic bulk + optional stock deduction)
CREATE OR REPLACE FUNCTION public.wafra_create_partner_donation(
  p_charity_id integer,
  p_items jsonb,
  p_deduct_stock boolean DEFAULT false
)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_partner_id integer;
  v_donation_id integer;
  v_rec record;
  v_stock integer;
BEGIN
  IF NOT public.wafra_is_approved_partner() THEN
    RAISE EXCEPTION 'Approved partner account required' USING ERRCODE = '42501';
  END IF;

  v_partner_id := public.my_partner_id()::integer;
  IF v_partner_id IS NULL THEN
    RAISE EXCEPTION 'Partner profile not found' USING ERRCODE = 'P0002';
  END IF;

  IF p_charity_id IS NOT NULL AND NOT public.wafra_charity_is_verified(p_charity_id) THEN
    RAISE EXCEPTION 'Selected charity is not verified' USING ERRCODE = '22023';
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Add at least one menu item to donate' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.donations (donor_user_id, donor_type, partner_id, charity_id, status)
  VALUES (
    auth.uid(),
    'partner'::public.donor_type,
    v_partner_id,
    p_charity_id,
    'pending'::public.donation_status
  )
  RETURNING id INTO v_donation_id;

  FOR v_rec IN
    SELECT (elem->>'menu_item_id')::integer AS menu_item_id,
           SUM((elem->>'quantity')::integer)::integer AS quantity
    FROM jsonb_array_elements(p_items) AS elem
    GROUP BY (elem->>'menu_item_id')::integer
    ORDER BY (elem->>'menu_item_id')::integer
  LOOP
    IF v_rec.menu_item_id IS NULL OR v_rec.quantity IS NULL OR v_rec.quantity < 1 THEN
      RAISE EXCEPTION 'Each donated item must have a valid quantity of at least 1' USING ERRCODE = '22023';
    END IF;

    SELECT m.stock_quantity INTO v_stock
    FROM public.menu_items m
    WHERE m.id = v_rec.menu_item_id AND m.partner_id = v_partner_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Menu item % does not belong to your business', v_rec.menu_item_id USING ERRCODE = '42501';
    END IF;

    IF COALESCE(p_deduct_stock, false) THEN
      IF COALESCE(v_stock, 0) < v_rec.quantity THEN
        RAISE EXCEPTION 'Not enough menu stock for item #% (available: %)', v_rec.menu_item_id, COALESCE(v_stock, 0) USING ERRCODE = '22023';
      END IF;

      UPDATE public.menu_items
      SET stock_quantity = COALESCE(stock_quantity, 0) - v_rec.quantity
      WHERE id = v_rec.menu_item_id AND partner_id = v_partner_id;
    END IF;

    INSERT INTO public.donation_items (donation_id, menu_item_id, quantity)
    VALUES (v_donation_id, v_rec.menu_item_id, v_rec.quantity);
  END LOOP;

  RETURN v_donation_id;
END $$;

-- 2. Charity claims an open ("Let Wafra / any charity choose") donation
CREATE OR REPLACE FUNCTION public.wafra_claim_open_donation(p_donation_id integer)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_charity_id integer;
  v_existing_charity integer;
  v_status public.donation_status;
BEGIN
  IF NOT public.wafra_is_approved_charity() THEN
    RAISE EXCEPTION 'Approved charity account required' USING ERRCODE = '42501';
  END IF;

  v_charity_id := public.my_charity_id()::integer;
  IF v_charity_id IS NULL THEN
    RAISE EXCEPTION 'Charity profile not found' USING ERRCODE = 'P0002';
  END IF;

  SELECT d.charity_id, d.status INTO v_existing_charity, v_status
  FROM public.donations d
  WHERE d.id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation not found' USING ERRCODE = 'P0002';
  END IF;

  IF v_existing_charity IS NOT NULL OR v_status <> 'pending' THEN
    RAISE EXCEPTION 'This donation has already been claimed or assigned' USING ERRCODE = '22023';
  END IF;

  UPDATE public.donations
  SET charity_id = v_charity_id,
      status = 'accepted'::public.donation_status
  WHERE id = p_donation_id;
END $$;

-- 3. Website admin assigns a verified charity to an unassigned pending donation
CREATE OR REPLACE FUNCTION public.wafra_assign_donation_charity(p_donation_id integer, p_charity_id integer)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_status public.donation_status;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can assign charities' USING ERRCODE = '42501';
  END IF;

  IF p_charity_id IS NULL OR NOT public.wafra_charity_is_verified(p_charity_id) THEN
    RAISE EXCEPTION 'Choose a verified charity' USING ERRCODE = '22023';
  END IF;

  SELECT d.status INTO v_status
  FROM public.donations d
  WHERE d.id = p_donation_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Donation not found' USING ERRCODE = 'P0002';
  END IF;

  IF v_status <> 'pending' THEN
    RAISE EXCEPTION 'Only pending donations can be assigned' USING ERRCODE = '22023';
  END IF;

  UPDATE public.donations
  SET charity_id = p_charity_id
  WHERE id = p_donation_id;
END $$;

-- 4. Simplified partner order status transitions: confirmed -> completed | cancelled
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
  FROM public.orders o
  WHERE o.id = p_order_id
    AND (o.partner_id = v_partner_id OR o.id IN (SELECT public.wafra_partner_order_ids()));

  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found' USING ERRCODE = 'P0002'; END IF;

  IF NOT (v_current IN ('confirmed', 'preparing', 'ready') AND p_status IN ('completed', 'cancelled')) THEN
    RAISE EXCEPTION 'Invalid order status transition' USING ERRCODE = '22023';
  END IF;

  UPDATE public.orders SET status = p_status::public.order_status
  WHERE id = p_order_id;
END $$;

-- 5. RLS updates for open pool visibility & partner delivery timestamps
DROP POLICY IF EXISTS wafra_donations_select ON public.donations;
CREATE POLICY wafra_donations_select ON public.donations FOR SELECT TO authenticated
  USING (
    donor_user_id = auth.uid()
    OR public.is_admin()
    OR (
      public.wafra_is_approved_partner()
      AND (partner_id = public.my_partner_id() OR id IN (SELECT public.wafra_partner_donation_ids()))
    )
    OR (
      public.wafra_is_approved_charity()
      AND (charity_id = public.my_charity_id() OR (charity_id IS NULL AND status = 'pending'))
    )
  );

DROP POLICY IF EXISTS wafra_donation_items_select ON public.donation_items;
CREATE POLICY wafra_donation_items_select ON public.donation_items FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR EXISTS (
      SELECT 1 FROM public.donations d
      WHERE d.id = donation_items.donation_id AND d.donor_user_id = auth.uid()
    )
    OR (
      public.wafra_is_approved_partner()
      AND (
        donation_id IN (SELECT public.wafra_partner_donation_ids())
        OR EXISTS (
          SELECT 1 FROM public.donations d
          WHERE d.id = donation_items.donation_id AND d.partner_id = public.my_partner_id()
        )
      )
    )
    OR (
      public.wafra_is_approved_charity()
      AND (
        donation_id IN (SELECT public.wafra_charity_donation_ids())
        OR EXISTS (
          SELECT 1 FROM public.donations d
          WHERE d.id = donation_items.donation_id AND d.charity_id IS NULL AND d.status = 'pending'
        )
      )
    )
  );

DROP POLICY IF EXISTS wafra_deliveries_select ON public.deliveries;
CREATE POLICY wafra_deliveries_select ON public.deliveries FOR SELECT TO authenticated
  USING (
    public.is_admin()
    OR (public.wafra_is_approved_charity() AND charity_id = public.my_charity_id())
    OR (
      public.wafra_is_approved_partner()
      AND EXISTS (
        SELECT 1 FROM public.donations d
        WHERE d.id = deliveries.donation_id AND d.partner_id = public.my_partner_id()
      )
    )
  );

-- 6. Function grants
REVOKE ALL ON FUNCTION public.wafra_create_partner_donation(integer, jsonb, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_create_partner_donation(integer, jsonb, boolean) TO authenticated;

REVOKE ALL ON FUNCTION public.wafra_claim_open_donation(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_claim_open_donation(integer) TO authenticated;

REVOKE ALL ON FUNCTION public.wafra_assign_donation_charity(integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_assign_donation_charity(integer, integer) TO authenticated;

REVOKE ALL ON FUNCTION public.wafra_set_order_status(integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_set_order_status(integer, text) TO authenticated, service_role;
