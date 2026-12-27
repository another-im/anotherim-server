-- Made-up data for a Prosody of the migration's rig (tests/migrate.sh), put
-- through Prosody's own storage API in the shapes its modules keep:
--
--   prosodyctl mod_migrate_fill DOMAIN BIG [OTHER...]
--
-- OTHER: a domain of another source, whose people are in contact with these.
-- DOMAIN's accounts, conference.DOMAIN's rooms, upload.DOMAIN's files; BIG:
-- how many messages the large archive has. What is awkward on purpose is
-- said where it is made.
module:set_global();
-- (as mod_migrate_export.lua has it)
local function req(name)
	local loaded = package.loaded["prosody."..name] or package.loaded[name];
	if loaded then return loaded; end
	local ok, lib = pcall(require, "prosody."..name);
	return ok and lib or require(name);
end
local st = req "util.stanza";
local storagemanager = req "core.storagemanager";
local usermanager = req "core.usermanager";

local T0 = 1700000000;

-- --many DOMAIN N [NAME]: many1@ to manyN@, password pw, each in contact with the next, and NAME
local function many(D, n, one)
	prosody.hosts[D].events = req "util.events".new();
	storagemanager.initialize_host(D);
	usermanager.initialize_host(D);
	local roster, archive = assert(storagemanager.open(D, "roster")), assert(storagemanager.open(D, "archive", "archive"));
	if one then assert(usermanager.create_user(one, "pw", D)); end
	for i = 1, n do
		local u, o = "many"..i, "many"..(i % n + 1).."@"..D;
		assert(usermanager.create_user(u, "pw", D));
		assert(roster:set(u, { [false] = { version = 1, pending = {} }, [o] = { subscription = "both", groups = {} } }));
		assert(archive:append(u, nil, st.message({ from = o.."/p", to = u.."@"..D, type = "chat" }, "good morning"), T0 + i, o));
	end
	print("filled "..n.." of "..D);
	return 0;
end

function module.command(arg)
	if arg[1] == "--many" then return many(arg[2], tonumber(arg[3]), arg[4]); end
	local D, BIG = arg[1], tonumber(arg[2] or "0");
	local MUC, UP, QUIET = "conference."..D, "upload."..D, "quiet."..D;
	for _, host in ipairs { D, MUC, UP, QUIET } do
		prosody.hosts[host].events = req "util.events".new(); -- not shared, as under prosodyctl
		storagemanager.initialize_host(host);
	end
	usermanager.initialize_host(D);
	local function open(host, store, typ) return assert(storagemanager.open(host, store, typ)); end
	local function set(host, store, user, data) assert(open(host, store):set(user, data)); end

	-- the same local part as an account of the other domains; non-ASCII; an
	-- escaped JID (XEP-0106: "d'artagnan"); one who is not moved; a disabled one;
	-- a name that sounds like rights; one that is trouble in SQL
	for _, u in ipairs { "ann", "юля", "d\\27artagnan", "per%cent_\\5c", "bob", "gone", "banned", "idle", "admin" } do
		assert(usermanager.create_user(u, "pw-"..u.."-"..D, D));
	end
	local accounts = open(D, "accounts");
	-- one nobody can sign in to, with a history
	set(D, "accounts", "hollow", { created = T0 }); -- (SQL keeps no row of an empty one)
	local b = accounts:get("banned"); b.disabled = true; assert(accounts:set("banned", b));

	local anns = {
		[false] = { version = 7, pending = { ["stranger@far.example"] = true } };
		["bob@"..D] = { name = "Bob & <Co> \"q\"", subscription = "both", groups = { ["Работа"] = true, Friends = true } };
		["юля@"..D] = { subscription = "to", ask = "subscribe", groups = {} };
		["gone@"..D] = { name = "Gone", subscription = "both", groups = {} };
		["d\\27artagnan@"..D] = { subscription = "from", approved = true, groups = {} };
		["asked@far.example"] = { subscription = "none", ask = "subscribe", groups = {} };
	};
	local bobs = { [false] = { version = 1, pending = {} }; ["ann@"..D] = { subscription = "both", groups = {} } };
	for i = 3, #arg do
		anns["bob@"..arg[i]] = { name = "Bob of "..arg[i], subscription = "both", groups = {} };
		bobs["ann@"..arg[i]] = { subscription = "both", groups = {} };
	end
	set(D, "roster", "ann", anns);
	set(D, "roster", "bob", bobs);

	set(D, "private", "ann", { ["storage:storage:bookmarks"] = st.preserialize(st.stanza("storage", { xmlns = "storage:bookmarks" })
		:tag("conference", { jid = "open@"..MUC, name = "Open", autojoin = "true" }):tag("nick"):text("Ann"):up():up()),
		["odd:urn:it's \\ 100% \"odd\""] = st.preserialize(st.stanza("odd", { xmlns = "urn:it's \\ 100% \"odd\"" })) });
	set(D, "blocklist", "ann", { [false] = { created = T0 }, ["spam@far.example"] = true, ["evil.example"] = true });
	set(D, "privacy", "bob", { default = "bl", lists = { bl = { name = "bl", items = {
		{ type = "jid", value = "old@far.example", action = "deny", order = 1 } } } } });
	set(D, "archive_prefs", "bob", { [false] = "roster", ["ann@"..D] = true, ["noise@far.example"] = false });
	set(D, "account_activity", "ann", { timestamp = T0 + 5000 });
	set(D, "vcard", "bob", st.preserialize(st.stanza("vCard", { xmlns = "vcard-temp" }):tag("FN"):text("Боб Bob"):up()));
	set(D, "cloud_notify", "ann", { ["push.far.example<n1"] = { jid = "push.far.example", node = "n1", timestamp = T0,
		options = st.preserialize(st.stanza("x", { xmlns = "jabber:x:data", type = "submit" })
			:tag("field", { var = "secret" }):tag("value"):text("s1"):up():up()) } });

	local archive = open(D, "archive", "archive");
	local said_n = 0;
	local function said(owner, from, to, body, when, extra)
		said_n = said_n + 1;
		local m = st.message({ from = from, to = to, type = "chat", id = "m"..said_n }, body);
		if extra then extra(m); end
		local with = (from:match("^[^/]*") == owner.."@"..D) and to:match("^[^/]*") or from:match("^[^/]*");
		return (assert(archive:append(owner, nil, m, when, with)));
	end
	-- five messages of one second, whose order only the storage keeps
	for i = 1, 5 do said("ann", "ann@"..D.."/phone", "bob@"..D, "one second "..i, T0); end
	local read = said("ann", "bob@"..D.."/pc", "ann@"..D, "строка\nс \"кавычками\" & <тегом> \\ 😀", T0 + 10);
	said("ann", "ann@"..D.."/phone", "gone@"..D, "to one who is not moved", T0 + 20);
	said("ann", "ann@"..D.."/phone", "ann@"..D, "a note to myself", T0 + 30);
	said("bob", "ann@"..D.."/phone", "bob@"..D, "hello bob", T0 + 40, function (m)
		m:tag("origin-id", { xmlns = "urn:xmpp:sid:0", id = "o1" }):up(); end);
	for i = 3, #arg do
		said("ann", "ann@"..D.."/phone", "bob@"..arg[i], "before the move, to "..arg[i], T0 + 45);
		said("bob", "ann@"..arg[i].."/phone", "bob@"..D, "before the move, to "..D, T0 + 45);
	end
	-- of an account that is no more
	said("deleted", "ann@"..D.."/phone", "deleted@"..D, "nobody's", T0 + 50);
	said("hollow", "ann@"..D.."/phone", "hollow@"..D, "for nobody else", T0 + 60);
	-- a large one
	for i = 1, BIG do said("idle", "ann@"..D.."/phone", "idle@"..D, "message "..i, T0 + 100 + math.floor(i / 3)); end

	-- PEP: OMEMO's list open to all, bookmarks for the owner alone, a node
	-- with no configuration kept (the default: presence), one with a member,
	-- a read position that names an archive id
	local pep = storagemanager.get_driver(D, "pep_data");
	local function node(user, name, config, items, affiliations)
		assert(open(D, "pep", "map"):set(user, name, config and { name = name, config = config, subscribers = {},
			affiliations = affiliations or {} } or true));
		local a = assert(pep:open("pep_"..name, "archive"));
		for i, it in ipairs(items) do assert(a:append(user, it[1], it[2], T0 + i, user.."@"..D)); end
	end
	node("ann", "eu.siacs.conversations.axolotl.devicelist", { access_model = "open", max_items = 1 },
		{ { "current", st.stanza("list", { xmlns = "eu.siacs.conversations.axolotl" }):tag("device", { id = "31337" }):up() } });
	node("ann", "eu.siacs.conversations.axolotl.bundles:31337", { access_model = "open", max_items = 1 },
		{ { "current", st.stanza("bundle", { xmlns = "eu.siacs.conversations.axolotl" }):tag("identityKey"):text("QUJD"):up() } });
	node("ann", "urn:xmpp:bookmarks:1", { access_model = "whitelist", max_items = "max", persist_items = true,
			send_last_published_item = "never" },
		{ { "open@"..MUC, st.stanza("conference", { xmlns = "urn:xmpp:bookmarks:1", autojoin = "true", name = "Open" })
			:tag("extensions"):tag("notify", { xmlns = "urn:xmpp:notification-settings:1" }):tag("on-mention"):up():up():up() },
			{ "members@"..MUC, st.stanza("conference", { xmlns = "urn:xmpp:bookmarks:1", name = "Члены" }) } });
	node("ann", "http://jabber.org/protocol/nick", nil, { { "nick1", st.stanza("nick", { xmlns = "http://jabber.org/protocol/nick" }):text("Аня") } });
	node("ann", "urn:example:shared", { access_model = "whitelist", max_items = 10 },
		{ { "a", st.stanza("e", { xmlns = "urn:example:e" }) } }, { ["bob@"..D] = "member", ["spam@far.example"] = "outcast" });
	node("ann", "it's \\ 100% \"odd\"", { access_model = "whitelist", max_items = 10 }, { { "i'd \\ %s \"", st.stanza("e", { xmlns = "urn:example:e" }) } });
	node("ann", "urn:xmpp:mds:displayed:0", { access_model = "whitelist", max_items = "max" },
		{ { "bob@"..D, st.stanza("displayed", { xmlns = "urn:xmpp:mds:displayed:0" })
			:tag("stanza-id", { xmlns = "urn:xmpp:sid:0", by = "ann@"..D, id = read }):up() } });

	local offline = open(D, "offline", "archive");
	for i = 1, 3 do
		assert(offline:append("bob", nil, st.message({ from = "ann@"..D.."/phone", to = "bob@"..D, type = "chat", id = "off"..i },
			"waiting "..i), T0 + 60 + i, ""));
	end

	-- rooms: an open one that shows addresses, a hidden members-only one with
	-- a ban, one whose owner is not moved, one that is not persistent
	local log = open(MUC, "muc_log", "archive");
	local function room(name, data, affiliations, more)
		local jid = name.."@"..MUC;
		assert(open(MUC, "persistent", "map"):set(nil, jid, true));
		local c = { _jid = jid, _data = data, _affiliation_data = more or {} };
		for who, what in pairs(affiliations) do c[who] = what; end
		set(MUC, "config", name, c);
	end
	local function spoke(name, nick, body, when, extra)
		local m = st.message({ from = name.."@"..MUC.."/"..nick, type = "groupchat", id = "r"..when }, body);
		if extra then extra(m); end
		return (assert(log:append(name, nil, m, when, "message<groupchat")));
	end
	local affiliations = { ["ann@"..D] = "owner", ["bob@"..D] = "admin" };
	for i = 3, #arg do affiliations["bob@"..arg[i]] = "member"; end
	room("open", { name = "Открытая", description = "A & B", persistent = true, whois = "anyone", changesubject = true,
		subject = "Тема", subject_from = "open@"..MUC.."/Ann", language = "ru", occupant_id_salt = "salt" },
		affiliations, { ["ann@"..D] = { reserved_nickname = "Анна" } });
	set(MUC, "vcard_muc", "open", st.preserialize(st.stanza("vCard", { xmlns = "vcard-temp" }):tag("FN"):text("room"):up()));
	room("members", { hidden = true, members_only = true, persistent = true, moderated = true, password = "pass<w>",
		allow_member_invites = true, allow_pm = "moderators" },
		{ ["ann@"..D] = "owner", ["bob@"..D] = "member", ["banned@"..D] = "outcast", ["evil.example"] = "outcast" },
		{ ["banned@"..D] = { reason = "spam & lies" } });
	room("orphan", { persistent = true, archiving = false }, { ["gone@"..D] = "owner", ["bob@"..D] = "member" });
	-- a name that differs in its letters' size alone, as only the storage can hold it
	room("Open", { persistent = true, name = "another" }, { ["bob@"..D] = "owner" });
	-- a second address, whose rooms keep no history unless they say so
	assert(open(QUIET, "persistent", "map"):set(nil, "still@"..QUIET, true));
	set(QUIET, "config", "still", { _jid = "still@"..QUIET, _data = { persistent = true, name = "Still" }, _affiliation_data = {}, ["ann@"..D] = "owner" });
	room("passing", { persistent = false }, { ["ann@"..D] = "owner" });
	local first = spoke("open", "Ann", "first in the room", T0 + 1, function (m)
		m:tag("x", { xmlns = "http://jabber.org/protocol/muc#user" }):tag("item", { affiliation = "owner", jid = "ann@"..D }):up():up(); end);
	spoke("open", "Bob", "a reply", T0 + 2, function (m)
		m:tag("reply", { xmlns = "urn:xmpp:reply:0", id = first, to = "open@"..MUC.."/Ann" }):up(); end);
	assert(log:append("open", nil, st.presence({ from = "open@"..MUC.."/Bob" }), T0 + 3, "presence"));
	spoke("open", "Bob", nil, T0 + 4, function (m)
		m:tag("reactions", { xmlns = "urn:xmpp:reactions:0", id = first }):tag("reaction"):text("👍"):up():up(); end);
	spoke("members", "Ann", "secret", T0 + 5);

	-- files: one with a name to escape, one whose upload never came
	local dm = storagemanager.olddm;
	local uploads = open(UP, "uploads", "archive");
	local function upload(name, body, size, who)
		local id = assert(uploads:append(nil, nil, st.stanza("request", { xmlns = "urn:xmpp:http:upload:0", filename = name,
			size = tostring(size), ["content-type"] = "text/plain" }), T0, who.."@"..D));
		if body then
			local f = assert(io.open(dm.getpath(id, UP, "http_file_share", "bin", true), "w"));
			f:write(body);
			f:close();
		end
	end
	upload("a file ü.txt", "the uploaded file\n", 18, "ann");
	upload("missing.txt", nil, 1, "bob");
	print("filled "..D);
	return 0;
end
