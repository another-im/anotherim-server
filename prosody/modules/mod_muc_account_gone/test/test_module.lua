-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_muc_account_gone.lua itself, rooms and storage stand-ins (Prosody's own
-- are in tests/heir.sh); run at the image's build:  lua5.4 test_module.lua DIR
local failed, ran = 0, 0;
local function eq(name, got, want)
	ran = ran + 1;
	if got ~= want then failed = failed + 1; print("FAIL " .. name .. "\n  got  " .. tostring(got) .. "\n  want " .. tostring(want)); else print("ok   " .. name); end
end
local clock, cost = 100, 0;
package.loaded["prosody.util.time"] = { monotonic = function () clock = clock + cost; return clock end };

local living, unreadable, refuses = {}, nil, nil;
prosody = { hosts = { ["home.test"] = {} } };
package.loaded["prosody.core.usermanager"] = { user_exists = function (user) return living[user] or false end };
local stores, live, restored, broken = {}, {}, 0, nil;
local function room(name, rights)
	local r = { jid = name .. "@rooms.test", _affiliations = rights };
	function r:set_affiliation(actor, bare, to) assert(actor == true); if refuses == name then return nil, "cancel", "not-allowed" end self._affiliations[bare] = to; stores.config[name][bare] = to; return true end
	return r;
end
local function start()   -- the module anew, as after a restart
	local hooks, timers, logged = {}, {}, {};
	local module = {};
	module.host = "rooms.test";
	function module:depends() return {
		live_rooms = function () return coroutine.wrap(function () for _, r in pairs(live) do coroutine.yield(r) end end) end;
		get_room_from_jid = function (room_jid)
			local name = room_jid:match "^[^@]+";
			if live[name] then return live[name] end
			restored = restored + 1;
			if unreadable == name then return false end   -- as mod_muc's restore_room
			if unreadable == name .. " broken" then return { jid = room_jid, _affiliations = {}, set_affiliation = function () error "never" end } end
			local rights = {};
			for k, v in pairs(stores.config[name]) do rights[k] = v end
			return room(name, rights);
		end } end
	function module:open_store(name)
		stores[name] = stores[name] or {};
		return { get = function (_, key) if broken == name then return nil, "down" end return key and stores[name][key] or not key and stores[name] end,
			set = function (_, _, key, value) stores[name][key] = value; return true end };
	end
	function module:hook_global(name, f) hooks[name] = f end
	function module:add_timer(_, f) timers[#timers + 1] = f end
	function module:log(level, text, ...) logged[#logged + 1] = level .. " " .. text:format(...) end
	assert(loadfile((arg[1] or "..") .. "/mod_muc_account_gone.lua", "t", setmetatable({ module = module }, { __index = _G })))();
	return { delete = function (user, host) hooks["user-deleted"] { username = user, host = host or "home.test" } end;
		free = function (user, host) local event = { username = user, host = host or "home.test", done = {} }; hooks["deleted-name-free"](event); return event.failed or table.concat(event.done) end;
		turns = function (most)
			local n = 0;
			while timers[1] and n < (most or 1000) do n = n + 1; local f = table.remove(timers, 1); if f() then timers[#timers + 1] = f end end
			return n;
		end; logged = logged };
end
local function rights(who)
	local out = {};
	for name, config in pairs(stores.config) do if config[who] then out[#out + 1] = name .. " " .. config[who] end end
	table.sort(out);
	return table.concat(out, ", ");
end
local function rooms()
	stores = { config = { own = { ["ann@home.test"] = "owner" }, club = { ["bob@home.test"] = "owner", ["ann@home.test"] = "member" },
		shut = { ["ann@home.test"] = "outcast", ["bob@home.test"] = "owner" }, others = { ["bob@home.test"] = "owner", ["ann@away.test"] = "admin" } }, persistent = {} };
	for name in pairs(stores.config) do stores.persistent[name .. "@rooms.test"] = true end
	live = { club = room("club", { ["bob@home.test"] = "owner", ["ann@home.test"] = "member" }) };
	restored = 0;
end

rooms();
local m = start();
m.delete "ann";
eq("nothing is looked at while the account is being deleted", rights "ann@home.test", "club member, own owner, shut outcast");
m.turns();
eq("her rights are gone, in rooms in memory and in others, a ban too", rights "ann@home.test", "");
eq("in memory as well", live.club._affiliations["ann@home.test"], nil);
eq("everybody else's stay", rights "bob@home.test" .. "; " .. rights "ann@away.test", "club owner, others owner, shut owner; others admin");
eq("no room is brought into memory for nothing", restored, 2);
eq("nothing is left to do", next(stores.accounts_gone), nil);

rooms(); cost = 0.011;   -- two rooms a turn at most
m = start();
m.delete "ann"; m.delete "bob";
eq("others have their turn in between", m.turns() > 3, true);
eq("two deleted, one after the other", rights "ann@home.test" .. rights "bob@home.test", "");

rooms();
m = start();
m.delete "ann"; m.turns(1);
eq("a stop in the middle: it is written down", stores.accounts_gone["ann@home.test"] ~= nil, true);
m = start(); m.turns();
eq("and the next start goes on", rights "ann@home.test" .. tostring(next(stores.accounts_gone)), "nil");

rooms(); cost = 0;
m = start(); broken = "config"; m.delete "ann"; m.turns(); broken = nil;
eq("the storage away: said", m.logged[#m.logged]:match "^error [^:]*", "error The rooms are not looked through for ann@home.test, a deleted account");
m = start(); m.turns();
eq("and done at the next start", rights "ann@home.test", "");

rooms();
m = start();   -- deleted before there was the module
eq("a name that is freed: what the old one had goes at once", m.free "ann" .. "; " .. rights "ann@home.test", "its rights in 3 rooms of rooms.test are gone; ");
eq("one that had nothing", m.free "eve", "");
rooms(); broken = "config";
m = start(); eq("the storage away: it says so", m.free "ann", "down"); broken = nil;
rooms(); m = start();
m.delete "ann"; living.ann = true; m.turns();
eq("a name that has an account is let alone", rights "ann@home.test", "club member, own owner, shut outcast");
living.ann = nil;

for _, how in ipairs { "own", "own broken" } do   -- mod_muc gives no room, or one without anybody's rights
	rooms(); m = start(); unreadable = how;
	eq("a room that cannot be read (" .. how .. "): the name is not freed", m.free("ann"):match "^own@rooms.test cannot be read" or "freed", "own@rooms.test cannot be read");
	m.delete "ann"; m.turns();
	eq("nor is it done at a deletion", stores.accounts_gone["ann@home.test"] ~= nil, true);
	unreadable = nil; m = start(); m.turns();
	eq("the next start does it", rights "ann@home.test", "");
end
rooms(); m = start(); refuses = "club";
eq("a right that is not given up: not freed", m.free "ann", "club@rooms.test: not-allowed"); refuses = nil;

rooms(); cost = 0.011; m = start();
m.delete "ann"; m.turns(1);
m.free "ann"; living.ann = true;   -- given away while the rooms were still being looked through
for name, config in pairs(stores.config) do config["ann@home.test"] = "member"; if live[name] then live[name]._affiliations["ann@home.test"] = "member" end end
m.turns();
eq("freed and given away half way: the new one's rights stay", rights "ann@home.test", "club member, others member, own member, shut member");
living.ann, cost = nil, 0;
print(string.format("%d of %d", ran - failed, ran));
os.exit(failed == 0 and 0 or 1);
