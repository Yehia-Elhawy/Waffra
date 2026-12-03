-- =====================================================================
-- WAFRA — Batch B: Subscription rules, triggers, RPCs, jobs, public menu
-- Safe to run multiple times (idempotent). Never re-runs old migrations.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. Store requested auto_renew on pending subscription_payments so a
--    rejected payment never mutates business_subscriptions.
-- ---------------------------------------------------------------------

ALTER TABLE public.subscription_payments
  ADD COLUMN IF NOT EXISTS requested_auto_renew boolean NOT NULL DEFAULT false;

-- ---------------------------------------------------------------------
-- 2. wafra_check_ceiling & trigger on orders after paid status
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_check_ceiling(
  p_partner_id integer,
  p_now timestamptz DEFAULT now()
)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_jwt_role text := COALESCE(current_setting('request.jwt.claim.role', true), '');
  v_is_server boolean := (v_jwt_role = 'service_role')
                         OR (v_jwt_role = '' AND auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin'));
  v_now timestamptz := COALESCE(p_now, now());
  v_sub public.business_subscriptions%ROWTYPE;
  v_paid_orders integer := 0;
  v_paid_sales numeric := 0;
BEGIN
  IF p_partner_id IS NULL THEN
    RETURN false;
  END IF;

  IF NOT (v_is_server OR public.is_admin() OR pg_trigger_depth() > 0) THEN
    RAISE EXCEPTION 'Not authorised to check subscription ceiling' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_sub
  FROM public.business_subscriptions
  WHERE partner_id = p_partner_id
  FOR UPDATE;

  IF NOT FOUND OR v_sub.status <> 'trial' THEN
    RETURN false;
  END IF;

  SELECT
    COUNT(*)::integer,
    COALESCE(SUM(o.total_amount), 0)::numeric
  INTO v_paid_orders, v_paid_sales
  FROM public.orders o
  WHERE o.partner_id = p_partner_id
    AND o.status IN ('confirmed', 'preparing', 'ready', 'completed')
    AND o.created_at >= v_sub.counting_from
    AND o.created_at <= v_now;

  IF v_paid_orders >= 50 OR v_paid_sales >= 5000 THEN
    UPDATE public.business_subscriptions
    SET status = 'grace',
        ceiling_reached_at = COALESCE(ceiling_reached_at, v_now),
        grace_ends_at = v_now + interval '7 days'
    WHERE partner_id = p_partner_id;
    RETURN true;
  END IF;

  RETURN false;
END $$;

CREATE OR REPLACE FUNCTION public.wafra_orders_check_ceiling_trg()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
  IF NEW.status IN ('confirmed', 'preparing', 'ready', 'completed') THEN
    PERFORM public.wafra_check_ceiling(NEW.partner_id, now());
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS wafra_orders_check_ceiling ON public.orders;
CREATE TRIGGER wafra_orders_check_ceiling
  AFTER INSERT OR UPDATE OF status, total_amount ON public.orders
  FOR EACH ROW
  WHEN (NEW.status IN ('confirmed', 'preparing', 'ready', 'completed'))
  EXECUTE FUNCTION public.wafra_orders_check_ceiling_trg();

-- ---------------------------------------------------------------------
-- 3. wafra_can_receive_orders & BEFORE INSERT guard on orders
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_can_receive_orders(p_partner_id integer)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_jwt_role text := COALESCE(current_setting('request.jwt.claim.role', true), '');
  v_is_server boolean := (v_jwt_role = 'service_role')
                         OR (v_jwt_role = '' AND auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin'));
  v_status text;
BEGIN
  IF NOT (v_is_server OR auth.uid() IS NOT NULL OR pg_trigger_depth() > 0) THEN
    RAISE EXCEPTION 'Authentication required' USING ERRCODE = '42501';
  END IF;

  IF p_partner_id IS NULL THEN
    RETURN false;
  END IF;

  SELECT bs.status INTO v_status
  FROM public.business_subscriptions bs
  WHERE bs.partner_id = p_partner_id;

  IF NOT FOUND THEN
    RETURN false;
  END IF;

  RETURN v_status IN ('trial', 'grace', 'active');
END $$;

CREATE OR REPLACE FUNCTION public.wafra_orders_block_suspended_trg()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
  IF NOT public.wafra_can_receive_orders(NEW.partner_id) THEN
    RAISE EXCEPTION 'This business is not taking orders right now' USING ERRCODE = 'P0001';
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS wafra_orders_block_suspended ON public.orders;
CREATE TRIGGER wafra_orders_block_suspended
  BEFORE INSERT ON public.orders
  FOR EACH ROW
  EXECUTE FUNCTION public.wafra_orders_block_suspended_trg();

-- ---------------------------------------------------------------------
-- 4. wafra_subscribe (approved partner)
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_subscribe(
  p_plan_code text,
  p_card_brand text,
  p_card_last4 text,
  p_card_exp_month integer,
  p_card_exp_year integer,
  p_auto_renew boolean DEFAULT false,
  p_idempotency_key text DEFAULT NULL
)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_partner_id integer;
  v_plan public.subscription_plans%ROWTYPE;
  v_brand text;
  v_last4 text;
  v_now_year integer := EXTRACT(YEAR FROM now())::integer;
  v_now_month integer := EXTRACT(MONTH FROM now())::integer;
  v_discount integer := 0;
  v_amount numeric;
  v_idem text;
  v_existing_id bigint;
  v_payment_id bigint;
BEGIN
  IF NOT public.wafra_is_approved_partner() THEN
    RAISE EXCEPTION 'Approved business account required to subscribe' USING ERRCODE = '42501';
  END IF;

  v_partner_id := public.my_partner_id();
  IF v_partner_id IS NULL THEN
    RAISE EXCEPTION 'Business profile not found' USING ERRCODE = 'P0002';
  END IF;

  -- Lock subscription row to serialize concurrent subscribe calls
  PERFORM 1 FROM public.business_subscriptions WHERE partner_id = v_partner_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Subscription record not found for this business' USING ERRCODE = 'P0002';
  END IF;

  -- Idempotency check if caller supplied a key
  v_idem := NULLIF(trim(COALESCE(p_idempotency_key, '')), '');
  IF v_idem IS NOT NULL THEN
    SELECT sp.id INTO v_existing_id
    FROM public.subscription_payments sp
    WHERE sp.idempotency_key = v_idem
      AND sp.partner_id = v_partner_id;
    IF FOUND THEN
      RETURN v_existing_id;
    END IF;
  END IF;

  -- Validate plan
  SELECT * INTO v_plan
  FROM public.subscription_plans
  WHERE code = p_plan_code
    AND is_active = true;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Selected subscription plan is not available' USING ERRCODE = '22023';
  END IF;

  -- Validate card metadata only (never full card number or CVV)
  v_brand := trim(COALESCE(p_card_brand, ''));
  IF length(v_brand) < 2 OR length(v_brand) > 30 THEN
    RAISE EXCEPTION 'Valid card brand is required' USING ERRCODE = '22023';
  END IF;

  v_last4 := trim(COALESCE(p_card_last4, ''));
  IF v_last4 !~ '^[0-9]{4}$' THEN
    RAISE EXCEPTION 'Card last 4 digits must be exactly 4 digits' USING ERRCODE = '22023';
  END IF;

  IF p_card_exp_month IS NULL OR p_card_exp_month < 1 OR p_card_exp_month > 12 THEN
    RAISE EXCEPTION 'Card expiry month must be between 1 and 12' USING ERRCODE = '22023';
  END IF;

  IF p_card_exp_year IS NULL
     OR p_card_exp_year < v_now_year
     OR (p_card_exp_year = v_now_year AND p_card_exp_month < v_now_month) THEN
    RAISE EXCEPTION 'Card expiry date cannot be in the past' USING ERRCODE = '22023';
  END IF;

  -- Pro plans require an approved Pro application
  IF v_plan.tier = 'pro' THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.pro_applications pa
      WHERE pa.partner_id = v_partner_id
        AND pa.status = 'approved'
    ) THEN
      RAISE EXCEPTION 'An approved Pro application is required before subscribing to Pro' USING ERRCODE = '42501';
    END IF;
  END IF;

  -- Only one pending payment at a time per business
  IF EXISTS (
    SELECT 1 FROM public.subscription_payments sp
    WHERE sp.partner_id = v_partner_id
      AND sp.status = 'pending'
  ) THEN
    RAISE EXCEPTION 'You already have a pending subscription payment awaiting admin confirmation' USING ERRCODE = '23505';
  END IF;

  -- Server-side pricing & Pro donation discount
  IF v_plan.tier = 'pro' THEN
    v_discount := public.wafra_pro_discount(v_partner_id, now());
  ELSE
    v_discount := 0;
  END IF;

  v_amount := ROUND(v_plan.price_egp * (100 - v_discount) / 100.0, 2);
  IF v_idem IS NULL THEN
    v_idem := 'sub:' || v_partner_id::text || ':' || v_plan.code || ':' || gen_random_uuid()::text;
  END IF;

  INSERT INTO public.subscription_payments (
    partner_id,
    plan_code,
    kind,
    base_price_egp,
    discount_percent,
    amount_egp,
    status,
    method,
    card_brand,
    card_last4,
    card_exp_month,
    card_exp_year,
    requested_auto_renew,
    idempotency_key
  )
  VALUES (
    v_partner_id,
    v_plan.code,
    'initial',
    v_plan.price_egp,
    v_discount,
    v_amount,
    'pending',
    'card_demo',
    v_brand,
    v_last4,
    p_card_exp_month,
    p_card_exp_year,
    COALESCE(p_auto_renew, false),
    v_idem
  )
  RETURNING id INTO v_payment_id;

  RETURN v_payment_id;
END $$;

-- ---------------------------------------------------------------------
-- 5. wafra_confirm_subscription_payment (admin only)
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_confirm_subscription_payment(
  p_payment_id bigint,
  p_approve boolean,
  p_note text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_pay public.subscription_payments%ROWTYPE;
  v_sub public.business_subscriptions%ROWTYPE;
  v_plan public.subscription_plans%ROWTYPE;
  v_period_start timestamptz;
  v_period_end timestamptz;
  v_note text := NULLIF(trim(COALESCE(p_note, '')), '');
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can confirm subscription payments' USING ERRCODE = '42501';
  END IF;

  IF p_approve IS NULL THEN
    RAISE EXCEPTION 'Approval decision is required' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_pay
  FROM public.subscription_payments
  WHERE id = p_payment_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Subscription payment not found' USING ERRCODE = 'P0002';
  END IF;

  IF v_pay.status <> 'pending' THEN
    RAISE EXCEPTION 'Only pending subscription payments can be confirmed or rejected' USING ERRCODE = '22023';
  END IF;

  IF NOT p_approve THEN
    UPDATE public.subscription_payments
    SET status = 'failed',
        confirmed_by = auth.uid(),
        confirmed_at = now(),
        note = COALESCE(v_note, note)
    WHERE id = p_payment_id;
    RETURN;
  END IF;

  SELECT * INTO v_sub
  FROM public.business_subscriptions
  WHERE partner_id = v_pay.partner_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Business subscription record not found' USING ERRCODE = 'P0002';
  END IF;

  SELECT * INTO v_plan
  FROM public.subscription_plans
  WHERE code = v_pay.plan_code;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Subscription plan not found' USING ERRCODE = 'P0002';
  END IF;

  IF v_plan.tier = 'pro' AND NOT EXISTS (
    SELECT 1 FROM public.pro_applications pa
    WHERE pa.partner_id = v_pay.partner_id
      AND pa.status = 'approved'
  ) THEN
    RAISE EXCEPTION 'Cannot approve Pro payment without an approved Pro application' USING ERRCODE = '42501';
  END IF;

  IF v_sub.status = 'active' AND v_sub.current_period_end IS NOT NULL AND v_sub.current_period_end > now() THEN
    v_period_start := v_sub.current_period_end;
  ELSE
    v_period_start := now();
  END IF;

  IF v_plan.period = 'year' THEN
    v_period_end := v_period_start + interval '1 year';
  ELSE
    v_period_end := v_period_start + interval '1 month';
  END IF;

  UPDATE public.subscription_payments
  SET status = 'paid',
      period_start = v_period_start,
      period_end = v_period_end,
      confirmed_by = auth.uid(),
      confirmed_at = now(),
      note = COALESCE(v_note, note)
  WHERE id = p_payment_id;

  UPDATE public.business_subscriptions
  SET status = 'active',
      plan_code = v_pay.plan_code,
      current_period_start = v_period_start,
      current_period_end = v_period_end,
      grace_ends_at = NULL,
      auto_renew = COALESCE(v_pay.requested_auto_renew, false),
      card_brand = v_pay.card_brand,
      card_last4 = v_pay.card_last4,
      card_exp_month = v_pay.card_exp_month,
      card_exp_year = v_pay.card_exp_year,
      pro_discount_percent = v_pay.discount_percent
  WHERE partner_id = v_pay.partner_id;
END $$;

-- ---------------------------------------------------------------------
-- 6. wafra_set_auto_renew (approved partner)
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_set_auto_renew(p_enabled boolean)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_partner_id integer;
  v_sub public.business_subscriptions%ROWTYPE;
BEGIN
  IF NOT public.wafra_is_approved_partner() THEN
    RAISE EXCEPTION 'Approved business account required' USING ERRCODE = '42501';
  END IF;

  IF p_enabled IS NULL THEN
    RAISE EXCEPTION 'Auto-renew setting is required' USING ERRCODE = '22023';
  END IF;

  v_partner_id := public.my_partner_id();

  SELECT * INTO v_sub
  FROM public.business_subscriptions
  WHERE partner_id = v_partner_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Subscription record not found' USING ERRCODE = 'P0002';
  END IF;

  IF p_enabled AND (v_sub.card_last4 IS NULL OR v_sub.card_exp_month IS NULL OR v_sub.card_exp_year IS NULL) THEN
    RAISE EXCEPTION 'A saved card is required before enabling auto-renew' USING ERRCODE = '22023';
  END IF;

  UPDATE public.business_subscriptions
  SET auto_renew = p_enabled
  WHERE partner_id = v_partner_id;
END $$;

-- ---------------------------------------------------------------------
-- 7. Pro application RPCs
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_apply_for_pro(p_message text DEFAULT NULL)
RETURNS bigint
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_partner_id integer;
  v_meals integer := 0;
  v_app_id bigint;
BEGIN
  IF NOT public.wafra_is_approved_partner() THEN
    RAISE EXCEPTION 'Approved business account required to apply for Pro' USING ERRCODE = '42501';
  END IF;

  v_partner_id := public.my_partner_id();

  IF EXISTS (
    SELECT 1 FROM public.pro_applications pa
    WHERE pa.partner_id = v_partner_id
      AND pa.status IN ('pending', 'approved')
  ) THEN
    RAISE EXCEPTION 'You already have an active or approved Pro application' USING ERRCODE = '23505';
  END IF;

  SELECT u.surplus_meals_3m INTO v_meals
  FROM public.wafra_partner_usage(v_partner_id, now()) u;

  INSERT INTO public.pro_applications (
    partner_id,
    status,
    message,
    surplus_meals_3m
  )
  VALUES (
    v_partner_id,
    'pending',
    NULLIF(trim(COALESCE(p_message, '')), ''),
    COALESCE(v_meals, 0)
  )
  RETURNING id INTO v_app_id;

  RETURN v_app_id;
END $$;

CREATE OR REPLACE FUNCTION public.wafra_withdraw_pro_application()
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_partner_id integer;
BEGIN
  IF NOT public.wafra_is_approved_partner() THEN
    RAISE EXCEPTION 'Approved business account required' USING ERRCODE = '42501';
  END IF;

  v_partner_id := public.my_partner_id();

  UPDATE public.pro_applications
  SET status = 'withdrawn'
  WHERE partner_id = v_partner_id
    AND status IN ('pending', 'approved');

  IF NOT FOUND THEN
    RAISE EXCEPTION 'No active Pro application found to withdraw' USING ERRCODE = 'P0002';
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.wafra_review_pro_application(
  p_id bigint,
  p_approve boolean,
  p_note text DEFAULT NULL,
  p_campaign_status text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_app public.pro_applications%ROWTYPE;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can review Pro applications' USING ERRCODE = '42501';
  END IF;

  IF p_approve IS NULL THEN
    RAISE EXCEPTION 'Approval decision is required' USING ERRCODE = '22023';
  END IF;

  IF p_campaign_status IS NOT NULL
     AND p_campaign_status NOT IN ('not_started', 'planned', 'running', 'done') THEN
    RAISE EXCEPTION 'Invalid campaign status' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_app
  FROM public.pro_applications
  WHERE id = p_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Pro application not found' USING ERRCODE = 'P0002';
  END IF;

  IF p_approve AND v_app.status <> 'pending' THEN
    RAISE EXCEPTION 'Only pending Pro applications can be approved' USING ERRCODE = '22023';
  END IF;

  IF NOT p_approve AND v_app.status NOT IN ('pending', 'approved') THEN
    RAISE EXCEPTION 'Only pending or approved Pro applications can be rejected' USING ERRCODE = '22023';
  END IF;

  UPDATE public.pro_applications
  SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
      reviewed_by = auth.uid(),
      reviewed_at = now(),
      review_note = COALESCE(NULLIF(trim(COALESCE(p_note, '')), ''), review_note),
      campaign_status = COALESCE(p_campaign_status, campaign_status)
  WHERE id = p_id;
END $$;

CREATE OR REPLACE FUNCTION public.wafra_set_campaign_status(
  p_id bigint,
  p_status text
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can update campaign status' USING ERRCODE = '42501';
  END IF;

  IF p_status IS NULL OR p_status NOT IN ('not_started', 'planned', 'running', 'done') THEN
    RAISE EXCEPTION 'Invalid campaign status' USING ERRCODE = '22023';
  END IF;

  UPDATE public.pro_applications
  SET campaign_status = p_status
  WHERE id = p_id
    AND status = 'approved';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Approved Pro application not found' USING ERRCODE = 'P0002';
  END IF;
END $$;

-- ---------------------------------------------------------------------
-- 8. wafra_admin_extend_grace (admin only)
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_admin_extend_grace(
  p_partner_id integer,
  p_days integer,
  p_note text DEFAULT NULL
)
RETURNS timestamptz
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_sub public.business_subscriptions%ROWTYPE;
  v_base timestamptz;
  v_new_end timestamptz;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can extend grace periods' USING ERRCODE = '42501';
  END IF;

  IF p_partner_id IS NULL THEN
    RAISE EXCEPTION 'Partner id is required' USING ERRCODE = '22023';
  END IF;

  IF p_days IS NULL OR p_days < 1 OR p_days > 365 THEN
    RAISE EXCEPTION 'Extension days must be between 1 and 365' USING ERRCODE = '22023';
  END IF;

  SELECT * INTO v_sub
  FROM public.business_subscriptions
  WHERE partner_id = p_partner_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Subscription record not found for this business' USING ERRCODE = 'P0002';
  END IF;

  IF v_sub.status NOT IN ('grace', 'suspended') THEN
    RAISE EXCEPTION 'Grace extension applies only to grace or suspended businesses' USING ERRCODE = '22023';
  END IF;

  v_base := GREATEST(now(), COALESCE(v_sub.grace_ends_at, now()));
  v_new_end := v_base + make_interval(days => p_days);

  UPDATE public.business_subscriptions
  SET status = 'grace',
      grace_ends_at = v_new_end
  WHERE partner_id = p_partner_id;

  RETURN v_new_end;
END $$;

-- ---------------------------------------------------------------------
-- 9. wafra_run_subscription_jobs & wafra_admin_run_jobs
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_run_subscription_jobs(
  p_now timestamptz DEFAULT now()
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_jwt_role text := COALESCE(current_setting('request.jwt.claim.role', true), '');
  v_is_server boolean := (v_jwt_role = 'service_role')
                         OR (v_jwt_role = '' AND auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin'));
  v_now timestamptz := COALESCE(p_now, now());
  v_now_year integer := EXTRACT(YEAR FROM v_now)::integer;
  v_now_month integer := EXTRACT(MONTH FROM v_now)::integer;
  v_suspended_count integer := 0;
  v_renewed_count integer := 0;
  v_grace_count integer := 0;
  v_sub public.business_subscriptions%ROWTYPE;
  v_plan public.subscription_plans%ROWTYPE;
  v_plan_found boolean;
  v_has_valid_card boolean;
  v_pro_ok boolean;
  v_idem text;
  v_disc integer;
  v_amt numeric;
  v_new_start timestamptz;
  v_new_end timestamptz;
  v_inserted_id bigint;
BEGIN
  IF NOT (v_is_server OR public.is_admin()) THEN
    RAISE EXCEPTION 'Only admins or scheduled jobs can run subscription checks' USING ERRCODE = '42501';
  END IF;

  -- Step 1: Expire grace periods -> suspended
  UPDATE public.business_subscriptions
  SET status = 'suspended'
  WHERE status = 'grace'
    AND grace_ends_at IS NOT NULL
    AND grace_ends_at <= v_now;
  GET DIAGNOSTICS v_suspended_count = ROW_COUNT;

  -- Step 2: Process active subscriptions whose period has ended
  FOR v_sub IN
    SELECT *
    FROM public.business_subscriptions
    WHERE status = 'active'
      AND current_period_end IS NOT NULL
      AND current_period_end <= v_now
    FOR UPDATE
  LOOP
    SELECT * INTO v_plan
    FROM public.subscription_plans
    WHERE code = v_sub.plan_code;
    v_plan_found := FOUND;

    v_has_valid_card := (
      v_sub.card_last4 IS NOT NULL
      AND v_sub.card_exp_month IS NOT NULL
      AND v_sub.card_exp_year IS NOT NULL
      AND (
        v_sub.card_exp_year > v_now_year
        OR (v_sub.card_exp_year = v_now_year AND v_sub.card_exp_month >= v_now_month)
      )
    );

    v_pro_ok := true;
    IF v_plan_found AND v_plan.tier = 'pro' THEN
      SELECT EXISTS (
        SELECT 1 FROM public.pro_applications pa
        WHERE pa.partner_id = v_sub.partner_id
          AND pa.status = 'approved'
      ) INTO v_pro_ok;
    END IF;

    IF v_plan_found AND v_plan.is_active AND v_sub.auto_renew AND v_has_valid_card AND v_pro_ok THEN
      v_idem := v_sub.partner_id::text || ':' || to_char(v_sub.current_period_end AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
      v_disc := CASE WHEN v_plan.tier = 'pro' THEN public.wafra_pro_discount(v_sub.partner_id, v_now) ELSE 0 END;
      v_amt := ROUND(v_plan.price_egp * (100 - v_disc) / 100.0, 2);
      v_new_start := v_sub.current_period_end;
      v_new_end := CASE WHEN v_plan.period = 'year' THEN v_new_start + interval '1 year' ELSE v_new_start + interval '1 month' END;

      v_inserted_id := NULL;
      INSERT INTO public.subscription_payments (
        partner_id,
        plan_code,
        kind,
        base_price_egp,
        discount_percent,
        amount_egp,
        status,
        method,
        card_brand,
        card_last4,
        card_exp_month,
        card_exp_year,
        period_start,
        period_end,
        confirmed_at,
        requested_auto_renew,
        note,
        idempotency_key
      )
      VALUES (
        v_sub.partner_id,
        v_plan.code,
        'renewal',
        v_plan.price_egp,
        v_disc,
        v_amt,
        'paid',
        'card_demo_auto',
        v_sub.card_brand,
        v_sub.card_last4,
        v_sub.card_exp_month,
        v_sub.card_exp_year,
        v_new_start,
        v_new_end,
        v_now,
        true,
        'Automatic simulated renewal',
        v_idem
      )
      ON CONFLICT (idempotency_key) DO NOTHING
      RETURNING id INTO v_inserted_id;

      UPDATE public.business_subscriptions
      SET current_period_start = v_new_start,
          current_period_end = v_new_end,
          pro_discount_percent = v_disc,
          grace_ends_at = NULL
      WHERE partner_id = v_sub.partner_id;

      IF v_inserted_id IS NOT NULL THEN
        v_renewed_count := v_renewed_count + 1;
      END IF;
    ELSE
      UPDATE public.business_subscriptions
      SET status = 'grace',
          grace_ends_at = v_now + interval '7 days'
      WHERE partner_id = v_sub.partner_id;
      v_grace_count := v_grace_count + 1;
    END IF;
  END LOOP;

  RETURN jsonb_build_object(
    'ran_at', v_now,
    'suspended', v_suspended_count,
    'renewed', v_renewed_count,
    'moved_to_grace', v_grace_count
  );
END $$;

CREATE OR REPLACE FUNCTION public.wafra_admin_run_jobs()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can run subscription jobs' USING ERRCODE = '42501';
  END IF;
  RETURN public.wafra_run_subscription_jobs(now());
END $$;

-- ---------------------------------------------------------------------
-- 10. Update wafra_public_menu() and wafra_public_partners()
--     Exclude suspended businesses, expose is_pro, sort Pro first while
--     preserving existing columns and tie-break order.
-- ---------------------------------------------------------------------

DROP FUNCTION IF EXISTS public.wafra_public_menu();
CREATE OR REPLACE FUNCTION public.wafra_public_menu()
RETURNS TABLE(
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
  is_verified boolean,
  is_pro boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  WITH ranked AS (
    SELECT
      m.id,
      m.partner_id,
      m.name::text,
      m.description::text,
      m.price,
      m.image_url,
      m.stock_quantity,
      m.is_available,
      p.business_name::text,
      p.city::text,
      p.is_verified,
      COALESCE(bs.status = 'active' AND sp.tier = 'pro', false) AS is_pro,
      ROW_NUMBER() OVER (PARTITION BY m.partner_id ORDER BY m.id DESC) AS partner_slot
    FROM public.menu_items m
    JOIN public.partners p ON p.id = m.partner_id
    LEFT JOIN public.business_subscriptions bs ON bs.partner_id = p.id
    LEFT JOIN public.subscription_plans sp ON sp.code = bs.plan_code
    WHERE m.is_available = true
      AND p.is_verified = true
      AND COALESCE(bs.status, 'trial') <> 'suspended'
  )
  SELECT
    r.id,
    r.partner_id,
    r.name,
    r.description,
    r.price,
    r.image_url,
    r.stock_quantity,
    r.is_available,
    r.business_name,
    r.city,
    r.is_verified,
    r.is_pro
  FROM ranked r
  ORDER BY r.is_pro DESC, r.partner_slot ASC, r.id DESC;
$$;

DROP FUNCTION IF EXISTS public.wafra_public_partners();
CREATE OR REPLACE FUNCTION public.wafra_public_partners()
RETURNS TABLE(
  id integer,
  business_name text,
  business_type text,
  business_category text,
  city text,
  logo_url text,
  available_count bigint,
  is_pro boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
  SELECT
    p.id,
    p.business_name::text,
    p.business_type::text,
    p.business_category::text,
    p.city::text,
    p.logo_url,
    COUNT(m.id)::bigint AS available_count,
    COALESCE(bs.status = 'active' AND sp.tier = 'pro', false) AS is_pro
  FROM public.partners p
  JOIN public.menu_items m ON m.partner_id = p.id AND m.is_available = true
  LEFT JOIN public.business_subscriptions bs ON bs.partner_id = p.id
  LEFT JOIN public.subscription_plans sp ON sp.code = bs.plan_code
  WHERE p.is_verified = true
    AND COALESCE(bs.status, 'trial') <> 'suspended'
  GROUP BY p.id, p.business_name, p.business_type, p.business_category, p.city, p.logo_url, bs.status, sp.tier
  ORDER BY COALESCE(bs.status = 'active' AND sp.tier = 'pro', false) DESC, COUNT(m.id) DESC, p.business_name ASC;
$$;

-- ---------------------------------------------------------------------
-- 11. Function grants (strictly revoked from PUBLIC & anon except
--     wafra_public_menu and wafra_public_partners)
-- ---------------------------------------------------------------------

REVOKE ALL ON FUNCTION public.wafra_orders_check_ceiling_trg() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wafra_orders_block_suspended_trg() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.wafra_check_ceiling(integer, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_check_ceiling(integer, timestamptz) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_can_receive_orders(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_can_receive_orders(integer) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_subscribe(text, text, text, integer, integer, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_subscribe(text, text, text, integer, integer, boolean, text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_confirm_subscription_payment(bigint, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_confirm_subscription_payment(bigint, boolean, text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_set_auto_renew(boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_set_auto_renew(boolean) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_apply_for_pro(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_apply_for_pro(text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_withdraw_pro_application() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_withdraw_pro_application() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_review_pro_application(bigint, boolean, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_review_pro_application(bigint, boolean, text, text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_set_campaign_status(bigint, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_set_campaign_status(bigint, text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_admin_extend_grace(integer, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_admin_extend_grace(integer, integer, text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_run_subscription_jobs(timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_run_subscription_jobs(timestamptz) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_admin_run_jobs() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_admin_run_jobs() TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_public_menu() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.wafra_public_menu() TO anon, authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_public_partners() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.wafra_public_partners() TO anon, authenticated, service_role;

-- ---------------------------------------------------------------------
-- 12. Enable pg_cron and schedule daily subscription job at 02:00 UTC
-- ---------------------------------------------------------------------

DO $$
DECLARE
  v_job_id bigint;
BEGIN
  CREATE EXTENSION IF NOT EXISTS pg_cron;

  FOR v_job_id IN
    SELECT jobid FROM cron.job WHERE jobname = 'wafra-subscription-daily'
  LOOP
    PERFORM cron.unschedule(v_job_id);
  END LOOP;

  PERFORM cron.schedule(
    'wafra-subscription-daily',
    '0 2 * * *',
    'SELECT public.wafra_run_subscription_jobs();'
  );
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE 'pg_cron could not be configured automatically: %', SQLERRM;
END $$;
