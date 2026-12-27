-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- Who may make an account in an app (XEP-0077), as `make env` REGISTRATION
-- says on every server. Prosody's own mod_register_ibr makes the account;
-- this answers before it.
--
-- * registration_open: everybody, no proof, no limit. Else by any of
--   registration_via: "invite" (XEP-0445), "captcha", "lan"; none: nobody.
--   Who has one way is not asked for another. Who has none gets a sentence.
-- * captcha: a proof of work (mod_captcha_pow) in ejabberd's form, XEP-0158's
--   field SHA-256. The form's first line names the challenge's web page, for a
--   client that shows the form and cannot compute (Dino, Gajim).
-- * invite: an inviter's invitations bring registration_invites_max (10)
--   accounts, the server's and the administrators' any number. With captcha
--   the invitations of who was invited himself ask for the proof as well.
-- * lan: from registration_lan, but never from the loopback, a link-local
--   address, registration_not_lan or registration_own_networks (own-networks.sh
--   says why; without that option nobody counts), nor over the WebSocket,
--   which is made for proxies.
-- * One account an address (IPv6: a /64) in registration_interval seconds. A
--   try that fails, whatever for, does not use the turn up. Leave
--   mod_register_limits' own limit unset: there every try does. Who uses an
--   administrator's invitation up, or the server's own, does not wait, but
--   whoever comes next without one does. An invitation for many (a group's,
--   reusable) spares nobody the wait.
-- * registration_invite_only stays true: what is let in here counts as an
--   invitation, and without this module nobody registers uninvited.
local cache = require "prosody.util.cache";
local ip_util = require "prosody.util.ip";
local jid = require "prosody.util.jid";
local now = require "prosody.util.time".monotonic;
local st = require "prosody.util.stanza";
local usermanager = require "prosody.core.usermanager";
local hashcash = module:require "mod_captcha_pow/hashcash";

local host = module.host;
local xmlns_register, xmlns_data = "jabber:iq:register", "jabber:x:data";
local require_encryption = module:get_option_boolean("c2s_require_encryption", true);
local open = module:get_option_boolean("registration_open", false);
local via = module:get_option_set("registration_via", { "invite" });
local interval = module:get_option_period("registration_interval", 600);
local max_invites = module:get_option_integer("registration_invites_max", 10, 0);
local invites_count = open or via:contains("invite");
local closed = not open and via:empty();

local captcha = not open and via:contains("captcha") and module:depends("captcha_pow");
local invites = module:depends("invites");
-- closed, nothing that makes accounts is loaded (nor is it by prosody.cfg.lua): so it is closed without this module too
if not closed then module:depends("invites_register") end
-- 0 (INVITES_ENABLED): an invitation of somebody who is no administrator does not count, one made before neither
local user_invites = module:get_option_boolean("allow_user_invites", false);
-- how an account came: { invited = true } by an invitation; made = how many
-- its own invitations made. Goes with the account.
local known = module:open_store("register_pow");   -- (202612.2's name for it, and `free` for made)

---------------------------------------------------------------------------
-- The operator's own network
---------------------------------------------------------------------------
local function networks(option)
	local list = {};
	for name in module:get_option_set(option, {}) do
		local net, bits = ip_util.parse_cidr(name);
		if net then list[#list + 1] = { net, bits } else module:log("error", "%s: %s is no network", option, name) end
	end
	return list;
end
local lan, never = {}, {};
if not open and via:contains("lan") then
	if module:get_option_set("registration_own_networks", {}):empty() then
		module:log("error", "nobody counts as from registration_lan: registration_own_networks is not set");
	else
		lan = networks("registration_lan");
		for _, option in ipairs { "registration_own_networks", "registration_not_lan" } do
			for _, net in ipairs(networks(option)) do never[#never + 1] = net end
		end
		for _, name in ipairs { "127.0.0.0/8", "::1", "169.254.0.0/16", "fe80::/10", "0.0.0.0/8", "::" } do
			never[#never + 1] = { ip_util.parse_cidr(name) };
		end
	end
end

local function within(ip, list)
	for _, net in ipairs(list) do
		if ip_util.match(ip, net[1], net[2]) then return true end
	end
	return false;
end

local function from_lan(session)
	if not lan[1] or session.websocket_request or session.bosh_version then return false end
	local ip = session.ip and ip_util.new_ip(session.ip);
	return ip and within(ip, lan) and not within(ip, never) or false;
end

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

-- Whether an administrator, one still, made INVITE, or the server
local function by_admin(invite)
	local inviter = inviter_of(invite);
	return not inviter or is_admin(inviter);
end

-- Whether INVITE lets somebody in, and whether the proof is asked beside it
local function judge(invite)
	if invite.additional_data and invite.additional_data.allow_reset then return true, false end
	if by_admin(invite) then return true, false end
	local inviter = inviter_of(invite);
	if not user_invites or not usermanager.user_exists(inviter, host) then return false end
	local how, err = known:get(inviter);
	if err then return false end
	return (how and (how.made or how.free) or 0) < max_invites, how and how.invited or false;
end

-- What SESSION is asked for: "plain", a name and a password; "proof", the
-- proof of work too; nil: it may not. Its invitation is looked up again: one
-- that does not count (any more) is taken off it, or no other way would help.
local function way_in(session)
	local invite, asked = session.validated_invite, true;
	if invite then
		local counts = false;
		if invites_count and not invite.used and invites.get(invite.token) then counts, asked = judge(invite) end
		if not counts then session.validated_invite = nil end
		if counts and not (asked and captcha) then return "plain" end
	end
	if open or from_lan(session) then return "plain" end
	return captcha and "proof" or nil;
end

local refusal = closed and "Registration is closed on this server"
	or invites_count and lan[1] and "Registration on this server is by invitation, or from its own network"
	or invites_count and "Registration on this server is by invitation only"
	or "Registration on this server is from its own network only";

-- Nothing is announced that nobody can use. (The feature of XEP-0077 stays
-- where invitations count: Conversations wants it with an invitation too.)
if closed or not invites_count then
	module:hook("stream-features", function (event)
		event.features:maptags(function (tag)
			if tag.name == "register" and (closed or tag.attr.xmlns ~= "http://jabber.org/features/iq-register") then return nil end
			return tag;
		end);
	end, -100);
	module:hook("stanza/iq/urn:xmpp:pars:0:preauth", function (event)
		event.origin.send(st.error_reply(event.stanza, "cancel", "not-allowed", "Invitations make no accounts on this server"));
		return true;
	end, 10);
end

---------------------------------------------------------------------------
-- The form and its answer
---------------------------------------------------------------------------
local function send_form(session, stanza)
	-- a stream's newer one takes the older one's place
	if session.register_pow then captcha.cancel(session.register_pow) end
	local challenge, why = captcha.create { prefix = host, kind = "register", key = hashcash.address(session.ip) };
	session.register_pow = challenge;
	if not challenge then
		return session.send(why == "limit" and st.error_reply(stanza, "wait", "resource-constraint", "Too many CAPTCHA requests")
			or st.error_reply(stanza, "wait", "internal-server-error", "Unable to generate a CAPTCHA"));
	end
	local reply = st.reply(stanza):tag("query", { xmlns = xmlns_register }):tag("x", { xmlns = xmlns_data, type = "form" });
	captcha.add_instructions(reply, challenge);
	reply:text_tag("instructions", "Choose a username and password to register with this server")
		:tag("field", { var = "FORM_TYPE", type = "hidden" }):text_tag("value", xmlns_register):up()
		:tag("field", { var = "username", type = "text-single", label = "User" }):tag("required"):up():up()
		:tag("field", { var = "password", type = "text-private", label = "Password" }):tag("required"):up():up();
	captcha.add_fields(reply, challenge, stanza.attr.id):up();
	captcha.add_picture(reply, challenge)
		:text_tag("instructions", "You need a client that supports x:data and CAPTCHA to register");
	session.send(reply);
end

-- nil, or why this submit is refused: an error's type, condition and text
local function unproven(session, query)
	local form = query:get_child("x", xmlns_data);
	if not form then return "cancel", "not-allowed", "You need a client that supports x:data and CAPTCHA to register" end
	local id, solution = captcha.value(form, "challenge"), captcha.answer(form);
	if not id or not solution then return "modify", "bad-request", "Incorrect CAPTCHA submit" end
	-- by its id, as on ejabberd: Dino closes the stream it got the form on and
	-- answers on another. The stream's own may be pushed out of the table
	local challenge = session.register_pow;
	if not challenge or challenge.id ~= id then challenge = captcha.find("register", id) end
	if not challenge or not captcha.solve(challenge, solution) then
		return "cancel", "not-allowed", "The CAPTCHA verification has failed";
	end
end

module:hook("stanza/iq/jabber:iq:register:query", function (event)
	local session, stanza = event.origin, event.stanza;
	if session.type ~= "c2s_unauthed" or require_encryption and not session.secure then return end
	session.register_open = true;
	session.register_passed = nil;
	local query = stanza.tags[1];
	if query:get_child("remove") then return end
	local way = way_in(session);
	if not way then
		session.send(st.error_reply(stanza, "cancel", "not-allowed", refusal));
		return true;
	end
	if way == "plain" then
		session.register_passed = stanza.attr.type == "set";
		return;
	end
	if stanza.attr.type == "get" then
		send_form(session, stanza);
		return true;
	end
	local kind, condition, text = unproven(session, query);
	if kind then
		session.send(st.error_reply(stanza, kind, condition, text));
		return true;
	end
	session.register_passed = true;
end, 10);

-- A client pings while its user is on the page (Gajim)
module:hook("stanza/iq/urn:xmpp:ping:ping", function (event)
	local session = event.origin;
	if session.type ~= "c2s_unauthed" or not session.register_open or event.stanza.attr.type ~= "get" then return end
	session.send(st.reply(event.stanza));
	return true;
end);

---------------------------------------------------------------------------
-- The registration
---------------------------------------------------------------------------
-- What mod_invites_register takes for a valid invitation: another way in
local PROOF = { use = function () return true end, restore = function () end };

module:hook("user-registering", function (event)
	local session = event.session;
	if not session or not session.register_passed then return end
	session.register_passed = nil;
	if not session.validated_invite and event.allowed then event.validated_invite = PROOF end
end, 5);

-- After everybody who may refuse the name
local turns = cache.new(10000);   -- address -> when it last registered an account
-- With an administrator's invitation that is for one and used up by this registration
local function exempt(event)
	local invite = event.validated_invite;
	return invite and invite ~= PROOF and invite.used and not invite.reusable and by_admin(invite);
end
module:hook("user-registering", function (event)
	local ip = event.ip or event.session and event.session.ip;
	if not event.allowed or event.allow_reset or not ip or open then return end
	if exempt(event) then return end   -- its turn is taken when the account is there
	local address, t = hashcash.address(ip), now();
	local last = turns:get(address);
	if last and t - last < interval then
		event.allowed = false;
		event.error_type, event.error_condition = "wait", "resource-constraint";
		event.reason = "Users are not allowed to register accounts so quickly";
		return true;
	end
	turns:set(address, t);
	event.register_turn, event.register_time = address, t;
end, -100);
module:hook("user-registration-failed", function (event)
	local address = event.register_turn;
	-- (somebody invited may have made an account from there meanwhile)
	if address and turns:get(address) == event.register_time then turns:set(address, nil) end
end);

module:hook("user-registered", function (event)
	local ip = event.ip or event.session and event.session.ip;
	if ip and not open and exempt(event) then turns:set(hashcash.address(ip), now()) end
	local invite = event.validated_invite;
	if not invite or invite == PROOF then return end
	if not by_admin(invite) then
		local inviter = inviter_of(invite);
		local how = known:get(inviter) or {};
		how.made, how.free = (how.made or how.free or 0) + 1, nil;
		known:set(inviter, how);
	end
	known:set(event.username, { invited = true });
end);

module:log("info", "ready: %s", open and "registration is open to everybody" or closed and "registration is closed"
	or ("registration by " .. tostring(via) .. ", one an address in " .. tostring(interval) .. " s"));
