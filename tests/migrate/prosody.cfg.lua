-- A source of the migration's rig (tests/migrate.sh): with SQL_HOST on
-- PostgreSQL, with SQLITE on that, else on Prosody's internal files; the
-- domains of DOMAINS (prosody-hosts.cfg.lua).
modules_enabled = { "disco", "roster", "saslauth", "tls", "blocklist", "bookmarks", "carbons", "pep", "private", "smacks", "vcard4",
	"vcard_legacy", "account_activity", "cloud_notify", "ping", "register", "time", "mam", "offline" }
modules_disabled = { "s2s" }
authentication = "internal_hashed"
c2s_require_encryption = false
archive_expires_after = "never"
pidfile = "/tmp/prosody.pid"
c2s_direct_tls_ports = { 5223 }
ssl = { certificate = "/etc/prosody/server.pem", key = "/etc/prosody/server.pem" }
c2s_direct_tls_ssl = ssl
storage_archive_item_limit = 1000000
if ENV_SQL_HOST then
	storage = "sql"
	sql = { driver = "PostgreSQL", database = "prosody", username = "postgres", password = "rig", host = ENV_SQL_HOST }
elseif ENV_SQLITE then
	storage = "sql"
	sql = { driver = "SQLite3", database = "prosody.sqlite" }
else
	storage = "internal"
end
log = { warn = "*console" }
-- as packages have it: the hosts in files of their own
Include "conf.d/*.cfg.lua"
