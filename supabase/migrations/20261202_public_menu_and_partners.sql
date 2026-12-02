-- ═══════════════════════════════════════════════════════════════════
-- WAFRA — Interleaved public menu (no 24-item cap) & public verified partners
-- Safe to re-run. No service-role key is exposed to the client.
-- ═══════════════════════════════════════════════════════════════════

-- 1. Public menu feed: round-robin interleaved across verified businesses, no 24-item cap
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
      ROW_NUMBER() OVER (PARTITION BY m.partner_id ORDER BY m.id DESC) AS partner_slot
    FROM public.menu_items m
    JOIN public.partners p ON p.id = m.partner_id
    WHERE m.is_available = true
      AND p.is_verified = true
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
    r.is_verified
  FROM ranked r
  ORDER BY r.partner_slot ASC, r.id DESC;
$$;

REVOKE ALL ON FUNCTION public.wafra_public_menu() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.wafra_public_menu() TO anon, authenticated;

-- 2. Public verified partners with available menu items
CREATE OR REPLACE FUNCTION public.wafra_public_partners()
RETURNS TABLE (
  id integer,
  business_name text,
  business_type text,
  business_category text,
  city text,
  logo_url text,
  available_count bigint
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT
    p.id,
    p.business_name::text,
    p.business_type::text,
    p.business_category::text,
    p.city::text,
    p.logo_url,
    COUNT(m.id)::bigint AS available_count
  FROM public.partners p
  JOIN public.menu_items m ON m.partner_id = p.id AND m.is_available = true
  WHERE p.is_verified = true
  GROUP BY p.id, p.business_name, p.business_type, p.business_category, p.city, p.logo_url
  ORDER BY COUNT(m.id) DESC, p.business_name ASC;
$$;

REVOKE ALL ON FUNCTION public.wafra_public_partners() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.wafra_public_partners() TO anon, authenticated;
