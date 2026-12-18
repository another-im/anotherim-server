-- foreign-pr.test as a typical Prosody 13 admin runs it (the image's
-- default modules: smacks, csi_simple, cloud_notify, carbons, ...; plus
-- mod_mam and a MUC component), for tests/push-public.sh with
-- FOREIGN_PROSODY_CFG pointing here. Nothing of ours; cloud_notify keeps
-- its defaults. With PROSODY_PUSH_EXTENSIONS=1 the community
-- mod_cloud_notify_extensions (encrypted, priority_tag, filters) is loaded
-- too, from /etc/prosody/modules (FOREIGN_PROSODY_MODULES).
admins = { }
plugin_paths = { "/etc/prosody/modules" }
modules_enabled = {
  "disco"; "roster"; "saslauth"; "tls"; "blocklist"; "bookmarks"; "carbons";
  "dialback"; "limits"; "pep"; "private"; "smacks"; "vcard4"; "vcard_legacy";
  "account_activity"; "cloud_notify"; "csi_simple"; "ping"; "register";
  "time"; "uptime"; "version"; "posix"; "offline"; "mam"; "s2s_bidi";
}
if Lua.os.getenv("PROSODY_PUSH_EXTENSIONS") == "1" then
  Lua.table.insert(modules_enabled, "cloud_notify_extensions")
end
daemonize = false
pidfile = "/var/run/prosody/prosody.pid"
storage = "internal"
authentication = "internal_hashed"
archive_expires_after = "1w"
default_archive_policy = true
c2s_require_encryption = true
s2s_require_encryption = true
s2s_secure_auth = true
c2s_direct_tls_ports = { 5223 }
-- short hibernation so scenario 2 (the session expires) runs in minutes
smacks_hibernation_time = Lua.tonumber(Lua.os.getenv("PROSODY_SMACKS_HIBERNATION") or "600")
unbound = { hoststxt = true }
log = { { levels = { min = Lua.os.getenv("PROSODY_LOG_LEVEL") or "debug" }, to = "console" } }
certificates = "/rig/foreign-pr"
ssl = { cafile = "/rig/ca.pem" }

VirtualHost "foreign-pr.test"

Component "conference.foreign-pr.test" "muc"
  modules_enabled = { "muc_mam" }
  restrict_room_creation = false
  muc_room_default_persistent = true
