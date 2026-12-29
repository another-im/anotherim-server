-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- One storage quota per account over what the server keeps for it, as
-- anotherim-server's ejabberd has it (ejabberd/modules/mod_account_quota,
-- its DESIGN.md says why so): PEP (the vCard and the avatar are there),
-- private storage, offline messages and the message archive, in bytes of
-- what is stored. The files it sent are mod_upload_quota's; with that module
-- on the domain too the commands here have both.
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
--
-- An account's own limit comes before the option's. It is kept in this
-- host's storage (the store account_quota), goes with the account, and is
-- read and changed while Prosody runs, in the words and the JSON all of
-- anotherim-server's servers have:
--
--   prosodyctl shell quota get ann@<domain>
--   prosodyctl shell quota set ann@<domain> files 5G
--   prosodyctl shell quota set ann@<domain> messages 64M yes
--   prosodyctl shell quota reset ann@<domain> files        (all: both)
--   prosodyctl shell quota list <domain>
--
-- `uploads` is what `files` was called in 202612.1 and .2, and is in the
-- storage still: understood, and beside it in the JSON, until 2027.02.
--
-- The last word yes: a limit on messages below what is there, which deletes
-- the oldest within the hour, is set. `quota usage ann@<domain>`,
-- `quota trim <domain>`: the messages by their parts, and the hourly work now.
--
-- It needs storage = "sql" on PostgreSQL or SQLite (3.43 on):
-- it asks mod_storage_sql's own tables; with another it says so and does
-- nothing.
if _VERSION < "Lua 5.3" then
	error("mod_account_quota needs Lua 5.3 or later, and this Prosody runs on " .. _VERSION, 0);
end
if module:get_host_type() == "component" then
	-- until 202612.8 this module had the files too, on the upload service (understood until 2027.02)
	module:log("warn", "the files' quota is mod_upload_quota now: name upload_quota in this service's modules_enabled in place of account_quota");
	module:depends("upload_quota");
	module:depends("upload_content");
	if module:get_option_boolean("upload_delete", false) then module:depends("upload_delete") end
	return;
end

local jid_node = require "prosody.util.jid".node;
local jid_host = require "prosody.util.jid".host;
local jid_resource = require "prosody.util.jid".resource;
local st = require "prosody.util.stanza";
local usermanager = require "prosody.core.usermanager";
local human = module:require "human";
local lib = module:require "limits";
local object = lib.object;
local told = module:require "told";

local host = module.host;
local unlimited = math.huge;
local PAGE = 500;

---------------------------------------------------------------------------
-- The limits
---------------------------------------------------------------------------
local default = lib.option("account_quota", 134217728, 1);
local own, own_store = lib.own "messages";

-- USER's limit: its own, else the option's (also when the storage does not
-- say; nothing is deleted on that: trim)
local function limit(user)
	local bytes, err = own.get(user);
	if bytes == false then module:log("warn", "The limit of %s@%s cannot be read, the default holds: %s", user, host, err) end
	return bytes or default;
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

local measured = false;   -- whether the quota can be

do
	module:open_store("archive", "archive");   -- opens the connection, if SQL it is
	local ok, err = rows([[SELECT OCTET_LENGTH('x')]]);
	if ok then
		measured = true;
		module:log("info", "ready: %s bytes an account", default == unlimited and "unlimited" or ("%d"):format(default));
	else
		module:log("error", "does nothing, no account is limited: it needs storage = \"sql\" on PostgreSQL or SQLite 3.43 (%s)", tostring(err));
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
	local limit = limit(user);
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
	local mine, err = own.get(user);
	if mine == false then   -- it may be one that says more: nothing is deleted
		module:log("warn", "The archive of %s@%s is not trimmed, its limit cannot be read: %s", user, host, err);
		return 0, 0;
	end
	local u = usage(user);
	if not u then return 0, 0 end
	local most, messages, bytes = mine or default, 0, 0;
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
	local least = default;
	for user in own_store:users() do
		local mine = own.get(user);
		if mine and mine < least then least = mine end
	end
	-- who may be over, or has to be told, and who was
	local users, seen = {}, {};
	local function add(user) if not seen[user] then users[#users + 1] = user; seen[user] = true end end
	if least ~= unlimited then
		for _, row in ipairs(rows([[SELECT DISTINCT "user" FROM (SELECT "user", "store" FROM "prosodyarchive" WHERE "host"=?
			AND "store" IN ('archive', 'offline') AND "user"<>'' GROUP BY "user", "store"
			HAVING SUM(OCTET_LENGTH("value"))>=?) AS x]], host, math.floor(least * 4 / 5)) or {}) do add(row[1]) end
	end
	for _, user in ipairs(told.users()) do add(user) end
	local accounts, messages, bytes = 0, 0, 0;
	for _, user in ipairs(users) do
		local mine, u = own.get(user), usage(user);
		if mine ~= false and u and usermanager.user_exists(user, host) then told.tell(user, u.mam, mine or default) end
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
		local bytes = limit(jid_node(jid));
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
-- the files' quota on this domain (mod_upload_quota), when it is here
local function files_quota()
	return prosody.hosts[host].modules.upload_quota;
end

local function show(user)
	local members, err = { "account", user .. "@" .. host };
	local quota, all, ours = files_quota(), nil, nil;
	if quota then
		all, ours = quota.shown(user);
		if not all then return nil, ours end
		members[3], members[4] = "files", all;
	end
	local mine;
	mine, err = own.get(user);
	if mine == false then return nil, err end
	local rest = { total = 0 };
	if measured then
		rest, err = usage(user);
		if not rest then return nil, err end
	end
	members[#members + 1] = "messages";
	members[#members + 1] = { "limit", mine or default, "own", mine ~= nil, "used", rest.total };
	if ours then members[7], members[8] = "uploads", ours end
	return object(members);
end

-- BYTES may be the limit on messages: one below what is there deletes
local function confirmed(user, bytes, word)
	if word == "yes" or bytes == unlimited or not measured then return true end
	local u, err = usage(user);
	if not u then return nil, err end
	local most = math.max(u.mam, u.offline);
	if most <= bytes then return true end
	return nil, ("%s@%s keeps %s, and a limit of %s DELETES the oldest messages past it within the hour, for good."
		.. " Nothing is changed; to do it, end the command with yes (quota.sh: --yes)"):format(user, host, human(most), human(bytes));
end

-- WHAT's limit is TEXT's from now on, or without it the default
local function change(user, what, text, word)
	local ok, err;
	if what == "files" or what == "uploads" then
		local quota = files_quota();
		if not quota then return nil, "The limit on files is mod_upload_quota's, which is not on " .. host end
		ok, err = quota.set_limit(user, text);
	elseif what == "messages" then
		local bytes;
		if text then
			bytes, err = lib.parse(text);
			if not bytes then return nil, err end
			if bytes < 1048576 then return nil, "a limit on messages is 1M or more: the oldest messages past it are deleted" end
		end
		ok, err = confirmed(user, bytes or default, word);
		if ok then ok, err = own.set(user, bytes) end
	else
		return nil, ("`files` or `messages`, not `%s`"):format(tostring(what));
	end
	if not ok then return nil, err end
	return true;
end

-- a command on an account that exists; what it returns is printed as it is
local function command(name, desc, args, f)
	table.insert(args, 1, { name = "jid"; type = "string" });
	module:add_item("shell-command", {
		section = "quota"; section_desc = "Storage quota of the accounts";
		name = name; desc = desc; args = args; host_selector = "jid";
		handler = function (self, jid, ...)
			local user = jid_node(jid);
			if not user or not usermanager.user_exists(user, host) then return nil, "There is no account " .. tostring(jid) end
			local ok, text, err = true, nil, nil;
			if f then ok, err = f(user, ...) end
			if ok then text, err = show(user) end
			if not text then return nil, err end
			self.session.print(text);
			return true, "done";
		end;
	});
end
local WHAT, WORD = { name = "what"; type = "string" }, { name = "yes"; type = "string"; optional = true };

command("get", "An account's limits and what it uses, as JSON", {});
command("set", "Give an account a limit of its own: files or messages, a size (5G) or unlimited",
	{ WHAT, { name = "limit"; type = "string" }, WORD }, change);
command("reset", "Give an account the default limit again: files, messages or all", { WHAT, WORD }, function (user, what, word)
	if what ~= "all" then return change(user, what, nil, word) end
	-- one refused for the messages changes nothing
	local ok, err = confirmed(user, default, word);
	if ok and files_quota() then ok, err = change(user, "files") end
	if not ok then return nil, err end
	return change(user, "messages", nil, "yes");
end);
module:add_item("shell-command", {
	section = "quota"; section_desc = "Storage quota of the accounts";
	name = "list"; desc = "The accounts with limits of their own, and the gateways' files, as JSON";
	args = { { name = "host"; type = "string" } }; host_selector = "host";
	handler = function (self)
		local names, accounts, gateways = {}, {}, {};
		for user in own_store:users() do names[#names + 1] = user end
		table.sort(names);
		for i, user in ipairs(names) do
			local stored, err = own_store:get(user);
			if not stored and err then return nil, err end
			local members = { "account", user .. "@" .. host };
			for _, word in ipairs { "files", "messages", "uploads" } do
				local bytes = stored and stored[word == "files" and "uploads" or word];
				if bytes then members[#members + 1] = word; members[#members + 1] = bytes == -1 and unlimited or bytes end
			end
			accounts[i] = object(members);
		end
		local quota = files_quota();
		local files = quota and quota.service();
		if files then
			local sums, err = files.others();
			if not sums then return nil, err end
			for i, sum in ipairs(sums) do gateways[i] = object { "address", sum[1], "files", sum[2], "bytes", sum[3] } end
		end
		self.session.print(object { "accounts", { list = accounts }, "gateways", { list = gateways } });
		return true, "done";
	end;
});
