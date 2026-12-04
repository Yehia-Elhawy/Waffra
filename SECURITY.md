# Wafra security notes

## Admin accounts

There is no admin option in `signup.html` or `business_signup.html`. Client signup can only create `customer` or `partner` accounts, and the database trigger `wafra_protect_sensitive_columns` rejects any other role sent by a browser.

Admins are created manually by the Supabase project owner:

1. Create the person in **Supabase Auth** (or the Management API).
2. In the SQL editor, insert/update their profile in `public.users` with
   `role = 'admin'` and `is_active = true`.
3. They can then sign in at `login.html` and use `admin.html`.

Role changes must be made in Supabase as the project owner / `service_role`. Roles are never read from `user_metadata`: `assets/js/supabase-client.js` and every RLS helper use `public.users` as the only source of truth.

## Role and approval rules

- `users` can read and update only their own row.
- A user cannot change `id`, `email`, `role`, `is_active` or `created_at` through the API.
- Partners and charities are created with `is_verified = false`; only an admin or `service_role` can approve them.
- Unapproved partners cannot publish menus or receive orders/donations. Unapproved charities cannot receive donations or confirm deliveries.
- Order and donation status changes go through the controlled `wafra_set_order_status` / `wafra_set_donation_status` RPCs. Direct `UPDATE` of status columns is blocked.
- Anonymous visitors have no direct table grants. Public menu cards read live data only through `wafra_public_menu()`, a read-only RPC that returns available meals from verified partners plus the three columns those cards display. All directory and role helper functions are revoked from `anon`.
- `wafra_user_directory(uuid[])` returns rows only to admins, or to approved partners/charities for users linked to their own orders/donations.

## Business onboarding and verification documents

- Business signup sends a Supabase confirmation email with `emailRedirectTo` set to `business-pending.html`. Email confirmation is enabled (`mailer_autoconfirm = false`), so no `public.users` or `partners` row is created until the link is opened.
- The confirmation link returns the user to `business-pending.html` with a session. That page creates the `public.users` row (`role = 'partner'`) and the `partners` application row idempotently from auth metadata; roles still come only from `public.users`.
- Selected documents are staged in IndexedDB on the device during signup and uploaded to the private `partner-documents` bucket only after email confirmation. Missing documents can be uploaded from the pending page.
- `partner-documents` stores at most one PDF/JPG/PNG per kind per partner and is private. Partners can read/write only their own folder (`<partner_id>/...`); website admins can review all files through short-lived signed URLs in the `admin.html` review dialog.
- `partners.reviewed_at` and `partners.review_note` record the review outcome and are shown to the applicant on the pending page. `is_verified` remains the only approval flag; unverified partners cannot see dashboard data even by opening `business-admin.html` directly.
- The protected-column trigger rejects direct partner changes to `is_verified`, `reviewed_at` or `review_note`, and rejects document rows whose `storage_path` does not match their `partner_id`.

## Demo payments

There is no real payment gateway in this graduation project. Client inserts create payments with `status = 'pending'` and `paid_at = null`. Only an admin can call `wafra_confirm_payment(payment_id, approve)`:

- `approve = true` → payment `paid` with `paid_at = now()`, order `confirmed`.
- `approve = false` → payment `failed`, order `cancelled`.
- Only pending payments can be decided; non-admins and anon are blocked by `42501`.

The admin desk at `admin.html` has a **Payments** panel with Confirm / Reject buttons. Checkout pages display “Demo payment, no real money.”

## Password reset redirect URLs

In **Supabase → Authentication → URL Configuration**, set the Site URL and add these Redirect URLs so password recovery works in production and local development:

- `https://waffra.vercel.app/reset-password.html`
- `http://localhost:3000/reset-password.html`
- `http://127.0.0.1:5500/reset-password.html` (VS Code Live Server)

Both `forgot-password.html` and `reset-password.html` use `window.location.origin` when building the redirect, so they need no code change per environment.

Business email confirmation uses these Redirect URL patterns, which are already configured: `https://waffra.vercel.app/**`, `http://localhost:*/**` and `http://127.0.0.1:*/**`.

## Password policy

Supabase's leaked-password protection (Have I Been Pwned check) is not enabled: the project is on the Free plan and the Management API returns `402 entitlement_required` for `password_hibp_enabled`. Enable it in **Authentication → Providers → Email → Leaked Password Protection** after upgrading to Pro or above. Enforce a strong password policy in the meantime.

## Frontend keys

The frontend only contains the Supabase URL and the publishable/anon key in `assets/js/supabase-client.js`. No `service_role` key or Management API token belongs in this repository.
