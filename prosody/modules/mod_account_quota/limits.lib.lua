-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- An account's own limits, and how a limit is written and shown. The same
-- file in mod_account_quota (messages) and mod_upload_quota (files), either of
-- which goes without the other.
--
-- Both keep to one entry of the domain's storage, the store account_quota:
-- { uploads = bytes, messages = bytes }, -1 for unlimited. Each reads and
-- writes its own word and leaves the other's as it is.
local json = require "prosody.util.json";
local unlimited = math.huge;
local lib = {};

-- JSON with its members in the order given: { name, value, name, value }
function lib.object(members)
	local out = {};
	for i = 1, #members, 2 do
		local value = members[i + 1];
		if type(value) == "table" then
			if value.list then value = "[" .. table.concat(value.list, ",") .. "]"; else value = lib.object(value); end
		elseif value == unlimited then value = "null";
		elseif type(value) == "number" then value = ("%d"):format(value);
		else value = json.encode(value); end
		out[#out + 1] = json.encode(members[i]) .. ":" .. value;
	end
	return "{" .. table.concat(out, ",") .. "}";
end

local UNITS = { [""] = 0, K = 10, M = 20, G = 30, T = 40 };
function lib.parse(text)
	if text == "unlimited" then return unlimited end
	local digits, unit = tostring(text):match("^(%d+)([KMGT]?)$");
	if not digits or #digits > 1 and digits:sub(1, 1) == "0" or #digits > 16 then
		return nil, ("a limit is a size such as 500M or 5G, a number of bytes, or `unlimited`, not `%s`"):format(tostring(text));
	end
	local bytes = tonumber(digits) * 2 ^ UNITS[unit];
	if bytes >= 2 ^ 53 then return nil, "a limit this large is `unlimited`" end
	return math.tointeger(bytes);
end

-- the option NAME, bytes or "unlimited"; nil when it is not set and has no DEFAULT
function lib.option(name, default, least)
	local value = module:get_option(name, default);
	if value == nil then return nil end
	if value == "unlimited" then return unlimited end
	local number = math.tointeger(tonumber(value));
	if number and number >= least then return number end
	default = default or "unlimited";
	module:log("error", "%s is a number of bytes or \"unlimited\", not %s: taken for %s", name, tostring(value), tostring(default));
	return tonumber(default) or unlimited;
end

-- the accounts' own limits on WHAT, `uploads` or `messages`
function lib.own(what)
	local store = module:open_store("account_quota");
	local cache = require "prosody.util.cache".new(1000);   -- [user]: bytes, or false
	local own = {};
	-- USER's: bytes, nil when it has none, or false and why when that cannot be read
	function own.get(user)
		local bytes = cache:get(user);
		if bytes == nil then
			local stored, err = store:get(user);
			if not stored and err then return false, err end
			bytes = stored and stored[what] or false;
			if bytes == -1 then bytes = unlimited end
			cache:set(user, bytes);
		end
		return bytes or nil;
	end
	function own.set(user, bytes)
		local stored, err = store:get(user);
		if not stored and err then return nil, err end
		stored = stored or {};
		stored[what] = bytes == unlimited and -1 or bytes;
		local ok;
		ok, err = store:set(user, next(stored) and stored or nil);
		cache:set(user, nil);
		return ok, err or "the limit cannot be written";
	end
	-- whether the storage answers for USER
	function own.answers(user)
		local stored, err = store:get(user);
		return stored ~= nil or not err;
	end
	-- (a deleted account's go with it, as all in the storage does)
	module:hook_global("user-deleted", function (event)
		if event.host == module.host then cache:set(event.username, nil) end
	end);
	return own, store;
end

return lib;
