-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- A message somebody signed out is waiting for is kept once: in his archive,
-- as ejabberd has it with mod_offline's use_mam_for_storage. Prosody's
-- mod_offline keeps a copy beside mod_mam's, and a client that reads the
-- archive before its first presence never makes it go (mod_mam's hook on
-- message/offline/broadcast ends the event before mod_offline deletes).
--
-- * What the archive has is not copied. Only the first one that waits is
--   noted, once (the store offline_since). Push has seen it by then.
-- * Whoever signs in without having asked the archive gets what waits out of
--   the archive, from that one on, each once and dated, as mod_offline would
--   send it. Who has asked it has it already. Either way it waits no more: of
--   two devices the first to sign in decides, as on ejabberd.
-- * What the archive does not have mod_offline keeps and sends as before, also
--   to a client that has asked the archive, if there are words in it that no
--   archive has: a room's line in a wrapper too, unless the room keeps one.
--   So is a copy whose message the archive has lost. What else is there for
--   that client goes. 500 at once, the next a little later. Typing alone is not
--   kept.
-- * Once, after an update: the copies there are go, page by page, each only if
--   the archive has it, and which they were is noted (offline_copies): they and
--   no others are sent to a client that does not ask the archive. Until that is
--   through a client that asked the archive changes nothing, as before.
module:depends("mam");
module:depends("offline");

local cache = require "prosody.util.cache";
local datetime = require "prosody.util.datetime".datetime;
local jid_bare = require "prosody.util.jid".bare;
local st = require "prosody.util.stanza";
local array = require "prosody.util.array";
local now = require "prosody.util.time".now;

local host = module.host;
local PAGE, AT_ONCE = 100, 500;
local offline = module:open_store("offline", "archive");
local archive = module:open_store(module:get_option_string("archive_store", "archive"), "archive");
local since = module:open_store("offline_since");             -- user -> { id, when, sent }: the first archived one that waits, or the last one sent
local copies_of = module:open_store("offline_copies", "keyval+"); -- user -> page -> the archive's ids of the copies there were
local cleaned_store = module:open_store("offline_archived");  -- [true]: the copies from before are gone
local waits = cache.new(10000);                               -- user -> true: noted already

local can_page = archive.caps and archive.caps.ids and offline.caps and offline.caps.ids and offline.caps.full_id_range;
local cleaned = not can_page or (cleaned_store:get("done") or {}).done or false;

local function archive_id(stanza, user)
	local id = stanza:get_child_with_attr("stanza-id", "urn:xmpp:sid:0", "by", user .. "@" .. host);
	return id and id.attr.id;
end

local function says(stanza)
	if stanza:get_child("body") or stanza:get_child("encryption", "urn:xmpp:eme:0") then return true end
	for _, tag in ipairs(stanza.tags) do if tag.name == "encrypted" then return true end end
	return false;
end

-- A room's line in a wrapper: MUC/Sub's, or a mention's (XEP-0452)
local function wrapped(stanza)
	local item = stanza:find("{http://jabber.org/protocol/pubsub#event}event/items/item");
	local holder = item or stanza:find("{urn:xmpp:mmn:0}mentions/{urn:xmpp:forward:0}forwarded");
	if not holder then return nil end
	for _, tag in ipairs(holder.tags) do   -- mod_muc_mention_notifications' names no namespace of its own
		local ns = tag.attr.xmlns;
		if tag.name == "message" and (ns == nil or ns == "jabber:client" or ns == holder.attr.xmlns) then return tag end
	end
end

local function has_words(stanza)
	if says(stanza) then return true end
	local line = wrapped(stanza);
	if not line then return false end
	local room = jid_bare(line.attr.from);
	for id in line:childtags("stanza-id", "urn:xmpp:sid:0") do
		if id.attr.by == room then return false end   -- the room's archive has it
	end
	for _, tag in ipairs(line.tags) do if tag.name == "body" or tag.name == "encrypted" then return true end end
	return false;
end

-- Only typing (XEP-0085), with what may stand beside it: XEP-0160 keeps no such
local function is_typing(stanza)
	local typing = false;
	for _, tag in ipairs(stanza.tags) do
		if tag.attr.xmlns == "http://jabber.org/protocol/chatstates" then typing = true;
		elseif tag.name ~= "thread" and tag.attr.xmlns ~= "urn:xmpp:hints" then return false end
	end
	return typing;
end

local function note(user, id, when)
	if waits:get(user) then return true end
	local first, err = since:get(user);
	if err then return nil end
	if not first then
		if not when then when = select(2, archive:get(user, id)) or os.time() end
		if not since:set(user, { id = id, when = math.floor(when) }) then return nil end
	end
	waits:set(user, true);
	return true;
end

-- These ones wait, and none beside them
local function note_these(user, ids, when)   -- named so that they sort by time
	return copies_of:set_key(user, ("%012d %017.6f"):format(when, now()), ids);
end

local returned;   -- the id of a line that a dead connection gave back, noted already

-- After push (mod_cloud_notify, at 1), before mod_offline (-1)
module:hook("message/offline/handle", function (event)
	local stanza, user = event.stanza, event.username;
	if not user then return end
	local id = archive_id(stanza, user);
	if id and id == returned then return true end
	if id then return note(user, id) end   -- not written: a copy, then
	if is_typing(stanza) then return true end
end, 0);

-- What a dead connection has not acknowledged, with no other device there:
-- mod_smacks (0) leaves it to the archive where that session had asked it, but
-- the next one may not ask. Conversations does not while an account has never
-- received anything, and the first message was never seen. Noted by itself: it
-- may be an old one, and what came after it was had.
module:hook("delivery/failure", function (event)
	local session, stanza = event.session, event.stanza;
	local user = session.username;
	returned = nil;
	local id = user and stanza.name == "message" and stanza.attr.type ~= "error" and archive_id(stanza, user);
	if not id then return end
	for _, other in pairs(prosody.hosts[host].sessions[user] and prosody.hosts[host].sessions[user].sessions or {}) do
		if other ~= session and other.presence then return end
	end
	if note_these(user, { id }, os.time()) then returned = id end
end, 1);

local function delayed(stanza, when)
	return stanza:tag("delay", { xmlns = "urn:xmpp:delay", from = host, stamp = datetime(when) }):up();
end

local function send_from_archive(origin, id, stanza, when, sent)
	stanza:tag("stanza-id", { xmlns = "urn:xmpp:sid:0", by = origin.username .. "@" .. host, id = id }):up();
	origin.send(delayed(stanza, when));
	sent[id] = true;
end

-- The messages whose copies went: whether all pages are through. One that is, is forgotten.
local function send_copied(origin, user, sent)
	local pages, err = copies_of:get(user);
	if not pages then return not err end
	local names = {};
	for name in pairs(pages) do names[#names + 1] = name end
	table.sort(names);
	for _, name in ipairs(names) do
		local rows = archive:find(user, { ids = array(pages[name]) });
		if not rows then return false end
		for id, stanza, when in rows do
			if not sent[id] then send_from_archive(origin, id, stanza, when, sent) end
		end
		copies_of:set_key(user, name, nil);
	end
	return true;
end

-- What came since the first one that waits: whether it is through. If not, how far it came is noted.
local function send_archived(origin, user, first, sent)
	local own = user .. "@" .. host;
	local row, err = archive:get(user, first.id);
	if not row and err ~= "item-not-found" then return false end
	local begun = not row;   -- the first is gone: from its second on
	local query, reached = { start = first.when, limit = PAGE }, nil;
	repeat
		local rows, count, last = archive:find(user, query), 0, nil;
		if not rows then
			if reached then since:set(user, reached) end
			return false;
		end
		for id, stanza, when in rows do
			count, last = count + 1, id;
			local is_first = id == first.id;
			begun = begun or is_first;
			if begun and not (is_first and first.sent) and not sent[id]
				and jid_bare(stanza.attr.to) == own and jid_bare(stanza.attr.from) ~= own then
				send_from_archive(origin, id, stanza, when, sent);
			end
			if begun then reached = { id = id, when = math.floor(when), sent = true } end
		end
		query = { after = last, limit = PAGE };
	until count < PAGE;
	return true;
end

local function delete_rows(user, keys)
	if #keys == 0 or tonumber((offline:delete(user, { ids = keys }))) == #keys then return true end
	for _, key in ipairs(keys) do   -- not every storage deletes by many ids
		local ok, err = offline:delete(user, { key = key });
		if not ok then return nil, err end
	end
	return true;
end

-- Which of IDS the archive has; nil when it cannot be read
local function in_archive(user, ids)
	local found = {};
	if #ids > 0 then
		local there, err = archive:find(user, { ids = ids });
		if not there then return nil, err end
		for id in there do found[id] = true end
	end
	return found;
end

-- For a client that asked the archive: what the archive does not have. Whether there may be more.
local function send_the_rest(origin, user)
	local rows = offline:find(user, { limit = AT_ONCE });
	if not rows then return end
	local all, ids, keys = {}, array(), array();
	for key, stanza, when in rows do
		local id = archive_id(stanza, user);
		all[#all + 1] = { id = id, stanza = stanza, when = when };
		keys:push(key);
		if id then ids:push(id) end
	end
	local found = in_archive(user, ids);
	if not found then return end
	for _, row in ipairs(all) do
		if not (row.id and found[row.id]) and has_words(row.stanza) then origin.send(delayed(row.stanza, row.when)) end
	end
	return delete_rows(user, keys) and #all == AT_ONCE;
end

-- One page of USER's copies: which the archive has. The last row that stays, or nil when that was the last page.
local function clean_page(user, after)
	local rows, err = offline:find(user, { after = after, limit = PAGE });
	if not rows then return nil, err or "not read" end
	local ids, copies, gone, count, last, first_when = array(), {}, array(), 0, after, nil;
	for key, stanza, when in rows do
		count = count + 1;
		first_when = first_when or math.floor(when);
		local id = archive_id(stanza, user);
		if id then ids:push(id); copies[#copies + 1] = { key = key, id = id };
		elseif is_typing(stanza) then gone:push(key);
		else copies[#copies + 1] = { key = key } end
	end
	local found;
	found, err = in_archive(user, ids);
	if not found then return nil, err or "not read" end
	local waited = {};
	for _, copy in ipairs(copies) do
		if copy.id and found[copy.id] then
			gone:push(copy.key);
			waited[#waited + 1] = copy.id;
		else
			last = copy.key;
		end
	end
	if #waited > 0 then   -- first, so that nothing is lost between the two
		local ok;
		ok, err = note_these(user, waited, first_when);
		if not ok then return nil, err or "not written" end
	end
	local ok;
	ok, err = delete_rows(user, gone);
	if not ok then return nil, err or "not deleted" end
	return count == PAGE and (last or true), nil, #gone;
end

local function clean(user)
	local after, err = nil, nil;
	repeat
		after, err = clean_page(user, after ~= true and after or nil);
	until not after;
	if err then module:log("warn", "The offline copies of %s are not cleaned up yet: %s", user, tostring(err)) end
end

-- Before mod_mam's (0) and mod_offline's (-1)
module:hook("message/offline/broadcast", function (event)
	local origin = event.origin;
	local user, asked = origin.username, origin.mam_requested;
	if not cleaned and not asked then clean(user) end   -- what it does not get to mod_offline sends, as before
	local first, err = since:get(user);
	local through, sent = not err, {};
	if not asked then
		through = through and send_copied(origin, user, sent) and (not first or send_archived(origin, user, first, sent));
	else
		copies_of:set(user, nil);
	end
	if not through then
		module:log("warn", "What waits for %s in the archive could not be sent whole: the rest waits for the next sign-in", user);
	elseif first and since:set(user, nil) then
		waits:set(user, nil);
	end
	if asked then
		if not cleaned then return end   -- waits for the clean-up
		if send_the_rest(origin, user) then
			module:add_timer(0.1, function ()   -- a connection that is over leaves them to the next
				return not origin.destroyed and send_the_rest(origin, user) and 0.1 or nil;
			end);
		end
		return true;
	end
	if next(sent) then   -- a copy after all, as it could not be noted
		local rows, twice = offline:find(user), array();
		for key, stanza in rows or function () end do
			local id = archive_id(stanza, user);
			if id and sent[id] then twice:push(key) end
		end
		delete_rows(user, twice);
	end
	-- the others are mod_offline's
end, 1);

module:hook_global("user-deleted", function (event)
	if event.host == host then waits:set(event.username, nil) end
end);

---------------------------------------------------------------------------
-- The copies from before
---------------------------------------------------------------------------
if not cleaned then
	local users, at, after, all, failed = nil, 1, nil, 0, false;
	module:add_timer(20, function ()
		if not users then
			users = array();
			for user in offline:users() do users:push(user) end
		end
		local user = users[at];
		if user then
			local err, n;
			after, err, n = clean_page(user, after ~= true and after or nil);
			all = all + (n or 0);
			if err then
				failed = true;
				module:log("warn", "The offline copies of %s are left for the next start: %s", user, tostring(err));
			end
			if not after then at = at + 1 end
			return 0.1;
		end
		if failed then return end
		cleaned = true;
		cleaned_store:set("done", { done = true });
		module:log("info", "%d messages were kept twice, in %d accounts: the copies beside the archive are gone", all, #users);
	end);
end
module:log("info", "ready: what waits for somebody is kept in the archive alone");
