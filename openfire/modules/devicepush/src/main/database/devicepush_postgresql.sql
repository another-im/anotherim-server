-- The push registrations (XEP-0357): options is the form as sent, an apush
-- one's lists in normal form; created and updated are unix milliseconds. The
-- table may be there: anotherim-server's plugin made it before this one did.
CREATE TABLE IF NOT EXISTS ofAnotherimPush (
  username              VARCHAR(64)     NOT NULL,
  service               VARCHAR(3071)   NOT NULL,
  node                  VARCHAR(4096)   NOT NULL,
  resource              VARCHAR(1023)   NOT NULL,
  module                VARCHAR(255)    NULL,
  apush                 SMALLINT        NOT NULL,
  options               TEXT            NULL,
  created               BIGINT          NOT NULL,
  updated               BIGINT          NOT NULL
);
CREATE INDEX IF NOT EXISTS ofAnotherimPush_user_idx ON ofAnotherimPush (username);
CREATE INDEX IF NOT EXISTS ofAnotherimPush_updated_idx ON ofAnotherimPush (updated);

INSERT INTO ofVersion (name, version) VALUES ('devicepush', 0);
