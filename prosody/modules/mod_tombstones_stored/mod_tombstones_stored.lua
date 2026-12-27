-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- Beside mod_tombstones of Prosody 13.0, in whose place it looks at the
-- stored tombstones, with a memory of its own that forgets in time.
-- * 13.0's module remembers "no tombstone" from an account's own registration
--   and does not forget it when the account is deleted, so until a restart the
--   name could be registered again. Fixed in Prosody's trunk.
-- * 13.0's asks at a registration in a client alone; `prosodyctl adduser` took
--   a deleted name without a word. Every way of making an account goes by the
--   authentication module's create_user, and is refused there, until the name
--   is freed: prosodyctl shell tombstones list <domain>, free <name>@<domain>.
-- * Who asks to see a deleted account was kept in the memory of its contact list,
--   and asked the name's next owner. He is told no, as a probe already was.
-- * A name given away before there was this module has both, a tombstone and an
--   account: the account counts, and nothing of its is touched.
local tombstones = module:depends("tombstones");
local jid = require "prosody.util.jid";
local st = require "prosody.util.stanza";
local user_exists = require "prosody.core.usermanager".user_exists;
local datetime = require "prosody.util.datetime".datetime;

local host = module.host;
local graveyard, all = module:open_store("tombstones", "map"), module:open_store("tombstones");
local known = require "prosody.util.cache".new(1024);   -- username -> since when, or false
local expiry = module:get_option_period("user_tombstone_expiry", nil);
local parts = module:get_option_string("tombstones_parts", nil);   -- what has things of the old account by its address, and is to be asked first

-- since when, false for none, and whether that is over; nil and why when it cannot be told
local function buried(username)
	local since = known:get(username);
	if since == nil then
		local err;
		since, err = graveyard:get(nil, username);
		if not since and err then return nil, err end
		since = since or false;
		known:set(username, since);
	end
	if since and expiry and since + expiry < os.time() then return false, nil, true end
	return since;
end

-- The name is free; what the old account left goes before. An account from
-- before 2026.12-3 left more: `deleted-name-free` is mod_muc_account_gone's and
-- the upload service's, and one that cannot says so. Returns what they did.
local function free(username)
	local event = { username = username, host = host, done = {} };
	prosody.events.fire_event("deleted-name-free", event);
	if event.failed then return nil, "Not freed, what the old account left cannot be taken away now: " .. event.failed end
	local ok, why = graveyard:set(nil, username, nil);
	known:set(username, nil);
	if not ok and why then return nil, tostring(why) end
	local rosters = prosody.hosts[host].roster_cache;   -- core.rostermanager's
	if rosters then rosters:set(username .. "@" .. host, nil) end
	module:log("info", "%s@%s, a deleted account's name, is free", username, host);
	return event.done;
end

-- (mod_tombstones calls it by its name, which is the module's own, on every use)
function tombstones.has_tombstone(username)
	local since, err = buried(username);
	if since and user_exists(username, host) then return false end
	return since, err;
end

module:hook_global("user-deleted", function (event)
	if event.host == host then known:set(event.username, nil) end
end, -1);   -- mod_tombstones has written it

local function asks_to_see(event)
	local presence = event.stanza;
	if presence.attr.type ~= "subscribe" then return end
	local username = jid.node(presence.attr.to);
	if not username or not tombstones.has_tombstone(username) then return end
	module:send(st.presence({ type = "unsubscribed", from = jid.bare(presence.attr.to), to = jid.bare(presence.attr.from) }));
	return true;
end
module:hook("presence/bare", asks_to_see, 1);   -- before mod_presence
module:hook("presence/full", asks_to_see, 1);

-- In a client, by an invitation too
module:hook("user-registering", function (event)
	local tombstone, err = tombstones.has_tombstone(event.username);
	if not (tombstone or err) then return end
	event.allowed = false;
	event.error_type, event.error_condition = "cancel", "conflict";
	event.reason = err and "Try again later" or "This username was used before and cannot be registered again";
	return true;
end, 10);

-- By the operator, and by whatever else makes one
local guarded = {};   -- provider -> its own create_user
module:handle_items("auth-provider", function (event)
	local provider = event.item;
	local create = provider.create_user;
	if not create or guarded[provider] then return end
	guarded[provider] = create;
	function provider.create_user(username, password)
		local since, err, over = buried(username);
		if over and not user_exists(username, host) then   -- (whoever has the name already keeps what is theirs)
			local ok, why = free(username);
			if not ok then return nil, why end
		elseif since then
			return nil, ("%s@%s was a deleted account's name. To give it away: prosodyctl shell tombstones free %s@%s"):format(username, host, username, host);
		elseif err then
			return nil, "whether the name was a deleted account's cannot be told now: " .. tostring(err);
		end
		return create(username, password);
	end
end, function (event) guarded[event.item] = nil end, true);
function module.unload()
	for provider, create in pairs(guarded) do provider.create_user = create end
end

local function command(name, desc, arg, handler, word)
	module:add_item("shell-command", { section = "tombstones"; section_desc = "Names of deleted accounts";
		name = name; desc = desc; args = { { name = arg; type = "string" }, word and { name = word; type = "string" } or nil }; host_selector = arg; handler = handler });
end
command("list", "The names of deleted accounts, and since when", "host", function (self)
	local names, stored, err = {}, all:get();
	if not stored and err then return nil, tostring(err) end
	for name in pairs(stored or {}) do names[#names + 1] = name end
	table.sort(names);
	for _, name in ipairs(names) do
		self.session.print(name .. "@" .. host, datetime(stored[name]), user_exists(name, host) and "has an account all the same" or "");
	end
	return true, ("%d names"):format(#names);
end);
command("free", "Let the name of a deleted account be registered again", "jid", function (self, address, word)   -- luacheck: ignore 212/self
	local username = jid.node(address);
	local since, err, over = nil, "that is no name", nil;
	if username then since, err, over = buried(username) end
	if not since and not over then return nil, err and tostring(err) or "No deleted account had the name " .. address end
	if user_exists(username, host) then return nil, ("%s has an account: nothing was done"):format(address) end
	if parts and word ~= "parts-done" then
		return nil, ("Not freed: %s may keep what was the old one's. On the host, with the deployment's domain: scripts/free-name.sh <domain> %s"):format(parts, address);
	end
	local done, why = free(username);
	if not done then return nil, why end
	return true, ("%s can be registered again%s"):format(address, done[1] and ". Of the old account: " .. table.concat(done, "; ") or "");
end, "word");


module:log("info", "ready: a deleted name is refused at once");
