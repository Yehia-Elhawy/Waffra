# Wafra security notes

## Admin accounts

There is no admin option in `signup.html` or `business_signup.html`. Client signup can only create `customer` or `partner` accounts, and the database trigger `wafra_protect_sensitive_columns` rejects any other role sent by a browser.

Admins are created manually by the Supabase project owner:

1. Create the person in **Supabase Auth** (or the Management API).
2. In the SQL editor, insert/update their profile in `public.users` with
   `role = 'admin'` and `is_active = true`.
3. They can then sign in at `login.html` and use `admin.html`.

Role changes must be made in Supabase as the project owner / `service_role`. Roles are never read from `user_metadata`: `supabaseClient.js` and every RLS helper use `public.users` as the only source of truth.

## Role and approval rules

- `users` can read and update only their own row.
- A user cannot change `id`, `email`, `role`, `is_active` or `created_at` through the API.
- Partners and charities are created with `is_verified = false`; only an admin or `service_role` can approve them.
- Unapproved partners cannot publish menus or receive orders/donations. Unapproved charities cannot receive donations or confirm deliveries.
- Order and donation status changes go through the controlled `wafra_set_order_status` / `wafra_set_donation_status` RPCs. Direct `UPDATE` of status columns is blocked.

## Password reset redirect URLs

In **Supabase → Authentication → URL Configuration**, set the Site URL and add these Redirect URLs so password recovery works in production and local development:

- `https://waffra.vercel.app/reset-password.html`
- `http://localhost:3000/reset-password.html`
- `http://127.0.0.1:5500/reset-password.html` (VS Code Live Server)

Both `forgot-password.html` and `reset-password.html` use `window.location.origin` when building the redirect, so they need no code change per environment.

## Frontend keys

The frontend only contains the Supabase URL and the publishable/anon key in `supabaseClient.js`. No `service_role` key or Management API token belongs in this repository.
