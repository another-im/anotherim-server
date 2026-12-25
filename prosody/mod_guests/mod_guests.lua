-- Copyright (C) 2026 Paavel A. SPDX-License-Identifier: MIT
-- The group rooms' guests (MUX's docs/guests.md) on Prosody, as
-- anotherim-server's ejabberd takes them (ejabberd/modules/mod_guests):
-- anonymous logins (SASL ANONYMOUS, RFC 4505) on the domain itself, beside
-- the accounts. A guest is one session under a random name of 20 digits:
--
-- * before it, a proof of work: the stream's features carry
--   <pow xmlns='https://ns.another.im/pow/0' algo='sha-256' prefix='P'>S</pow>,
--   P random for the stream, once, for 120 seconds, S guests_pow hex digits;
--   the ANONYMOUS trace is pow:P:S:C with SHA-256(P C) ending in S;
-- * at most guests_max_per_ip (20) logins an address (an IPv6 /64) in
--   guests_window (60) seconds, and guests_max (1000) at once; a login that
--   has not bound a resource within a minute is closed;
-- * the fence: it writes to its own JIDs, asks the domain a few things
--   (DOMAIN_NS) and writes to the rooms of guests_services; anything else
--   is not-allowed: other users and servers, subscriptions, push, a room's
--   invitation of another JID, making a room, a password;
-- * no FAST token, the role prosody:guest, 3 kB a second;
-- * when its session has ended everything stored for it goes, and at start
--   what a crash left of the names written down here (the store `guests`);
--   no account can take a guest's kind of name.
local hashes = require "prosody.util.hashes";
local ip_util = require "prosody.util.ip";
local jid = require "prosody.util.jid";
local random = require "prosody.util.random";
local set = require "prosody.util.set";
local st = require "prosody.util.stanza";
local timer = require "prosody.util.timer";
local storagemanager = require "prosody.core.storagemanager";
local now = require "prosody.util.time".now;

local host = module.host;
local xmlns_pow = "https://ns.another.im/pow/0";
local xmlns_muc_user = "http://jabber.org/protocol/muc#user";
local GUEST_NAME = "^" .. ("%d"):rep(16) .. "%d*$";

local services = module:get_option_set("guests_services", {});
local pow_digits = module:get_option_integer("guests_pow", 6, 0, 64);
local max_per_ip = module:get_option_integer("guests_max_per_ip", 20, 0);
local window = module:get_option_integer("guests_window", 60, 1);
local max_guests = module:get_option_integer("guests_max", 1000, 0);
local rate = module:get_option_integer("guests_bytes_per_second", 3000, 1);
local POW_LIFETIME = 120;
local BIND_WITHIN = 60;

local DOMAIN_NS = set.new {
	"http://jabber.org/protocol/disco#info"; "http://jabber.org/protocol/disco#items";
	"urn:xmpp:ping"; "urn:xmpp:time"; "jabber:iq:version"; "jabber:iq:last"; "vcard-temp";
};

---------------------------------------------------------------------------
-- The login
---------------------------------------------------------------------------
local provider = prosody.hosts[host].users;
local made = module:open_store("guests");   -- the names this module made, while anything may be stored for them
local guests, count = {}, 0;   -- the guests there are, name -> { session, bound }; how many of them are bound
local logins = {};             -- address -> { since, count }

local V4_MAPPED = ("\0"):rep(10) .. "\255\255";
local function address(ip)
	local addr = ip and ip_util.new_ip(ip);
	if not addr then return tostring(ip) end
	local packed = addr.packed;
	if #packed == 16 then
		-- an IPv4 address written as an IPv6 one is that address
		return packed:sub(1, 12) == V4_MAPPED and packed:sub(13) or packed:sub(1, 8);
	end
	return packed;
end

-- nil, or why this address may not log in another guest now
local function over(ip)
	if max_guests > 0 and count >= max_guests then return "too many guests, try again later" end
	if max_per_ip == 0 then return end
	local a, t = address(ip), now();
	local l = logins[a];
	if not l or t - l.since >= window then l = { since = t, count = 0 }; logins[a] = l end
	l.count = l.count + 1;
	if l.count > max_per_ip then return "too many guests from this address, try again later" end
end
module:add_timer(window, function ()
	local t = now();
	for a, l in pairs(logins) do
		if t - l.since >= window then logins[a] = nil end
	end
	return window;
end);

local function solved(session, trace)
	if pow_digits == 0 then return true end
	local pow = session.guest_pow;
	session.guest_pow = nil;   -- once
	local prefix, suffix, counter = (trace or ""):match("^pow:([^:]*):([^:]*):(.+)$");
	return pow and prefix == pow.prefix and suffix == pow.suffix and now() - pow.at <= POW_LIFETIME
		and #counter <= 64 and hashes.sha256(prefix .. counter, true):sub(-#suffix) == suffix;
end

local function digits(n)
	local out = {};
	while #out < n do
		local b = random.bytes(1):byte();
		if b < 250 then out[#out + 1] = b % 10 end
	end
	return table.concat(out);
end

-- A guest's login. util.sasl keeps ONE function a mechanism's name for the
-- whole server, so nothing is registered there: another host's anonymous
-- logins, Prosody's own or another module's, are no business of this one.
-- The handlers this host makes answer ANONYMOUS themselves (below).
local unloaded = false;
local function anonymous(session, handler, message)
	if unloaded then return "failure", "temporary-auth-failure", "guests are not welcome any more" end
	if not solved(session, message) then
		return "failure", "not-authorized", "proof of work required";
	end
	local why = over(session.ip);
	if why then return "failure", "temporary-auth-failure", why end
	-- nobody is asked whether it is free: of 10^20 names it is, and some
	-- backends (OAuth, Dovecot) say yes to every name
	handler.username = digits(20);
	handler.role = "prosody:guest";
	session.guest = handler.username;
	return "success";
end

-- HANDLER, one stream's, with ANONYMOUS beside its mechanisms; so has every
-- clone of it (a failed login goes on with one)
local function with_guests(handler, session)
	if not handler then return end
	local mechanisms, select, process, clean_clone = handler.mechanisms, handler.select, handler.process, handler.clean_clone;
	function handler:mechanisms()
		local all = { ANONYMOUS = true };
		for name in pairs(mechanisms(self)) do all[name] = true end
		return all;
	end
	function handler:select(name)
		if name ~= "ANONYMOUS" then return select(self, name) end
		if self.selected then return end
		self.selected = name;
		return true;
	end
	function handler:process(message)
		if self.selected ~= "ANONYMOUS" then return process(self, message) end
		return anonymous(session, self, message);
	end
	function handler:clean_clone()
		return with_guests(clean_clone(self), session);
	end
	return handler;
end

local get_sasl_handler = provider.get_sasl_handler;
local function get_handler_with_guests(session)
	local handler = get_sasl_handler(session);
	if unloaded or not session or session.type ~= "c2s_unauthed" then return handler end
	return with_guests(handler, session);
end
provider.get_sasl_handler = get_handler_with_guests;

module:hook("stream-features", function (event)
	local session = event.origin;
	if session.type ~= "c2s_unauthed" or not session.secure or pow_digits == 0 then return end
	local pow = { prefix = hashes.sha256(random.bytes(32), true):sub(1, 32), at = now(),
		suffix = hashes.sha256(random.bytes(32), true):sub(1, pow_digits) };
	session.guest_pow = pow;
	event.features:text_tag("pow", pow.suffix, { xmlns = xmlns_pow, algo = "sha-256", prefix = pow.prefix });
end);

-- Never an account, should a name written down here have become one.
-- (The accounts' lookup cannot tell "nobody" from "no answer": Prosody's own
-- says nil and a message for both. What keeps an account made by hand under
-- a guest's kind of name safe is that only names written down here are ever
-- asked about, each read back from that store first. And a yes counts only
-- from a backend that does not say it of a name drawn this moment too.)
local function purge(name)
	if provider.user_exists(name) and not provider.user_exists(digits(20)) then return false end
	storagemanager.purge(name, host);
	return true;
end

-- Written down (the sweep below removes no other name) at the login, not at
-- the bind: other modules store something of a login too (the client's name
-- and device, mod_client_management). One that has not bound in time is
-- closed, and that is removed.
local function await_bind(name, guest)
	module:add_timer(BIND_WITHIN, function ()
		if guests[name] ~= guest or guest.bound then return end
		guests[name] = nil;
		guest.session:close({ condition = "connection-timeout", text = "No resource was bound" });
		purge(name);
	end);
end

local function logged_in(event)
	local session = event.session;
	if not session.guest or session.username ~= session.guest then return end
	session.role = prosody.hosts[host].authz.get_role_by_name("prosody:guest");
	session.fast_token_request = nil;
	if session.conn and session.conn.setlimit then session.conn:setlimit(rate) end
	local name = session.guest;
	if guests[name] then return end
	guests[name] = { session = session };
	made:set(name, { guest = true });
	await_bind(name, guests[name]);
end
module:hook("sasl2/c2s/success", logged_in, 999);
module:hook("authentication-success", logged_in, 1000);

-- A guest is counted (guests_max) when it binds: one that logs in and drops
-- its connection is no guest yet. So the places are looked at here again:
-- logins may wait for their bind. The logins an address makes are counted above.
module:hook("pre-resource-bind", function (event)
	local name = event.session.guest;
	if not name then return end
	if not guests[name] then return false end
	if max_guests > 0 and count >= max_guests then
		event.error = { type = "wait", condition = "resource-constraint", text = "too many guests, try again later" };
		return false;
	end
end);
module:hook("resource-bind", function (event)
	local guest = guests[event.session.guest];
	if not guest or guest.bound then return end
	guest.bound = true;
	count = count + 1;
end);

---------------------------------------------------------------------------
-- The fence
---------------------------------------------------------------------------
-- Presence to a room of this server that is not there would make it
local function makes_room(stanza)
	local service = prosody.hosts[jid.host(stanza.attr.to)];
	local muc = stanza.name == "presence" and service and service.modules.muc;
	return muc and not muc.get_room_from_jid(jid.bare(stanza.attr.to));
end

local function may_send(session, stanza)
	local to, kind, payload = stanza.attr.to, stanza.attr.type, stanza.tags[1];
	local ns = payload and payload.attr.xmlns;
	if stanza.name == "presence" and kind and kind ~= "unavailable" and kind ~= "error" then return false end
	local request = stanza.name == "iq" and (kind == "get" or kind == "set");
	if not to or jid.bare(to) == session.username .. "@" .. host then
		return not (request and (ns == "urn:xmpp:push:0" or ns == "jabber:iq:register"));
	end
	if to == host then
		return stanza.name == "iq" and (not request or DOMAIN_NS:contains(ns));
	end
	if not services:contains(jid.host(to)) then return false end
	if makes_room(stanza) then return false, "Room creation is denied to guests" end
	local x = stanza.name == "message" and stanza:get_child("x", xmlns_muc_user);
	return not (x and (x:get_child("invite") or x:get_child("decline")));
end

module:hook("pre-stanza", function (event)
	local session, stanza = event.origin, event.stanza;
	if not session.guest then return end
	local ok, why = may_send(session, stanza);
	if ok then return end
	if stanza.attr.type ~= "error" and stanza.attr.type ~= "result" then
		session.send(st.error_reply(stanza, "cancel", "not-allowed", why or "A guest may write only to this server's rooms"));
	end
	event.reason = "a guest's fence";
	return true;
end, 1000);

module:hook("user-registering", function (event)
	if not event.username:match(GUEST_NAME) then return end
	event.allowed = false;
	event.error_type, event.error_condition = "auth", "forbidden";
	event.reason = "A name of digits alone, 16 or more, is a guest's";
	return true;
end, 20);

---------------------------------------------------------------------------
-- Its end
---------------------------------------------------------------------------
module:hook("resource-unbind", function (event)
	local name = event.session.guest;
	local guest = guests[name];
	if not guest then return end
	-- after what other modules write of a session that ends
	module:add_timer(1, function ()
		if guests[name] ~= guest then return end
		guests[name] = nil;
		count = count - 1;
		purge(name);
	end);
end);

-- What a crash left: this is a fresh start, so no guest is there. Only the
-- names this module wrote down are removed (a name of digits it did not make
-- is somebody's, whatever a lookup says), and none when the store of those
-- names does not answer.
local function sweep()
	local ok, users, state, var = pcall(function () return made:users() end);
	if not ok or not users then
		module:log("warn", "The guests a stop or crash left behind are not removed now: their names could not be read (%s)",
			tostring(not ok and users or state));
		return;
	end
	local names = {};
	for name in users, state, var do
		if name:match(GUEST_NAME) then names[#names + 1] = name end
	end
	local n = 0;
	for _, name in ipairs(names) do
		local ok, mark = pcall(made.get, made, name);
		if ok and type(mark) == "table" and mark.guest and not prosody.hosts[host].sessions[name] and purge(name) then
			n = n + 1;
		end
	end
	if n > 0 then module:log("info", "Removed %d guests that a stop or crash left behind", n) end
end
module:hook_global("server-started", sweep);

-- Every guest out, also when one's close or its data's removal fails
local function end_guests()
	for name, guest in pairs(guests) do
		guests[name] = nil;
		for _, f in ipairs { function ()
			guest.session:close({ condition = "policy-violation", text = "Guests are not welcome any more" });
		end, function () purge(name) end } do
			local ok, err = pcall(f);
			if not ok then module:log("error", "Ending the guest %s: %s", name, tostring(err)) end
		end
	end
end

-- A reload keeps the guests that are in; without the module nothing keeps
-- them to the rooms, so an unload ends them.
function module.save()
	return { guests = guests };
end
function module.restore(saved)
	for name, guest in pairs(saved.guests or {}) do
		if not guest.bound then
			guests[name] = guest;
			await_bind(name, guest);
		elseif prosody.hosts[host].sessions[name] then
			guests[name] = guest;
			count = count + 1;
		else   -- gone in the very second of the reload
			purge(name);
		end
	end
end

function module.unload()
	unloaded = true;   -- for the streams that hold a handler of ours, and a module that wrapped ours
	if provider.get_sasl_handler == get_handler_with_guests then provider.get_sasl_handler = get_sasl_handler end
	if not module.reloading then return end_guests() end
	-- once the reload is over (this module's own timers end with it): was
	-- the new file at fault, there is no module now, and so no fence
	timer.add_task(0, function ()
		if not prosody.hosts[host].modules.guests then end_guests() end
	end);
end

if services:empty() then
	module:log("error", "guests_services is empty: guests may log in and have no rooms to go to (guests_services = { \"conference.%s\" })", host);
end
module:log("info", "guests: welcome in %s (proof of work %d digits, %d an address in %d s, %d at once)",
	tostring(services), pow_digits, max_per_ip, window, max_guests);
