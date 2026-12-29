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
  Use a scoped rk_test credential in STRIPE_KEY. Existing sk_test secrets are also
  supported for sandbox compatibility. Never paste secrets into files, logs or pull requests. Configure STRIPE_WEBHOOK_SECRET for
  /v1/stripe-events. Subscribe to checkout.session.completed, checkout.session.async_payment_succeeded,
  charge.refunded, charge.dispute.created and charge.dispute.closed. Only verified paid
  single-item sessions qualify. A full refund blocks that payment. An open or lost dispute
  also blocks it. A win clears the matching open dispute only. Partial refunds are recorded
  for manual review. A return URL cannot issue a license. Keep the existing public shop closed.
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

## Rehearse one WAV offline

Run `node distribution/rehearse-stereo.mjs` with Node 24. This exercises the worker,
SQLite, a 48 kHz stereo test signal, signed synthetic events, delayed payment, replay
and revocation. No account is needed. The script replaces fetch with local handlers.
Use `node distribution/rehearse-stereo.mjs /path/to/new-private-directory` to export
Test.wav, GUEST_OFFER.json and result.json outside the repository. The directory
must be new. Default product and price IDs are fixtures. To exercise your own test IDs,
pass a local sandbox Price JSON snapshot with expanded product as the second argument.
Never supply a credential file. The snapshot is not trusted by the deployed worker.
It retrieves and verifies the price independently before a session can be created.

The distribution workflow tests the guest page from the current checkout before
loading any separate shop reference. To repeat locally with Python, Playwright
and its installed browsers, run from the repository root with Node 24 on PATH.

```sh
for browser in chromium firefox webkit; do
  TEST_BROWSER="$browser" python3 browsercheck/test_guest.py || exit 1
done
```

The browser intercepts every request. The test Worker uses in-memory SQLite and
simulated provider responses. The German 320 and 390 px cases use touch input.
An English 1120 px case uses a mouse. The suite checks control labels and size,
fresh consent after changing the key or billing country, status recovery after
a service outage, rejection of corrupted audio, key import and a last-minute refund.
These checks do not prove real webhook delivery, VoiceOver or device behavior.

## Guest stereo test

The guest service is independent of the authenticated software routes above. It is an
unpublished test for a single stereo WAV, a fixed EUR total and a German billing address.
No user account, health data, location permission, app install or external scripts are
needed to collect a file. Stripe Checkout handles test billing details including address.
Use synthetic data only. The worker keeps no billing address. This is not a tax service
or a way of establishing residence. There is no live mode.

1. Use a fresh private sandbox DB and set GUEST_ORIGIN to its dedicated HTTPS origin
   without a trailing slash. Bind GUEST_SITE privately to the files in guest-site/
   (root index.html, guest.js and guest.css). Expose only the worker. GET /guest/
   serves the bilingual page, with no tracking, third-party scripts or URL secrets.
2. Upload a test WAV to a private, immutable GUEST_AUDIO object store under the lowercase
   SHA-256 digest of the bytes. Check the digest, stereo channels and playback on ingest.
   Supply SHA-256 on R2 upload. Both head and get must carry that verified checksum.
   Support offset/length reads for the first 64 KiB. Only canonical stereo PCM with
   a 16-byte fmt chunk, 16/24/32 bits and a terminal data chunk is supported.
   Preserve purchased revisions. Older orders require the verified checksum too.
   Set GUEST_OFFER to a JSON string containing product (test prod_ ID), title, filename (e.g. Studio.wav), price
   (test Stripe price ID), currency (eur), country (DE), amount (180 gross cents), bytes
   (up to 64 MiB), sha256 (the object key). No customer-set price or file path is accepted.
3. POST /v1/guest/offer with {} returns the test snapshot and version. The browser
   generates a 256-bit key, holds it in sessionStorage and offers a private text backup.
   Verify the file was saved before leaving. The key is transferable. Anyone with a copy
   can collect the file. Losing it without a connected account loses guest recovery.
   Imported keys are for retrieval only in the UI. Never send keys in a URL, a log, an
   analytics event or to Stripe. Suppress request header and body logging at every layer.
4. POST /v1/guest/checkout with {"version":"…","country":"DE","licence":"de-wav-test-1","immediate":true,"loss":true} and Authorization: Guest <key> creates
   one test session per key. A declaration is not verified location evidence.
   The simulated licence and withdrawal declarations are not approved terms.
   Never use this protocol for live sales. Price lookup needs read access to the
   test Price and expanded Product. Validate the returned session before redirect.
   A test record can be saved locally after approval. No email is sent. A retry uses the same operation ID. The browser returns
   to /guest/ with no session parameters. Poll /v1/guest/status with {} and the same
   header. Only a signed webhook and independent session lookup can mark an order paid.
   Unexpected billing country puts the payment into review and prevents a new attempt
   under that key. Resolve it in the test provider. Unpaid orders expire after one hour.
   A verified delayed payment may still settle. POST /v1/guest/file with {} to retrieve
   the WAV. The page checks length and SHA-256 before saving. A hold prevents future
   downloads. It cannot remove a downloaded file or alter a project.
5. The optional trusted host can supply window.echoelIdentity.token() and IDENTITY.
   POST /v1/guest/link with {"key":"…"} and a Bearer token only on explicit request.
   The original guest key remains valid. /v1/guest/library with {} returns orders for
   this account. Use /v1/guest/file or /v1/guest/unlink with {"order":"…"} and Bearer
   to collect or disconnect. No automatic account creation or email matching.
   The standalone test page contains no sign-in provider.

For staged testing, exercise browser return before webhook, duplicate events, an incorrect
country, refund, recovery in another tab, offline files and loss of the optional account.
Before taking real orders, verify territorial permissions **before charging**. Review tax,
consumer information, cancellation and consent, receipt delivery, reconciliation of
mismatched or missing events, data retention and key-loss support. Rate-limit the service
and restrict ingress before any public test. Never reuse this database for production.

The independent [market inventory](MARKETS.md) keeps approval evidence scoped by product,
territory and delivery route. It has no access to the order database or the release switch.
Use synthetic samples in the repository. Keep real agreements and customer data outside it.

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
