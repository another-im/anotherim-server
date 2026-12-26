-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- A session that signed in with a FAST token (mod_sasl2_fast, XEP-0484) may
-- not change the account's password in band (XEP-0077): a device's token is
-- not enough to take the account. It gets not-allowed, as ejabberd's
-- mod_register answers; a session that gave the password may. A resumed
-- session is what the login that resumed it was.
local st = require "prosody.util.stanza";

if not pcall(module.depends, module, "sasl2_fast") then
	module:log("error", "does nothing: it needs mod_sasl2_fast (prosody-modules), and with no FAST tokens there is nothing to refuse");
	return;
end
module:log("info", "ready: no password change from a session signed in with a token");

-- before mod_sasl2_sm (110) puts the resumed session in the event
module:hook("sasl2/c2s/success", function (event)
	event.by_token = event.session.sasl_handler and event.session.sasl_handler.fast and true or false;
end, 120);
module:hook("sasl2/c2s/success", function (event)
	event.session.signed_in_by_token = event.by_token;
end, 105);

local function on_register(event)
	local session, stanza = event.origin, event.stanza;
	if stanza.attr.type ~= "set" or not session.signed_in_by_token
		or not stanza.tags[1]:get_child("password") then
		return;
	end
	session.log("info", "A session signed in with a token may not change the password");
	session.send(st.error_reply(stanza, "cancel", "not-allowed", "Sign in with the password to change it"));
	return true;
end
module:hook("iq/self/jabber:iq:register:query", on_register, 10);
module:hook("iq/host/jabber:iq:register:query", on_register, 10);
