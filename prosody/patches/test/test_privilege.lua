-- mod_privilege, the community module as patches/mod_privilege-nodes.patch
-- leaves it, on Prosody's own util libraries, the server around it a stub:
-- what a component with permission for single pubsub nodes may send as a
-- user. The cases are openfire/privilege-plugin's GrantTest's and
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
	["nodes.home.test"] = { iq = { [PUBSUB] = { nodes = { [BOOKMARKS] = "both", [KEYS] = "set", [KEYS .. ":*"] = "set", ["urn:x:read"] = "get",
		["*"] = "both", [":*"] = "both", ["urn:x*"] = "both", ["urn:*:y"] = "both" } } } };
	["whole.home.test"] = { iq = { [PUBSUB] = "both", ["urn:xmpp:blocking"] = "both" } };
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
	{ "set", "<publish node='urn:xmpp:bookmarks:1'><item id='r'/></publish>" };
	{ "set", "<publish node='urn:xmpp:bookmarks:1'><item id='r'/></publish><publish-options/>" };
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
	"<publish node='urn:xmpp:avatar:data'/><publish node='urn:xmpp:bookmarks:1'/>",
	"<publish node='urn:xmpp:bookmarks:1'/><configure/>",
	"<publish node='urn:xmpp:bookmarks:1'/><publish-options node='x' xmlns='urn:x'/>",
	"<publish xmlns='http://jabber.org/protocol/pubsub#owner' node='urn:xmpp:bookmarks:1'/>",
	"<publish node='urn:xmpp:bookmarks:1'/><delete xmlns='http://jabber.org/protocol/pubsub#owner' node='urn:xmpp:bookmarks:1'/>",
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

eq("the component is told the namespace", by_nodes.told:find("<namespace[^>]*type='both'[^>]*/>") and by_nodes.told:find(PUBSUB, 1, true) and true, true);

print(("%d checks, %d failed"):format(ran, failed));
os.exit(failed == 0 and 0 or 1);
