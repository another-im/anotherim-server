-- Copyright (C) 2026 Paavel A. SPDX-License-Identifier: MIT
-- One storage quota per account over what the server keeps for it, as
-- anotherim-server's ejabberd has it (ejabberd/modules/mod_account_quota,
-- its README says why so): PEP (the vCard and the avatar are there),
-- private storage, offline messages and the message archive, in bytes of
-- what is stored. And another for the files it sent, on an upload service
-- that names this module too (uploads.lib.lua).
--
-- * Every hour an account past account_quota (134217728, 128 MiB) loses its
--   oldest archived messages until it is within it; nothing else is deleted.
-- * A PEP publish that would take what cannot be trimmed (PEP and private
--   storage) past it is refused, resource-constraint, unless it does not
--   grow the account.
-- * An upload slot that would take its files past upload_quota (none unless
--   set) is refused; no file is deleted.
--
-- An account's own limits come before the options'. They are kept in this
-- host's storage (the store account_quota), go with the account, and are
-- read and changed while Prosody runs, in the words and the JSON all of
-- anotherim-server's servers have:
--
--   prosodyctl shell quota get ann@<domain>
--   prosodyctl shell quota set ann@<domain> uploads 5G
--   prosodyctl shell quota set ann@<domain> messages 64M yes
--   prosodyctl shell quota reset ann@<domain> uploads
--   prosodyctl shell quota list <domain>
--   prosodyctl shell quota files ann@<domain> [DAYS [yes]]
--
-- The last word yes: a limit on messages below what is there, which deletes
-- the oldest within the hour, is set; the files older than DAYS are deleted
-- and not only counted. `quota usage ann@<domain>`, `quota trim <domain>`:
-- the first quota by its parts, and its hourly work now.
--
-- The first quota needs storage = "sql" on PostgreSQL or SQLite (3.43 on):
-- it asks mod_storage_sql's own tables; with another it says so and does
-- nothing. The second goes with any.
if module:get_host_type() == "component" then
	module:require "uploads";
	return;
end

local jid_node = require "prosody.util.jid".node;
local jid_host = require "prosody.util.jid".host;
local jid_resource = require "prosody.util.jid".resource;
local st = require "prosody.util.stanza";
local json = require "prosody.util.json";
local usermanager = require "prosody.core.usermanager";
local human = module:require "human";

local host = module.host;
local unlimited = math.huge;
local PAGE = 500;

---------------------------------------------------------------------------
-- The limits
---------------------------------------------------------------------------
local function option(name, default, least)
	local value = module:get_option(name, default);
	if value == "unlimited" then return unlimited end
	local number = math.tointeger(tonumber(value));
	if number and number >= least then return number end
	module:log("error", "%s is a number of bytes or \"unlimited\", not %s: taken for %s", name, tostring(value), tostring(default));
	return tonumber(default) or unlimited;
end
local defaults = { uploads = option("upload_quota", "unlimited", 0), messages = option("account_quota", 134217728, 1) };

local own_store = module:open_store("account_quota");   -- { uploads = bytes, messages = bytes }, -1: unlimited
local own_cache = require "prosody.util.cache".new(1000);

-- an account's own limits, or nil and why
local function own_limits(user)
	local limits = own_cache:get(user);
	if limits then return limits end
	local stored, err = own_store:get(user);
	if not stored and err then return nil, err end
	limits = {};
	for what, bytes in pairs(stored or limits) do limits[what] = bytes == -1 and unlimited or bytes end
	own_cache:set(user, limits);
	return limits;
end

-- WHAT's limit for USER: its own, else the option's (also when the storage
-- does not say; nothing is deleted on that: trim)
function limit(what, user)
	local own, err = own_limits(user);
	if err then module:log("warn", "The limits of %s@%s cannot be read, the default holds: %s", user, host, err) end
	return own and own[what] or defaults[what];
end

-- (its limits go with a deleted account, as all in the storage does)
module:hook_global("user-deleted", function (event)
	if event.host == host then own_cache:set(event.username, nil) end
end);

local function set_own(user, what, bytes)
	local own, err = own_limits(user);
	if not own then return nil, err end
	local stored = {};
	for name, n in pairs(own) do stored[name] = n == unlimited and -1 or n end
	stored[what] = bytes == unlimited and -1 or bytes;
	local ok;
	ok, err = own_store:set(user, next(stored) and stored or nil);
	own_cache:set(user, nil);
	return ok, err;
end

local function engine()
	for _, e in pairs(module:shared("/*/sql/connections")) do
		if e.params.driver == "PostgreSQL" or e.params.driver == "SQLite3" then return e end
	end
end

local function rows(sql, ...)
	local out, args = {}, table.pack(...);
	local e = engine();
	if not e then return nil, "no SQL storage" end
	local ok, err = e:transaction(function ()
		for row in e:select(sql, table.unpack(args, 1, args.n)) do out[#out + 1] = row end
	end);
	if not ok then return nil, err end
	return out;
end

local KEPT = [[
	SELECT COALESCE((SELECT SUM(OCTET_LENGTH("value")) FROM "prosodyarchive"
			WHERE "host"=? AND "user"=? AND "store" LIKE 'pep!_%' ESCAPE '!'), 0),
		COALESCE((SELECT SUM(OCTET_LENGTH("value")) FROM "prosody"
			WHERE "host"=? AND "user"=? AND "store"='private'), 0),
		COALESCE((SELECT SUM(OCTET_LENGTH("value")) FROM "prosodyarchive"
			WHERE "host"=? AND "user"=? AND "store"='offline'), 0),
		COALESCE((SELECT SUM(OCTET_LENGTH("value")) FROM "prosodyarchive"
			WHERE "host"=? AND "user"=? AND "store"='archive'), 0)]];

local function usage(user)
	local r, err = rows(KEPT, host, user, host, user, host, user, host, user);
	if not r then return nil, err end
	local n = {};
	for i = 1, 4 do n[i] = tonumber(r[1][i]) end
	return { pep = n[1], private = n[2], offline = n[3], mam = n[4], total = n[1] + n[2] + n[3] + n[4] };
end

local measured = false;   -- whether the first quota can be

do
	module:open_store("archive", "archive");   -- opens the connection, if SQL it is
	local ok, err = rows([[SELECT OCTET_LENGTH('x')]]);
	if ok then
		measured = true;
		module:log("info", "ready: %s bytes an account", defaults.messages == unlimited and "unlimited" or ("%d"):format(defaults.messages));
	else
		module:log("error", "does nothing, no account is limited: it needs storage = \"sql\" on PostgreSQL or SQLite 3.43 (%s); the uploads' quota does not", tostring(err));
	end
end

---------------------------------------------------------------------------
-- A publish
---------------------------------------------------------------------------
-- What an account keeps, by our count: the storage's when asked, and every
-- publish since on top, replaced and retracted items too, so never less
-- than the truth. Only past the limit is the storage asked again.
local kept = require "prosody.util.cache".new(1000);

-- the event mod_pep takes, before it
if measured then module:hook("iq/bare/http://jabber.org/protocol/pubsub:pubsub", function (event)
	local origin, stanza = event.origin, event.stanza;
	local publish = stanza.attr.type == "set" and stanza.tags[1]:get_child("publish");
	if not publish then return end
	-- an account's own publish alone, from its own client: nobody else adds
	-- to what it keeps (mod_pep refuses a stranger's publish), and a publish
	-- from another server or to another account must not cost the storage's
	-- sums on its way to being refused
	if origin.type ~= "c2s" or not origin.username then return end
	local user = origin.username;
	if stanza.attr.to and (jid_node(stanza.attr.to) ~= user or jid_host(stanza.attr.to) ~= origin.host
		or jid_resource(stanza.attr.to)) then return end
	local limit = limit("messages", user);
	if limit == unlimited then
		kept:set(user, nil);
		return;
	end
	local size = 0;
	for item in publish:childtags("item") do size = size + #tostring(item) end
	local before = kept:get(user);
	if before and before + size <= limit then
		kept:set(user, before + size);
		return;
	end
	local u = usage(user);
	if not u then return end
	local now = u.pep + u.private;
	if now + size <= limit then
		kept:set(user, now + size);
		return;
	end
	-- What it replaces: items of the same ids, and in a node of one item the
	-- one there
	local store, gone = "pep_" .. (publish.attr.node or ""), 0;
	local service = module:depends("pep").get_pep_service(user);
	local node = service and service.nodes[publish.attr.node];
	if node and node.config and tonumber(node.config["max_items"]) == 1 then
		local r = rows([[SELECT COALESCE(SUM(OCTET_LENGTH("value")), 0) FROM "prosodyarchive"
			WHERE "host"=? AND "user"=? AND "store"=?]], host, user, store);
		gone = r and tonumber(r[1][1]) or 0;
	else
		for item in publish:childtags("item") do
			local r = item.attr.id and rows([[SELECT COALESCE(SUM(OCTET_LENGTH("value")), 0) FROM "prosodyarchive"
				WHERE "host"=? AND "user"=? AND "store"=? AND "key"=?]], host, user, store, item.attr.id);
			gone = gone + (r and tonumber(r[1][1]) or 0);
		end
	end
	if size <= gone or now + size - gone <= limit then return end
	origin.send(st.error_reply(stanza, "wait", "resource-constraint", "The account's storage is full"));
	return true;
end, 10); end

---------------------------------------------------------------------------
-- The archive trimmed
---------------------------------------------------------------------------
local function trim(user)
	local own, err = own_limits(user);
	if not own then   -- it may be one that says more: nothing is deleted
		module:log("warn", "The archive of %s@%s is not trimmed, its limits cannot be read: %s", user, host, err);
		return 0, 0;
	end
	local u = usage(user);
	local over, messages, bytes = u and u.total - (own.messages or defaults.messages) or 0, 0, 0;
	while over > 0 do
		local page = rows([[SELECT "sort_id", OCTET_LENGTH("value") FROM "prosodyarchive"
			WHERE "host"=? AND "user"=? AND "store"='archive' ORDER BY "sort_id" LIMIT ]] .. PAGE, host, user);
		if not page or #page == 0 then break end
		local last;
		for _, row in ipairs(page) do
			last = row[1];
			over, messages, bytes = over - tonumber(row[2]), messages + 1, bytes + tonumber(row[2]);
			if over <= 0 then break end
		end
		local e = engine();
		if not e:transaction(function ()
			e:delete([[DELETE FROM "prosodyarchive" WHERE "host"=? AND "user"=? AND "store"='archive' AND "sort_id"<=?]],
				host, user, last);
		end) then break end
	end
	return messages, bytes;
end

local function trim_all()
	if not measured then return 0, 0, 0 end
	-- past the least limit there is, the default or an account's own
	local least = defaults.messages;
	for user in own_store:users() do
		local own = own_limits(user);
		if own and own.messages and own.messages < least then least = own.messages end
	end
	if least == unlimited then return 0, 0, 0 end
	-- the archive and the rest by account, in one pass; who may be over
	local big = rows([[SELECT "user" FROM (
		SELECT "user", OCTET_LENGTH("value") AS n FROM "prosodyarchive" WHERE "host"=?
			AND ("store" IN ('archive', 'offline') OR "store" LIKE 'pep!_%' ESCAPE '!')
		UNION ALL SELECT "user", OCTET_LENGTH("value") FROM "prosody" WHERE "host"=? AND "store"='private') AS x
		WHERE "user"<>'' GROUP BY "user" HAVING SUM(n)>?]], host, host, least) or {};
	local accounts, messages, bytes = 0, 0, 0;
	for _, row in ipairs(big) do
		local m, b = trim(row[1]);
		if m > 0 then accounts, messages, bytes = accounts + 1, messages + m, bytes + b end
	end
	if accounts > 0 then
		module:log("info", "%d accounts trimmed: %d archived messages (%d bytes) deleted", accounts, messages, bytes);
	end
	return accounts, messages, bytes;
end
module:hourly("Trim accounts past their quota", trim_all);

module:add_item("shell-command", {
	section = "quota"; section_desc = "Storage quota of the accounts";
	name = "usage"; desc = "What is stored for an account, in bytes";
	args = { { name = "jid"; type = "string" } }; host_selector = "jid";
	handler = function (self, jid)
		local u, err = usage(jid_node(jid));
		if not u then return nil, err end
		for _, k in ipairs { "pep", "private", "offline", "mam", "total" } do self.session.print(k, ("%d"):format(u[k])) end
		local bytes = limit("messages", jid_node(jid));
		return true, "limit " .. (bytes == unlimited and "none" or ("%d"):format(bytes));
	end;
});
module:add_item("shell-command", {
	section = "quota"; section_desc = "Storage quota of the accounts";
	name = "trim"; desc = "Delete the oldest archived messages of the accounts past their quota now";
	args = { { name = "host"; type = "string" } }; host_selector = "host";
	handler = function ()
		return true, ("%d accounts trimmed: %d archived messages (%d bytes) deleted"):format(trim_all());
	end;
});

---------------------------------------------------------------------------
-- The limits from outside
---------------------------------------------------------------------------
-- the upload service of this host with this module on it, its functions
local function uploads()
	for name, other in pairs(prosody.hosts) do
		local quota = other.modules and other.modules.account_quota;
		if name ~= host and quota and quota.accounts_of == host then return quota end
	end
end

-- JSON with its members in the order given: { name, value, name, value }
local function object(members)
	local out = {};
	for i = 1, #members, 2 do
		local value = members[i + 1];
		if type(value) == "table" then
			if value.list then value = "[" .. table.concat(value.list, ",") .. "]"; else value = object(value); end
		elseif value == unlimited then value = "null";
		elseif type(value) == "number" then value = ("%d"):format(value);
		else value = json.encode(value); end
		out[#out + 1] = json.encode(members[i]) .. ":" .. value;
	end
	return "{" .. table.concat(out, ",") .. "}";
end

local UNITS = { [""] = 0, K = 10, M = 20, G = 30, T = 40 };
local function parse(what, text)
	if text == "unlimited" then return unlimited end
	local digits, unit = tostring(text):match("^(%d+)([KMGT]?)$");
	if not digits or #digits > 1 and digits:sub(1, 1) == "0" or #digits > 16 then
		return nil, ("a limit is a size such as 500M or 5G, a number of bytes, or `unlimited`, not `%s`"):format(tostring(text));
	end
	local bytes = tonumber(digits) * 2 ^ UNITS[unit];
	if bytes >= 2 ^ 53 then return nil, "a limit this large is `unlimited`" end
	if what == "messages" and bytes < 1048576 then
		return nil, "a limit on messages is 1M or more: the oldest messages past it are deleted";
	end
	return math.tointeger(bytes);
end

local function show(user)
	local files, bytes = uploads(), 0;
	if files then
		local err;
		bytes, err = files.used(user .. "@" .. host);
		if not bytes then return nil, err end
	end
	local own, err = own_limits(user);
	if not own then return nil, err end
	local rest = { total = 0 };
	if measured then
		rest, err = usage(user);
		if not rest then return nil, err end
	end
	return object { "account", user .. "@" .. host;
		"uploads", { "limit", limit("uploads", user), "own", own.uploads ~= nil, "used", bytes };
		"messages", { "limit", limit("messages", user), "own", own.messages ~= nil, "used", rest.total } };
end

-- BYTES may be WHAT's limit: one on messages below what is there deletes
local function confirmed(user, what, bytes, word)
	if what ~= "messages" or word == "yes" or bytes == unlimited or not measured then return true end
	local u, err = usage(user);
	if not u then return nil, err end
	if u.total <= bytes then return true end
	return nil, ("%s@%s keeps %s, and a limit of %s DELETES the oldest messages past it within the hour, for good."
		.. " Nothing is changed; to do it, end the command with yes (quota.sh: --yes)"):format(user, host, human(u.total), human(bytes));
end

local function changed(user, what, bytes, limit_then, word)
	local ok, err = confirmed(user, what, limit_then, word);
	if not ok then return nil, err end
	ok, err = set_own(user, what, bytes);
	if not ok then return nil, err or "the limit cannot be written" end
	return show(user);
end

-- a command on an account, that exists unless GONE_TOO; what it returns is printed as it is
local function command(name, desc, args, f, gone_too)
	table.insert(args, 1, { name = "jid"; type = "string" });
	module:add_item("shell-command", {
		section = "quota"; section_desc = "Storage quota of the accounts";
		name = name; desc = desc; args = args; host_selector = "jid";
		handler = function (self, jid, ...)
			local user = jid_node(jid);
			if not user or not gone_too and not usermanager.user_exists(user, host) then return nil, "There is no account " .. tostring(jid) end
			local text, err = f(user, ...);
			if not text then return nil, err end
			self.session.print(text);
			return true, "done";
		end;
	});
end
local WHAT, WORD = { name = "what"; type = "string" }, { name = "yes"; type = "string"; optional = true };
local function known(what) return defaults[what] and true or nil, ("`uploads` or `messages`, not `%s`"):format(tostring(what)) end

command("get", "An account's limits and what it uses, as JSON", {}, show);
command("set", "Give an account a limit of its own: uploads or messages, a size (5G) or unlimited",
	{ WHAT, { name = "limit"; type = "string" }, WORD }, function (user, what, text, word)
		local ok, err = known(what);
		if not ok then return nil, err end
		local bytes;
		bytes, err = parse(what, text);
		if not bytes then return nil, err end
		return changed(user, what, bytes, bytes, word);
	end);
command("reset", "Give an account the default limit again: uploads or messages", { WHAT, WORD }, function (user, what, word)
	local ok, err = known(what);
	if not ok then return nil, err end
	return changed(user, what, nil, defaults[what], word);
end);
command("files", "An account's uploaded files by age; with DAYS those older, deleted with yes",
	{ { name = "days"; type = "string"; optional = true }, WORD }, function (user, days, word)
		local files, address = uploads(), user .. "@" .. host;
		if not files then return nil, "There is no upload service on " .. host .. " with account_quota in its modules_enabled" end
		if not days then
			local ages, err = files.ages(address);
			if not ages then return nil, err end
			local list = {};
			for i, age in ipairs(ages) do list[i] = object { "older_than_days", age[1], "files", age[2], "bytes", age[3] } end
			return object { "account", address, "files", { list = list } };
		end
		local n = tostring(days):match("^[1-9]%d?%d?%d?%d?$");
		if not n then return nil, ("a number of days, 1 or more, not `%s`"):format(tostring(days)) end
		local count, bytes = files.older(address, tonumber(n), word == "yes");
		if not count then return nil, bytes end
		return object { "account", address, "older_than_days", tonumber(n), "files", count, "bytes", bytes, "deleted", word == "yes" };
	end, true);   -- (the files of an account that is gone stay)
module:add_item("shell-command", {
	section = "quota"; section_desc = "Storage quota of the accounts";
	name = "list"; desc = "The accounts with limits of their own, and the gateways' files, as JSON";
	args = { { name = "host"; type = "string" } }; host_selector = "host";
	handler = function (self)
		local names, accounts, gateways = {}, {}, {};
		for user in own_store:users() do names[#names + 1] = user end
		table.sort(names);
		for i, user in ipairs(names) do
			local own, err = own_limits(user);
			if not own then return nil, err end
			local members = { "account", user .. "@" .. host };
			for _, what in ipairs { "uploads", "messages" } do
				if own[what] then members[#members + 1] = what; members[#members + 1] = own[what] end
			end
			accounts[i] = object(members);
		end
		local files = uploads();
		if files then
			local sums, err = files.others();
			if not sums then return nil, err end
			for i, sum in ipairs(sums) do gateways[i] = object { "address", sum[1], "files", sum[2], "bytes", sum[3] } end
		end
		self.session.print(object { "accounts", { list = accounts }, "gateways", { list = gateways } });
		return true, "done";
	end;
});
