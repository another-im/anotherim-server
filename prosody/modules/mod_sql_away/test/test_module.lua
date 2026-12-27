-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_sql_away.lua on the image's own util.sasl and util.sql; LuaDBI is a stand-in
-- (tests/db-away.sh prosody has PostgreSQL). Run at the image's build:
--   lua5.4 test_module.lua DIR
local failed, ran = 0, 0;
local function eq(name, got, want)
	ran = ran + 1;
	if got ~= want then failed = failed + 1; print("FAIL " .. name .. "\n  got  " .. tostring(got) .. "\n  want " .. tostring(want)); else print("ok   " .. name); end
end
local clock = 100;
package.loaded["prosody.util.time"] = { monotonic = function () return clock end, now = os.time };
local away, slow, tries, open, orphans = false, 0, 0, 0, 0;
local dbi = { Drivers = function () end };
function dbi.Connect()
	tries = tries + 1; clock = clock + slow;
	if away then return nil, "no server" end
	local conn, there = {}, true;
	function conn.autocommit() end
	function conn.ping() return there and not away end
	conn.commit = conn.ping; conn.rollback = conn.ping;
	function conn.prepare(_, sql)
		if away then return nil, "no connection" end
		open = open + 1;
		local statement, closed = {}, false;
		function statement.execute() if away then return nil, "no connection" end return true end
		function statement.rows() local n = 0; return function () n = n + 1; if n == 1 then return { sql } end end end
		function statement.close() if not closed then closed = true; open = open - 1; if not there then orphans = orphans + 1 end end end
		return statement;
	end
	return conn;
end
package.loaded["DBI"] = dbi;
local sql = require "prosody.util.sql";
local told = 0;
local engine = sql:create_engine({ driver = "PostgreSQL", database = "x" }, nil, function () told = told + 1 end);
local new_sasl = require "prosody.util.sasl".new;
local methods = getmetatable(new_sasl("", { mechanisms = {} })).__index;
local before = methods.process;
local connections, logged = {}, 0;
local module = { name = "sql_away" };
local kind, hooks, full = "local", nil, false;
local archive_store = {}; archive_store.__index = archive_store;
function archive_store:append(...) if full then return nil, full end return self.store .. select("#", ...) end
local append_before = archive_store.append;
local archive = setmetatable({ store = "archive" }, archive_store);
function module:open_store(name) return setmetatable({ store = name }, archive_store) end   -- luacheck: ignore 212/self
function module:get_host_type() return kind end   -- luacheck: ignore 212/self
function module:get_option_string(_, default) return default end   -- luacheck: ignore 212/self
function module:hook(name, f, priority) hooks.add_handler(name, f, priority) end   -- luacheck: ignore 212/self
function module:shared(name) assert(name == "/*/sql/connections"); return connections end   -- luacheck: ignore 212/self
function module:log() logged = logged + 1 end   -- luacheck: ignore 212/self
local function load() hooks = hooks or require "prosody.util.events".new(); assert(loadfile((arg[1] or "..") .. "/mod_sql_away.lua", "t", setmetatable({ module = module }, { __index = _G })))() end
load();

local accounts = { ann = "secret" };
local function login(user, password)
	local handler = new_sasl("home.test", { plain_test = function (_, name, given)
		local ok = engine:transaction(function () engine:update("update"); for _ in engine:select("select") do end return true end);
		if not ok or accounts[name] ~= given then return nil end
		return true, true;
	end });
	assert(handler:select "PLAIN");
	local status, condition = handler:process("\0" .. user .. "\0" .. password);
	return status .. (condition and " " .. condition or "");
end
eq("no database known: as ever", login("ann", "wrong"), "failure not-authorized");
connections.one = engine;
eq("right", login("ann", "secret"), "success");
eq("wrong", login("ann", "wrong"), "failure not-authorized");
eq("nobody", login("eve", "x"), "failure not-authorized");
eq("nothing is logged of these; one connection, its two statements kept (the encoding's)", logged .. " " .. tries .. " " .. open, "0 1 2");
local ok, first, second = engine:transaction(function () return "x", "y" end);
eq("a query's answer is whole", tostring(ok) .. first .. second, "truexy");
away = true;
eq("the database away: come later", login("ann", "secret"), "failure temporary-auth-failure");
eq("... said in the log", logged, 1);
eq("... the connection's statements are closed with it, not left to be collected", open .. " " .. orphans .. " " .. told, "0 0 1");
tries = 0;
for _ = 1, 50 do login("ann", "secret") end
eq("... no more connections are tried at once", tries, 0);
eq("... whoever asks is told the same", login("eve", "x"), "failure temporary-auth-failure");
clock = clock + 2;
login("ann", "secret");
eq("... one two seconds later", tries, 1);
clock = clock + 2; slow, tries = 5, 0;
login("ann", "secret"); clock = clock + 4; login("ann", "secret");
eq("... one that took five seconds is not tried for five", tries, 1);
clock = clock + 1; slow = 0; away = false;
eq("it is back: wrong is wrong", login("ann", "wrong"), "failure not-authorized");
eq("... and right right, on a new connection", login("ann", "secret") .. " " .. tries, "success 2");
eq("another kind of failure is none of the connection's", tostring((engine:transaction(function () error "bad" end))) .. " " .. open, "false 2");
module.unload();
eq("unloaded, util.sasl is as it was", methods.process, before);
load(); local first = module.unload; load(); away = true;
eq("loaded for two hosts: the same", login("ann", "secret"), "failure temporary-auth-failure");
module.unload(); first();

-- a message the archive does not take. Prosody's own hooks stand in: the archive's at 0, delivery behind
local st = require "prosody.util.stanza";
local got, keeps;
local origin = { send = function (s) got[#got + 1] = s.attr.type .. " to " .. s.attr.to .. " " .. table.concat({ s:get_error() }, " ", 1, 2) end };
local function delivered() got[#got + 1] = "delivered" end
local function say(name, stanza)
	got = {};
	hooks.fire_event(name, { origin = origin, stanza = stanza });
	return table.concat(got, ", ");
end
local function message(type, tag) return st.message({ type = type, from = "ann@home.test/a", to = "bob@home.test", id = "1" }):tag(tag or "body"):text("hi"):up() end
hooks = nil; load();
for _, name in ipairs { "pre-message/bare", "message/bare" } do
	hooks.add_handler(name, function (event) if keeps then archive:append("ann", nil, event.stanza, 1, "bob") end end, 0);
	hooks.add_handler(name, delivered, -1);
end
keeps = true;
for _, name in ipairs { "pre-message/bare", "message/bare" } do
	full = false;
	eq(name .. ": kept, and goes on", say(name, message "chat"), "delivered");
	full = "no connection";
	eq(name .. ": not kept: the sender is told, and nobody has it", say(name, message "chat"), "error to ann@home.test/a wait internal-server-error");
	eq(name .. ": an encrypted one too", say(name, message("chat", "encrypted")), "error to ann@home.test/a wait internal-server-error");
	eq(name .. ": typing goes on", say(name, message("chat", "composing")), "delivered");
	eq(name .. ": an error is not answered", say(name, message "error"), "delivered");
	full = "quota-limit";
	eq(name .. ": over a quota is not that", say(name, message "chat"), "delivered");
	full, keeps = "no connection", false;
	eq(name .. ": one that is not to be kept goes on", say(name, message "chat"), "delivered");
	keeps = true;
end
full = false;
eq("the archive's answer is whole", archive:append(1, 2, 3), "archive3");
module.unload();
hooks, kind = nil, "component"; load();
local room, remembered, log = { jid = "club@rooms.test" }, 0, setmetatable({ store = "muc_log" }, archive_store);
hooks.add_handler("muc-broadcast-message", function (event) hooks.fire_event("muc-add-history", event) end, 0);
hooks.add_handler("muc-add-history", function (event) log:append("club", nil, event.stanza, 1, "x") end, 0);
hooks.add_handler("muc-add-history", function () remembered = remembered + 1 end, -1);
local function line(stanza, by_the_room)
	got, remembered = {}, 0;
	if not by_the_room then hooks.fire_event("muc-occupant-groupchat", { room = room, origin = origin, from = stanza.attr.from, stanza = stanza }) end
	stanza.attr.from = room.jid .. "/ann";
	if not hooks.fire_event("muc-broadcast-message", { room = room, stanza = stanza }) then delivered() end
	return table.concat(got, ", ") .. ", remembered " .. remembered;
end
eq("a room's line is kept, and goes to all", line(message "groupchat"), "delivered, remembered 1");
full = "no connection";
eq("not kept: who wrote it is told, by the room, and nobody has it", line(message "groupchat"), "error to ann@home.test/a wait internal-server-error, remembered 0");
eq("the room's own word goes on", line(message "groupchat", true), "delivered, remembered 1");
full = false;
eq("the next is kept again", line(message "groupchat"), "delivered, remembered 1");
module.unload();
eq("unloaded, the archive is as it was", archive_store.append, append_before);
print(string.format("%d of %d", ran - failed, ran));
os.exit(failed == 0 and 0 or 1);
