-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_account_quota on an upload service (a Component of Prosody's
-- http_file_share, with account_quota in its modules_enabled): what each
-- uploader has stored there, and a slot past the account's limit refused.
--
-- Counted is what is on the disk: the files of the account's entries in
-- http_file_share's own store, so files from before this module count and a
-- deleted one no longer does. An entry with no file is a slot not used: it
-- counts at the size asked for as long as its token is good (ten minutes),
-- and while its file is being received, however long that takes.
--
-- What an account had when it was last looked at is remembered with the
-- slots given since, never less than the truth. When that says a file does
-- not fit, what is younger than that look is looked at again (at most every
-- ten seconds): slots that were never used, files that came. The rest is a
-- sum that is kept: all files again only hourly, or before a refusal if the
-- last time took less than a thousandth of the time since, so that no
-- account keeps Prosody from its other work. Prosody does one thing at a
-- time, so two slots asked at once are given one after the other.
--
-- Where other programs keep files of the accounts too (Nextcloud), what they
-- have counts with it, and they are told what is here: board.lib.lua.
--
-- Who uploaded a file deletes it, from any of their clients, by an IQ with
-- its URL, as proposed for XEP-0363 in https://github.com/xsf/xeps/pull/1584
-- (open: the text may still change), if upload_delete is true (off unless set).
local DELETE = "urn:xmpp:http:upload:delete:0";
local dm = require "prosody.core.storagemanager".olddm;
local jid = require "prosody.util.jid";
local st = require "prosody.util.stanza";
local urldecode = require "prosody.util.http".urldecode;
local lfs = require "lfs";
local user_exists = require "prosody.core.usermanager".user_exists;
local async = require "prosody.util.async";
local ENOENT = require "prosody.util.pposix".ENOENT;
local human = module:require "human";

local SLOT = 600;       -- seconds a token is good for (http_file_share's constant)
local DEAD = SLOT + 60; -- ... and when it surely is no longer
local RECEIVING = 900;  -- seconds without a byte until an upload is given up for: more than Prosody lets a connection be silent (read_timeout, 840)
local OPEN = 200;       -- slots an account may have open: each look goes through them all, and Prosody does nothing else meanwhile
local DAY = 86400;
local FRESH, PAUSE = 3600, module:get_option_integer("upload_quota_pause", 10, 0);

local parent = module:get_option_string("parent_host", (module.host:gsub("^[^.]+%.", "")));
accounts_of = parent;   -- for the module on that host, which shows and changes the limits
local size_limit = module:get_option_integer("http_file_share_size_limit", 10 * 1024 * 1024, 0);
local store = module:open_store("uploads", "archive");
local known = require "prosody.util.cache".new(10000);   -- [jid]: what look() returns
board = module:require "board"(module:get_option_string("quota_board", "/board"), module:get_option_integer("quota_board_most"))
	or false;   -- no other program (nil would be no name of the module's, and Prosody warns of each look at one)
local tell, tell_now;
local function accounts()
	return prosody.hosts[parent] and prosody.hosts[parent].modules.account_quota;
end
local clock = require "prosody.util.time".monotonic;

local function path(slot)
	return dm.getpath(slot, module.host, "http_file_share", "bin");
end

local function pause(n)   -- others' turn, in a long look at many files
	if n % 500 ~= 0 or not async.ready() then return end
	local wait, done = async.waiter();
	module:add_timer(0.01, done);
	wait();
end

-- a file, "directory", or nil for nothing there; false when that cannot be told
local function there(name)
	local a, _, errno = lfs.attributes(name);
	if a then return a.mode == "file" and a or a.mode end
	if errno == ENOENT then return nil end
	return false;
end

-- What bars a token: a directory where http_file_share would write to, with
-- something in it, since an upload of the same token that was open before and
-- breaks off removes what has that name, an empty directory too; one that
-- ends moves it to where the file would be.
local function bar(slot)
	local name = path(slot) .. "~";
	if there(name) ~= "directory" then
		local ok, why = lfs.mkdir(name);
		if not ok then return nil, why end
	end
	lfs.mkdir(name .. "/x");
	return there(name .. "/x") == "directory" or nil, "it cannot be barred";
end

-- entries, and what bars their tokens, after the tokens' end. Not one that a
-- file came to all the same: nobody would count or could delete that
local function drop(slots)
	local over = {};
	for _, slot in ipairs(slots) do
		local living;
		for _, name in ipairs { path(slot), path(slot) .. "~" } do
			local what = there(name);
			if what == "directory" then
				lfs.rmdir(name .. "/x"); lfs.rmdir(name);
			elseif what ~= nil then living = true end
		end
		if not living then over[#over + 1] = slot end
	end
	for i = 1, #over, 500 do   -- (a statement takes only so many)
		local done, why = store:delete(nil, { ids = { table.unpack(over, i, math.min(i + 499, #over)) } });
		if not done then return nil, tostring(why) end
	end
	return true;
end

-- each stored file of UPLOADER: F(slot, bytes, when); returns the bytes of
-- the slots that can still become one and their number, or nil and why.
-- SINCE: of entries from then on alone; each such slot: OPENED(slot, bytes, when).
-- Entries of today that never will are dropped: a slot not used, which
-- http_file_share keeps for good. Not older ones, and none while the
-- directory is not there: a disk that is away takes nobody's files.
-- (A deleted file's go whenever they are met.)
local function each(uploader, f, polite, since, opened)
	local iter, err = store:find(nil, { with = uploader; start = since });
	if not iter then return nil, err or "the store does not answer" end
	local bytes, open, now, n, dead = 0, 0, os.time(), 0, {};
	for slot, request, when in iter do
		local name = path(slot);
		local file, part = there(name), nil;
		if type(file) == "table" then
			f(slot, file.size, when);
		else
			part = there(name .. "~");
			local barred = file == "directory" or part == "directory";
			if barred and now - when <= DEAD then
				part = nil;   -- deleted: neither a file nor a slot
			elseif not barred and (now - when <= SLOT or type(part) == "table" and now - part.modification <= RECEIVING) then
				local asked = tonumber(request.attr.size) or 0;
				bytes, open = bytes + asked, open + 1;
				if opened then opened(slot, asked, when) end
			elseif now - when > DEAD and (barred or file == nil and part == nil and now - when < DAY) then
				dead[#dead + 1] = slot;
			end
		end
		n = n + 1;
		if polite then pause(n) end
	end
	if dead[1] and lfs.attributes((path(dead[1]):gsub("[^/]*$", "")), "mode") == "directory" then
		local ok, why = drop(dead);
		if not ok then module:log("warn", "Slots of %s that were never used stay: %s", uploader, why) end
	end
	return bytes, open;
end

-- what is stored of UPLOADER's (an address): bytes, files
function used(uploader)
	local bytes, files = 0, 0;
	local ok, err = each(uploader, function (_, size) bytes, files = bytes + size, files + 1 end, true);
	if not ok then return nil, err end
	return bytes, files;
end

-- { { days, files, bytes }, ... }: what is older than so many days
function ages(uploader)
	local all, now = { { 0, 0, 0 }, { 30, 0, 0 }, { 90, 0, 0 }, { 365, 0, 0 } }, os.time();
	local ok, err = each(uploader, function (_, size, when)
		for _, age in ipairs(all) do
			if age[1] == 0 or when < now - age[1] * DAY then age[2], age[3] = age[2] + 1, age[3] + size end
		end
	end, true);
	if not ok then return nil, err end
	return all;
end

-- an uploader's files go: what they took is free at once. Returns those of
-- SLOTS ({ slot, when }) whose file is deleted.
--
-- http_file_share takes a token as often as it comes until its time is over,
-- if the file is not there: the same upload again, of a file nobody would
-- count or could delete. So until then a directory stands where it would
-- write to (bar), and the entry stays; both go when the token is dead, by the
-- timer or, after a restart, when the account is next looked at.
local function remove(uploader, slots)
	local gone, over, have = {}, {}, known:get(uploader);
	for _, file in ipairs(slots) do
		local slot, left = file[1], file[2] + DEAD - os.time();
		local size, ok, why = lfs.attributes(path(slot), "size") or 0, true, nil;
		if left > 0 then ok, why = bar(slot) end
		if ok then ok, why = os.remove(path(slot)) end
		if not ok then module:log("error", "Cannot delete the upload %s: %s", slot, why);
		else
			gone[#gone + 1] = slot;
			if left > 0 then module:add_timer(left, function () drop({ slot }) end) else over[#over + 1] = slot end
			if have then
				have.bytes = have.bytes - size;
				-- (one that was under way at the last look is not in the sum)
				if have.long[slot] then have.long[slot] = nil;
				elseif file[2] < have.since then have.base = have.base - size end
			end
		end
	end
	local ok, why = drop(over);
	if not ok then module:log("error", "Files are deleted, their entries are not: %s", why) end
	if have then if board and board.others(uploader) and accounts() then tell_now(uploader, have) end else tell(uploader) end
	return gone;
end

-- A deleted account's files stay, for they are in other people's chats. While
-- its name is shut they are under it, and the operator can delete them. Before
-- somebody else may have the name they lose their owner: whoever is given it
-- does not have them in their quota, nor may they delete them. They count for
-- nobody and are listed under NOBODY, an address no account can have. An
-- upload still under way too.
NOBODY = "null";
local SQL = [[UPDATE "prosodyarchive" SET "with"=? WHERE "host"=? AND "user"='' AND "store"='uploads' AND "with"=?]];
local function disown(uploader)
	local files, slots = 0, {};
	local iter, err = store:find(nil, { with = uploader });
	if not iter then return nil, tostring(err or "the store does not answer") end
	for slot in iter do
		slots[#slots + 1] = slot;
		if type(there(path(slot))) == "table" then files = files + 1 end
	end
	known:set(uploader, nil);
	known:set(NOBODY, nil);
	if not slots[1] then return 0 end
	-- all in one, where the storage is SQL: one by one each would wait for the disk
	for _, engine in pairs(module:shared("/*/sql/connections")) do
		local ok, why = engine:transaction(function () return engine:update(SQL, NOBODY, module.host, uploader) end);
		if not ok then return nil, tostring(why) end
		return files;
	end
	for _, slot in ipairs(slots) do
		local ok, why = store:set(nil, slot, nil, nil, NOBODY);
		if not ok then return nil, tostring(why) end
	end
	return files;
end
module:hook_global("user-deleted", function (event)
	if event.host ~= parent then return end
	known:set(event.username .. "@" .. event.host, nil);
	local shut = prosody.hosts[parent] and prosody.hosts[parent].modules.tombstones;
	if shut and shut.has_tombstone(event.username) then return end   -- else anybody may have the name now
	local n, err = disown(event.username .. "@" .. event.host);
	if not n then module:log("error", "The files of %s@%s, a deleted account, still have it as their owner: %s", event.username, event.host, err);
	elseif n > 0 then module:log("info", "%d files of %s@%s, a deleted account, stay without an owner", n, event.username, event.host) end
end, -5);   -- the tombstone is written
-- when its name is freed (mod_tombstones_stored)
module:hook_global("deleted-name-free", function (event)
	if event.host ~= parent then return end
	local n, err = disown(event.username .. "@" .. event.host);
	if not n then event.failed = err;
	elseif n > 0 then event.done[#event.done + 1] = ("the %d files it sent stay, and count for nobody"):format(n) end
end);

-- files, bytes older than DAYS; with DELETE they are gone, entries and all
function older(uploader, days, delete)
	local due, sizes, before = {}, {}, os.time() - days * DAY;
	local ok, err = each(uploader, function (slot, size, when)
		if when < before then due[#due + 1] = { slot, when }; sizes[slot] = size; end
	end, true);
	if not ok then return nil, err end
	local slots, bytes = {}, 0;
	for i, file in ipairs(due) do slots[i] = file[1] end
	if delete then slots = remove(uploader, due) end
	for _, slot in ipairs(slots) do bytes = bytes + sizes[slot] end
	return #slots, bytes;
end

-- { { address, files, bytes }, ... }: what others than this host's accounts
-- stored (the gateways), summed by their domain
function others()
	local uploaders, err;
	if store.summary then
		local summary;
		summary, err = store:summary(nil);
		uploaders = summary and summary.counts;
	else
		uploaders = {};
		local iter;
		iter, err = store:find(nil);
		for _, _, _, with in iter or function () end do uploaders[with] = true end
		uploaders = iter and uploaders;
	end
	if not uploaders then return nil, err end
	local sums, list = {}, {};
	for uploader in pairs(uploaders) do
		local host = jid.host(uploader);
		if host and host ~= parent then
			local bytes, files = used(uploader);
			if not bytes then return nil, files end
			local sum = sums[host];
			if not sum then
				sum = { host, 0, 0 };
				sums[host], list[#list + 1] = sum, sum;
			end
			sum[2], sum[3] = sum[2] + files, sum[3] + bytes;
		end
	end
	table.sort(list, function (a, b) return a[1] < b[1] end);
	return list;
end

-- what UPLOADER has: bytes (at least), open (slots); base: of the files of
-- before `since`, but for the uploads from before then still under way
-- (long); full: when all was looked at, and what that took; at: the last look.
-- HAVE: from that on, else all.
local function look(uploader, have)
	local before, now = clock(), os.time();
	local since, base, recent, open, long = now - DEAD, have and have.base or 0, 0, 0, {};
	for slot, asked in pairs(have and have.long or {}) do
		local file, part = there(path(slot)), there(path(slot) .. "~");
		if type(file) == "table" then base = base + file.size;
		elseif type(part) == "table" and now - part.modification <= RECEIVING then
			long[slot], recent, open = asked, recent + asked, open + 1;
		end
	end
	local more, slots = each(uploader, function (_, size, when)
		if when < since then base = base + size else recent = recent + size end
	end, false, have and have.since, function (slot, asked, when)
		if when < since then long[slot] = asked end
	end);
	if not more then
		module:log("warn", "What %s has stored cannot be read: %s", uploader, slots);
		return nil;
	end
	return { bytes = base + recent + more, open = open + slots, base = base, since = since, long = long, at = now,
		full = have and have.full or now, took = have and have.took or clock() - before };
end

-- the other programs are told what UPLOADER has here, by the files; not all of
-- them when that took more than a thousandth of the time since the last time
function tell(uploader)
	if not (board and board.others(uploader) and accounts()) then return end
	local user = jid.node(uploader);
	if user and not user_exists(user, parent) then   -- nothing may be stored for one that is gone
		if accounts().answers(user) then board.publish(uploader, 0, 0) end
		return;
	end
	local have = known:get(uploader);
	if have and os.time() - have.full < 1000 * have.took then have = look(uploader, have); else have = look(uploader) end
	if not have then return end
	known:set(uploader, have);
	tell_now(uploader, have);
end
function tell_now(uploader, have)
	board.publish(uploader, have.bytes, accounts().own_files(jid.node(uploader)));
end
told = tell;   -- for the module on the accounts' host

if board then
	-- Whom another program has anew is seen within a minute, and that a slot has
	-- run out; every hour, and at the start, all are told again: a lost or a wrong number does not last, nor
	-- does that of an account that is gone. One after the other, with room between
	-- them for Prosody's other work.
	local queue, last, busy = {}, -math.huge, false;
	local deleted = {};   -- addresses, until the name is an account's again: Prosody does not say when one is made
	local function work()
		local address = table.remove(queue);
		if address then
			local ok, err = pcall(tell, address);
			if not ok then module:log("error", "What %s has here is not told to the other programs: %s", address, err) end
			return 0.005;
		end
		busy = false;
	end
	function look_round()   -- (its name for the tests)
		if busy then return 60 end
		local now = os.time();
		local all = now - last >= FRESH;
		queue = board.people(parent, all);
		for address in pairs(deleted) do
			if user_exists(jid.node(address), parent) then deleted[address] = nil; queue[#queue + 1] = address end
		end
		if not all then
			for uploader, have in known:items() do
				if have.open > 0 and board.others(uploader) then queue[#queue + 1] = uploader end
			end
		end
		if all then last = now; board.round(now) end
		if queue[1] then busy = true; module:add_timer(0, work) end
		return 60;
	end
	module:add_timer(1, look_round);
	module:hook_global("deleted-name-free", function (event)   -- somebody may get it now
		local address = jid.join(event.username, parent);
		if event.host == parent and board.others(address) then deleted[address] = true end
	end, -10);
	module:hook_global("user-deleted", function (event)
		local address = jid.join(event.username, parent);
		if event.host == parent and board.others(address) then deleted[address] = true; board.publish(address, 0, 0) end
	end, -10);
end

-- whether a file of SIZE more fits LIMIT, or why not; one that cannot be told does
local function fits_here(uploader, size, limit)
	local function why(have)
		return have and (have.bytes + size > limit and "full" or have.open >= OPEN and "many");
	end
	local have, now = known:get(uploader), os.time();
	if not have or now - have.full > FRESH then
		have = look(uploader);
	elseif why(have) and now - have.at >= PAUSE then
		have = look(uploader, have);
		if have and why(have) and now - have.full >= math.max(PAUSE, 1000 * have.took) then have = look(uploader) end
	end
	if not have then return true end
	local no = why(have);
	if not no then have.bytes, have.open = have.bytes + size, have.open + 1 end
	known:set(uploader, have);
	return not no, no;
end

-- ... with what the others have: they are told of the slot first, and looked at
-- once more then, so that of a slot and an upload elsewhere at the same moment
-- one at least sees the other
local function fits(uploader, size, limit)
	local others, sum = nil, 0;
	if board then others, sum = board.others(uploader) end
	local ok, why = fits_here(uploader, size, limit - (sum or 0));
	local have = known:get(uploader);
	if ok and others and have then
		tell_now(uploader, have);
		others, sum = board.others(uploader);
		if have.bytes + (sum or 0) > limit then
			have.bytes, have.open = have.bytes - size, have.open - 1;
			tell_now(uploader, have);
			ok, why = false, "full";
		end
	end
	if why ~= "full" then return ok, why end
	local parts = "";
	for _, other in ipairs(others or {}) do
		if other[2] > 0 then parts = parts .. ", " .. (other[1] == "cloud" and "Nextcloud" or other[1]) .. " " .. human(other[2]) end
	end
	if parts ~= "" then parts = ": chats " .. human(have.bytes) .. parts end
	return false, "full", "Your storage for files on this server is full (" .. human(limit) .. parts .. ")";
end

if module:get_option_string("http_file_share_base_url") then
	module:log("error", "uploads are not limited: http_file_share_base_url keeps them on another server");
	return;
end

-- before http_file_share's own, which still says what it refuses itself: a
-- guest, a file too large, a bad name
module:hook("iq-get/host/urn:xmpp:http:upload:0:request", function (event)
	local stanza, origin = event.stanza, event.origin;
	local user, host = jid.split(stanza.attr.from);
	local accounts = accounts();
	local size = math.tointeger(tonumber(stanza.tags[1].attr.size));   -- ("10.5" is http_file_share's to refuse)
	if not accounts or host ~= parent or not user or not size or size < 0 or size > size_limit
		or not module:may("http_file_share:upload", stanza.attr.from) then return end
	local limit = accounts.limit("uploads", user);
	if limit == math.huge then
		known:set(jid.join(user, host), nil);   -- not followed: looked at when a limit comes
		return;
	end
	if limit == 0 then
		origin.send(st.error_reply(stanza, "auth", "forbidden", "This account cannot send files on this server"));
		return true;
	end
	local ok, why, full = fits(jid.join(user, host), size, limit);
	if ok then return end
	module:log("info", "An upload slot of %d bytes for %s@%s refused (%s): %d bytes are its limit", size, user, host, why, limit);
	origin.send(st.error_reply(stanza, "wait", "resource-constraint", why == "many"
		and "Too many files are announced and not sent yet, try again in some minutes" or full));
	return true;
end, 10);

-- the entry's slot, uploader, time for the URL of a file, "bad" for what is no URL,
-- nil for one of no file here
local function file_of(url)
	if not url or not url:match("^https?://[^/]+/") or url:find("%%%X") or url:find("%%%x%X") or url:find("%%.?$") then return "bad" end
	local slot = url:match("/([^/]+)/[^/]+$");
	if not slot or not slot:match("^[%w_-]+$") then return end
	local request, when, uploader = store:get(nil, slot);
	if not request or type(there(path(slot))) ~= "table" then return end
	local share = prosody.hosts[module.host].modules.http_file_share;
	-- (a client may have written the name's letters another way)
	if urldecode(share.get_url(slot, request.attr.filename)) ~= urldecode(url) then return end
	return slot, uploader, when;
end

if module:get_option_boolean("upload_delete", false) then module:hook("iq-set/host/" .. DELETE .. ":delete", function (event)
	local stanza, origin = event.stanza, event.origin;
	local slot, uploader, when = file_of(stanza.tags[1].attr.url);
	local asker = jid.bare(stanza.attr.from);
	if slot == "bad" then
		origin.send(st.error_reply(stanza, "modify", "bad-request", "Not the URL of a file"));
	elseif not slot then
		origin.send(st.error_reply(stanza, "cancel", "item-not-found"));
	elseif uploader ~= asker then
		origin.send(st.error_reply(stanza, "auth", "forbidden"));
	else
		if not remove(asker, { { slot, when } })[1] then
			origin.send(st.error_reply(stanza, "wait", "internal-server-error"));
		else
			module:log("info", "The upload %s is deleted, as %s asked", slot, asker);
			origin.send(st.reply(stanza));
		end
	end
	return true;
end);
module:add_feature(DELETE); end
-- A file whose content went to a store (UPLOAD_STORE=s3, docs/uploads.md) lies
-- here hollow, zeros but for its first page and a mark behind it: it is never
-- given out for content, whatever the settings say, on whatever port it is
-- asked. With upload_downloads = false (the store's program gives the files
-- out) none is, since one may be made hollow while it is read. HEAD and PUT are
-- answered as ever. The mark: components/s3uploads/proxy/files.go.
local PAGE, MARK = 4096, "\0hollow, in S3\0\1";
local downloads = module:get_option_boolean("upload_downloads", true);
-- Nor is one with the mark taken in: nobody could be given it.
-- false: hollow; nil: it cannot be told; a file that is not there is http_file_share's to answer
function is_content(slot)
	local name = path(slot);
	local f = io.open(name, "rb");
	if not f then return there(name) == nil or nil end
	local at = f:seek("set", PAGE);
	local bytes, err = f:read(#MARK);
	f:close();
	if at ~= PAGE or err then return nil end
	return bytes ~= MARK;
end
-- Prosody reads 4096 bytes at once and waits about a millisecond in between: 35 s for 100 MiB, with this 5 s. Others
-- wait a few milliseconds more meanwhile, about 30 (3 before) with twenty uploads at once. For the body of a file alone, once its slot is found good (http_file_share says true
-- then, and has the rest come); a client's or a guest's own connection stays as it was, and this one is again after it.
local function read_more(request, answer)
	local conn = request.conn;
	if not (conn and conn.set_mode) then return end
	if answer == true and not request.read_before then
		request.read_before = conn.read_size or 4096;
		conn:set_mode(65536);
	elseif answer ~= true and request.read_before then
		conn:set_mode(request.read_before);
		request.read_before = nil;
	end
end

local share = module:depends("http_file_share");
-- before http_file_share's own handler (0) and behind mod_http's, which gives every answer its CORS headers (1)
for event in pairs(module:depends("http").apps.file_share or {}) do
	if event:match("^GET .*/%*$") then
		local base = #event:match("/.+$");
		module:hook_object_event(require "prosody.net.http.server", event, function (e)
			if e.request.method == "HEAD" then return end
			local slot = e.request.path:sub(base):match("^[^/]+");   -- as http_file_share takes it
			if downloads and (not slot or is_content(slot)) then return end
			e.response.headers.retry_after = "60";
			return 503;
		end, 0.5);
	elseif event:match("^PUT .*/%*$") then
		local base = #event:match("/.+$");
		module:hook_object_event(require "prosody.net.http.server", event, function (e)
			local at = e.request.path:sub(base);
			local answer = share.handle_upload(e, at);
			read_more(e.request, answer);
			local slot = at:match("^[^/]+");
			if answer ~= 201 or is_content(slot) ~= false then return answer end
			os.remove(path(slot));
			return 403;
		end, 0.5);
	end
end
module:log("info", "ready: the uploads of %s's accounts are counted", parent);
