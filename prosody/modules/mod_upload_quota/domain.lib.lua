-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_upload_quota on the domain whose accounts upload: the limit of each on
-- files, the option's or its own, and the commands for them:
--
--   prosodyctl shell quota files_limit ann@<domain> [5G | unlimited | default]
--   prosodyctl shell quota files ann@<domain> [DAYS [yes]]
--   prosodyctl shell quota nobodys_files <domain> [DAYS [yes]]
--
-- With mod_account_quota on the domain too its get, set, reset and list have
-- the files as well.
local jid_node = require "prosody.util.jid".node;
local user_exists = require "prosody.core.usermanager".user_exists;
local lib = module:require "limits";
local object = lib.object;
local own = lib.own "uploads";

local host = module.host;
local unlimited = math.huge;
local default = lib.option("upload_quota", nil, 0);

-- the upload service of this domain with this module on it, its functions
function service()
	for name, other in pairs(prosody.hosts) do
		local quota = other.modules and other.modules.upload_quota;
		if name ~= host and quota and rawget(quota, "accounts_of") == host then return quota end
	end
end

-- set on the domain, or on the service, or none
function default_limit()
	if default then return default end
	local files = service();
	return files and files.limit_here or unlimited;
end

-- USER's limit: its own, else the default (also when the storage does not say)
function limit(user)
	local bytes, err = own.get(user);
	if bytes == false then module:log("warn", "The limit of %s@%s cannot be read, the default holds: %s", user, host, err) end
	return bytes or default_limit();
end
own_files, answers = own.get, own.answers;

-- USER gets the limit TEXT says, or the default again
function set_limit(user, text)
	local bytes, err;
	if text then
		bytes, err = lib.parse(text);
		if not bytes then return nil, err end
	end
	local ok;
	ok, err = own.set(user, bytes);
	if not ok then return nil, err end
	-- other programs that keep its files are told its limit
	local files = service();
	if files then files.told(user .. "@" .. host) end
	return true;
end

-- the members of USER's files in the commands' JSON: with other programs that
-- have files of the account the sum and its parts; and ours alone. Or nil and why
function shown(user)
	local files, bytes, err = service(), 0, nil;
	if files then
		bytes, err = files.used(user .. "@" .. host);
		if not bytes then return nil, err end
	end
	local mine;
	mine, err = own.get(user);
	if mine == false then return nil, err end
	local most, is_own = mine or default_limit(), mine ~= nil;
	local others, sum;
	if files and files.board then others, sum = files.board.others(user .. "@" .. host) end
	local all = { "limit", most, "own", is_own, "used", bytes + (sum or 0) };
	if others then
		all[7], all[8] = "chats", bytes;
		for _, other in ipairs(others) do all[#all + 1] = other[1]; all[#all + 1] = other[2] end
	end
	return all, { "limit", most, "own", is_own, "used", bytes };
end

local function command(name, desc, args, f)
	module:add_item("shell-command", {
		section = "quota"; section_desc = "Storage quota of the accounts";
		name = name; desc = desc; args = args; host_selector = args[1].name;
		handler = function (self, ...)
			local text, err = f(...);
			if not text then return nil, err end
			self.session.print(text);
			return true, "done";
		end;
	});
end
local JID, HOST = { name = "jid"; type = "string" }, { name = "host"; type = "string" };
local DAYS, WORD = { name = "days"; type = "string"; optional = true }, { name = "yes"; type = "string"; optional = true };

command("files_limit", "An account's limit on files and what it uses, as JSON; with LIMIT (5G, unlimited, default) it gets that one",
	{ JID, { name = "limit"; type = "string"; optional = true } }, function (jid, text)
		local user = jid_node(jid);
		if not user or not user_exists(user, host) then return nil, "There is no account " .. tostring(jid) end
		if text then
			local ok, err = set_limit(user, text ~= "default" and text or nil);
			if not ok then return nil, err end
		end
		local files, err = shown(user);
		if not files then return nil, err end
		return object { "account", user .. "@" .. host, "files", files };
	end);

-- of an ADDRESS, or nobody's; LEAST: the days that may be asked for
local function its_files(address, least, days, word)
	local files = service();
	if not files then return nil, "There is no upload service on " .. host .. " with upload_quota in its modules_enabled" end
	local account = address or unlimited;   -- (null)
	address = address or files.NOBODY;
	if not days then
		local ages, err = files.ages(address);
		if not ages then return nil, err end
		local list = {};
		for i, age in ipairs(ages) do list[i] = object { "older_than_days", age[1], "files", age[2], "bytes", age[3] } end
		return object { "account", account, "files", { list = list } };
	end
	local n = tostring(days):match("^%d%d?%d?%d?%d?$");
	if not n or tonumber(n) < least then return nil, ("a number of days, %d or more, not `%s`"):format(least, tostring(days)) end
	local count, bytes = files.older(address, tonumber(n), word == "yes");
	if not count then return nil, bytes end
	return object { "account", account, "older_than_days", tonumber(n), "files", count, "bytes", bytes, "deleted", word == "yes" };
end
command("files", "An account's uploaded files by age; with DAYS those older, deleted with yes; a deleted one's too, 0 for all, until its name is freed",
	{ JID, DAYS, WORD }, function (jid, ...)
		local user = jid_node(jid);
		if not user then return nil, "There is no account " .. tostring(jid) end
		return its_files(user .. "@" .. host, user_exists(user, host) and 1 or 0, ...);
	end);
command("nobodys_files", "The same for files whose account's name was freed", { HOST, DAYS, WORD }, function (_, ...)
	return its_files(nil, 1, ...);
end);
