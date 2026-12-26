-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_muc_sub on Prosody's own rooms (muc.lib and its parts, from the package),
-- the host around them a stub: who may follow a room, what he gets, when it
-- ends, what a stranger can make a room keep.
--   lua5.4 test_muc_sub.lua DIR (of the module; the image's build runs it)
local dir, lib = arg[1] or "..", "/usr/lib/prosody/";
package.path, package.cpath = lib .. "?.lua;" .. package.path, lib .. "?.so;" .. package.cpath;

local failed, ran = 0, 0;
local function eq(name, got, want)
	ran = ran + 1;
	if got ~= want then
		failed = failed + 1;
		print("FAIL " .. name .. "\n  got  " .. tostring(got) .. "\n  want " .. tostring(want));
	else
		print("ok   " .. name);
	end
end

---------------------------------------------------------------------------
-- The server
---------------------------------------------------------------------------
local HOME, ROOMS = "home.test", "conference.home.test";
local accounts = {};
for name in ("ann bob cat dan eve owner"):gmatch("%a+") do accounts[name] = true end
local events = require "prosody.util.events".new();
local set = require "prosody.util.set";
_G.prosody = { hosts = { [HOME] = { type = "local" }, [ROOMS] = { type = "component" } }, events = events, full_sessions = {}, bare_sessions = {} };
package.loaded["prosody.core.usermanager"] = { user_exists = function (name, host) return host == HOME and accounts[name] or false end };
local ticks, cost = 1000, 0;   -- what a send takes, in seconds of this clock
package.loaded["prosody.util.time"] = setmetatable({ monotonic = function () return ticks end }, { __index = require "prosody.util.time" });
local st = require "prosody.util.stanza";
local parse = require "prosody.util.xml".parse;

local options, store, broken = { muc_sub_max_followers = 4, muc_sub_max_foreign = 2, muc_sub_max_rooms = 3 }, {}, false;
local sent, archived, known, saves = {}, 0, {}, 0;
local on_send;
local faulty, logged = {}, {};   -- to whom sending throws; the log's errors and warnings
local module = setmetatable({ host = ROOMS, name = "muc", _log = function () end }, { __index = function () return function () end end });
local function option(_, name, default)
	if options[name] ~= nil then return options[name] end
	return default;
end
for kind in ("boolean integer string number enum array"):gmatch("%a+") do module["get_option_" .. kind] = option end
function module:get_option_set(_, default) return set.new(default or {}) end
function module:get_option_period() return 3600 end
local waited = 0;   -- PostgreSQL's connection, as mod_storage_sql shares it: a new one waits for the disk
local function postgres()
	return { conn = { close = function () end }, params = { driver = "PostgreSQL" },
		transaction = function (self, f)
			if self.throws and self.conn and self.conn.off then error(self.throws) end
			self.conn = self.conn or { close = function () end }; return pcall(f) end,
		execute = function (self, words)
			assert(words == "SET synchronous_commit TO off" or words == "RESET synchronous_commit");
			if self.refuses == words then error "no" end
			self.conn.off = words ~= "RESET synchronous_commit";
			return true;
		end };
end
local connections = { pg = postgres(), lite = { conn = true, params = { driver = "SQLite3" } } };
local function asynchronous(engine) local conn = (engine or connections.pg).conn; return conn and conn.off or false end
function module:shared(path) return path == "/*/sql/connections" and connections or {} end
function module:hook(name, f, priority) events.add_handler(name, f, priority) end
function module:hook_global(name, f, priority) events.add_handler("global/" .. name, f, priority) end
function module:fire_event(name, event) return events.fire_event(name, event) end
function module:context() return self end
function module:send(stanza)
	ticks = ticks + cost;
	if stanza:get_child("event", "http://jabber.org/protocol/pubsub#event") and not asynchronous() then waited = waited + 1 end
	if on_send then on_send(stanza) end
	if faulty[stanza.attr.to] then error("a fault in some module") end
	sent[#sent + 1] = parse(tostring(stanza));
end
local timers, clock = {}, 1000000;
function module:add_timer(_, f) timers[#timers + 1] = f end
local real_time = os.time;
function os.time(t) return t and real_time(t) or clock end
function module:log(level, ...) if level == "error" or level == "warn" then logged[#logged + 1] = string.format(...) end end
function module:open_store()
	return {
		get = function (_, k) if broken == "get" then return nil, "no database" end return store[k] end;
		set_key = function (_, k, room, v)
			if broken == true and v or broken == "forget" then return nil, "no database" end
			store[k] = store[k] or {};
			store[k][room] = v;
			if next(store[k]) == nil then store[k] = nil end
			return true, true;   -- as SQL's
		end;
	};
end
local env = setmetatable({ module = module }, { __index = _G });
local libs = {};
function module:require(name)
	name = name:gsub("^muc/", "");
	if libs[name] == nil then libs[name] = assert(loadfile(lib .. "modules/muc/" .. name .. ".lib.lua", "t", env))() or true end
	return libs[name];
end
local muc = module:require "muc";
env.room_mt = muc.room_mt;
for name in ("subject history members_only moderated password persistent occupant_id whois lock"):gmatch("[%a_]+") do module:require(name) end
local mt = env.room_mt;   -- as mod_muc has it
mt.get_members_only, mt.get_password = libs.members_only.get, libs.password.get;
mt.get_presence_broadcast = module:require "presence_broadcast".get;
function module:depends() return { get_room_from_jid = function (jid) return known[jid] end } end
-- mod_muc_mam's part
local archiving, stored = true, nil;
module:hook("muc-add-history", function (event)
	if not archiving then return end
	archived, stored = archived + 1, st.clone(event.stanza);
	event.stanza:add_direct_child(st.stanza("stanza-id", { xmlns = "urn:xmpp:sid:0", by = event.room.jid, id = "a" .. archived }));
end);
assert(loadfile(dir .. "/mod_muc_sub.lua", "t", env))();

---------------------------------------------------------------------------
-- The people
---------------------------------------------------------------------------
local origin = { send = function (stanza) sent[#sent + 1] = stanza end };
local NS, MESSAGES = "urn:xmpp:mucsub:0", "urn:xmpp:mucsub:nodes:messages";
local function make(name)
	local room = muc.new_room(name .. "@" .. ROOMS);
	room.save = function () saves = saves + 1; return true, true end;
	room:set_affiliation(true, "owner@" .. HOME, "owner");
	known[room.jid] = room;
	return room;
end
local function iq(from, to, kind, xml)
	sent = {};
	local stanza = st.iq({ from = from, to = to, type = kind, id = "1" }):add_child(parse(xml));
	local handled = events.fire_event("iq-" .. kind .. (to == ROOMS and "/host/" or "/bare/") .. NS .. ":" .. stanza.tags[1].name, { origin = origin, stanza = stanza });
	local answer = sent[1];
	assert(handled and #sent == 1, "not answered once");
	if answer.attr.type == "error" then return select(2, answer:get_error()), answer end
	return answer.attr.type, answer;
end
local function subscribe(room, from, nick, more, inside)
	return iq(from, room.jid, "set", ("<subscribe xmlns='%s' nick='%s' %s>%s</subscribe>"):format(NS, nick, more or "", inside or "<event node='" .. MESSAGES .. "'/>"));
end
local function unsubscribe(room, from, whom)
	return iq(from, room.jid, "set", ("<unsubscribe xmlns='%s' %s/>"):format(NS, whom and "jid='" .. whom .. "'" or ""));
end
local function list(from, to)
	local result, answer = iq(from, to, "get", "<subscriptions xmlns='" .. NS .. "'/>");
	if result ~= "result" then return result end
	local rows = {};
	for row in answer.tags[1]:childtags("subscription") do
		rows[#rows + 1] = row.attr.jid .. "=" .. row.attr.nick .. (row:get_child("event").attr.node == MESSAGES and "" or "?");
	end
	return table.concat(rows, " ");
end
local function join(room, from, nick, role)
	local occupant = room:new_occupant(from:match("^[^/]+"), room.jid .. "/" .. nick);
	occupant.role = role or "participant";
	occupant:set_session(from, st.presence({ from = from, to = room.jid .. "/" .. nick }), true);
	room:save_occupant(occupant);
end
local function leave(room, from)
	room:handle_kickable(origin, st.message({ from = from, to = room.jid, type = "error" }));
end
local function say(room, from, xml, id)
	sent = {};
	local message = st.message({ type = "groupchat", from = from, to = room.jid, id = id or "m" });
	message:add_child(parse(xml or "<body xmlns='jabber:client'>hi</body>"));
	message.tags[1].attr.xmlns = message.tags[1].attr.xmlns ~= "jabber:client" and message.tags[1].attr.xmlns or nil;
	room:handle_groupchat_to_room(origin, message);
	local to = {};
	for _, stanza in ipairs(sent) do to[#to + 1] = stanza.attr.to .. (stanza.attr.type == "error" and "!" .. select(2, stanza:get_error()) or "") end
	table.sort(to);
	return table.concat(to, " ");
end

---------------------------------------------------------------------------
-- Following, and what comes
---------------------------------------------------------------------------
local room = make "hall";
local disco = st.stanza("query");
events.fire_event("muc-disco#info", { room = room, reply = disco, form = {}, formdata = {} });
local found;
for feature in disco:childtags("feature") do found = found or feature.attr.var == NS end
eq("a room says it can be followed", found, true);

local result, answer = subscribe(room, "ann@home.test/phone", "ann");
eq("an open room is followed without being in it", result, "result");
local took = answer:get_child("subscribe", NS);
eq("the answer names nick and node", took.attr.nick .. " " .. took.tags[1].attr.node .. " " .. #took.tags, "ann " .. MESSAGES .. " 1");
eq("one's own rooms, at the service", list("ann@home.test/desk", ROOMS), room.jid .. "=ann");
eq("nobody else's", list("bob@home.test/desk", ROOMS), "");
local before = saves;
subscribe(room, "ann@home.test/desk", "ann");
eq("the same again writes nothing", saves, before);
eq("with all of ejabberd's nodes asked for, the one is taken", #select(2, subscribe(room, "ann@home.test/desk", "ann", "",
	"<event node='urn:xmpp:mucsub:nodes:presence'/><event node='" .. MESSAGES .. "'/>")).tags[1].tags, 1);
eq("without that one there is nothing to take", subscribe(room, "bob@home.test/a", "bob", "", "<event node='urn:xmpp:mucsub:nodes:presence'/>"), "feature-not-implemented");
eq("no nick is refused", subscribe(room, "bob@home.test/a", ""), "jid-malformed");
eq("a nick of 256 bytes too", subscribe(room, "bob@home.test/a", ("b"):rep(256)), "jid-malformed");
eq("nobody subscribes another", subscribe(room, "owner@home.test/a", "bob", "jid='bob@home.test'"), "not-allowed");
eq("an address here without an account does not follow", subscribe(room, "ghost@home.test/a", "g"), "not-allowed");
eq("no room, no follower", subscribe({ jid = "none@" .. ROOMS }, "ann@home.test/a", "ann"), "item-not-found");

join(room, "bob@home.test/desk", "bob");
eq("a line goes to who is in the room and to who follows it", say(room, "bob@home.test/desk"), "ann@home.test bob@home.test/desk");
local wrapped;
for _, stanza in ipairs(sent) do if stanza.attr.to == "ann@home.test" then wrapped = stanza end end
eq("from the room's bare address, no groupchat", wrapped.attr.from .. " " .. tostring(wrapped.attr.type), room.jid .. " nil");
local item = wrapped:find("{http://jabber.org/protocol/pubsub#event}event/items/item");
eq("on the node of messages", wrapped:find("{http://jabber.org/protocol/pubsub#event}event/items").attr.node, MESSAGES);
local line = item.tags[1];
eq("the line inside, as the room says it", ("%s %s %s %s %s"):format(line.attr.xmlns, line.attr.type, line.attr.from, line.attr.to, line:get_child_text("body", "jabber:client")),
	"jabber:client groupchat " .. room.jid .. "/bob ann@home.test hi");
local id = line:get_child("stanza-id", "urn:xmpp:sid:0").attr.id;
eq("the room's archive id names both", item.attr.id .. " " .. wrapped.attr.id, id .. " " .. id);
eq("and it is to be archived", wrapped:get_child("store", "urn:xmpp:hints") ~= nil, true);
eq("typing goes to the room alone", say(room, "bob@home.test/desk", "<composing xmlns='http://jabber.org/protocol/chatstates'/>"), "bob@home.test/desk");
archiving = false;
eq("a room that archives nothing: the line comes", say(room, "bob@home.test/desk"), "ann@home.test bob@home.test/desk");
eq("and asks for no archive", sent[#sent]:get_child("store", "urn:xmpp:hints") or sent[1]:get_child("store", "urn:xmpp:hints"), nil);
archiving = true;
join(room, "ann@home.test/desk", "ann");
eq("one device in the room: the account gets no wrapper", say(room, "bob@home.test/desk"), "ann@home.test/desk bob@home.test/desk");
leave(room, "ann@home.test/desk");
eq("its session gone without a word: again", say(room, "bob@home.test/desk"), "ann@home.test bob@home.test/desk");

---------------------------------------------------------------------------
-- A line from outside
---------------------------------------------------------------------------
eq("a follower writes from outside; it comes back to him in a wrapper", say(room, "ann@home.test/phone"), "ann@home.test bob@home.test/desk");
local heard = sent[1].attr.to == "bob@home.test/desk" and sent[1] or sent[2];
eq("under his nick, with his occupant id", heard.attr.from .. " " .. tostring(heard:get_child("occupant-id", "urn:xmpp:occupant-id:0") ~= nil), room.jid .. "/ann true");
eq("a stranger does not", say(room, "cat@home.test/a"), "cat@home.test/a!not-acceptable");
join(room, "cat@home.test/a", "ann");
eq("nor a follower whose nick somebody has now", say(room, "ann@home.test/phone"), "ann@home.test/phone!conflict");
leave(room, "cat@home.test/a");
module:require "moderated".set(room, true);
eq("nor one who would be a visitor there", say(room, "ann@home.test/phone"), "ann@home.test/phone!forbidden");
module:require "moderated".set(room, false);
subscribe(room, "ann@home.test/phone", "anna");
eq("another nick: the same subscription under it", list("ann@home.test/desk", ROOMS), room.jid .. "=anna");
room:set_affiliation(true, "dan@home.test", "member", nil, { reserved_nickname = "dan" });
eq("a nick reserved by a member is his", subscribe(room, "ann@home.test/phone", "dan"), "conflict");
eq("he takes it", subscribe(room, "dan@home.test/a", "dan"), "result");

---------------------------------------------------------------------------
-- The room's list
---------------------------------------------------------------------------
eq("a follower does not see who else follows", list("ann@home.test/phone", room.jid), "forbidden");
eq("the owner does", list("owner@home.test/a", room.jid), "ann@home.test=anna dan@home.test=dan");
join(room, "eve@home.test/a", "eve", "moderator");
eq("a moderator too", list("eve@home.test/a", room.jid), "ann@home.test=anna dan@home.test=dan");
eq("another may not end one", unsubscribe(room, "bob@home.test/desk", "dan@home.test"), "forbidden");
eq("a moderator may", unsubscribe(room, "eve@home.test/a", "dan@home.test"), "result");
eq("an address that is none ends nobody's", unsubscribe(room, "ann@home.test/phone", "a@b@c"), "forbidden");
eq("it is ended", list("dan@home.test/a", ROOMS) .. list("owner@home.test/a", room.jid), "ann@home.test=anna");
eq("one's own", unsubscribe(room, "ann@home.test/phone"), "result");
eq("nothing is left of it", tostring(room._data.mucsub) .. tostring(store["ann@home.test"]), "nilnil");
eq("twice is no error", unsubscribe(room, "ann@home.test/phone"), "result");

---------------------------------------------------------------------------
-- Who loses the right
---------------------------------------------------------------------------
local function ends(what, change, from)
	local r = make "ends";
	from = from or "ann@home.test/phone";
	r:set_affiliation(true, "bob@home.test", "member");
	join(r, "bob@home.test/desk", "bob");
	assert(subscribe(r, from, "ann") == "result");
	change(r);
	eq(what .. ": no line", say(r, "bob@home.test/desk"), "bob@home.test/desk");
	eq(what .. ": no subscription", tostring(r._data.mucsub) .. tostring(store["ann@home.test"]), "nilnil");
	return r, from;
end
eq("a banned one cannot come back", subscribe(ends("a ban", function (r) r:set_affiliation(true, "ann@home.test", "outcast") end)), "forbidden");
prosody.hosts["far.test"] = nil;
ends("a ban of a whole server", function (r) r:set_affiliation(true, "far.test", "outcast") end, "ann@far.test/a");
eq("nor a stranger into a members' room", subscribe(ends("members only", function (r) module:require "members_only".set(r, true) end)), "registration-required");
local r, from = ends("a new password", function (r) module:require "password".set(r, "sesame") end);
eq("without it no", subscribe(r, from, "ann"), "not-authorized");
eq("nor with a wrong one", subscribe(r, from, "ann", "password='x'"), "not-authorized");
eq("with it yes", subscribe(r, from, "ann", "password='sesame'"), "result");
eq("and the lines come", say(r, "bob@home.test/desk"), "ann@home.test bob@home.test/desk");
eq("the password is not written down again", r._data.mucsub["ann@home.test"].password:find("sesame"), nil);
unsubscribe(r, from);

r = make "kick";
join(r, "ann@home.test/desk", "ann");
subscribe(r, "ann@home.test/desk", "ann");
r:handle_kickable(origin, st.error_reply(st.message({ from = r.jid, to = "ann@home.test/desk", type = "groupchat" }), "wait", "recipient-unavailable"));
eq("put out as the connection died: he is out, and follows", tostring(r:get_occupant_by_real_jid("ann@home.test/desk")) .. r._data.mucsub["ann@home.test"].nick, "nilann");
join(r, "ann@home.test/desk", "ann");
r:set_role(true, r.jid .. "/ann", nil);
eq("put out by the server itself: the same", tostring(r:get_occupant_by_real_jid("ann@home.test/desk")) .. r._data.mucsub["ann@home.test"].nick, "nilann");
join(r, "ann@home.test/desk", "ann");
join(r, "owner@home.test/a", "owner", "moderator");
assert(r:set_role("owner@home.test/a", r.jid .. "/ann", "visitor"));
eq("a moderator takes his voice: he follows", r._data.mucsub["ann@home.test"].nick, "ann");
assert(r:set_role("owner@home.test/a", r.jid .. "/ann", nil));
eq("a moderator's kick ends it at once", tostring(r._data.mucsub) .. tostring(store["ann@home.test"]), "nilnil");
r:set_affiliation(true, "dan@home.test", "member");
subscribe(r, "dan@home.test/a", "dan");
module:require "members_only".set(r, true);
r:set_affiliation(true, "dan@home.test", false);
eq("membership taken in a members' room", list("owner@home.test/a", r.jid) .. tostring(store["dan@home.test"]), "nil");

r = make "pow";
r._data.captcha_protected = true;
eq("behind a proof of work a stranger must come in first", subscribe(r, "ann@home.test/a", "ann"), "not-authorized");
join(r, "ann@home.test/a", "ann");
eq("in the room he may", subscribe(r, "ann@home.test/a", "ann"), "result");
leave(r, "ann@home.test/a");
eq("and still when he left", say(r, "ann@home.test/a"), "ann@home.test");

---------------------------------------------------------------------------
-- The room, the account
---------------------------------------------------------------------------
local frozen, state = r:freeze(true);
eq("a room put to sleep keeps its followers", muc.restore_room(frozen, state)._data.mucsub["ann@home.test"].nick, "ann");
events.fire_event("muc-room-destroyed", { room = r });
eq("a room destroyed has none, nor has the account it", tostring(r._data.mucsub) .. tostring(store["ann@home.test"]), "nilnil");
r = make "account";
subscribe(r, "ann@home.test/a", "ann");
subscribe(r, "bob@home.test/a", "bob");
events.fire_event("global/user-deleted", { username = "ann", host = HOME });
eq("an account deleted follows nothing, the others do", list("owner@home.test/a", r.jid) .. tostring(store["ann@home.test"]), "bob@home.test=bobnil");
known[r.jid] = nil;
eq("of a room that is gone the row goes too", unsubscribe(r, "bob@home.test/a") .. tostring(store["bob@home.test"]), "item-not-foundnil");
r = make "broken";
broken = true;
eq("what cannot be written is refused", subscribe(r, "ann@home.test/a", "ann"), "internal-server-error");
eq("and not half there", r._data.mucsub, nil);
broken = false;

---------------------------------------------------------------------------
-- Bounds: 4 without an affiliation a room, 2 of them of one other server, 3 rooms an account
---------------------------------------------------------------------------
r = make "bounds";
eq("two of another server", subscribe(r, "a@far.test/x", "a") .. subscribe(r, "b@far.test/x", "b"), "resultresult");
eq("not a third", subscribe(r, "c@far.test/x", "c"), "resource-constraint");
eq("two of ours beside them", subscribe(r, "ann@home.test/x", "ann") .. subscribe(r, "bob@home.test/x", "bob"), "resultresult");
eq("then the room is full", subscribe(r, "cat@home.test/x", "cat"), "resource-constraint");
eq("not for a member", subscribe(r, "owner@home.test/x", "owner"), "result");
eq("nor for who follows already", subscribe(r, "ann@home.test/x", "anna"), "result");
subscribe(make "b2", "ann@home.test/x", "ann");
subscribe(make "b3", "ann@home.test/x", "ann");
eq("three rooms an account", subscribe(make "b4", "ann@home.test/x", "ann"), "resource-constraint");

---------------------------------------------------------------------------
-- One nick, one follower
---------------------------------------------------------------------------
local function fresh(name)
	for person in pairs(store) do store[person] = nil end
	return make(name);
end
r = fresh "nicks";
subscribe(r, "ann@home.test/a", "ann");
eq("no two follow under one nick", subscribe(r, "bob@home.test/a", "ann"), "conflict");
join(r, "cat@home.test/a", "cat");
eq("nor under that of somebody in the room", subscribe(r, "bob@home.test/a", "cat"), "conflict");
eq("one's own there is one's own", subscribe(r, "cat@home.test/b", "cat"), "result");
r:set_affiliation(true, "ann@home.test", "outcast");
eq("who may no longer follow holds none", subscribe(r, "bob@home.test/a", "ann"), "result");
eq("but one who does not may not take one by changing to it", subscribe(r, "cat@home.test/a", "ann"), "conflict");

---------------------------------------------------------------------------
-- What he may there with another device; his address where all see it
---------------------------------------------------------------------------
r = fresh "voice";
subscribe(r, "ann@home.test/phone", "ann");
join(r, "ann@home.test/desk", "ann");
eq("another device of his in the room: he writes", say(r, "ann@home.test/phone"), "ann@home.test/desk");
join(r, "owner@home.test/a", "owner", "moderator");
r:set_role("owner@home.test/a", r.jid .. "/ann", "visitor");
eq("his voice was taken there: not from outside either", say(r, "ann@home.test/phone"), "ann@home.test/phone!forbidden");
r = fresh "open";
local anyone;
mt.get_whois = function () return anyone and "anyone" or "moderators" end;
subscribe(r, "ann@home.test/phone", "ann");
join(r, "bob@home.test/desk", "bob");
say(r, "ann@home.test/phone");
eq("the archive does not name who is hidden", stored:get_child("x", "http://jabber.org/protocol/muc#user"), nil);
anyone = true;
say(r, "ann@home.test/phone");
eq("where all see who is who, it does", stored:find("{http://jabber.org/protocol/muc#user}x/item").attr.jid, "ann@home.test");
local clean = true;
for _, stanza in ipairs(sent) do if tostring(stanza):find("muc#user", 1, true) then clean = false end end
eq("what goes out is as any line", #sent .. tostring(clean), "2true");
say(r, "bob@home.test/desk");
eq("one's in the room is left to mod_muc_mam", stored:get_child("x", "http://jabber.org/protocol/muc#user"), nil);
anyone = false;

---------------------------------------------------------------------------
-- Many followers, and what they need not hear
---------------------------------------------------------------------------
r = fresh "many";
join(r, "bob@home.test/desk", "bob");
r._data.mucsub = {};
for i = 1, 35 do r:set_affiliation(true, "m" .. i .. "@home.test", "member"); r._data.mucsub["m" .. i .. "@home.test"] = { nick = "m" .. i } end
for i = #timers, 1, -1 do timers[i] = nil end
cost = 0.00201;
say(r, "bob@home.test/desk", nil, "one");
eq("as many at once as the time allows, and the one in the room", #sent, 11);
local sent_first = sent;
say(r, "bob@home.test/desk", nil, "two");
eq("the next line waits its turn", #sent .. " " .. #timers, "1 1");
sent = sent_first;
local again = 0;
while timers[1]() do again = again + 1 end
local order, twice = {}, {};
for _, stanza in ipairs(sent) do
	local inner = stanza:find("{http://jabber.org/protocol/pubsub#event}event/items/item");
	if inner then
		order[#order + 1] = inner.tags[1].attr.id;
		twice[stanza.attr.to] = (twice[stanza.attr.to] or "") .. inner.tags[1].attr.id;
	end
end
eq("in the lines' order", table.concat(order), ("one"):rep(35) .. ("two"):rep(35));
eq("both to each", twice["m1@home.test"] .. twice["m35@home.test"], "onetwoonetwo");
say(r, "bob@home.test/desk", nil, "three");
events.fire_event("global/server-stopping", {});
eq("when Prosody stops the rest goes at once", #sent, 36);
eq("then there is nothing more", timers[#timers](), nil);
eq("who has read what is not sent", say(r, "bob@home.test/desk", "<displayed xmlns='urn:xmpp:chat-markers:0' id='x'/>"), "bob@home.test/desk");
eq("nor a receipt", say(r, "bob@home.test/desk", "<received xmlns='urn:xmpp:receipts' id='x'/>"), "bob@home.test/desk");
say(r, "bob@home.test/desk", "<reactions xmlns='urn:xmpp:reactions:0' id='x'/>");
eq("a reaction is", #sent, 11);
events.fire_event("global/server-stopping", {});
timers[#timers]();

---------------------------------------------------------------------------
-- The sending
---------------------------------------------------------------------------
local function crowd(name, n)
	local room_ = make(name);
	join(room_, "bob@home.test/desk", "bob");
	room_._data.mucsub = {};
	for i = 1, n do
		room_:set_affiliation(true, "m" .. i .. "@home.test", "member");
		room_._data.mucsub["m" .. i .. "@home.test"] = { nick = "m" .. i };
	end
	return room_;
end
local function drain()
	local n = 0;
	while timers[#timers] and timers[#timers]() do n = n + 1; assert(n < 100000) end
end
local function to_followers(from_room)
	local n = 0;
	for _, stanza in ipairs(sent) do if stanza.attr.from == from_room.jid and not stanza.attr.to:find "/" then n = n + 1 end end
	return n;
end
-- one that throws, first, in the middle and last: any way, 'pairs' has its own order
r = crowd("fault", 30);
for _, whom in ipairs { "m1@home.test", "m15@home.test", "m30@home.test" } do
	faulty = { [whom] = true };
	eq("a send that throws does not keep the line from the room", say(r, "bob@home.test/desk"):find("bob@home.test/desk", 1, true) ~= nil, true);
	drain();
	eq("nor from the other followers", to_followers(r), 29);
end
faulty = setmetatable({}, { __index = function (_, whom) return not whom:find "/" end });
say(r, "bob@home.test/desk");
drain();
faulty = {};
eq("all of them throw: the next line goes to all", (say(r, "bob@home.test/desk") and drain() or to_followers(r)), 30);
logged = {}; ticks = ticks + 61;
say(r, "bob@home.test/desk"); drain();
eq("it is said in the log, with how many and why", #logged .. " " .. tostring(logged[1]:find("^%d+ messages.*a fault in some module") ~= nil), "1 true");

-- a fault of the sending itself
local real_ticks = ticks;
ticks = setmetatable({}, { __add = function (_, n) return type(n) == "number" and real_ticks == 0 and n or error "the clock" end, __sub = function () return 0 end });
cost = 0; logged = {};
local real_send = module.send;
function module:send(stanza) sent[#sent + 1] = parse(tostring(stanza)) end
eq("the sending itself fails: the room has the line", say(r, "bob@home.test/desk"), "bob@home.test/desk");
eq("the log says so, once", #logged, 1);
module.send, ticks, cost = real_send, real_ticks, 0.00201;
say(r, "bob@home.test/desk");
drain();
eq("and the next line goes to all", to_followers(r), 30);
eq("and others' writes wait for the disk again", asynchronous(), false);

-- nobody else's write may go without the disk
local function others(name)   -- a line goes to all of R; what the connections are left as
	say(r, "bob@home.test/desk", nil, name); drain(); on_send = nil;
	local left = {};
	for which, engine in pairs(connections) do if engine.execute and asynchronous(engine) then left[#left + 1] = which end end
	return table.concat(left, " ");
end
local before_, nth = connections.pg.conn, 0;
on_send = function () nth = nth + 1; if nth == 5 then connections.pg.conn = { close = function () end } end end
eq("a connection made anew in the middle: it waits", others "anew" .. tostring(connections.pg.conn ~= before_), "true");
connections.second = postgres();
local both = true;
on_send = function (stanza) if not stanza.attr.to:find "/" then both = both and asynchronous() and asynchronous(connections.second) end end
eq("a second connection is set and set back too", others "second" .. tostring(both), "true");
connections.second = nil;
nth, logged, ticks = 0, {}, ticks + 61;
local seen_off = false;
on_send = function (stanza)
	if stanza.attr.to:find "/" then return end
	nth = nth + 1;
	if nth == 7 then coroutine.yield() end
end
local client = coroutine.create(function () sent = {}; say(r, "bob@home.test/desk", nil, "yields") end);
coroutine.resume(client);
eq("a send that would wait does not hold the client's stanza up", coroutine.status(client), "dead");
seen_off = asynchronous();
all = sent; drain(); on_send = nil;
eq("nor leave the disk out", seen_off, false);
eq("the other followers have the line", to_followers(r), 29);
connections.pg.refuses = "RESET synchronous_commit";
on_send = function () end
eq("what cannot be set back is given up", others "stuck" .. tostring(connections.pg.conn), "nil");
connections.pg.throws, connections.pg.conn = "RESET synchronous_commit", { close = function () error "closed" end };
eq("nor does it stay when setting back throws", others "thrown" .. tostring(connections.pg.conn), "nil");
connections.pg.throws = nil;
all = {}; say(r, "bob@home.test/desk", nil, "goes on"); all = sent; drain(); sent = all;
eq("and the next line still goes to all", to_followers(r), 30);
connections.pg.refuses = "SET synchronous_commit TO off"; connections.pg.conn = { close = function () end };
eq("what cannot be set stays as it is", others "unset", "");
connections.pg.refuses = nil;
waited = 0;

-- a loud room and a quiet one
local loud, quiet = crowd("loud", 500), crowd("quiet", 5);
say(loud, "bob@home.test/desk");
local all = sent;
say(quiet, "bob@home.test/desk");
sent = all;
timers[#timers]();
eq("a quiet room does not wait for a loud one", to_followers(quiet), 5);
drain();
eq("which gets its turns", to_followers(loud), 500);
logged = {}; ticks = ticks + 61;
local n = 0;
for i = 1, 60 do say(loud, "bob@home.test/desk", nil, "l" .. i) end
sent = {}; drain(); eq("many lines wait for hundreds, and none is passed over", (#logged == 0) and to_followers(loud) + 60 * 9 >= 60 * 500, true);
-- the bound is on bytes: five lines of 6 MB fit into the 32 of a room
local big, all_big = crowd("big", 4), {};
cost = 0.03;   -- one a turn
for i = 1, 8 do say(big, "bob@home.test/desk", "<body xmlns='jabber:client'>" .. ("x"):rep(6000000) .. "</body>", "l" .. i); for _, stanza in ipairs(sent) do all_big[#all_big + 1] = stanza end end
sent = all_big;
say(quiet, "bob@home.test/desk"); for _, stanza in ipairs(sent) do all_big[#all_big + 1] = stanza end
sent = all_big;
ticks = ticks + 61;
drain();
eq("past 32 MB that wait a room passes its lines over", to_followers(big), 20);
eq("alone", to_followers(quiet), 5);
eq("and says so", #logged .. tostring(logged[1]:match("^(%d+) messages")), "112");
-- and it is on what a line takes in memory: 40 of 4000 empty elements each, 16 KB to send, 1.2 MB of tables
local many = crowd("many", 1);
local others_ = crowd("others", 4);
local tables, passed = {}, nil;
say(others_, "bob@home.test/desk"); say(others_, "bob@home.test/desk");   -- the turns are theirs: nothing of the other room goes meanwhile
for i = 1, 40 do say(many, "bob@home.test/desk", "<x xmlns='urn:t'>" .. ("<a/>"):rep(4000) .. "</x>", "t" .. i) end
ticks = ticks + 61; logged = {}; sent = {};
drain();
passed = tonumber((logged[1] or "0"):match("^(%d+)"));
eq("tables count too", passed .. " of 40", "22 of 40");
sent = {}; say(big, "bob@home.test/desk", nil, "after"); all = sent; drain(); sent = all;
eq("what has gone waits no more: the next line goes to all", to_followers(big), 4);
cost = 0.00201;

local alone, before = crowd("alone", 1), nil;
for i = 1, 41 do   -- the room itself keeps 20
	say(alone, "m1@home.test/phone", "<body xmlns='jabber:client'>" .. ("x"):rep(100000) .. i .. "</body>", "own" .. i);
	if i == 21 then collectgarbage(); before = collectgarbage("count") end
end
collectgarbage();
eq("lines of the only follower, who has them back at once, are not kept", collectgarbage("count") - before < 2000, true);

eq("no write of theirs waited for the disk", waited, 0);
eq("everybody else's does", asynchronous(), false);

-- one's own line comes back at once, in its order
loud._data.mucsub["m7@home.test"].nick = "m7";
say(loud, "bob@home.test/desk", nil, "before");
say(loud, "m7@home.test/phone", nil, "own");
local own = {};
for _, stanza in ipairs(sent) do if stanza.attr.to == "m7@home.test" then own[#own + 1] = stanza:find("{http://jabber.org/protocol/pubsub#event}event/items/item").tags[1].attr.id end end
eq("who writes from outside has it back at once", own[#own], "own");
all = sent; drain();
n = 0;
for _, stanza in ipairs(sent) do if stanza.attr.to == "m7@home.test" then n = n + 1 end end
eq("once", n, #own);

-- it ends while lines wait
say(loud, "bob@home.test/desk");
local left = {};
for bare in pairs(loud._data.mucsub) do left[bare] = true end
for _, stanza in ipairs(sent) do left[stanza.attr.to] = nil end
local out_ = next(left);
loud:set_affiliation(true, out_, "outcast");
drain();
n = 0;
for _, stanza in ipairs(sent) do if stanza.attr.to == out_ then n = n + 1 end end
eq("who is banned meanwhile gets no more of them", n, 0);

-- the stop
cost = 0.05;
logged = {};
say(loud, "bob@home.test/desk");
local began = ticks;
events.fire_event("global/server-stopping", {});
eq("a stop waits ten seconds for the rest, no longer", ticks - began <= 10.1, true);
eq("and says what did not go", tostring(#logged > 0 and logged[#logged]:find("^%d+ messages to rooms' followers did not go") ~= nil), "true");
cost = 0;
drain();

---------------------------------------------------------------------------
-- An account elsewhere that is gone
---------------------------------------------------------------------------
r = fresh "far";
join(r, "bob@home.test/desk", "bob");
subscribe(r, "gone@far.test/a", "gone");
subscribe(r, "alive@far.test/a", "alive");
subscribe(r, "ann@home.test/a", "ann");
local function bounce(from) events.fire_event("message/bare", { origin = origin, stanza = st.message({ from = from, to = r.jid, type = "error" }) }) end
local function days(n, back)
	for _ = 1, n do
		for _ = 1, 3 do say(r, "bob@home.test/desk"); events.fire_event("global/server-stopping", {}); bounce "gone@far.test"; bounce "ann@home.test"; if back then bounce "alive@far.test" end end
		clock = clock + 86400;
	end
end
days(5, true);
days(1);
days(2, true);
eq("a week without a day it took anything", list("owner@home.test/a", r.jid), "alive@far.test=alive ann@home.test=ann");
eq("nothing is left of it", store["gone@far.test"], nil);

r = fresh "calm";
join(r, "bob@home.test/desk", "bob");
subscribe(r, "calm@far.test/a", "calm");
say(r, "bob@home.test/desk");
bounce "calm@far.test";   -- once, for whatever reason
for _ = 1, 10 do clock = clock + 86400; say(r, "bob@home.test/desk") end
eq("one refusal and a line a day: nobody is taken for gone", list("owner@home.test/a", r.jid), "calm@far.test=calm");
local function gone_days(n) for _ = 1, n do say(r, "bob@home.test/desk"); bounce "calm@far.test"; clock = clock + 86400 end end
gone_days(7);
say(r, "bob@home.test/desk");
eq("a line a day, each refused, for a week: he is", list("owner@home.test/a", r.jid), "");

---------------------------------------------------------------------------
-- A storage that fails
---------------------------------------------------------------------------
r = fresh "disk";
broken = "get";
eq("an account's rooms cannot be counted: nothing begins", subscribe(r, "ann@home.test/a", "ann") .. tostring(r._data.mucsub), "internal-server-errornil");
eq("nor listed", list("ann@home.test/a", ROOMS), "internal-server-error");
broken = false;
r.save = function () return nil, "no database" end;
eq("the room cannot be written: refused", subscribe(r, "ann@home.test/a", "ann") .. tostring(r._data.mucsub) .. tostring(store["ann@home.test"]), "internal-server-errornilnil");
r.save = function () end;
eq("a room that is written nowhere, not being persistent, is followed", subscribe(r, "ann@home.test/a", "ann"), "result");
unsubscribe(r, "ann@home.test/a");
r.save = function () return true, true end;
subscribe(r, "ann@home.test/a", "ann");
join(r, "bob@home.test/desk", "bob");
broken = "forget";
logged = {};
r:set_affiliation(true, "ann@home.test", "outcast");
eq("the end cannot be written: the room has the line, he does not, the log says so", say(r, "bob@home.test/desk") .. #logged, "bob@home.test/desk1");
broken = "get";
events.fire_event("global/user-deleted", { username = "ann", host = HOME });
eq("nor read for a deleted account", #logged, 2);
broken = false;

print(("%d run, %d failed"):format(ran, failed));
os.exit(failed == 0 and 0 or 1);
