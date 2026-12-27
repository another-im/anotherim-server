-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- The dump of a Prosody server (docs/migrate.md, "The dump"): XEP-0227, a
-- file an account, and beside it what XEP-0227 does not know, the rooms
-- first. By Prosody's own storage API: whatever the storage is, only read. A
-- command of prosodyctl (export-prosody.sh runs it), for a server that runs
-- or not:
--
--   prosodyctl mod_migrate_export DIR [HOST...]
--
-- Run again on the same DIR it writes the accounts and rooms anew, and of
-- the archives only the new messages.
module:set_global();

-- 13 has its libraries under prosody., older ones have not. There a file may be found by that
-- name all the same, and would be a second storagemanager beside the server's: what is loaded goes first
local function req(name)
	local loaded = package.loaded["prosody."..name] or package.loaded[name];
	if loaded then return loaded; end
	local ok, lib = pcall(require, "prosody."..name);
	if ok then return lib; end
	return require(name);
end
local st = req "util.stanza";
local jid = req "util.jid";
local base64 = req "util.encodings".base64.encode;
local datetime = req "util.datetime".datetime;
local json_decode = req "util.json".decode;
local utf8_valid = (req "util.encodings".utf8 or {}).valid or function () return true; end;
local storagemanager = req "core.storagemanager";
local configmanager = req "core.configmanager";
local new_events = req "util.events".new;
local lfs = require "lfs";
-- (password hashes and messages: for their owner alone, whatever Prosody has for its own files)
req "util.pposix".umask("077");

local FORMAT = 1;
local PART = 100000; -- archived messages in a file
local PAGE = 5000; -- read from the storage at a time
local MOD = 1000003; -- the sums of ids the report compares
local xmlns_pie, xmlns_xi = "urn:xmpp:pie:0", "http://www.w3.org/2001/XInclude";
local xmlns_pubsub = "http://jabber.org/protocol/pubsub";

-- ---- writing

-- JSON: a table made by A() is an array
local array_mt = {};
local function A(t) return setmetatable(t or {}, array_mt); end
local escapes = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" };
local function escape(c) return escapes[c] or ("\\u%04x"):format(c:byte()); end
local function sorted(t, wanted)
	local keys = {};
	for k in pairs(t) do if not wanted or type(k) == wanted then keys[#keys+1] = k; end end
	table.sort(keys);
	return keys;
end
local function encode(v)
	local t = type(v);
	if t == "string" then
		return '"'..v:gsub('[%c"\\]', escape)..'"';
	elseif t == "number" then
		return ("%.0f"):format(v);
	elseif t == "boolean" then
		return tostring(v);
	elseif t == "table" then
		local out = {};
		if getmetatable(v) == array_mt then
			for i = 1, #v do out[i] = encode(v[i]); end
			return "["..table.concat(out, ",").."]";
		end
		for i, k in ipairs(sorted(v)) do out[i] = encode(k)..":"..encode(v[k]); end
		return "{"..table.concat(out, ",").."}";
	end
	error("cannot encode a "..t);
end

-- text that is UTF-8 and has no character XML forbids
local function sound(text) return utf8_valid(text) and not text:find("[%z\1-\8\11\12\14-\31]"); end
-- the file name of a local part or a host: XEP-0227's, but for what a file
-- system or a URI minds
local function filename(name) return (name:gsub("[^%w._-]", function (c) return ("=%02X"):format(c:byte()); end)); end
local function quote(s) return "'"..s:gsub("'", "'\\''").."'"; end
local function sh(command)
	local ok, _, code = os.execute(command);
	if ok ~= true and ok ~= 0 then error("failed ("..tostring(code or ok).."): "..command); end
end

-- counts[host][kind], left[host][kind][reason]
local counts, left = {}, {};
local function count(host, kind, n)
	counts[host][kind] = (counts[host][kind] or 0) + (n or 1);
end
local function leave(host, kind, reason, n)
	left[host] = left[host] or {};
	left[host][kind] = left[host][kind] or {};
	left[host][kind][reason] = (left[host][kind][reason] or 0) + (n or 1);
end

-- own[host][store]: how much the storage has by itself (had) and how much of it was read or named as lost
-- (read); uncounted[host .. store]: a storage nobody can count by another way than by reading it
local own, uncounted = {}, {};

local dir;
-- a file, written beside and renamed when whole
local function create(name)
	local f = assert(io.open(dir.."/"..name..".part", "w"));
	return function (...) assert(f:write(...)); end, function ()
		assert(f:close());
		assert(os.rename(dir.."/"..name..".part", dir.."/"..name));
	end;
end
local function xml_file(name, el)
	local write, close = create(name);
	write("<?xml version='1.0' encoding='UTF-8'?>\n", tostring(el), "\n");
	close();
end
-- a file of JSON records, one a line
local function records(name)
	local write, close = create(name);
	return { close = close, put = function (host, record)
		record.host = host;
		local line = encode(record);
		if not utf8_valid(line) then return false; end
		write(line, "\n");
		return true;
	end };
end
local rooms_file, uploads_file, pubsub_file, extras_file;
local owners; -- owners.jsonl's records: every account and room, with the parts of its archive

-- ---- reading

-- (Prosody puts a storage that keeps nothing in the place of one it cannot
-- load: that would pass for a server without data)
local function open(host, store, typ)
	local kept = configmanager.get(host, "storage");
	if type(kept) == "table" then kept = kept[store]; end
	kept = kept or configmanager.get(host, "default_storage") or "internal";
	if kept == "none" or kept == "null" then -- as the operator wanted it: nothing is kept
		local function nothing() end
		return { get = nothing, users = function () return nothing; end, find = function () return nothing, 0; end };
	end
	local driver = storagemanager.get_driver(host, store);
	if not driver or driver.name == "null" then
		error(("Prosody cannot load the storage %q, where the configuration keeps %q of %s"):format(tostring(kept), store, host), 0);
	end
	return assert(storagemanager.open(host, store, typ));
end
local UNREAD = "the storage does not give it (damaged, or new since)";

-- ---- what the storage has, counted by another way than it is read by: a
-- database by a query of our own, files by their names and by the lines that begin
-- an entry. What Prosody's reading passes over in silence shows here.

local engines = {};
local function engine_of(host)
	if engines[host] ~= nil then return engines[host]; end
	engines[host] = false;
	local given, params = configmanager.get(host, "sql") or { driver = "SQLite3" }, {};
	for k, v in pairs(given) do params[k] = v; end
	if params.driver == "SQLite3" and params.database ~= ":memory:" then
		params.database = req "util.paths".resolve_relative_path(prosody.paths.data or ".", params.database or "prosody.sqlite");
	end
	local ok, lib = false, nil;
	if params.driver == "SQLite3" then ok, lib = pcall(req, "util.sqlite3"); end
	if not ok then ok, lib = pcall(req, "util.sql"); end
	if ok then
		local made, engine = pcall(function ()
			local e = lib:create_engine(params);
			assert(e:connect());
			return e;
		end);
		if made then engines[host] = engine; end
	end
	return engines[host];
end
-- one number, or with `each` what it is given for each row; nil when it cannot be asked
local function ask(host, each, sql, ...)
	local engine, args, n = engine_of(host), { ... }, 0;
	if not engine then return nil; end
	local ok, done = pcall(function ()
		return engine:transaction(function ()
			for row in engine:select(sql, (unpack or table.unpack)(args)) do
				if each then each(row[1]); else n = tonumber(row[1]); end
			end
		end);
	end);
	if not (ok and done) then return nil; end
	return n;
end
local function driver_of(host, store)
	local driver = storagemanager.get_driver(host, store:match("^pep_") and "pep_data"
		or store ~= "pubsub_nodes" and store:match("^pubsub_") and "pubsub_data" or store);
	return driver and driver.name;
end
-- how many entries an archive or a list of `owner` has; of a keyval store 1 or 0
local function own_count(host, store, archive, owner)
	local driver = driver_of(host, store);
	if driver == "sql" then
		return ask(host, nil, archive and [[SELECT COUNT(*) FROM "prosodyarchive" WHERE "host"=? AND "user"=? AND "store"=?]]
			or [[SELECT COUNT(DISTINCT "user") FROM "prosody" WHERE "host"=? AND "user"=? AND "store"=?]], host, owner or "", store);
	elseif driver == "internal" then
		local f = io.open(storagemanager.olddm.getpath(owner, host, store, archive and "list" or "dat"));
		if not f then return 0; end
		local n = 1;
		if archive then
			-- (a line that begins an entry, after one that ends one: a message's own lines are escaped)
			n = 0;
			local ended = true;
			for line in f:lines() do
				if ended and line:sub(1, 5) == "item(" then n = n + 1; end
				ended = line:sub(-2) == ");";
			end
		end
		f:close();
		return n;
	end
end
-- who has something in a keyval store, as names; nil when nobody can say
local function own_users(host, store)
	local names, driver = {}, driver_of(host, store);
	if driver == "sql" then
		return ask(host, function (name) names[name] = true; end, [[SELECT DISTINCT "user" FROM "prosody" WHERE "host"=? AND "store"=?]], host, store) and names;
	elseif driver == "internal" then
		local path = storagemanager.olddm.getpath("x", host, store, "dat"):match("^(.*)/");
		if lfs.attributes(path, "mode") ~= "directory" then return names; end
		for file in lfs.dir(path) do
			local name = file:match("^(.+)%.dat$");
			if name then names[storagemanager.olddm.path_decode(name)] = true; end
		end
		return names;
	end
end
-- what was read of it beside what it had before (`had`), and once more now if that is less, since the
-- server may run; `lost` was named already
local function settle(host, kind, store, archive, owner, had, read, lost)
	local name = store:gsub("^pep_.*", "pep items");
	if name ~= "pubsub_nodes" then name = name:gsub("^pubsub_.*", "pubsub items"); end
	if not had then uncounted[host.." "..name] = true; return; end
	if had > read + lost then had = math.min(had, own_count(host, store, archive, owner) or had); end
	if had > read + lost and lost > 0 then -- (of a storage that said it cannot give all: all that is missing is of that)
		leave(host, kind, UNREAD, had - read - lost);
		lost = had - read;
	end
	own[host] = own[host] or {};
	local o = own[host][name] or { had = 0, read = 0 };
	own[host][name] = o;
	o.had, o.read = o.had + had, o.read + math.min(had, read + lost);
end

-- a user's data in a keyval store: nil when there is none. What cannot be read is
-- counted as lost, as `kind` of `host`, and the second value is true; with no
-- kind it is an error
local function get(store, user, what, host, kind)
	local had = store.store and own_count(host, store.store, false, user);
	local ok, data, err = pcall(store.get, store, user);
	if store.store and kind then settle(host, kind, store.store, false, user, had, ok and data and 1 or 0, (not ok or data == false or data == nil and err) and 1 or 0); end
	if not ok then data, err = nil, data; end
	if data == false or data == nil and err then
		if not kind then error(("cannot read %s of %s: %s"):format(what, tostring(user), tostring(err)), 0); end
		io.stderr:write(("export-prosody: cannot read %s of an entry of %s: it is counted\n"):format(what, host));
		leave(host, kind, UNREAD);
		return nil, true;
	end
	return data;
end
local function stanza_of(x) return st.is_stanza(x) and x or st.deserialize(x); end

-- how many an archive has by its storage's own word, nil when it has none
-- (13's file storage tells it by the index of the file alone)
local function total_of(host, store, owner)
	local _, total = store:find(owner, { total = true, limit = 0 });
	local dm = storagemanager.olddm;
	if not tonumber(total) and dm.list_open and store.store then
		local list = dm.list_open(owner, host, store.store);
		if list then
			total = #list;
			if list.close then list:close(); end
		end
	end
	return tonumber(total);
end

-- every message of an archive after the one of the key `after`, oldest
-- first, a page at a time, until one is empty: Prosody's file storage ends at
-- an entry it cannot read as at the last one, and asked for what follows it
-- goes on, sometimes. What is lost still only total_of tells.
local function messages(store, owner, after)
	local iter, n, last = nil, nil, after;
	return function ()
		while true do
			if not iter then
				local it, err = store:find(owner, { after = last, limit = PAGE });
				if not it then
					-- (nothing there; or an entry that cannot be read hides the last one given)
					if err == "item-not-found" and (not last or n) then return nil; end
					error({ archive = err or "unreadable" });
				end
				iter, n = it, 0;
			end
			local key, stanza, when, with = iter();
			if key then
				if key == last then error({ archive = "two messages share the id "..key }); end
				n, last = n + 1, key;
				return key, stanza, when, with;
			end
			if n == 0 then return nil; end
			iter = nil;
		end
	end;
end

-- the same of a whole archive that is no message archive; `kind` is what it
-- counts as, and what the storage does not give is left out by name
local function entries(host, kind, store, owner)
	local had = store.store and own_count(host, store.store, true, owner);
	local iter, n = messages(store, owner), 0;
	return function ()
		local key, stanza, when, with = iter();
		if key then n = n + 1; return key, stanza, when, with; end
		local total = total_of(host, store, owner);
		if total and total > n then leave(host, kind, UNREAD, total - n); end
		if store.store then settle(host, kind, store.store, true, owner, had, n, total and math.max(0, total - n) or 0); end
	end;
end

-- ---- PEP and pubsub

-- the nodes of a user, or with user nil of a service; `defaults` where
-- Prosody keeps no option in the node
local function nodes_of(host, config_store, prefix, user, defaults)
	local nodes = {};
	local driver = storagemanager.get_driver(host, prefix == "pep_" and "pep_data" or prefix.."data");
	local kept = get(open(host, config_store), user, "the nodes", host, "pubsub_nodes") or {};
	for _, name in ipairs(sorted(kept, "string")) do
		local node = type(kept[name]) == "table" and kept[name] or {};
		local config = {};
		for k, v in pairs(defaults) do config[k] = v; end
		for k, v in pairs(node.config or {}) do config[k] = v; end
		local items = {};
		for id, payload, when, publisher in entries(host, "pubsub_items", assert(driver:open(prefix..name, "archive")), user) do
			if payload.name == "item" and payload.attr.xmlns == xmlns_pubsub then
				payload = payload.tags[1]; -- as some versions kept it
			end
			if payload then
				items[#items+1] = { id = id, stanza = payload, time = math.floor(when * 1e6), publisher = publisher };
			end
		end
		nodes[#nodes+1] = { node = name, config = config, affiliations = node.affiliations or {}, subscribers = node.subscribers or {}, items = items };
	end
	return nodes;
end

local function text_tag(el, name, text) el:tag(name):text(text):up(); end

local function config_form(config)
	local x = st.stanza("x", { xmlns = "jabber:x:data", type = "form" });
	x:tag("field", { var = "FORM_TYPE", type = "hidden" });
	text_tag(x, "value", xmlns_pubsub.."#node_config");
	x:up();
	for _, name in ipairs(sorted(config, "string")) do
		local values = config[name];
		if type(values) ~= "table" then values = { values }; end
		x:tag("field", { var = "pubsub#"..name });
		for _, value in ipairs(values) do
			if type(value) == "boolean" then value = value and "1" or "0"; end
			text_tag(x, "value", tostring(value));
		end
		x:up();
	end
	return x;
end

-- XEP-0227's two <pubsub/> of nodes, how many items, and the items' times,
-- for which it has no place
local function pubsub_elements(nodes)
	local owner = st.stanza("pubsub", { xmlns = xmlns_pubsub.."#owner" });
	local data = st.stanza("pubsub", { xmlns = xmlns_pubsub });
	local times, n = {}, 0;
	for _, node in ipairs(nodes) do
		owner:tag("configure", { node = node.node }):add_child(config_form(node.config)):up();
		local who = sorted(node.affiliations, "string");
		if #who > 0 then
			owner:tag("affiliations", { node = node.node });
			for _, j in ipairs(who) do owner:tag("affiliation", { jid = j, affiliation = node.affiliations[j] }):up(); end
			owner:up();
		end
		who = sorted(node.subscribers, "string");
		if #who > 0 then
			owner:tag("subscriptions", { node = node.node });
			for _, j in ipairs(who) do owner:tag("subscription", { jid = j, subscription = "subscribed" }):up(); end
			owner:up();
		end
		data:tag("items", { node = node.node });
		times[node.node] = A();
		for i, item in ipairs(node.items) do
			data:tag("item", { id = item.id, publisher = item.publisher }):add_child(item.stanza):up();
			times[node.node][i], n = item.time, n + 1;
		end
		data:up();
	end
	return owner, data, n, times;
end

-- ---- archives

local state; -- owners["host/store/owner"]: what the parts written so far hold of it, and where it goes on
local unsaved = 0;
local function save_state()
	local write, close = create("state.json");
	write(encode(state));
	close();
	unsaved = 0;
end

-- one message as XEP-0227 has it. The stamp's microseconds are the archive
-- id the message has on the target.
local function result(id, ts, stanza)
	local m = st.clone(stanza);
	m.attr.xmlns = "jabber:client";
	return tostring(st.stanza("result", { xmlns = "urn:xmpp:mam:2", id = id }):tag("forwarded", { xmlns = "urn:xmpp:forward:0" })
		:tag("delay", { xmlns = "urn:xmpp:delay",
			stamp = os.date("!%Y-%m-%dT%H:%M:%S", math.floor(ts / 1000000))..(".%06dZ"):format(ts % 1000000) }):up()
		:add_child(m):reset());
end

-- fills in the archive of a record of owners.jsonl: the parts there are, and new ones for what is new
local function export_archive(record, name, store)
	local host, owner = record.host, record.owner;
	local o = state.owners[name];
	local fresh = not o;
	local had = store.store and own_count(host, store.store, true, owner);
	local write, close, path, rows;
	local function start()
		-- (a part's name is not used twice: the import knows them by it)
		o = { seen = 0, n = 0, sum = 0, bytes = 0, ts = 0, max = 0, left = {}, parts = A(), made = o and o.made or 0 };
		state.owners[name] = o;
	end
	local function end_part()
		if not write then return; end
		write("</archive>\n");
		close();
		write = nil;
		o.parts[#o.parts+1] = path;
	end
	local function run()
		for key, stanza, when in messages(store, owner, o.last) do
			-- microseconds; a message of the same second as the one before (most
			-- storages keep seconds) one more than it
			local ts = math.floor(when * 1e6 + 0.5);
			if ts <= o.ts and o.ts - ts < 1e6 then ts = o.ts + 1; end
			o.ts, o.last, o.seen = ts, key, o.seen + 1;
			local why = stanza.name ~= "message" and "presence in the room's log";
			if record.hidden then -- the room added no address: one that is there is the sender's word
				stanza = st.clone(stanza):maptags(function (tag)
					if tag.name == "x" and tag.attr.xmlns == "http://jabber.org/protocol/muc#user" then return nil; end
					return tag;
				end);
			end
			local text = not why and result(key, ts, stanza);
			if text and not sound(text) then why = "not text XML can hold"; end
			if why then
				o.left[why] = (o.left[why] or 0) + 1;
			else
				if not write then
					o.made, rows = o.made + 1, 0;
					path = ("%s/%s.mam.%04d.xml"):format(filename(host), filename(owner), o.made);
					write, close = create(path);
					write("<?xml version='1.0' encoding='UTF-8'?>\n<archive xmlns='urn:xmpp:pie:0#mam'>\n");
				end
				write(text, "\n");
				o.n, o.sum, o.bytes, rows, unsaved = o.n + 1, o.sum + ts % MOD, o.bytes + #text, rows + 1, unsaved + 1;
				if ts > o.max then o.max = ts; end
				if rows >= PART then end_part(); save_state(); end
			end
		end
		end_part();
	end
	if fresh then start(); end
	local ok, err = pcall(run);
	-- the message the last run ended with is gone, or some before it are: the
	-- archive once more from the start
	local again = not ok and type(err) == "table" and not fresh;
	if not ok and not again and type(err) ~= "table" then
		error(("an archive of %s: %s"):format(host, tostring(err)), 0);
	end
	if not again and not fresh then
		local total = total_of(host, store, owner);
		if not total then
			total = 0;
			for _ in messages(store, owner) do total = total + 1; end
		end
		again = total < o.seen;
	end
	if again then
		end_part();
		start();
		ok, err = pcall(run);
		if not ok and type(err) ~= "table" then error(("an archive of %s: %s"):format(host, tostring(err)), 0); end
	end
	local lost = 0;
	if not ok and not total_of(host, store, owner) then leave(host, "messages", UNREAD); lost = 1; end
	end_part();
	local total = total_of(host, store, owner);
	if total and total > o.seen then leave(host, "messages", UNREAD, total - o.seen); lost = total - o.seen; end
	if store.store then settle(host, "messages", store.store, true, owner, had, o.seen, lost); end
	if unsaved >= PART then save_state(); end
	record.n, record.sum, record.bytes, record.parts, record.last = o.n, o.sum, o.bytes, o.parts, o.max;
	count(host, "messages", o.n);
	for why, n in pairs(o.left) do leave(host, "messages", why, n); end
end

local function include(el, href) el:tag("xi:include", { href = href }):up(); end

-- ---- an account

-- the block list, or a deny list of the old mod_privacy as mod_blocklist reads one
local function blocked(host, blocklist, privacy)
	if blocklist then return sorted(blocklist, "string"); end
	local list, out = privacy and privacy.lists and privacy.default and privacy.lists[privacy.default], {};
	for _, item in ipairs(list and list.items or {}) do
		local who = item.type == "jid" and item.action == "deny" and jid.prep(item.value);
		if who then out[who] = true; else leave(host, "blocklist", "a rule of an old privacy list that is no blocked address"); end
	end
	return sorted(out);
end

-- the vcard-temp of a user who has only the PEP one: the names and the avatar
-- of what Prosody would answer with
local function vcard_of_pep(nodes)
	local by = {};
	for _, node in ipairs(nodes) do
		local item = node.items[#node.items];
		by[node.node] = item and item.stanza;
	end
	local v4, nick, meta, data = by["urn:xmpp:vcard4"], by["http://jabber.org/protocol/nick"],
		by["urn:xmpp:avatar:metadata"], by["urn:xmpp:avatar:data"];
	local card, any = st.stanza("vCard", { xmlns = "vcard-temp" }), false;
	local function field(name, text)
		if text and text ~= "" then text_tag(card, name, text); any = true; end
	end
	local function v4text(name, sub) local el = v4 and v4:get_child(name); return el and el:get_child_text(sub or "text"); end
	field("FN", v4text("fn"));
	field("NICKNAME", v4text("nickname") or nick and nick:get_text());
	field("URL", v4text("url", "uri"));
	field("DESC", v4text("note"));
	local info = meta and meta:get_child("info");
	if info and data then
		card:tag("PHOTO");
		text_tag(card, "TYPE", info.attr.type or "image/png");
		text_tag(card, "BINVAL", data:get_text());
		card:up();
		any = true;
	end
	return any and card or nil;
end

local function base64_of_hex(hex) return base64((hex:gsub("%x%x", function (x) return string.char(tonumber(x, 16)); end))); end

local function export_accounts(host)
	local stores = {};
	for _, s in ipairs { "accounts", "roster", "vcard", "private", "blocklist", "privacy", "archive_prefs", "cloud_notify",
			"account_activity", "lastlog2", "lastlog" } do
		stores[s] = open(host, s);
	end
	local offline, archive = open(host, "offline", "archive"), open(host, "archive", "archive");
	local users, there = {}, stores.accounts.store and own_users(host, "accounts");
	for user in stores.accounts:users() do users[#users+1] = user; if there then there[user] = nil; end end
	table.sort(users);
	-- (whom the storage has and does not name)
	for _, user in ipairs(sorted(there or {}, "string")) do settle(host, "accounts", "accounts", false, user, 1, 0, 0); end
	for _, user in ipairs(users) do
		local el = st.stanza("user", { xmlns = xmlns_pie, ["xmlns:xi"] = xmlns_xi, name = user });
		local extra = { user = user }; -- what XEP-0227 has no place for
		local function put(kind, part, n)
			if n == 0 or not part then return; end
			if sound(tostring(part)) then
				el:add_direct_child(part);
				count(host, kind, n);
			else
				leave(host, kind, "not text XML can hold", n);
			end
		end

		local a, unread = get(stores.accounts, user, "the account", host, "accounts");
		a = a or {};
		if a.stored_key and a.server_key and a.salt and a.iteration_count then
			-- (which hash it is, password_hash, the store does not say: its length does)
			local scram = st.stanza("scram-credentials", { xmlns = xmlns_pie.."#scram", mechanism = #a.stored_key == 64 and "SCRAM-SHA-256" or "SCRAM-SHA-1" });
			text_tag(scram, "iter-count", ("%.0f"):format(a.iteration_count));
			text_tag(scram, "salt", base64(a.salt));
			text_tag(scram, "server-key", base64_of_hex(a.server_key));
			text_tag(scram, "stored-key", base64_of_hex(a.stored_key));
			put("accounts", scram);
		elseif a.password then
			el.attr.password = a.password;
			count(host, "accounts");
		elseif not unread then
			leave(host, "accounts", "no password kept: it signs in by other means, or not at all");
		end
		extra.disabled = a.disabled and true or nil;

		local roster, asking = get(stores.roster, user, "the roster", host, "roster") or {}, nil;
		if type(roster.pending) == "table" and type(roster.pending.subscription) ~= "string" then
			asking, roster.pending = roster.pending, nil; -- as versions before 0.10 kept them
		end
		local query, contacts = st.stanza("query", { xmlns = "jabber:iq:roster" }), 0;
		for _, contact in ipairs(sorted(roster, "string")) do
			local item = roster[contact];
			if type(item) == "table" and item.persist ~= false then
				query:tag("item", { jid = contact, name = item.name, subscription = item.subscription or "none", ask = item.ask,
					approved = item.approved and "true" or nil });
				for _, group in ipairs(sorted(item.groups or {}, "string")) do text_tag(query, "group", group); end
				query:up();
				contacts = contacts + 1;
			end
		end
		put("roster", query, contacts);
		for _, contact in ipairs(sorted(asking or roster[false] and roster[false].pending or {}, "string")) do
			put("roster", st.stanza("presence", { xmlns = "jabber:client", type = "subscribe", from = contact }));
		end

		local private, n = st.stanza("query", { xmlns = "jabber:iq:private" }), 0;
		local kept = get(stores.private, user, "private storage", host, "private") or {};
		for _, key in ipairs(sorted(kept, "string")) do
			if type(kept[key]) == "table" then private:add_child(stanza_of(kept[key])); n = n + 1; end
		end
		put("private", private, n);

		local who = blocked(host, get(stores.blocklist, user, "the block list", host, "blocklist"), get(stores.privacy, user, "privacy lists", host, "blocklist"));
		local lists = st.stanza("query", { xmlns = "jabber:iq:privacy" });
		lists:tag("default", { name = "Blocked contacts" }):up():tag("list", { name = "Blocked contacts" });
		for i, j in ipairs(who) do lists:tag("item", { type = "jid", value = j, action = "deny", order = tostring(i) }):up(); end
		put("blocklist", lists:reset(), #who);

		local waiting = st.stanza("offline-messages");
		n = 0;
		for _, stanza, when in entries(host, "offline", offline, user) do
			local m = st.clone(stanza);
			m.attr.xmlns = "jabber:client";
			m:tag("delay", { xmlns = "urn:xmpp:delay", from = host, stamp = datetime(when) }):up();
			waiting:add_child(m);
			n = n + 1;
		end
		put("offline", waiting, n);

		local nodes = nodes_of(host, "pep", "pep_", user, { access_model = "presence", max_items = 1,
			publish_model = "publishers", send_last_published_item = "on_sub_and_presence", persist_items = true });
		local vcard = get(stores.vcard, user, "the vCard", host, "vcard");
		put("vcard", vcard and stanza_of(vcard) or vcard_of_pep(nodes));
		if #nodes > 0 then
			local owner, data, items, times = pubsub_elements(nodes);
			put("pubsub_nodes", owner, #nodes);
			put("pubsub_items", data, items);
			extra.times = times;
		end

		local prefs = get(stores.archive_prefs, user, "archive preferences", host, "prefs");
		if prefs then
			extra.prefs = { default = prefs[false] == "roster" and "roster" or prefs[false] == false and "never" or "always",
				always = A(), never = A() };
			for _, j in ipairs(sorted(prefs, "string")) do
				local l = prefs[j] and extra.prefs.always or extra.prefs.never;
				l[#l+1] = j;
			end
			count(host, "prefs");
		end

		local last = (get(stores.account_activity, user, "the last activity", host, "last") or {}).timestamp
			or (get(stores.lastlog, user, "lastlog", host, "last") or {}).timestamp;
		for _, e in pairs(get(stores.lastlog2, user, "lastlog2", host, "last") or {}) do
			if type(e) == "table" and e.timestamp and e.timestamp > (last or 0) then last = e.timestamp; end
		end
		if last then extra.last = math.floor(last); count(host, "last"); end

		local push = get(stores.cloud_notify, user, "push registrations", host, "push") or {};
		for _, key in ipairs(sorted(push, "string")) do
			local p = push[key];
			if type(p) == "table" and p.jid then
				extra.push = extra.push or A();
				extra.push[#extra.push+1] = { jid = p.jid, node = p.node or "", form = p.options and tostring(stanza_of(p.options)) or nil,
					time = math.floor(p.timestamp or 0) };
				count(host, "push");
			end
		end
		if not extras_file.put(host, extra) then
			leave(host, "last", "not text XML can hold: disabled, archive preferences, last activity or push registrations of an account");
			extras_file.put(host, { user = user, disabled = extra.disabled, last = extra.last });
		end
		-- its archive, and the file at once: a server's worth of avatars is not kept in memory
		local o = { host = host, owner = user, room = false, contacts = contacts, file = filename(host).."/"..filename(user)..".xml" };
		owners[#owners+1] = o;
		export_archive(o, host.."/archive/"..user, archive);
		for _, part in ipairs(o.parts) do include(el, part:match("[^/]*$")); end
		xml_file(o.file, el);
	end
end

-- ---- rooms

-- Prosody's own reading of a switch: a word is taken for yes or no too
local function switch(own, host, name, default)
	local v = rawget(own, name);
	if v == nil then v = configmanager.get(host, name); end
	if v == true or v == "true" or v == "yes" or v == 1 then return true; end
	if v == false or v == "false" or v == "no" or v == 0 then return false; end
	return default;
end
-- mod_muc_mam's two: whether a room that says nothing of its history has one, and
-- whether every room has one, whatever it says; nothing without the module
local function history(host)
	local own = rawget(configmanager.getconfig(), host) or {};
	for _, name in pairs(rawget(own, "modules_enabled") or {}) do
		if name == "muc_mam" then return switch(own, host, "muc_log_by_default", true), switch(own, host, "muc_log_all_rooms", false); end
	end
	return false, false;
end

local function export_rooms(host)
	local by_default, all_rooms;
	-- the room's vCard: mod_vcard_muc's store, or mod_vcard's on the component
	local config, vcards, vcards2 = open(host, "config"), open(host, "vcard_muc"), open(host, "vcard");
	for _, room_jid in ipairs(sorted(get(open(host, "persistent"), nil, "the list of rooms") or {}, "string")) do
		local room = jid.split(room_jid);
		local c, gone = get(config, room, "the room", host, "rooms");
		if gone then -- counted
		elseif not c then
			leave(host, "rooms", "listed, but nothing stored");
		elseif not (c._data and c._data.persistent) then
			leave(host, "rooms", "not persistent");
		else
			local r = { room = room, config = {}, affiliations = {}, reasons = {}, nicks = {} };
			for k, v in pairs(c._data) do if type(v) ~= "table" and type(k) == "string" then r.config[k] = v; end end
			if by_default == nil then by_default, all_rooms = history(host); end
			if all_rooms or r.config.archiving == nil then r.config.archiving, r.archiving_default = all_rooms or by_default, true; end
			for who, what in pairs(c._affiliations or c) do
				if type(what) == "string" and type(who) == "string" and who:sub(1, 1) ~= "_" and who ~= "jid" then r.affiliations[who] = what; end
			end
			for who, d in pairs(c._affiliation_data or {}) do
				if type(d) == "table" then
					r.nicks[who] = d.reserved_nickname;
					r.reasons[who] = type(d.reason) == "string" and d.reason or nil;
				end
			end
			local vcard = get(vcards, room, "the room's vCard", host, "rooms") or get(vcards2, room, "the room's vCard", host, "rooms");
			r.vcard = vcard and tostring(stanza_of(vcard)) or nil;
			if rooms_file.put(host, r) then
				count(host, "rooms");
				owners[#owners+1] = { host = host, owner = room, room = true, hidden = c._data.whois ~= "anyone" };
			else
				leave(host, "rooms", "not UTF-8");
			end
		end
	end
end

-- ---- the archives of a host

local function export_archives(host, store_name, first)
	local store = open(host, store_name, "archive");
	local known, prefix = {}, host.."/"..store_name.."/";
	for i = first, #owners do
		known[owners[i].owner] = true;
		if not owners[i].parts then export_archive(owners[i], prefix..owners[i].owner, store); end
	end
	if store.users then
		for owner in store:users() do
			if not known[owner] then
				leave(host, "archives", store_name == "muc_log" and "of a room that is no more" or "of an account that is no more");
			end
		end
	end
	for name in pairs(state.owners) do
		if name:sub(1, #prefix) == prefix and not known[name:sub(#prefix + 1)] then state.owners[name] = nil; end
	end
end

-- ---- uploads

local function export_uploads(host)
	for slot, request, when, uploader in entries(host, "uploads", open(host, "uploads", "archive"), nil) do
		local path = storagemanager.olddm.getpath(slot, host, "http_file_share", "bin");
		local size = lfs.attributes(path, "size");
		if not size then
			leave(host, "uploads", "no file (expired, or never sent)");
		elseif uploads_file.put(host, { slot = slot, name = request.attr.filename, size = size,
				type = request.attr["content-type"], time = math.floor(when), uploader = uploader, path = path }) then
			count(host, "uploads");
		else
			leave(host, "uploads", "not text XML can hold");
		end
	end
end

-- ---- the command

-- where a host's accounts are, when they are not Prosody's own
local function foreign(host)
	local provider = configmanager.get(host, "authentication") or "internal_hashed";
	return not provider:match("^internal_") and provider ~= "anonymous" and provider or nil;
end

-- inspect: what there is and what cannot come along, in numbers
local function inspect(config, hosts)
	print("Prosody "..tostring(prosody.version or ""));
	for _, host in ipairs(sorted(hosts)) do
		local component = config[host].component_module;
		prosody.hosts[host].events = new_events();
		storagemanager.initialize_host(host);
		local function number(store)
			local n = 0;
			for _ in open(host, store):users() do n = n + 1; end
			return n;
		end
		if not component then
			local anonymous = configmanager.get(host, "authentication") == "anonymous";
			print(("domain %s: %d accounts"):format(host, anonymous and 0 or number("accounts")));
		elseif component == "muc" then
			local n = 0;
			for _ in pairs(get(open(host, "persistent"), nil, "the list of rooms") or {}) do n = n + 1; end
			print(("  address %s: %d rooms"):format(host, n));
		elseif component == "http_file_share" or component == "pubsub" then
			print(("  address %s (%s)"):format(host, component));
		else
			print(("not moved, it runs beside or in Prosody: %s (%s)"):format(host, component));
		end
		local storage = configmanager.get(host, "storage") or configmanager.get(host, "default_storage") or "internal";
		if type(storage) == "table" then
			local all = {};
			for store, driver in pairs(storage) do all[#all+1] = tostring(store).." "..tostring(driver); end
			table.sort(all); storage = table.concat(all, ", ");
		end
		if not component then
			local sql = configmanager.get(host, "sql");
			print("  kept in: "..tostring(storage)..(tostring(storage):find("sql") and sql and " ("..tostring(sql.driver)..")" or ""));
		end
	end
	print("not moved: sessions, tokens, invitations, roles");
end


local function export_host(host, component, main)
	counts[host] = {};
	-- prosodyctl's hosts share one set of events, by which a storage driver
	-- loaded for one host would become every initialized host's
	prosody.hosts[host].events = new_events();
	storagemanager.initialize_host(host);
	sh("mkdir -p "..quote(dir.."/"..filename(host)));
	local first = #owners + 1;
	if not component then
		export_accounts(host);
		export_archives(host, "archive", first);
		local el = st.stanza("host", { xmlns = xmlns_pie, ["xmlns:xi"] = xmlns_xi, jid = host });
		for i = first, #owners do
			include(el, owners[i].file);
		end
		xml_file(filename(host)..".xml", el);
		include(main, filename(host)..".xml");
		return "accounts";
	elseif component == "muc" then
		export_rooms(host);
		export_archives(host, "muc_log", first);
		return "rooms";
	elseif component == "pubsub" then
		local nodes = nodes_of(host, "pubsub_nodes", "pubsub_", nil, { access_model = "open", max_items = 20,
			publish_model = "publishers", send_last_published_item = "never", persist_items = true });
		if #nodes > 0 then
			local owner, data, items, times = pubsub_elements(nodes);
			if pubsub_file.put(host, { owner = tostring(owner), data = tostring(data), times = times }) then
				count(host, "pubsub_nodes", #nodes);
				count(host, "pubsub_items", items);
			else
				leave(host, "pubsub_nodes", "not text XML can hold", #nodes);
			end
		end
		return "pubsub";
	elseif component == "http_file_share" then
		export_uploads(host);
		return "uploads";
	end
	leave(host, "component", "of the module "..component);
	return "none";
end

function module.command(arg)
	dir = arg[1];
	if not dir or dir:sub(1, 1) == "-" then
		print("prosodyctl mod_migrate_export DIR [HOST...]: the dump of this server (or these hosts) into DIR");
		return 2;
	end
	local config, hosts = configmanager.getconfig(), {};
	for i = 2, #arg do
		if arg[i] == "*" or not rawget(config, arg[i]) then error("not a host of this server: "..arg[i], 0); end
		hosts[arg[i]] = true;
	end
	if #arg == 1 then
		for host in pairs(config) do if host ~= "*" then hosts[host] = true; end end
		-- (the localhost a package's configuration comes with is nobody's domain)
		if hosts.localhost and next(hosts, next(hosts)) and not config.localhost.component_module and not foreign("localhost") then
			prosody.hosts.localhost.events = new_events();
			storagemanager.initialize_host("localhost");
			if not open("localhost", "accounts"):users()() then
				hosts.localhost = nil;
				print("localhost has no account and is left out (name the hosts to take it)");
			end
		end
	end
	if not next(hosts) then error("the configuration names no host: nothing to export (CONFIG=... says where Prosody's configuration is)", 0); end
	local refused = false;
	if dir == "inspect" then inspect(config, hosts); end
	for _, host in ipairs(sorted(hosts)) do
		if not config[host].component_module and foreign(host) then
			io.stderr:write(("NOT POSSIBLE: the accounts of %s are not kept by Prosody itself (authentication = %q): their passwords cannot be brought along\n"):format(host, foreign(host)));
			refused = true;
		end
	end
	if refused then io.stderr:write("export-prosody: nothing was copied\n"); return 1; end
	if dir == "inspect" then print("it can be moved"); return 0; end
	sh("mkdir -p "..quote(dir).." && chmod 700 "..quote(dir).." && rm -f "..quote(dir.."/manifest.json").." "..quote(dir.."/SHA256SUMS"));
	local f = io.open(dir.."/state.json");
	state = f and assert(json_decode(f:read("*a"))) or { owners = {} };
	if f then f:close(); end
	for _, o in pairs(state.owners) do A(o.parts); end

	rooms_file, uploads_file, pubsub_file, extras_file = records("rooms.jsonl"), records("uploads.jsonl"), records("pubsub.jsonl"), records("extras.jsonl");
	owners = {};
	local main = st.stanza("server-data", { xmlns = xmlns_pie, ["xmlns:xi"] = xmlns_xi });
	local kinds = {};
	for _, host in ipairs(sorted(hosts)) do
		kinds[host] = export_host(host, config[host].component_module, main);
		print(("%s: %s"):format(host, encode(counts[host])));
	end
	xml_file("server-data.xml", main);
	for _, file in ipairs { rooms_file, uploads_file, pubsub_file, extras_file } do file.close(); end
	local list, used = records("owners.jsonl"), {};
	for _, o in ipairs(owners) do
		for _, part in ipairs(o.parts) do used[part] = true; end
		if o.file then used[o.file] = true; end
		o.hidden = nil;
		list.put(o.host, o);
	end
	list.close();
	save_state();
	-- files of a run that broke off, or of what is no more
	for host in pairs(hosts) do
		local d = filename(host).."/";
		for file in lfs.dir(dir.."/"..d) do
			if file:match("%.part$") or file:match("%.xml$") and not used[d..file] then assert(os.remove(dir.."/"..d..file)); end
		end
	end
	local write, close = create("manifest.json");
	write(encode { format = FORMAT, from = "Prosody "..tostring(prosody.version or ""), time = os.time(), hosts = kinds, counts = counts, left = left,
		own = own, uncounted = A(sorted(uncounted)) }, "\n");
	close();
	sh("cd "..quote(dir).." && find . -path ./files -prune -o -type f ! -name 'SHA256SUMS*' ! -name state.json -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS.part && mv SHA256SUMS.part SHA256SUMS");
	for _, host in ipairs(sorted(own)) do
		for _, store in ipairs(sorted(own[host])) do
			local o = own[host][store];
			if o.read < o.had then io.stderr:write(("LOOK: the storage of %s has %d in %s, and %d of them were read. The import will stop at that\n"):format(host, o.had, store, o.read)); end
		end
	end
	print("done: "..dir);
	local from = {};
	for _, host in ipairs(sorted(hosts)) do
		if (counts[host] or {}).uploads then
			from[#from+1] = quote(prosody.paths.data.."/./"..storagemanager.olddm.getpath("x", host, "http_file_share", "bin"):match("([^/]+/[^/]+)/[^/]+$"));
		end
	end
	if from[1] then print(("the files people sent, beside it: rsync -aR --delete %s %s"):format(table.concat(from, " "), quote(dir.."/files/"))); end
	return 0;
end
