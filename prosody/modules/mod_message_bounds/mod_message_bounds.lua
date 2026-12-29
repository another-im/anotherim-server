-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- A limit on the size and structure of a message.
--
-- A <message/> from a client, another server or a component is refused when
-- it is larger than message_max_size bytes, holds more than
-- message_max_elements elements, or as many attributes, or is nested deeper
-- than message_max_depth levels; 0 is no limit. Its sender gets
-- <policy-violation/> (type modify) with nothing of the message in it; a
-- message of type error is dropped without an answer. The stream stays:
-- c2s_stanza_size_limit and its like, which end it, are limits apart. The
-- same holds for
--   * a <presence/>, which is dropped without an answer;
--   * an iq that publishes to a node (XEP-0060, a component's as the user by
--     XEP-0356 too), which becomes a message to others: its depth and twice
--     the elements and attributes (a sticker pack), not its size. A vCard
--     (XEP-0054) is one: Prosody publishes it;
--   * any other iq: its depth alone. None is answered but a get or a set.
--
-- It is looked at where it comes in, before the archive, the offline store,
-- carbons, push, the roster and the rooms, on every host, components too.
-- What the server makes itself (archive results, carbons, PEP's events) is
-- not looked at. Another server and a component have a margin over a client:
-- a room there adds its own to a member's message.
--
-- Counted: every element, the stanza too, which is level 1. The size is the
-- stanza's as XML, with the from the server stamps, whatever wraps the
-- message; but
--   * a pubsub event is held to what is published where it is the content: no
--     <body/> and no <encrypted/> beside it; what else is beside it, to no
--     more elements than any message;
--   * the size of MUC/Sub's event and of a carbon is that of the message
--     inside;
--   * in these the rest, what is beside the content, is held to the size too.
--
-- What an archive sends to who asked it (XEP-0313, from another server or a
-- component) is not refused: a <result/>, alone or with hints not to keep it,
-- from an address without a resource to a session that is there, or to one of
-- another server. Past a bound it is passed on with <no-store/> and <no-copy/>
-- (XEP-0334), so that it is kept nowhere and copied to nobody. Its depth is
-- held to the bound all the same.
module:set_global();

local st = require "prosody.util.stanza";
local jid_resource = require "prosody.util.jid".resource;
local jid_host = require "prosody.util.jid".host;
local hosts, full_sessions = prosody.hosts, prosody.full_sessions;

local function bound(name, default)
	local n = module:get_option_integer(name, default, 0);
	return n > 0 and n or math.huge;
end
local client = {
	size = bound("message_max_size", 262144), elements = bound("message_max_elements", 4096), depth = bound("message_max_depth", 64);
};
client.published = 2 * client.elements;
local others = {
	size = client.size + 4096, elements = client.elements + 64, published = client.published + 64, depth = client.depth + 8;
};

-- One pass over the elements, which ends at the bound: how many there are and
-- their attributes, or nil and which bound the stanza is past.
local function count(el, elements, depth, level, n, attributes)
	if level > depth then return nil, "nested too deeply" end
	n = n + 1;
	if n > elements then return nil, "too many elements" end
	for name in pairs(el.attr) do
		-- the parser writes the namespace on every element
		if name ~= "xmlns" then attributes = attributes + 1 end
	end
	if attributes > elements then return nil, "too many attributes" end
	for _, child in ipairs(el.tags) do
		n, attributes = count(child, elements, depth, level + 1, n, attributes);
		if not n then return nil, attributes end
	end
	return n, attributes;
end

local function size_of(el) return #tostring(el) end

-- A child by its name alone, whatever its namespace
local function named(el, name)
	for _, child in ipairs(el.tags) do
		if child.name == name then return child end
	end
end
local function is_plain(stanza) return (named(stanza, "body") or named(stanza, "encrypted")) ~= nil end

-- What a message is about, when it is not its own text: the message a carbon
-- or MUC/Sub's event holds, or nil and a pubsub event.
local function content(stanza)
	if is_plain(stanza) then return end
	local carbon = stanza:get_child("received", "urn:xmpp:carbons:2") or stanza:get_child("sent", "urn:xmpp:carbons:2");
	local forwarded = carbon and named(carbon, "forwarded");
	local message = forwarded and named(forwarded, "message");
	if message then return message end
	local event = stanza:get_child("event", "http://jabber.org/protocol/pubsub#event");
	for _, items in ipairs(event and event.tags or {}) do
		for _, item in ipairs(items.name == "items" and items.tags or {}) do
			message = item.name == "item" and named(item, "message");
			if message then return message end
		end
	end
	return nil, event;
end

local function fits(stanza, max)
	local size = size_of(stanza);
	if size <= max then return true end
	if stanza.name ~= "message" then return false end
	local message, event = content(stanza);
	if message then return size - size_of(message) <= max and fits(message, max) end
	return event ~= nil and size - size_of(event) <= max;
end

-- An iq that publishes to a node, or holds one that does
local function publishes(iq)
	for _, child in ipairs(iq.tags) do
		if child.name == "pubsub" and named(child, "publish") then return true end
		if child.name == "vCard" and child.attr.xmlns == "vcard-temp" then return true end
		if child.name == "privileged_iq" then
			for _, inner in ipairs(child.tags) do if publishes(inner) then return true end end
		end
	end
	return false;
end

-- What an archive sends to who asked it, and nothing that only looks like it
local not_kept = { ["no-store"] = true; ["no-copy"] = true; ["no-permanent-store"] = true };
local function is_archive_result(stanza)
	local to = stanza.attr.to;
	if stanza.name ~= "message" or jid_resource(stanza.attr.from) or not jid_resource(to) then return false end
	-- A session here, or an address elsewhere, of which its own server knows:
	-- to a resource that is not there the message would go to the account's
	-- others or be kept, to a room here to an occupant.
	if hosts[jid_host(to)] and not full_sessions[to] then return false end
	local result;
	for _, child in ipairs(stanza.tags) do
		if child.name == "result" and child.attr.xmlns == "urn:xmpp:mam:2" and not result then
			result = child;
		elseif not (child.attr.xmlns == "urn:xmpp:hints" and not_kept[child.name]) then
			return false;
		end
	end
	return result ~= nil;
end

-- Five lines a minute at most, and how many more there were
local minute, lines = 0, 0;
local function log_refusal(stanza, why)
	local now = math.floor(os.time() / 60);
	if now ~= minute then
		if lines > 5 then module:log("info", "%d more were refused, not in this log", lines - 5) end
		minute, lines = now, 0;
	end
	lines = lines + 1;
	if lines <= 5 then
		module:log("info", "a %s from %s to %s is refused: %s", stanza.name, stanza.attr.from, stanza.attr.to or "itself", why);
	end
end

-- true: refused, and Prosody goes no further with it
local function check(event, max)
	local origin, stanza = event.origin, event.stanza;
	local type, is_iq = stanza.attr.type, stanza.name == "iq";
	local elements = max.elements;
	if is_iq then elements = type == "set" and publishes(stanza) and max.published or math.huge end
	local n, why = count(stanza, elements, max.depth, 1, 0, 0);
	local _, pubsub_event;
	if not n and stanza.name == "message" then _, pubsub_event = content(stanza) end
	if pubsub_event then
		local beside = {};
		for _, child in ipairs(stanza.tags) do
			if child ~= pubsub_event then beside[#beside + 1] = child end
		end
		n, why = count({ attr = stanza.attr, tags = beside }, max.elements, max.depth, 1, 0, 0);
		if n then n, why = count(stanza, max.published, max.depth, 1, 0, 0) end
	end
	if n then
		if is_iq or max.size == math.huge or fits(stanza, max.size) then return end
		why = "too large";
	end
	if max == others and is_archive_result(stanza) and count(stanza, math.huge, max.depth, 1, 0, 0) then
		for _, hint in ipairs({ "no-store", "no-copy" }) do
			if not stanza:get_child(hint, "urn:xmpp:hints") then
				stanza:reset():add_direct_child(st.stanza(hint, { xmlns = "urn:xmpp:hints" }));
			end
		end
		return;
	end
	log_refusal(stanza, why);
	if stanza.name ~= "presence" and type ~= "error" and not (is_iq and type == "result") then
		-- not <not-acceptable/>, which a room answers who is not in it (XEP-0045)
		origin.send(st.error_reply(stanza, "modify", "policy-violation", "The message is too large"));
	end
	return true;
end

local function check_client(event) return check(event, client) end

-- From another server or a connected component; not from a client, whose
-- stanza was looked at before, nor from this server's own modules (their
-- origin is a host, which has no connection, or none: an answer to a server).
local function check_others(event)
	local origin = event.origin;
	if origin and origin.conn and origin.type ~= "c2s" then return check(event, others) end
end

local first = 10000;
local function add_host(host)
	local context = module:context(host);
	for _, name in ipairs({ "message", "presence", "iq" }) do
		for _, to in ipairs({ "bare", "full", "host" }) do
			context:hook("pre-"..name.."/"..to, check_client, first);
			context:hook(name.."/"..to, check_others, first);
		end
	end
	-- a component's to another server
	context:hook("route/remote", check_others, first);
end
for host in pairs(hosts) do add_host(host) end
module:hook("host-activated", add_host);

module:log("info", "ready: a message has at most %s bytes, %s elements, %s levels", client.size, client.elements, client.depth);
