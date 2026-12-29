-- The push registrations (XEP-0357): options is the form as sent, an apush
-- one's lists in normal form; created and updated are unix milliseconds. The
-- table may be there: anotherim-server's plugin made it before this one did.
-- A token is compared letter by letter.
CREATE TABLE IF NOT EXISTS ofAnotherimPush (
  username              VARCHAR(64)     NOT NULL,
  service               VARCHAR(3071)   NOT NULL,
  node                  VARCHAR(4096)   NOT NULL,
  resource              VARCHAR(1023)   NOT NULL,
  module                VARCHAR(255)    NULL,
  apush                 SMALLINT        NOT NULL,
  options               MEDIUMTEXT      NULL,
  created               BIGINT          NOT NULL,
  updated               BIGINT          NOT NULL,
  INDEX ofAnotherimPush_user_idx (username),
  INDEX ofAnotherimPush_updated_idx (updated)
) CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;

INSERT INTO ofVersion (name, version) VALUES ('devicepush', 0);
