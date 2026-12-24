-- foreign-pr.test as a typical Prosody 13 admin runs it (the image's
-- default modules: smacks, csi_simple, cloud_notify, carbons, ...; plus
-- mod_mam, a MUC and an external component), for tests/push-public.sh with
-- FOREIGN_PROSODY_CFG pointing here. Nothing of ours; cloud_notify keeps
-- its defaults. With PROSODY_PUSH_EXTENSIONS=1 the community
-- mod_cloud_notify_extensions (encrypted, priority_tag, filters) is loaded
-- too, from /etc/prosody/modules (FOREIGN_PROSODY_MODULES); with
-- PROSODY_APUSH=1 our prosody/mod_apush.
admins = { }
plugin_paths = { "/etc/prosody/modules", "/etc/prosody/apush" }
-- The list is made whole before it is assigned: Prosody 13's configuration
-- keeps a copy of what is assigned, so an insert afterwards is lost.
local modules = {
  "disco"; "roster"; "saslauth"; "tls"; "blocklist"; "bookmarks"; "carbons";
  "dialback"; "limits"; "pep"; "private"; "smacks"; "vcard4"; "vcard_legacy";
  "account_activity"; "cloud_notify"; "csi_simple"; "ping"; "register";
  "time"; "uptime"; "version"; "posix"; "offline"; "mam"; "s2s_bidi";
}
if Lua.os.getenv("PROSODY_PUSH_EXTENSIONS") == "1" then
  Lua.table.insert(modules, "cloud_notify_extensions")
end
-- PROSODY_APUSH=1: this repository's prosody/mod_apush beside
-- mod_cloud_notify (tests/prosody-apush.sh), from /etc/prosody/apush
if Lua.os.getenv("PROSODY_APUSH") == "1" then
  Lua.table.insert(modules, "apush")
end
modules_enabled = modules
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
component_interfaces = { "*" }
certificates = "/rig/foreign-pr"
ssl = { cafile = "/rig/ca.pem" }

VirtualHost "foreign-pr.test"

Component "conference.foreign-pr.test" "muc"
  modules_enabled = { "muc_mam" }
  restrict_room_creation = false
  muc_room_default_persistent = true

-- an external component, for a sender without a user part (tests/prosody-apush.sh)
Component "gw.foreign-pr.test"
  component_secret = "rig"
