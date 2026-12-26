-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- On the rooms' component: a deleted account's rights in the rooms go with it
-- (owner, admin, member, a ban, a reserved nickname), as on ejabberd. Prosody
-- keeps them under the address, and whoever was given the name later was the
-- owner of the old one's rooms and came into those for members.
--
-- A room that loses its last owner stays, with its history and without one.
-- What a component has of many rooms is in the database, and Prosody does one
-- thing at a time: 20 ms of looking, then others' turn. Which accounts are
-- still to be done is written down, and a start goes on with them. For one
-- deleted before there was this module it is done when its name is freed
-- (mod_tombstones_stored), at once. Never for a name that has an account.
local monotonic = require "prosody.util.time".monotonic;
local jid = require "prosody.util.jid";
local user_exists = require "prosody.core.usermanager".user_exists;

local muc = module:depends("muc");
local due = module:open_store("accounts_gone", "map");   -- of the component itself: bare JID -> when
local all_due = module:open_store("accounts_gone");
local names, configs = module:open_store("persistent"), module:open_store("config");   -- mod_muc's own
local BUDGET, PAUSE = 0.02, 0.05;

local waiting, running = {}, false;   -- bare JIDs, one after the other

local function look_through(bare)
	local rooms, n = {}, 0;
	-- the names first: rooms come and go while others have their turn
	for room in muc.live_rooms() do rooms[room.jid] = "live" end
	local kept, err = names:get();
	if not kept and err then return nil, err end
	-- one that is not in memory is brought there only if the account is named in it
	local function has(room_jid)
		if rooms[room_jid] == "live" then local room = muc.get_room_from_jid(room_jid); return room and room._affiliations[bare] end
		local config, why = configs:get(jid.node(room_jid));
		if not config and why then err = why end
		return config and (config[bare] or config._affiliations and config._affiliations[bare]);
	end
	for room_jid in pairs(kept or {}) do rooms[room_jid] = rooms[room_jid] or "stored" end
	for room_jid in pairs(rooms) do
		if has(room_jid) then
			-- mod_muc gives nothing, or a room without anybody's rights, when it cannot read one
			local room = muc.get_room_from_jid(room_jid);
			if not room or not room._affiliations[bare] then err = room_jid .. " cannot be read";
			else
				local ok, _, why = room:set_affiliation(true, bare, nil);
				if ok then n = n + 1 else err = room_jid .. ": " .. tostring(why) end
			end
		end
		coroutine.yield();   -- (nothing yet)
	end
	if err then return nil, err end
	return n;
end

local function turn()
	local stop = monotonic() + BUDGET;
	while waiting[1] do
		local job = waiting[1];
		job.look = job.look or coroutine.create(function (bare)
			local username, host = jid.split(bare);
			return prosody.hosts[host] and user_exists(username, host) and 0 or look_through(bare);
		end);
		local ok, n, err = coroutine.resume(job.look, job.bare);
		if coroutine.status(job.look) == "dead" then
			table.remove(waiting, 1);
			if ok and n then
				due:set(nil, job.bare, nil);
				if n > 0 then module:log("info", "%s is deleted: its rights in %d rooms are gone", job.bare, n) end
			else   -- the next start tries again
				module:log("error", "The rooms are not looked through for %s, a deleted account: %s", job.bare, tostring(ok and err or n));
			end
		end
		if monotonic() >= stop and waiting[1] then return PAUSE end
	end
	running = false;
end

local function look_for(bare)
	waiting[#waiting + 1] = { bare = bare };
	if running then return end
	running = true;
	module:add_timer(0, turn);
end

module:hook_global("user-deleted", function (event)
	local bare = jid.join(event.username, event.host);
	local ok, err = due:set(nil, bare, os.time());
	if ok == nil and err then module:log("error", "Not written down, a deleted account whose rights in rooms are to go: %s", tostring(err)) end
	look_for(bare);
end);

module:hook_global("deleted-name-free", function (event)
	local look, bare = coroutine.wrap(look_through), jid.join(event.username, event.host);
	local n, err;
	repeat n, err = look(bare) until n or err;
	if err then event.failed = tostring(err); return end
	due:set(nil, bare, nil);
	-- what a deletion had begun is done: it would go on with whoever has the name next
	for at = #waiting, 1, -1 do if waiting[at].bare == bare then table.remove(waiting, at) end end
	if n > 0 then event.done[#event.done + 1] = ("its rights in %d rooms of %s are gone"):format(n, module.host) end
end);

local left, err = all_due:get();
if err then module:log("error", "Which deleted accounts are left to do cannot be read: %s", tostring(err)) end
for bare in pairs(left or {}) do look_for(bare) end
module:log("info", "ready: a deleted account's rights in rooms go with it");
