-- =====================================================================
-- WAFRA — Allow Website Admins to Create Charities Directly
-- 1. Make charities.user_id nullable so admins can register verified
--    charities even before an NGO staff member signs up.
-- 2. Allow admins to INSERT into public.charities under RLS.
-- 3. Provide SECURITY DEFINER RPC wafra_admin_create_charity(...) that
--    validates admin role, optionally links an existing user by email
--    (upgrading non-admin users to role = 'charity'), and inserts the
--    charity record cleanly.
-- =====================================================================

-- 1. Allow charities without an initially linked user account
ALTER TABLE public.charities
  ALTER COLUMN user_id DROP NOT NULL;

-- 2. Allow admins to insert charities directly under RLS as well
DROP POLICY IF EXISTS wafra_charities_insert ON public.charities;
CREATE POLICY wafra_charities_insert ON public.charities
  FOR INSERT TO authenticated
  WITH CHECK (
    public.wafra_is_admin()
    OR (user_id = auth.uid() AND public.wafra_has_role('charity'))
  );

-- 3. Admin RPC to create a charity (optionally linking an owner by email)
CREATE OR REPLACE FUNCTION public.wafra_admin_create_charity(
  p_name                text,
  p_city                text,
  p_address             text    DEFAULT NULL,
  p_registration_number text    DEFAULT NULL,
  p_description         text    DEFAULT NULL,
  p_owner_email         text    DEFAULT NULL,
  p_is_verified         boolean DEFAULT true
)
RETURNS public.charities
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_name        text := trim(coalesce(p_name, ''));
  v_city        text := trim(coalesce(p_city, ''));
  v_email       text := lower(trim(coalesce(p_owner_email, '')));
  v_owner_id    uuid := NULL;
  v_owner_role  public.user_role;
  v_row         public.charities;
BEGIN
  IF NOT public.wafra_is_admin() THEN
    RAISE EXCEPTION 'Only admins can add charities' USING ERRCODE = '42501';
  END IF;

  IF length(v_name) < 2 THEN
    RAISE EXCEPTION 'Charity name is required (at least 2 characters).' USING ERRCODE = '22023';
  END IF;

  IF length(v_city) < 2 THEN
    RAISE EXCEPTION 'City / area is required.' USING ERRCODE = '22023';
  END IF;

  IF v_email <> '' THEN
    SELECT id, role
      INTO v_owner_id, v_owner_role
      FROM public.users
     WHERE lower(email) = v_email
     LIMIT 1;

    IF v_owner_id IS NULL THEN
      RAISE EXCEPTION 'No user account found with email %. Ask them to sign up first, or leave Owner Email blank.', v_email
        USING ERRCODE = '22023';
    END IF;

    -- Promote non-admin user to charity role so they can access charity.html
    IF v_owner_role <> 'admin'::public.user_role AND v_owner_role <> 'charity'::public.user_role THEN
      UPDATE public.users
         SET role = 'charity'::public.user_role
       WHERE id = v_owner_id;
    END IF;
  END IF;

  INSERT INTO public.charities (
    user_id,
    name,
    registration_number,
    address,
    city,
    description,
    is_verified
  )
  VALUES (
    v_owner_id,
    v_name,
    NULLIF(trim(coalesce(p_registration_number, '')), ''),
    NULLIF(trim(coalesce(p_address, '')), ''),
    v_city,
    NULLIF(trim(coalesce(p_description, '')), ''),
    coalesce(p_is_verified, true)
  )
  RETURNING * INTO v_row;

  RETURN v_row;
END;
$$;

REVOKE ALL ON FUNCTION public.wafra_admin_create_charity(text, text, text, text, text, text, boolean) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.wafra_admin_create_charity(text, text, text, text, text, text, boolean) FROM anon;
GRANT EXECUTE ON FUNCTION public.wafra_admin_create_charity(text, text, text, text, text, text, boolean) TO authenticated;
