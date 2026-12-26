-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- A login that began before the account's password was changed ends with it.
-- Prosody ends the sessions there are (mod_c2s); one that is still signing in
-- is no session yet. SCRAM proves the password it was asked for in its first
-- step, and in the second got a session, and a FAST token newer than the
-- change; and a stream that had signed in and bound no resource could do so
-- after it. Told apart by when the login began, so that whoever signs in with
-- the new password is not kept waiting.
local monotonic = require "prosody.util.time".monotonic;

local host = module.host;
local changed = {};   -- username -> when; streams do not outlive a restart, and one that binds nothing may wait as long

module:hook_global("user-password-changed", function (event)
	if event.host == host then changed[event.username] = monotonic() end
end, 1000);

-- One left half done ends here: an element that begins nothing (no mechanism, a
-- token that is refused) leaves it as it is, and it would go on under a new mark.
local function begins(event)
	local session = event.origin;
	local handler = session.sasl_handler;
	if handler and handler.selected then session.sasl_handler = handler:clean_clone() end
	session.login_began = monotonic();
end
module:hook("stanza/urn:xmpp:sasl:2:authenticate", begins, 1000);
module:hook("stanza/urn:ietf:params:xml:ns:xmpp-sasl:auth", begins, 1000);

local function is_late(session, username)
	local at = username and changed[username];
	return at ~= nil and session.login_began ~= nil and session.login_began <= at;
end

-- SASL2: before mod_sasl2 makes it the account's (1000); the client may try again on the stream
module:hook("sasl2/c2s/success", function (event)
	local session = event.session;
	if not is_late(session, session.sasl_handler.username) then return end
	session.log("info", "The password was changed while this login was under way");
	module:fire_event("sasl2/c2s/failure", { session = session, message = "not-authorized", error_text = "The password was changed" });
	return true;
end, 1100);

-- SASL, and SASL2 without Bind 2: no resource
module:hook("pre-resource-bind", function (event)
	if not is_late(event.session, event.session.username) then return end
	event.session.log("info", "The password was changed after this login and before it bound a resource");
	event.error = { type = "auth", condition = "not-authorized", text = "The password was changed" };
	return false;
end, 1000);
