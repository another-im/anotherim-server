-- Our modules' tables, for a PostgreSQL that ejabberd starts on
-- (bundled postgres' init, make pg-schema). The modules make them
-- themselves at start too (CREATE ... IF NOT EXISTS, the same DDL), so a
-- database nobody prepared works as well.

-- mod_apush: an iOS session's second push registration (a sibling of
-- mod_push's own), push_id the session's id in microseconds.
CREATE TABLE IF NOT EXISTS apush_sibling (
    username text NOT NULL,
    server_host text NOT NULL DEFAULT '',
    push_id bigint NOT NULL,
    prim text NOT NULL,
    node text NOT NULL,
    service text NOT NULL,
    xdata text NOT NULL);
CREATE UNIQUE INDEX IF NOT EXISTS i_apush_sibling_sh_username_node_service
    ON apush_sibling (server_host, username, node, service);

-- mod_client_access: a client (user agent) remembered, data an Erlang
-- term (base64).
CREATE TABLE IF NOT EXISTS client_access (
    username text NOT NULL,
    server_host text NOT NULL DEFAULT '',
    client_id text NOT NULL,
    last_seen bigint NOT NULL,
    data text NOT NULL);
CREATE UNIQUE INDEX IF NOT EXISTS i_client_access_sh_username_client_id
    ON client_access (server_host, username, client_id);

-- mod_account_quota: a limit an account has of its own (what: uploads,
-- which the commands call files, or messages; bytes -1: unlimited), and whose
-- a directory of uploads is that is not an account's (a gateway's address).
CREATE TABLE IF NOT EXISTS account_limit (
    username text NOT NULL,
    server_host text NOT NULL DEFAULT '',
    what text NOT NULL,
    bytes bigint NOT NULL);
CREATE UNIQUE INDEX IF NOT EXISTS i_account_limit_sh_username_what
    ON account_limit (server_host, username, what);
CREATE TABLE IF NOT EXISTS upload_owner (
    dir text NOT NULL,
    server_host text NOT NULL DEFAULT '',
    owner text NOT NULL);
CREATE UNIQUE INDEX IF NOT EXISTS i_upload_owner_sh_dir
    ON upload_owner (server_host, dir);
-- mod_account_quota_told: the mark (80 or 95 per cent of the limit on
-- messages) an account's person was told of last.
CREATE TABLE IF NOT EXISTS quota_told (
    username text NOT NULL,
    server_host text NOT NULL DEFAULT '',
    mark integer NOT NULL);
CREATE UNIQUE INDEX IF NOT EXISTS i_quota_told_sh_username
    ON quota_told (server_host, username);
