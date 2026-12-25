-- Copyright (C) 2026 Paavel A. SPDX-License-Identifier: MIT
-- A limit on the size and structure of a message.
--
-- A <message/> from a client, another server or a component is refused when
-- it is larger than message_max_size bytes, holds more than
-- message_max_elements elements or is nested deeper than message_max_depth
-- levels; 0 is no limit. Its sender gets <not-acceptable/> (type modify) with
-- nothing of the message in it; a message of type error is dropped without
-- an answer. The stream stays: c2s_stanza_size_limit and its like, which
-- end it, are limits apart.
--
-- It is looked at where it comes in, before the archive, the offline store,
-- carbons, push and the rooms, on every host, components too. What the server
-- makes itself (archive results, carbons, PEP's events) is not looked at.
--
-- Counted: every element, the <message/> too, which is level 1. The size is
-- the stanza's as XML, with the from the server stamps, whatever wraps the
-- message; but
--   * a pubsub event is held to the elements and the depth alone where it is
--     the content: no <body/> and no <encrypted/> beside it;
--   * MUC/Sub's event and a carbon are judged by the message inside;
--   * in these the rest, what is beside the content, is held to the size too;
--   * an archive's <result/> (XEP-0313) from another server or a component
--     is not looked at when it comes from an address without a resource, as
--     an archive's does, with no <body/> and no <encrypted/> beside it.
module:set_global();

local st = require "prosody.util.stanza";
local jid_resource = require "prosody.util.jid".resource;
local hosts = prosody.hosts;

local function bound(name, default)
	local n = module:get_option_integer(name, default, 0);
	return n > 0 and n or math.huge;
end
local max_size = bound("message_max_size", 262144);
local max_elements = bound("message_max_elements", 4096);
local max_depth = bound("message_max_depth", 64);

-- One pass over the elements, which ends at the bound: their number, or nil
-- and which bound the message is past.
local function count(el, level, n)
	if level > max_depth then return nil, "nested too deeply" end
	n = n + 1;
	if n > max_elements then return nil, "too many elements" end
	local why;
	for _, child in ipairs(el.tags) do
		n, why = count(child, level + 1, n);
		if not n then return nil, why end
	end
	return n;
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

local function fits(stanza)
	local size = size_of(stanza);
	if size <= max_size then return true end
	local message, event = content(stanza);
	if message then return size - size_of(message) <= max_size and fits(message) end
	return event ~= nil and size - size_of(event) <= max_size;
end

-- A client has no archive to answer from.
local function is_archive_result(origin, stanza)
	return origin.type ~= "c2s" and not jid_resource(stanza.attr.from)
		and stanza:get_child("result", "urn:xmpp:mam:2") ~= nil and not is_plain(stanza);
end

-- true: refused, and Prosody goes no further with it
local function check(event)
	local origin, stanza = event.origin, event.stanza;
	if is_archive_result(origin, stanza) then return end
	local n, why = count(stanza, 1, 0);
	if n then
		if max_size == math.huge or fits(stanza) then return end
		why = "too large";
	end
	module:log("info", "message from %s to %s refused: %s", stanza.attr.from, stanza.attr.to or "itself", why);
	if stanza.attr.type ~= "error" then
		origin.send(st.error_reply(stanza, "modify", "not-acceptable", "The message is too large"));
	end
	return true;
end

-- From another server or a connected component; not from a client, whose
-- message was looked at before, nor from this server's own modules (their
-- origin is a host, which has no connection, or none: an answer to a server).
local function check_incoming(event)
	local origin = event.origin;
	if origin and origin.conn and origin.type ~= "c2s" and event.stanza.name == "message" then return check(event) end
end

local first = 10000;
local function add_host(host)
	local context = module:context(host);
	for _, to in ipairs({ "bare", "full", "host" }) do
		context:hook("pre-message/"..to, check, first);
		context:hook("message/"..to, check_incoming, first);
	end
	-- a component's to another server
	context:hook("route/remote", check_incoming, first);
end
for host in pairs(hosts) do add_host(host) end
module:hook("host-activated", add_host);

module:log("info", "ready: a message has at most %s bytes, %s elements, %s levels", max_size, max_elements, max_depth);
