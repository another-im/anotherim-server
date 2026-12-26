-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- MUC/Sub (urn:xmpp:mucsub:0) as ejabberd's mod_muc has it, on the rooms'
-- component: an account follows a room and gets its lines while none of its
-- devices is in it, so that a phone whose session is over is rung (mod_apush)
-- and finds them in its own archive.
-- https://docs.ejabberd.im/developer/xmpp-clients-bots/extensions/muc-sub/
--
-- * What a follower gets is the node of messages, no other: what a room keeps,
--   but for who has read or received what, in an event from the room's bare
--   address; to many some at a time. What the room archived asks to be archived
--   by the follower's server too (XEP-0334 <store/>), as ejabberd does by itself.
-- * may() says who may follow. It is asked when one subscribes, for every line
--   out and in, and before a list is shown: a ban, a room made members-only, a
--   new password for who has no affiliation end the subscription there. So does
--   a moderator's kick, at once.
-- * To subscribe is to come in: who has no affiliation must be in the room, or
--   know its password if it has one, or the room must be open; behind a proof
--   of work (mod_muc_captcha) only who is in it. Accounts of other servers may;
--   an address of this server without an account (a guest) may not.
-- * A follower writes without being in the room, under the nick he follows
--   with and with the role he would have there, or has with another device. No
--   two follow under one nick, nor under that of somebody in the room.
-- * Who follows from another server, where his account is gone, follows until
--   that server has refused every line for a week.
-- * Not here: ejabberd's other nodes; subscribing another; allow_subscription.
--   Unlike ejabberd the room's list is for its moderators alone.
--
-- Followers are the room's own data (room._data.mucsub), and end with a room
-- that is not persistent. The store mucsub is an account's list of rooms.
local cache = require "prosody.util.cache";
local jid = require "prosody.util.jid";
local sha256 = require "prosody.util.hashes".sha256;
local monotonic = require "prosody.util.time".monotonic;
local new_id = require "prosody.util.id".medium;
local st = require "prosody.util.stanza";
local user_exists = require "prosody.core.usermanager".user_exists;

local xmlns, node = "urn:xmpp:mucsub:0", "urn:xmpp:mucsub:nodes:messages";
local MAX_NICK = 255;
-- followers without an affiliation: of a room, and of those of one other server
local max_followers = module:get_option_integer("muc_sub_max_followers", 1000, 0);
local max_foreign = module:get_option_integer("muc_sub_max_foreign", 100, 0);
local max_rooms = module:get_option_integer("muc_sub_max_rooms", 1000, 0);
local only_registered_nick = module:get_option_boolean("enforce_registered_nickname", false);   -- mod_muc's own

local muc = module:depends("muc");
local rooms_of = module:open_store("mucsub", "keyval+");   -- bare JID -> room -> nick

module:add_feature(xmlns);
module:hook("muc-disco#info", function (event) event.reply:tag("feature", { var = xmlns }):up() end);

---------------------------------------------------------------------------
-- Who follows
---------------------------------------------------------------------------
local function followers(room) return room._data.mucsub or {} end

local function password_mark(room)
	local password = room:get_password();
	return password and sha256(room.jid .. "\0" .. password, true) or nil;
end

-- Whether BARE may have what the room says; PASSWORD is the mark of the one he
-- came with, NOW the room's (a hash: once for all who are asked about)
local function may(room, bare, password, now)
	local affiliation = room:get_affiliation(bare);
	if affiliation then return affiliation ~= "outcast" end
	return not room:get_members_only() and password == now;
end

local function forget(bare, room_jid)
	local ok, err = rooms_of:set_key(bare, room_jid, nil);
	if not ok and err then module:log("error", "The rooms of an account are not written: %s", err) end
end

local function drop(room, gone)
	if #gone == 0 then return end
	local of = followers(room);
	for _, bare in ipairs(gone) do of[bare] = nil end
	if next(of) == nil then room._data.mucsub = nil end
	local ok, err = room:save();
	if not ok and err then module:log("error", "The followers of %s are not written: %s", room.jid, tostring(err)) end
	for _, bare in ipairs(gone) do forget(bare, room.jid) end
end

-- Those who still may; the others are followers no more
local function current(room)
	local of, gone, now = {}, {}, password_mark(room);
	for bare, follower in pairs(followers(room)) do
		if may(room, bare, follower.password, now) then of[bare] = follower else gone[#gone + 1] = bare end
	end
	drop(room, gone);
	return of;
end

-- Why BARE may not go by NICK, or nil: an error's type, condition and text
local function nick_refusal(room, nick, bare)
	for owner, _, data in room:each_affiliation() do
		local reserved = data and data.reserved_nickname;
		if reserved == nick and owner ~= bare then return "cancel", "conflict", "That nickname is registered by another person" end
		if only_registered_nick and owner == bare and reserved and reserved ~= nick then
			return "cancel", "not-acceptable", "This room takes you under your registered nickname alone";
		end
	end
	local there = room:get_occupant_by_nick(room.jid .. "/" .. nick);
	if there and there.bare_jid ~= bare then return "cancel", "conflict", "That nickname is already in use by another occupant" end
end

local function followed_as(room, nick, bare)
	for other, follower in pairs(followers(room)) do
		if follower.nick == nick and other ~= bare then return true end
	end
	return false;
end

local function is_moderator(room, from)
	local affiliation, occupant = room:get_affiliation(from), room:get_occupant_by_real_jid(from);
	return affiliation == "owner" or affiliation == "admin" or occupant ~= nil and occupant.role == "moderator";
end

local function is_full(room, bare)
	local host, all, there = jid.host(bare), 0, 0;
	for other in pairs(followers(room)) do
		if not room:get_affiliation(other) then
			all = all + 1;
			if jid.host(other) == host then there = there + 1 end
		end
	end
	return all >= max_followers or not prosody.hosts[host] and there >= max_foreign;
end

---------------------------------------------------------------------------
-- The requests
---------------------------------------------------------------------------
-- The room an iq is for; nil when it is answered: there is none
local function room_for(event)
	local stanza = event.stanza;
	local room = muc.get_room_from_jid(stanza.attr.to);
	if room and not room._data.destroyed then return room end
	event.origin.send(st.error_reply(stanza, "cancel", "item-not-found", nil, module.host));
end

local function nodes_to(parent) return parent:tag("event", { node = node }):up() end

-- Why the sender may not begin to follow the room: an error's type, condition and text
local function refusal(room, from, bare, password)
	local affiliation = room:get_affiliation(bare);
	if affiliation == "outcast" then return "auth", "forbidden", "You have been banned from this room" end
	if not affiliation and room:get_members_only() then
		return "auth", "registration-required", "Membership is required to enter this room";
	end
	local host = prosody.hosts[jid.host(bare)];
	if host and host.type == "local" and not user_exists(jid.node(bare), jid.host(bare)) then
		return "cancel", "not-allowed", "Only an account can subscribe";
	end
	if affiliation ~= "owner" and not room:get_occupant_by_real_jid(from) then
		local wanted = room:get_password();
		if wanted then
			if password ~= wanted then return "auth", "not-authorized", "A password is required to enter this room" end
		elseif not affiliation and room._data.captcha_protected then
			return "auth", "not-authorized", "Join this room before you subscribe to it";
		elseif not affiliation and (room._data.locked or 0) > os.time() then
			return "cancel", "item-not-found";
		end
	end
	if not affiliation and is_full(room, bare) then return "wait", "resource-constraint", "Too many people follow this room" end
	local count = 0;
	local followed, err = rooms_of:get(bare);
	if err then return "wait", "internal-server-error" end
	for _ in pairs(followed or {}) do count = count + 1 end
	if count >= max_rooms then return "wait", "resource-constraint", "You follow too many rooms" end
end

module:hook("iq-set/bare/" .. xmlns .. ":subscribe", function (event)
	local origin, stanza = event.origin, event.stanza;
	local room = room_for(event);
	if not room then return true end
	local request, from = stanza.tags[1], stanza.attr.from;
	local bare = jid.bare(from);
	local function refuse(...)
		origin.send(st.error_reply(stanza, ...));
		return true;
	end
	if request.attr.jid then return refuse("cancel", "not-allowed", "Nobody is subscribed by another") end
	local address = #(request.attr.nick or "") <= MAX_NICK and jid.prep(room.jid .. "/" .. (request.attr.nick or ""), true);
	local nick = address and jid.resource(address);
	if not nick then return refuse("modify", "jid-malformed", "Nickname can't be empty, too long or malformed") end
	local asked, messages = false, false;
	for wanted in request:childtags("event") do
		asked, messages = true, messages or wanted.attr.node == node;
	end
	if asked and not messages then return refuse("cancel", "feature-not-implemented", "Only messages can be subscribed to") end

	local known = followers(room)[bare];
	if not known or not may(room, bare, known.password, password_mark(room)) then
		local kind, condition, text = refusal(room, from, bare, request.attr.password);
		if kind then return refuse(kind, condition, text) end
		known = nil;
	end
	local kind, condition, text = nick_refusal(room, nick, bare);
	if kind then return refuse(kind, condition, text) end
	if (not known or known.nick ~= nick) and followed_as(room, nick, bare) then
		current(room);   -- who may no longer holds no nick
		if followed_as(room, nick, bare) then return refuse("cancel", "conflict", "That nickname is already in use by another occupant") end
	end
	if not known or known.nick ~= nick then
		room._data.mucsub = followers(room);
		room._data.mucsub[bare] = { nick = nick, password = password_mark(room) };
		-- An error is no first value and a second: SQL has a second on success too, and
		-- a room that is not persistent, which is written nowhere, has neither
		local ok, err = room:save();
		if ok or not err then ok, err = rooms_of:set_key(bare, room.jid, nick) end
		if not ok then
			module:log("error", "A subscription is not written: %s", tostring(err));
			drop(room, { bare });
			return refuse("wait", "internal-server-error");
		end
	end
	origin.send(nodes_to(st.reply(stanza):tag("subscribe", { xmlns = xmlns, nick = nick })));
	return true;
end);

module:hook("iq-set/bare/" .. xmlns .. ":unsubscribe", function (event)
	local origin, stanza = event.origin, event.stanza;
	local own = jid.bare(stanza.attr.from);
	local bare = stanza.tags[1].attr.jid;
	bare = not bare and own or jid.prep(jid.bare(bare)) or "";
	if bare == own and not muc.get_room_from_jid(stanza.attr.to) then forget(own, stanza.attr.to) end
	local room = room_for(event);
	if not room then return true end
	if bare ~= own and not is_moderator(room, stanza.attr.from) then
		origin.send(st.error_reply(stanza, "auth", "forbidden", "Moderator privileges required"));
		return true;
	end
	if followers(room)[bare] then drop(room, { bare }) end
	origin.send(st.reply(stanza));
	return true;
end);

local function send_list(event, rows)
	local reply = st.reply(event.stanza):tag("subscriptions", { xmlns = xmlns });
	table.sort(rows, function (a, b) return a.jid < b.jid end);
	for _, row in ipairs(rows) do nodes_to(reply:tag("subscription", row)):up() end
	event.origin.send(reply);
	return true;
end

-- Of the service: the rooms one follows
module:hook("iq-get/host/" .. xmlns .. ":subscriptions", function (event)
	local rows, found, err = {}, rooms_of:get(jid.bare(event.stanza.attr.from));
	if err then
		event.origin.send(st.error_reply(event.stanza, "wait", "internal-server-error"));
		return true;
	end
	for room_jid, nick in pairs(found or {}) do rows[#rows + 1] = { jid = room_jid, nick = nick } end
	return send_list(event, rows);
end);

-- Of a room: who follows it
module:hook("iq-get/bare/" .. xmlns .. ":subscriptions", function (event)
	local room = room_for(event);
	if not room then return true end
	if not is_moderator(room, event.stanza.attr.from) then
		event.origin.send(st.error_reply(event.stanza, "auth", "forbidden", "Moderator privileges required"));
		return true;
	end
	local rows = {};
	for bare, follower in pairs(current(room)) do rows[#rows + 1] = { jid = bare, nick = follower.nick } end
	return send_list(event, rows);
end);

---------------------------------------------------------------------------
-- The lines
---------------------------------------------------------------------------
-- What a message may hold and yet say nothing to who is not there: typing, who
-- has read or received what, and what stands beside any message
local quiet = {
	["http://jabber.org/protocol/chatstates"] = true, ["urn:xmpp:chat-markers:0"] = true, ["urn:xmpp:receipts"] = true,
	["urn:xmpp:hints"] = true, ["urn:xmpp:sid:0"] = true, ["urn:xmpp:occupant-id:0"] = true, ["urn:xmpp:delay"] = true,
	["http://jabber.org/protocol/muc#user"] = true,
};
local function says_something(stanza)
	if stanza:get_child("body") then return true end
	for _, tag in ipairs(stanza.tags) do
		if not quiet[tag.attr.xmlns] and tag.name ~= "thread" and tag.name ~= "subject" then return true end
	end
	return false;
end

-- Each wrapper is a write to somebody's archive, and Prosody does one thing at
-- a time. So BUDGET seconds of sending, then a PAUSE for the others: some 40 of
-- 100, whatever a write takes. The rooms have their turns, one message each, so
-- that a loud one holds up itself alone; its lines keep their order.
local BUDGET, PAUSE, AT_STOP = 0.02, 0.03, 10;
-- What waits is a line, once, with those who are still to get it; bytes of a
-- room and in all: some 3000 lines to 200 followers, or to 1000 some 1000. A
-- line to however many goes where none waits.
local ROOM_MOST, MOST, ONE = 32 * 1024 * 1024, 128 * 1024 * 1024, 40;   -- ONE follower's place in a list
local backlogs, turns, at = {}, {}, 0;    -- room -> { first, last, waiting, size, lines }; the rooms with one, whose turn it was
local waiting, size, running = 0, 0, false;
local lost, last_said, last_error = 0, -math.huge, nil;

local function report()
	local now = monotonic();
	if lost == 0 or now - last_said < 60 then return end
	module:log("warn", "%d messages to rooms' followers were passed over; the rooms' archives have them. Last error: %s", lost, tostring(last_error or "none, too many at once"));
	lost, last_said, last_error = 0, now, nil;
end

local function wrap_and_send(line, bare)
	local of = line.room._data.mucsub;
	if not of or not of[bare] or line.room:get_affiliation(bare) == "outcast" then return end   -- it ended meanwhile
	local inner = st.clone(line.stanza);
	inner.attr.xmlns, inner.attr.to = "jabber:client", bare;
	local message = st.message({ from = line.room.jid, to = bare, id = line.id })
		:tag("event", { xmlns = "http://jabber.org/protocol/pubsub#event" })
			:tag("items", { node = node }):tag("item", { id = line.id }):add_child(inner):reset();
	if line.archived then message:tag("store", { xmlns = "urn:xmpp:hints" }):up() end
	module:send(message);
end

-- Whatever becomes of one, the others go on: a send runs all of the archive, push
-- and delivery. In a coroutine of its own: none may wait there for something, as
-- it could in that of a client's stanza, and let others write meanwhile
local function send_to(backlog, line, bare)
	line.to[bare] = nil;
	waiting, backlog.waiting = waiting - 1, backlog.waiting - 1;
	local sending = coroutine.create(wrap_and_send);
	local ok, err = coroutine.resume(sending, line, bare);
	if coroutine.status(sending) == "suspended" then ok, err = false, "it waits for something" end
	if not ok then lost, last_error = lost + 1, err end
end

-- A write of a portion does not wait for the disk (some 5 ms of the 6 one
-- takes): PostgreSQL has it there within a second, and with the next write that
-- does wait. Should the database's machine die in that second, those rows are
-- gone, nothing else. The connection is mod_storage_sql's and all of Prosody's:
-- it is set back before anybody else has a turn, or given up if that fails (a
-- new one waits for the disk).
local connections = module:shared("/*/sql/connections");
local function disk(words)
	for _, engine in pairs(connections) do
		if engine.params.driver == "PostgreSQL" and engine.conn then
			local ran, ok = pcall(engine.transaction, engine, function () assert(engine:execute(words)) end);
			if not (ran and ok) and words == "RESET synchronous_commit" and engine.conn then
				local conn = engine.conn;
				engine.conn = nil;
				pcall(function () conn:close() end);
			end
		end
	end
end

local function without_the_disk(f, ...)
	disk "SET synchronous_commit TO off";
	local ok, err = pcall(f, ...);
	disk "RESET synchronous_commit";
	return ok, err;
end

local function one_of(backlog)
	while backlog.first <= backlog.last do
		local line = backlog[backlog.first];
		local bare = next(line.to);
		if bare then return send_to(backlog, line, bare) end
		backlog[backlog.first], backlog.first = nil, backlog.first + 1;
		size, backlog.size = size - line.size, backlog.size - line.size;
	end
end

-- Nobody of the room's is still to get anything
local function finished(room_jid)
	size, backlogs[room_jid] = size - backlogs[room_jid].size, nil;
	for i, turn_of in ipairs(turns) do
		if turn_of == room_jid then
			table.remove(turns, i);
			if i <= at then at = at - 1 end
			return;
		end
	end
end

local function send_for(seconds)
	local stop = monotonic() + seconds;
	while waiting > 0 and monotonic() < stop do
		at = at % #turns + 1;
		local backlog = backlogs[turns[at]];
		one_of(backlog);
		if backlog.waiting == 0 then finished(turns[at]) end
	end
end

-- Also the timer's: how long until the next, nil for none
local function turn()
	local ok, err = without_the_disk(send_for, BUDGET);
	if not ok then   -- a fault here, not in what a send runs: what waits is given up, the next line begins anew
		module:log("error", "Sending to rooms' followers failed, %d messages are passed over: %s", waiting, tostring(err));
		backlogs, turns, at, waiting, size = {}, {}, 0, 0, 0;
	end
	report();
	if waiting > 0 then return PAUSE end
	running = false;
end

-- Those left go when Prosody stops, before the connections and the storage, in a part of the time it has for that
local function flush()
	without_the_disk(send_for, AT_STOP);
	if waiting > 0 then
		module:log("warn", "%d messages to rooms' followers did not go before the stop; the rooms' archives have them", waiting);
	end
end
module:hook_global("server-stopping", flush, 200);
function module.unload() flush() end

-- What a line takes in memory, some bytes too many: 4000 empty elements are 16 KB to send and 1.2 MB of tables
local function weight(stanza)
	local bytes = 300 + 60 * #stanza;
	for _ in pairs(stanza.attr) do bytes = bytes + 100 end
	for _, tag in ipairs(stanza.tags) do bytes = bytes + weight(tag) end
	return bytes;
end

local is_there;   -- below
local function out(room, stanza)
	local says = room._mucsub_says;
	local sender = says and says.stanza == stanza and says.bare;
	room._mucsub_says = nil;
	local archived;
	for tag in stanza:childtags("stanza-id", "urn:xmpp:sid:0") do
		if tag.attr.by == room.jid then archived = tag.attr.id end
	end
	local here, to, count = {}, {}, 0;
	for _, occupant in room:each_occupant() do here[occupant.bare_jid] = true end
	for bare in pairs(current(room)) do
		if not here[bare] and is_there(room, bare) then to[bare], count = true, count + 1 end
	end
	if count == 0 then return end
	local backlog = backlogs[room.jid] or { first = 1, last = 0, waiting = 0, size = 0 };
	local bytes = weight(stanza) + #tostring(stanza) + ONE * count;
	if backlog.waiting > 0 and backlog.size + bytes > ROOM_MOST or waiting > 0 and size + bytes > MOST then
		local own = to[sender or ""];
		lost = lost + count - (own and 1 or 0);
		if not own then return end
		to, count = { [sender] = true }, 1;
	end
	if not backlogs[room.jid] then
		backlogs[room.jid] = backlog;
		turns[#turns + 1] = room.jid;
	end
	local line = { room = room, stanza = st.clone(stanza), id = archived or new_id(), archived = archived, to = to, size = bytes };
	backlog.last = backlog.last + 1;
	backlog[backlog.last] = line;
	waiting, backlog.waiting = waiting + count, backlog.waiting + count;
	size, backlog.size = size + bytes, backlog.size + bytes;
	-- Who wrote it from outside has it at once, after what he was still to get:
	-- his app sends again what it does not find after a reconnect
	if to[sender or ""] then
		without_the_disk(function ()
			for i = backlog.first, backlog.last do
				if backlog[i].to[sender] then send_to(backlog, backlog[i], sender) end
			end
		end);
		if backlog.waiting == 0 then finished(room.jid) end
	end
end

-- Out, once mod_muc_mam (by muc-add-history, at 0) has given it its id. Nothing
-- here keeps a line from the room itself.
module:hook("muc-broadcast-message", function (event)
	local room, stanza = event.room, event.stanza;
	if not room._data.mucsub or stanza.attr.type ~= "groupchat" or not says_something(stanza) then return end
	local ok, err = pcall(out, room, stanza);
	if not ok then module:log("error", "A line of %s does not go to its followers: %s", room.jid, tostring(err)) end
	if not running and waiting > 0 then
		running = true;
		if turn() then module:add_timer(PAUSE, turn) end
	end
end, -1);

local rank = { visitor = 1, participant = 2, moderator = 3 };

-- In: before the room looks for the sender's role (50)
module:hook("muc-occupant-groupchat", function (event)
	local room, stanza = event.room, event.stanza;
	local bare = jid.bare(event.from);
	local follower = not event.occupant and followers(room)[bare];
	if not follower then return end
	if not may(room, bare, follower.password, password_mark(room)) then return drop(room, { bare }) end
	local kind, condition, text = nick_refusal(room, follower.nick, bare);
	if kind then
		event.origin.send(st.error_reply(stanza, kind, condition, text));
		return true;
	end
	-- what another device of his may there, whose voice was taken perhaps
	local role = room:get_default_role(room:get_affiliation(bare));
	local lowest;
	for _, occupant in room:each_occupant() do
		if occupant.bare_jid == bare and (not lowest or rank[occupant.role] < rank[lowest]) then lowest = occupant.role end
	end
	event.occupant = { nick = room.jid .. "/" .. follower.nick, bare_jid = bare, role = lowest or role };
	room._mucsub_says = { stanza = stanza, bare = bare };
end, 60);

-- Where everybody sees who is who, the archive says it of each line (XEP-0313,
-- 5.1.2; OMEMO's readers go by it). mod_muc_mam (0) asks the occupants alone.
local function real_address(room, stanza)
	local says = room._mucsub_says;
	return says and says.stanza == stanza and room:get_whois() == "anyone" and says.bare;
end
module:hook("muc-add-history", function (event)
	local room, stanza = event.room, event.stanza;
	local bare = real_address(room, stanza);
	if not bare or room._occupants[stanza.attr.from] then return end
	stanza:add_direct_child(st.stanza("x", { xmlns = "http://jabber.org/protocol/muc#user" })
		:tag("item", { affiliation = room:get_affiliation(bare) or "none", role = room:get_default_role(room:get_affiliation(bare)), jid = bare }));
end, 1);
module:hook("muc-add-history", function (event)   -- to the room itself it goes without, as any line
	if real_address(event.room, event.stanza) then event.stanza:remove_children("x", "http://jabber.org/protocol/muc#user") end
end, -0.5);

---------------------------------------------------------------------------
-- Accounts elsewhere that are gone
---------------------------------------------------------------------------
-- Their server says of a line that nobody took it; of one that was taken nobody
-- says anything. So days are counted on which some were refused and (nearly)
-- none was not, one after the other: an answer may be on its way.
local DAY, DAYS = 86400, 7;
local refused = cache.new(10000);   -- room and address -> { from, sent, failed, days }
local function key(room, bare) return room .. "\0" .. bare end

-- A line goes to BARE; false when he is gone, and follows no more
function is_there(room, bare)
	local r = refused:get(key(room.jid, bare));
	if not r then return true end
	if os.time() - r.from >= DAY then
		if r.failed == 0 or r.sent - r.failed > math.max(1, r.sent // 10) then
			refused:set(key(room.jid, bare), nil);
			return true;
		end
		r.from, r.sent, r.failed, r.days = os.time(), 0, 0, r.days + 1;
		if r.days >= DAYS then
			refused:set(key(room.jid, bare), nil);
			drop(room, { bare });
			module:log("info", "%s has refused everything for a week and follows %s no more", bare, room.jid);
			return false;
		end
	end
	r.sent = r.sent + 1;
	return true;
end

module:hook("message/bare", function (event)
	local attr = event.stanza.attr;
	if attr.type ~= "error" or jid.resource(attr.from) or prosody.hosts[jid.host(attr.from)] then return end
	local room = muc.get_room_from_jid(attr.to);
	if not room or not followers(room)[attr.from] then return end
	local r = refused:get(key(attr.to, attr.from)) or { from = os.time(), sent = 1, failed = 0, days = 0 };
	r.failed = r.failed + 1;
	refused:set(key(attr.to, attr.from), r);
end, 1);

---------------------------------------------------------------------------
-- The ends
---------------------------------------------------------------------------
-- A moderator's kick (307, and who did it). Not the room's own: whoever's connection
-- dies it puts out (333, by nobody), and all of them as Prosody stops.
module:hook("muc-broadcast-presence", function (event)
	if not event.actor or event.occupant.role or not followers(event.room)[event.occupant.bare_jid] then return end
	for status in event.x:childtags("status") do
		if status.attr.code == "307" then return drop(event.room, { event.occupant.bare_jid }) end
	end
end);

module:hook("muc-room-destroyed", function (event)
	for bare in pairs(followers(event.room)) do forget(bare, event.room.jid) end
	event.room._data.mucsub = nil;
end, 1);

module:hook_global("user-deleted", function (event)
	local bare = jid.join(event.username, event.host);
	local followed, err = rooms_of:get(bare);
	if err then module:log("error", "The rooms %s followed are not read, a deleted account's: %s", bare, tostring(err)) end
	for room_jid in pairs(followed or {}) do
		local room = muc.get_room_from_jid(room_jid);
		if room and followers(room)[bare] then drop(room, { bare }) else forget(bare, room_jid) end
	end
end);

module:log("info", "ready: the rooms can be followed");
