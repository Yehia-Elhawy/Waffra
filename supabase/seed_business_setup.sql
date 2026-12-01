-- =====================================================================
-- WAFRA — TEST BUSINESS HELPER  (run ONCE in the Supabase SQL editor)
-- Project: Waffra_Test only.
--
-- Then create a business account with one call:
--   select * from public.seed_business(
--     p_email => 'shop@example.com', p_password => 'WafraTest123!',
--     p_business_name => 'My Shop');
--
-- What it does:
--   * creates a confirmed login (auth.users + auth.identities)
--   * creates the public.users profile with role 'partner'
--   * creates the partners row (pending by default)
--
-- Safety rules built in:
--   * p_email, p_password and p_business_name are required. There is no
--     default password; use a fake test password of at least 8 characters.
--   * It REFUSES to touch an email that belongs to an admin, charity or
--     customer account (it would demote them and reset their password).
--   * Running it again for the same partner email updates that business.
--     Anything you do not pass is kept as it was (including the status).
--   * p_verified: omit = pending for new / unchanged for existing,
--                 true = approved, false = back to pending.
--   * Only the SQL editor can run it (execute is revoked from everyone).
--
-- It writes straight into auth.users, so NEVER use it on production.
-- Clean-up only works for accounts that have no orders or donations.
-- =====================================================================

-- Make this file re-runnable even if an older version of the function exists.
drop function if exists public.seed_business(
  text, text, text, text, text, text, text, text, text, boolean
);

create or replace function public.seed_business(
  p_email text,
  p_password text,
  p_business_name text,
  p_business_type text default null,       -- default: Restaurant
  p_business_category text default null,   -- default: Cooked meals
  p_city text default null,                -- default: Egypt – Cairo  (en dash)
  p_address text default null,
  p_phone text default null,
  p_license text default null,
  p_verified boolean default null
)
returns table (out_partner_id integer, out_user_id uuid, out_action text, out_status text)
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  v_uid uuid;
  v_pid integer;
  v_role text;
  v_action text := 'created';
  v_verified boolean;
  v_reviewed_at timestamptz;
begin
  if p_email is null or p_password is null or p_business_name is null then
    raise exception 'email, password and business name are required';
  end if;

  if btrim(p_business_name) = '' then
    raise exception 'Business name cannot be empty';
  end if;

  if p_email !~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'Invalid email: %', p_email;
  end if;

  if length(p_password) < 8 then
    raise exception 'Password must be at least 8 characters';
  end if;

  select u.id into v_uid
  from auth.users u
  where lower(u.email) = lower(p_email)
  limit 1;

  if v_uid is not null then
    -- Never overwrite an admin, charity or customer account
    select u.role::text into v_role from public.users u where u.id = v_uid;

    if v_role is not null and v_role <> 'partner' then
      raise exception 'Refusing to touch the existing % account %. Use a different email.', v_role, p_email;
    end if;

    v_action := 'updated';

    update auth.users
    set encrypted_password = crypt(p_password, gen_salt('bf')),
        email_confirmed_at = coalesce(email_confirmed_at, now()),
        confirmation_sent_at = coalesce(confirmation_sent_at, now()),
        updated_at = now()
    where id = v_uid;
  else
    v_uid := gen_random_uuid();

    insert into auth.users (
      instance_id, id, aud, role, email, encrypted_password,
      email_confirmed_at, confirmation_sent_at, created_at, updated_at,
      raw_app_meta_data, raw_user_meta_data,
      confirmation_token, recovery_token, email_change_token_new, email_change
    ) values (
      '00000000-0000-0000-0000-000000000000',
      v_uid, 'authenticated', 'authenticated',
      lower(p_email),
      crypt(p_password, gen_salt('bf')),
      now(), now(), now(), now(),
      jsonb_build_object('provider', 'email', 'providers', jsonb_build_array('email')),
      jsonb_build_object('name', btrim(p_business_name), 'role', 'partner'),
      '', '', '', ''
    );

    insert into auth.identities (
      id, user_id, provider_id, identity_data, provider,
      last_sign_in_at, created_at, updated_at
    ) values (
      gen_random_uuid(), v_uid, v_uid::text,
      jsonb_build_object('sub', v_uid::text, 'email', lower(p_email),
                         'email_verified', true, 'phone_verified', false),
      'email', now(), now(), now()
    );
  end if;

  insert into public.users (id, name, email, role, is_active)
  values (v_uid, btrim(p_business_name), lower(p_email), 'partner', true)
  on conflict (id) do update
    set name = excluded.name,
        email = excluded.email;

  select p.id into v_pid
  from public.partners p
  where p.user_id = v_uid
  order by p.id
  limit 1;

  if v_pid is null then
    insert into public.partners (
      user_id, business_name, business_type, business_category,
      business_phone, business_email, address, city, license_number,
      is_verified, reviewed_at, review_note
    ) values (
      v_uid, btrim(p_business_name),
      coalesce(p_business_type, 'Restaurant'),
      coalesce(p_business_category, 'Cooked meals'),
      p_phone, lower(p_email), p_address,
      coalesce(p_city, 'Egypt – Cairo'),
      p_license,
      coalesce(p_verified, false),
      case when p_verified is true then now() end,
      case when p_verified is true then 'Seeded as approved' end
    )
    returning id into v_pid;
  else
    update public.partners set
      business_name = btrim(p_business_name),
      business_type = coalesce(p_business_type, business_type),
      business_category = coalesce(p_business_category, business_category),
      business_phone = coalesce(p_phone, business_phone),
      business_email = lower(p_email),
      address = coalesce(p_address, address),
      city = coalesce(p_city, city),
      license_number = coalesce(p_license, license_number),
      is_verified = coalesce(p_verified, is_verified),
      reviewed_at = case
        when p_verified is true  then now()
        when p_verified is false then null
        else reviewed_at
      end,
      review_note = case
        when p_verified is true  then 'Seeded as approved'
        when p_verified is false then null
        else review_note
      end
    where id = v_pid;
  end if;

  select p.is_verified, p.reviewed_at into v_verified, v_reviewed_at
  from public.partners p
  where p.id = v_pid;

  return query
    select v_pid, v_uid, v_action,
           case
             when v_verified then 'approved'
             when v_reviewed_at is not null then 'rejected'
             else 'pending'
           end;
end;
$$;

-- SQL editor only (never the public API)
revoke all on function public.seed_business(text, text, text, text, text, text, text, text, text, boolean)
  from public, anon, authenticated;
