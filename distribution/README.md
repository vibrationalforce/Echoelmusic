# Distribution sandbox

The app and effects remain usable without a purchase. The existing Apple instrument purchase
keeps its identity. The proposed second product covers optional Resonance experiences. Complete
includes both. Echoelmusic's base capabilities, manual controls, accessibility, privacy controls,
and safety settings stay available. No client uses this sandbox to lock or unlock a real product.

## Run locally

Use Node 24 from the repository root. No package install, network, secrets or fixture account needed.

```sh
node --test distribution/tests/*.mjs
node distribution/release.mjs
node distribution/release.mjs /path/to/checkout /private/launch.json
```

The report reads the local Apple switch, storefront, and the optional multi-platform catalogue from
the website branch. A web tool or TestFlight invitation does not establish a native listing. The
optional plan uses one UTC instant such as `2030-01-01T10:00:00Z` in `launchUTC`, a map
`platforms` keyed by ios, macos, android, windows or linux, and per-platform `commit` and
`checks`. Each check needs `commit`, `outcome` (success) and a 40-character Git proof reference
in `proof`. The no-plan report lists all check names. The report enforces shape and version
consistency, not the authenticity of supplied evidence. Verify each reference at source.
Never infer hardware tests, store acceptance or a real purchase from this output. No sale switch,
store upload, published content, signing, migration, or deployment is part of the CI job.

## Test environment contract

- Bind `worker.mjs` to an isolated test service only. Set MODE to sandbox. Apply schema.sql to
  a dedicated D1 database bound as DB. Use a separate test identity with a random UUIDv4
  per account. IDENTITY.subject(bearer) is a private RPC binding. It must authenticate the user,
  verify issuer, audience, session expiry and revocation, then return that account UUID or null.
  There is no public token issuer in this tree. Never identify people by matching purchase email.
- POST JSON over HTTPS. Pass the session as a Bearer header, never in the query string.
  POST /v1/restore with {} returns the anonymous account bindings for purchase, current offers,
  rights and optional signed proof. Use the same account on a second device. Set the Apple
  appAccountToken and Play obfuscated user ID before initiating a linked purchase. Native restore
  without an Echoelmusic account stays available through the originating store. Older unlinked
  transactions need a separately verified link flow. No ownership by typed order number.
- POST /v1/checkout with {"offer":"instruments"} on web or desktop. The worker selects a
  preconfigured one-time test price by ID from PRICE_IDS, a JSON object keyed by offer.
  Only sk_test credentials are accepted in STRIPE_KEY. Configure STRIPE_WEBHOOK_SECRET for
  /v1/stripe-events. Subscribe to checkout.session.completed, checkout.session.async_payment_succeeded,
  charge.refunded and charge.dispute.created. Only verified paid single-item sessions qualify.
  Full refunds and disputes revoke that payment. Resolve partial refunds and won disputes manually
  in this test model. A return URL cannot issue a license. Keep the existing public shop closed.
- POST /v1/apple with {"transactionId":"…"} uses a private APPLE binding. Wire apple-adapter.mjs
  on a trusted Node service to Apple's official App Store Server Library, reviewed DER root
  certificates and sandbox API credentials. SDK calls are doubled in tests. No unverified JWS
  decoding. POST /v1/play with {"purchaseToken":"…"} requires a private PLAY_AUTH.accessToken()
  provider scoped to the Android Publisher API and the test PLAY_PACKAGE. It makes a Google
  server lookup, requires a test purchase, then acknowledges after recording. Retry failed
  acknowledgements with the same token. Rechecking cancellation revokes the matching purchase.
- Supply a dedicated P-256 private signing key as SIGNING_JWK outside source control. Pin the
  corresponding public key independently on test clients. verifyPass checks the account, feature,
  time bounds, test issuer and signature without network access. The seven-day offline proof
  is a trial period for the cached assertion, not a subscription. Refunded cached proofs may
  remain valid offline until expiry. Refresh mobile evidence once a day to renew. Never check
  entitlements in a render callback. Never interrupt a running session on network failure.

## Before commercial rollout

1. Confirm available products, regional price tiers, standalone and upgrade pricing, store terms,
   permitted countries and actual store IDs. Localize before displaying any prices. Preserve
   existing purchases. Make missing platforms explicit. Test each creative task with no sensors.
2. Connect real sandbox identity, Apple and Play bindings, staging database and customer recovery.
   Test in actual stores. Add provider notifications, retry queues, reconciliation, account
   deletion, key rotation, abuse limits, and expired-proof recovery. Do not retain raw receipts,
   access tokens, card data, body signals or projects in logs. Restrict HTTP access to approved
   clients. Check key custody and data retention with the production operator.
3. Review cross-store terms and native purchases separately. There is no Microsoft commerce
   adapter here. The proposed Windows desktop route uses the web checkout where permitted.
   Keep the signed app, actual external plug-in hosts, accessible checkout, fulfillment,
   refunds and support as independent checks. A purchase refunded underneath an upgrade
   requires review of that dependent upgrade. Handle concurrent cross-store purchases explicitly.
4. Production requires its own configuration and reviewed implementation. This worker rejects
   live traffic. Do not repurpose its keys, bindings, database or receipts. Pause new sales
   independently of restore. Keep existing songs and offline playback usable.
