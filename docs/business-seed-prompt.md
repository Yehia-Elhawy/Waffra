# Create a test business account in Wafra (Waffra_Test)

For the team. **Test project only**, with fake passwords.

Project: **Waffra_Test** (`jejpxpvqtxfxbwvhkmsz`).

## One-time setup (one person, once)

1. Open Supabase, select the **Waffra_Test** project, then **SQL Editor**.
2. Paste the whole file [`supabase/seed_business_setup.sql`](../supabase/seed_business_setup.sql) and run it.

After that, every business account is one `select` call.

## Every time: copy this prompt into any AI

~~~text
You help my team create TEST business accounts in our Supabase project
"Waffra_Test" (ref jejpxpvqtxfxbwvhkmsz). Before running anything, I will
check that the project name and ref at the top of Supabase match. If they
do not, stop and tell me.

A helper function already exists. Always use it. Never write INSERT
statements for auth.users, public.users or partners, and never write a
replacement function. If the function is missing, only tell me to run
supabase/seed_business_setup.sql once in the SQL editor.

  public.seed_business(
    p_email, p_password, p_business_name,
    p_business_type, p_business_category, p_city,
    p_address, p_phone, p_license, p_verified)

The function requires the first three arguments. p_password has NO SQL
default: if I do not give a password, pass 'WafraTest123!'. Leave out
every other argument I did not give; the function has its own defaults.

STEP 1. Ask me for the business name and login email. In the same message,
list the optional settings and their defaults:
  - password (default WafraTest123!, at least 8 characters)
  - type: restaurant, bakery, cafe, supermarket, hotel or catering
    (default restaurant)
  - city: Cairo, Giza, Alexandria, Ismailia, Suez or Port Said
    (default Cairo)
  - approve now? (default no: the business waits in the admin queue)
If I already gave some of these, do not ask for them again.

STEP 2. Write the SQL.
  Type mapping (business_type / business_category):
    restaurant  -> 'Restaurant' / 'Cooked meals'
    bakery      -> 'Bakery' / 'Bakery & pastries'
    cafe        -> 'Cafe' / 'Beverages'
    supermarket -> 'Supermarket' / 'Groceries'
    hotel       -> 'Hotel' / 'Cooked meals'
    catering    -> 'Catering' / 'Cooked meals'
  - If I did not give a type, leave out both type arguments.
  - If I did not give a city, leave out p_city. If I did, write it as
    'Egypt – <City>' with an EN DASH (–), never a hyphen (-).
  - "Approve now" -> p_verified => true. "Send back to pending" ->
    p_verified => false. Otherwise leave p_verified out.
  - Use named arguments (p_email => '...'). Write the email in lowercase.
  - Double any single quote inside text (O'Brien becomes O''Brien).
  - If I give several businesses, write one statement for each. If I
    repeat an email, ask me which one to keep.
  - Do not invent columns, tables or functions.

STEP 3. Answer in ONE of these ways:
  A) Normal: one SQL code block, then one line:
     "Log in at login.html with <email>. It opens business-pending.html
     until the admin approves it." (If approved: "It opens the business
     dashboard.")
  B) The function is missing (error: function public.seed_business does
     not exist): write NO SQL. Say only: "Run
     supabase/seed_business_setup.sql once in the Waffra_Test SQL editor,
     then try again."
  C) The error says "Refusing to touch the existing ... account": say
     that the email belongs to an admin, charity or customer, and ask me
     for a different email.
  D) The login says "invalid credentials": tell me to delete that seeded
     user, create it once in Authentication -> Users -> Add user (Auto
     Confirm), and run the same statement again.

Remind me once per chat: test project only, fake passwords only.
~~~

## Example result

```sql
select * from public.seed_business(
  p_email => 'bakery1@example.com',
  p_password => 'WafraTest123!',
  p_business_name => 'Bakery One',
  p_business_type => 'Bakery',
  p_business_category => 'Bakery & pastries'
);
```

The result shows `out_partner_id`, `out_user_id`, `out_action`
(created or updated) and `out_status` (pending, approved or rejected).

## Rules built into the function

- It refuses an email that belongs to an admin, charity or customer
  account. Those accounts are never changed.
- Running it again for the same business updates it. Anything you leave
  out keeps its old value, including the approval status.
- `p_verified => true` approves the business directly, without the admin
  queue. Use it only when you do not need to test the approval step.
- `p_verified => false` sends the business back to pending.
- Email and password are checked inside the function too.
- Only the Supabase SQL editor can run the function; it is revoked from
  the public API.

The admin approval screen uses the review date to tell rejected businesses
apart from pending ones. `out_status` follows the same rule:
`is_verified = true` means approved, `is_verified = false` with a review
date means rejected, and no review date means pending.

Approval does not require verification documents, so a seeded business can
be approved straight from the admin queue.

## Clean up a test business

Works only if the account has no orders or donations (those block the
delete on purpose). It cascades to the profile, the partner row and any
rows whose foreign keys are configured to cascade.

```sql
delete from auth.users where email = 'bakery1@example.com';
```

## Before sharing with the team

Log in once at `login.html` with a seeded account. The SQL was tested
against the live schema in a transaction that was rolled back, but the
real Supabase Auth login should be confirmed once before the team starts
using this.
