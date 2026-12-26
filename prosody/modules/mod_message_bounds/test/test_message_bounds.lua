-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_message_bounds.lua itself against Prosody's own util.stanza, the server
-- around it a stub: a message just under and just over each bound from a
-- client, another server and a component, what the size does not hold for,
-- and the answer. Live: tests/message-bounds.sh.
--   lua5.4 test_message_bounds.lua DIR (in the Prosody image; the image's build runs it)
local dir = arg[1] or "..";
package.cpath = "/usr/lib/x86_64-linux-gnu/lua/5.4/?.so;" .. package.cpath;
package.path = "/usr/share/lua/5.4/?.lua;" .. package.path;
local st = require "prosody.util.stanza";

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
local HOST, ROOMS = "home.test", "conference.home.test";
local options, hooks = {}, {};
local module = { host = "*" };
function module:set_global() end -- luacheck: ignore 212/self
local logged = {};
function module:log(level, f, ...) logged[#logged + 1] = level .. " " .. f:format(...) end -- luacheck: ignore 212/self
function module:get_option_integer(name, default) return options[name] or default end -- luacheck: ignore 212/self
function module:hook(name, f, priority)
	local h = self.host .. " " .. name;
	hooks[h] = { f = f, priority = priority };
end
function module:context(host) return setmetatable({ host = host }, { __index = self }) end
local now = 0;
local env = setmetatable({ os = { time = function () return now end }, module = module, prosody = { hosts = { [HOST] = {}, [ROOMS] = {} }, full_sessions = { ["bob@" .. HOST .. "/phone"] = {} } } }, { __index = _G });
local function load_module(o) options, hooks = o, {}; assert(loadfile(dir .. "/mod_message_bounds.lua", "t", env))() end
load_module({});

local sent;
local function origin(type, conn) return { type = type, conn = conn, send = function (stanza) sent[#sent + 1] = stanza end } end
local client, server, component = origin("c2s", {}), origin("s2sin", {}), origin("component", {});
local own = origin("component");          -- a module's of this server, as the rooms'

-- pass | refused, as the router would come to it; or no_store: passed on with that hint added
local function ask(event, from, stanza)
	sent = {};
	local before = #stanza.tags;
	if hooks[event].f({ origin = from, stanza = stanza }) then return "refused" end
	if #stanza.tags == before then return "pass" end
	local both = stanza:get_child("no-store", "urn:xmpp:hints") and stanza:get_child("no-copy", "urn:xmpp:hints");
	while #stanza.tags > before do table.remove(stanza.tags); table.remove(stanza) end   -- as it was, for the next to ask
	return both and "no_store" or "changed";
end
local function same(all)
	for i = 2, #all do if all[i] ~= all[1] then return table.concat(all, " ") end end
	return all[1];
end
-- a client's; another server's and a component's, at a host of ours and on the way to another server
local function judge(stanza)
	return same({ ask(HOST .. " pre-" .. stanza.name .. "/bare", client, stanza), ask(ROOMS .. " pre-" .. stanza.name .. "/full", client, stanza) });
end
local function others(stanza)
	return same({
		ask(ROOMS .. " " .. stanza.name .. "/full", server, stanza), ask(HOST .. " " .. stanza.name .. "/bare", component, stanza),
		ask(HOST .. " " .. stanza.name .. "/host", server, stanza), ask(ROOMS .. " route/remote", component, stanza),
	});
end

local function message(type) return st.message({ type = type or "chat", id = "m1", from = "ann@peer.test/phone", to = "bob@" .. HOST }) end
local function large(n) return st.stanza("pack", { xmlns = "test" }):text(("a"):rep(n or 300000)) end
local function sized(size)  -- a message of SIZE bytes
	local m = message():add_child(large(0));
	return message():add_child(large(size - #tostring(m) - #"<pack xmlns='test'></pack>" + #"<pack xmlns='test'/>"));
end
local function many(n) local m = message(); for _ = 2, n do m:tag("a"):up() end return m end
local function deep(n) local m = message(); for _ = 2, n do m:tag("a") end return m:reset() end

---------------------------------------------------------------------------
-- The bounds
---------------------------------------------------------------------------
eq("the test's message is as long as it says", #tostring(sized(262144)), 262144);
eq("262144 bytes", judge(sized(262144)), "pass");
eq("262145 bytes", judge(sized(262145)), "refused");
eq("4096 elements", judge(many(4096)), "pass");
eq("4097 elements", judge(many(4097)), "refused");
eq("64 levels", judge(deep(64)), "pass");
eq("65 levels", judge(deep(65)), "refused");

---------------------------------------------------------------------------
-- What the size does not hold for
---------------------------------------------------------------------------
local PUBSUB, FORWARD = "http://jabber.org/protocol/pubsub#event", "urn:xmpp:forward:0";
local function event(payload)
	return st.stanza("event", { xmlns = PUBSUB }):tag("items", { node = "n" }):tag("item", { id = "i" }):add_child(payload):reset();
end
local function inner(m) m = st.clone(m); m.attr.xmlns = "jabber:client"; return m end
eq("a large pubsub event", judge(message():add_child(event(large()))), "pass");
eq("one with a body beside it", judge(message():add_child(event(large())):tag("body"):text("hi"):up()), "refused");
eq("one with something encrypted", judge(message():add_child(event(large())):tag("encrypted", { xmlns = "urn:xmpp:omemo:2" }):up()), "refused");
eq("a small one with something large beside it", judge(message():add_child(event(large(1))):add_child(large())), "refused");
eq("an event of another namespace", judge(message():tag("event", { xmlns = "test" }):add_child(large()):reset()), "refused");
-- twice the elements, a pack of 512 stickers and more: message, event, items and item, and the rest
local function pack(n)   -- as a client publishes it: nine elements a sticker
	local p = st.stanza("pack", { xmlns = "urn:xmpp:stickers:0" });
	for _ = 1, n do
		p:tag("item"):tag("file", { xmlns = "urn:xmpp:file:metadata:0" }):text_tag("media-type", "image/webp"):text_tag("desc", "d")
			:text_tag("size", "1"):text_tag("dimensions", "1x1"):text_tag("hash", "h", { xmlns = "urn:xmpp:hashes:2", algo = "sha-256" }):up()
			:tag("sources", { xmlns = "urn:xmpp:sfs:0" }):tag("url-data", { xmlns = "http://jabber.org/protocol/url-data", target = "u" }):up():up():up();
	end
	return p;
end
local function other(n) local b = st.stanza("b", { xmlns = "test" }); for _ = 2, n do b:tag("a"):up() end return b end
eq("an event of 512 stickers", judge(message():add_child(event(pack(512)))), "pass");
eq("of 8192 elements", judge(message():add_child(event(other(8188)))) .. " " .. judge(message():add_child(event(other(8189)))), "pass refused");
eq("others: of 8256", others(message():add_child(event(other(8252)))) .. " " .. others(message():add_child(event(other(8253)))), "pass refused");
eq("of 4200 with a body beside it", judge(message():add_child(event(other(4200))):text_tag("body", "b")), "refused");
local function beside(m, n) for _ = 1, n do m:tag("a"):up() end return m end
eq("beside it no more than any message has", judge(beside(message():add_child(event(pack(300))), 4095)) .. " "
	.. judge(beside(message():add_child(event(other(1))), 4096)), "pass refused");
eq("MUC/Sub's of 4200", judge(message():add_child(event(inner(many(4200))))), "refused");
eq("an event nested too deeply", judge(message():add_child(event(deep(61)))), "refused");
eq("MUC/Sub's event with a message that fits", judge(message():add_child(event(inner(sized(262000))))), "pass");
eq("with one that does not", judge(message():add_child(event(inner(sized(262200))))), "refused");
eq("with an event in it", judge(message():add_child(event(inner(message():add_child(event(large())))))), "pass");
eq("with something large beside it", judge(message():add_child(event(inner(sized(1000)))):add_child(large())), "refused");
for _, name in ipairs({ "received", "sent" }) do
	local function carbon(m)
		return message():tag(name, { xmlns = "urn:xmpp:carbons:2" }):tag("forwarded", { xmlns = FORWARD }):add_child(inner(m)):reset();
	end
	eq("a carbon (" .. name .. ") of a message that fits", judge(carbon(sized(262000))), "pass");
	eq("of one that does not", judge(carbon(sized(262200))), "refused");
	eq("with something large beside it", judge(carbon(sized(1000)):add_child(large())), "refused");
end
eq("a carbon of nothing", judge(message():tag("sent", { xmlns = "urn:xmpp:carbons:2" }):up():add_child(large())), "refused");
eq("any other wrapper counts whole", judge(message():tag("privilege", { xmlns = "urn:xmpp:privilege:2" })
	:tag("forwarded", { xmlns = FORWARD }):add_child(inner(sized(262000))):reset()), "refused");

---------------------------------------------------------------------------
-- The margin of another server and of a component
---------------------------------------------------------------------------
eq("others: 266240 bytes", others(sized(262144 + 4096)) .. " " .. others(sized(262144 + 4097)), "pass refused");
eq("others: 4160 elements", others(many(4160)) .. " " .. others(many(4161)), "pass refused");
eq("others: 72 levels", others(deep(72)) .. " " .. others(deep(73)), "pass refused");

---------------------------------------------------------------------------
-- What an archive sends to who asked it, past a bound: passed on, not to be kept
---------------------------------------------------------------------------
local function result(change, inner_)
	local m = st.message({ from = "room@peer.test", to = "bob@" .. HOST .. "/phone", id = "m1" })
		:tag("result", { xmlns = "urn:xmpp:mam:2", id = "1" }):tag("forwarded", { xmlns = FORWARD }):add_child(inner_ or many(4200)):reset();
	if change then change(m) end
	return m;
end
local function hint(name, xmlns) return function (m) m:tag(name, { xmlns = xmlns or "urn:xmpp:hints" }):up() end end
eq("an archive's result", others(result()), "no_store");
eq("with a hint not to copy it", others(result(hint("no-copy"))), "no_store");
eq("with one not to keep it", others(result(hint("no-store"))), "no_store");
eq("with both", others(result(function (m) hint("no-store")(m); hint("no-copy")(m) end)), "pass");
local function to(jid) return function (m) m.attr.to = jid end end
eq("to another server", others(result(to("eve@other.test/r"))), "no_store");
eq("to a resource that is not there", others(result(to("bob@" .. HOST .. "/nobody"))), "refused");
eq("to somebody who is away", others(result(to("dan@" .. HOST .. "/phone"))), "refused");
eq("to an occupant of a room here", others(result(to("hall@" .. ROOMS .. "/bob"))), "refused");
eq("nested too deeply, whoever asked", others(result(nil, deep(69))) .. " " .. others(result(nil, deep(70))), "pass refused");
eq("one within the bounds", others(result(nil, many(100))), "pass");
eq("from a client", judge(result()), "refused");
eq("to nobody who asked", others(result(function (m) m.attr.to = "bob@" .. HOST end)), "refused");
eq("from an address with a resource", others(result(function (m) m.attr.from = "room@peer.test/x" end)), "refused");
eq("with a hint to keep it", others(result(hint("store"))), "refused");
eq("with a hint of another namespace", others(result(hint("no-store", "test"))), "refused");
eq("with a subject", others(result(function (m) m:text_tag("subject", "s") end)), "refused");
eq("with a body", others(result(function (m) m:text_tag("body", "b") end)), "refused");
eq("with something large beside it", others(result(function (m) m:add_child(large()) end, message())), "refused");

---------------------------------------------------------------------------
-- An iq that publishes: all but the size; a presence: all of it, and no answer
---------------------------------------------------------------------------
local function iq(type, name, payload)
	return st.iq({ type = type, id = "i1", from = "ann@peer.test/p", to = "bob@" .. HOST })
		:tag("pubsub", { xmlns = "http://jabber.org/protocol/pubsub" }):tag(name, { node = "n" }):tag("item"):add_child(payload):reset();
end
eq("a publish of 512 stickers", judge(iq("set", "publish", pack(512))), "pass");
eq("a publish of 8192 elements", judge(iq("set", "publish", many(8188))) .. " " .. judge(iq("set", "publish", many(8189))), "pass refused");
eq("others: of 8256", others(iq("set", "publish", many(8252))) .. " " .. others(iq("set", "publish", many(8253))), "pass refused");
eq("of 64 levels", judge(iq("set", "publish", deep(60))) .. " " .. judge(iq("set", "publish", deep(61))), "pass refused");
eq("of any size", judge(iq("set", "publish", large())), "pass");
local function vcard(n)
	local v = st.iq({ type = "set", id = "i1", from = "ann@peer.test/p" }):add_child(other(n - 1));
	v.tags[1].name, v.tags[1].attr = "vCard", { xmlns = "vcard-temp" };
	return v;
end
eq("a vCard, which Prosody publishes", judge(vcard(8192)) .. " " .. judge(vcard(8193)), "pass refused");
eq("a retract", judge(iq("set", "retract", many(8300))), "pass");
eq("a get", judge(iq("get", "publish", many(8300))), "pass");
eq("a component's as the user", others(st.iq({ type = "set", id = "i1", from = "gw." .. HOST, to = "bob@" .. HOST })
	:tag("privileged_iq", { xmlns = "urn:xmpp:privilege:2" }):add_child(iq("set", "publish", many(8300))):reset()), "refused");
ask(HOST .. " iq/bare", server, iq("set", "publish", many(8300)));
eq("its answer", sent[1] and table.concat({ sent[1].name, sent[1].attr.type, sent[1].attr.to, sent[1].attr.id, #sent[1].tags,
	table.concat({ sent[1]:get_error() }, " ", 1, 3) }, " "), "iq error ann@peer.test/p i1 1 modify policy-violation The message is too large");
-- any other iq: the depth alone; an answer to a request, none to an answer
for _, type in ipairs({ "get", "set", "result", "error" }) do
	local function plain(n) return st.iq({ type = type, id = "i1", from = "ann@peer.test/p", to = "bob@" .. HOST .. "/phone" }):add_child(deep(n - 1)) end
	eq("an iq, " .. type .. ", of 64 levels", judge(plain(64)) .. " " .. judge(plain(65)), "pass refused");
	eq("others: of 72", others(plain(72)) .. " " .. others(plain(73)), "pass refused");
	eq("its sender is told", #sent, (type == "get" or type == "set") and 1 or 0);
end
eq("an iq of any number of elements", judge(st.iq({ type = "get", id = "i1", from = "a@b", to = "bob@" .. HOST }):add_child(other(8300))), "pass");
for _, type in ipairs({ "subscribe", "available" }) do
	local function presence(payload)
		return st.presence({ type = type ~= "available" and type or nil, from = "eve@peer.test", to = "bob@" .. HOST }):add_child(payload);
	end
	eq("a presence, " .. type, others(presence(many(4000))), "pass");
	eq("of too many elements", others(presence(many(4200))) .. " " .. judge(presence(many(4200))), "refused refused");
	eq("nested too deeply", others(presence(deep(80))), "refused");
	eq("too large", others(presence(large())), "refused");
	eq("and nobody is told", #sent, 0);
end

---------------------------------------------------------------------------
-- As many attributes as elements, all together
---------------------------------------------------------------------------
local function attributes(n) local a = {}; for i = 1, n do a["a" .. i] = "1" end return message():tag("a", a):up() end
eq("4000 attributes", judge(attributes(4000)) .. " " .. judge(attributes(4097)), "pass refused");

-- as Prosody's parser builds it: the namespace on every element
local keys = message():tag("encrypted", { xmlns = "o" }):tag("header", { xmlns = "o" });
for i = 1, 2000 do keys:tag("key", { xmlns = "o", rid = tostring(i), prekey = "true" }):up() end
eq("a namespace is no attribute", judge(keys:reset()), "pass");

---------------------------------------------------------------------------
-- The log: five lines a minute
---------------------------------------------------------------------------
now, logged = 6000, {};
judge(many(4097)); logged = {};    -- (the minute before had more)
for _ = 1, 4 do judge(many(4097)) end
eq("five lines a minute", #logged, 3);
eq("what one says", logged[1], "info a message from ann@peer.test/phone to bob@home.test is refused: too many elements");
now, logged = 6060, {};
judge(many(4097));
eq("then how many there were", logged[1], "info 5 more were refused, not in this log");

---------------------------------------------------------------------------
-- Two thousand devices
---------------------------------------------------------------------------
load_module({ message_max_size = 0 });
local omemo = message():tag("encrypted", { xmlns = "eu.siacs.conversations.axolotl" }):tag("header", { sid = "1" });
for i = 1, 2000 do omemo:text_tag("key", ("a"):rep(132), { rid = tostring(2147480000 + i) }) end
eq("an OMEMO message to 2000 devices, by its structure", judge(omemo:reset()), "pass");
load_module({});

---------------------------------------------------------------------------
-- The answer
---------------------------------------------------------------------------
ask(HOST .. " message/bare", server, many(4200):tag("body"):text("hi"):up():tag("thread"):text("t"):up());
eq("one answer", #sent, 1);
local a = sent[1] or message();
eq("an error to the sender", a.name .. " " .. tostring(a.attr.type) .. " " .. a.attr.from .. " " .. a.attr.to .. " " .. a.attr.id,
	"message error bob@home.test ann@peer.test/phone m1");
eq("with nothing of the message", #a.tags, 1);
eq("policy-violation", table.concat({ a:get_error() }, " ", 1, 3), "modify policy-violation The message is too large");
local err = many(4200); err.attr.type = "error";
eq("an error is refused too", ask(HOST .. " message/bare", server, err), "refused");
eq("and not answered", #sent, 0);

---------------------------------------------------------------------------
-- What is not looked at
---------------------------------------------------------------------------
eq("a message of this server's own", ask(HOST .. " message/bare", own, many(4097)), "pass");
eq("the answer to another server, routed with no origin", ask(HOST .. " route/remote", nil, message()), "pass");
eq("a client's, where it was looked at before", ask(HOST .. " message/bare", client, many(4097)), "pass");
eq("any other iq", others(st.iq({ type = "set", id = "1", from = "a@b", to = "bob@" .. HOST }):add_child(many(4200))), "pass");
hooks["* host-activated"].f("later.test");
eq("a host that comes later", ask("later.test message/bare", server, many(4200)), "refused");

---------------------------------------------------------------------------
-- The settings
---------------------------------------------------------------------------
load_module({ message_max_size = 0, message_max_elements = 0, message_max_depth = 0 });
eq("0: any size", judge(sized(262200)), "pass");
eq("0: any number", judge(many(4097)), "pass");
eq("0: any depth", judge(deep(65)), "pass");
load_module({ message_max_size = 2000, message_max_elements = 10, message_max_depth = 5 });
eq("other numbers: 2000 bytes", judge(sized(2000)) .. " " .. judge(sized(2001)), "pass refused");
eq("other numbers: 10 elements", judge(many(10)) .. " " .. judge(many(11)), "pass refused");
eq("other numbers: 5 levels", judge(deep(5)) .. " " .. judge(deep(6)), "pass refused");

load_module({});
local text = message():tag("body"):text(("word "):rep(40)):up():tag("active", { xmlns = "http://jabber.org/protocol/chatstates" }):up()
	:tag("request", { xmlns = "urn:xmpp:receipts" }):up();
local t = os.clock();
for _ = 1, 20000 do ask(HOST .. " pre-message/bare", client, text) end
print(("      an ordinary message of %d bytes: %.1f us"):format(#tostring(text), (os.clock() - t) / 20000 * 1e6));

print(("%d checks, %d failed"):format(ran, failed));
os.exit(failed == 0);
