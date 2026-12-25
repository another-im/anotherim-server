-- Copyright (C) 2026 Paavel A. SPDX-License-Identifier: MIT
-- For a component that is for this server's own accounts and components
-- alone: what comes from another server is refused. anotherim-server loads
-- it on push.<domain> with APUSHD=0: another push service there may take a
-- push from everybody (fpush does).
--
-- Each stanza is answered by itself. Without mod_s2s on the component Prosody
-- would refuse them too, by closing the whole connection, also when it is the
-- main domain's: one person's publish would cut off everybody's messages
-- between the two servers.
local st = require "prosody.util.stanza";

local function refuse(event)
	local origin, stanza = event.origin, event.stanza;
	-- (dummy: Prosody's own word that a stanza of ours reached nobody there)
	if not (origin.type or ""):find("^s2s") or origin.dummy then return end
	if stanza.name == "iq" and (stanza.attr.type == "get" or stanza.attr.type == "set") then
		origin.send(st.error_reply(stanza, "auth", "forbidden", "For this server's own accounts alone"));
	end
	module:log("debug", "refused from another server: %s", stanza:top_tag());
	return true;
end

for _, name in ipairs { "iq", "message", "presence" } do
	for _, to in ipairs { "host", "bare", "full" } do
		module:hook(name .. "/" .. to, refuse, 1000);
	end
end

module:log("info", "ready: %s is closed to other servers", module.host);
