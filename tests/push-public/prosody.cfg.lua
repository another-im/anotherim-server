-- tests/push-public.sh's foreign-pr.test: Prosody 13 as another operator
-- runs it, with nothing of ours: the core mod_cloud_notify with its
-- defaults (no sender, and for an important stanza the placeholder
-- last-message-body "New Message!", never the text), stream management, dialback beside
-- certificates, and the rig's test CA for federation. Clients log in with
-- SASL PLAIN over direct TLS on 5223.
admins = { }
modules_enabled = {
  "roster"; "saslauth"; "tls"; "dialback"; "disco"; "ping"; "posix";
  "offline"; "carbons"; "smacks"; "cloud_notify"; "s2s_bidi";
}
daemonize = false
pidfile = "/var/run/prosody/prosody.pid"
storage = "internal"
authentication = "internal_hashed"
c2s_require_encryption = true
s2s_require_encryption = true
s2s_secure_auth = true
c2s_direct_tls_ports = { 5223 }
-- The rig's names from /etc/hosts, which the container's start fills from
-- the network's DNS (tests/compose.push-public.yaml): libunbound gets
-- NXDOMAIN for the network's aliases from it
unbound = { hoststxt = true }
log = { { levels = { min = "info" }, to = "console" } }
-- the certificate, for every service (direct TLS too), found by its name
-- (foreign-pr.test.crt and .key), and the test CA the only one trusted
certificates = "/rig/foreign-pr"
ssl = { cafile = "/rig/ca.pem" }

VirtualHost "foreign-pr.test"
