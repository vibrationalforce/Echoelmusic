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
