-- Copyright (C) 2026 Paavel A. SPDX-License-Identifier: MIT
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
-- slots given since, never less than the truth; its files are looked at again
-- when that says a file does not fit (at most every ten seconds) or is an
-- hour old. Prosody does one thing at a time, so two slots asked at once
-- are given one after the other.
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
local async = require "prosody.util.async";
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
local known = require "prosody.util.cache".new(10000);   -- [jid] = { bytes, open, at, took }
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

-- an entry, and what bars its token, after the token's end
local function drop(slots)
	for _, slot in ipairs(slots) do lfs.rmdir(path(slot) .. "~") end
	for i = 1, #slots, 500 do   -- (a statement takes only so many)
		local done, why = store:delete(nil, { ids = { table.unpack(slots, i, math.min(i + 499, #slots)) } });
		if not done then return nil, tostring(why) end
	end
	return true;
end

-- each stored file of UPLOADER: F(slot, bytes, when); returns the bytes of
-- the slots that can still become one and their number, or nil and why.
-- Entries of today that never will are dropped: a slot not used, which
-- http_file_share keeps for good. Not older ones, and none while the
-- directory is not there: a disk that is away takes nobody's files.
-- (A deleted file's go whenever they are met.)
local function each(uploader, f, polite)
	local iter, err = store:find(nil, { with = uploader });
	if not iter then return nil, err or "the store does not answer" end
	local bytes, open, now, n, dead = 0, 0, os.time(), 0, {};
	for slot, request, when in iter do
		local name = path(slot);
		local size = lfs.attributes(name, "size");
		if size then
			f(slot, size, when);
		else
			local part = lfs.attributes(name .. "~") or {};
			if part.mode == "directory" and now - when <= DEAD then
				size = nil;   -- deleted, its token barred: neither a file nor a slot
			elseif now - when <= SLOT or part.mode == "file" and now - part.modification <= RECEIVING then
				bytes, open = bytes + (tonumber(request.attr.size) or 0), open + 1;
			elseif now - when > DEAD and (part.mode == "directory" or not part.mode and now - when < DAY) then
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
-- write to, and the entry stays; both go when the token is dead, by the
-- timer or, after a restart, when the account is next looked at.
local function remove(uploader, slots)
	local gone, over = {}, {};
	for _, file in ipairs(slots) do
		local slot, left = file[1], file[2] + DEAD - os.time();
		local ok, why = true, nil;
		if left > 0 and lfs.attributes(path(slot) .. "~", "mode") ~= "directory" then ok, why = lfs.mkdir(path(slot) .. "~") end
		if ok then ok, why = os.remove(path(slot)) end
		if not ok then module:log("error", "Cannot delete the upload %s: %s", slot, why);
		else
			gone[#gone + 1] = slot;
			if left > 0 then module:add_timer(left, function () drop({ slot }) end) else over[#over + 1] = slot end
		end
	end
	known:set(uploader, nil);
	local ok, why = drop(over);
	if not ok then module:log("error", "Files are deleted, their entries are not: %s", why) end
	return gone;
end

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

local function read(uploader)
	local bytes, before = 0, clock();
	local more, open = each(uploader, function (_, size) bytes = bytes + size end);
	if not more then
		module:log("warn", "What %s has stored cannot be read: %s", uploader, open);
		return nil;
	end
	return { bytes = bytes + more, open = open, at = os.time(), took = clock() - before };
end

-- whether a file of SIZE more fits LIMIT, or why not; one that cannot be told does
local function fits(uploader, size, limit)
	local function why(have)
		return have and (have.bytes + size > limit and "full" or have.open >= OPEN and "many");
	end
	local have = known:get(uploader);
	if not have or os.time() - have.at > FRESH then have = read(uploader); end
	-- not again at once, and later the longer it took: ten times that at least
	if why(have) and os.time() - have.at >= PAUSE * (1 + math.floor(have.took)) then have = read(uploader); end
	if not have then return true end
	local no = why(have);
	if not no then have.bytes, have.open = have.bytes + size, have.open + 1 end
	known:set(uploader, have);
	return not no, no;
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
	local accounts = prosody.hosts[parent] and prosody.hosts[parent].modules.account_quota;
	local size = tonumber(stanza.tags[1].attr.size);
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
	local ok, why = fits(jid.join(user, host), size, limit);
	if ok then return end
	module:log("info", "An upload slot of %d bytes for %s@%s refused (%s): %d bytes are its limit", size, user, host, why, limit);
	origin.send(st.error_reply(stanza, "wait", "resource-constraint", why == "many"
		and "Too many files are announced and not sent yet, try again in some minutes"
		or "Your storage for files on this server is full (" .. human(limit) .. ")"));
	return true;
end, 10);

-- the entry's slot, uploader, time for the URL of a file, "bad" for what is no URL,
-- nil for one of no file here
local function file_of(url)
	if not url or not url:match("^https?://[^/]+/") or url:find("%%%X") or url:find("%%%x%X") or url:find("%%.?$") then return "bad" end
	local slot = url:match("/([^/]+)/[^/]+$");
	if not slot or not slot:match("^[%w_-]+$") then return end
	local request, when, uploader = store:get(nil, slot);
	if not request or not lfs.attributes(path(slot), "size") then return end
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
module:log("info", "ready: the uploads of %s's accounts are counted", parent);
