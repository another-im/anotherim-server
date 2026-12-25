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
local RECEIVING = 300;  -- seconds without a byte until an upload is given up for (Prosody closes a silent connection before)
local FRESH, PAUSE = 3600, module:get_option_integer("upload_quota_pause", 10, 0);
local DAY = 86400;

local parent = module:get_option_string("parent_host", (module.host:gsub("^[^.]+%.", "")));
accounts_of = parent;   -- for the module on that host, which shows and changes the limits
local size_limit = module:get_option_integer("http_file_share_size_limit", 10 * 1024 * 1024, 0);
local store = module:open_store("uploads", "archive");
local known = require "prosody.util.cache".new(10000);   -- [jid] = { bytes, at }

local function path(slot)
	return dm.getpath(slot, module.host, "http_file_share", "bin");
end

local function pause(n)   -- others' turn, in a long look at many files
	if n % 500 ~= 0 or not async.ready() then return end
	local wait, done = async.waiter();
	module:add_timer(0.01, done);
	wait();
end

-- each stored file of UPLOADER: F(slot, bytes, when); returns the bytes of
-- the slots that can still become one, or nil and why
local function each(uploader, f, polite)
	local iter, err = store:find(nil, { with = uploader });
	if not iter then return nil, err or "the store does not answer" end
	local open, now, n = 0, os.time(), 0;
	for slot, request, when in iter do
		local name = path(slot);
		local size, received = lfs.attributes(name, "size"), nil;
		if size then
			f(slot, size, when);
		else
			received = lfs.attributes(name .. "~", "modification");
			if now - when <= SLOT or received and now - received <= RECEIVING then
				open = open + (tonumber(request.attr.size) or 0);
			end
		end
		n = n + 1;
		if polite then pause(n) end
	end
	return open;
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
-- SLOTS whose file is deleted, or nil and why their entries are not
local function remove(uploader, slots)
	local gone = {};
	for _, slot in ipairs(slots) do
		local ok, why = os.remove(path(slot));
		if ok then gone[#gone + 1] = slot else module:log("error", "Cannot delete the upload %s: %s", slot, why) end
	end
	known:set(uploader, nil);
	for i = 1, #gone, 500 do   -- (a statement takes only so many)
		local done, why = store:delete(nil, { ids = { table.unpack(gone, i, math.min(i + 499, #gone)) } });
		if not done then return nil, "the files are deleted, their entries are not: " .. tostring(why) end
	end
	return gone;
end

-- files, bytes older than DAYS; with DELETE they are gone, entries and all
function older(uploader, days, delete)
	local due, sizes, before = {}, {}, os.time() - days * DAY;
	local ok, err = each(uploader, function (slot, size, when)
		if when < before then due[#due + 1] = slot; sizes[slot] = size; end
	end, true);
	if not ok then return nil, err end
	if delete then
		due, err = remove(uploader, due);
		if not due then return nil, err end
	end
	local bytes = 0;
	for _, slot in ipairs(due) do bytes = bytes + sizes[slot] end
	return #due, bytes;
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
	local bytes = 0;
	local open, err = each(uploader, function (_, size) bytes = bytes + size end);
	if not open then
		module:log("warn", "What %s has stored cannot be read: %s", uploader, err);
		return nil;
	end
	return { bytes = bytes + open, at = os.time() };
end

-- whether a file of SIZE more fits LIMIT; one that cannot be told does
local function fits(uploader, size, limit)
	local have = known:get(uploader);
	if not have or os.time() - have.at > FRESH then have = read(uploader); end
	if have and have.bytes + size > limit and os.time() - have.at >= PAUSE then have = read(uploader); end
	if not have then return true end
	local ok = have.bytes + size <= limit;
	if ok then have.bytes = have.bytes + size end
	known:set(uploader, have);
	return ok;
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
	if fits(jid.join(user, host), size, limit) then return end
	module:log("info", "An upload slot of %d bytes for %s@%s refused: %d bytes are its limit", size, user, host, limit);
	origin.send(st.error_reply(stanza, "wait", "resource-constraint",
		"Your storage for files on this server is full (" .. human(limit) .. ")"));
	return true;
end, 10);

-- the entry's slot, uploader for the URL of a file, "bad" for what is no URL,
-- nil for one of no file here
local function file_of(url)
	if not url or not url:match("^https?://[^/]+/") or url:find("%%%X") or url:find("%%%x%X") or url:find("%%.?$") then return "bad" end
	local slot = url:match("/([^/]+)/[^/]+$");
	if not slot or not slot:match("^[%w_-]+$") then return end
	local request, _, uploader = store:get(nil, slot);
	if not request or not lfs.attributes(path(slot), "size") then return end
	local share = prosody.hosts[module.host].modules.http_file_share;
	-- (a client may have written the name's letters another way)
	if urldecode(share.get_url(slot, request.attr.filename)) ~= urldecode(url) then return end
	return slot, uploader;
end

if module:get_option_boolean("upload_delete", false) then module:hook("iq-set/host/" .. DELETE .. ":delete", function (event)
	local stanza, origin = event.stanza, event.origin;
	local slot, uploader = file_of(stanza.tags[1].attr.url);
	local asker = jid.bare(stanza.attr.from);
	if slot == "bad" then
		origin.send(st.error_reply(stanza, "modify", "bad-request", "Not the URL of a file"));
	elseif not slot then
		origin.send(st.error_reply(stanza, "cancel", "item-not-found"));
	elseif uploader ~= asker then
		origin.send(st.error_reply(stanza, "auth", "forbidden"));
	else
		local gone, err = remove(asker, { slot });
		if err then module:log("error", "%s: %s", slot, err) end
		if gone and not gone[1] then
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
