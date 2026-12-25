-- Copyright (C) 2026 Paavel A. SPDX-License-Identifier: MIT
-- Registration in an app open to everybody behind a proof of work, as
-- ejabberd's mod_register has it with captcha_pow: XEP-0077 with XEP-0158's
-- field SHA-256. Prosody's own mod_register_ibr makes the account; this
-- answers before it.
--
-- * The form names the challenge's web page in its first line, for a client
--   that shows the form and cannot compute (Dino, Gajim).
-- * A solved proof stands for an invitation: registration_invite_only stays
--   true, and without this module nobody registers uninvited.
-- * An invitation (XEP-0445) stands for the proof, but for one by an account
--   that came by an invitation itself, and past register_pow_invites (10)
--   accounts an inviter, or one proof would bring accounts without end. The
--   server's and the administrators' always do.
-- * One account an address (IPv6: a /64) in register_pow_period seconds. A
--   try that fails, whatever for, does not use the turn up. Leave
--   mod_register_limits' own limit unset: there every try does.
local cache = require "prosody.util.cache";
local jid = require "prosody.util.jid";
local now = require "prosody.util.time".monotonic;
local st = require "prosody.util.stanza";
local usermanager = require "prosody.core.usermanager";
local hashcash = module:require "mod_captcha_pow/hashcash";

local host = module.host;
local xmlns_register, xmlns_data = "jabber:iq:register", "jabber:x:data";
local require_encryption = module:get_option_boolean("c2s_require_encryption", true);
local period = module:get_option_period("register_pow_period", 600);
local max_invites = module:get_option_integer("register_pow_invites", 10, 0);

local captcha = module:depends("captcha_pow");
local invites = module:depends("invites");
module:depends("invites_register");
-- how an account came: { invited = true } by an invitation; free = how many
-- it brought without a proof. Goes with the account.
local known = module:open_store("register_pow");

---------------------------------------------------------------------------
-- Invitations
---------------------------------------------------------------------------
-- The account that made INVITE, nil: the server did
local function inviter_of(invite)
	if invite.inviter then return invite.inviter end
	local source = invite.additional_data and invite.additional_data.source;
	if type(source) ~= "string" then return nil end
	local node, domain = jid.split(source);
	return domain == host and node or nil;
end

local function is_admin(username)
	local role = usermanager.get_user_role(username, host);
	return role and (role.name == "prosody:admin" or role.name == "prosody:operator") or false;
end

local function stands_for_proof(invite)
	if invite.additional_data and invite.additional_data.allow_reset then return true end
	local inviter = inviter_of(invite);
	if not inviter or is_admin(inviter) then return true end
	if not usermanager.user_exists(inviter, host) then return false end
	local how, err = known:get(inviter);
	if err then return false end
	return not how or not how.invited and (how.free or 0) < max_invites;
end

-- Whether SESSION has to solve the proof. Its invitation is looked up again:
-- used or run out since, it is taken off the session, or the proof would not help.
local function proof_needed(session)
	local invite = session.validated_invite;
	if not invite then return true end
	if invite.used or not invites.get(invite.token) then
		session.validated_invite = nil;
		return true;
	end
	return not stands_for_proof(invite);
end

---------------------------------------------------------------------------
-- The form and its answer
---------------------------------------------------------------------------
local function forget(session)
	if session.register_pow then captcha.cancel(session.register_pow) end
	session.register_pow = nil;
end

local function send_form(session, stanza)
	forget(session);   -- one a stream
	local challenge = captcha.create { prefix = host, kind = "register", key = hashcash.address(session.ip) };
	session.register_pow = challenge;
	local reply = st.reply(stanza):tag("query", { xmlns = xmlns_register }):tag("x", { xmlns = xmlns_data, type = "form" });
	captcha.add_instructions(reply, challenge);
	reply:text_tag("instructions", "Choose a username and password to register with this server")
		:tag("field", { var = "FORM_TYPE", type = "hidden" }):text_tag("value", xmlns_register):up()
		:tag("field", { var = "username", type = "text-single", label = "User" }):tag("required"):up():up()
		:tag("field", { var = "password", type = "text-private", label = "Password" }):tag("required"):up():up();
	captcha.add_fields(reply, challenge, stanza.attr.id):up()
		:text_tag("instructions", "You need a client that supports x:data and CAPTCHA to register");
	session.send(reply);
end

-- nil, or why this submit is refused: an error's type, condition and text
local function refused(session, query)
	local form = query:get_child("x", xmlns_data);
	if not form then return "cancel", "not-allowed", "You need a client that supports x:data and CAPTCHA to register" end
	local id, solution = captcha.value(form, "challenge"), captcha.value(form, "SHA-256");
	if not id or not solution then return "modify", "bad-request", "Incorrect CAPTCHA submit" end
	-- the stream's own, once: any answer to it uses it up, one to another does not
	local challenge = session.register_pow;
	if challenge and challenge.id == id then session.register_pow = nil else challenge = nil end
	if not challenge or not captcha.solve(challenge, solution) then
		return "cancel", "not-allowed", "The CAPTCHA verification has failed";
	end
end

module:hook("stanza/iq/jabber:iq:register:query", function (event)
	local session, stanza = event.origin, event.stanza;
	if session.type ~= "c2s_unauthed" or require_encryption and not session.secure then return end
	session.register_open = true;
	session.register_solved = nil;
	local query = stanza.tags[1];
	if query:get_child("remove") or not proof_needed(session) then return end
	if stanza.attr.type == "get" then
		send_form(session, stanza);
		return true;
	end
	local kind, condition, text = refused(session, query);
	if kind then
		session.send(st.error_reply(stanza, kind, condition, text));
		return true;
	end
	session.register_solved = true;
end, 10);

-- A client pings while its user is on the page (Gajim)
module:hook("stanza/iq/urn:xmpp:ping:ping", function (event)
	local session = event.origin;
	if session.type ~= "c2s_unauthed" or not session.register_open or event.stanza.attr.type ~= "get" then return end
	session.send(st.reply(event.stanza));
	return true;
end);

module:hook_global("c2s-closed", function (event)
	if event.session and event.session.host == host then forget(event.session) end
end);

---------------------------------------------------------------------------
-- The registration
---------------------------------------------------------------------------
-- What mod_invites_register takes for a valid invitation
local PROOF = { use = function () return true end, restore = function () end };

module:hook("user-registering", function (event)
	local session = event.session;
	if not session or not session.register_solved then return end
	session.register_solved = nil;
	if not session.validated_invite and event.allowed then event.validated_invite = PROOF end
end, 5);

-- After everybody who may refuse the name
local turns = cache.new(10000);   -- address -> when it last registered an account
module:hook("user-registering", function (event)
	local ip = event.ip or event.session and event.session.ip;
	if not event.allowed or event.allow_reset or not ip then return end
	local address, t = hashcash.address(ip), now();
	local last = turns:get(address);
	if last and t - last < period then
		event.allowed = false;
		event.error_type, event.error_condition = "wait", "resource-constraint";
		event.reason = "Users are not allowed to register accounts so quickly";
		return true;
	end
	turns:set(address, t);
	event.register_turn = address;
end, -100);
module:hook("user-registration-failed", function (event)
	if event.register_turn then turns:set(event.register_turn, nil) end
end);

module:hook("user-registered", function (event)
	local invite = event.validated_invite;
	if not invite or invite == PROOF then return end
	local inviter = inviter_of(invite);
	if inviter and not is_admin(inviter) and stands_for_proof(invite) then
		local how = known:get(inviter) or {};
		how.free = (how.free or 0) + 1;
		known:set(inviter, how);
	end
	known:set(event.username, { invited = true });
end);

module:log("info", "ready: registration open to everybody behind a proof of work, one an address in %s s", tostring(period));
