-- mod_apush.lua itself against Prosody's own util libraries, the server
-- around it a stub: what a registration, a stanza or a session does is seen
-- as the summary mod_cloud_notify would publish, opened with the device's
-- key. No network, no clock (tests/prosody-apush.sh has those).
--   lua5.4 test_module.lua DIR (in the Prosody image; tests/prosody-apush.sh runs it)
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
local function option(_, _, default) return default end
module.get_option_number, module.get_option_boolean = option, option;
function module:get_option_inherited_set() return require "prosody.util.set".new { "smacks" } end
function module:depends() end
function module:log() end
function module:add_feature() end
function module:require() return seal_lib end
function module:open_store(name)
	stores[name] = stores[name] or {};
	local s = stores[name];
	return { get = function (_, user) return s[user or "<host>"] end,
		set = function (_, user, data) s[user or "<host>"] = data; return true end };
end
function module:hook(name, f) hooks[name] = hooks[name] or {}; table.insert(hooks[name], f) end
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
assert(loadfile(dir .. "/mod_apush.lua", "t", env))();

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
	return sealed and json.decode((real_seal.open(DEV, base64.decode(sealed)))) or {}, nil, fields;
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
eq("a long nick is cut to 128 characters", s.name, ("я"):rep(128));
eq("an id over 128 bytes is left out", s.id, nil);
eq("an archive id over 128 bytes too", s.archive_id, nil);
s = push(info, msg("c2@x.test/r", NICK:format("Cee"), { id = ("i"):rep(128) }));
eq("a short nick stays", s.name, "Cee");
eq("an id of 128 bytes stays", s.id, ("i"):rep(128));
roster["c3@x.test"] = { name = "\xff\xfe" };
eq("a name that is no UTF-8 is left out", push(info, msg("c3@x.test/r")).name, nil);
s = push(info, msg("room@muc.test/" .. ("n"):rep(200), nil, { type = "groupchat" }));
eq("a room nick is cut", s.nick, ("n"):rep(128));
local PROPOSE = "<propose xmlns='urn:xmpp:jingle-message:0' id='%s'>%s</propose>";
local function described(media) return "<description xmlns='urn:xmpp:jingle:apps:rtp:1' media='" .. media .. "'/>" end
s = push(info, msg("c4@x.test/r", PROPOSE:format(("p"):rep(129), described "video" .. described "audio" .. described(("z"):rep(4000)))));
eq("a call's long id is left out", s.kind == "call" and s.id, nil);
eq("its media are audio and video alone", table.concat(s.media, " "), "audio video");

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
eq("and nothing left out that fits", s.name .. s.id, ("😀"):rep(128) .. ("i"):rep(128));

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
			.. "<message xmlns='jabber:client' type='" .. (a.inner_type or "groupchat") .. "' from='" .. (a.inner_from or room .. "/bob")
			.. "' to='" .. room .. "' id='n" .. n .. "'>" .. (inner or "<body>look here</body>")
			.. "</message></forwarded></mentions>" .. (a.extra or ""), { type = a.type or "normal" });
	end
	local function flags(s, why)
		return s and s.kind .. " " .. s.chat .. " " .. tostring(s.nick) .. (s.mention and " mention" or "") or why;
	end
	local NOTHING = "apush: nothing to wake for";
	eq("a forwarded mention in a mentions-only room is a push, flagged", flags(push(only, mmn(ROOM))), "message " .. ROOM .. " bob mention");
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

print(string.format("%d of %d", ran - failed, ran));
os.exit(failed == 0 and 0 or 1);
