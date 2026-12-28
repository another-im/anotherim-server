-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- One storage quota per account over what the server keeps for it, as
-- anotherim-server's ejabberd has it (ejabberd/modules/mod_account_quota,
-- its README says why so): PEP (the vCard and the avatar are there),
-- private storage, offline messages and the message archive, in bytes of
-- what is stored. And another for the files it sent, on an upload service
-- that names this module too (uploads.lib.lua).
--
-- * Every hour an account whose archive is past account_quota (134217728,
--   128 MiB) loses its oldest archived messages until the archive is within it,
--   and the same for what waits in the offline store and is not archived. Each
--   is held to the limit by itself: no history goes to make room for anything
--   else. Nothing else is deleted. When the archive takes 80 and 95 per
--   cent of it, the person is told (told.lib.lua).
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
--   prosodyctl shell quota set ann@<domain> files 5G
--   prosodyctl shell quota set ann@<domain> messages 64M yes
--   prosodyctl shell quota reset ann@<domain> files        (all: both)
--   prosodyctl shell quota list <domain>
--   prosodyctl shell quota files ann@<domain> [DAYS [yes]]
--
-- `uploads` is what `files` was called in 202612.1 and .2, and is in the
-- storage still: understood, and beside it in the JSON, until 2027.02.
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
local told = module:require "told";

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

-- for the upload service (uploads.lib.lua): USER's own limit on files, nil when it
-- has none, false when that cannot be read; and whether the storage answers for USER
function own_files(user)
	local own = own_limits(user);
	if not own then return false end
	return own.uploads;
end
function answers(user)
	local stored, err = own_store:get(user);
	return stored ~= nil or not err;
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
	if not u then return 0, 0 end
	local most, messages, bytes = own.messages or defaults.messages, 0, 0;
	for store, kept_now in pairs { archive = u.mam, offline = u.offline } do
		local over = kept_now - most;
		while over > 0 do
			local page = rows([[SELECT "sort_id", OCTET_LENGTH("value") FROM "prosodyarchive"
				WHERE "host"=? AND "user"=? AND "store"=? ORDER BY "sort_id" LIMIT ]] .. PAGE, host, user, store);
			if not page or #page == 0 then break end
			local last;
			for _, row in ipairs(page) do
				last = row[1];
				over, messages, bytes = over - tonumber(row[2]), messages + 1, bytes + tonumber(row[2]);
				if over <= 0 then break end
			end
			local e = engine();
			if not e:transaction(function ()
				e:delete([[DELETE FROM "prosodyarchive" WHERE "host"=? AND "user"=? AND "store"=? AND "sort_id"<=?]],
					host, user, store, last);
			end) then break end
		end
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
	-- who may be over, or has to be told, and who was
	local users, seen = {}, {};
	local function add(user) if not seen[user] then users[#users + 1] = user; seen[user] = true end end
	if least ~= unlimited then
		for _, row in ipairs(rows([[SELECT DISTINCT "user" FROM (SELECT "user", "store" FROM "prosodyarchive" WHERE "host"=?
			AND "store" IN ('archive', 'offline') AND "user"<>'' GROUP BY "user", "store"
			HAVING SUM(OCTET_LENGTH("value"))>=?) AS x]], host, least * 4 // 5) or {}) do add(row[1]) end
	end
	for _, user in ipairs(told.users()) do add(user) end
	local accounts, messages, bytes = 0, 0, 0;
	for _, user in ipairs(users) do
		local own, u = own_limits(user), usage(user);
		if own and u and usermanager.user_exists(user, host) then told.tell(user, u.mam, own.messages or defaults.messages) end
		local m, b = trim(user);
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
		if name ~= host and quota and rawget(quota, "accounts_of") == host then return quota end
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
	-- with other programs that have files of the account, files is the sum and its parts
	local most, is_own = limit("uploads", user), own.uploads ~= nil;
	local others, sum;
	if files and files.board then others, sum = files.board.others(user .. "@" .. host) end
	local all = { "limit", most, "own", is_own, "used", bytes + (sum or 0) };
	if others then
		all[7], all[8] = "chats", bytes;
		for _, other in ipairs(others) do all[#all + 1] = other[1]; all[#all + 1] = other[2] end
	end
	return object { "account", user .. "@" .. host;
		"files", all;
		"messages", { "limit", limit("messages", user), "own", own.messages ~= nil, "used", rest.total };
		"uploads", { "limit", most, "own", is_own, "used", bytes } };
end

-- BYTES may be WHAT's limit: one on messages below what is there deletes
local function confirmed(user, what, bytes, word)
	if what ~= "messages" or word == "yes" or bytes == unlimited or not measured then return true end
	local u, err = usage(user);
	if not u then return nil, err end
	local most = math.max(u.mam, u.offline);
	if most <= bytes then return true end
	return nil, ("%s@%s keeps %s, and a limit of %s DELETES the oldest messages past it within the hour, for good."
		.. " Nothing is changed; to do it, end the command with yes (quota.sh: --yes)"):format(user, host, human(most), human(bytes));
end

-- other programs that keep its files are told its limit
local function told(user)
	local files = uploads();
	if files then files.told(user .. "@" .. host) end
end

local function changed(user, what, bytes, limit_then, word)
	local ok, err = confirmed(user, what, limit_then, word);
	if not ok then return nil, err end
	ok, err = set_own(user, what, bytes);
	if not ok then return nil, err or "the limit cannot be written" end
	told(user);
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
-- the storage's word for WHAT
local function known(what)
	if what == "files" then return "uploads" end
	return defaults[what] and what or nil, ("`files` or `messages`, not `%s`"):format(tostring(what));
end

command("get", "An account's limits and what it uses, as JSON", {}, show);
command("set", "Give an account a limit of its own: files or messages, a size (5G) or unlimited",
	{ WHAT, { name = "limit"; type = "string" }, WORD }, function (user, what, text, word)
		local err, bytes;
		what, err = known(what);
		if not what then return nil, err end
		bytes, err = parse(what, text);
		if not bytes then return nil, err end
		return changed(user, what, bytes, bytes, word);
	end);
command("reset", "Give an account the default limit again: files, messages or all", { WHAT, WORD }, function (user, what, word)
	local ok, err;
	if what == "all" then   -- one refused for the messages changes nothing
		ok, err = confirmed(user, "messages", defaults.messages, word);
		if ok then ok, err = set_own(user, "uploads", nil) end
		if not ok then return nil, err or "the limit cannot be written" end
		what = "messages";
	end
	what, err = known(what);
	if not what then return nil, err end
	return changed(user, what, nil, defaults[what], word);
end);
-- of an ADDRESS, or nobody's; LEAST: the days that may be asked for
local function its_files(address, least, days, word)
	local files = uploads();
	if not files then return nil, "There is no upload service on " .. host .. " with account_quota in its modules_enabled" end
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
local DAYS = { name = "days"; type = "string"; optional = true };
command("files", "An account's uploaded files by age; with DAYS those older, deleted with yes; a deleted one's too, 0 for all, until its name is freed",
	{ DAYS, WORD }, function (user, ...)
		return its_files(user .. "@" .. host, usermanager.user_exists(user, host) and 1 or 0, ...);
	end, true);
module:add_item("shell-command", {
	section = "quota"; section_desc = "Storage quota of the accounts";
	name = "nobodys_files"; desc = "The same for files whose account's name was freed";
	args = { { name = "host"; type = "string" }, DAYS, WORD }; host_selector = "host";
	handler = function (self, _, ...)
		local text, err = its_files(nil, 1, ...);
		if not text then return nil, err end
		self.session.print(text);
		return true, "done";
	end;
});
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
			for _, word in ipairs { "files", "messages", "uploads" } do
				local limit = own[known(word)];
				if limit then members[#members + 1] = word; members[#members + 1] = limit end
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
