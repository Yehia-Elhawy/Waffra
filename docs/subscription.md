# Wafra Business Subscription Model

Short guide to how Wafra's business subscriptions work, the database pieces that power them, how to update plan prices, and how to run daily checks by hand.

---

## 1. How It Works

Every approved food business starts on a **Free Trial** at no cost:

- **Free Trial ceiling:** **50 paid orders** or **EGP 5,000 in paid sales**, whichever comes first.
  - **Paid orders** are customer orders with status `confirmed`, `preparing`, `ready`, or `completed`, counted from `business_subscriptions.counting_from`.
  - Unpaid (`pending`) orders, `cancelled` orders, and surplus food donations to charities are **not** counted.
  - Existing businesses at launch start counting from when the Batch A migration ran; new businesses start counting when their `partners` row is created.
- **Early warning:** A dashboard warning banner appears in `business-admin.html` at **80%** of either limit (`40` orders or `EGP 4,000`).
- **7-day grace period:** When a trial business hits a ceiling, a database trigger immediately sets status to `grace` with `grace_ends_at = now() + 7 days`. Customers can still place orders during grace.
- **Suspension:** If the grace period ends without an active paid plan, the daily job sets status to `suspended`.
  - Suspended businesses receive **no new orders** (blocked by a database trigger returning `This business is not taking orders right now`) and are hidden from `wafra_public_menu()` and `wafra_public_partners()`.
  - Open orders placed before suspension can still be completed.

### Plans & Pro Discount

| Plan code | Tier | Period | Base price (EGP) |
|---|---|---|---|
| `normal_monthly` | Normal | Month | 500 |
| `normal_yearly` | Normal | Year | 5,000 (2 months free) |
| `pro_monthly` | Pro | Month | 1,500 (before discount) |
| `pro_yearly` | Pro | Year | 15,000 (before discount) |

- **Pro access:** A business applies in `business-admin.html` (`wafra_apply_for_pro`). No minimum donation is required to apply. Only after an admin approves the application can the business buy a Pro plan.
- **Pro benefits:** "Pro" badge on business & meal cards, top placement in public menus & recommendations, a manually tracked social media campaign (`not_started` → `planned` → `running` → `done`), and a 6-month charity donation impact report.
- **Pro donation discount:** Calculated on the server at purchase or renewal and locked for that billing period:
  ```text
  discount_percent = least(50, floor(surplus_meals_3m / 100) * 10)
  ```
  - `surplus_meals_3m` counts delivered partner surplus donations (`donor_type = 'partner'`, `order_id IS NULL`, `forwarded_from_id IS NULL`, `status = 'delivered'`) with `deliveries.delivered_at >= now() - interval '3 months'`.
  - 0–99 meals = `0%`, 100–199 = `10%`, 200–299 = `20%`, 300–399 = `30%`, 400–499 = `40%`, 500+ = `50%`.

### Simulated Card Payment & Automatic Renewal

- **No real money is charged.** The business enters a demo card in `business-admin.html`. The browser validates with Luhn, sends **only** `brand`, `last4`, `exp_month`, `exp_year`, and `auto_renew`, and clears the card number and CVC inputs immediately. Full card numbers and CVCs are never stored, logged, or sent.
- **First payment:** Created as `pending`. An admin confirms or rejects it in `admin.html` → **Subscriptions desk**.
- **Automatic renewal:** When an active period ends (`current_period_end <= now()`), the daily job checks if `auto_renew` is on, a non-expired demo card is saved, and (for Pro) the Pro application is still `approved`. If yes, it writes a `paid` `renewal` payment (`card_demo_auto`), recomputes the Pro discount, and extends the period. Otherwise, the business enters a 7-day `grace` period.

---

## 2. Subscription Statuses

| Status | Visible on public menu? | Can receive new orders? | Notes |
|---|---|---|---|
| `trial` | Yes | Yes | Counts paid orders/sales up to 50 orders or EGP 5,000. |
| `grace` | Yes | Yes | 7-day window (`grace_ends_at`). Dashboard banner prompts business to subscribe. |
| `suspended` | No | No | New orders rejected; open orders can still be completed. Admin can extend grace. |
| `active` | Yes (Pro first) | Yes | Paid period active until `current_period_end`. |

---

## 3. Database Tables & Functions

All four tables have **RLS enabled**, `SELECT`-only policies for `authenticated` (businesses see only their own rows; admins see all), no client write policies, all privileges revoked from `anon`, and a defense-in-depth trigger blocking direct client writes:

- `subscription_plans` — active plan catalog and prices.
- `business_subscriptions` — one row per partner (`partners.id`), initialized automatically by trigger `wafra_init_partner_subscription`.
- `subscription_payments` — initial payments and automatic renewal logs (`idempotency_key` unique).
- `pro_applications` — Pro requests and campaign tracking (partial unique index allows at most one `pending` or `approved` row per partner).

### Key RPCs (all `SECURITY DEFINER`, `search_path = public, extensions`)

| Function | Who can call | Purpose |
|---|---|---|
| `wafra_partner_usage(p_partner_id, p_now)` | Own partner / Admin | Returns `paid_orders`, `paid_sales_egp`, `surplus_meals_3m`, `orders_left`, `egp_left`. |
| `wafra_pro_discount(p_partner_id, p_now)` | Own partner / Admin | Returns today's Pro discount percent (`0`–`50`). |
| `wafra_can_receive_orders(p_partner_id)` | Authenticated / Server | `true` for `trial`, `grace`, `active`; `false` for `suspended`. |
| `wafra_check_ceiling(p_partner_id, p_now)` | Trigger / Admin / Server | Moves `trial` → `grace` when 50 orders or EGP 5,000 is reached. |
| `wafra_subscribe(...)` | Approved partner | Validates plan & card metadata, computes server price/discount, creates `pending` payment. |
| `wafra_confirm_subscription_payment(p_payment_id, p_approve, p_note)` | Admin only | Approves (`paid` → `active`) or rejects (`failed`, subscription unchanged). |
| `wafra_set_auto_renew(p_enabled)` | Approved partner | Turns auto-renewal on or off (requires a saved card to turn on). |
| `wafra_apply_for_pro(p_message)` | Approved partner | Submits a `pending` Pro application with a 3-month surplus snapshot. |
| `wafra_withdraw_pro_application()` | Approved partner | Marks a `pending` or `approved` Pro application `withdrawn`. |
| `wafra_review_pro_application(p_id, p_approve, p_note, p_campaign_status)` | Admin only | Approves or rejects a Pro application. |
| `wafra_set_campaign_status(p_id, p_status)` | Admin only | Updates social campaign status (`not_started`, `planned`, `running`, `done`). |
| `wafra_admin_extend_grace(p_partner_id, p_days, p_note)` | Admin only | Moves a `grace` or `suspended` business to `grace` with `p_days` added. |
| `wafra_run_subscription_jobs(p_now)` | `pg_cron` / Admin / Server | Suspends expired grace rows, processes auto-renewals, moves non-renewing active rows to grace. Idempotent. |
| `wafra_admin_run_jobs()` | Admin only | Admin wrapper calling `wafra_run_subscription_jobs(now())`. |
| `wafra_public_menu()` / `wafra_public_partners()` | Public (`anon` & `authenticated`) | Public feeds excluding `suspended` businesses, exposing `is_pro`, sorted Pro first. |

---

## 4. How to Change Plan Prices

All prices are read live from `public.subscription_plans` on the server (never hardcoded in the database functions). To change a price, run an `UPDATE` as a database admin (or in a new migration):

```sql
UPDATE public.subscription_plans
SET price_egp = 600
WHERE code = 'normal_monthly';
```

Changes apply immediately to new subscriptions and future automatic renewals. Active periods already paid keep the price locked when they were purchased. (Also update marketing display text on `business.html` if you change public pricing.)

---

## 5. How to Run Subscription Checks by Hand

Daily checks run automatically via **`pg_cron`** (`wafra-subscription-daily`, scheduled at `0 2 * * *` — **02:00 UTC daily**).

To run them manually at any time:

1. **From the Admin Dashboard (recommended):**
   Open `admin.html` as an admin → scroll to **Subscriptions desk** → click **Run checks now**. A toast shows how many businesses were suspended, renewed, or moved to grace.
2. **From SQL (Supabase SQL Editor):**
   ```sql
   SELECT public.wafra_run_subscription_jobs();
   ```
   To inspect the scheduled cron job:
   ```sql
   SELECT jobid, jobname, schedule, command, active
   FROM cron.job
   WHERE jobname = 'wafra-subscription-daily';
   ```
