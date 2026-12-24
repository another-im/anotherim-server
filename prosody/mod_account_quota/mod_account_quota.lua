-- Copyright (C) 2026 Paavel A. SPDX-License-Identifier: MIT
-- One storage quota per account over what the server keeps for it, as
-- anotherim-server's ejabberd has it (ejabberd/modules/mod_account_quota,
-- its README says why so): PEP (the vCard and the avatar are there),
-- private storage, offline messages and the message archive, in bytes of
-- what is stored. Uploads are not in it (http_file_share_daily_quota).
--
-- * Every hour an account past account_quota (134217728, 128 MiB) loses its
--   oldest archived messages until it is within it; nothing else is deleted.
-- * A PEP publish that would take what cannot be trimmed (PEP and private
--   storage) past it is refused, resource-constraint, unless it does not
--   grow the account.
--
-- With storage = "sql" on PostgreSQL or SQLite (3.43 on) alone: it asks
-- mod_storage_sql's own tables; with another it says so and does nothing. `prosodyctl shell quota usage ann@<domain>`, `quota trim <domain>`.
local jid_node = require "prosody.util.jid".node;
local jid_host = require "prosody.util.jid".host;
local jid_resource = require "prosody.util.jid".resource;
local st = require "prosody.util.stanza";

local host = module.host;
local limit = module:get_option_integer("account_quota", 134217728, 1);
local PAGE = 500;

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

do
	module:open_store("archive", "archive");   -- opens the connection, if SQL it is
	local ok, err = rows([[SELECT OCTET_LENGTH('x')]]);
	if not ok then
		module:log("error", "does nothing, no account is limited: it needs storage = \"sql\" on PostgreSQL or SQLite 3.43 (%s)", tostring(err));
		return;
	end
	module:log("info", "ready: %d bytes an account", limit);
end

---------------------------------------------------------------------------
-- A publish
---------------------------------------------------------------------------
-- What an account keeps, by our count: the storage's when asked, and every
-- publish since on top, replaced and retracted items too, so never less
-- than the truth. Only past the limit is the storage asked again.
local kept = require "prosody.util.cache".new(1000);

-- the event mod_pep takes, before it
module:hook("iq/bare/http://jabber.org/protocol/pubsub:pubsub", function (event)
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
end, 10);

---------------------------------------------------------------------------
-- The archive trimmed
---------------------------------------------------------------------------
local function trim(user)
	local u = usage(user);
	local over, messages, bytes = u and u.total - limit or 0, 0, 0;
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
	-- the archive and the rest by account, in one pass; who may be over
	local big = rows([[SELECT "user" FROM (
		SELECT "user", OCTET_LENGTH("value") AS n FROM "prosodyarchive" WHERE "host"=?
			AND ("store" IN ('archive', 'offline') OR "store" LIKE 'pep!_%' ESCAPE '!')
		UNION ALL SELECT "user", OCTET_LENGTH("value") FROM "prosody" WHERE "host"=? AND "store"='private') AS x
		WHERE "user"<>'' GROUP BY "user" HAVING SUM(n)>?]], host, host, limit) or {};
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
		return true, ("limit %d"):format(limit);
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
