-- =====================================================================
-- WAFRA (وفرة) — Admin dashboards: live Supabase access policies
-- Run this once in the Supabase SQL Editor (Project > SQL Editor > New query).
-- Safe to re-run: every policy and helper is created only if missing,
-- and helper functions are replaced with the same definitions.
--
-- Why this is needed:
--   admin.html, business-admin.html and charity.html now read and write
--   only real Supabase tables. These policies let each role see its own
--   records (and let an admin oversee everything) without exposing the
--   full public.users table to other roles.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. SECURITY DEFINER helpers (avoid recursive RLS lookups)
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_is_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.users u
    WHERE u.id = auth.uid() AND u.role::text = 'admin'
  );
$$;

CREATE OR REPLACE FUNCTION public.my_partner_id()
RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p.id::bigint FROM public.partners p
  WHERE p.user_id = auth.uid() LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.my_charity_id()
RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT c.id::bigint FROM public.charities c
  WHERE c.user_id = auth.uid() LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.wafra_partner_order_ids()
RETURNS SETOF bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT DISTINCT o.id::bigint
  FROM public.orders o
  LEFT JOIN public.order_items oi ON oi.order_id = o.id
  LEFT JOIN public.menu_items mi ON mi.id = oi.menu_item_id
  WHERE o.partner_id = public.my_partner_id()
     OR mi.partner_id = public.my_partner_id();
$$;

CREATE OR REPLACE FUNCTION public.wafra_partner_donation_ids()
RETURNS SETOF bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT DISTINCT d.id::bigint
  FROM public.donations d
  JOIN public.donation_items di ON di.donation_id = d.id
  JOIN public.menu_items mi ON mi.id = di.menu_item_id
  WHERE mi.partner_id = public.my_partner_id();
$$;

CREATE OR REPLACE FUNCTION public.wafra_charity_donation_ids()
RETURNS SETOF bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT d.id::bigint FROM public.donations d
  WHERE d.charity_id = public.my_charity_id();
$$;

-- Limited user directory for labelling records on the dashboards.
CREATE OR REPLACE FUNCTION public.wafra_user_directory(ids uuid[])
RETURNS TABLE (id uuid, name text, email text)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT u.id, u.name, u.email FROM public.users u WHERE u.id = ANY(ids);
$$;

GRANT EXECUTE ON FUNCTION public.wafra_is_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.my_partner_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.my_charity_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_partner_order_ids() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_partner_donation_ids() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_charity_donation_ids() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_user_directory(uuid[]) TO authenticated;

-- ---------------------------------------------------------------------
-- 2. Idempotent policy helper
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION pg_temp.wafra_add_policy(
  p_table text,
  p_name text,
  p_cmd text,
  p_using text,
  p_check text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql
AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname = 'public' AND tablename = p_table AND policyname = p_name
  ) THEN
    RETURN;
  END IF;

  IF upper(p_cmd) = 'INSERT' THEN
    EXECUTE format(
      'CREATE POLICY %I ON public.%I FOR INSERT TO authenticated WITH CHECK (%s)',
      p_name, p_table, COALESCE(p_check, p_using)
    );
  ELSIF p_check IS NULL THEN
    EXECUTE format(
      'CREATE POLICY %I ON public.%I FOR %s TO authenticated USING (%s)',
      p_name, p_table, p_cmd, p_using
    );
  ELSE
    EXECUTE format(
      'CREATE POLICY %I ON public.%I FOR %s TO authenticated USING (%s) WITH CHECK (%s)',
      p_name, p_table, p_cmd, p_using, p_check
    );
  END IF;
END;
$$;

-- ---------------------------------------------------------------------
-- 2b. Safety: recreate helpers immediately before the policies.
-- This makes the script self-healing if the first section was skipped or
-- rolled back in a previous SQL Editor run.
-- ---------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.wafra_is_admin()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.users u
    WHERE u.id = auth.uid() AND u.role::text = 'admin'
  );
$$;

CREATE OR REPLACE FUNCTION public.my_partner_id()
RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p.id::bigint FROM public.partners p
  WHERE p.user_id = auth.uid() LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.my_charity_id()
RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT c.id::bigint FROM public.charities c
  WHERE c.user_id = auth.uid() LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION public.wafra_partner_order_ids()
RETURNS SETOF bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT DISTINCT o.id::bigint
  FROM public.orders o
  LEFT JOIN public.order_items oi ON oi.order_id = o.id
  LEFT JOIN public.menu_items mi ON mi.id = oi.menu_item_id
  WHERE o.partner_id = public.my_partner_id()
     OR mi.partner_id = public.my_partner_id();
$$;

CREATE OR REPLACE FUNCTION public.wafra_partner_donation_ids()
RETURNS SETOF bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT DISTINCT d.id::bigint
  FROM public.donations d
  JOIN public.donation_items di ON di.donation_id = d.id
  JOIN public.menu_items mi ON mi.id = di.menu_item_id
  WHERE mi.partner_id = public.my_partner_id();
$$;

CREATE OR REPLACE FUNCTION public.wafra_charity_donation_ids()
RETURNS SETOF bigint
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT d.id::bigint FROM public.donations d
  WHERE d.charity_id = public.my_charity_id();
$$;

CREATE OR REPLACE FUNCTION public.wafra_user_directory(ids uuid[])
RETURNS TABLE (id uuid, name text, email text)
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT u.id, u.name, u.email FROM public.users u WHERE u.id = ANY(ids);
$$;

GRANT EXECUTE ON FUNCTION public.wafra_is_admin() TO authenticated;
GRANT EXECUTE ON FUNCTION public.my_partner_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.my_charity_id() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_partner_order_ids() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_partner_donation_ids() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_charity_donation_ids() TO authenticated;
GRANT EXECUTE ON FUNCTION public.wafra_user_directory(uuid[]) TO authenticated;

-- ---------------------------------------------------------------------
-- 3. Website admin — full oversight of dashboard tables
-- ---------------------------------------------------------------------

SELECT pg_temp.wafra_add_policy('users',         'wafra_dash_admin_users_select',         'SELECT', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('partners',      'wafra_dash_admin_partners_select',      'SELECT', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('partners',      'wafra_dash_admin_partners_update',      'UPDATE', 'public.wafra_is_admin()', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('charities',     'wafra_dash_admin_charities_select',     'SELECT', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('charities',     'wafra_dash_admin_charities_update',     'UPDATE', 'public.wafra_is_admin()', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('menu_items',    'wafra_dash_admin_menu_select',          'SELECT', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('orders',        'wafra_dash_admin_orders_select',        'SELECT', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('orders',        'wafra_dash_admin_orders_update',        'UPDATE', 'public.wafra_is_admin()', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('order_items',   'wafra_dash_admin_order_items_select',   'SELECT', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('payments',      'wafra_dash_admin_payments_select',      'SELECT', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('donations',     'wafra_dash_admin_donations_select',     'SELECT', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('donations',     'wafra_dash_admin_donations_update',     'UPDATE', 'public.wafra_is_admin()', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('donation_items','wafra_dash_admin_donation_items_select','SELECT', 'public.wafra_is_admin()');
SELECT pg_temp.wafra_add_policy('deliveries',    'wafra_dash_admin_deliveries_select',    'SELECT', 'public.wafra_is_admin()');

-- ---------------------------------------------------------------------
-- 4. Business admin — own profile, menu, orders and their line items
-- ---------------------------------------------------------------------

SELECT pg_temp.wafra_add_policy('partners', 'wafra_dash_partner_select_own', 'SELECT', 'user_id = auth.uid()');
SELECT pg_temp.wafra_add_policy('partners', 'wafra_dash_partner_update_own', 'UPDATE', 'user_id = auth.uid()', 'user_id = auth.uid()');

SELECT pg_temp.wafra_add_policy('menu_items', 'wafra_dash_partner_menu_select', 'SELECT', 'partner_id = public.my_partner_id()');
SELECT pg_temp.wafra_add_policy('menu_items', 'wafra_dash_partner_menu_insert', 'INSERT', NULL, 'partner_id = public.my_partner_id()');
SELECT pg_temp.wafra_add_policy('menu_items', 'wafra_dash_partner_menu_update', 'UPDATE', 'partner_id = public.my_partner_id()', 'partner_id = public.my_partner_id()');
SELECT pg_temp.wafra_add_policy('menu_items', 'wafra_dash_menu_public_read', 'SELECT', 'is_available = true');

SELECT pg_temp.wafra_add_policy('orders', 'wafra_dash_partner_orders_select', 'SELECT',
  'partner_id = public.my_partner_id() OR id IN (SELECT public.wafra_partner_order_ids())');
SELECT pg_temp.wafra_add_policy('orders', 'wafra_dash_partner_orders_update', 'UPDATE',
  'partner_id = public.my_partner_id() OR id IN (SELECT public.wafra_partner_order_ids())',
  'partner_id = public.my_partner_id() OR id IN (SELECT public.wafra_partner_order_ids())');
SELECT pg_temp.wafra_add_policy('order_items', 'wafra_dash_partner_order_items_select', 'SELECT',
  'order_id IN (SELECT public.wafra_partner_order_ids())');
SELECT pg_temp.wafra_add_policy('payments', 'wafra_dash_partner_payments_select', 'SELECT',
  'order_id IN (SELECT public.wafra_partner_order_ids())');
SELECT pg_temp.wafra_add_policy('donations', 'wafra_dash_partner_donations_select', 'SELECT',
  'id IN (SELECT public.wafra_partner_donation_ids())');
SELECT pg_temp.wafra_add_policy('donation_items', 'wafra_dash_partner_donation_items_select', 'SELECT',
  'donation_id IN (SELECT public.wafra_partner_donation_ids())');

-- ---------------------------------------------------------------------
-- 5. Charity admin — assigned donations and delivery proofs
-- ---------------------------------------------------------------------

SELECT pg_temp.wafra_add_policy('charities', 'wafra_dash_charity_select_own', 'SELECT', 'user_id = auth.uid()');
SELECT pg_temp.wafra_add_policy('charities', 'wafra_dash_charity_update_own', 'UPDATE', 'user_id = auth.uid()', 'user_id = auth.uid()');
SELECT pg_temp.wafra_add_policy('donations', 'wafra_dash_charity_donations_select', 'SELECT', 'charity_id = public.my_charity_id()');
SELECT pg_temp.wafra_add_policy('donations', 'wafra_dash_charity_donations_update', 'UPDATE', 'charity_id = public.my_charity_id()', 'charity_id = public.my_charity_id()');
SELECT pg_temp.wafra_add_policy('donation_items', 'wafra_dash_charity_donation_items_select', 'SELECT',
  'donation_id IN (SELECT public.wafra_charity_donation_ids())');
SELECT pg_temp.wafra_add_policy('deliveries', 'wafra_dash_charity_deliveries_select', 'SELECT', 'charity_id = public.my_charity_id()');
SELECT pg_temp.wafra_add_policy('deliveries', 'wafra_dash_charity_deliveries_insert', 'INSERT', NULL,
  'charity_id = public.my_charity_id() AND donation_id IN (SELECT public.wafra_charity_donation_ids())');

-- ---------------------------------------------------------------------
-- 6. Supporting indexes
-- ---------------------------------------------------------------------

CREATE INDEX IF NOT EXISTS wafra_dash_partners_user_idx      ON public.partners (user_id);
CREATE INDEX IF NOT EXISTS wafra_dash_charities_user_idx     ON public.charities (user_id);
CREATE INDEX IF NOT EXISTS wafra_dash_orders_partner_idx     ON public.orders (partner_id);
CREATE INDEX IF NOT EXISTS wafra_dash_order_items_menu_idx   ON public.order_items (menu_item_id);
CREATE INDEX IF NOT EXISTS wafra_dash_donation_items_menu_idx ON public.donation_items (menu_item_id);
CREATE INDEX IF NOT EXISTS wafra_dash_donations_charity_idx  ON public.donations (charity_id);
CREATE INDEX IF NOT EXISTS wafra_dash_deliveries_charity_idx ON public.deliveries (charity_id);

-- ---------------------------------------------------------------------
-- 7. Quick verification (optional): list the new policies
-- SELECT tablename, policyname, cmd FROM pg_policies
-- WHERE schemaname = 'public' AND policyname LIKE 'wafra_dash_%'
-- ORDER BY tablename, policyname;
-- ---------------------------------------------------------------------
