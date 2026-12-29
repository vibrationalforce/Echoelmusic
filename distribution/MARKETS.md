# Private distribution evidence inventory

Run `node distribution/markets.mjs /private/inventory.json` with Node 24.
Keep the manifest and evidence outside the checkout. Use product codes only.
The tool reports row numbers, missing checks and scope hashes. It never uses the
network or changes a store. No argument prints an inactive report.

Example for a fictional German stereo download priced at EUR 9.00

```json
{"version":1,"rows":[{
  "sku":"test-take-01","kind":"stereo","territory":"DE","channel":"direct",
  "revision":"a71260f65336eb8f2ab532749a4bf023bc64806b86134c312d692fa810c62ed9",
  "currency":"EUR","minor":900,"checks":{}
}]}
```

1. Use the SHA-256 of the specific delivery package as revision. Add one row per
   ISO 3166-1 territory and destination. Use unique JSON keys. Record currency and
   positive integer minor units for sales. For Apple Music replace these fields
   with the distributor's price or payout terms in the private price evidence.
2. Run once with empty checks. Each listed check needs a reviewed record covering
   that country and the exact route, including any relevant subdivisions. Record
   the returned scope inside the evidence before hashing it. Example entry for
   `checks.tax` is `{"scope":"<returned scope>","sha256":"<record digest>"}`.
   A different price, territory, revision, device or OS changes the scope.
3. Invalid input or conflicting rows invalidate the inventory (exit 2). Missing
   or stale references are incomplete (exit 1). Complete references are still
   **unverified** (exit 0). The tool checks reference structure only. It cannot
   authenticate files, contracts, currencies, expiry dates or test results.
   Independently verify each original, signature, locality and date. No exit
   code or report is an approval. Sales are always disabled.

| Kind | Channel | Extra fields or review |
|---|---|---|
| stereo | direct or apple-music | Composition, master, delivery and stereo checks |
| samples, image, ebook | direct | Reuse, image permissions or text, pricing and deposit |
| software, plugin | direct, apple-iap, google-play | Required platform, device and os, e.g. `ios`, `iphone-16`, `18.3`. Use a model code, never a serial number. |
| atmos | apple-music | Required fields below. Digest the combined stereo and immersive package. |

Platform names for direct software are macos, windows, linux, android and web.
Apple IAP covers ios, ipados, macos, tvos and visionos. Play covers android.
Other destinations and physical oils are outside this first inventory.

For the Apple profile provide distinct 12-character `stereoISRC` and `atmosISRC`,
`format` equal to `BWF-ADM-LPCM`, and numeric `bits`, `hz`, `lkfs`, `dbtp`.
The metadata checks follow [Apple's immersive source profile](https://help.apple.com/itc/videoaudioassetguide/en.lproj/itcf946aaace.html)
and [secondary ISRC requirement](https://itunespartner.apple.com/music/support/5216-delivering-dolby-atmos-audio).
Actual mix, ADM file, timing, loudness measurements, ISRC assignments and store
acceptance still require independent review.
