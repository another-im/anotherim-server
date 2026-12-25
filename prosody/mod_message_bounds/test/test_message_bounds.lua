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
function module:log() end -- luacheck: ignore 212/self
function module:get_option_integer(name, default) return options[name] or default end -- luacheck: ignore 212/self
function module:hook(name, f, priority)
	local h = self.host .. " " .. name;
	hooks[h] = { f = f, priority = priority };
end
function module:context(host) return setmetatable({ host = host }, { __index = self }) end
local env = setmetatable({ module = module, prosody = { hosts = { [HOST] = {}, [ROOMS] = {} } } }, { __index = _G });
local function load_module(o) options, hooks = o, {}; assert(loadfile(dir .. "/mod_message_bounds.lua", "t", env))() end
load_module({});

local sent;
local function origin(type, conn) return { type = type, conn = conn, send = function (stanza) sent[#sent + 1] = stanza end } end
local client, server, component = origin("c2s", {}), origin("s2sin", {}), origin("component", {});
local own = origin("component");          -- a module's of this server, as the rooms'

-- pass | refused, as the router would come to it
local function ask(event, from, stanza)
	sent = {};
	return hooks[event].f({ origin = from, stanza = stanza }) and "refused" or "pass";
end
local function judge(stanza)
	local all = {
		ask(HOST .. " pre-message/bare", client, stanza), ask(ROOMS .. " message/full", server, stanza),
		ask(HOST .. " message/bare", component, stanza), ask(ROOMS .. " route/remote", component, stanza),
	};
	for i = 2, #all do if all[i] ~= all[1] then return table.concat(all, " ") end end
	return all[1];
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
eq("an event of too many elements", judge(message():add_child(event(many(4096)))), "refused");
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

local result = message():tag("result", { xmlns = "urn:xmpp:mam:2", id = "1" }):add_child(many(4097)):add_child(large()):reset();
eq("an archive's result from an address with a resource", judge(result), "refused");
result.attr.from = "room@peer.test";
eq("from a room of another server", ask(HOST .. " message/full", server, result), "pass");
eq("from a component's room", ask(HOST .. " message/full", component, result), "pass");
eq("from a client", ask(HOST .. " pre-message/full", client, result), "refused");
eq("with a body beside it", ask(HOST .. " message/full", server, st.clone(result):tag("body"):up()), "refused");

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
ask(HOST .. " message/bare", server, many(4097):tag("body"):text("hi"):up():tag("thread"):text("t"):up());
eq("one answer", #sent, 1);
local a = sent[1] or message();
eq("an error to the sender", a.name .. " " .. tostring(a.attr.type) .. " " .. a.attr.from .. " " .. a.attr.to .. " " .. a.attr.id,
	"message error bob@home.test ann@peer.test/phone m1");
eq("with nothing of the message", #a.tags, 1);
eq("not-acceptable", table.concat({ a:get_error() }, " ", 1, 3), "modify not-acceptable The message is too large");
local err = many(4097); err.attr.type = "error";
eq("an error is refused too", ask(HOST .. " message/bare", server, err), "refused");
eq("and not answered", #sent, 0);

---------------------------------------------------------------------------
-- What is not looked at
---------------------------------------------------------------------------
eq("a message of this server's own", ask(HOST .. " message/bare", own, many(4097)), "pass");
eq("the answer to another server, routed with no origin", ask(HOST .. " route/remote", nil, message()), "pass");
eq("a client's, where it was looked at before", ask(HOST .. " message/bare", client, many(4097)), "pass");
eq("a component's iq to another server", ask(HOST .. " route/remote", component, st.iq({ type = "set", id = "1", from = "a@b" }):add_child(large())), "pass");
local n = 0; for name in pairs(hooks) do if name:find("iq", 1, true) or name:find("presence", 1, true) then n = n + 1 end end
eq("no iq, no presence", n, 0);
hooks["* host-activated"].f("later.test");
eq("a host that comes later", ask("later.test message/bare", server, many(4097)), "refused");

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
