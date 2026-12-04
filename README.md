# Wafra (وفرة)

**Wafra** is a surplus food marketplace and meal-donation platform connecting **customers**, **food businesses (partners)**, **charities**, and **platform admins** across Egypt.

- **Frontend:** Static HTML, CSS, and vanilla JavaScript (no build step required), deployed on **Vercel**.
- **Backend:** **Supabase** (PostgreSQL, Row Level Security, RPCs, Supabase Auth, Storage, and `pg_cron` scheduled jobs).

---

## Repository Structure

All public HTML pages stay at the repository root so clean URLs, Vercel routes, and Supabase Auth redirect URLs work without rewrites. All shared styles, scripts, media, database migrations, and docs are grouped by type:

```text
Waffra/
├── *.html                       # Application pages (grouped by role below)
├── assets/
│   ├── css/                     # Shared stylesheets
│   │   ├── site-chrome.css      # Global navbar, footer, cart drawer & mobile menu
│   │   ├── public-menu.css      # Meal cards, Pro badges & Meal Details modal
│   │   ├── admin.css            # Shared layout & components for dashboards
│   │   ├── auth-support.css     # Forgot/reset password & business support pages
│   │   └── demo-payment.css     # Demo payment banner styling
│   ├── js/                      # Shared JavaScript modules
│   │   ├── supabase-client.js   # Supabase client init, profile/role lookup & sign-out
│   │   ├── site-chrome.js       # Injects shared header, footer & cart drawer
│   │   ├── public-menu.js       # Loads live public meals/partners & Add to Cart
│   │   ├── wafra-store.js       # Shared cart, order history, notifications & helpers
│   │   ├── supabase-order-flow.js # Live Supabase checkout, order & payment submission
│   │   ├── admin-common.js      # Role guard & Supabase helpers for dashboards
│   │   └── business-onboarding.js # Partner signup, document staging & approval status
│   ├── images/                  # Active site images & charity logos
│   └── videos/                  # Homepage hero video
├── supabase/
│   ├── migrations/              # Ordered SQL migrations (RLS, RPCs, subscriptions, cron)
│   └── seed_business_setup.sql  # Optional local/test seed helper
├── scripts/
│   └── verify.cjs               # Zero-dependency syntax, link, media & secret checker
├── docs/
│   ├── subscription.md          # Business subscription plans, rules, RPCs & cron guide
│   ├── business-seed-prompt.md  # Prompt reference for seeding test businesses
│   └── work-logs/               # Historical development logs
├── SECURITY.md                  # Role model, RLS rules, demo payments & Auth redirect URLs
├── vercel.json                  # Legacy URL redirects (/find-food.html, /home.html)
└── favicon.ico                  # Browser root favicon
```

---

## Page Directory

### Public Pages
| Page | Purpose |
|---|---|
| `index.html` | Homepage (hero video, featured surplus meals, donation CTA) |
| `explore-meals.html` | Browse, filter, and add live partner surplus meals to cart |
| `donation.html` | Browse meals available for donation to partner charities |
| `business.html` | "For Business" landing page, subscription plans & Pro donation discount |
| `about.html` | About Wafra & mission |
| `contact.html` | Contact form (writes to `contact_inquiries` in Supabase) |
| `faqs.html` | Frequently asked questions |
| `privacy.html` / `terms.html` | Legal policies |
| `home.html` | Legacy redirect to `index.html` (also configured in `vercel.json`) |

### Authentication & Onboarding
| Page | Purpose |
|---|---|
| `login.html` | Sign in (routes by `public.users.role` to customer, partner, charity, or admin) |
| `signup-choice.html` | Choose between Customer or Business registration |
| `signup.html` | Customer account registration |
| `business_signup.html` | Business partner application & verification document staging |
| `business-pending.html` | Post-confirmation partner onboarding & approval status page |
| `business-support.html` | Partner support links & guidance |
| `forgot-password.html` / `reset-password.html` | Supabase password recovery flow |

### Customer Checkout, Tracking & Account
| Page | Purpose |
|---|---|
| `checkout.html` | Review cart, delivery address & charity choice (authenticated) |
| `payment.html` | Choose Cash on Delivery or Card payment (authenticated) |
| `card-payment.html` | Demo Visa/Mastercard submission (`pending` until admin confirms) |
| `track-delivery.html` | Live order tracking (waits for admin confirmation on card orders) |
| `account.html` | Profile, My Orders, My Donations, Saved Addresses, Notifications & Settings |

### Role Dashboards
| Page | Role | Purpose |
|---|---|---|
| `business-admin.html` | `partner` | Manage menu items, stock, incoming orders, surplus donations & subscription |
| `charity.html` | `charity` | Accept/decline donations, mark picked up & log beneficiary deliveries |
| `admin.html` | `admin` | Verify partners/charities, confirm/reject payments, manage subscriptions & Pro |

---

## Local Development

No build step or bundler is required. Serve the repository root with any static HTTP server:

```bash
# Using Node
npx serve .

# Or using Python
python -m http.server 3000
```

Then open `http://localhost:3000` in your browser.

> **Tip:** Avoid opening pages directly via `file://` — Supabase Auth redirects and module checks expect an `http://localhost` or `http://127.0.0.1` origin.

---

## Database & Migrations

SQL migrations live in [`supabase/migrations/`](supabase/migrations/) in chronological order and are designed to be idempotent.

Key documentation:
- **[SECURITY.md](SECURITY.md)** — RLS design, role guards, verification document storage, demo payments, and required Supabase Auth redirect URLs.
- **[docs/subscription.md](docs/subscription.md)** — Free trial limits, grace period, Pro donation discount formula, server RPCs, and the daily `pg_cron` job.

---

## Maintenance Guidelines

1. **Keep HTML pages at repo root** so Vercel URLs and Supabase Auth `redirectTo` targets stay intact.
2. **Place shared CSS in `assets/css/` and shared JS in `assets/js/`** — avoid duplicating helpers inline across pages.
3. **Never commit secrets or card data** — only the Supabase publishable key belongs in `assets/js/supabase-client.js`; full card numbers and CVCs are never stored, logged, or sent.
4. **Check links and script syntax before pushing** — run the built-in verification script:
   ```bash
   node scripts/verify.cjs
   ```
   It checks all external and inline JS syntax, local `href`/`src` links, unused media, and accidental secret leaks.
