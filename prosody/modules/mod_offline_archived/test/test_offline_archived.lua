-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_offline_archived with Prosody's own mod_mam and mod_offline, the server
-- around them a stub: what is kept, who gets it, that push sees it, what the
-- copies from before become.
--   lua5.4 test_offline_archived.lua DIR (of the modules; the image's build runs it)
-- With a PostgreSQL's address as a second argument (its tables are emptied) on
-- mod_storage_sql, and mod_account_quota's trimming too.
local dir, lib = arg[1] or "../..", "/usr/lib/prosody/";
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
local HOST = "home.test";
local events = require "prosody.util.events".new();
local set = require "prosody.util.set";
local st = require "prosody.util.stanza";
_G.prosody = { hosts = { [HOST] = { type = "local", sessions = {}, modules = {} } }, events = events, paths = {}, full_sessions = {}, bare_sessions = {} };
package.loaded["prosody.core.usermanager"] = { user_exists = function () return true end };
package.loaded["prosody.core.rostermanager"] = { load_roster = function () return {} end };

local broken = {};   -- "store.method" -> so many calls go well, then none
local shared, stores, timers, hourly, errors, commands = {}, {}, {}, {}, 0, {};
local options = { sql = { driver = "PostgreSQL", host = arg[2], username = "postgres", password = "x", database = "postgres" }, archive_expires_after = math.huge, default_archive_policy = true, account_quota = 20000 };
local driver;
local handlers = {};   -- module -> what it hooked
local function new_module(name, where)
	local module = setmetatable({ host = HOST, name = name, _log = function () end }, { __index = function () return function () end end });
	local function option(_, key, default) if options[key] ~= nil then return options[key] end return default end
	for kind in ("boolean integer string number enum array period"):gmatch("%a+") do module["get_option_" .. kind] = option end
	module.get_option = option;
	function module:get_option_set(_, default) return set.new(default or {}) end
	function module:shared(path) shared[path] = shared[path] or {}; return shared[path] end
	function module:get_host_type() return "local" end
	function module:measure() return function () return function () end end end
	function module:hook(event, f, priority)
		handlers[name] = handlers[name] or {};
		table.insert(handlers[name], { event, f });
		events.add_handler(event, f, priority);
	end
	function module:hook_global(event, f, priority) events.add_handler("global/" .. event, f, priority) end
	function module:fire_event(event, data) return events.fire_event(event, data) end
	function module:add_timer(_, f) timers[#timers + 1] = f end
	function module:hourly(_, f) hourly[#hourly + 1] = f end
	function module:add_item(_, item) if item.section then commands[item.name] = item.handler end end
	function module:log(level, ...) if (level == "error" or level == "warn") and not next(broken) then errors = errors + 1; print("LOG", string.format(...)) end end
	function module:open_store(store, kind)
		local real = driver:open(store or name, kind);
		if not real and kind == "keyval+" then   -- as Prosody's storagemanager makes one
			real = driver:open(store, "keyval");
			function real:set_key(user, key, value)
				local all = self:get(user) or {};
				all[key] = value;
				return self:set(user, next(all) and all or nil);
			end
		end
		if name ~= "offline_archived" then return real end
		return setmetatable({}, { __index = function (_, method)   -- one that fails when told: BROKEN["store.method"] times
			local f = real[method];
			if type(f) ~= "function" then return f end
			return function (_, ...)
				local call = store .. "." .. method;
				if broken[call] then
					broken[call] = broken[call] - 1;
					if broken[call] < 0 then return nil, "no database" end
				end
				return f(real, ...);
			end
		end });
	end
	local env = setmetatable({ module = module, prosody = prosody }, { __index = _G });
	function env.import(from, ...)
		local out = {};
		for i, f in ipairs { ... } do out[i] = require("prosody." .. from)[f] end
		return table.unpack(out);
	end
	function module:require(what) return assert(loadfile(where:gsub("[^/]*$", "") .. what .. ".lib.lua", "t", env))() end
	function module:provides(_, d) driver = d or env.driver end
	return module, env;
end
local function load_module(name, where)
	local module, env = new_module(name, where);
	assert(loadfile(where, "t", env))();
	if module.load then module.load() end
	return module;
end
local function unload(name)
	for _, h in ipairs(handlers[name] or {}) do events.remove_handler(h[1], h[2]) end
	handlers[name] = nil;
end
if arg[2] then load_module("storage_sql", lib .. "modules/mod_storage_sql.lua") else load_module("storage_memory", lib .. "modules/mod_storage_memory.lua") end
load_module("mam", lib .. "modules/mod_mam/mod_mam.lua");
load_module("offline", lib .. "modules/mod_offline.lua");
if arg[2] then load_module("account_quota", dir .. "/mod_account_quota/mod_account_quota.lua") end
local pushed = 0;
events.add_handler("message/offline/handle", function () pushed = pushed + 1 end, 1);   -- where mod_cloud_notify looks

local offline, archive, since = driver:open("offline", "archive"), driver:open("archive", "archive"), driver:open("offline_since");
local function count(store, user)
	local n = 0;
	for _ in store:find(user) do n = n + 1 end
	return n;
end
local n = 0;
-- a message to somebody with no session, by mod_message's way
local function message(user, body, more, from, kind)
	n = n + 1;
	local stanza = st.message({ from = from or "bob@far.test/x", to = user .. "@" .. HOST, type = kind or "chat", id = "m" .. n });
	if body then stanza:text_tag("body", body) end
	if more then stanza:add_child(more) end
	local event = { origin = { type = "s2sin", send = function () end }, stanza = stanza };
	events.fire_event("message/bare", event);
	return events.fire_event("message/offline/handle", { origin = event.origin, stanza = event.stanza, username = user });
end
-- somebody signs in: what comes to him
local function signs_in(user, asked)
	local got = {};
	local session = { username = user, host = HOST, type = "c2s", mam_requested = asked, log = function () end };
	function session.send(stanza) got[#got + 1] = stanza end
	events.fire_event("message/offline/broadcast", { origin = session });
	local text = {};
	for i, stanza in ipairs(got) do text[i] = stanza:get_child_text("body") or stanza.tags[1].name end
	return table.concat(text, " "), got, session;
end
local typing = st.stanza("composing", { xmlns = "http://jabber.org/protocol/chatstates" });
local no_store = st.stanza("no-store", { xmlns = "urn:xmpp:hints" });

---------------------------------------------------------------------------
-- Prosody by itself, for the fault and for the copies from before
---------------------------------------------------------------------------
for i = 1, 3 do message("old", "o" .. i) end
eq("stock: a message to somebody signed out is there twice", count(archive, "old") .. " " .. count(offline, "old"), "3 3");
eq("stock: a client that asked the archive gets none", (signs_in("old", true)), "");
eq("stock: and they stay", count(offline, "old"), 3);
message("old", "secret", no_store);
message("old", nil, typing);
for i = 1, 250 do message("many", "x" .. i) end
message("lost", "gone from the archive");
archive:delete("lost");
for i = 1, 600 do message("wiped", "z" .. i) end
archive:delete("wiped");
message("psi", "p1");
message("psi", "p2");
-- an account that used our app: some waited, most came as it was there
message("app", "w1");
for i = 1, 5 do archive:append("app", nil, st.message({ from = "bob@far.test/x", to = "app@" .. HOST, type = "chat" }):text_tag("body", "live" .. i), os.time(), "bob@far.test") end
message("app", "w2");
for i = 1, 2 do message("app2", "v" .. i) end
local calls = { "offline.find", "offline.delete", "archive.find", "offline_copies.set_key", "offline_copies.get", "offline_since.get" };
for i in ipairs(calls) do for good = 0, 1 do for j = 1, 120 do message("c" .. i .. good, "k" .. j) end end end

local function load_ours() timers = {}; load_module("offline_archived", dir .. "/mod_offline_archived/mod_offline_archived.lua") end
load_ours();

---------------------------------------------------------------------------
-- The copies from before
---------------------------------------------------------------------------
eq("before the clean-up came to them: a client without the archive gets all, once, in order", (signs_in("psi")), "p1 p2");
eq("and it waits no more", count(offline, "psi") .. (signs_in("psi")), "0");
eq("one that asked the archive gets none, and none goes yet", (signs_in("old", true)) .. count(offline, "old"), "5");
for i, call in ipairs(calls) do
	for good = 0, 1 do   -- the first call fails, or the second
		broken[call] = good;
		local _, now = signs_in("c" .. i .. good);
		broken[call] = nil;
		local _, later = signs_in("c" .. i .. good);
		local got, n = {}, 0;
		for _, list in ipairs { now, later } do for _, s in ipairs(list) do n = n + 1; got[s:get_child_text("body")] = true end end
		local all = 0;
		for _ in pairs(got) do all = all + 1 end
		-- what cannot be deleted or forgotten may come again; nothing is lost
		local writes = call == "offline.delete" or call == "offline_copies.set_key" and good == 1;
		eq(call .. " fails after " .. good .. " in the clean-up: all come" .. (writes and "" or ", once each"), all .. " " .. (writes and 120 or n), "120 120");
	end
end
timers[1]();
timers[1]();
local steps = 2;
unload "offline_archived";   -- Prosody stops in the middle
load_ours();
while timers[1]() do steps = steps + 1 end
eq("page by page", steps >= 5, true);
eq("what the archive has is gone, and typing", count(offline, "old") .. " " .. count(offline, "many"), "1 0");
eq("what it does not have is there", count(offline, "lost") .. " " .. select(2, offline:find("old")()):get_child_text("body"), "1 secret");
eq("the archive cannot be asked for it: it stays", (function () broken["archive.find"] = 0; local r = signs_in("lost", true); broken["archive.find"] = nil; return r end)() .. count(offline, "lost"), "1");
eq("a client that asked the archive gets it, as the archive cannot give it", (signs_in("lost", true)) .. count(offline, "lost"), "gone from the archive0");
timers = {};
local _, parts, gone = signs_in("wiped", true);
eq("of many such ones 500 come at once", #parts .. " " .. count(offline, "wiped"), "500 100");
gone.destroyed = true;
eq("the rest is not sent into a connection that is over", tostring(timers[1]()) .. #parts .. " " .. count(offline, "wiped"), "nil500 100");
eq("but to the next", #select(2, signs_in("wiped", true)) .. " " .. count(offline, "wiped"), "100 0");
timers = {};
for i = 1, 1000 do message("wiped", "w" .. i, no_store) end
_, parts = signs_in("wiped", true);
while timers[1] and timers[1]() do end
local once, in_order = {}, true;
for i, stanza in ipairs(parts) do once[stanza:get_child_text("body")] = true; in_order = in_order and stanza:get_child_text("body") == "w" .. i end
eq("and without another sign-in by and by", #parts .. " " .. count(offline, "wiped") .. tostring(in_order), "1000 0true");
timers = {};
eq("the archive is whole", count(archive, "old") .. " " .. count(archive, "many"), "3 250");
eq("a client without the archive gets them all the same", (signs_in("old")), "o1 o2 o3 secret");
local _, got = signs_in("many");
eq("only what waited, not what was had live", (signs_in("app")), "w1 w2");
eq("and once", (signs_in("app")), "");
eq("who asked the archive gets none of the copies", (signs_in("app2", true)), "");
eq("nor does the next device", (signs_in("app2")), "");
eq("over more than a page, once each", #got .. " " .. got[1]:get_child_text("body") .. " " .. got[250]:get_child_text("body"), "250 x1 x250");
unload "offline_archived";
load_ours();
eq("it is done once", #timers, 0);

---------------------------------------------------------------------------
-- From now on
---------------------------------------------------------------------------
pushed = 0;
eq("a message to somebody signed out is taken", message("ann", "a1"), true);
message("ann", "a2");
eq("push sees each", pushed, 2);
eq("it is kept once", count(archive, "ann") .. " " .. count(offline, "ann"), "2 0");
local text;
text, got = signs_in("ann");
eq("a client without the archive gets them", text, "a1 a2");
local delay, id = got[1]:get_child("delay", "urn:xmpp:delay"), got[1]:get_child("stanza-id", "urn:xmpp:sid:0");
eq("dated by the server, under the archive's id", delay.attr.from .. " " .. id.attr.by .. " " .. tostring((archive:get("ann", id.attr.id)) ~= nil), HOST .. " ann@" .. HOST .. " true");
eq("once", (signs_in("ann")), "");
message("ann", "a3");
eq("those before are not sent again", (signs_in("ann")), "a3");
message("ann", "a4");
eq("a client that asked the archive gets none of them", (signs_in("ann", true)), "");
eq("and they wait for no other", (signs_in("ann")), "");

message("ann", "a5");
archive:append("ann", nil, st.message({ from = "ann@" .. HOST .. "/desk", to = "bob@far.test", type = "chat" }):text_tag("body", "mine"), os.time(), "bob@far.test");
message("ann", "a6");
eq("one's own lines are not among them", (signs_in("ann")), "a5 a6");

message("ann", "hidden", no_store);
eq("what is not archived is kept as before", count(offline, "ann"), 1);
message("ann", "a7");
eq("and comes", (signs_in("ann")), "a7 hidden");
message("ann", "hidden", no_store);
message("ann", nil, st.stanza("event", { xmlns = "http://jabber.org/protocol/pubsub#event" }), "room@mux.test", "normal");
eq("to a client that asked the archive too, if it has words", (signs_in("ann", true)), "hidden");
eq("and nothing stays", count(offline, "ann"), 0);
eq("typing is taken and kept nowhere", tostring(message("ann", nil, typing)) .. count(offline, "ann"), "true0");

message("ann", "a8");
message("ann", "a9");
archive:delete("ann", { ids = { since:get("ann").id } });
eq("the first gone from the archive (the quota): the rest comes", (signs_in("ann")):match("a9$"), "a9");

---------------------------------------------------------------------------
-- A storage that fails
---------------------------------------------------------------------------
local function with_broken(what, calls, f) broken[what] = calls; local r = f(); broken[what] = nil; return r end
for i = 1, 3 do message("err", "e" .. i) end
for _, call in ipairs { "archive.find", "archive.get", "offline_since.get" } do
	eq(call .. " fails: none", with_broken(call, 0, function () return (signs_in("err")) end), "");
end
eq("and nothing is lost", (signs_in("err")), "e1 e2 e3");
for i = 1, 150 do message("err", "f" .. i) end
local part = with_broken("archive.find", 1, function () return select(2, signs_in("err")) end);
local rest = select(2, signs_in("err"));
eq("it fails after the first page: the rest comes the next time, none twice", (#part + #rest) .. " " .. tostring(#rest >= 50) .. " " .. rest[1]:get_child_text("body"), "150 true f" .. (#part + 1));
for _, call in ipairs { "offline_since.get", "offline_since.set" } do
	with_broken(call, 0, function () message("err", "g1") end);
	eq(call .. " fails as a message comes: a copy is kept", count(offline, "err"), 1);
	eq("and comes", (signs_in("err")), "g1");
end
message("fresh", "h1");
unload "offline_archived";
load_ours();   -- that something is noted is not in memory now
with_broken("offline_since.get", 0, function () message("fresh", "h2") end);
message("fresh", "h3");
eq("a copy beside what was noted: once each", (signs_in("fresh")) .. count(offline, "fresh"), "h1 h2 h30");
message("err", "i1");
with_broken("offline_since.set", 0, function () signs_in("err") end);
eq("what could not be forgotten may come again, not more", (signs_in("err")), "i1");
message("err", "secret", no_store);
eq("the offline store cannot be read: what is in it stays", with_broken("offline.find", 0, function () return (signs_in("err", true)) end) .. count(offline, "err"), "1");
eq("for the next time", (signs_in("err", true)), "secret");

-- wrapped lines
local function line(inner)
	return require "prosody.util.xml".parse("<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mucsub:nodes:messages'><item id='1'>"
		.. "<message xmlns='jabber:client' type='groupchat' from='r@rooms.test/bob'>" .. inner .. "</message></item></items></event>");
end
message("wrap", nil, line "<body>of a room without an archive</body>", "r@rooms.test", "normal");
message("wrap", nil, line "<encrypted xmlns='urn:xmpp:omemo:2'/>", "r@rooms.test", "normal");
message("wrap", nil, line "<body>of one with</body><stanza-id xmlns='urn:xmpp:sid:0' by='r@rooms.test' id='7'/>", "r@rooms.test", "normal");
eq("three lines in wrappers", count(offline, "wrap"), 3);
eq("to a client that asked the archive go those no archive has", (signs_in("wrap", true)), "event event");

-- a dead connection that had asked the archive, and a line it did not acknowledge
local function dies(user, body, other)
	local event = { origin = { type = "s2sin" }, stanza = st.message({ from = "bob@far.test/x", to = user .. "@" .. HOST, type = "chat" }):text_tag("body", body) };
	events.fire_event("message/bare", event);
	local session = { username = user, mam_requested = true, presence = true };
	prosody.hosts[HOST].sessions[user] = { sessions = { a = session, b = other } };
	events.fire_event("delivery/failure", { session = session, stanza = event.stanza });
	prosody.hosts[HOST].sessions[user] = nil;
end
dies("con", "first ever");
eq("the next session gets it, if it does not ask", (signs_in("con")), "first ever");
dies("con", "second");
eq("and not if it does", (signs_in("con", true)) .. (signs_in("con")), "");
dies("con", "third", { presence = true });
eq("nor if another device was there", (signs_in("con")), "");
dies("con", "fourth", {});
eq("one that is just signing in is none", (signs_in("con")), "fourth");

-- an old one handed out from the copies, and the connection dies on it
message("old2", "had live");
local old_event = { origin = { type = "s2sin" }, stanza = st.message({ from = "bob@far.test/x", to = "old2@" .. HOST, type = "chat" }):text_tag("body", "waited") };
events.fire_event("message/bare", old_event);
signs_in("old2", true);
message("old2", "after it, had live");
signs_in("old2", true);
for _, asked in ipairs { true, false } do   -- mod_smacks hands it on to the offline store only where the archive was not asked
	events.fire_event("delivery/failure", { session = { username = "old2", mam_requested = asked }, stanza = old_event.stanza });
	if not asked then events.fire_event("message/offline/handle", { origin = {}, username = "old2", stanza = old_event.stanza }) end
	message("old2", "new");
	eq("the next client without the archive gets that one and what is new, not what was had", (signs_in("old2")) .. count(offline, "old2"), "waited new0");
end
with_broken("offline_copies.set_key", 0, function ()
	events.fire_event("delivery/failure", { session = { username = "old2" }, stanza = old_event.stanza });
	events.fire_event("message/offline/handle", { origin = {}, username = "old2", stanza = old_event.stanza });
end);
eq("where it cannot be noted by itself it is not lost", (signs_in("old2")):match("^waited") , "waited");

message("eve", "e1");
unload "offline_archived";
load_ours();
eq("a restart forgets nothing", (signs_in("eve")), "e1");

---------------------------------------------------------------------------
-- The quota: 20000 bytes here
---------------------------------------------------------------------------
if arg[2] then
local long = ("y"):rep(1000);
for i = 1, 10 do message("max", i .. long) end
for i = 1, 40 do offline:append("max", nil, st.message({ from = "bob@far.test", to = "max@" .. HOST }):text_tag("body", i .. long), os.time(), "") end
hourly[1]();
eq("what else is kept costs no history", count(archive, "max"), 10);
eq("it is held to the limit by itself, the oldest gone", count(offline, "max") > 5 and count(offline, "max") < 20, true);
for i = 11, 40 do message("max", i .. long) end
hourly[1]();
local left = count(archive, "max");
eq("an archive past the limit loses its oldest", left > 5 and left < 20 and select(2, archive:find("max")()):get_child_text("body") ~= "1" .. long, true);
end

eq("nothing was wrong on the way", errors, 0);
print(("%d run, %d failed"):format(ran, failed));
os.exit(failed == 0 and 0 or 1);
