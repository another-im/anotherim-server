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

-- mod_matrix_gw (the gateway, when on): every row it keeps (rooms, their
-- events, aliases, files, keys, sent events, delayed events, avatars),
-- tab the kind of row, k/grp/idx Erlang terms, val the row (base64).
CREATE TABLE IF NOT EXISTS matrix_gw (
    server_host text NOT NULL DEFAULT '',
    tab text NOT NULL,
    k text NOT NULL,
    grp text NOT NULL DEFAULT '',
    idx text NOT NULL DEFAULT '',
    ord bigint NOT NULL DEFAULT 0,
    val text NOT NULL DEFAULT '');
CREATE UNIQUE INDEX IF NOT EXISTS i_matrix_gw_sh_tab_k ON matrix_gw (server_host, tab, k);
CREATE INDEX IF NOT EXISTS i_matrix_gw_sh_tab_grp_ord ON matrix_gw (server_host, tab, grp, ord);
CREATE INDEX IF NOT EXISTS i_matrix_gw_sh_tab_idx ON matrix_gw (server_host, tab, idx);
CREATE INDEX IF NOT EXISTS i_matrix_gw_sh_tab_ord ON matrix_gw (server_host, tab, ord);
