# SAQR WhatsApp setup sheet (Timeline B, stage 1)

Companion to `docs/plans/whatsapp-customer-sign-in.md`. Everything here happens
outside the code, on **SAQR's** Meta account. Started 2026-12-23.

Meta changes its screens often; the click paths below are a guide. If a screen
looks different, note what you see and carry on with the same goal.

**Never put the access token, the 2-step PIN or any password in this file or in
a chat.** The token goes only into Jusour's WhatsApp settings page (B7).

## Progress

| # | Step | Status | Date | Notes |
|---|---|---|---|---|
| B1 | SAQR Meta Business account, you added as admin | ☐ | | |
| B2 | Dedicated SIM for SAQR's sender | ☐ | | |
| B3 | Meta developer app + privacy policy URL | ☐ | | |
| B4 | Number added, display name "SAQR" submitted | ☐ | | Meta review 1–3 days |
| B5 | Login-code template submitted | ☐ | | Meta review minutes–1 day |
| B6 | SAQR's card added; system user token created | ☐ | | |
| B7 | Settings entered in Jusour, test code received | ☐ | | needs Timeline A merged |
| B8 | Switch on for SAQR, cashiers briefed | ☐ | | |

Do **B1 and B2 in parallel today**: B2 (buying a SIM) is the only step that
needs a shop visit.

---

## Before you start: what to have ready

From SAQR's owner:
- Their personal Facebook account (Meta business accounts hang off a person).
  They must be able to log in on the day, or already have a Business account.
- SAQR's legal/trade name exactly as on the commercial register, the business
  address, a business email, and a phone.
- A card for Meta's charges (~$8–9 a month at SAQR's volume, ~$18 in the first
  month). Can be added later in B6.
- Optional, only if we verify later: commercial register (سجل تجاري) and tax card
  (بطاقة ضريبية), as clear photos or PDFs.

From you:
- Your own Facebook account, to be added as admin.

## B1. SAQR's Meta Business account

1. SAQR's owner opens **business.facebook.com** and logs in with their Facebook.
2. If SAQR has no business account: **Create account**.
   - Business name: SAQR's trade name (as customers know it).
   - Owner's name and the **business email**.
   - Confirm the email Meta sends.
3. **Settings → Users → People → Add**: your email, role **Admin** (full control).
   Accept the invite from your email.

Done when: you can open SAQR's business account from your own login.

## B2. Dedicated phone number

- Buy a new SIM (any operator) in SAQR's name, or use a SAQR number that is
  **not** on WhatsApp or WhatsApp Business.
- If you want SAQR's existing customer WhatsApp number instead, stop and check
  the coexistence question in the plan first. A number in use on the WhatsApp
  app cannot be registered until removed from it, and removing it loses that
  app's chat history.
- The SIM only has to receive **one SMS or call** for registration. Keep it in a
  phone at SAQR afterwards (it may be needed to re-verify).

Done when: the SIM is active and can receive an SMS.

## B3. Developer app and privacy policy

1. Open **developers.facebook.com** with your own login → **My Apps → Create app**.
2. Use case: **Other** (or "Connect with customers through WhatsApp"); app type:
   **Business**.
3. App name: `SAQR Jusour` (internal; customers never see it). Contact email:
   SAQR's business email. Business account: **SAQR's** (from B1).
4. In the app: **Add product → WhatsApp → Set up**. Choose SAQR's business
   account. Meta creates a WhatsApp Business Account and a **test number**.
5. App settings → Basic: **Privacy policy URL**. Use SAQR's privacy page (text in
   `docs/plans/whatsapp-privacy-policy.md`). Until that page is live in Jusour,
   any public page with the same text works (for example a public Google Doc
   or a Notion page).

Optional, useful: on **WhatsApp → API Setup**, the test number can send to up to
5 numbers you add. That lets us try the real API during Timeline A before SAQR's
number and name are approved.

Done when: the app shows a WhatsApp section with the test number.

## B4. SAQR's number and display name

1. **WhatsApp → API Setup → Add phone number** (or WhatsApp Manager → Phone
   numbers → Add).
2. Display name: **SAQR** (it must match the business; Meta rejects generic
   words). Category: Restaurant. Description and website: SAQR's menu link.
3. Enter the B2 number; receive the code by SMS or call; enter it.
4. Set a **6-digit two-step PIN** when asked. Keep it with SAQR's owner and in
   your password manager, not here.

Done when: the number shows "Connected", and the display name status shows
"Approved" (wait for Meta's review). Write the date in the progress table.

## B5. Login-code template

WhatsApp Manager → **Message templates → Create template**:

| Field | Value |
|---|---|
| Category | **Authentication** |
| Type | One-time passcode |
| Name | `customer_login_code` |
| Languages | **Arabic** (`ar`) and **English** (`en`): add both |
| Code delivery | **Copy code** |
| Add security recommendation | **On** ("For your security, do not share this code.") |
| Expiration warning | **On**, **10 minutes** |
| Copy-code button text | Arabic: `نسخ الرمز`; English: `Copy code` |

Meta writes the message text itself ("482913 is your verification code…"); we
can't change it. Submit; approval usually arrives in minutes.

Done when: both languages show "Active – Quality pending" or "Approved".

## B6. Payment card and access token

Card:
1. WhatsApp Manager → **Settings → Payment settings** (or Business settings →
   Billing & payments) → **Add payment method**: SAQR's card. Currency EGP or USD.

Permanent token:
1. Business settings → **Users → System users → Add**: name `jusour-api`,
   role **Admin**.
2. **Assign assets**: the app (from B3) with full control, and the WhatsApp
   account with full control.
3. **Generate new token**: app = the B3 app; expiry **Never**; permissions
   `whatsapp_business_messaging` and `whatsapp_business_management`.
4. Copy the token **once** into your password manager. It isn't shown again.

Done when: the card shows as the default payment method and the token is saved
in your password manager.

## B7. Enter SAQR's settings in Jusour (after Timeline A is merged)

Collect these from WhatsApp Manager / API Setup:

| Jusour field | Where to find it |
|---|---|
| Phone number ID | API Setup, under the number (a long number, not the phone itself) |
| WhatsApp Business Account ID | API Setup, or WhatsApp Manager → Account info |
| Access token | your password manager (B6) |
| Template name | `customer_login_code` |
| Template languages | `ar`, `en` |
| Display name | `SAQR` |

Then in Jusour: **Settings → WhatsApp** → fill in → **Send test code** to your
own phone. The code should arrive in a chat named **SAQR**.

## B8. Turn it on

1. Jusour → company settings → **Customer sign-in: on**.
2. Order once from the public menu on your phone; confirm the number on the
   status page; check that the next visit shows "Hi, <name>".
3. Tell SAQR's cashiers: online orders with **Verified number** come from a
   customer who proved the phone is theirs.

## After go-live

- Week 1: in Jusour, codes sent vs. confirmed. In WhatsApp Manager, the number's
  quality rating stays green.
- Monthly: Meta's bill on SAQR's card vs. Jusour's "codes sent this month".
