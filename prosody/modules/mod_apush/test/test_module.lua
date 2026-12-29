-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_apush.lua itself against Prosody's own util libraries, the server
-- around it a stub: what a registration, a stanza or a session does is seen
-- as the summary mod_cloud_notify would publish, opened with the device's
-- key. No network, no clock (tests/prosody.sh has those).
--   lua5.4 test_module.lua DIR [FROM TO] (the seeds of the random days, 1 60) (in the Prosody image, whose build runs it)
local dir = arg[1] or "..";
package.path = dir .. "/?.lib.lua;/usr/share/lua/5.4/?.lua;" .. package.path;
package.cpath = "/usr/lib/x86_64-linux-gnu/lua/5.4/?.so;" .. package.cpath;

local failed, ran = 0, 0;
local function eq(name, got, want)
	ran = ran + 1;
	if got ~= want then
		failed = failed + 1;
		print("FAIL " .. name .. "\n  got  " .. tostring(got) .. "\n  want " .. tostring(want));
	else
		print("ok   " .. name);
	end
end

---------------------------------------------------------------------------
-- The server
---------------------------------------------------------------------------
local clock = 1800000000.5;
package.loaded["prosody.util.time"] = { now = function () return clock end, monotonic = function () return clock end };
package.loaded["prosody.util.watchdog"] = { new = function () return { cancel = function () end } end };
local roster = {};
package.loaded["prosody.core.rostermanager"] = { load_roster = function () return roster end };

local st = require "prosody.util.stanza";
local xml = require "prosody.util.xml";
local json = require "prosody.util.json";
local base64 = require "prosody.util.encodings".base64;
local datetime = require "prosody.util.datetime";
local real_seal = require "apush_seal";

local HOST, ME = "home.test", "ann@home.test";
local stores, hooks, timers, pings, box_keys = {}, {}, {}, {}, 0;
-- box_keys: how often the X25519 pair is made (seal: before box_to was)
local seal_lib = setmetatable({}, { __index = function (_, k)
	if k ~= "box_to" and k ~= "seal" then return real_seal[k] end
	return real_seal[k] and function (...) box_keys = box_keys + 1; return real_seal[k](...) end;
end });

local module = { host = HOST, _log = function () end };
local options = {};
local function option(_, name, default)
	if options[name] ~= nil then return options[name] end
	return default;
end
module.get_option_number, module.get_option_boolean = option, option;
function module:get_option_inherited_set() return require "prosody.util.set".new { "smacks" } end
function module:depends() end
local logged, errors = {}, {};   -- errors: a hook that failed, which the module logs and goes on from
function module:log(level, text, ...)
	table.insert(logged, (text:format(...)));
	if level == "error" then table.insert(errors, logged[#logged]) end
end
function module:add_feature() end
function module:require() return seal_lib end
function module:open_store(name)
	stores[name] = stores[name] or {};
	local s = stores[name];
	return { get = function (_, user) return s[user or "<host>"] end,
		set = function (_, user, data) s[user or "<host>"] = data; return true end };
end
function module:hook(name, f) hooks[name] = hooks[name] or {}; table.insert(hooks[name], f) end
function module:hook_global(name, f) module:hook(name, f) end
local wrappers = {};
function module:wrap_event(name, f) wrappers[name] = f end
function module:add_timer(delay, f) table.insert(timers, { at = clock + delay, f = f }) end
local function fire(name, event)
	for _, f in ipairs(hooks[name] or {}) do
		local r = f(event);
		if r ~= nil then return r end
	end
end
function module:fire_event(name, event) return fire(name, event) end
local sessions = {};
local prosody = { hosts = { [HOST] = { sessions = { ann = { sessions = sessions } }, modules = {} } } };

local env = setmetatable({ module = module, prosody = prosody }, { __index = _G });
local function load_module() assert(loadfile(dir .. "/mod_apush.lua", "t", env))() end
load_module();

-- the clock on by s, what is due run
local function pass(s)
	clock = clock + s;
	local due = timers;
	timers = {};
	for _, t in ipairs(due) do
		if t.at <= clock then
			local again = t.f();   -- a number: once more, that many seconds on
			if again then table.insert(timers, { at = clock + again, f = t.f }) end
		else
			table.insert(timers, t);
		end
	end
end

---------------------------------------------------------------------------
-- A device
---------------------------------------------------------------------------
local DEV = ("\1"):rep(32);
local PUB = base64.encode(real_seal.public_key(DEV));

local function session_at(resource)
	local s = { username = "ann", host = HOST, resource = resource, full_jid = ME .. "/" .. resource, type = "c2s",
		log = function () end, sent = {} };
	s.send = function (x) table.insert(s.sent, x) end;
	return s;
end

-- What the enable leaves: push_info, or nil and the error's text.
local function register(session, node, key)
	local form = st.stanza("x", { xmlns = "jabber:x:data", type = "submit" });
	for var, v in pairs { apushEncryptionPublicKey = key, apushCalls = "also", apushRead = "1" } do
		form:tag("field", { var = var }):text_tag("value", v):up();
	end
	local iq = st.iq({ type = "set", id = "e", from = session.full_jid })
		:tag("enable", { xmlns = "urn:xmpp:push:0" }):add_child(form):reset();
	local info = { jid = "push.test", node = node };
	if fire("cloud_notify/registration", { origin = session, stanza = iq, push_info = info }) == false then
		local _, _, text = session.sent[#session.sent]:get_error();
		return nil, text;
	end
	session.push_identifier, session.push_settings = "push.test<" .. node, info;
	stores.cloud_notify = stores.cloud_notify or {};
	stores.cloud_notify.ann = stores.cloud_notify.ann or {};
	stores.cloud_notify.ann[session.push_identifier] = info;
	return info;
end

-- The push mod_cloud_notify would publish for a stanza: its summary, or nil
-- and why not; and the form's fields.
local publishes = 0;
local function push(info, stanza, username)
	publishes = publishes + 1;
	local event = { username = username or "ann", push_info = info, original_stanza = stanza,
		notification_stanza = st.iq({ type = "set", id = "p" .. publishes, to = info.jid }),
		notification_payload = st.stanza("notification", { xmlns = "urn:xmpp:push:0" }) };
	if fire("cloud_notify/push", event) then return nil, event.reason end
	local form = event.notification_payload:get_child("x", "jabber:x:data");
	local fields = {};
	for f in form:childtags("field") do fields[f.attr.var] = f:get_child_text("value") end
	local sealed = fields.apushEncrypted;
	local plain = sealed and real_seal.open(DEV, base64.decode(sealed));
	return plain and json.decode(plain) or {}, nil, fields, plain;
end
hooks["cloud-notify-ping"] = { function (event)
	for _, info in pairs(event.push_services) do local s = push(info, nil); if s then table.insert(pings, s) end end
end };

local ids = 0;
local function msg(from, inner, attrs)
	ids = ids + 1;
	attrs = attrs or {};
	local m = st.message({ from = from, to = attrs.to or ME, type = attrs.type or "chat", id = attrs.id or "m" .. ids });
	for _, el in ipairs(assert(xml.parse("<x xmlns='jabber:client'>" .. (inner or "<body>hi</body>") .. "</x>")).tags) do
		if el.attr.xmlns == "jabber:client" then el.attr.xmlns = nil end
		m:add_child(el);
	end
	return m;
end
local function reads(resource, chat)   -- another device of ann's reads chat
	fire("pre-message/bare", { origin = session_at(resource),
		stanza = msg(nil, "<displayed xmlns='urn:xmpp:chat-markers:0' id='x'/>", { to = chat }) });
end

local phone = session_at("phone");
local info = register(phone, "tok", PUB);

---------------------------------------------------------------------------
-- The seal (H1)
---------------------------------------------------------------------------
eq("a message is a push with its sender", push(info, msg("bob@x.test/r")).chat, "bob@x.test");
for i = 1, 9 do push(info, msg("bob" .. i .. "@x.test/r")) end
eq("ten senders' pushes to one device: one box key", box_keys, 1);
eq("no user's name in the collapse secret's store", stores.apush_state.collapse, nil);
eq("the collapse secret is the host's", type((stores.apush_state["<host>"] or {}).secret), "string");
local info0, why0 = register(session_at("bad"), "low", base64.encode(("\0"):rep(32)));
eq("a key of low order is refused", info0 == nil and why0 or "accepted", "apushEncryptionPublicKey is a point of low order");

---------------------------------------------------------------------------
-- What a sender chooses (M1, M3)
---------------------------------------------------------------------------
local NICK = "<body>hi</body><nick xmlns='http://jabber.org/protocol/nick'>%s</nick>";
local long = ("я"):rep(200);
local s = push(info, msg("c1@x.test/r", NICK:format(long) .. "<stanza-id xmlns='urn:xmpp:sid:0' by='" .. ME
	.. "' id='" .. ("a"):rep(129) .. "'/>", { id = ("i"):rep(129) }));
eq("a long nick is cut to 128 characters", s.claimed, ("я"):rep(128));
eq("an id over 128 bytes is left out", s.id, nil);
eq("an archive id over 128 bytes too", s.archive_id, nil);
s = push(info, msg("c2@x.test/r", NICK:format("Cee"), { id = ("i"):rep(128) }));
eq("a stranger's nick is claimed, the name is the address", s.name .. " " .. s.claimed, "c2@x.test Cee");
eq("an id of 128 bytes stays", s.id, ("i"):rep(128));
roster["c3@x.test"] = { name = "\xff\xfe" };
eq("a name that is no UTF-8 is left out", push(info, msg("c3@x.test/r")).name, "c3@x.test");
eq("nothing unseen in an address", push(info, msg("\u{2067}moc\u{2069}@x.test/r")).name, "moc@x.test");
roster["c8@x.test"] = { name = "Cat" };
s = push(info, msg("c8@x.test/r", NICK:format("Mom")));
eq("a contact's name is the roster's, whatever they claim", s.name .. " " .. tostring(s.claimed), "Cat nil");
s = push(info, msg("c9@x.test/r", NICK:format("\u{200F} Mom\n\u{202E}(wo\u{200B}rk)\u{2069}\u{85}")));
eq("a name is one line, nothing unseen in it", s.claimed, "Mom (work)");
s = push(info, msg(("c"):rep(200) .. "@x.test/r", NICK:format("\u{2066}")));
eq("a long address keeps its domain; a nick with nothing to see is none", s.name .. " " .. tostring(s.claimed),
	("c"):rep(120) .. "…@x.test nil");
s = push(info, msg("room@muc.test/" .. ("n"):rep(200), nil, { type = "groupchat" }));
eq("a room nick is cut", s.nick, ("n"):rep(128));
local PROPOSE = "<propose xmlns='urn:xmpp:jingle-message:0' id='%s'>%s</propose>";
local function described(media) return "<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='" .. media .. "'/>" end
s = push(info, msg("c4@x.test/r", PROPOSE:format(("p"):rep(129), described "video" .. described "audio" .. described(("z"):rep(4000)))));
eq("a call's long id is left out", s.kind == "call" and s.id, nil);
eq("its media are audio and video alone", table.concat(s.media, " "), "audio video");
s = push(info, msg("c4@x.test/r", PROPOSE:format("p", described "audio") .. "<nick xmlns='http://jabber.org/protocol/nick'>Mom</nick>"));
eq("a stranger's call: the address, and what they claim", s.name .. " " .. tostring(s.claimed), "c4@x.test Mom");

-- The worst of everything at once: apushd leaves out an envelope past 3072
-- characters.
local QUOTE = "\"";      -- two bytes in JSON, the most a character XML allows takes
local function long_ids(n)
	return "<stanza-id xmlns='urn:xmpp:sid:0' by='" .. ME .. "' id='" .. n .. QUOTE:rep(127) .. "'/>";
end
local function check_fit(what, stanza, kind, chat)
	local s, why, fields = push(info, stanza);
	eq(what .. ": its envelope fits", s and #fields.apushEncrypted <= 3072 or why or #fields.apushEncrypted, true);
	eq(what .. ": and is a " .. kind, s and s.kind, kind);
	eq(what .. ": of its chat", s and s.chat, chat);
	return s;
end
local domain = (("x"):rep(60) .. "."):rep(4) .. "test";
local contact = ("b"):rep(1000) .. "@" .. domain;
roster[contact] = { name = ("😀"):rep(128) };
check_fit("a long JID, name and ids", msg(contact .. "/r", "<body>hi</body>" .. long_ids(1), { id = QUOTE:rep(128) }), "message", contact);
check_fit("a call of one", msg(contact .. "/r", PROPOSE:format(QUOTE:rep(128), described "audio" .. described "video")), "call", contact);
check_fit("a room and nick as long as a JID can be", msg(("r"):rep(1023) .. "@muc.test/" .. ("n"):rep(1023),
	"<body>hi</body>" .. long_ids(2), { type = "groupchat", id = QUOTE:rep(128) }), "message", ("r"):rep(1023) .. "@muc.test");
check_fit("a private message there", msg(("r"):rep(1023) .. "@" .. domain .. "/" .. ("n"):rep(1023),
	"<body>hi</body><x xmlns='http://jabber.org/protocol/muc#user'/>"), "wake", nil);
s = check_fit("four-byte characters", msg("c6@x.test/r", NICK:format(("😀"):rep(200)), { id = ("i"):rep(128) }), "message", "c6@x.test");
eq("and nothing left out that fits", s.claimed .. s.id, ("😀"):rep(128) .. ("i"):rep(128));

local MUC_USER = "<body>hi</body><x xmlns='http://jabber.org/protocol/muc#user'/>";
local ok, r = pcall(push, info, msg("gw.test/res", MUC_USER));
eq("a message of a domain's resource with muc#user is its chat", ok and r.chat or r, "gw.test/res");
ok, r = pcall(push, info, msg("room@muc.test/Bob", MUC_USER));
eq("a room's private message is room/nick", ok and r.chat or r, "room@muc.test/Bob");
local CARBON = "<received xmlns='urn:xmpp:carbons:2'><forwarded xmlns='urn:xmpp:forward:0'>"
	.. "<message xmlns='jabber:client' type='chat' from='%s'>%s</message></forwarded></received>";
for _, from in ipairs { "@/", "a@@b/c" } do
	local why;
	ok, r, why = pcall(push, info, msg(ME .. "/evil", CARBON:format(from, MUC_USER)));
	eq("a carbon of a message from " .. from .. " is nothing", ok and r == nil and why or r, "apush: nothing to wake for");
end
eq("a carbon of a message is the message", push(info, msg(ME, CARBON:format("c5@x.test/r", "<body>hi</body>"))).chat, "c5@x.test");

---------------------------------------------------------------------------
-- When a message came (L7)
---------------------------------------------------------------------------
local DELAY = "<body>hi</body><delay xmlns='urn:xmpp:delay' from='%s' stamp='%s'/>";
reads("desktop", "d1@x.test");
clock = clock + 200;   -- past the grace period
local before = datetime.datetime(math.floor(clock) - 3600);
s, r = push(info, msg("d1@x.test/r", DELAY:format("gateway.test", before)));
eq("a sender's old <delay/> is no arrival before the read", s and s.chat or r, "d1@x.test");
reads("desktop", "d2@x.test");
clock = clock + 200;
s, r = push(info, msg("d2@x.test/r", DELAY:format(ME, before)));
eq("mod_smacks' own mark is", s == nil and r, "apush: read or written on a device of the account since it came");

---------------------------------------------------------------------------
-- A registration mod_cloud_notify dropped (L2)
---------------------------------------------------------------------------
local function read_push_after(chat)
	push(info, msg(chat .. "/r"));
	pings = {};
	reads("desktop", chat);
	return #pings;
end
eq("a chat read elsewhere is a read push", read_push_after("e1@x.test"), 1);

---------------------------------------------------------------------------
-- What a gateway sends in ann's name (XEP-0356): mod_privilege's session has
-- no resource, no full JID and is in no list of sessions
---------------------------------------------------------------------------
do
	local gateway = { username = "ann", host = HOST, type = "c2s", log = function () end };
	local function says(inner, to, name)
		return pcall(fire, name or "pre-message/bare", { origin = gateway, stanza = msg(ME, inner, { to = to }) });
	end
	local FILE = "<body>https://up.test/a.jpg</body><x xmlns='jabber:x:oob'><url>https://up.test/a.jpg</url></x>";
	local READ = "<displayed xmlns='urn:xmpp:chat-markers:0' id='x'/>";
	local LIKES = "<reactions xmlns='urn:xmpp:reactions:0' id='x'><reaction>+</reaction></reactions>";
	for what, c in pairs { ["a text"] = { nil, 1 }, ["a file"] = { FILE, 1 }, ["a marker"] = { READ, 1 }, ["a reaction"] = { LIKES, 0 } } do
		local chat = what:gsub("%W", "") .. "@tg.test";
		push(info, msg(chat .. "/r"));
		pings = {};
		local ok, ret = says(c[1], chat);
		eq(what .. " in her name goes on its way", ok and ret == nil or ret, true);
		eq("  " .. (c[2] == 1 and "read there: her phone's notice goes" or "says nothing of having read"), #pings, c[2]);
		pass(21); clock = clock + 1;   -- past the window, not the grace period
		local s, why = push(info, msg(chat .. "/r"));
		eq("  and the next message is told at once, she may be gone from there", s and s.kind or why, "message");
		eq("  counted " .. (c[2] == 1 and "anew" or "on"), s and s.count, 2 - c[2]);
	end
	for _, name in ipairs { "pre-message/full", "pre-message/host" } do eq(name .. " too", (says(nil, "x@tg.test/r", name)), true) end
	local ok = pcall(fire, "pre-iq/bare", { origin = gateway, stanza = st.iq { type = "set", id = "i", from = ME, to = ME } });
	eq("an iq in her name goes on", ok, true);
	eq("none of it failed in a hook", table.concat(errors, "; "), "");
	-- a fault of ours costs no message
	local odd = { username = {}, host = HOST, type = "c2s", log = function () end };
	local passed, ret = pcall(fire, "pre-message/bare", { origin = odd, stanza = msg(ME, nil, { to = "x@tg.test" }) });
	eq("a hook that fails lets the message go on", passed and ret == nil or ret, true);
	eq("  and says so in the log", #errors == 1 and errors[1]:match("^apush: pre%-message/bare failed") or #errors, "apush: pre-message/bare failed");
	passed, ret = pcall(fire, "cloud_notify/push", { username = "ann", push_info = info, original_stanza = msg "x@tg.test/r" });
	eq("a push that fails is none, not mod_cloud_notify's own", passed and ret or ret, true);
	eq("  and logged", #errors, 2);
	errors = {};
end

stores.cloud_notify.ann = {};   -- as push_max_errors leaves it: a new table, no event
eq("none to a registration mod_cloud_notify dropped", read_push_after("e2@x.test"), 0);

---------------------------------------------------------------------------
-- A registration without a key: contentless pushes, the kind in the clear
-- on each that is no message (apushd 0.6 takes a publish without a mark of
-- ours for a stock module's), and the placeholder body without which an
-- older apushd's public path makes a wake of a call, which rings no phone
---------------------------------------------------------------------------
local keyless = register(session_at("tablet"), "nokey", nil);
local function keyless_push(stanza)
	local s, why, fields = push(keyless, stanza);
	return s and tostring(fields.apushKind) .. " " .. tostring(fields.apushEncrypted) .. " " .. tostring(fields["last-message-body"]) or why;
end
eq("no key: a call says that it is one, with the placeholder (an App Server that reads no kind makes a message of it)",
	keyless_push(msg("k1@x.test/r", PROPOSE:format("k1", described "audio"))), "voip nil New message");
eq("no key: a wake-up says that it is one", keyless_push(nil), "wake nil nil");
eq("no key: a message too", keyless_push(msg("k2@x.test/r")), "nil nil New message");
local _, _, call_fields = push(info, msg("k3@x.test/r", PROPOSE:format("k3", described "audio")));
eq("with a key a call has its kind and no placeholder", call_fields.apushKind .. " " .. tostring(call_fields["last-message-body"]), "voip nil");
local _, _, wake_fields = push(info, nil);
eq("with a key a wake-up has its kind", wake_fields and wake_fields.apushKind, "wake");
pings = {};
reads("desktop", "k2@x.test");
fire("message/bare", { stanza = msg("k1@x.test/r", "<retract xmlns='urn:xmpp:jingle-message:0' id='k1'/>") });
eq("no key: no read nor call-end push", #pings, 0);
stores.cloud_notify.ann = {};

---------------------------------------------------------------------------
-- A registration its App Server refuses
---------------------------------------------------------------------------
local disabled = {};
hooks["iq-set/self/urn:xmpp:push:0:disable"] = { function (event)   -- as mod_cloud_notify's
	local d = event.stanza.tags[1];
	table.insert(disabled, event.origin.username .. " " .. d.attr.jid .. " " .. d.attr.node);
	event.origin.push_identifier = nil;
	event.origin.send(st.reply(event.stanza));
	return true;
end };
sessions.phone = phone;
local function answer(error_type, condition, from)
	push(info, msg("g" .. publishes .. "@x.test/r"));
	disabled = {};
	fire("iq/host", { origin = {}, stanza = st.error_reply(
		st.iq({ type = "set", id = "p" .. publishes, to = from or "push.test", from = HOST }), error_type, condition) });
	return table.concat(disabled, ",");
end
eq("a wait keeps the registration", answer("wait", "resource-constraint"), "");
eq("an App Server not reached too", answer("cancel", "remote-server-not-found"), "");
eq("another's answer too", answer("auth", "forbidden", "evil.test"), "");
eq("its session has it", phone.push_identifier, "push.test<tok");
local sent = #phone.sent;
eq("a dead token drops it", answer("cancel", "policy-violation"), "ann push.test tok");
eq("for its session too, which is sent nothing", tostring(phone.push_identifier) .. " " .. #phone.sent - sent, "nil 0");
eq("a refused secret drops one without a session", answer("auth", "forbidden"), "ann push.test tok");
phone.push_identifier = "push.test<tok";

---------------------------------------------------------------------------
-- A new password: the other sessions' registrations go
---------------------------------------------------------------------------
do
	local desk, kept = session_at("desk"), stores.cloud_notify.ann;
	desk.client_id, desk.push_identifier, sessions.desk = "client/desk", "push.test<desk", desk;
	local function changed(resource, at)
		stores.cloud_notify.ann = {
			["push.test<desk"] = { jid = "push.test", node = "desk", client_id = "client/desk" };
			["push.test<desk-calls"] = { jid = "push.test", node = "desk-calls", client_id = "client/desk" };   -- an iPhone's second
			["push.test<old"] = { jid = "push.test", node = "old", resource = "desk" };   -- SASL1 has no client's id
			["push.test<tok"] = { jid = "push.test", node = "tok", client_id = "client/phone" };
			["else.test<x"] = { jid = "else.test", node = "x", resource = "tablet" };   -- another client's, whose App Server is another
		};
		disabled = {};
		fire("user-password-changed", { username = "ann", host = at or HOST, resource = resource });
		table.sort(disabled);
		return table.concat(disabled, ", ");
	end
	eq("a password changed on one device: the registrations of all others go, its own stay",
		changed "desk", "ann else.test x, ann push.test tok");
	eq("for the session that had one too", tostring(phone.push_identifier) .. " " .. desk.push_identifier, "nil push.test<desk");
	local all = "ann else.test x, ann push.test desk, ann push.test desk-calls, ann push.test old, ann push.test tok";
	eq("changed by an administrator: all go", changed(nil), all);
	eq("or by one who is not there any more", changed "gone", all);
	eq("the same name at another domain is another account", changed(nil, "other.test"), "");
	changed("desk"); disabled = {};
	fire("user-deleted", { username = "ann", host = "other.test" });
	eq("a deleted account there too", #disabled, 0);
	fire("user-deleted", { username = "ann", host = HOST });
	table.sort(disabled);
	eq("a deleted account: all go, out of mod_cloud_notify's memory too", table.concat(disabled, ", "), all);
	stores.cloud_notify.ann = nil; disabled = {};
	fire("user-password-changed", { username = "ann", host = HOST });
	eq("without any there is nothing to do", #disabled, 0);
	stores.cloud_notify.ann, sessions.desk = kept, nil;
end
phone.push_identifier = "push.test<tok";

---------------------------------------------------------------------------
-- A session that does not acknowledge (M2, L5)
---------------------------------------------------------------------------
-- mod_smacks' queue by its methods alone
local queue = { head = 0, tail = 0 };
function queue:count_acked() return self.tail end
function queue:count_unacked() return self.head - self.tail end
phone.smacks, phone.outgoing_stanza_queue = "urn:xmpp:sm:3", queue;
sessions.phone = phone;
local function deliver(stanza)   -- to the phone: mod_smacks queues it, then our filter
	queue.head = queue.head + 1;
	return phone.filter("stanzas/out", stanza);
end
fire("resource-bind", { session = phone });
pings = {};
deliver(msg("f1@x.test/r"));
pass(6);
eq("a message not acknowledged is pushed", #pings == 1 and pings[1].chat, "f1@x.test");
queue.tail = queue.head;
deliver(msg("f2@x.test/r"));
queue.tail = queue.head;
pass(6);
eq("one acknowledged is not", #pings, 1);

deliver(msg("f3@x.test/r"));
clock = clock + 1;
reads("desktop", "f3@x.test");
pings = {};
pass(5);
eq("one read elsewhere before its push is not", #pings, 0);
queue.tail = queue.head;

-- resumed: sessionmanager.update_session gives it the new connection's filters
phone.filter, phone.filters = nil, nil;
require "prosody.util.filters".initialize(phone);
for _ = 1, 2 do fire("smacks-hibernation-end", { origin = {}, resumed = phone }) end
eq("a resumed session has the filter, once", #(phone.filters["stanzas/out"] or {}), 1);
pings = {};
deliver(msg("f4@x.test/r"));
pass(6);
eq("resumed, then frozen: a message is pushed", #pings == 1 and pings[1].chat, "f4@x.test");

---------------------------------------------------------------------------
-- An iPhone: a second registration, PushKit's (calls only), in one session
---------------------------------------------------------------------------
local ENABLE = "iq-set/self/urn:xmpp:push:0:enable";
local function pushkit_session(first, second)
	stores.cloud_notify.ann = {};
	local s = session_at("iphone");
	s.smacks, s.outgoing_stanza_queue = "urn:xmpp:sm:3", queue;
	require "prosody.util.filters".initialize(s);
	for _, node in ipairs { first, second } do
		local function enable()   -- as mod_cloud_notify's: the last one is the session's
			local i = register(s, node, PUB);
			i.apush.calls = node == "voip" and "only" or nil;
			return true;
		end
		if wrappers[ENABLE] then wrappers[ENABLE](enable, ENABLE, { origin = s }) else enable() end
	end
	sessions.iphone = s;
	return s;
end
local function call(id) return msg("caller@x.test/r", PROPOSE:format(id, described "audio")) end
local forms;   -- what is published, by node
hooks["cloud-notify-ping"] = { function (event)
	for _, i in pairs(event.push_services) do
		local s, _, f = push(i, nil);
		if s then table.insert(forms, i.node .. " " .. s.kind .. " " .. tostring(f.apushKind)) end
	end
end };
for _, order in ipairs { { "alert", "voip" }, { "voip", "alert" } } do
	local what = order[2] .. " enabled last: ";
	queue.tail = queue.head;
	local s = pushkit_session(order[1], order[2]);
	eq(what .. "the session's registration is the alerts'", s.push_identifier, "push.test<alert");
	local regs = stores.cloud_notify.ann;
	eq(what .. "both are kept", regs["push.test<alert"] and regs["push.test<voip"] and true, true);
	fire("resource-bind", { session = s });
	forms = {};
	local c = call("pk1" .. order[2]);
	local pushed, why = push(regs["push.test<voip"], c);   -- mod_cloud_notify's urgent path, the app open
	eq(what .. "no PushKit call to an app that is online", pushed == nil and why, "apush: a PushKit call, and the app is online");
	queue.head = queue.head + 1;
	s.filter("stanzas/out", c);
	pass(3);
	eq(what .. "one it does not acknowledge is a PushKit call", table.concat(forms, ","), "voip call voip");
	queue.tail = queue.head;
	s.hibernating = true;
	forms = {};
	fire("smacks-hibernation-stanza-queued", { origin = s, stanza = call("pk2" .. order[2]) });
	eq(what .. "one to a sleeping session too", table.concat(forms, ","), "voip call voip");
	fire("smacks-hibernation-stanza-queued", { origin = s, stanza = msg("caller" .. order[2] .. "@x.test/r") });
	eq(what .. "a message goes to the alerts alone", table.concat(forms, ","), "voip call voip,alert message nil");
	forms = {};
	fire("message/bare", { stanza = msg("caller@x.test/r", "<retract xmlns='urn:xmpp:jingle-message:0' id='pk2" .. order[2] .. "'/>") });
	eq(what .. "its retract ends the ringing", table.concat(forms, ","), "voip callend callend");
	sessions.iphone = nil;
end
local s3 = pushkit_session("alert", "voip");
sessions.iphone = nil;
s3.hibernating = true;
eq("with no session a call is pushed by the offline path",
	(push(stores.cloud_notify.ann["push.test<voip"], call("pk3")) or {}).kind, "call");

---------------------------------------------------------------------------
-- An old Lua (L6): said, not a syntax error
---------------------------------------------------------------------------
local p = io.popen("lua5.1 -e 'print(pcall(assert(loadfile(\"" .. dir .. "/mod_apush.lua\"))))' 2>&1");
local said = p:read("a");
p:close();
-- the image of anotherim-server has no lua5.1: nothing to run it on there
if not said:find("not found", 1, true) then
	eq("on an old Lua it says what it needs", said:match("mod_apush needs Lua 5.3 or later, and this Prosody runs on Lua 5.1") or said,
		"mod_apush needs Lua 5.3 or later, and this Prosody runs on Lua 5.1");
end

---------------------------------------------------------------------------
-- A room's message for a member with no session in the room: the MUC/Sub
-- wrapper MUX (and ejabberd) sends to the bare JID
---------------------------------------------------------------------------
do
	local ROOM = "lounge@mux.test";
	local n = 0;
	-- a.from: the wrapper's sender; a.extra: more of the wrapper's children
	local function mucsub(inner, a)
		a = a or {};
		n = n + 1;
		return msg(a.from or ROOM, "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='"
			.. (a.node or "urn:xmpp:mucsub:nodes:messages") .. "'><item id='i" .. n .. "'>"
			.. "<message xmlns='jabber:client' type='groupchat' from='" .. (a.inner_from or ROOM .. "/bob")
			.. "' to='" .. ROOM .. "' id='" .. (a.id or "w" .. n) .. "'>" .. (inner or "<body>hi all</body>")
			.. "</message></item></items></event>" .. (a.extra or ""), { type = a.type or "normal" });
	end
	local function register_with(resource, node, fields)
		local session = session_at(resource);
		local form = st.stanza("x", { xmlns = "jabber:x:data", type = "submit" });
		fields.apushEncryptionPublicKey = PUB;
		for var, v in pairs(fields) do form:tag("field", { var = var }):text_tag("value", v):up() end
		local iq = st.iq({ type = "set", id = "e", from = session.full_jid })
			:tag("enable", { xmlns = "urn:xmpp:push:0" }):add_child(form):reset();
		local i = { jid = "push.test", node = node };
		fire("cloud_notify/registration", { origin = session, stanza = iq, push_info = i });
		return i;
	end
	local MENTION = "<body>ann: look</body><reference xmlns='urn:xmpp:reference:0' type='mention' begin='0' end='3' uri='xmpp:"
		.. ROOM .. "/ann'/>";

	local s, why = push(info, mucsub());
	eq("a room's message in a MUC/Sub wrapper is a push", s and s.kind or why, "message");
	eq("of the room", s and s.chat, ROOM);
	eq("with the sender's nick", s and s.nick, "bob");
	s, why = push(info, mucsub(nil, { extra = "<no-push xmlns='https://ns.another.im/hints/0' kind='own'/>" }));
	eq("the sender's own copy is none", s == nil and why, "apush: nothing to wake for");

	s, why = push(info, mucsub(nil, { from = ROOM .. "/bob" }));
	eq("a wrapper from an occupant's address, not the room's, is not opened", s == nil and why, "apush: nothing to wake for");
	s, why = push(info, mucsub(nil, { from = "eve@x.test" }));
	eq("nor one whose message is another room's", s == nil and why, "apush: nothing to wake for");
	s, why = push(info, mucsub(nil, { from = "lounge.mux.test", inner_from = "lounge.mux.test/bob" }));
	eq("nor one from an address without a room's name", s == nil and why, "apush: nothing to wake for");
	prosody.hosts[HOST].type = "local";
	s, why = push(info, mucsub(nil, { from = "eve@" .. HOST, inner_from = "eve@" .. HOST .. "/bob" }));
	eq("nor one from an account of this server (its PEP: anyone's items)", s == nil and why, "apush: nothing to wake for");
	s, why = push(info, mucsub(nil, { node = "urn:xmpp:mucsub:nodes:presence" }));
	eq("nor another node's event", s == nil and why, "apush: nothing to wake for");
	s, why = push(info, mucsub(nil, { type = "groupchat" }));
	eq("nor a wrapper that is itself a groupchat message", s == nil and why, "apush: nothing to wake for");

	-- a session of the account sits in the room beside: its copy and the wrapper are one message
	-- (a room of its own: the first room's window holds a second push back)
	local HALL = "hall@mux.test";
	local direct = msg(HALL .. "/bob", "<body>once</body><stanza-id xmlns='urn:xmpp:sid:0' by='" .. HALL .. "' id='sid-1'/>",
		{ type = "groupchat" });
	s, why = push(info, direct);
	eq("a room's message to a session in the room is a push", s and s.kind or why, "message");
	s, why = push(info, mucsub("<body>once</body><stanza-id xmlns='urn:xmpp:sid:0' by='" .. HALL .. "' id='sid-1'/>",
		{ from = HALL, inner_from = HALL .. "/bob" }));
	eq("and its wrapper beside it no second one", s == nil and why, "apush: decided already");

	local only = register_with("only", "tok-only", { apushMentionsOnly = ROOM .. " ann" });
	s, why = push(only, mucsub());
	eq("a mentions-only room: a wrapped message without a mention is none", s == nil and why,
		"apush: a mentions-only room, and no mention");
	s, why = push(only, mucsub(MENTION));
	eq("a wrapped mention is a push, flagged", s and s.mention or why, true);
	local muted = register_with("muted", "tok-muted", { apushMuted = ROOM });
	s, why = push(muted, mucsub(MENTION));
	eq("a muted room's wrapped message is none", s == nil and why, "apush: the chat is muted");

	-- XEP-0452: how MUX sends each message that mentions the member (at
	-- level `mentions` and `all`): the room says that it is a mention
	local function mmn(room, inner, a)
		a = a or {};
		n = n + 1;
		return msg(a.from or room, "<mentions xmlns='urn:xmpp:mmn:0'><forwarded xmlns='urn:xmpp:forward:0'>"
			.. "<delay xmlns='urn:xmpp:delay' stamp='2027-01-15T08:00:00Z'/>"
			.. "<message" .. (a.inner_ns or " xmlns='jabber:client'") .. " type='" .. (a.inner_type or "groupchat") .. "' from='" .. (a.inner_from or room .. "/bob")
			.. "' to='" .. room .. "' id='n" .. n .. "'>" .. (inner or "<body>look here</body>")
			.. "</message></forwarded></mentions>" .. (a.extra or ""), { type = a.type or "normal" });
	end
	local function flags(s, why)
		return s and s.kind .. " " .. s.chat .. " " .. tostring(s.nick) .. (s.mention and " mention" or "") or why;
	end
	local NOTHING = "apush: nothing to wake for";
	eq("a forwarded mention in a mentions-only room is a push, flagged", flags(push(only, mmn(ROOM))), "message " .. ROOM .. " bob mention");
	-- as prosody-modules' mod_muc_mention_notifications writes it, from another server (parsed) and from a room of this one (built)
	eq("one whose message names no namespace, too", flags(push(only, mmn(ROOM, nil, { inner_ns = "" }))), "message " .. ROOM .. " bob mention");
	local built = mmn(ROOM, nil, { inner_ns = "" });
	local inside = built:find("{urn:xmpp:mmn:0}mentions/{urn:xmpp:forward:0}forwarded").tags[2];
	eq("(it is in the wrapper's)", inside.attr.xmlns, "urn:xmpp:forward:0");
	inside.attr.xmlns, inside.tags[1].attr.xmlns = nil, nil;
	eq("and in none, from a room of this server", flags(push(only, built)), "message " .. ROOM .. " bob mention");
	eq("one in a namespace of another kind is none", flags(push(only, mmn(ROOM, nil, { inner_ns = " xmlns='urn:example'" }))), NOTHING);
	eq("in a room the account does not know: a room's message as any", flags(push(info, mmn("strange@mux.test"))), "message strange@mux.test bob");
	prosody.hosts[HOST].modules.pep = { get_pep_service = function (user)
		return { get_items = function (_, node, _, id)
			local items = { [id] = st.stanza("item", { id = id }):tag("conference", { xmlns = "urn:xmpp:bookmarks:1" }):reset() };
			return true, user == "ann" and node == "urn:xmpp:bookmarks:1" and id:match("^saved") and items or {};
		end };
	end };
	eq("in a bookmarked room: flagged", flags(push(info, mmn("saved@mux.test"))), "message saved@mux.test bob mention");
	eq("a MUC/Sub wrapper there says nothing of a mention", flags(push(info, mucsub(nil,
		{ from = "saved2@mux.test", inner_from = "saved2@mux.test/bob" }))), "message saved2@mux.test bob");
	prosody.hosts[HOST].modules.pep = nil;
	eq("in a muted room: none", flags(push(muted, mmn(ROOM))), "apush: the chat is muted");
	eq("the sender's own copy: none", flags(push(info, mmn("m1@mux.test", nil,
		{ extra = "<no-push xmlns='https://ns.another.im/hints/0' kind='own'/>" }))), NOTHING);
	eq("from an occupant's address: not opened", flags(push(info, mmn("m2@mux.test", nil, { from = "m2@mux.test/bob" }))), NOTHING);
	eq("nor with another room's message", flags(push(info, mmn("m3@mux.test", nil, { inner_from = "m4@mux.test/bob" }))), NOTHING);
	eq("nor with the room's own, from no occupant", flags(push(info, mmn("m5@mux.test", nil, { inner_from = "m5@mux.test" }))), NOTHING);
	eq("nor with one that is no groupchat message", flags(push(info, mmn("m6@mux.test", nil, { inner_type = "chat" }))), NOTHING);
	eq("nor from an account of this server", flags(push(info, mmn("eve@" .. HOST))), NOTHING);
	eq("an empty one is nothing", flags(push(info, msg("m7@mux.test", "<mentions xmlns='urn:xmpp:mmn:0'/>", { type = "normal" }))), NOTHING);
end

---------------------------------------------------------------------------
-- Two accounts of this server on one phone: one token, two registrations
---------------------------------------------------------------------------
do
	local anns = register(session_at("shared"), "shared", PUB);
	local eve = session_at("shared");
	eve.username, eve.full_jid = "eve", "eve@home.test/shared";
	local eves = register(eve, "shared", PUB);
	local function line(to) return msg("both@muc.test/bob", "<body>all</body><stanza-id xmlns='urn:xmpp:sid:0' by='both@muc.test' id='both-1'/>",
		{ type = "groupchat", to = to }) end
	eq("a room's message to the first is a push", (push(anns, line(ME)) or {}).account, ME);
	eq("and the same to the second another, its own", (push(eves, line("eve@home.test"), "eve") or {}).account, "eve@home.test");
	push(anns, msg("carl@x.test/r"));
	eq("nor does one's window hold the other's chat with the same contact",
		(push(eves, msg("carl@x.test/r", nil, { to = "eve@home.test" }), "eve") or {}).account, "eve@home.test");
	stores.cloud_notify.ann = {};
end

---------------------------------------------------------------------------
-- The sealed wake (round-notes' case list, which the servers' modules share):
-- an encrypted message in a mentions-only room, to a registration that asked
---------------------------------------------------------------------------
do
	local ROOM, ROOM2 = "team@muc.test", "other@muc.test";
	local OURS, ANOTHERS = "push." .. HOST, "push.test";   -- the App Server: this server's own, or another
	local NOTHING = { ["unknown"] = "none", ["signed"] = "none" };
	local ping, sent = hooks["cloud-notify-ping"], {};
	hooks["cloud-notify-ping"] = { function (event)
		for _, i in pairs(event.push_services) do
			local s, _, fields, plain = push(i, nil, event.user);
			if s then table.insert(sent, { s = s, fields = fields, plain = plain }) end
		end
	end };
	local fired = fire;
	local function enable(resource, fields, user, service)   -- as a client's enable; its push_info
		local session = session_at(resource);
		if user then session.username, session.full_jid = user, user .. "@" .. HOST .. "/" .. resource end
		local form = st.stanza("x", { xmlns = "jabber:x:data", type = "submit" });
		for var, v in pairs(fields) do
			local f = form:tag("field", { var = var });
			for _, x in ipairs(type(v) == "table" and v or { v }) do f:text_tag("value", x) end
			form:up();
		end
		local i = { jid = service or OURS, node = "tok-" .. resource };
		fire("cloud_notify/registration", { origin = session, push_info = i,
			stanza = st.iq({ type = "set", id = "e", from = session.full_jid }):tag("enable", { xmlns = "urn:xmpp:push:0" }):add_child(form):reset() });
		session.push_identifier, session.push_settings = i.jid .. "<" .. i.node, i;
		stores.cloud_notify[session.username] = stores.cloud_notify[session.username] or {};
		stores.cloud_notify[session.username][session.push_identifier] = i;
		return i, session;
	end
	local function fields(more)
		local f = { apushEncryptionPublicKey = PUB, apushSealed = "1", apushCalls = "also",
			apushMentionsOnly = { ROOM .. " ann", ROOM2 .. " ann" } };
		for k, v in pairs(more or {}) do f[k] = v or nil end
		return f;
	end
	local OMEMO2 = "<encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'/><payload>eA==</payload></encrypted>";
	local OLD = "<encrypted xmlns='eu.siacs.conversations.axolotl'><header sid='1'/>%s</encrypted>";
	local OMEMO, KEYS = OLD:format("<payload>eA==</payload>"), OLD:format("");
	local MEGOLM = "<event xmlns='https://ns.another.im/megolm/0' type='m.room.encrypted'>{}</event>";
	local BODY = "<body>[encrypted]</body>";
	local function any(v) return "<mention xmlns='https://ns.another.im/hints/0' any='" .. v .. "'/>" end
	local function room(inner, a)
		a = a or {};
		return msg((a.room or ROOM) .. "/" .. (a.nick or "carol"), inner, { type = a.type or "groupchat", id = a.id, to = a.to });
	end
	local function wrapped(inner, extra)
		return msg(ROOM, "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mucsub:nodes:messages'><item id='1'>"
			.. "<message xmlns='jabber:client' type='groupchat' from='" .. ROOM .. "/carol' id='w" .. publishes .. "'>" .. inner
			.. "</message></item></items></event>" .. (extra or ""), { type = "normal" });
	end
	local function noticed(inner)
		return msg(ROOM, "<mentions xmlns='urn:xmpp:mmn:0'><forwarded xmlns='urn:xmpp:forward:0'>"
			.. "<message xmlns='jabber:client' type='groupchat' from='" .. ROOM .. "/carol' id='n" .. publishes .. "'>" .. inner
			.. "</message></forwarded></mentions>", { type = "normal" });
	end
	-- the module afresh: its memory gone, the registrations left
	local function fresh()
		for name in pairs(hooks) do
			if name ~= "cloud-notify-ping" and name ~= "iq-set/self/urn:xmpp:push:0:disable" then hooks[name] = nil end
		end
		timers, sent = {}, {};
		load_module();
	end
	local function kind(s) return s.kind == "sealed" and (s.any and "signed" or "unknown") or s.kind == "message" and "loud" or s.kind end
	local function got(i, stanza)
		fresh();
		local s = push(i, stanza);
		return s and kind(s) or sent[1] and kind(sent[1].s) or "none";
	end
	sessions.phone, sessions.iphone, sessions.desktop = nil, nil, nil;
	stores.cloud_notify.ann = {};

	local NAMES_US = "<reference xmlns='urn:xmpp:reference:0' type='mention' uri='xmpp:" .. ME .. "'/>";
	local CORRECTS = "<replace xmlns='urn:xmpp:message-correct:0' id='X'/>";
	local NO_PUSH = "<no-push xmlns='https://ns.another.im/hints/0' kind='%s'/>";
	local CAPTION = "<attach-to xmlns='urn:xmpp:message-attaching:1' id='A'/><fallback xmlns='urn:xmpp:fallback:0' for='urn:xmpp:sfs:0'/>";
	local rows = {
		-- the encryption
		{ "unknown", "OMEMO 2", room(BODY .. OMEMO2) },
		{ "none", "OMEMO 2 without a body, a sealed signal", room(OMEMO2) },
		{ "none", "and signed", room(OMEMO2 .. any "1") },
		{ "unknown", "OMEMO 0.3 with a payload", room(BODY .. OMEMO) },
		{ "unknown", "and without a body", room(OMEMO) },
		{ "none", "OMEMO 0.3 without a payload, keys alone", room(KEYS) },
		{ "none", "and with a body", room(BODY .. KEYS) },
		{ "none", "and signed", room(BODY .. KEYS .. any "1") },
		{ "unknown", "both OMEMOs", room(BODY .. OMEMO2 .. OMEMO) },
		{ "unknown", "Megolm", room(BODY .. MEGOLM) },
		{ "none", "Megolm without a body", room(MEGOLM) },
		{ "none", "another event of Megolm's namespace", room(BODY .. MEGOLM:gsub("m.room.encrypted", "m.call.invite")) },
		{ "none", "OpenPGP", room(BODY .. "<openpgp xmlns='urn:xmpp:openpgp:0'/>") },
		{ "none", "OpenPGP, signed", room(BODY .. "<openpgp xmlns='urn:xmpp:openpgp:0'/>" .. any "1") },
		{ "none", "in the clear", room() },
		{ "none", "in the clear, signed", room("<body>hi</body>" .. any "1") },
		-- the sign
		{ "signed", "OMEMO 2, signed", room(BODY .. OMEMO2 .. any "1") },
		{ "signed", "OMEMO 0.3, signed", room(OMEMO .. any "1") },
		{ "signed", "Megolm, signed", room(BODY .. MEGOLM .. any "1") },
		{ "none", "OMEMO 2, nobody mentioned", room(BODY .. OMEMO2 .. any "0") },
		{ "none", "Megolm, nobody mentioned", room(BODY .. MEGOLM .. any "0") },
		{ "unknown", "another value of the sign", room(BODY .. OMEMO2 .. any "2") },
		{ "unknown", "true is another value", room(BODY .. OMEMO2 .. any "true") },
		{ "unknown", "an empty one", room(BODY .. OMEMO2 .. any "") },
		{ "unknown", "none in it", room(BODY .. OMEMO2 .. "<mention xmlns='https://ns.another.im/hints/0'/>") },
		{ "unknown", "a mention of another namespace", room(BODY .. OMEMO2 .. "<mention xmlns='urn:x' any='1'/>") },
		-- what is no push otherwise
		{ "none", "a correction", room(BODY .. OMEMO2 .. CORRECTS) },
		{ "signed", "a correction, signed", room(BODY .. OMEMO2 .. CORRECTS .. any "1") },
		{ "none", "a correction, nobody mentioned", room(BODY .. OMEMO2 .. CORRECTS .. any "0") },
		{ "none", "with a reaction", room(BODY .. OMEMO2 .. "<reactions xmlns='urn:xmpp:reactions:0' id='X'/>") },
		{ "signed", "with a reaction, signed", room(BODY .. OMEMO2 .. "<reactions xmlns='urn:xmpp:reactions:0' id='X'/>" .. any "1") },
		{ "none", "with a retraction", room(BODY .. OMEMO2 .. "<retract xmlns='urn:xmpp:message-retract:1' id='X'/>") },
		{ "none", "with no-push", room(BODY .. OMEMO2 .. NO_PUSH:format "vote") },
		{ "signed", "with no-push, signed", room(BODY .. OMEMO2 .. NO_PUSH:format "caption" .. any "1") },
		{ "none", "a caption", room(BODY .. OMEMO2 .. CAPTION) },
		{ "signed", "a caption, signed", room(BODY .. OMEMO2 .. CAPTION .. any "1") },
		{ "none", "a receipt in the clear", room("<received xmlns='urn:xmpp:receipts' id='X'/>") },
		{ "none", "an error", room(BODY .. OMEMO2 .. any "1", { type = "error" }) },
		-- our own, from another device
		{ "none", "our own", room(BODY .. OMEMO2, { nick = "ann" }) },
		{ "none", "our own, signed", room(BODY .. OMEMO2 .. any "1", { nick = "ann" }) },
		-- a mention the server can read
		{ "loud", "with a mention of us in the clear", room(BODY .. OMEMO2 .. NAMES_US) },
		{ "loud", "and signed with nobody", room(BODY .. OMEMO2 .. NAMES_US .. any "0") },
		{ "loud", "and signed", room(BODY .. OMEMO2 .. NAMES_US .. any "1") },
		{ "loud", "in the clear, naming us", room("<body>ann!</body>" .. NAMES_US) },
		-- wrappers
		{ "unknown", "in a MUC/Sub wrapper", wrapped(BODY .. OMEMO2) },
		{ "signed", "in one, signed", wrapped(BODY .. MEGOLM .. any "1") },
		{ "none", "the sender's own copy", wrapped(BODY .. OMEMO2 .. any "1", NO_PUSH:format "own") },
		{ "loud", "a XEP-0452 notification", noticed(BODY .. OMEMO2) },
		-- other chats: as ever
		{ "loud", "a room on every message", room(BODY .. OMEMO2 .. any "1", { room = "all@muc.test" }) },
		{ "loud", "there, nobody mentioned", room(BODY .. OMEMO2 .. any "0", { room = "all@muc.test" }) },
		{ "none", "there, a correction, signed", room(BODY .. OMEMO2 .. CORRECTS .. any "1", { room = "all@muc.test" }) },
		{ "loud", "a contact's", msg("bob@x.test/r", BODY .. OMEMO2) },
		{ "loud", "a room's private message", msg(ROOM .. "/carol", BODY .. OMEMO2 .. "<x xmlns='http://jabber.org/protocol/muc#user'/>") },
	};
	local wakes = enable("wakes", fields());
	for _, r in ipairs(rows) do eq("sealed: " .. r[2], got(wakes, r[3]), r[1]) end
	-- the others, over the whole list
	local function wrong(i, want)
		local out = {};
		for _, r in ipairs(rows) do
			local g, w = got(i, r[3]), want(r[1]);
			if g ~= w then out[#out + 1] = r[2] .. ": " .. g end
		end
		return table.concat(out, ", ");
	end
	local function as_before(want) return NOTHING[want] or want end
	eq("not asked: as before, the whole list", wrong(enable("plain", fields { apushSealed = false }), as_before), "");
	eq("asked with 0: as before", wrong(enable("zero", fields { apushSealed = "0" }), as_before), "");
	eq("asked with true: as with 1", got(enable("true", fields { apushSealed = "true" }), rows[1][3]), "unknown");
	eq("calls alone: nothing of it", wrong(enable("voip", fields { apushCalls = "only" }), function () return "none" end), "");
	eq("a muted room: none", got(enable("muted", fields { apushMuted = ROOM }), room(BODY .. OMEMO2 .. any "1")), "none");
	do
		fresh();
		local nokey = enable("nokey", fields { apushEncryptionPublicKey = false });
		eq("no key: none", select(2, push(nokey, room(BODY .. OMEMO2 .. any "1"))), "apush: a mentions-only room, and no mention");
		eq("and nothing sent", #sent, 0);
	end
	-- our own by our occupant id, in a room of this server
	local hmac = require "prosody.util.hashes".hmac_sha256;
	prosody.hosts["muc.test"] = { type = "component", modules = { muc = { get_room_from_jid = function () return { get_salt = function () return "salt" end } end } } };
	local function by(id) return room(BODY .. OMEMO2 .. any "1" .. "<occupant-id xmlns='urn:xmpp:occupant-id:0' id='" .. id .. "'/>", { nick = "other" }) end
	eq("our own under another nick, by our occupant id: none", got(wakes, by(base64.encode(hmac(ME, "salt")))), "none");
	eq("another's id is another's", got(wakes, by("x")), "signed");
	prosody.hosts["muc.test"] = nil;

	-- what goes out
	local function out(n) return sent[n or #sent] end
	local function form(o)
		local t = {};
		for k, v in pairs(o.fields) do if k ~= "apushEncrypted" then t[#t + 1] = k .. "=" .. v end end
		table.sort(t);
		return table.concat(t, " ");
	end
	local function said(o)
		local t = {};
		for k, v in pairs(o.s) do if k ~= "t" then t[#t + 1] = k .. "=" .. tostring(v) end end
		table.sort(t);
		return table.concat(t, " ") .. (math.type(o.s.t) and "" or " and no t");
	end
	fresh();
	logged = {};
	push(wakes, room(BODY .. OMEMO2 .. any "1", { id = "s1" }));
	local line_of_signed = table.concat(logged, "|");
	eq("signed: the publish", form(out()), "FORM_TYPE=urn:xmpp:push:summary apushKind=wake apushSealed=any");
	eq("signed: the summary", said(out()), "account=" .. ME .. " any=true chat=" .. ROOM .. " id=s1 kind=sealed v=2");
	logged = {};
	push(wakes, room(BODY .. OMEMO2, { id = "u1" }));
	eq("the log does not tell signed from unsigned", table.concat(logged, "|"), line_of_signed);
	eq("unknown: the publish", form(out()), "FORM_TYPE=urn:xmpp:push:summary apushKind=wake apushSealed=1");
	eq("unknown: the summary", said(out()), "account=" .. ME .. " any=false id=u1 kind=sealed v=2");
	prosody.hosts[HOST].modules.pep = { get_pep_service = function ()
		return { get_items = function (_, _, _, id)
			return true, { [id] = st.stanza("item", { id = id }):tag("conference", { xmlns = "urn:xmpp:bookmarks:1", name = "Team" }):reset() };
		end };
	end };
	push(wakes, room(BODY .. OMEMO2 .. any "1", { id = ("i"):rep(129) }));
	eq("signed, in a bookmarked room, with a long id", said(out()), "account=" .. ME .. " any=true chat=" .. ROOM .. " kind=sealed name=Team v=2");
	-- one length, inside the seal: the push service sees how long a box is
	local function sizes() local t = {}; for _, o in ipairs(sent) do t[#t + 1] = #base64.decode(o.fields.apushEncrypted) end return table.concat(t, " ") end
	local FOX = ("🦊"):rep(200);
	prosody.hosts[HOST].modules.pep = { get_pep_service = function ()
		return { get_items = function (_, _, _, id)
			return true, { [id] = st.stanza("item", { id = id }):tag("conference", { xmlns = "urn:xmpp:bookmarks:1", name = FOX }):reset() };
		end };
	end };
	push(wakes, room(BODY .. OMEMO2 .. any "1", { id = QUOTE:rep(128) }));
	eq("sealed: signed or not, named or not: one length", sizes(), "1085 1085 1085 1085");
	eq("the longest: its id, its room", out().s.id .. " " .. out().s.chat, QUOTE:rep(128) .. " " .. ROOM);
	eq("its name the beginning of the room's, whole characters",
		FOX:sub(1, #out().s.name) == out().s.name and utf8.len(out().s.name) ~= nil and #out().s.name > 0 and #out().s.name <= 512, true);
	eq("the JSON first, then spaces", #out().plain == 1024 and out().plain:match("^{.*} *$") ~= nil, true);
	local far = ("r"):rep(700) .. "@" .. ("x"):rep(60) .. ".test";
	local farther = ("r"):rep(1000) .. "@" .. (("x"):rep(60) .. "."):rep(2) .. "test";
	local distant = enable("distant", fields { apushMentionsOnly = { far .. " ann", farther .. " ann" } });
	push(distant, room(BODY .. OMEMO2 .. any "1", { room = far, id = "far" }));
	eq("a long address: the name cut to what is left", tostring(out().s.chat == far) .. " " .. tostring(#(out().s.name or "") > 0) .. " " .. #out().plain, "true true 1024");
	push(distant, room(BODY .. OMEMO2 .. any "1", { room = farther, id = "farther" }));
	eq("one too long: neither the room nor its name", said(out()), "account=" .. ME .. " any=true id=farther kind=sealed v=2");
	prosody.hosts[HOST].modules.pep = nil;
	do
		local n, long = #sent, ("e"):rep(1015);
		local i = enable("long", fields(), long);
		push(i, room(BODY .. OMEMO2 .. any "1", { to = long .. "@" .. HOST }), long);
		eq("an account too long for it: no push", #sent - n, 0);
	end
	local s, _, f, plain = push(wakes, nil);
	eq("a plain wake is as long as it is", #base64.decode(f.apushEncrypted) - 61 == #plain and plain:sub(-1), "}");
	eq("the keepalive's wake as before", form { fields = f } .. " | " .. said { s = s } , "FORM_TYPE=urn:xmpp:push:summary apushKind=wake | account=" .. ME .. " kind=wake v=2 and no t");
	eq("the App Server is not told what the device asked", wakes.options and tostring(st.deserialize(wakes.options)):find("apushSealed", 1, true), nil);

	-- the window
	local function line(id, a) a = a or {}; return room(BODY .. OMEMO2 .. (a.sign and any(a.sign) or ""), { room = a.room, id = id, to = a.to }) end
	local function ids() local t = {}; for _, o in ipairs(sent) do t[#t + 1] = tostring(o.s.id) end sent = {}; return table.concat(t, " ") end
	local function whole(s) for _ = 1, s do pass(1) end end
	local wakes_too, session;
	local function start() fresh(); wakes_too, session = enable("wakes", fields()); sent = {} end
	start();
	push(wakes, line "1");
	eq("the first line wakes at once", ids(), "1");
	push(wakes, line "2"); push(wakes, line("3", { room = ROOM2 }));
	eq("what comes in the window is held, whichever room's", ids(), "");
	push(wakes, line("s", { sign = "1" }));
	eq("a signed one does not wait for it", ids(), "s");
	whole(59);
	eq("nothing before the minute is over", ids(), "");
	whole(2);
	eq("one wake at its end, the newest line's", ids(), "3");
	whole(30); push(wakes, line "4");
	eq("a new window follows it", ids(), "");
	whole(31);
	eq("and ends so", ids(), "4");
	whole(61); push(wakes, line "5");
	eq("after one that ended empty the next line wakes at once", ids(), "5");

	-- a room that talks on and on: a minute apart, then the brake, and after ten wakes in a row ten minutes
	start();
	local wants, times = { 0, 60, 120, 180, 240, 365, 730, 1095, 1460, 1825, 2425, 3025 }, {};
	for t = 0, 3100 do
		if t % 10 == 0 then push(wakes, line("t" .. t)) end
		if sent[1] then times[#times + 1] = t; eq("a wake at a time, " .. t, #sent, 1); sent = {} end
		pass(1);
	end
	local off = #times == #wants and 0 or 1000;
	for i, t in ipairs(wants) do off = math.max(off, math.abs((times[i] or 0) - t)) end
	eq("a minute apart five times, then as the brake lets them, after ten in ten minutes (" .. table.concat(times, " ") .. ")", off <= 5, true);
	whole(1300); ids(); push(wakes, line "e");
	eq("a window that ended empty: at once again", ids(), "e"); push(wakes, line "e2"); whole(61);
	eq("and a minute again", ids(), "e2");

	-- what is held, and what ends it
	local function hold(room2) start(); push(wakes, line "a"); push(wakes, line "held"); if room2 then clock = clock + 1; push(wakes, line("held2", { room = ROOM2 })) end sent = {} end
	hold(); clock = clock + 1; reads("desktop", ROOM); whole(61);
	eq("the room read elsewhere: nothing", ids(), "");
	hold(true); clock = clock + 1; reads("desktop", ROOM2); whole(61);
	eq("another room's line still wakes", ids(), "held");
	hold(); clock = clock + 1; reads("desktop", ROOM);
	for i = 1, 10001 do reads("desktop", "chat" .. i .. "@x.test") end   -- more than the reads that are remembered
	whole(61);
	eq("read, and ten thousand other chats after it: nothing still", ids(), "");
	hold(); wakes = enable("wakes", fields()); sent = {}; push(wakes, line "later"); eq("the phone enabled push anew: the window goes on", ids(), "");
	whole(61); eq("with what came since", ids(), "later");
	hold(); wakes = enable("wakes", fields()); whole(61); eq("and without: nothing", ids(), "");
	hold(); fire("smacks-hibernation-end", { origin = {}, resumed = session }); whole(61);
	eq("the phone resumed: nothing", ids(), "");
	hold(); fire("smacks-hibernation-end", { origin = {}, resumed = session_at("desktop") }); whole(61);
	eq("another device resumed: it changes nothing", ids(), "held");
	hold(); sessions.wakes = session; whole(61); sessions.wakes = nil;
	eq("the phone's session active at the end: nothing", ids(), "");
	hold(); fire("csi-client-active", { origin = session }); push(wakes, line "after");
	eq("the app in use: the window is over", ids(), "after");
	hold(); stores.cloud_notify.ann = {}; whole(61);
	eq("the registration gone: nothing", ids(), "");
	hold(); enable("wakes", fields { apushMuted = ROOM }); push(wakes, line "x"); whole(61);
	eq("the room muted meanwhile: nothing", ids(), "");
	hold(); enable("wakes", fields { apushMentionsOnly = ROOM2 .. " ann" }); push(wakes, line "x"); whole(61);
	eq("the room off the list: nothing", ids(), "");
	wakes = enable("wakes", fields());

	-- the brake: one store for signed and unsigned ones, so that apushd, which drops without a word, never has to
	local function signed(id, i) push(i or wakes, line(id, { sign = "1" })) end
	start();
	for i = 1, 12 do signed("s" .. i) end
	eq("ten signed ones at once, at our own App Server", ids(), "s1 s2 s3 s4 s5 s6 s7 s8 s9 s10");
	whole(359);
	eq("the eleventh and later are held", ids(), "");
	whole(10);
	eq("one wake when one is free, the newest one's", ids(), "s12");
	signed "s13";
	eq("and held again", ids(), "");
	whole(370);
	eq("six minutes each", ids(), "s13");
	start();
	for i = 1, 5 do signed("a" .. i) end ids();
	push(wakes, line "u1");
	eq("an unsigned one leaves the last five alone", ids(), "");
	signed "a6";
	eq("which a signed one may take", ids(), "a6");
	push(wakes, line "u2");
	whole(700);
	eq("it is not lost: the newest goes when there are more", ids(), "");
	whole(40);
	eq("and that is after two came back", ids(), "u2");
	start();
	for i = 1, 5 do signed("b" .. i) end push(wakes, line "b6"); ids(); clock = clock + 1; reads("desktop", ROOM); whole(400);
	eq("held by the brake, its room read meanwhile: nothing", ids(), "");
	start();
	local far_away = enable("elsewhere", fields(), nil, ANOTHERS);
	sent = {};
	for i = 1, 6 do signed("c" .. i, far_away) end
	eq("at another App Server five at once", ids(), "c1 c2 c3 c4 c5");
	whole(719);
	eq("the sixth is held", ids(), "");
	whole(10);
	eq("for twelve minutes", ids(), "c6");
	start();
	far_away = enable("elsewhere", fields(), nil, ANOTHERS);
	sent = {};
	push(far_away, line "d1"); whole(30); push(far_away, line "d2"); whole(31); push(far_away, line "d3"); whole(120);
	eq("two unsigned ones there", ids(), "d1 d2");
	signed("d4", far_away);
	eq("and a signed one after them", ids(), "d4");
	stores.cloud_notify.ann["push.test<tok-elsewhere"] = nil;

	start();
	for i = 1, 10 do signed("k" .. i) end ids();
	clock = clock - 3600;
	signed "k11"; whole(370);
	eq("the clock set back an hour: held no longer for it", ids(), "k11");

	-- the rows: some for each account, none for a registration that is gone
	start();
	local many = {};
	for i = 1, 21 do many[i] = enable("many" .. i, fields()) end
	sent = {};
	for i = 1, 21 do push(many[i], line("m" .. i)) end
	eq("twenty windows an account, and no wake without one", #sent, 20);
	stores.cloud_notify.ann = { [session.push_identifier] = wakes_too };
	hold();
	local DISABLE = "iq-set/self/urn:xmpp:push:0:disable";
	local function off() stores.cloud_notify.ann = {}; return true end
	if wrappers[DISABLE] then wrappers[DISABLE](off, DISABLE, { origin = session }) else off() end
	wakes = enable("wakes", fields()); sent = {}; push(wakes, line "again");
	eq("push disabled and enabled again: its old window is gone", ids(), "again");

	-- the grace period
	local function there()
		sessions.desktop = sessions.desktop or session_at("desktop");
		fire("pre-message/bare", { origin = sessions.desktop, stanza = msg(nil, "<composing xmlns='http://jabber.org/protocol/chatstates'/>", { to = ROOM }) });
	end
	start(); there();
	push(wakes, line "g1"); push(wakes, line("g2", { sign = "1" }));
	eq("in the room on another device: nothing at once, signed or not", ids(), "");
	whole(60); there(); whole(100);
	eq("nor while they are still there", ids(), "");
	whole(25);
	local both = ids();
	eq("both when they are not and have not read it", both == "g1 g2" or both == "g2 g1" or both, true);
	start(); there(); push(wakes, line("g3", { sign = "1" })); clock = clock + 1;
	fire("pre-message/bare", { origin = sessions.desktop, stanza = msg(nil, "<displayed xmlns='urn:xmpp:chat-markers:0' id='x'/>", { to = ROOM }) });
	whole(130);
	eq("read there: nothing", ids(), "");
	start(); there(); push(wakes, line("g4", { sign = "1" })); push(wakes, line("g5", { sign = "1", room = ROOM2 }));
	eq("a signed line of another room does not wait for them to leave this one", ids(), "g5");
	whole(125);
	eq("and this one's waits on for its own time", ids(), "g4");
	start(); for i = 1, 10 do signed("x" .. i) end ids();
	there(); push(wakes, line("g4", { sign = "1" })); push(wakes, line("g5", { sign = "1", room = ROOM2 }));
	eq("the brake holds every room's", ids(), "");
	whole(370);
	eq("and one wake is for all", ids(), "g5");
	start(); there(); push(wakes, line "g6"); push(wakes, line("g7", { room = ROOM2 }));
	eq("nor an unsigned one", ids(), "g7");
	push(wakes, line("g8", { room = ROOM2 }));
	eq("whose window is open then", ids(), "");
	start(); there(); push(wakes, line("g9", { sign = "1" })); there(); push(wakes, line("g10", { sign = "1" }));
	eq("another line of the same room waits with the first", ids(), "");
	sessions.desktop = nil;

	-- the App Server away
	local component = { connected = false };
	prosody.hosts[OURS] = { type = "component", modules = { component = component } };
	start();
	push(wakes, line "w1"); clock = clock + 1; push(wakes, line "w2"); push(wakes, line("w3", { sign = "1" }));
	whole(200);
	eq("apushd away: nothing", ids(), "");
	component.connected = true;
	whole(5);
	both = ids();
	eq("back: one wake for each kind, the newest", both == "w2 w3" or both == "w3 w2" or both, true);
	prosody.hosts[OURS] = nil;

	-- a sleeping session's queue
	local function sleeps(list)
		start(); session.hibernating = true; sessions.wakes = session; sent = {};
		-- as mod_cloud_notify: it asks about the queue first, then this module's own hook
		local function own() for _, m in ipairs(list) do push(wakes, m) end end
		local handlers = function (_, event) own(); return fire("smacks-hibernation-start", event) end
		local event = { origin = session, queue = list };
		if wrappers["smacks-hibernation-start"] then wrappers["smacks-hibernation-start"](handlers, "smacks-hibernation-start", event) else handlers(nil, event) end
		local direct = ids();
		sessions.wakes = nil;
		return direct;
	end
	eq("a queue of a signed and two unsigned lines: one wake, the signed", sleeps { line "q1", line("q2", { sign = "1" }), line "q3" }, "q2");
	eq("unsigned ones alone: the newest", sleeps { line "q4", line "q5" }, "q5");
	eq("nobody mentioned: none", sleeps { line("q6", { sign = "0" }) }, "");
	eq("beside a message the user hears of: none", sleeps { line("q7", { sign = "1" }), msg("dora@x.test/r") }, "");
	-- a contact's message that is only put off (they are in that chat on the desktop) stands for nothing
	sessions.desktop = session_at("desktop");
	local start_ = start;
	start = function ()
		start_();
		fire("pre-message/bare", { origin = sessions.desktop, stanza = msg(nil, "<composing xmlns='http://jabber.org/protocol/chatstates'/>", { to = "dora@x.test" }) });
	end
	eq("beside a message whose push is put off: the wake goes", sleeps { line("q9", { sign = "1" }), msg("dora@x.test/r") }, "q9");
	start = start_;
	sessions.desktop = nil;
	-- nor one held for the push window, nor a call held while the App Server is away
	start_ = start;
	start = function () start_(); push(wakes, msg("dora@x.test/r", nil, { id = "w0" })) end
	eq("beside one the push window holds: the wake goes", sleeps { line "q10", msg("dora@x.test/r") }, "q10");
	start = start_;
	local gone = { connected = false };
	prosody.hosts[OURS] = { type = "component", modules = { component = gone } };
	sleeps { line("q11", { sign = "1" }), msg("caller@x.test/r", PROPOSE:format("c11", described "audio")) };
	gone.connected = true;
	whole(5);
	local told = ids();
	eq("beside a call that is held: both, when the App Server is back", told == "q11 c11" or told == "c11 q11" or told, true);
	prosody.hosts[OURS] = nil;
	start(); session.hibernating = true; sessions.wakes = session; sent = {};
	fire("smacks-hibernation-stanza-queued", { origin = session, stanza = line("q8", { sign = "1" }) });
	eq("one queued while it sleeps", ids(), "q8");
	eq("a sealed wake does not shorten the session's hold", session.first_hibernated_push, nil);
	sessions.wakes = nil;

	-- which of a queue's lines is told, when the first choice is put off and then read
	local function asleep(list)   -- as sleeps, in the state there is
		session.hibernating = true; sessions.wakes = session;
		local loud = false;
		local handlers = function (_, event)
			for _, m in ipairs(list) do if push(wakes, m) then loud = true end end
			return fire("smacks-hibernation-start", event);
		end
		wrappers["smacks-hibernation-start"](handlers, "smacks-hibernation-start", { origin = session, queue = list });
		sessions.wakes = nil;
		return loud;
	end
	start(); there();
	asleep { line("A", { sign = "1", room = ROOM2 }), line("B", { sign = "1" }) };
	eq("two signed ones queued, the newer's room in its grace period: the other one's wake goes", ids(), "A");
	whole(125);
	eq("and the newer one has its own when they have left it unread", ids(), "B");
	start(); there();
	asleep { line("B", { sign = "1" }), line("A", { sign = "1", room = ROOM2 }) };
	eq("the older's in it: the newer one's wake goes", ids(), "A");
	whole(125);
	eq("and the older one still has its own", ids(), "B");
	start(); for i = 1, 10 do signed("y" .. i) end ids();
	asleep { line("A", { sign = "1", room = ROOM2 }), line("B", { sign = "1" }) };
	clock = clock + 1; reads("desktop", ROOM); whole(370);
	eq("held by the brake, the newer's room read: the other one's goes", ids(), "A");
	start(); there(); push(wakes, line("A1", { sign = "1" })); sessions.desktop = nil; push(wakes, line("A2", { sign = "1" }));
	eq("the desktop gone early: the room's next line goes at once", ids(), "A2");
	whole(800);
	eq("and the one that waited goes with it", ids(), "");
	start();   -- ten wakes in a row, the last window ending while the user is in the room
	for i = 1, 300 do push(wakes, line("l" .. i)); whole(10); if #sent >= 10 then break end end
	eq("ten in a row", #sent, 10); sent = {};
	push(wakes, line "last");
	for t = 1, 700 do if t % 50 == 0 then there() end pass(1) end
	ids(); push(wakes, line("other", { room = ROOM2 }));
	eq("another room's line then goes at once", ids(), "other");
	push(wakes, line("other2", { room = ROOM2 })); whole(590);
	eq("and its window is the long one", ids(), "");
	sessions.desktop = nil;

	-- Any order of all that. Two rules: a line that is not read elsewhere is
	-- followed by a wake at last (or by a push the user hears of, that goes
	-- there and then for the same queue); and none wakes twice, nor after it was
	-- read, nor after a newer one of its room and kind did.
	local ROOMS = { ROOM, ROOM2, "third@muc.test" };
	local function play(seed)
		math.randomseed(seed);
		start();
		session.hibernating = true;
		enable("wakes", fields { apushMentionsOnly = { ROOM .. " ann", ROOM2 .. " ann", ROOMS[3] .. " ann" } });
		wakes = stores.cloud_notify.ann[session.push_identifier];
		session.push_settings = wakes;
		sent = {};
		local gate = { connected = true };
		prosody.hosts[OURS] = { type = "component", modules = { component = gate } };
		local all, by_id, last, story, n, wrong = {}, {}, {}, {}, 0, nil;
		local function look()   -- what went since
			for _, o in ipairs(sent) do
				if o.s.kind == "sealed" then
					local l = by_id[o.s.id];
					if not l then wrong = "a wake for our own line " .. tostring(o.s.id); break end
					local k = l.room .. tostring(l.sign);
					if l.woke then wrong = wrong or l.id .. " woke twice" end
					if l.read then wrong = wrong or l.id .. " woke after it was read" end
					if last[k] and last[k] > l.n then wrong = wrong or l.id .. " woke after a newer one of its room" end
					l.woke, last[k] = true, math.max(last[k] or 0, l.n);
					for _, x in ipairs(all) do if x.n <= n then x.told = true end end
				end
			end
			sent = {};
		end
		local function new_line()
			n = n + 1;
			local l = { id = "z" .. n, n = n, room = ROOMS[math.random(3)], sign = math.random(3) > 1 and "1" or nil };
			all[n], by_id[l.id] = l, l;
			return l, line(l.id, { room = l.room, sign = l.sign });
		end
		local function step(name, f) story[#story + 1] = name; f(); look() end
		local function types(where)
			step("desktop types in " .. where, function ()
				sessions.desktop = sessions.desktop or session_at("desktop");
				fire("pre-message/bare", { origin = sessions.desktop,
					stanza = msg(nil, "<composing xmlns='http://jabber.org/protocol/chatstates'/>", { to = where }) });
			end);
		end
		local function read(where)
			step("read " .. where, function ()
				reads("desktop", where);
				for _, l in ipairs(all) do if l.room == where then l.read = true end end
			end);
		end
		-- the desktop online, in some of the rooms: a room's line comes to it there, else to the bare address
		local inside, own = {}, 0;
		local function comes(l)
			local m = line(l.id, { room = l.room, sign = l.sign });
			if inside[l.room] then
				m.attr.to = ME .. "/desktop";
				fire("message/full", { origin = {}, stanza = m });
			else
				fire("message/bare", { origin = {}, stanza = msg(l.room, "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mucsub:nodes:messages'><item id='1'>"
					.. tostring(m):gsub("^<message", "<message xmlns='jabber:client'", 1) .. "</item></items></event>", { type = "normal" }) });
			end
		end
		local function switch() gate.connected = not gate.connected; story[#story + 1] = "apushd " .. (gate.connected and "back" or "away") end
		-- something that puts wakes off, at most starts: the brake full, apushd away, the user in a room
		local r = math.random(4);
		if r == 1 then
			for i = 1, math.random(9, 10) do step("wake " .. i, function () local l, m = new_line(); push(wakes, m) end) end
		elseif r == 2 then switch();
		elseif r == 3 then types(ROOMS[math.random(3)]) end
		for _ = 1, math.random(3, 7) do   -- few, or a later line's wake hides a lost one
			clock = clock + 1;
			local r = math.random(14);
			if r == 12 then
				local where = ROOMS[math.random(3)];
				step("desktop " .. (inside[where] and "goes out of " or "enters ") .. where, function ()
					sessions.desktop = sessions.desktop or session_at("desktop");
					inside[where] = not inside[where] or nil;
				end);
			elseif r >= 13 and sessions.desktop then
				local l = new_line();
				step((inside[l.room] and "in the room " or "beside it ") .. l.id .. (l.sign and " signed " or " ") .. l.room, function () comes(l) end);
				if math.random(3) == 1 and inside[l.room] then   -- the desktop answers: its line comes back
					own = own + 1;
					local id, where = "own" .. own, l.room;
					step("answers in " .. where, function ()
						fire("pre-message/bare", { origin = sessions.desktop, stanza = msg(nil, BODY .. OMEMO2 .. any "1", { type = "groupchat", to = where, id = id }) });
						for _, x in ipairs(all) do if x.room == where then x.read = true end end
						local back = line(id, { room = where, sign = "1" });
						back.attr.from, back.attr.to = where .. "/desk", ME .. "/desktop";
						fire("message/full", { origin = {}, stanza = back });
					end);
				end
			elseif r <= 2 then
				local l, m = new_line();
				step("line " .. l.id .. (l.sign and " signed " or " ") .. l.room, function () push(wakes, m) end);
			elseif r <= 4 or r >= 10 then   -- (13 and 14 too, with no desktop)
				local q, ls, said = {}, {}, {};
				for _ = 1, math.random(4) do
					if math.random(4) == 1 then q[#q + 1] = msg("dora@x.test/r"); said[#said + 1] = "loud"
					else ls[#ls + 1], q[#q + 1] = new_line(); said[#said + 1] = ls[#ls].id .. (ls[#ls].sign and " signed " or " ") .. ls[#ls].room end
				end
				step("queue (" .. table.concat(said, ", ") .. ")", function ()
					local loud = asleep(q);
					for _, o in ipairs(sent) do if o.s.kind == "message" then loud = true end end
					if loud then for _, l in ipairs(ls) do l.told = true end end
				end);
				clock = clock + 1;
				if ls[1] and math.random(2) == 1 then read(ls[#ls].room) end   -- the newest one's
			elseif r == 5 then types(math.random(4) == 1 and "dora@x.test" or ROOMS[math.random(3)]);
			elseif r == 6 then read(ROOMS[math.random(3)]);
			elseif r == 7 then step("desktop leaves", function () sessions.desktop, inside = nil, {} end);
			elseif r == 8 then switch();
			else
				local s = ({ 1, 20, 61, 130, 400 })[math.random(5)];
				step("wait " .. s, function () for _ = 1, s do pass(1); look() end end);
			end
		end
		sessions.desktop, gate.connected, inside = nil, true, {};
		for _ = 1, 400 do pass(30); look() end   -- more than the brake's longest
		for _, l in ipairs(all) do
			if not (l.told or l.read) then wrong = wrong or l.id .. " never told" end
		end
		prosody.hosts[OURS] = nil;
		return wrong and "seed " .. seed .. ": " .. wrong .. ": " .. table.concat(story, "; ") or nil;
	end
	local bad, first = 0, nil;
	for seed = tonumber(arg[2] or 1), tonumber(arg[3] or 60) do
		local w = play(seed);
		if w then bad = bad + 1; if not first or #w < #first then first = w end end
	end
	eq("random days: every line told once at last (" .. bad .. " wrong)", first, nil);
	wakes = enable("wakes", fields());

	-- a session that does not acknowledge a signed correction: away only for a registration that asked
	local function marked(f)
		fresh();
		local i, s = enable("frozen", f);
		local q = { count_acked = function () return 0 end, count_unacked = function () return 1 end };
		s.smacks, s.outgoing_stanza_queue = "urn:xmpp:sm:3", q;
		require "prosody.util.filters".initialize(s);
		sessions.frozen = s;
		fire("resource-bind", { session = s });
		s.filter("stanzas/out", room(BODY .. OMEMO2 .. CORRECTS .. any "1"));
		pass(6);
		sessions.frozen = nil;
		stores.cloud_notify.ann[s.push_identifier] = nil;
		return i and s.apush_away_h ~= nil, #sent;
	end
	eq("a signed correction not acknowledged: a wake, the session away", table.concat({ tostring((marked(fields()))), #sent }, " "), "true 1");
	eq("without the flag as before: neither", table.concat({ tostring((marked(fields { apushSealed = false }))), #sent }, " "), "false 0");

	-- two accounts on the phone
	start();
	local eves = enable("wakes", fields(), "eve");
	sent = {};
	push(wakes, line "both"); push(eves, line("both", { to = "eve@home.test" }), "eve");
	eq("two accounts have two windows", ids(), "both both");

	-- turned off
	local function features()
		local reply = st.stanza("query");
		fire("account-disco-info", { reply = reply });
		local t = {};
		for f in reply:childtags("feature") do t[f.attr.var] = true end
		return tostring(t["https://ns.another.im/push/apush/0"]) .. " " .. tostring(t["https://ns.another.im/push/sealed/0"]);
	end
	fresh();
	eq("the account's disco#info names it", features(), "true true");
	options.apush_sealed_window = 0;
	fresh();
	eq("apush_sealed_window 0: not named", features(), "true nil");
	eq("and as before, the whole list", wrong(wakes, as_before), "");
	options.apush_sealed_window = nil;
	fresh();
	stores.cloud_notify.ann = {};
	hooks["cloud-notify-ping"] = ping;
end

---------------------------------------------------------------------------
-- A push made while the App Server, a component of this server, is not
-- connected (apushd restarting, or the whole deployment starting)
---------------------------------------------------------------------------
do
	local component = { connected = true };
	prosody.hosts["push.test"] = { type = "component", modules = { component = component } };
	sessions.phone, sessions.iphone = nil, nil;
	stores.cloud_notify.ann = {};
	local info = register(session_at("held"), "held", PUB);
	sessions.phone = nil;
	local HELD = "apush: the push service is not connected: held";
	hooks["cloud-notify-ping"] = { function (event)
		for _, i in pairs(event.push_services) do
			local s, why = push(i, nil);
			table.insert(pings, s and s.kind .. " " .. s.chat .. " " .. tostring(s.id) .. (s.count and " count " .. s.count or "") or why);
		end
	end };
	local function away() component.connected = false; pings = {} end
	local function back(s) component.connected = true; pass(s or 1) end
	local function got() return table.concat(pings, ", ") end
	local function why_not(i, stanza) local s, why = push(i, stanza); return s and "pushed " .. s.kind or why end
	local function whole(s) for _ = 1, s do pass(1) end end

	away();
	eq("a message is held", why_not(info, msg("h1@x.test/r", nil, { id = "a" })), HELD);
	eq("and the next of its chat", why_not(info, msg("h1@x.test/r", nil, { id = "b" })), HELD);
	whole(10);
	eq("nothing goes while the service is away", got(), "");
	back();
	eq("when it is back the chat's latest goes, once, with their count", got(), "message h1@x.test b count 2");
	whole(30);
	eq("and nothing after it", #pings, 1);

	away();
	push(info, msg("h2@x.test/r"));
	whole(3);
	reads("desktop", "h2@x.test");
	back();
	eq("one read elsewhere meanwhile is not sent", got(), "");

	away();
	push(info, msg("h3@x.test/r"));
	sessions.held = session_at("held");
	sessions.held.push_identifier = "push.test<held";
	back();
	eq("nor one whose app was opened", got(), "");
	sessions.held = nil;

	away();
	push(info, msg("h4@x.test/r"));
	whole(121);
	back();
	eq("nor one older than apush_deferred_max", got(), "");

	away();
	push(info, msg("h5@x.test/r", nil, { id = "old" }));
	component.connected = true;
	eq("a newer message after it is back goes at once", (push(info, msg("h5@x.test/r", nil, { id = "new" })) or {}).id, "new");
	pass(1);
	eq("and the held one, older, does not follow", got(), "");

	away();
	push(info, msg("h6@x.test/r"));
	stores.cloud_notify.ann = {};
	back();
	eq("a registration gone meanwhile gets none", got(), "");
	stores.cloud_notify.ann = { ["push.test<held"] = info };

	-- a window open when the service goes: its trailing push is the latest
	component.connected = true;
	push(info, msg("h7@x.test/r", nil, { id = "1" }));
	push(info, msg("h7@x.test/r", nil, { id = "2" }));   -- held for the window
	away();
	push(info, msg("h7@x.test/r", nil, { id = "3" }));
	whole(25);
	back();
	whole(25);
	eq("with a window open too it is the latest, once", got(), "message h7@x.test 3 count 3");
	component.connected = true;
	push(info, msg("h8@x.test/r", nil, { id = "1" }));
	push(info, msg("h8@x.test/r", nil, { id = "2" }));
	away();
	whole(21);
	back();
	eq("a window's trailing push that falls into it is held", got(), "message h8@x.test 2 count 2");

	local function call(id) return msg("caller@x.test/r", PROPOSE:format(id, described "audio")) end
	local function retract(id) fire("message/bare", { stanza = msg("caller@x.test/r", "<retract xmlns='urn:xmpp:jingle-message:0' id='" .. id .. "'/>") }) end
	away();
	eq("a call is held", why_not(info, call("hc1")), HELD);
	whole(5);
	back();
	eq("and rings when the service is back", got(), "call caller@x.test hc1");
	pings = {};
	retract("hc1");
	eq("its end then ends the ringing", got(), "callend caller@x.test hc1");
	away();
	push(info, call("hc2"));
	whole(2);
	retract("hc2");
	back();
	eq("one that ended meanwhile does not ring, nor is its end told", got(), "");
	away();
	push(info, call("hc3"));
	whole(61);
	back();
	eq("nor one older than a minute", got(), "");
	away();
	eq("a wake-up is not held", why_not(info, nil), "pushed wake");

	-- a chat with a grace period: the user types on the desktop, and does not read
	local function types(chat)
		sessions.desktop = sessions.desktop or session_at("desktop");
		fire("pre-message/bare", { origin = sessions.desktop,
			stanza = msg(nil, "<composing xmlns='http://jabber.org/protocol/chatstates'/>", { to = chat }) });
	end
	away();
	push(info, msg("g1@x.test/r", nil, { id = "A" }));
	whole(5);
	types("g1@x.test");
	whole(10);
	push(info, msg("g1@x.test/r", nil, { id = "B" }));
	whole(5);
	back();
	whole(125);
	eq("a newer message put off by the grace period is not lost behind an older held one", got(), "message g1@x.test B count 2");
	component.connected = true;
	whole(125);
	types("g2@x.test");
	whole(10);
	push(info, msg("g2@x.test/r", nil, { id = "A" }));   -- put off
	away();
	whole(90);
	sessions.desktop = nil;   -- gone: no grace period any more
	push(info, msg("g2@x.test/r", nil, { id = "B" }));
	whole(25);
	back();
	whole(5);
	eq("nor does an older one put off take a newer held one's place", got(), "message g2@x.test B count 2");

	-- one chat held, many messages: one timer
	local function waiting() local k = 0; for _, t in ipairs(timers) do if t.at <= clock + 0.5 then k = k + 1 end end return k end
	whole(130);
	away();
	local before = waiting();
	for _ = 1, 50 do push(info, msg("t1@x.test/r")) end
	eq("fifty messages of the one held chat start one timer", waiting() - before, 1);
	for i = 2, 40 do push(info, msg("t" .. i .. "@x.test/r")) end
	component.connected = true;
	pass(0.5);
	eq("so when it is back five go at a time", #pings, 5);
	whole(30);
	eq("and all in the end", #pings, 40);
	away();
	push(info, msg("t50@x.test/r"));
	eq("held again later: a timer again", waiting() - before, 1);
	back();
	eq("which sends it", #pings, 1);

	-- an error in one push stops none of the others
	away();
	push(info, msg("u1@x.test/r"));
	clock = clock + 1;
	push(info, msg("u2@x.test/r"));
	local broken = true;
	local regs = stores.cloud_notify.ann;
	stores.cloud_notify.ann = nil;
	setmetatable(stores.cloud_notify, { __index = function (_, user)
		if broken then broken = false; error("the store fails") end
		return user == "ann" and regs or nil;
	end });
	component.connected = true;
	local fine = pcall(whole, 3);
	eq("one whose push fails holds nobody else up", tostring(fine) .. " " .. got(), "true message u2@x.test " .. tostring((got():match("u2@x.test (%S+)"))) .. " count 1");
	setmetatable(stores.cloud_notify, nil).ann = regs;

	-- many: bounded, and not all at once
	away();
	for i = 1, 1005 do push(info, msg("many" .. i .. "@x.test/r")) end
	local last = why_not(info, msg("many1006@x.test/r"));
	eq("past a thousand held a push is lost", last, "apush: the push service is not connected: lost, too many are held");
	eq("one for a chat already held still takes its place", why_not(info, msg("many1@x.test/r")), HELD);
	push(info, call("hc4"));
	pings = {};
	component.connected = true;
	pass(1);
	eq("back, they go a few at a time", #pings, 5);
	whole(130);
	eq("until those that are still fresh are sent", #pings >= 500 and #pings <= 1000, true);

	prosody.hosts["push.test"] = { type = "component", modules = {} };
	eq("a component of Prosody's own kind is never away", why_not(info, msg("h9@x.test/r")), "pushed message");
	prosody.hosts["push.test"] = nil;
	eq("nor a service of another server", why_not(info, msg("h10@x.test/r")), "pushed message");
end

---------------------------------------------------------------------------
-- A room's message at the bare address while another device is online: it is
-- delivered there, and not archived, so mod_cloud_notify never asks about it
---------------------------------------------------------------------------
do
	for name in pairs(sessions) do sessions[name] = nil end
	stores.cloud_notify.ann, stores.cloud_notify.eve = {}, nil;
	local LOUNGE = "lounge@mux.test";
	local n, told = 0, {};
	local ping = hooks["cloud-notify-ping"];
	hooks["cloud-notify-ping"] = { function (event)
		for _, i in pairs(event.push_services) do
			local s = push(i, nil, event.user);
			if s then told[#told + 1] = i.node .. " " .. s.kind .. (s.mention and " mention" or "") .. " " .. tostring(s.id) end
		end
	end };
	local function got() local t = table.concat(told, ", "); told = {}; return t end
	local function wrapper(id, inner, room)
		n = n + 1; room = room or LOUNGE;
		return msg(room, "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mucsub:nodes:messages'><item id='i" .. n .. "'>"
			.. "<message xmlns='jabber:client' type='groupchat' from='" .. room .. "/bob' id='" .. id .. "'>" .. (inner or "<body>hi all</body>")
			.. "</message></item></items></event>", { type = "normal" });
	end
	local function notice(id, room)
		room = room or LOUNGE;
		return msg(room, "<mentions xmlns='urn:xmpp:mmn:0'><forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client' type='groupchat' from='"
			.. room .. "/bob' id='" .. id .. "'><body>ann: look</body></message></forwarded></mentions>", { type = "normal" });
	end
	local function arrives(stanza) fire("message/bare", { origin = {}, stanza = stanza }); return stanza end
	local away = session_at("away");
	local info = register(away, "p14", PUB);   -- the phone, its session over
	info.apush.mentions = { { chat = "names@mux.test", nick = "ann" } };
	sessions.desktop = session_at("desktop");

	arrives(wrapper "a1");
	eq("a room's message, the desktop online outside the room: the phone is told", got(), "p14 message a1");
	arrives(notice("a2", "names@mux.test"));
	eq("a mention in a mentions-only room too", got(), "p14 message mention a2");
	arrives(wrapper("a3", nil, "names@mux.test"));
	eq("but no message there", got(), "");
	info.apush.sealed = true;
	arrives(wrapper("a4", "<body>[encrypted]</body><encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'/><payload>eA==</payload></encrypted>"
		.. "<mention xmlns='https://ns.another.im/hints/0' any='1'/>", "names@mux.test"));
	eq("and an encrypted one is a sealed wake", got(), "p14 sealed a4");

	-- once, whichever way comes first
	local both = arrives(notice("b1", "two@mux.test"));
	eq("one that is archived as well", got(), "p14 message b1");
	eq("is not pushed again for the archive", select(2, push(info, both)), "apush: decided already");
	both = notice("b2", "three@mux.test");
	push(info, both);
	arrives(both);
	eq("nor by this way after the archive's", got(), "");

	-- whom it is not for
	arrives(msg("carl@x.test/r"));
	eq("a contact's message is the archive's matter", got(), "");
	arrives(msg("four@mux.test/bob", nil, { type = "groupchat" }));
	eq("a room's message to a session in it is that session's", got(), "");
	sessions.away = away;
	arrives(wrapper("c1", nil, "five@mux.test"));
	eq("the phone connected: it has the message itself", got(), "");
	away.hibernating = true;
	arrives(wrapper("c2", nil, "six@mux.test"));
	eq("the phone's session sleeping: its queue's matter", got(), "");
	sessions.away, away.hibernating = nil, nil;
	sessions.desktop = nil;
	prosody.hosts[HOST].sessions.ann = nil;
	arrives(wrapper("c3", nil, "seven@mux.test"));
	eq("no session at all: the offline way's matter", got(), "");
	prosody.hosts[HOST].sessions.ann = { sessions = sessions };
	sessions.desktop = session_at("desktop");

	-- the desktop in the room, or answering
	fire("pre-message/bare", { origin = sessions.desktop, stanza = msg(nil, "<composing xmlns='http://jabber.org/protocol/chatstates'/>", { to = "eight@mux.test" }) });
	arrives(wrapper("d1", nil, "eight@mux.test"));
	eq("the user busy in that room on the desktop: nothing at once", got(), "");
	clock = clock + 1;
	reads("desktop", "eight@mux.test");
	for _ = 1, 150 do pass(1) end
	eq("nor later, read there", got(), "");
	hooks["cloud-notify-ping"] = ping;
end

---------------------------------------------------------------------------
-- A room's line to a desktop that is IN the room, the phone's session over
-- (round-notes' case list, section 8)
---------------------------------------------------------------------------
do
	for name in pairs(sessions) do sessions[name] = nil end
	for name in pairs(hooks) do hooks[name] = nil end
	timers = {};
	load_module();
	stores.cloud_notify.ann = {};
	local HALL, told = "hall@muc.test", {};
	hooks["cloud-notify-ping"] = { function (event)
		for _, i in pairs(event.push_services) do
			local s = push(i, nil, event.user);
			if s and s.kind ~= "read" then told[#told + 1] = i.node .. " " .. s.kind .. (s.mention and " mention" or "") .. " " .. tostring(s.id) end
		end
	end };
	local function got() table.sort(told); local t = table.concat(told, ", "); told = {}; return t end
	local function whole(s) for _ = 1, s do pass(1) end end
	local marked = {};
	prosody.hosts[HOST].modules.pep = { get_pep_service = function ()
		return { get_items = function (_, _, _, id)
			return true, { [id] = marked[id] and st.stanza("item", { id = id }):tag("conference", { xmlns = "urn:xmpp:bookmarks:1" }):reset() or nil };
		end };
	end };
	local function enable(node, mentions, muted)
		local s = session_at(node);
		local i = register(s, node, PUB);
		i.apush.sealed = true;
		for _, r in ipairs(mentions or {}) do table.insert(i.apush.mentions, { chat = r, nick = "ann" }) end
		for _, r in ipairs(muted or {}) do table.insert(i.apush.muted, { chat = r }) end
		return i, s;
	end
	local desktop = session_at("desktop");
	sessions.desktop = desktop;
	local sid = 0;
	-- a room's groupchat message as it reaches a session in it
	local function line(id, a)
		a = a or {};
		sid = sid + 1;
		local room = a.room or HALL;
		return msg(room .. "/" .. (a.nick or "bob"), (a.inner or "<body>hi all</body>") .. (a.sid ~= false and "<stanza-id xmlns='urn:xmpp:sid:0' by='"
			.. room .. "' id='" .. (a.sid or "s" .. sid) .. "'/>" or "") .. (a.more or ""), { type = a.type or "groupchat", id = id, to = ME .. "/" .. (a.to or "desktop") });
	end
	local function reaches(m) fire("message/full", { origin = {}, stanza = m }); return m end
	local function sends(session, m) fire("pre-message/bare", { origin = session, stanza = m }) end

	marked[HALL] = true;
	enable "all";
	enable("only", { HALL });
	enable("none", nil, { HALL });
	local ENC = "<body>[encrypted]</body><encrypted xmlns='urn:xmpp:omemo:2'><header sid='1'/><payload>eA==</payload></encrypted>";
	local function sign(v) return "<mention xmlns='https://ns.another.im/hints/0' any='" .. v .. "'/>" end
	local NAMES = "<body>ann: look</body><reference xmlns='urn:xmpp:reference:0' type='mention' uri='xmpp:" .. ME .. "'/>";
	reaches(line "p1");
	eq("in the room: a plain line rings the phone on all, not mentions nor none", got(), "all message p1"); whole(21);
	reaches(line("m1", { inner = NAMES }));
	eq("a mention both but none", got(), "all message mention m1, only message mention m1"); whole(21);
	reaches(line("e1", { inner = ENC .. sign "1" }));
	eq("an encrypted one that mentions somebody", got(), "all message e1, only sealed e1"); whole(21);
	reaches(line("e0", { inner = ENC .. sign "0" }));
	eq("one that mentions nobody", got(), "all message e0"); whole(21);
	reaches(line("e", { inner = ENC }));
	eq("one with no word of it", got(), "all message e, only sealed e"); whole(80); got();
	stores.cloud_notify.ann = {};
	local all, phone = enable "all";

	-- once
	reaches(line("o1", { sid = "one" })); reaches(line("o1", { sid = "one", to = "laptop" }));
	eq("two devices in the room: once", got(), "all message o1"); whole(21); got();
	local wrapped = msg(HALL, "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mucsub:nodes:messages'><item id='1'>"
		.. "<message xmlns='jabber:client' type='groupchat' from='" .. HALL .. "/bob' id='o2'><body>hi</body><stanza-id xmlns='urn:xmpp:sid:0' by='"
		.. HALL .. "' id='two'/></message></item></items></event>", { type = "normal" });
	reaches(line("o2", { sid = "two" })); fire("message/bare", { origin = {}, stanza = wrapped });
	eq("in the room and at the bare address: once", got(), "all message o2"); whole(21); eq("and no more", got(), "");
	local FORGED = "<stanza-id xmlns='urn:xmpp:sid:0' by='eve@x.test' id='same'/>";
	reaches(line("f1", { inner = FORGED .. "<body>a</body>" })); eq("a sender's own stanza-id", got(), "all message f1"); whole(21);
	reaches(line("f2", { inner = FORGED .. "<body>b</body>" })); eq("silences no later line", got(), "all message f2"); whole(21);

	for _, to in ipairs { "desktop", "laptop" } do
		local m = line("x", { sid = false, to = to });
		m.attr.id = nil;
		reaches(m);
	end
	eq("a line with no id at all, two devices in the room: once", got(), "all message nil"); whole(21); eq("and not at the window's end", got(), "");

	-- never: our own, from any device
	sends(desktop, msg(nil, "<body>mine</body>", { type = "groupchat", to = HALL, id = "own1" }));
	clock = clock + 1;
	reaches(line("own1", { nick = "somenick" })); whole(150);
	eq("our own line coming back: never", got(), "");
	local laptop = session_at("laptop"); sessions.laptop = laptop;
	sends(laptop, msg(nil, "<body>mine</body>", { type = "groupchat", to = HALL, id = "own2" }));
	clock = clock + 1;
	reaches(line("own2", { nick = "somenick" })); whole(150);
	eq("nor one sent from another device", got(), "");
	sessions.laptop = nil;
	-- the desktop asks for a nick, and the room says what it is
	local MUC = "http://jabber.org/protocol/muc";
	local function enters(room, nick)
		fire("pre-presence/full", { origin = desktop, stanza = st.presence({ to = room .. "/" .. (nick or "annie") }):tag("x", { xmlns = MUC }):reset() });
	end
	local function is_in(room, nick, codes, type)
		local p = st.presence({ from = room .. "/" .. nick, to = ME .. "/desktop", type = type }):tag("x", { xmlns = MUC .. "#user" });
		for _, c in ipairs(codes or { "110" }) do p:tag("status", { code = c }):up() end
		fire("presence/full", { origin = {}, stanza = p:reset() });
	end
	local function subject(from, inner) fire("message/full", { origin = {}, stanza = msg(from, inner or "<subject/>", { type = "groupchat", to = ME .. "/desktop" }) }) end
	enters(HALL, "anna");           -- somebody has it: a conflict, and the desktop takes another
	enters(HALL, "annie"); is_in(HALL, "anna", {}); is_in(HALL, "annie"); subject(HALL);
	reaches(line("own3", { nick = "annie" })); whole(150);
	eq("nor one under the address the room gave a session", got(), "");
	reaches(line("an1", { nick = "anna" }));
	eq("who has the nick the room refused us is somebody else", got(), "all message an1"); whole(21); got();
	is_in(HALL, "annie", { "303", "110" }, "unavailable"); is_in(HALL, "ann2");
	reaches(line("own4", { nick = "ann2" })); whole(150);
	eq("after a change of nick the new one is ours", got(), "");
	reaches(line("an2", { nick = "annie" }));
	eq("and the old one somebody's", got(), "all message an2"); whole(21); got();
	is_in("carl@x.test", "home"); reaches(line("an3", { nick = "home", room = "carl@x.test" }));
	eq("only a room that was entered says so", next(desktop.apush_rooms or {}), HALL);
	reaches(line("own1", { room = "saved@muc.test" })); marked["saved@muc.test"] = true;
	got(); reaches(line("own2", { room = "saved@muc.test" }));
	eq("the same id in another room is somebody's", got(), "all message own2"); whole(21); got();

	-- never: old lines at a join
	local function delay(from) return "<delay xmlns='urn:xmpp:delay' from='" .. from .. "' stamp='2027-01-01T00:00:00Z'/>" end
	reaches(line("h1", { more = delay(HALL) }));
	eq("an old line the room sends at a join: never", got(), "");
	reaches(line("h2", { more = delay "gateway.test" }));
	eq("a gateway's delay is no such thing", got(), "all message h2"); whole(21);
	reaches(line("h3", { more = delay(HALL .. "/bob") }));
	eq("nor an occupant's", got() ~= "", true); whole(21); got();
	-- until the room's subject has come any delay is history: an Openfire's room names the author in it
	enters(HALL);
	reaches(line("h4", { more = delay "eve@x.test/home" }));
	reaches(line("h5", { more = delay "gateway.test" }));
	whole(70);
	reaches(line("h6", { more = delay "eve@x.test/home" }));
	eq("history before the subject, whoever the delay names, however long", got(), "");
	subject(HALL .. "/bob", "<subject>s</subject><body>words</body>"); whole(61); got();
	reaches(line("h7", { more = delay "eve@x.test/home" }));
	eq("a line with words is not the room's subject", got(), "");
	reaches(line "h8");
	eq("a line without one is a new line even then", got(), "all message h8"); whole(61); got();
	subject(HALL);
	reaches(line("h9", { more = delay "eve@x.test/home" }));
	eq("after the subject a person's delay is a line sent late, and new", got(), "all message h9"); whole(21); got();
	fire("pre-presence/full", { origin = desktop, stanza = st.presence({ to = HALL .. "/annie" }) });
	reaches(line("h10", { more = delay "eve@x.test/home" }));
	eq("a new nick or status is no new entering", got(), "all message h10"); whole(21); got();
	-- the subject passes while no phone is registered
	enters(HALL);
	local kept = stores.cloud_notify.ann; stores.cloud_notify.ann = {}; whole(31);
	subject(HALL .. "/bob", "<subject>s</subject>");
	stores.cloud_notify.ann = kept; whole(31);
	reaches(line("h11", { more = delay "eve@x.test/home" }));
	eq("a subject counts with no phone registered too", got(), "all message h11"); whole(21); got();
	reaches(line("s1", { inner = "<subject>new</subject>" }));
	reaches(line("s2", { inner = "<displayed xmlns='urn:xmpp:chat-markers:0' id='x'/>" }));
	reaches(line("s3", { type = "error" }));
	eq("a subject, a marker, an error", got(), "");

	-- never: a room the phone's app does not know
	reaches(line("u1", { room = "unknown@muc.test" }));
	eq("a room neither bookmarked nor on a list", got(), "");
	table.insert(all.apush.quiet, { chat = "listed@muc.test" });
	reaches(line("u2", { room = "listed@muc.test" }));
	eq("on a list it is known", got(), "all message u2"); whole(21); got();

	-- the desktop used, and not
	sends(desktop, msg(nil, "<composing xmlns='http://jabber.org/protocol/chatstates'/>", { type = "groupchat", to = HALL }));
	clock = clock + 5;
	reaches(line "d1");
	eq("typing there: held", got(), "");
	whole(125);
	eq("and told when unread", got(), "all message d1"); whole(21); got();
	reaches(line "d2"); got(); clock = clock + 1; reads("desktop", HALL); got();
	reaches(line "d3"); whole(60); reads("desktop", HALL); whole(130);
	eq("read there: not", got():find("message", 1, true), nil);
	whole(130); got();
	sends(desktop, msg(nil, "<composing xmlns='http://jabber.org/protocol/chatstates'/>", { type = "groupchat", to = HALL }));
	clock = clock + 0.02;
	reaches(line "d5"); for _ = 1, 650 do pass(0.2) end
	eq("a line at once after the typing is told at the end as well", got(), "all message d5"); whole(21); got();
	sends(desktop, msg(nil, "<composing xmlns='http://jabber.org/protocol/chatstates'/>", { type = "groupchat", to = HALL }));
	clock = clock + 5;
	reaches(line("d6", { more = "<delay xmlns='urn:xmpp:delay' from='" .. ME .. "' stamp='2030-01-01T00:00:00Z'/>" }));
	whole(20); reads("desktop", HALL); whole(130);
	eq("a forged mark of the future does not outlive the reading", got(), "");
	whole(130); desktop.hibernating = true;
	sends(desktop, msg(nil, "<composing xmlns='http://jabber.org/protocol/chatstates'/>", { type = "groupchat", to = HALL }));
	reaches(line "d4");
	eq("its connection gone: at once", got(), "all message d4"); whole(21); got();
	desktop.hibernating = nil; whole(130);

	-- the phone itself
	sessions.all = phone;
	reaches(line("i1", { to = "all" })); reaches(line "i2"); whole(21);
	eq("the phone connected: nothing", got(), "");
	local pid, pset = phone.push_identifier, phone.push_settings;
	phone.push_identifier, phone.push_settings = nil, nil;
	reaches(line "i4"); whole(21);
	eq("nor connected and its push not enabled yet", got(), "");
	phone.push_identifier, phone.push_settings = pid, pset;
	phone.hibernating = true;
	reaches(line "i3"); whole(21);
	eq("the phone asleep: its queue decides", got(), "");
	local function queued(m) fire("smacks-hibernation-stanza-queued", { origin = phone, stanza = m }) end
	whole(130); got();
	sends(desktop, msg(nil, "<body>mine</body>", { type = "groupchat", to = HALL, id = "own5" }));
	clock = clock + 1;
	queued(line("own5", { nick = "ann2", to = "all" })); whole(150);
	eq("our own line in its queue: never", got(), "");
	queued(line("q1", { to = "all" }));
	eq("another's there: told", got(), "all message q1"); whole(21); got();
	sessions.all, phone.hibernating = nil, nil;

	-- the cost: registrations are not read for every line, and never remembered past a change
	local reads_of, real = 0, stores.cloud_notify.ann;
	stores.cloud_notify.ann = nil;
	setmetatable(stores.cloud_notify, { __index = function (_, user) if user == "ann" then reads_of = reads_of + 1; return real end end });
	whole(31); reads_of = 0;
	for i = 1, 50 do reaches(line("c" .. i, { inner = "<body>x</body>" })) end
	eq("fifty lines ask the store once or twice", reads_of <= 2, true);
	setmetatable(stores.cloud_notify, nil).ann = {};
	whole(21); got();
	enable "new";
	reaches(line "n1");
	eq("a phone that enables push is known at once", got(), "new message n1"); whole(21); got();
	local DISABLE = "iq-set/self/urn:xmpp:push:0:disable";
	wrappers[DISABLE](function () stores.cloud_notify.ann = {}; return true end, DISABLE, { origin = phone });
	reaches(line "n2");
	eq("and one that disabled it forgotten", got(), "");
	prosody.hosts[HOST].modules.pep = nil;
end

---------------------------------------------------------------------------
-- Off (apush_enabled = false): push is mod_cloud_notify's alone
---------------------------------------------------------------------------
do
	local OWN, component = "push." .. HOST, { connected = true };
	prosody.hosts[OWN] = { type = "component", modules = { component = component } };
	prosody.hosts[HOST].type = "local";
	stores.cloud_notify.ann = {};
	-- a stock publish: what mod_cloud_notify would send, untouched, or why not
	local function publish(info, stanza)
		publishes = publishes + 1;
		local form = st.stanza("x", { xmlns = "jabber:x:data" }):tag("field", { var = "last-message-body" }):text_tag("value", "New Message!"):reset();
		local event = { username = "ann", push_info = info, original_stanza = stanza,
			notification_stanza = st.iq({ type = "set", id = "o" .. publishes, to = info.jid }),
			notification_payload = st.stanza("notification", { xmlns = "urn:xmpp:push:0" }):add_child(form) };
		local before = tostring(event.notification_payload);
		if fire("cloud_notify/push", event) then return event.reason end
		return tostring(event.notification_payload) == before and "as it was" or "changed";
	end
	local function enable(node, jid, fields)
		local session = session_at("off-" .. node);
		local form = st.stanza("x", { xmlns = "jabber:x:data", type = "submit" })
			:tag("field", { var = "pushModule" }):text_tag("value", "demo"):up();
		for var, v in pairs(fields or {}) do form:tag("field", { var = var }):text_tag("value", v):up() end
		local i = { jid = jid, node = node, options = st.preserialize(form) };
		local r = fire("cloud_notify/registration", { origin = session, push_info = i,
			stanza = st.iq({ type = "set", id = "e", from = session.full_jid }):tag("enable", { xmlns = "urn:xmpp:push:0" }):add_child(form):reset() });
		stores.cloud_notify.ann[jid .. "<" .. node] = i;
		session.push_identifier, session.push_settings = jid .. "<" .. node, i;
		return i, r, session;
	end
	local function afresh()
		for name in pairs(hooks) do hooks[name] = nil end
		for name in pairs(wrappers) do wrappers[name] = nil end
		timers = {};
		load_module();
	end
	local OURS = { apushEncryptionPublicKey = PUB, apushCalls = "also", apushMuted = "m@x.test" };
	afresh();
	local before = enable("made-on", OWN, OURS);

	options.apush_enabled = false;
	afresh();
	local hooked, wrapped = {}, {};
	for name in pairs(hooks) do hooked[#hooked + 1] = name end
	for name in pairs(wrappers) do wrapped[#wrapped + 1] = name end
	table.sort(hooked);
	eq("off: it looks at pushes, registrations, a new password and a deleted account, nothing else", table.concat(hooked, " ") .. " | " .. table.concat(wrapped, " "),
		"cloud_notify/push cloud_notify/registration user-deleted user-password-changed | ");
	eq("and starts no timer", #timers, 0);
	local plain = enable("plain", OWN);
	local M = msg("bob@x.test/r");
	eq("a plain registration's push goes as it is", publish(plain, M), "as it was");
	eq("a wake-up too", publish(plain, nil), "as it was");
	local GONE, KEPT = "apush: the push service is not connected", "apush: off, and a registration of our own at this server's push service";
	eq("one of ours at our own address gets none", publish(before, M), KEPT);
	eq("and stays", stores.cloud_notify.ann[OWN .. "<made-on"] == before, true);
	local far = enable("far", "push.elsewhere.test", OURS);
	eq("at another App Server it is pushed as any", publish(far, M), "as it was");
	eq("which is not told the lists nor the key", tostring(st.deserialize(far.options)):find("apush", 1, true), nil);
	eq("but what else it was given", tostring(st.deserialize(far.options)):find("pushModule", 1, true) ~= nil, true);
	eq("a plain one's options are left alone", tostring(st.deserialize(plain.options)):find("pushModule", 1, true) ~= nil and plain.apush, nil);
	local _, refused, session = enable("bad", OWN, { apushEncryptionPublicKey = "no key" });
	eq("no registration is refused", tostring(refused) .. " " .. #session.sent, "nil 0");
	component.connected = false;
	eq("our service away: no push, whose registration it may be", publish(plain, M), GONE);
	eq("another server's is not ours to know", publish(far, M), "as it was");
	component.connected = true;

	local made_off = enable("made-off", OWN, OURS);
	options.apush_enabled = nil;
	afresh();
	eq("on again: one from before is there, with its key", (push(before, msg("bob@x.test/r")) or {}).chat, "bob@x.test");
	eq("one made while it was off too", (push(made_off, msg("bob2@x.test/r")) or {}).chat, "bob2@x.test");
	eq("and its lists", select(2, push(made_off, msg("m@x.test/r"))), "apush: the chat is muted");
	prosody.hosts[OWN] = nil;
end

---------------------------------------------------------------------------
-- A line for many phones: making a box key stops the server, so one at a
-- time, and the server's other work between them
---------------------------------------------------------------------------
do
	for name in pairs(sessions) do sessions[name] = nil end
	for name in pairs(hooks) do hooks[name] = nil end
	timers = {};
	load_module();
	local told = {};
	hooks["cloud-notify-ping"] = { function (event)
		for _, i in pairs(event.push_services) do
			local n = st.iq({ type = "set", id = "x" }):tag("x", { xmlns = "x" }):reset();
			local e = { username = event.user, push_info = i, notification_stanza = n, notification_payload = st.stanza "notification" };
			if not fire("cloud_notify/push", e) then
				local form = e.notification_payload:get_child("x", "jabber:x:data");
				local kind = "message";
				for f in form:childtags "field" do if f.attr.var == "apushKind" then kind = f:get_child_text "value" end end
				told[#told + 1] = event.user .. " " .. kind;
			end
		end
	end };
	local PHONES = 20;
	for i = 1, PHONES do
		local user = "u" .. i;
		prosody.hosts[HOST].sessions[user] = { sessions = { desktop = { username = user, host = HOST, resource = "desktop", type = "c2s" } } };
		local account = user .. "@" .. HOST;
		stores.cloud_notify[user] = { ["push.test<" .. user] = { jid = "push.test", node = user,
			apush = { account = account, resource = "phone", key = base64.encode(real_seal.public_key(("%032d"):format(i))),
				calls = true, read = true, muted = {}, mentions = {}, quiet = {} } } };
	end
	local function says(id, from, to)
		for i = from or 1, to or PHONES do
			fire("message/bare", { origin = {}, stanza = msg("lounge@mux.test", "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:mucsub:nodes:messages'><item id='1'>"
				.. "<message xmlns='jabber:client' type='groupchat' from='lounge@mux.test/bob' id='" .. id .. "'><body>hi</body></message></item></items></event>",
				{ type = "normal", to = "u" .. i .. "@" .. HOST }) });
		end
	end
	local keys = box_keys;
	says "l1";
	eq("a line for twenty phones: one key made at once", box_keys - keys, 1);
	eq("and that phone told", #told, 1);
	local most = 0;
	for _ = 1, PHONES + 5 do
		local before = box_keys;
		pass(0.1);
		most = math.max(most, box_keys - before);
	end
	eq("then one at a time", most, 1);
	eq("each phone told once", #told, PHONES);
	eq("a key a phone", box_keys - keys, PHONES);
	told = {}; pass(21); told = {};
	says "l2";
	eq("the keys kept: the next line goes to all at once", #told, PHONES);
	told = {}; pass(21); told = {};
	for i = 1, PHONES do
		for _, info in pairs(stores.cloud_notify["u" .. i]) do info.apush.key = base64.encode(real_seal.public_key(("%032d"):format(100 + i))) end
	end
	says "l3";
	clock = clock + 0.01;
	fire("pre-message/bare", { origin = prosody.hosts[HOST].sessions.u20.sessions.desktop, stanza = msg("u20@" .. HOST .. "/desktop",
		"<displayed xmlns='urn:xmpp:chat-markers:0' id='x'/>", { type = "groupchat", to = "lounge@mux.test" }) });
	stores.cloud_notify.u19 = {};
	for _ = 1, PHONES + 5 do pass(0.1) end
	table.sort(told);
	local want = { "u20 read" }; -- its older notice is withdrawn
	for i = 1, PHONES - 2 do want[#want + 1] = "u" .. i .. " message" end
	table.sort(want);
	eq("read or disabled while it waited: not told, and all the others", table.concat(told, ","), table.concat(want, ","));
end

---------------------------------------------------------------------------
-- What is no message, or a poor one, on every way into the module: a
-- session's queue holds presences and iqs beside messages. An error in a
-- hook here ends the stream or loses the push, and shows in a log alone.
---------------------------------------------------------------------------
do
	for name in pairs(sessions) do sessions[name] = nil end
	for name in pairs(hooks) do hooks[name] = nil end
	timers = {};
	load_module();
	stores.cloud_notify.ann = {};
	local told = {};
	local desktop, asleep = session_at("desktop"), session_at("asleep");
	sessions.desktop, sessions.asleep = desktop, asleep;
	local info = register(asleep, "asleep", PUB);
	asleep.hibernating = true;
	hooks["cloud-notify-ping"] = { function (event)
		for _, i in pairs(event.push_services) do
			local s = push(i, nil, event.user);
			if s then told[#told + 1] = tostring(s.id) end
		end
	end };
	local MUC = "http://jabber.org/protocol/muc";
	local function odd()
		local all = {};
		for _, from in ipairs { "bob@x.test/a", "room@muc.test/bob", ME, ME .. "/desktop", "x.test", "@@", "" } do
			from = from ~= "" and from or nil;
			for _, to in ipairs { ME, ME .. "/asleep", ME .. "/gone", "room@muc.test/me", HOST, "" } do
				to = to ~= "" and to or nil;
				for _, t in ipairs { "", "unavailable", "subscribe", "error", "probe" } do
					local type = t ~= "" and t or nil;
					all[#all + 1] = st.presence { from = from, to = to, type = type };
					all[#all + 1] = st.presence({ from = from, to = to, type = type }):tag("x", { xmlns = MUC }):reset();
					all[#all + 1] = st.presence({ from = from, to = to, type = type }):tag("x", { xmlns = MUC .. "#user" }):tag("status"):up():tag("status", { code = "110" }):reset();
				end
				for _, t in ipairs { "get", "set", "result", "error" } do
					all[#all + 1] = st.stanza("iq", { from = from, to = to, type = t, id = "i" });
					all[#all + 1] = st.stanza("iq", { from = from, to = to, type = t }):tag("query", { xmlns = "x:y" }):reset();
				end
				for _, t in ipairs { "", "chat", "groupchat", "error", "headline" } do
					local type = t ~= "" and t or nil;
					all[#all + 1] = st.stanza("message", { from = from, to = to, type = type });
					all[#all + 1] = st.stanza("message", { from = from, to = to, type = type }):tag("subject"):reset();
					all[#all + 1] = st.stanza("message", { from = from, to = to, type = type }):tag("delay", { xmlns = "urn:xmpp:delay" }):up():tag("stanza-id", { xmlns = "urn:xmpp:sid:0" }):reset();
					all[#all + 1] = st.stanza("message", { from = from, to = to, type = type }):tag("event", { xmlns = "http://jabber.org/protocol/pubsub#event" }):tag("items", { node = "urn:xmpp:mucsub:nodes:messages" }):tag("item"):reset();
					all[#all + 1] = st.stanza("message", { from = from, to = to, type = type }):tag("received", { xmlns = "urn:xmpp:carbons:2" }):reset();
				end
			end
		end
		all[#all + 1] = st.stanza("r", { xmlns = "urn:xmpp:sm:3" });
		return all;
	end
	local broken = {};
	local tried = 0;
	local function try(way, f, ...)
		tried = tried + 1;
		errors = {};
		local ok, err = pcall(f, ...);
		if errors[1] then ok, err = false, errors[1] end
		if not ok and #broken < 3 then broken[#broken + 1] = way .. ": " .. tostring(err) end
	end
	local all = odd();
	for name, list in pairs(hooks) do
		local to = name:match("^p?r?e?%-?(%a+)/%a+$");
		for _, f in ipairs(list) do
			if to == "message" or to == "presence" or to == "iq" then
				for _, s in ipairs(all) do
					if s.name == to then
						try(name, f, { origin = desktop, stanza = s });
						try(name, f, { origin = { username = "ann", host = HOST, type = "c2s", log = function () end }, stanza = s });
						try(name, f, { origin = { type = "s2sin", send = function () end }, stanza = s });
					end
				end
			elseif name == "smacks-hibernation-stanza-queued" or name == "smacks-ack-delayed" then
				for _, s in ipairs(all) do try(name, f, { origin = asleep, stanza = s, queue = { s } }) end
			elseif name == "cloud_notify/push" then
				for _, s in ipairs(all) do try(name, f, { username = "ann", push_info = info, original_stanza = s,
					notification_stanza = st.iq { type = "set", id = "n" }, notification_payload = st.stanza "notification" }) end
			end
		end
	end
	for _, name in ipairs { "smacks-hibernation-start", "smacks-hibernation-end", "smacks-ack-delayed" } do
		for _, f in ipairs(hooks[name] or {}) do try(name, f, { origin = asleep, queue = all }) end
	end
	local wrapped = wrappers["smacks-hibernation-start"];
	try("one_wake", wrapped, function (_, e) for _, f in ipairs(hooks["smacks-hibernation-start"]) do f(e) end end, "smacks-hibernation-start", { origin = asleep, queue = all });
	eq("presences, iqs and poor messages break no hook (" .. (tried > 3000 and "thousands" or tried) .. " tried)", table.concat(broken, "; "), "");
	pass(200); told = {};
	fire("smacks-hibernation-stanza-queued", { origin = asleep, stanza = st.presence { from = "bob@x.test/a", to = ME .. "/asleep" } });
	fire("smacks-hibernation-stanza-queued", { origin = asleep, stanza = msg("dora@x.test/a", nil, { id = "after" }) });
	eq("and the message behind a presence is told", table.concat(told, ","), "after");
end

eq("no hook has failed in all this", table.concat(errors, "; ", 1, math.min(#errors, 3)), "");
print(string.format("%d of %d", ran - failed, ran));
os.exit(failed == 0 and 0 or 1);
