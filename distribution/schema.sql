-- One sandbox D1 database. No card numbers, email, project data or receipts.
-- Each store transaction has exactly one owner. A reversal can arrive before a grant.
CREATE TABLE IF NOT EXISTS sandbox_rights (
  store TEXT NOT NULL CHECK (store IN ('apple','google','stripe')),
  receipt_hash TEXT NOT NULL CHECK(length(receipt_hash)=64),
  account TEXT,
  product TEXT CHECK(product IN ('instruments','resonance','complete','addInstruments','addResonance')),
  revoked INTEGER NOT NULL CHECK (revoked IN (0,1)),
  checked_at INTEGER NOT NULL,
  PRIMARY KEY(store,receipt_hash),
  CHECK (revoked=1 OR (account IS NOT NULL AND product IS NOT NULL))
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS sandbox_owner ON sandbox_rights(account,product,revoked,checked_at);

-- Order capabilities are browser generated. Only a domain-separated digest is kept.
-- Never use a Stripe reference, email address or session URL as a pickup key.
CREATE TABLE IF NOT EXISTS sandbox_downloads (
  key_hash TEXT PRIMARY KEY CHECK(length(key_hash)=64),
  order_id TEXT NOT NULL UNIQUE,
  offer_json TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  session_hash TEXT UNIQUE,
  payment_hash TEXT UNIQUE,
  review INTEGER NOT NULL DEFAULT 0 CHECK(review IN (0,1)),
  linked_account TEXT,
  CHECK(payment_hash IS NULL OR session_hash IS NOT NULL),
  CHECK(review=0 OR payment_hash IS NOT NULL),
  CHECK(linked_account IS NULL OR (payment_hash IS NOT NULL AND review=0))
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS sandbox_linked ON sandbox_downloads(linked_account,order_id);

-- Store reversals independently. A later checkout event cannot undo them.
CREATE TABLE IF NOT EXISTS sandbox_adjustments (
  payment_hash TEXT NOT NULL CHECK(length(payment_hash)=64),
  reason TEXT NOT NULL,
  state TEXT NOT NULL CHECK(state IN ('partial','refunded','open','won','lost')),
  PRIMARY KEY(payment_hash,reason)
) WITHOUT ROWID;
CREATE VIEW IF NOT EXISTS sandbox_holds AS
  SELECT payment_hash, MAX(CASE WHEN state='refunded' THEN 2 ELSE 1 END) AS severity
  FROM sandbox_adjustments WHERE state IN ('refunded','open','lost')
  GROUP BY payment_hash;
