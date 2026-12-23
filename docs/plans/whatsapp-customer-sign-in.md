# Public menu: customer sign-in by WhatsApp code

Status: PLAN 2026-12-21, nothing built. Split into two timelines 2026-12-22.
2026-12-23: staged SaaS approach (company's own WhatsApp first, Jusour shared
number later) and the customer journey added. Decisions CONFIRMED by the user
2026-12-23; Timeline B started (setup sheet: docs/plans/whatsapp-setup-saqr.md).
Restaurant vertical first (SAQR).

## Goal

Know that the customer ordering from the public menu is the owner of the phone
number they type, and recognise them again on later visits, without passwords,
email or an account page.

- The phone number **is** the account. A 6-digit code sent by WhatsApp proves it.
- After one code, the device is remembered for a long time. No code on later orders.
- New phone or cleared browser data: a new code. History and points live on the
  server, so nothing is lost.
- Ordering never waits for a code. A guest can still order as today.

Out of scope now: customer profile page, loyalty redemption online, two-way
chat, order-status or promotion messages on WhatsApp (status stays on free push
notifications), Meta Embedded Signup. This plan only builds the gate they will
all sit behind.

## Customer journey (SAQR online menu)

The customer is never asked to sign in before ordering. The question comes
after the order is sent, once per phone.

| # | On the SAQR menu (screen) | Message the customer receives |
|---|---|---|
| 1 | Opens the menu: SAQR name and logo, a small **Sign in** link in the header. No pop-up. | — |
| 2 | Checkout: name, phone, address, payment. **No code asked.** Sends the order. | — |
| 3 | Order status page: "Order sent to SAQR, waiting for the branch." Card: **Keep your orders and points**, confirm 010•••3589. Buttons **Confirm on WhatsApp** / **Not now**. "Not now" ends here; the order goes on as a guest order. | — |
| 4 | Code screen: "We sent a 6-digit code on WhatsApp from **SAQR**" (or "from **Jusour**" when the code comes from the shared number). Code box, **Resend in 60 s**, "Carry on as guest". | **WhatsApp**, chat named **SAQR** (company's own number) or **Jusour** (shared number): "**482913** is your verification code. For your security, do not share this code. This code expires in 10 minutes." + **Copy code** button. The wording is fixed by Meta; only the chat name differs. |
| 5 | Code typed: "**Number confirmed.** You're signed in on this phone." Back to the order status. | — |
| 6 | Status updates live on the page while the order is prepared. | **Push notification** from the SAQR menu app (free): "Your order was accepted", "Out for delivery". Not WhatsApp. |
| 7 | Next visit, same phone: header says **Hi, <first name>**; checkout already filled, phone locked; past orders and points shown. **No code.** | — |
| 8 | New phone or cleared browser: taps **Sign in**, types the phone, gets a new code (steps 4–5). History and points are still there. | One code, as in step 4 |

Names the customer sees:
- Menu, checkout, status and sign-in screens: always the restaurant (**SAQR**).
- WhatsApp chat name: the restaurant when it has its own number (SAQR does);
  **Jusour** when the code goes through the shared number (stage 2 clients
  without their own). The code screen always says which name to look for.
- Push notifications: the restaurant's menu app.

## SaaS approach: who sends the code (staged)

Rule in code: **a company's own WhatsApp account first; Jusour's shared account
as the fallback; neither = sign-in not offered.**

| Stage | When | Login codes sent from | Restaurant messages later (updates, chat, promos) | Setup |
|---|---|---|---|---|
| 1 | Now (SAQR; Jusour not registered yet) | SAQR's own number, under SAQR's own Meta account and card | SAQR's own number | You do it by hand with SAQR, once (~1–2 hours plus Meta's reviews) |
| 2 | First few clients | Client's own number if set up; otherwise **Jusour's shared number** (included in the subscription, fair-use ceiling e.g. 3,000 codes a month) | Client's own number, sold as an add-on ("Your own WhatsApp") | You do each client by hand; fine up to ~10 clients |
| 3 | Jusour registered as a business | Same as stage 2; Jusour verified, so the shared number gets higher limits | Clients connect their own number themselves through Meta **Embedded Signup** (a "Connect WhatsApp" button; needs Jusour to be a verified Meta Tech Provider) | Self-service, ~10 minutes per client |

Why both:
- Login codes are brand-neutral (Meta's fixed wording) and cheap, so a shared
  Jusour number is fine for them and needs no setup per client.
- Anything carrying the restaurant's brand, or that the customer replies to,
  must come from the restaurant's own number: replies go to the sender, the
  customer expects the restaurant's name, and blocked promotions lower that
  number's quality rating only (on a shared number every client would suffer).
- Promotions cost ~15× a login code; the restaurant pays Meta directly on its
  own card.

Jusour's legal registration is **not** needed for SAQR (stage 1). It **is**
needed before either route scales: more than 250 people a day on the shared
number, and Tech Provider status for Embedded Signup.

## Cost (from SAQR data, see the 2026-12-21 estimate)

About $0.0041 per code with VAT (Meta's Egypt authentication rate $0.0036).
SAQR: about $18 once when regulars first sign in, then about $8–9 a month,
**billed by Meta to SAQR's own card** (stage 1). Codes on the Jusour shared
number (stage 2) are Jusour's cost, included in the subscription. Asking for a
code on every order would be about $49 a month, which is why the device is
remembered.

## Decisions (confirmed 2026-12-23)

1. **Sender:** the company's own WhatsApp account first, Jusour's shared account
   as fallback (see the stages above). Both through Meta's WhatsApp Cloud API
   directly, no provider markup. SAQR starts on its own account.
2. **Per-company switch**, `Company#customer_sign_in` (default off). It can only
   be turned on when a sender is ready (own or shared). Off = today's behaviour
   exactly.
3. **When we ask:** on the order status page right after sending (journey step
   3), and from a "Sign in" link in the menu header. Never in the checkout path.
4. **Remembered for 180 days**, sliding: each visit pushes it forward. The
   customer can sign out; signing out removes that device only.
5. **A verified phone creates the Customer** if none exists (today a customer is
   created only when a cashier accepts the first order). Spam cannot verify, so
   the reason for waiting does not apply to verified phones. Unverified orders
   keep today's rule.
6. **Codes:** 6 digits, valid 10 minutes, 5 wrong tries locks that code. Stored as
   a digest, never in plain text.
7. **Fallback** when WhatsApp fails or the customer has no WhatsApp: they carry on
   as a guest. SMS fallback is a later decision, not in this build (Google's SMS
   is ~$0.16 per message to Egypt, about 40× WhatsApp).

## Two timelines

The work splits into two tracks that run **at the same time**:

- **Timeline A, in the code base:** everything we build, test and merge. It
  doesn't wait for Meta: a fake sender stands in for WhatsApp until the real
  account exists.
- **Timeline B, outside the code:** accounts, approvals, payments and
  configuration with Meta/WhatsApp and SAQR. Meta's reviews take days, so B
  should **start first**.

They meet at **go-live**.

```
          Week 1            Week 2            Week 3            Week 4
A code    A1 A2 ─────────── A3 A4 ─────────── A5 A6 A7 ──────── merge (switch off)
B SAQR    B1 B2 B3 ─(Meta name/template review: days)─ B4 B5 B6 ── B7 settings ─ B8 SAQR on
                                                                   ▲
                                                go-live needs A merged + B1–B6 done
B later   (no date) L1 Jusour registered → L2 shared number → L3 verified → L4 Tech Provider
```

The weeks are a rough guide. Meta's reviews of the display name and the
template are the part we can't control.

---

## Timeline B: outside the code (your actions)

Nothing here is code.

### B for SAQR (stage 1, now)

Done by you together with SAQR's owner, on **SAQR's** Meta account (SAQR owns
it; you are added as an admin). In order; each step needs the one before it
unless noted.

| # | Action | Where | Waits for | Typical time |
|---|---|---|---|---|
| B1 | Create (or use) **SAQR's Meta Business account**, owned by SAQR's owner; add yourself as admin | business.facebook.com | — | 1 hour |
| B2 | Get a **dedicated phone number** for SAQR's sender: a SIM that is **not** on the WhatsApp app (or remove it from the app first). It must receive one SMS or call for registration | Mobile operator | — (parallel with B1) | 1 day |
| B3 | Create a Meta developer **app** (type Business) in SAQR's account, add the WhatsApp product; publish a **privacy policy URL** (a page on SAQR's menu site or jusour-erp.com) | developers.facebook.com | B1 | 1 hour |
| B4 | Add the number to SAQR's WhatsApp Business Account, set the **display name** "SAQR" (Meta reviews the name) | WhatsApp Manager | B2, B3 | Review: 1–3 days |
| B5 | Submit the **authentication message template** (Arabic + English), copy-code button, 10-minute expiry | WhatsApp Manager → Templates | B4 | Review: minutes–1 day |
| B6 | Add **SAQR's card** as payment method; create a **system user** with a permanent access token | WhatsApp Manager → Payment; Business settings → System users | B4 | 30 min |
| B7 | Enter SAQR's WhatsApp settings in Jusour (phone number id, account id, token, template name) and press **Send test code** to your own phone | Jusour admin → WhatsApp settings (built in A6) | B5, B6 and A merged | 15 min |
| B8 | Turn on **Customer sign-in** for SAQR; brief SAQR's cashiers on the "Verified number" mark | Jusour admin; SAQR | B7 | Same day |

Optional, any time: **business verification of SAQR's account** with SAQR's
commercial register and tax card. Not needed at SAQR's volume (~70 codes a day
against the 250-a-day limit for unverified accounts), but it lifts the limit and
removes doubt if the first days after launch run high.

After go-live:
- Week 1: check codes sent vs. confirmed. A low ratio means delivery problems
  or confusing wording.
- Monthly: check Meta's bill on SAQR's card against the "codes sent this month"
  count in Jusour.

### B later (stages 2–3, no date)

| # | Action | Needed for |
|---|---|---|
| L1 | Register Jusour as a business (e.g. sole proprietorship: commercial register + tax card; ask an accountant) | everything below; also client invoicing and taxes |
| L2 | Jusour's own Meta Business account, a dedicated number, display name "Jusour", the same template; Heroku config vars `WHATSAPP_PHONE_NUMBER_ID`, `WHATSAPP_ACCESS_TOKEN`, `WHATSAPP_AUTH_TEMPLATE` | the shared fallback sender (stage 2). Works unverified up to 250 people a day across all clients |
| L3 | Business verification of Jusour's Meta account | the shared number past 250 a day |
| L4 | Apply as a Meta **Tech Provider**; app review for Embedded Signup | clients connecting their own number themselves (stage 3) |
| L5 | Per new client in stage 2: repeat B1–B8 with the client (or skip it and use the shared number) | each client's own sender |

---

## Timeline A: in the code base (what we build)

All of it can be built and tested before Meta is ready (fake sender). It is
merged with the switch **off**, so it changes nothing for anyone until B8. It
supports all three stages from the start, so nothing is rebuilt later.

| # | Step | Waits for |
|---|---|---|
| A1 | Data: tables, columns, company switch, company WhatsApp account | your OK on the decisions |
| A2 | Sending the code: sender choice (own → shared → none), WhatsApp client, fake sender, limits | A1 |
| A3 | Checking the code, remembering the device (cookie) | A1 |
| A4 | Public pages: the journey above (sign-in screens, menu header, checkout, status card, recent orders) | A2, A3 |
| A5 | Verified mark on online orders for the cashier | A3 |
| A6 | Admin: WhatsApp settings page with Send test code, the switch, codes-this-month count, devices on the customer page | A1, A2 |
| A7 | Tests, local browser check (with you watching), merge and deploy with the switch off; migrations on Heroku | A1–A6 |

Details of each step follow.

### A1. Data

- `whatsapp_accounts` (one per company, mirrors `PaymentGatewayAccount`: the
  company signs up with Meta itself, so its messages bill to its own card):
  company_id (unique), phone_number_id, business_account_id, access_token
  (`encrypts`), auth_template_name, auth_template_language, display_name,
  enabled, last_test_at, timestamps.
- `customer_phone_codes`: company_id, phone (normalised by
  `Phones::EgyptianMobile.normalize`), code_digest, expires_at, attempts,
  consumed_at, ip, user_agent, sender (`own` | `shared`), whatsapp_message_id,
  timestamps. Index (company_id, phone, created_at), (ip, created_at),
  (company_id, created_at) for the monthly count.
- `customer_devices`: company_id, customer_id, token_digest (unique), user_agent,
  last_seen_at, expires_at, signed_out_at, timestamps. One row per remembered
  browser. The cookie holds the raw token; only its digest is stored.
- `customers.phone_verified_at` (datetime, null).
- `companies.customer_sign_in` (boolean, default false, not null).
- Migrations in raw SQL style per the migration rules; real clock timestamps.

### A2. Sending the code

- `WhatsApp::Sender.for(company)`: the company's enabled `WhatsappAccount` if
  ready; else the Jusour shared account from ENV
  (`WHATSAPP_PHONE_NUMBER_ID` / `WHATSAPP_ACCESS_TOKEN` / `WHATSAPP_AUTH_TEMPLATE`)
  if set; else nil (sign-in not offered). In development and test,
  `WhatsApp::FakeSender` when neither is set. The result says which one
  (`own` / `shared`), so the code screen can name the chat (journey step 4).
- `WhatsApp::CloudApi` (httparty, already in the Gemfile): one method,
  `send_auth_code(phone:, code:, locale:)`, posting the authentication template
  with its copy-code button to
  `graph.facebook.com/<version>/<phone_number_id>/messages`. Phone sent as
  `20xxxxxxxxxx`. Returns the message id or raises a clear error.
- `WhatsApp::FakeSender`: logs the code (`Rails.logger` + a
  `tmp/whatsapp_codes.log` line), so local browser checks can read it.
- `CustomerSignIn::RequestCode` service:
  - normalise phone; refuse invalid.
  - refuse a phone whose Customer is blocked (same message as a sent code, so
    blocking is not revealed).
  - limits, counted from `customer_phone_codes` like
    `OnlineOrders::SubmitService` counts requests: 1 per phone per 60 s,
    5 per phone per day, 10 per IP per hour, and a company-wide daily ceiling
    (default 500) as a cost cap against message-pumping abuse. On the shared
    sender, also the company's monthly fair-use ceiling (default 3,000).
  - create the code row, send through `CustomerSignIn::SendCodeJob` so a slow
    Meta call never holds the page.
- Failed sends are logged with the reference only (error-page rule); the
  customer sees "We couldn't send the code, you can still order".

### A3. Checking the code and remembering the device

- `CustomerSignIn::VerifyCode` service: latest unconsumed, unexpired code for
  (company, phone); compare digests in constant time; count the attempt; on
  success mark consumed, find the customer with
  `OnlineOrders::FindOrCreateCustomer.lookup` (so the cashier-typed shapes still
  match) or create it with the typed name, set `phone_verified_at`, create a
  `customer_devices` row.
- Cookie: `jusour_customer_<company id prefix>`, signed, httponly, secure,
  SameSite=Lax, path `/m/<company_slug>` (and the storefront host for custom
  domains later), expires with the device row. **Not in the Rails session**
  (the session cookie already hit CookieOverflow; see the Redis session note).
- `CurrentMenuCustomer` concern for the public controllers: reads the cookie,
  finds an active device, checks it belongs to `@company`, slides
  `last_seen_at`/`expires_at` at most once a day, exposes `current_customer`.
- Saved menu app (MenuApp, scope `/m/<company>/`): the cookie path above lies
  inside that scope, so the app sees it. On iPhone the home-screen app keeps its
  own cookies apart from Safari, so a customer who signed in in Safari signs in
  once more inside the app (one more code). Accepted, not worked around.
- Linking existing duplicates: if the phone matches more than one customer
  (merged_into_id chains), use the surviving one, as the existing lookup does.

### A4. Public pages (the journey)

- Routes under the existing `m/:company_slug` scope:
  `GET sign-in`, `POST sign-in/code`, `POST sign-in/verify`, `DELETE sign-in`.
  `Public::CustomerSignInsController`, using `PublicMenuScoped`.
- Journey step 1: menu header "Sign in" when signed out; "Hi, <first name>" when
  signed in (step 7). Shown only when the switch is on and a sender is ready.
- Step 2: checkout unchanged for guests. Signed in: name and phone pre-filled,
  phone locked (shown, not editable), "Not you? Sign out" link.
- Step 3: order status page, signed out: the "Keep your orders and points" card
  with the order's phone masked (010•••3589), **Confirm on WhatsApp** and
  **Not now**. "Not now" hides the card for that order.
- Steps 4–5: phone screen (when opened from the header) → code screen. Arabic
  first, arabic-numerals controller on both inputs, `autocomplete="one-time-code"`
  on the code field, resend with a 60 s countdown, "Carry on as guest" always
  visible, "from SAQR" / "from Jusour" by the sender used. Success message,
  then back to where the customer came from.
- Step 7: recent orders bar filled from the server for a signed-in customer
  (their online requests and orders, last 30 days) instead of localStorage.
  Signed-out visitors keep today's localStorage behaviour. On first sign-in,
  the localStorage tokens are sent once so orders made as a guest with the same
  phone attach to the customer.

### A5. Using the verified identity

- `OnlineOrderRequest.verified_phone` (boolean): set when the request was sent by
  a signed-in customer whose phone matches. `SubmitService` links the customer
  directly in that case.
- POS online request card and "Who is this?" check (`OnlineOrders::CustomerCheck`):
  show a "Verified number" mark. It replaces guesswork for the cashier; the
  trust rules themselves are unchanged in this build.
- Push: the browser's push subscription may later attach to the customer; not
  in this build (PushSubscription is per staff user today).

### A6. Admin

- **WhatsApp settings** page per company (owner only; like the Paymob account
  page): the fields from B7, token shown masked, **Send test code** to a typed
  phone, last test time and result. Read-only line: which sender is in use
  (own / Jusour shared / none).
- Company settings: the Customer sign-in switch (owner only, refused when no
  sender is ready) and a read-only count of codes sent this month, split own /
  shared.
- Customer show page: "Phone verified" with the date, and a list of remembered
  devices with a "sign out" icon button per device.

### A7. Tests

- Sender choice: own account ready → own; own missing or disabled → shared when
  ENV is set → none otherwise; switch cannot turn on with no sender.
- RequestCode: invalid phone refused; each limit, including the shared monthly
  ceiling; blocked customer gets the same answer and no message; switch off
  refuses.
- VerifyCode: right code signs in; wrong code counts; 5 wrong locks; expired and
  consumed codes refused; existing customer typed as `010 6038 3589` matched, no
  duplicate; new phone creates a customer with `phone_verified_at`.
- Cookie: wrong company's cookie ignored; signed-out and expired devices ignored;
  sliding expiry updates at most once a day.
- Checkout: signed-in phone cannot be changed in params (server uses the
  customer's phone); guest flow unchanged with the switch off and on.
- Status card: shown signed out, hidden signed in and after "Not now".
- CloudApi: request body matches Meta's template format (stubbed HTTP), with the
  company's own token vs. the shared token.

## Go-live: where the two timelines meet

1. **A done:** merged and deployed with the switch off; migrations ran on Heroku.
2. **B1–B6 done:** SAQR's account, number, name and template approved, SAQR's
   card and token ready.
3. **B7:** SAQR's settings entered in Jusour; a real test code arrives from the
   "SAQR" chat.
4. **B8:** switch on for SAQR.

If A finishes first, it waits safely (switch off). If B finishes first, the
account sits ready and costs nothing until codes are sent. Timeline "B later"
doesn't block SAQR's go-live.

## Open questions

- SAQR's existing customer WhatsApp number: Meta now lets some numbers stay on
  the WhatsApp Business app while also using the API ("coexistence"). If SAQR
  wants its known number as the sender, check whether it qualifies; otherwise
  use a new number (the plan's default).
- Whether Meta approves the display name and the template for an account that
  isn't verified: free to try in B4–B5; if refused, verify SAQR's account with
  its papers (the optional step).
- Should a signed-in customer skip the pay-first / max-amount limits on the
  public menu (they are proven, but still unknown otherwise)? Default: no change.
- Storefront (distribution) later: same tables and service, its own pages.
