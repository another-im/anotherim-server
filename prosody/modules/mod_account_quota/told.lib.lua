-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- Telling an account's person when its archive takes 80 and 95 per cent of
-- what it may keep, once each time it rises to a mark: by an ordinary
-- message from the server's own address, which waits for whoever is offline.
--
-- The mark reached last is in this host's storage (the store
-- account_quota_told, { mark = 80 }), so a restart does not say it again,
-- and goes with the account. It is given up when the use is five points
-- below it, not before: an archive that moves around a mark, or is trimmed
-- to its limit every hour, is told of once.
local st = require "prosody.util.stanza";
local new_id = require "prosody.util.id".medium;
local human = module:require "human";

local host = module.host;
local unlimited = math.huge;
local store = module:open_store("account_quota_told");

-- the mark after OLD
local function mark(old, use, limit)
	if limit == unlimited then return 0 end
	local p = use * 100;
	if p >= limit * 95 or old == 95 and p >= limit * 90 then return 95 end
	if p >= limit * 80 or old > 0 and p >= limit * 75 then return 80 end
	return 0;
end

local function text(use, limit)
	local first;
	if use > limit then
		first = ("Your space for message history on %s is full (%s). Your"):format(host, human(limit));
	else
		first = ("%d %% of your space for message history on %s is used (%s of %s). When it is full, your"):format(
			use * 100 // limit, host, human(use), human(limit));
	end
	return first .. " oldest messages are deleted from your history on the server; new ones still arrive.";
end

local told = {};

-- those who were told and whose mark still stands
function told.users()
	local users = {};
	for user in store:users() do users[#users + 1] = user end
	return users;
end

-- USER's archive has USE bytes of LIMIT
function told.tell(user, use, limit)
	local stored, err = store:get(user);
	if not stored and err then
		module:log("warn", "%s@%s is not told how much of its quota is used: %s", user, host, err);
		return;
	end
	local old = stored and stored.mark or 0;
	local new = mark(old, use, limit);
	if new == old then return end
	local ok;
	-- (written first: a crash in between tells nobody, never twice)
	ok, err = store:set(user, new > 0 and { mark = new } or nil);
	if not ok then
		module:log("warn", "%s@%s is not told how much of its quota is used: %s", user, host, err);
	elseif new > old then
		module:send(st.message({ from = host, to = user .. "@" .. host, type = "chat", id = new_id(), ["xml:lang"] = "en" })
			:text_tag("body", text(use, limit)));
	end
end

return told;
