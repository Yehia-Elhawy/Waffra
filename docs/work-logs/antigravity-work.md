# Antigravity Work Log — Wafra (وفرة) Project

This document tracks all architectural, database, backend, and frontend tasks performed by **Antigravity** for the **Wafra (وفرة)** food donation platform. It serves as permanent project documentation.

---

## 📌 Project Overview
- **Project Name:** Wafra (وفرة) — Three-sided food donation & surplus redistribution platform.
- **Stakeholders:** 
  - **Customers:** Purchase surplus meals or donate meals.
  - **Partners:** Restaurants, cafes, and bakeries listing surplus items and preparing donation meals.
  - **Charities:** NGOs receiving donations and distributing them to beneficiaries.
  - **Admins:** System overseers managing verification and compliance.
- **Backend Infrastructure:** Supabase (PostgreSQL, Supabase Auth, Row Level Security, Triggers, Edge Functions).
- **Frontend Repository:** `https://github.com/Yehia-Elhawy/Test.git` (Deployed on Vercel).

---

## 🛠️ Step-by-Step Changelog & Implemented Tasks

### Phase 1: Database Architecture & PostgreSQL Schema
1. **Custom Enums Defined:**
   - `user_role`: `('customer', 'partner', 'charity', 'admin')`
   - `order_type`: `('self_meal', 'donation')`
   - `order_status`: `('pending', 'confirmed', 'preparing', 'ready', 'completed', 'cancelled')`
   - `payment_status`: `('pending', 'paid', 'failed', 'refunded')`
   - `donation_status`: `('pending', 'accepted', 'rejected', 'picked_up', 'delivered')`
   - `donor_type`: `('customer', 'partner', 'charity')`

2. **Database Tables Created (10 Tables):**
   - `public.users`: Core profile table with UUID primary key linked directly to `auth.users(id) ON DELETE CASCADE`.
   - `public.partners`: Business profiles (name, type, license number, address, city, verification flag).
   - `public.charities`: NGO profiles (registration number, mission description, city, verification flag).
   - `public.menu_items`: Partner food listings with price and stock controls.
   - `public.orders`: Customer orders (both standard meals and donation orders).
   - `public.order_items`: Line items linked to orders and menu items.
   - `public.payments`: Payment logs with transaction reference and status tracking.
   - `public.donations`: Multi-donor records supporting forwarding between charities (`forwarded_from_id`).
   - `public.donation_items`: Donation line items supporting both catalog menu items and off-menu surplus foods.
   - `public.deliveries`: Proof-of-delivery records logged by charities (beneficiaries count, proof image URL).

3. **Performance Optimization:**
   - Foreign key and status column indexing across `orders`, `donations`, `menu_items`, `deliveries`, etc.

4. **Security & Row Level Security (RLS):**
   - Enabled RLS across all 10 tables.
   - Implemented 31 granular security policies ensuring users can only read/mutate their respective data.
   - Created `SECURITY DEFINER` helper functions (`my_partner_id()`, `my_charity_id()`) to avoid recursive subqueries in RLS evaluation.

5. **Sign-up Trigger (`on_auth_user_created`):**
   - Configured PostgreSQL trigger on `auth.users` to automatically populate `public.users` when an account is registered.

---

### Phase 2: Supabase Connection & Frontend Integration
1. **Repository Setup:**
   - Cloned repository `Yehia-Elhawy/Test.git` to local working tree `e:\Waffra\wafra-frontend`.
2. **Environment Configuration:**
   - Connected project Supabase instance:
     - URL: `https://jejpxpvqtxfxbwvhkmsz.supabase.co`
     - Public Key: `sb_publishable_UPXfw8qJiFwNaqkFFrEVfg_HMC9gvIW`
3. **Troubleshooting & Fixes:**
   - **CDN Upgrade:** Upgraded `@supabase/supabase-js` from legacy `2.45.4` to latest `@2` to support modern `sb_publishable_` keys.
   - **Vercel Auth SSO Bypass:** Identified that Vercel Deployment Protection ("Vercel Authentication") was intercepting application assets. Guided disabling deployment protection.
   - **Verified API Connectivity:** Built standalone Node test scripts (`test-auth.cjs`) confirming successful Supabase Auth sign-up, user ID generation, and session lifecycle.

---

### Phase 3: Dynamic Multi-Role Sign-Up Wizard
1. **Interactive UI Redesign:**
   - Transformed simple sign-in page into a clean 3-step registration wizard matching the Wafra database schema:
     - **Step 1:** Visual role selection (Customer 🛍️, Partner 🍽️, Charity ❤️).
     - **Step 2:** User account credentials (name, email, phone, password, confirmation).
     - **Step 3 (Role-Specific):**
       - **Customer:** Instant confirmation summary.
       - **Partner:** Restaurant/cafe details (business name, type, address, city, commercial license).
       - **Charity:** NGO details (organisation name, registration number, address, city, mission description).
2. **Database Schema Synchronisation (`update_trigger.sql`):**
   - Updated `handle_new_user()` trigger to extract metadata fields (`name`, `phone`, `role`) passed during `supabase.auth.signUp(...)` and persist them into `public.users`.
3. **Profile Insertion Logic:**
   - Configured automatic table insertion into `public.partners` or `public.charities` once authentication session is active.
   - Added localStorage caching (`wafra_pending_profile`) for pending profiles when email verification is required.
4. **Interactive Dashboard:**
   - Designed a post-login dashboard displaying the user's role badge, account details, business/charity information, verification state, and sign-out controls.
5. **Git Synchronization:**
   - Pushed all updates to GitHub repository `main` branch to trigger live Vercel deployments.

---

### Phase 4: Authentication Security & Email Validation
1. **Investigated Unrestricted Email Sign-Ups:**
   - Explained how Supabase handles email verification by default when email confirmation is off.
2. **Formulated Actionable Security Options:**
   - **Option 1 (Email Confirmation):** Enforce inbox verification links/OTPs via Supabase Auth settings + custom SMTP (e.g. Resend) for reliable deliverability.
   - **Option 2 (Domain Whitelisting):** Database-level or frontend validation restricting registration to approved email domains.
   - **Option 3 (Anti-Bot Protection):** Integration of Cloudflare Turnstile or hCaptcha.

---

### Phase 5: Secure Webhook-Based Mock Payment Gateway (Edge Functions)
1. **Database Schema Update (`add_idempotency_key.sql`):**
   - Added `idempotency_key VARCHAR(255) UNIQUE` to `public.payments` to guarantee strict duplicate charge prevention.
   - Added indexes on `idempotency_key` and `transaction_ref`.

2. **Edge Function: `create-payment` (`supabase/functions/create-payment/index.ts`):**
   - Enforces user authentication via Supabase Bearer token (`auth.getUser()`).
   - Validates that `orders.id` (INT) belongs to the authenticated customer (`customer_id = user.id`).
   - Implements idempotent caching: checks if `idempotency_key` already exists and returns the existing checkout session without re-charging.
   - Creates a pending payment record linked to the order with amount matching `orders.total_amount` (NUMERIC 10,2).
   - Generates unique `transaction_ref` and returns the `checkout_url` pointing to `mock-checkout`.

3. **Edge Function: `payment-webhook` (`supabase/functions/payment-webhook/index.ts`):**
   - Secure server-to-server webhook endpoint for payment confirmation.
   - Validates cryptographic HMAC SHA-512 signature in the `x-signature` header against `Deno.env.get('WEBHOOK_SECRET')` using constant-time comparison.
   - Updates `payments` where `transaction_ref = gateway_ref` and `status = 'pending'`, setting `status` to `'paid'` or `'failed'` and `paid_at = NOW()`.
   - Automatically transitions linked order status to `'confirmed'` upon successful payment.

4. **Edge Function: `mock-checkout` (`supabase/functions/mock-checkout/index.ts`):**
   - Interactive, branded HTML gateway UI reading `?ref=...`.
   - Offers "Simulate Success" and "Simulate Failure" buttons.
   - Signs the simulation request with HMAC SHA-512 using `WEBHOOK_SECRET` and sends the POST request directly to `payment-webhook`.
   - Renders live confirmation/error states without page reload.

5. **Frontend Invocation React Snippet (`PaymentButton.jsx`):**
   - Demonstrates calling `supabase.functions.invoke('create-payment')` with client-generated `crypto.randomUUID()` idempotency key and integer `order_id`.
   - Handles automatic redirect to the generated `checkout_url`.

---

### Phase 6: Live Deployment via Supabase CLI
1. **Supabase Project Linking:**
   - Linked local repository (`E:\Waffra`) to remote project `jejpxpvqtxfxbwvhkmsz` using Supabase Personal Access Token.
2. **Environment Variable Configuration:**
   - Successfully set remote secret `WEBHOOK_SECRET` in Supabase project environment.
3. **Edge Function Deployments:**
   - Deployed `create-payment` (Active, v1).
   - Deployed `payment-webhook` (Active, v1).
   - Deployed `mock-checkout` (Active, v1).
4. **Live Verification:**
   - Verified `mock-checkout` UI responds with HTTP 200 OK.
   - Verified `payment-webhook` properly rejects unauthorized requests without valid HMAC SHA-512 signature with HTTP 403 Forbidden.

---

### Phase 7: Real Waffra Repository Supabase & Auth Integration
1. **Repository Synchronization:**
   - Cloned primary project repository `https://github.com/Yehia-Elhawy/Waffra.git` to local working tree `E:\Waffra\waffra-app`.
2. **Supabase Client Architecture (`supabaseClient.js`):**
   - Configured centralized vanilla Supabase client referencing live project (`jejpxpvqtxfxbwvhkmsz`).
   - Exposed global authentication helpers (`getWafraSession()`, `getWafraUserProfile()`, `wafraSignOut()`).
   - Exposed Edge Function payment gateway client invocation helper (`invokeMockPayment(orderId)`).
   - Added user-friendly error translation (`friendlyAuthError()`).
3. **Customer Registration Integration (`signup.html`):**
   - Connected `signupForm` to `sb.auth.signUp()`.
   - Maps user personal info (Name, Phone, City) to user metadata and triggers automatic insertion into `public.users` via `handle_new_user()` trigger.
   - Preserves all custom CSS, validation, animations, and responsive layouts.
   - Handled both direct session redirect and email confirmation prompts with custom feedback banners.
4. **Partner / Business Registration Integration (`business_signup.html`):**
   - Connected multi-step business signup form to Supabase Auth (`role: 'partner'`).
   - Wired automatic row insertion into `public.partners` table (`user_id`, `business_name`, `business_type`, `address`, `city`, `license_number`).
   - Implemented offline/email-verification cache (`wafra_pending_profile` in `localStorage`) to guarantee partner details are preserved and written to `public.partners` upon confirmed login.
5. **Authentication & Session Lifecycle (`login.html`):**
   - Replaced mock login validation with live Supabase authentication via `sb.auth.signInWithPassword()`.
   - Wired Google OAuth single sign-on (`sb.auth.signInWithOAuth({ provider: 'google' })`).
   - Implemented dynamic role-based redirection (Partners redirected to business panel, customers redirected to account dashboard).
   - Integrated resolution of pending registration profiles upon successful authentication.
6. **Account Profile & Session Sync (`account.html`):**
   - Synchronized authenticated profile from `public.users` into local profile UI (`#hero-name`, `#hero-email`, `#hero-phone`, `#side-name`, `#side-email`).
   - Connected `#logout` action directly to `window.wafraSignOut()` to flush Supabase session and redirect to `login.html`.

---

*This file will be updated automatically with every subsequent task completed.*
