-- mod_privilege, the community module as patches/mod_privilege-nodes.patch
-- leaves it, on Prosody's own util libraries, the server around it a stub:
-- what a component with permission for single pubsub nodes may send as a
-- user, by iq and by message, of pubsub#owner by node too, and what it is told when a message is refused. The cases are openfire/modules/privilege's GrantTest's and
-- ejabberd/patches/ejabberd/test/mod_privilege_tests.erl's. No network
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
local OWNER = PUBSUB .. "#owner";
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
	["owner.home.test"] = { iq = { [OWNER] = { nodes = { [BOOKMARKS] = "both", ["urn:x:read"] = "get" } } } };
	["all-owner.home.test"] = { iq = { [OWNER] = "both" } };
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

-- pubsub#owner by node: read a node's options, raise its max_items or persist_items, nothing else
local owner = component "owner.home.test";
local function config(...)
	local fields = "<field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#node_config</value></field>";
	for i = 1, select("#", ...), 2 do
		fields = fields .. ("<field var='pubsub#%s'><value>%s</value></field>"):format((select(i, ...)), (select(i + 1, ...)));
	end
	return "<x xmlns='jabber:x:data' type='submit'>" .. fields .. "</x>";
end
local function configure(kind, form, node, to)
	return ask(owner, kind, to or USER, pubsub(("<configure node='%s'>%s</configure>"):format(node or BOOKMARKS, form or ""), OWNER));
end
eq("#owner: get the options", configure("get"), "passes");
eq("#owner: max_items max", configure("set", config("max_items", "max")), "passes");
eq("#owner: persist_items true", configure("set", config("persist_items", "true")), "passes");
eq("#owner: persist_items 1 and max_items max", configure("set", config("persist_items", "1", "max_items", "max")), "passes");
eq("#owner: no address is the user's own", ask(owner, "get", nil, pubsub("<configure node='urn:xmpp:bookmarks:1'/>", OWNER)), "passes");
eq("#owner: a node granted to get is read", configure("get", nil, "urn:x:read"), "passes");
for name, c in pairs {
	["access_model"] = { "set", config("access_model", "open") },
	["access_model beside max_items"] = { "set", config("max_items", "max", "access_model", "whitelist") },
	["max_items 10"] = { "set", config("max_items", "10") },
	["persist_items false"] = { "set", config("persist_items", "false") },
	["max_items twice"] = { "set", config("max_items", "max", "max_items", "10") },
	["only FORM_TYPE"] = { "set", config() },
	["no FORM_TYPE"] = { "set", (config("max_items", "max"):gsub("<field var='FORM_TYPE'.-</field>", "")) },
	["a form for publish-options"] = { "set", (config("max_items", "max"):gsub("node_config", "publish-options")) },
	["a form that is no answer"] = { "set", (config("max_items", "max"):gsub("submit", "form")) },
	["two forms"] = { "set", config("max_items", "max") .. config("max_items", "max") },
	["a set with no form"] = { "set", "" },
	["a get with a form"] = { "get", config("max_items", "max") },
	["another node"] = { "get", nil, "urn:xmpp:omemo:2:devices" },
	["another node, set"] = { "set", config("max_items", "max"), "urn:xmpp:omemo:2:devices" },
	["a node granted to get is not set"] = { "set", config("max_items", "max"), "urn:x:read" },
	["to another account"] = { "get", nil, nil, "bob@home.test" },
	["to another account, set"] = { "set", config("max_items", "max"), nil, "bob@home.test" },
	["to the pubsub service"] = { "get", nil, nil, "pubsub.home.test" },
} do
	eq("refused: #owner, " .. name, configure(c[1], c[2], c[3], c[4]), "forbidden");
end
for _, c in ipairs { "<delete node='urn:xmpp:bookmarks:1'/>", "<purge node='urn:xmpp:bookmarks:1'/>",
	"<subscriptions node='urn:xmpp:bookmarks:1'/>", "<affiliations node='urn:xmpp:bookmarks:1'/>", "<default/>", "<configure/>",
	"<configure node='urn:xmpp:bookmarks:1'/><delete node='urn:xmpp:bookmarks:1'/>",
	"<configure xmlns='http://jabber.org/protocol/pubsub' node='urn:xmpp:bookmarks:1'/>" } do
	eq("refused: #owner, " .. c, ask(owner, "set", USER, pubsub(c, OWNER)), "forbidden");
end
eq("refused: #owner's nodes grant no pubsub", ask(owner, "get", USER, items), "forbidden");
local all_owner = component "all-owner.home.test";
eq("the whole #owner namespace stays the whole namespace", ask(all_owner, "set", USER, pubsub("<delete node='urn:xmpp:omemo:2:devices'/>", OWNER)), "passes");
eq("  to another address too", ask(all_owner, "get", "bob@home.test", pubsub("<configure node='x'/>", OWNER)), "passes");

-- a publish may create the node
local function options(...)
	local fields = "<field var='FORM_TYPE' type='hidden'><value>http://jabber.org/protocol/pubsub#publish-options</value></field>";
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
-- the right field where the server does not read it
local good = options("access_model", "whitelist");
local field = "<field xmlns='jabber:x:data' var='pubsub#access_model'><value>whitelist</value></field>";
for name, p in pairs {
	["in the item"] = "<publish node='urn:xmpp:bookmarks:1'><item id='r'>" .. field .. "</item></publish>" .. options("max_items", "max"),
	["in the item, with no options"] = "<publish node='urn:xmpp:bookmarks:1'><item id='r'>" .. field .. "</item></publish>",
	["in a foreign element of the form"] = bookmark .. (options("max_items", "max"):gsub("</x>", "<y xmlns='urn:y'>" .. field .. "</y></x>")),
	["in a foreign element of the options"] = bookmark .. "<publish-options><y xmlns='urn:y'>" .. field .. "</y></publish-options>",
	["in a foreign element beside the form"] = bookmark .. (options("max_items", "max"):gsub("</publish%-options>", "<y xmlns='urn:y'>" .. field .. "</y></publish-options>")),
	["before empty options"] = bookmark .. good .. "<publish-options/>", ["after empty options"] = bookmark .. "<publish-options/>" .. good,
	["in a second form"] = bookmark .. (good:gsub("</publish%-options>", "<x xmlns='jabber:x:data' type='submit'/></publish-options>")),
	["in a field of another namespace"] = bookmark .. (options("max_items", "max"):gsub("</x>", field:gsub("jabber:x:data", "urn:y") .. "</x>")),
	["in a form that is no answer"] = bookmark .. good:gsub("submit", "form"), ["in a form of another namespace"] = bookmark .. good:gsub("jabber:x:data", "urn:y"),
	["in a form for something else"] = bookmark .. good:gsub("publish%-options</value>", "node_config</value>"),
	["in a form for nothing"] = bookmark .. good:gsub("<field var='FORM_TYPE'.-</field>", ""),
	["with others who may write"] = bookmark .. options("access_model", "whitelist", "publish_model", "publishers", "publish_model", "open"),
} do
	eq("refused: whitelist said " .. name, nodes("set", p), "forbidden");
end
eq("written by the owner alone, said so", nodes("set", bookmark .. options("access_model", "whitelist", "publish_model", "publishers")), "passes");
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

-- refused on its way, as a module refuses a client's: the component is told, by the error of its own message
do
	local as_ever, by = prosody.core_post_stanza, nil;
	local st = require "prosody.util.stanza";
	local function refused(answer)
		prosody.core_post_stanza = function (origin, stanza) by = origin; origin.send(answer(stanza)) end;
		return pcall(message, by_nodes, "<body>hi</body>");
	end
	eq("a message a module refuses raises nothing", (refused(function (m) return st.error_reply(m, "cancel", "not-acceptable", "You have blocked this JID") end)), true);
	local told = by_nodes.sent[1];
	local kind, condition, text = told:get_error();
	eq("  the component is told why", table.concat({ told.attr.type, told.attr.id, told.attr.to, kind, condition, text }, " "),
		"error m " .. by_nodes.host .. " cancel not-acceptable You have blocked this JID");
	eq("  once", #by_nodes.sent, 1);
	eq("  the session is the user's, without a resource", by.username .. " " .. by.type .. " " .. tostring(by.resource), "ann c2s nil");
	eq("what is no refusal is not told", refused(function (m) return st.reply(m) end) and #by_nodes.sent, 0);
	prosody.core_post_stanza = as_ever;
end

eq("the component is told the namespace", by_nodes.told:find("<namespace[^>]*type='both'[^>]*/>") and by_nodes.told:find(PUBSUB, 1, true) and true, true);

eq("the component is told #owner's namespace, the types joined", owner.told:find("<namespace[^>]*ns='" .. OWNER .. "'[^>]*/>")
	and owner.told:find("<namespace[^>]*type='both'[^>]*/>") and true, true);

print(("%d checks, %d failed"):format(ran, failed));
os.exit(failed == 0 and 0 or 1);
