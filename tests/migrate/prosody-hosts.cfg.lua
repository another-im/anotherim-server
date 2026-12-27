-- The domains of a source of the migration's rig, included by prosody.cfg.lua
-- (13 has Lua's own functions under Lua, 0.12 as they are)
for domain in (Lua or { string = string }).string.gmatch(ENV_DOMAINS, "%S+") do
	VirtualHost (domain)
	Component ("conference."..domain) "muc"
		modules_enabled = { "muc_mam" }
		muc_log_expires_after = "never" -- (a week unless told, and the filler's are of 2023)
	Component ("quiet."..domain) "muc"      -- without mod_muc_mam: its rooms have no history
	Component ("upload."..domain) "http_file_share"
		http_file_share_expires_after = "never"
end
