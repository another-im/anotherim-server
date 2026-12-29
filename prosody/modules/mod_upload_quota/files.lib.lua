-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- The files of http_file_share, its entries and how one is deleted. The same
-- file in mod_upload_quota (what is older than so many days) and
-- mod_upload_delete (what its uploader deletes), either of which goes without
-- the other. files.remove tells the other by the event upload-deleted.
local dm = require "prosody.core.storagemanager".olddm;
local lfs = require "lfs";
local jid = require "prosody.util.jid";
local ENOENT = require "prosody.util.pposix".ENOENT;

local SLOT = 600;   -- seconds a token is good for (http_file_share's constant)
local files = {
	SLOT = SLOT;
	DEAD = SLOT + 60;   -- ... and when it surely is no longer
	-- the domain whose accounts upload here
	parent = module:get_option_string("parent_host", (module.host:gsub("^[^.]+%.", "")));
	store = module:open_store("uploads", "archive");
	-- An address no account can have: whose files those are whose owner is gone
	NOBODY = "null";
};
local parent, store, DEAD, NOBODY = files.parent, files.store, files.DEAD, files.NOBODY;

local function path(slot)
	return dm.getpath(slot, module.host, "http_file_share", "bin");
end
files.path = path;

-- a file, "directory", or nil for nothing there; false when that cannot be told
local function there(name)
	local a, _, errno = lfs.attributes(name);
	if a then return a.mode == "file" and a or a.mode end
	if errno == ENOENT then return nil end
	return false;
end
files.there = there;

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
files.drop = drop;

-- UPLOADER's files go: what they took is free at once. Returns those of
-- SLOTS ({ slot, when }) whose file is deleted.
--
-- http_file_share takes a token as often as it comes until its time is over,
-- if the file is not there: the same upload again, of a file nobody would
-- count or could delete. So until then a directory stands where it would
-- write to (bar), and the entry stays; both go when the token is dead, by the
-- timer or, after a restart, when a module that has this file looks.
function files.remove(uploader, slots)
	local gone, over, deleted = {}, {}, {};
	for _, file in ipairs(slots) do
		local slot, left = file[1], file[2] + DEAD - os.time();
		local size, ok, why = lfs.attributes(path(slot), "size") or 0, true, nil;
		if left > 0 then ok, why = bar(slot) end
		if ok then ok, why = os.remove(path(slot)) end
		if not ok then module:log("error", "Cannot delete the upload %s: %s", slot, why);
		else
			gone[#gone + 1] = slot;
			deleted[#deleted + 1] = { slot = slot, when = file[2], size = size };
			if left > 0 then module:add_timer(left, function () drop({ slot }) end) else over[#over + 1] = slot end
		end
	end
	local ok, why = drop(over);
	if not ok then module:log("error", "Files are deleted, their entries are not: %s", why) end
	if gone[1] then module:fire_event("upload-deleted", { uploader = uploader, files = deleted }) end
	return gone;
end

-- A deleted account's files stay, for they are in other people's chats. While
-- its name is shut they are under it, and the operator can delete them. Before
-- somebody else may have the name they lose their owner: whoever is given it
-- does not have them in their quota, nor may they delete them. They count for
-- nobody and are listed under NOBODY. An upload still under way too.
local SQL = [[UPDATE "prosodyarchive" SET "with"=? WHERE "host"=? AND "user"='' AND "store"='uploads' AND "with"=?]];
local function disown(uploader)
	local count, slots = 0, {};
	local iter, err = store:find(nil, { with = uploader });
	if not iter then return nil, tostring(err or "the store does not answer") end
	for slot in iter do
		slots[#slots + 1] = slot;
		if type(there(path(slot))) == "table" then count = count + 1 end
	end
	if not slots[1] then return 0 end
	-- all in one, where the storage is SQL: one by one each would wait for the disk
	for _, engine in pairs(module:shared("/*/sql/connections")) do
		local ok, why = engine:transaction(function () return engine:update(SQL, NOBODY, module.host, uploader) end);
		if not ok then return nil, tostring(why) end
		return count;
	end
	for _, slot in ipairs(slots) do
		local ok, why = store:set(nil, slot, nil, nil, NOBODY);
		if not ok then return nil, tostring(why) end
	end
	return count;
end

-- (with both modules here each does it, and the second finds nothing to do)
-- FORGET(uploader): who has files of theirs remembered no longer does
function files.disown_deleted(forget)
	module:hook_global("user-deleted", function (event)
		if event.host ~= parent then return end
		local uploader = jid.join(event.username, event.host);
		forget(uploader);
		local shut = prosody.hosts[parent] and prosody.hosts[parent].modules.tombstones;
		if shut and shut.has_tombstone(event.username) then return end   -- else anybody may have the name now
		local n, err = disown(uploader);
		forget(uploader); forget(NOBODY);
		if not n then module:log("error", "The files of %s, a deleted account, still have it as their owner: %s", uploader, err);
		elseif n > 0 then module:log("info", "%d files of %s, a deleted account, stay without an owner", n, uploader) end
	end, -5);   -- the tombstone is written
	-- when its name is freed (mod_tombstones_stored)
	module:hook_global("deleted-name-free", function (event)
		if event.host ~= parent then return end
		local uploader = jid.join(event.username, event.host);
		local n, err = disown(uploader);
		forget(uploader); forget(NOBODY);
		if not n then event.failed = err;
		elseif n > 0 then event.done[#event.done + 1] = ("the %d files it sent stay, and count for nobody"):format(n) end
	end);
end

return files;
