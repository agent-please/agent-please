# Native billing setup

Agent Please sells prepaid credits through Apple App Store and Google Play
consumable products. The backend is the only component that grants credits.

## Products

Create these products in both stores with matching localized prices. Product
ids are intentionally identical across stores.

| Product id | Price (USD) | Credits | Type |
| --- | --- | --- | --- |
| `credits_100` | $1 | 100 | Consumable / one-time product |
| `credits_500` | $5 | 500 | Consumable / one-time product |
| `credits_1000` | $10 | 1,000 | Consumable / one-time product |
| `credits_10000` | $100 | 10,000 | Consumable / one-time product |

One credit is one cent of charged usage. The backend rate card is flat per
cloud operation: live 100 credits, thinking 20, vision 20, decision 5. Override
it with `BILLING_RATE_CARD_JSON` only when the provider cost model changes. The
starter grant is 100 credits once per account (`BILLING_STARTER_CREDITS`).

## Apple

- Bundle id: `com.atmzaiinformationtechnologyltd.agentpleaseios`.
- The app uses StoreKit 2 with `appAccountToken` set to the account UUID.
- The Worker needs an **In-App Purchase key** from App Store Connect
  (Users and Access → Integrations → In-App Purchase), plus the issuer id and
  key id. Store the key as `BILLING_APPLE_PRIVATE_KEY`, the issuer as
  `BILLING_APPLE_ISSUER_ID`, and the key id as `BILLING_APPLE_KEY_ID`.
- Set `BILLING_APPLE_ENVIRONMENT=production` in production; use `sandbox` for
  sandbox verification.
- Configure App Store Server Notifications V2 to
  `https://api.agentp.lease/billing/apple/notifications`.
- The app finishes a transaction only after the Worker verifies and credits it.
  Restore uses `AppStore.sync()` and re-sends known transactions; the wallet is
  idempotent on the store transaction id.

## Google Play

- Package: `com.atmzaiinformationtechnologyltd.agentplease`.
- Create the one-time products above and ensure they are consumable. The app
  sets `obfuscatedAccountId` to the lowercase SHA-256 hex of the account UUID.
- The Worker needs a service-account JSON value with Android Publisher access
  to the app. Store it as `BILLING_GOOGLE_SERVICE_ACCOUNT_JSON`. Grant only the
  permissions needed to read and consume purchases.
- The Worker verifies `purchases.products:get` and consumes the purchase after
  verification. The client never consumes or acknowledges purchases.
- Configure Real-time developer notifications through a Pub/Sub push
  subscription to `https://api.agentp.lease/billing/google/notifications`.
  Notifications are hints only; the Worker re-reads the purchase and checks
  voided state before adjusting the wallet.

## Verification checklist

- [ ] Products exist in App Store Connect and Play Console with the exact ids.
- [ ] Apple In-App Purchase key and Google service account are stored in the
      production Worker secrets.
- [ ] Sandbox and license-test purchases each grant the expected credits once.
- [ ] Replaying the same transaction does not change the balance.
- [ ] A failed provider session refunds the session charge.
- [ ] Apple refund and Google voided-purchase notifications adjust the wallet.
- [ ] Web shows the same balance and read-only purchase/session history.
- [ ] Store privacy declarations and the public privacy policy remain aligned.