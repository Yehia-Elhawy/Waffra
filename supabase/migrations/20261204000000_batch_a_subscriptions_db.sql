-- =====================================================================
-- WAFRA — Batch A: Subscription tables, RLS, triggers, usage & discount
-- Safe to run multiple times (idempotent). Never re-runs old migrations.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. subscription_plans
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.subscription_plans (
  code text PRIMARY KEY,
  tier text NOT NULL CHECK (tier IN ('normal', 'pro')),
  period text NOT NULL CHECK (period IN ('month', 'year')),
  price_egp numeric NOT NULL CHECK (price_egp >= 0),
  is_active boolean NOT NULL DEFAULT true
);

INSERT INTO public.subscription_plans (code, tier, period, price_egp, is_active)
VALUES
  ('normal_monthly', 'normal', 'month', 500, true),
  ('normal_yearly',  'normal', 'year',  5000, true),
  ('pro_monthly',    'pro',    'month', 1500, true),
  ('pro_yearly',     'pro',    'year',  15000, true)
ON CONFLICT (code) DO UPDATE
  SET tier      = EXCLUDED.tier,
      period    = EXCLUDED.period,
      price_egp = EXCLUDED.price_egp,
      is_active = EXCLUDED.is_active;

-- ---------------------------------------------------------------------
-- 2. business_subscriptions
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.business_subscriptions (
  partner_id integer PRIMARY KEY REFERENCES public.partners(id) ON DELETE CASCADE,
  status text NOT NULL DEFAULT 'trial' CHECK (status IN ('trial', 'grace', 'suspended', 'active')),
  plan_code text REFERENCES public.subscription_plans(code),
  counting_from timestamptz NOT NULL DEFAULT now(),
  ceiling_reached_at timestamptz,
  grace_ends_at timestamptz,
  current_period_start timestamptz,
  current_period_end timestamptz,
  auto_renew boolean NOT NULL DEFAULT false,
  card_brand text,
  card_last4 text CHECK (card_last4 IS NULL OR card_last4 ~ '^[0-9]{4}$'),
  card_exp_month integer CHECK (card_exp_month IS NULL OR (card_exp_month >= 1 AND card_exp_month <= 12)),
  card_exp_year integer CHECK (card_exp_year IS NULL OR card_exp_year >= 2024),
  pro_discount_percent integer NOT NULL DEFAULT 0 CHECK (pro_discount_percent >= 0 AND pro_discount_percent <= 50),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS business_subscriptions_status_idx
  ON public.business_subscriptions (status);

-- Backfill every existing partner at launch with trial + counting_from = now()
INSERT INTO public.business_subscriptions (partner_id, status, counting_from)
SELECT p.id, 'trial', now()
FROM public.partners p
ON CONFLICT (partner_id) DO NOTHING;

-- Trigger on partners INSERT to initialize trial subscription for new partners
CREATE OR REPLACE FUNCTION public.wafra_init_partner_subscription()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
BEGIN
  INSERT INTO public.business_subscriptions (partner_id, status, counting_from)
  VALUES (NEW.id, 'trial', now())
  ON CONFLICT (partner_id) DO NOTHING;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS wafra_init_partner_subscription ON public.partners;
CREATE TRIGGER wafra_init_partner_subscription
  AFTER INSERT ON public.partners
  FOR EACH ROW
  EXECUTE FUNCTION public.wafra_init_partner_subscription();

-- ---------------------------------------------------------------------
-- 3. subscription_payments
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.subscription_payments (
  id bigserial PRIMARY KEY,
  partner_id integer NOT NULL REFERENCES public.partners(id) ON DELETE CASCADE,
  plan_code text NOT NULL REFERENCES public.subscription_plans(code),
  kind text NOT NULL CHECK (kind IN ('initial', 'renewal')),
  base_price_egp numeric NOT NULL CHECK (base_price_egp >= 0),
  discount_percent integer NOT NULL DEFAULT 0 CHECK (discount_percent >= 0 AND discount_percent <= 50),
  amount_egp numeric NOT NULL CHECK (amount_egp >= 0),
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'paid', 'failed', 'refunded')),
  method text NOT NULL CHECK (method IN ('card_demo', 'card_demo_auto')),
  card_brand text,
  card_last4 text CHECK (card_last4 IS NULL OR card_last4 ~ '^[0-9]{4}$'),
  card_exp_month integer CHECK (card_exp_month IS NULL OR (card_exp_month >= 1 AND card_exp_month <= 12)),
  card_exp_year integer CHECK (card_exp_year IS NULL OR card_exp_year >= 2024),
  period_start timestamptz,
  period_end timestamptz,
  confirmed_by uuid REFERENCES public.users(id),
  confirmed_at timestamptz,
  note text,
  idempotency_key text UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS subscription_payments_partner_created_idx
  ON public.subscription_payments (partner_id, created_at DESC);
CREATE INDEX IF NOT EXISTS subscription_payments_status_idx
  ON public.subscription_payments (status);

-- ---------------------------------------------------------------------
-- 4. pro_applications
-- ---------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.pro_applications (
  id bigserial PRIMARY KEY,
  partner_id integer NOT NULL REFERENCES public.partners(id) ON DELETE CASCADE,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'approved', 'rejected', 'withdrawn')),
  message text,
  surplus_meals_3m integer NOT NULL DEFAULT 0 CHECK (surplus_meals_3m >= 0),
  reviewed_by uuid REFERENCES public.users(id),
  reviewed_at timestamptz,
  review_note text,
  campaign_status text NOT NULL DEFAULT 'not_started' CHECK (campaign_status IN ('not_started', 'planned', 'running', 'done')),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS pro_applications_one_active_uidx
  ON public.pro_applications (partner_id)
  WHERE status IN ('pending', 'approved');

CREATE INDEX IF NOT EXISTS pro_applications_status_created_idx
  ON public.pro_applications (status, created_at DESC);

-- ---------------------------------------------------------------------
-- 5. RLS & Grants on all 4 subscription tables
--    No INSERT/UPDATE/DELETE policies for clients; only RPCs write.
-- ---------------------------------------------------------------------

ALTER TABLE public.subscription_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.business_subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.subscription_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.pro_applications ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS wafra_subscription_plans_select ON public.subscription_plans;
CREATE POLICY wafra_subscription_plans_select
  ON public.subscription_plans FOR SELECT TO authenticated
  USING (true);

DROP POLICY IF EXISTS wafra_business_subscriptions_select ON public.business_subscriptions;
CREATE POLICY wafra_business_subscriptions_select
  ON public.business_subscriptions FOR SELECT TO authenticated
  USING (public.is_admin() OR partner_id = public.my_partner_id());

DROP POLICY IF EXISTS wafra_subscription_payments_select ON public.subscription_payments;
CREATE POLICY wafra_subscription_payments_select
  ON public.subscription_payments FOR SELECT TO authenticated
  USING (public.is_admin() OR partner_id = public.my_partner_id());

DROP POLICY IF EXISTS wafra_pro_applications_select ON public.pro_applications;
CREATE POLICY wafra_pro_applications_select
  ON public.pro_applications FOR SELECT TO authenticated
  USING (public.is_admin() OR partner_id = public.my_partner_id());

REVOKE ALL ON public.subscription_plans FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.business_subscriptions FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.subscription_payments FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.pro_applications FROM PUBLIC, anon, authenticated;
REVOKE ALL ON SEQUENCE public.subscription_payments_id_seq FROM PUBLIC, anon, authenticated;
REVOKE ALL ON SEQUENCE public.pro_applications_id_seq FROM PUBLIC, anon, authenticated;

GRANT SELECT ON public.subscription_plans TO authenticated;
GRANT SELECT ON public.business_subscriptions TO authenticated;
GRANT SELECT ON public.subscription_payments TO authenticated;
GRANT SELECT ON public.pro_applications TO authenticated;

-- ---------------------------------------------------------------------
-- 6. Defense-in-depth trigger on subscription tables + server-side
--    payments.amount enforcement + deliveries.delivered_at guarantee
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_guard_subscription_tables()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, extensions
AS $$
DECLARE
  v_caller text := current_user::text;
  v_jwt_role text := current_setting('request.jwt.claim.role', true);
  v_server_only boolean := v_caller IN ('postgres', 'service_role', 'supabase_admin')
                           OR v_jwt_role = 'service_role';
BEGIN
  IF NOT v_server_only THEN
    RAISE EXCEPTION 'Direct writes to subscription tables are not allowed' USING ERRCODE = '42501';
  END IF;

  IF TG_TABLE_NAME = 'business_subscriptions' AND TG_OP = 'UPDATE' THEN
    NEW.updated_at := now();
  END IF;

  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END $$;

DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT unnest(ARRAY[
    'subscription_plans',
    'business_subscriptions',
    'subscription_payments',
    'pro_applications'
  ])
  LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS wafra_guard_subscription_tables ON public.%I', t);
    EXECUTE format(
      'CREATE TRIGGER wafra_guard_subscription_tables BEFORE INSERT OR UPDATE OR DELETE ON public.%I '
      || 'FOR EACH ROW EXECUTE FUNCTION public.wafra_guard_subscription_tables()', t
    );
  END LOOP;
END $$;

-- Enforce server-calculated payments.amount on client INSERT (ignore client amount)
ALTER TABLE public.payments ALTER COLUMN amount SET DEFAULT 0;

CREATE OR REPLACE FUNCTION public.wafra_payments_set_amount()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_total numeric;
BEGIN
  SELECT o.total_amount INTO v_total
  FROM public.orders o
  WHERE o.id = NEW.order_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found' USING ERRCODE = 'P0002';
  END IF;

  IF COALESCE(v_total, 0) <= 0 THEN
    RAISE EXCEPTION 'Order has no items or an invalid total amount' USING ERRCODE = '22023';
  END IF;

  NEW.amount := v_total;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS wafra_payments_set_amount ON public.payments;
CREATE TRIGGER wafra_payments_set_amount
  BEFORE INSERT ON public.payments
  FOR EACH ROW
  EXECUTE FUNCTION public.wafra_payments_set_amount();

-- Ensure deliveries.delivered_at is always populated when a donation becomes delivered
CREATE OR REPLACE FUNCTION public.wafra_set_donation_status(p_donation_id integer, p_status text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_role text;
  v_charity_id integer;
  v_don_charity_id integer;
  v_current public.donation_status;
BEGIN
  SELECT u.role::text INTO v_role
  FROM public.users u WHERE u.id = auth.uid() AND u.is_active;

  IF v_role IS NULL THEN
    RAISE EXCEPTION 'Not signed in' USING ERRCODE = '42501';
  END IF;

  IF v_role = 'admin' THEN
    SELECT d.charity_id INTO v_don_charity_id
    FROM public.donations d WHERE d.id = p_donation_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Donation not found' USING ERRCODE = 'P0002'; END IF;

    UPDATE public.donations SET status = p_status::public.donation_status WHERE id = p_donation_id;

    IF p_status = 'delivered' AND v_don_charity_id IS NOT NULL THEN
      IF NOT EXISTS (SELECT 1 FROM public.deliveries del WHERE del.donation_id = p_donation_id) THEN
        INSERT INTO public.deliveries (donation_id, charity_id, beneficiaries_count, delivered_at)
        VALUES (p_donation_id, v_don_charity_id, 0, now());
      ELSE
        UPDATE public.deliveries
        SET delivered_at = COALESCE(delivered_at, now())
        WHERE donation_id = p_donation_id AND delivered_at IS NULL;
      END IF;
    END IF;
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
  FROM public.donations d WHERE d.id = p_donation_id AND d.charity_id = v_charity_id FOR UPDATE;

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

  IF p_status = 'delivered' THEN
    IF NOT EXISTS (SELECT 1 FROM public.deliveries del WHERE del.donation_id = p_donation_id) THEN
      INSERT INTO public.deliveries (donation_id, charity_id, beneficiaries_count, delivered_at)
      VALUES (p_donation_id, v_charity_id, 0, now());
    ELSE
      UPDATE public.deliveries
      SET delivered_at = COALESCE(delivered_at, now())
      WHERE donation_id = p_donation_id AND delivered_at IS NULL;
    END IF;
  END IF;
END $$;

-- ---------------------------------------------------------------------
-- 7. wafra_partner_usage & wafra_pro_discount
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_partner_usage(
  p_partner_id integer,
  p_now timestamptz DEFAULT now()
)
RETURNS TABLE (
  paid_orders integer,
  paid_sales_egp numeric,
  surplus_meals_3m integer,
  orders_left integer,
  egp_left numeric
)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_jwt_role text := COALESCE(current_setting('request.jwt.claim.role', true), '');
  v_server boolean := (v_jwt_role = 'service_role')
                      OR (v_jwt_role = '' AND auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin'));
  v_now timestamptz := COALESCE(p_now, now());
  v_counting_from timestamptz;
  v_paid_orders integer := 0;
  v_paid_sales numeric := 0;
  v_surplus_meals integer := 0;
BEGIN
  IF p_partner_id IS NULL THEN
    RAISE EXCEPTION 'Partner id is required' USING ERRCODE = '22023';
  END IF;

  IF NOT v_server THEN
    IF auth.uid() IS NULL OR (NOT public.is_admin() AND public.my_partner_id() IS DISTINCT FROM p_partner_id) THEN
      RAISE EXCEPTION 'Not authorised to view usage for this business' USING ERRCODE = '42501';
    END IF;
  END IF;

  SELECT bs.counting_from INTO v_counting_from
  FROM public.business_subscriptions bs
  WHERE bs.partner_id = p_partner_id;

  IF NOT FOUND THEN
    IF NOT EXISTS (SELECT 1 FROM public.partners p WHERE p.id = p_partner_id) THEN
      RAISE EXCEPTION 'Partner not found' USING ERRCODE = 'P0002';
    END IF;
    v_counting_from := v_now;
  END IF;

  SELECT
    COUNT(*)::integer,
    COALESCE(SUM(o.total_amount), 0)::numeric
  INTO v_paid_orders, v_paid_sales
  FROM public.orders o
  WHERE o.partner_id = p_partner_id
    AND o.status IN ('confirmed', 'preparing', 'ready', 'completed')
    AND o.created_at >= v_counting_from
    AND o.created_at <= v_now;

  -- Aggregate deliveries per donation first so duplicate delivery logs cannot double-count.
  -- Exclude forwarded donations (forwarded_from_id IS NOT NULL) and customer order donations (order_id IS NOT NULL).
  SELECT COALESCE(SUM(di.quantity), 0)::integer
  INTO v_surplus_meals
  FROM public.donations d
  JOIN public.donation_items di ON di.donation_id = d.id
  JOIN (
    SELECT del.donation_id, MAX(del.delivered_at) AS delivered_at
    FROM public.deliveries del
    GROUP BY del.donation_id
  ) del_agg ON del_agg.donation_id = d.id
  WHERE d.donor_type = 'partner'
    AND d.partner_id = p_partner_id
    AND d.order_id IS NULL
    AND d.forwarded_from_id IS NULL
    AND d.status = 'delivered'
    AND del_agg.delivered_at >= (v_now - interval '3 months')
    AND del_agg.delivered_at <= v_now;

  RETURN QUERY
  SELECT
    v_paid_orders,
    v_paid_sales,
    v_surplus_meals,
    GREATEST(0, 50 - v_paid_orders)::integer,
    GREATEST(0::numeric, 5000::numeric - v_paid_sales)::numeric;
END $$;

CREATE OR REPLACE FUNCTION public.wafra_pro_discount(
  p_partner_id integer,
  p_now timestamptz DEFAULT now()
)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_jwt_role text := COALESCE(current_setting('request.jwt.claim.role', true), '');
  v_server boolean := (v_jwt_role = 'service_role')
                      OR (v_jwt_role = '' AND auth.uid() IS NULL AND session_user IN ('postgres', 'supabase_admin'));
  v_meals integer := 0;
BEGIN
  IF p_partner_id IS NULL THEN
    RAISE EXCEPTION 'Partner id is required' USING ERRCODE = '22023';
  END IF;

  IF NOT v_server THEN
    IF auth.uid() IS NULL OR (NOT public.is_admin() AND public.my_partner_id() IS DISTINCT FROM p_partner_id) THEN
      RAISE EXCEPTION 'Not authorised to view discount for this business' USING ERRCODE = '42501';
    END IF;
  END IF;

  SELECT u.surplus_meals_3m INTO v_meals
  FROM public.wafra_partner_usage(p_partner_id, p_now) u;

  RETURN LEAST(50, (FLOOR(COALESCE(v_meals, 0) / 100.0)::integer * 10));
END $$;

-- ---------------------------------------------------------------------
-- 8. Function grants (strictly revoked from PUBLIC & anon)
-- ---------------------------------------------------------------------

REVOKE ALL ON FUNCTION public.wafra_init_partner_subscription() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wafra_guard_subscription_tables() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.wafra_payments_set_amount() FROM PUBLIC, anon, authenticated;

REVOKE ALL ON FUNCTION public.wafra_set_donation_status(integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_set_donation_status(integer, text) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_partner_usage(integer, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_partner_usage(integer, timestamptz) TO authenticated, service_role;

REVOKE ALL ON FUNCTION public.wafra_pro_discount(integer, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_pro_discount(integer, timestamptz) TO authenticated, service_role;
