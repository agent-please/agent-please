# Native billing setup

Agent Please sells prepaid credits through Apple App Store and Google Play
consumable products. The backend is the only component that grants credits.

## Products

Create these products in both stores with matching localized prices. Product
ids are intentionally identical across stores.

| Product id | Price (USD) | Credits | Type |
| --- | --- | --- | --- |
| `credits_100` | $0.99 | 100 | Consumable / one-time product |
| `credits_500` | $4.99 | 500 | Consumable / one-time product |
| `credits_1000` | $9.99 | 1,000 | Consumable / one-time product |
| `credits_10000` | $99.99 | 10,000 | Consumable / one-time product |

App Store prices use the nearest available price point, so the exact $1/$5/$10/$100
values cannot be selected. Both stores sell in all available countries/regions;
Apple and Google collect and remit indirect taxes as merchant of record.

One credit is one cent of charged usage. Billing is per conversation, not per
provider API call: starting a live conversation deducts
`BILLING_CONVERSATION_CREDITS` (default 1), and stopping and resuming it deducts
the same amount for the new session. Thinking, vision, and decision operations
that run as part of a conversation are not billed separately. The starter grant
is 100 credits once per account (`BILLING_STARTER_CREDITS`), which currently
means 100 conversations.

The per-conversation price is deliberately simple. Before setting final pack
pricing, measure average conversation duration from the live-session records
and provider cost from the provider billing exports; at 1 credit ($0.01) per
conversation, the current packs only break even if an average conversation
costs less than about one cent.

## TODO: Sustainable per-conversation pricing

- [ ] Measure average conversation duration and provider cost, including
      context rebilling across turns.
- [ ] Set `BILLING_CONVERSATION_CREDITS` and store prices to sustain the target
      margin from monthly aggregate revenue and provider spend.
- [ ] Decide whether long conversations need a duration cap or an additional
      credit after a fixed interval.

## Apple

- Bundle id: `com.atmzaiinformationtechnologyltd.agentpleaseios`.
- The app uses StoreKit 2 with `appAccountToken` set to the account UUID.
- The Worker uses the **Agent Please Billing** In-App Purchase key
  (`2W76DQ6275`) from App Store Connect (Users and Access → Integrations →
  In-App Purchase), plus the issuer id `0dd957d2-ba66-40a7-99a2-fd8eaade0ce5`.
  The private key, issuer, and key id are stored as
  `BILLING_APPLE_PRIVATE_KEY`, `BILLING_APPLE_ISSUER_ID`, and
  `BILLING_APPLE_KEY_ID` in the production Worker secrets.
- Set `BILLING_APPLE_ENVIRONMENT=production` in production. A production
  lookup falls back to Sandbox on HTTP 401/404 because Apple returns 401 until
  the app is approved and App Review/TestFlight use Sandbox transactions. Set
  `sandbox` only on a dedicated test deployment that must never query
  production.
- App Store Server Notifications V2 is configured for both production and
  sandbox at `https://api.agentp.lease/billing/apple/notifications`.
- The app finishes a transaction only after the Worker verifies and credits it.
  Restore uses `AppStore.sync()` and re-sends known transactions; the wallet is
  idempotent on the store transaction id.
- Apple's system payment sheet is not customizable with per-product artwork.
  It shows the app's App Store identity, which can be a placeholder until the
  app is approved and live. The in-app Credit packs use per-pack SF Symbols
  (iOS) and Material icons (Android); do not treat the system sheet as a
  customizable surface.
- The dedicated Sandbox tester is `agent-please-sandbox@atmz.ai` (United
  States). Its email and age-encrypted password are stored as
  `AGENT_PLEASE_APPLE_SANDBOX_TESTER_EMAIL` and
  `AGENT_PLEASE_APPLE_SANDBOX_TESTER_PASSWORD` in the root `mise.toml`. Sign in
  once on the test device under Settings → Developer → Sandbox Apple Account;
  do not use a personal Apple ID for purchase testing. The local StoreKit test
  does not need this account.
- TestFlight build 22 was uploaded on 2026-12-16 with the matching WebRTC
  dSYM. The `Agent Please Internal` group has access to all builds, so it will
  appear there after Apple finishes processing.

## Google Play

- Package: `com.atmzaiinformationtechnologyltd.agentplease`.
- Create the one-time products above and ensure they are consumable. The app
  sets `obfuscatedAccountId` to the lowercase SHA-256 hex of the account UUID.
- The Worker uses the existing
  `agent-please-play-publisher@saikat-1-510608.iam.gserviceaccount.com` service
  account, stored as `BILLING_GOOGLE_SERVICE_ACCOUNT_JSON` in the production
  Worker secrets. It has only **View financial data** and **Manage orders and
  subscriptions** in addition to its release permissions.
- The Worker verifies `purchases.products:get` and consumes the purchase after
  verification. The client never consumes or acknowledges purchases.
- Real-time developer notifications are configured on
  `projects/saikat-1-510608/topics/agent-please-play-billing` with the
  `agent-please-play-billing-push` subscription to
  `https://api.agentp.lease/billing/google/notifications`. Notifications are
  hints only; the Worker re-reads the purchase and checks voided state before
  adjusting the wallet.

## Verification checklist

- [x] Products exist in App Store Connect and Play Console with the exact ids.
- [x] All four App Store IAPs have the review screenshot
      `apps/agent-please/store/screenshots/ios-credits-review.jpg` and are
      `READY_TO_SUBMIT`.
- [x] Apple In-App Purchase key and Google service account are stored in the
      production Worker secrets.
- [x] The App Store Connect Paid Apps Agreement is active, with the Mashreq
      AED bank account and US tax forms also active.
- [x] The RTDN topic, push subscription, and Google-managed publisher grant are
      configured.
- [x] `mise run agent-please-ios-billing-test` loads the local StoreKit catalog,
      completes a purchase without Apple credentials, and updates the debug
      wallet from 100 to 200 credits.
- [x] The dedicated `agent-please-sandbox@atmz.ai` Sandbox tester exists.
- [x] A Release-build Sandbox purchase of `credits_100` grants 100 credits once.
      Verified on 2026-12-16: the wallet went from 0 to 100 credits, and restoring
      the same transaction left it at 100.
- [x] Restoring the same Sandbox transaction leaves the balance unchanged.
- [ ] Google Play license-test purchases grant the expected credits once.
- [ ] Replaying the same Google Play purchase does not change the balance.
- [ ] A failed provider session refunds the session charge.
- [ ] Apple refund and Google voided-purchase notifications adjust the wallet.
- [ ] Web shows the same balance and read-only purchase/session history.
- [ ] Store privacy declarations and the public privacy policy remain aligned.