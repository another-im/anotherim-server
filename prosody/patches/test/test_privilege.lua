-- mod_privilege, the community module as patches/mod_privilege-nodes.patch
-- leaves it, on Prosody's own util libraries, the server around it a stub:
-- what a component with permission for single pubsub nodes may send as a
-- user, by iq and by message. The cases are openfire/privilege-plugin's GrantTest's and
-- ejabberd/patches/test/mod_privilege_tests.erl's. No network
-- (tests/prosody.sh asks a live server).
--   lua5.4 test_privilege.lua DIR (in the Prosody image; the image's build runs it)
local dir = arg[1];
package.cpath = "/usr/lib/x86_64-linux-gnu/lua/5.4/?.so;" .. package.cpath;
package.path = "/usr/share/lua/5.4/?.lua;" .. package.path;
-- the module asks for util.* and core.*, as before Prosody 13
table.insert(package.searchers, function (name)
	if name:find("^util%.") then return function () return require("prosody." .. name) end end
end);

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

local PUBSUB, BOOKMARKS, KEYS = "http://jabber.org/protocol/pubsub", "urn:xmpp:bookmarks:1", "urn:xmpp:openpgp:0:public-keys";
local USER = "ann@home.test";
local parse = require "prosody.util.xml".parse;

package.loaded["core.rostermanager"] = {};
package.loaded["core.usermanager"] = { user_exists = function (user) return user == "ann" end };
prosody = { hosts = { ["home.test"] = {} }, full_sessions = {} };
local warned = 0;
local options = { privileged_entities = {
	["nodes.home.test"] = { message = "outgoing"; iq = { [PUBSUB] = { nodes = { [BOOKMARKS] = "both", [KEYS] = "set", [KEYS .. ":*"] = "set", ["urn:x:read"] = "get",
		["*"] = "both", [":*"] = "both", ["urn:x*"] = "both", ["urn:*:y"] = "both" } } } };
	["whole.home.test"] = { message = "outgoing"; iq = { [PUBSUB] = "both", ["urn:xmpp:blocking"] = "both" } };
	["none.home.test"] = { iq = { [PUBSUB] = { nodes = {} } } };
	["elsewhere.home.test"] = { iq = { ["urn:xmpp:blocking"] = { nodes = { [BOOKMARKS] = "both" } } } };
} };
local hooks, routed = {}, nil;
module = { _log = function () end };
function module:get_host() return "home.test" end
module.host = "home.test";
function module:get_host_type() return "local" end
function module:shared() return {} end
function module:get_option(name) return options[name] end
function module:log(level) if level == "warn" then warned = warned + 1 end end
function module:hook(name, f) hooks[name] = f end
function module:send_iq(iq) routed = iq; return { next = function () end } end
assert(loadfile(dir .. "/mod_privilege.lua"))();
eq("four names with a wrong asterisk are told of and left out", (function ()
	hooks["authentication-success"]({ session = { username = nil, host = "nodes.home.test", type = "component", send = function () end } });
	return warned;
end)(), 4);

-- the component NAME, connected; what it was told in `told`
local function component(name)
	local session = { host = name, type = "component", full_jid = name, sent = {} };
	session.send = function (s) session.sent[#session.sent + 1] = s end
	hooks["authentication-success"]({ session = session });
	session.told = tostring(session.sent[1]);
	return session;
end
prosody.core_post_stanza = function (_, stanza) routed = stanza end;
local by_nodes, whole = component "nodes.home.test", component "whole.home.test";

-- does a privileged request pass? as it comes off the wire
local function ask(session, kind, to, payload)
	local outer = parse(("<iq type='%s' id='o' from='%s' to='%s'><privileged_iq xmlns='urn:xmpp:privilege:2'>" ..
		"<iq xmlns='jabber:client' type='%s' id='i' from='%s'%s>%s</iq></privileged_iq></iq>")
		:format(kind, session.host, USER, kind, USER, to and (" to='" .. to .. "'") or "", payload));
	routed, session.sent = nil, {};
	hooks["iq/bare/urn:xmpp:privilege:2:privileged_iq"]({ origin = session, stanza = outer });
	if routed then return routed.attr.from == USER and "passes" or "passes as another" end
	local answer = session.sent[1];
	return answer.attr.type == "error" and answer:get_child("error"):get_child("forbidden", "urn:ietf:params:xml:ns:xmpp-stanzas") and "forbidden";
end
local function pubsub(children, ns) return ("<pubsub xmlns='%s'>%s</pubsub>"):format(ns or PUBSUB, children) end
local function nodes(kind, children, ns) return ask(by_nodes, kind, USER, pubsub(children, ns)) end

for _, c in ipairs {
	{ "get", "<items node='urn:xmpp:bookmarks:1'/>" };
	{ "get", "<items node='urn:xmpp:bookmarks:1'><item id='r'/></items>" };
	{ "set", "<retract node='urn:xmpp:bookmarks:1' notify='true'><item id='r'/></retract>" };
} do
	eq(c[1] .. " " .. c[2], nodes(c[1], c[2]), "passes");
end

for _, c in ipairs {
	"", "<publish-options/>", "<items/>", "<publish><item/></publish>",
	"<items node='urn:xmpp:omemo:2:devices'/>",
	"<publish node='eu.siacs.conversations.axolotl.devicelist'><item/></publish>",
	"<publish node='urn:xmpp:omemo:2:devices'><item/></publish>",
	"<subscribe node='urn:xmpp:bookmarks:1' jid='a@b'/>",
	"<create node='urn:xmpp:bookmarks:1'/>", "<create node='urn:xmpp:bookmarks:1'/><configure/>",
	"<items node='urn:xmpp:bookmarks:1'/><publish node='urn:xmpp:avatar:data'/>",
	"<publish node='urn:xmpp:avatar:data'/><retract node='urn:xmpp:bookmarks:1'/>",
	"<retract node='urn:xmpp:bookmarks:1'/><configure/>",
	"<retract node='urn:xmpp:bookmarks:1'/><publish-options node='x' xmlns='urn:x'/>",
	"<publish xmlns='http://jabber.org/protocol/pubsub#owner' node='urn:xmpp:bookmarks:1'/>",
	"<retract node='urn:xmpp:bookmarks:1'/><delete xmlns='http://jabber.org/protocol/pubsub#owner' node='urn:xmpp:bookmarks:1'/>",
} do
	eq("refused: " .. c, nodes("set", c), "forbidden");
end
for _, c in ipairs { "delete", "purge", "configure", "affiliations" } do
	eq("refused: #owner's " .. c, nodes("set", ("<%s node='urn:xmpp:bookmarks:1'/>"):format(c), PUBSUB .. "#owner"), "forbidden");
end

local function publish(node) return nodes("set", ("<publish node='%s'><item/></publish>"):format(node)) end
eq("a node granted to set", publish(KEYS), "passes");
eq("  is not read", nodes("get", ("<items node='%s'/>"):format(KEYS)), "forbidden");
eq("a node granted to get", nodes("get", "<items node='urn:x:read'/>"), "passes");
eq("  is not written", publish("urn:x:read"), "forbidden");
eq("a node named by the beginning of its name", publish(KEYS .. ":0123456789ABCDEF0123456789ABCDEF01234567"), "passes");
for _, node in ipairs { KEYS .. ":", KEYS .. "2", KEYS .. "X:0123", "urn:xmpp:openpgp:0:secret-key", "urn:xmpp:openpgp:0",
	"x" .. KEYS .. ":0123", (KEYS .. ":0123"):upper(), BOOKMARKS .. ":x", "", "*", "urn:x*", "urn:xy" } do
	eq("refused: the node [" .. node .. "]", publish(node), "forbidden");
end

local items = pubsub("<items node='urn:xmpp:bookmarks:1'/>");
eq("a request that names no address is the user's own", ask(by_nodes, "get", nil, items), "passes");
for _, to in ipairs { "bob@home.test", "pubsub.home.test", USER .. "/phone" } do
	eq("refused: to " .. to, ask(by_nodes, "get", to, items), "forbidden");
end

eq("the whole namespace stays the whole namespace", ask(whole, "set", USER, pubsub("<publish node='urn:xmpp:omemo:2:devices'/>")), "passes");
eq("  to another address too", ask(whole, "get", "bob@home.test", pubsub("<items node='x'/>")), "passes");
eq("no node, nothing", ask(component "none.home.test", "get", USER, items), "forbidden");
eq("nodes in another namespace grant nothing", ask(component "elsewhere.home.test", "get", USER, "<blocklist xmlns='urn:xmpp:blocking'/>"), "forbidden");

-- a publish may create the node
local function options(...)
	local fields = "";
	for i = 1, select("#", ...), 2 do
		fields = fields .. ("<field var='pubsub#%s'>%s</field>"):format((select(i, ...)), (select(i + 1, ...)):gsub("%S+", "<value>%0</value>"));
	end
	return "<publish-options><x xmlns='jabber:x:data' type='submit'>" .. fields .. "</x></publish-options>";
end
local bookmark = "<publish node='urn:xmpp:bookmarks:1'><item id='r'/></publish>";
eq("bookmarks by the options of XEP-0402", nodes("set", bookmark .. options("persist_items", "true", "access_model", "whitelist")), "passes");
for name, o in pairs { ["by no options"] = "", ["by empty ones"] = "<publish-options/>", ["by options that do not say"] = options("max_items", "max"),
	["open"] = options("access_model", "open"), ["to contacts"] = options("access_model", "presence"),
	["twice"] = options("access_model", "whitelist", "access_model", "open"), ["two values"] = options("access_model", "whitelist open"),
	["to be written by all"] = options("access_model", "whitelist", "publish_model", "open"),
	["in a second form"] = options("access_model", "whitelist") .. options("access_model", "open") } do
	eq("refused: bookmarks not made private, " .. name, nodes("set", bookmark .. o), "forbidden");
end
eq("an OpenPGP key is open", nodes("set", ("<publish node='%s:0123'><item/></publish>"):format(KEYS) .. options("access_model", "open")), "passes");

-- a message as a user
local function message(session, payload)
	routed, session.sent = nil, {};
	hooks["message/host"]({ origin = session, stanza = parse(("<message id='m' from='%s' to='home.test'><privilege xmlns='urn:xmpp:privilege:2'>" ..
		"<forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client' from='%s' to='bob@home.test'>%s</message></forwarded></privilege></message>")
		:format(session.host, USER, payload)) });
	if routed then return routed.attr.from == USER and "passes" or "passes as another" end
	local answer = session.sent[1];
	return answer and answer.attr.type == "error" and answer:get_child("error"):get_child("forbidden", "urn:ietf:params:xml:ns:xmpp-stanzas") and "forbidden";
end
local event = "<event xmlns='http://jabber.org/protocol/pubsub#event'><items node='urn:xmpp:omemo:2:devices'/></event>";
local function wrap(what, ns) return ("<%s xmlns='%s'><forwarded xmlns='urn:xmpp:forward:0'><message xmlns='jabber:client'>%s</message></forwarded></%s>")
	:format(what, ns, event, what) end
for name, m in pairs { ["chat"] = "<body>hi</body>", ["a read mark"] = "<displayed xmlns='urn:xmpp:chat-markers:0' id='1'/>",
	["an invitation"] = "<x xmlns='jabber:x:conference' jid='r@rooms.test'/>", ["another's event"] = "<event xmlns='urn:x'/>",
	["a carbon of a chat"] = (wrap("sent", "urn:xmpp:carbons:2"):gsub("<event.*</event>", "<body>hi</body>")) } do
	eq("a message: " .. name, message(by_nodes, m), "passes");
end
for name, m in pairs { ["a notification"] = event, ["with a body"] = "<body>hi</body>" .. event, ["in a carbon"] = wrap("sent", "urn:xmpp:carbons:2"),
	["from the archive"] = wrap("result", "urn:xmpp:mam:2"),
	["by its parent's namespace"] = "<x xmlns='http://jabber.org/protocol/pubsub#event'><event><items node='x'/></event></x>",
	["by a prefix from further out"] = "<x xmlns='urn:x' xmlns:p='http://jabber.org/protocol/pubsub#event'><p:event/></x>",
	["by a prefix"] = "<p:event xmlns:p='http://jabber.org/protocol/pubsub#event'><p:items node='x'/></p:event>" } do
	eq("refused: a message, " .. name, message(by_nodes, m), "forbidden");
end
-- the same through the server's own stream parser, the prefix said in the stream's header
do
	local stream, got = require "prosody.util.xmppstream", nil;
	local s = stream.new({ notopen = true }, { stream_ns = "http://etherx.jabber.org/streams"; default_ns = "jabber:component:accept";
		streamopened = function (session) session.notopen = nil end; streamclosed = function () end; error = function (_, e) error(e) end;
		handlestanza = function (_, stanza) got = stanza end });
	s:feed("<stream:stream xmlns='jabber:component:accept' xmlns:stream='http://etherx.jabber.org/streams' xmlns:p='http://jabber.org/protocol/pubsub#event'>"
		.. ("<message id='m' from='%s' to='home.test'><privilege xmlns='urn:xmpp:privilege:2'><forwarded xmlns='urn:xmpp:forward:0'>"
		.. "<message xmlns='jabber:client' from='%s' to='bob@home.test'><p:event/></message></forwarded></privilege></message>"):format(by_nodes.host, USER));
	routed, by_nodes.sent = nil, {};
	hooks["message/host"]({ origin = by_nodes, stanza = assert(got) });
	eq("refused: a message, a notification by a prefix of the stream's", routed == nil and by_nodes.sent[1].attr.type, "error");
end
eq("the whole namespace: notifications too, as before", message(whole, event), "passes");

eq("the component is told the namespace", by_nodes.told:find("<namespace[^>]*type='both'[^>]*/>") and by_nodes.told:find(PUBSUB, 1, true) and true, true);

print(("%d checks, %d failed"):format(ran, failed));
os.exit(failed == 0 and 0 or 1);
