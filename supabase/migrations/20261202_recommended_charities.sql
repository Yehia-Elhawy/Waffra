-- ═══════════════════════════════════════════════════════════════════
-- WAFRA — Area-based recommended charities (replaces "Open to all")
-- Safe to re-run. No service-role key is exposed to the client.
-- ═══════════════════════════════════════════════════════════════════

-- 1. Location normalizer ("Egypt – Suez" / "Egypt - Suez" / "Suez" -> "suez")
CREATE OR REPLACE FUNCTION public.wafra_normalize_location(p_location text)
RETURNS text
LANGUAGE sql IMMUTABLE
AS $$
  SELECT lower(trim(regexp_replace(COALESCE(p_location, ''), '^\s*Egypt\s*[–—-]\s*', '', 'i')));
$$;

-- 2. Recommended charities table (1 active recommended charity per normalized location)
CREATE TABLE IF NOT EXISTS public.recommended_charities (
  id serial PRIMARY KEY,
  location text NOT NULL,
  location_key text GENERATED ALWAYS AS (public.wafra_normalize_location(location)) STORED,
  charity_id integer NOT NULL REFERENCES public.charities(id) ON DELETE CASCADE,
  updated_by uuid REFERENCES public.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE UNIQUE INDEX IF NOT EXISTS recommended_charities_location_key_uidx
  ON public.recommended_charities (location_key);

ALTER TABLE public.recommended_charities ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS wafra_recommended_charities_select ON public.recommended_charities;
CREATE POLICY wafra_recommended_charities_select ON public.recommended_charities
  FOR SELECT TO authenticated
  USING (true);

DROP POLICY IF EXISTS wafra_recommended_charities_admin_all ON public.recommended_charities;
CREATE POLICY wafra_recommended_charities_admin_all ON public.recommended_charities
  FOR ALL TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

GRANT SELECT, INSERT, UPDATE, DELETE ON public.recommended_charities TO authenticated;
GRANT USAGE, SELECT ON SEQUENCE public.recommended_charities_id_seq TO authenticated;

-- 3. Admin RPC: set or replace the recommended charity for a location
CREATE OR REPLACE FUNCTION public.wafra_set_recommended_charity(
  p_location text,
  p_charity_id integer
)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_norm text;
  v_charity record;
  v_rec_id integer;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can set recommended charities' USING ERRCODE = '42501';
  END IF;

  v_norm := public.wafra_normalize_location(p_location);
  IF v_norm = '' THEN
    RAISE EXCEPTION 'Choose a valid location' USING ERRCODE = '22023';
  END IF;

  IF p_charity_id IS NULL THEN
    RAISE EXCEPTION 'Choose a verified charity' USING ERRCODE = '22023';
  END IF;

  SELECT c.id, c.name, c.city, c.is_verified INTO v_charity
  FROM public.charities c
  WHERE c.id = p_charity_id;

  IF NOT FOUND OR NOT COALESCE(v_charity.is_verified, false) THEN
    RAISE EXCEPTION 'Selected charity is not verified' USING ERRCODE = '22023';
  END IF;

  IF public.wafra_normalize_location(v_charity.city) <> v_norm THEN
    RAISE EXCEPTION 'Selected charity (%) is registered in %, not %',
      v_charity.name, COALESCE(NULLIF(trim(v_charity.city), ''), 'unknown location'), trim(p_location)
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.recommended_charities (location, charity_id, updated_by, updated_at)
  VALUES (trim(p_location), p_charity_id, auth.uid(), now())
  ON CONFLICT (location_key) DO UPDATE
    SET location = EXCLUDED.location,
        charity_id = EXCLUDED.charity_id,
        updated_by = EXCLUDED.updated_by,
        updated_at = now()
  RETURNING id INTO v_rec_id;

  RETURN v_rec_id;
END $$;

-- 4. Admin RPC: remove the recommended charity for a location
CREATE OR REPLACE FUNCTION public.wafra_remove_recommended_charity(p_location text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_norm text;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Only admins can remove recommended charities' USING ERRCODE = '42501';
  END IF;

  v_norm := public.wafra_normalize_location(p_location);
  DELETE FROM public.recommended_charities
  WHERE location_key = v_norm;
END $$;

-- 5. Public/Client RPC: read active recommended charities per location
CREATE OR REPLACE FUNCTION public.wafra_get_recommended_charities()
RETURNS TABLE (
  id integer,
  location text,
  location_key text,
  charity_id integer,
  charity_name text,
  charity_city text,
  updated_at timestamptz
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT
    rc.id,
    rc.location,
    rc.location_key,
    rc.charity_id,
    c.name AS charity_name,
    c.city AS charity_city,
    rc.updated_at
  FROM public.recommended_charities rc
  JOIN public.charities c ON c.id = rc.charity_id
  WHERE c.is_verified = true
  ORDER BY rc.location;
$$;

-- 6. Public/Client RPC: read verified charities for customer checkout
CREATE OR REPLACE FUNCTION public.wafra_public_charities()
RETURNS TABLE (
  id integer,
  name text,
  city text
)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT c.id, c.name, c.city
  FROM public.charities c
  WHERE c.is_verified = true
  ORDER BY c.name;
$$;

-- 7. Update partner surplus donation RPC to resolve Wafra's area recommendation
DROP FUNCTION IF EXISTS public.wafra_create_partner_donation(integer, jsonb, boolean);
CREATE OR REPLACE FUNCTION public.wafra_create_partner_donation(
  p_charity_id integer,
  p_items jsonb,
  p_deduct_stock boolean DEFAULT false,
  p_use_recommended boolean DEFAULT false
)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  v_partner_id integer;
  v_partner_city text;
  v_target_charity_id integer;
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

  SELECT p.city INTO v_partner_city
  FROM public.partners p
  WHERE p.id = v_partner_id;

  IF COALESCE(p_use_recommended, false) THEN
    SELECT rc.charity_id INTO v_target_charity_id
    FROM public.recommended_charities rc
    JOIN public.charities c ON c.id = rc.charity_id
    WHERE rc.location_key = public.wafra_normalize_location(v_partner_city)
      AND c.is_verified = true
    LIMIT 1;

    IF v_target_charity_id IS NULL THEN
      RAISE EXCEPTION 'No recommended charity is configured for % yet. Please choose a specific charity.',
        COALESCE(NULLIF(trim(v_partner_city), ''), 'your area')
        USING ERRCODE = '22023';
    END IF;
  ELSE
    IF p_charity_id IS NULL THEN
      RAISE EXCEPTION 'Choose a verified charity or use the Wafra recommended charity' USING ERRCODE = '22023';
    END IF;
    IF NOT public.wafra_charity_is_verified(p_charity_id) THEN
      RAISE EXCEPTION 'Selected charity is not verified' USING ERRCODE = '22023';
    END IF;
    v_target_charity_id := p_charity_id;
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Add at least one menu item to donate' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.donations (donor_user_id, donor_type, partner_id, charity_id, status)
  VALUES (
    auth.uid(),
    'partner'::public.donor_type,
    v_partner_id,
    v_target_charity_id,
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

-- 8. Function grants
REVOKE ALL ON FUNCTION public.wafra_normalize_location(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.wafra_normalize_location(text) TO anon, authenticated;

REVOKE ALL ON FUNCTION public.wafra_set_recommended_charity(text, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_set_recommended_charity(text, integer) TO authenticated;

REVOKE ALL ON FUNCTION public.wafra_remove_recommended_charity(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_remove_recommended_charity(text) TO authenticated;

REVOKE ALL ON FUNCTION public.wafra_get_recommended_charities() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.wafra_get_recommended_charities() TO anon, authenticated;

REVOKE ALL ON FUNCTION public.wafra_public_charities() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.wafra_public_charities() TO anon, authenticated;

REVOKE ALL ON FUNCTION public.wafra_create_partner_donation(integer, jsonb, boolean, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.wafra_create_partner_donation(integer, jsonb, boolean, boolean) TO authenticated;
