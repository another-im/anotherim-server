-- mod_captcha_pow, mod_register_pow and mod_muc_captcha against Prosody's own
-- util libraries, the server around them a stub: who is asked, what is taken
-- for an answer, what a flood can hold, whose turn it is, who keeps a pass.
-- No network (tests/captcha.sh has it all live, on Prosody and on ejabberd).
--   lua5.4 test_captcha.lua DIR (of the modules; the image's build runs it)
local dir = arg[1] or "../..";
package.cpath = "/usr/lib/x86_64-linux-gnu/lua/5.4/?.so;" .. package.cpath;
package.path = "/usr/share/lua/5.4/?.lua;" .. package.path;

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
local clock = 1000;
local time = require "prosody.util.time";
package.loaded["prosody.util.time"] = setmetatable({ monotonic = function () return clock end }, { __index = time });
local st = require "prosody.util.stanza";
local jid = require "prosody.util.jid";
local base64 = require "prosody.util.encodings".base64;
local hashes = require "prosody.util.hashes";

local accounts, roles = {}, {};
package.loaded["prosody.core.usermanager"] = {
	user_exists = function (user) return accounts[user] or nil end;
	get_user_role = function (user) return { name = roles[user] or "prosody:registered" } end;
};

local prosody = { full_sessions = {}, hosts = { [HOST] = { modules = {} }, [ROOMS] = { modules = {} } } };
local options = { [HOST] = { captcha_pow = 1, captcha_pow_max = 20, captcha_pow_max_per_key = 5 }, [ROOMS] = {} };
local hooks = { [HOST] = {}, [ROOMS] = {}, global = {} };
local stores, sent, http, invites = {}, {}, {}, {};

local function fire(host, name, event)
	for _, h in ipairs(hooks[host][name] or {}) do
		local r = h.f(event);
		if r ~= nil then return r end
	end
end

local loaded;
local function new_module(host, name)
	local module = { host = host, name = name, timers = {} };
	local function option(_, key, default)
		local v = options[host][key];
		if v == nil then return default end
		return v;
	end
	module.get_option_integer, module.get_option_boolean, module.get_option_period, module.get_option_string = option, option, option, option;
	function module:log(level, ...) if level == "error" then print("LOG", string.format(...)) end end
	local function hook(where, event, f, priority)
		local list = hooks[where][event] or {};
		hooks[where][event] = list;
		list[#list + 1] = { f = f, priority = priority or 0, n = #list };
		table.sort(list, function (a, b) return a.priority > b.priority or a.priority == b.priority and a.n < b.n end);
	end
	function module:hook(event, f, priority) hook(host, event, f, priority) end
	function module:hook_global(event, f, priority) hook("global", event, f, priority) end
	function module:add_timer(_, f) self.timers[#self.timers + 1] = f end
	function module:http_url(_, path) return "https://" .. host .. ":5443" .. path end
	function module:provides(_, item) http[item.name] = item end
	function module:send(stanza) sent[#sent + 1] = stanza end
	function module:open_store(store)
		stores[store] = stores[store] or {};
		return { get = function (_, k) return stores[store][k] end, set = function (_, k, v) stores[store][k] = v; return true end };
	end
	function module:depends(other) return loaded(host, other) end
	local env = setmetatable({ module = module, prosody = prosody }, { __index = _G });
	function module:require(lib) return assert(loadfile(dir .. "/" .. lib .. ".lib.lua", "t", env))() end
	return module, env;
end
local stubs = {
	http = {}, invites_register = {};
	invites = { get = function (token) local i = invites[token]; return i and not i.used and i or nil end };
};
function loaded(host, name)
	local modules = prosody.hosts[host].modules;
	if not modules[name] then
		if stubs[name] then
			modules[name] = stubs[name];
		else
			local _, env = new_module(host, name);
			modules[name] = env;
			assert(loadfile(dir .. "/mod_" .. name .. "/mod_" .. name .. ".lua", "t", env))();
		end
	end
	return modules[name];
end
local function tick() for _, f in ipairs(prosody.hosts[HOST].modules.captcha_pow.module.timers) do f() end end

local hashcash = new_module(HOST, "t"):require("mod_captcha_pow/hashcash");
local function solve(prefix, label, wrong)
	local n = 0;
	while (hashes.sha256(prefix .. n, true):sub(-#label) == label) == (wrong or false) do n = n + 1 end
	return prefix .. n, tostring(n);
end

---------------------------------------------------------------------------
-- The library, and the page
---------------------------------------------------------------------------
eq("ejabberd's vector: example.com0 ends with e56d2", hashcash.solves("example.com0", "example.com", "e56d2"), true);
eq("not for another prefix", hashcash.solves("example.com0", "example.org", "e56d2"), false);
eq("an empty label is solved by nothing", hashcash.solves("example.com0", "example.com", ""), false);
local long = "x" .. ("y"):rep(256);
eq("nor is a text of 257 bytes a solution", hashcash.solves(long, "x", hashes.sha256(long, true):sub(-1)), false);
eq("a label is as many hex digits as asked", hashcash.label(7):match("^%x+$") and #hashcash.label(7), 7);
eq("an IPv4 address in IPv6 is that address", hashcash.address("::ffff:192.0.2.1"), hashcash.address("192.0.2.1"));
eq("an IPv6 address counts by its /64", hashcash.address("2001:db8::1"), hashcash.address("2001:db8::ffff:2"));
eq("another /64 is another", hashcash.address("2001:db8:0:1::1") ~= hashcash.address("2001:db8::1"), true);

local captcha = loaded(HOST, "captcha_pow");
local function get(id) return http.captcha.route["GET /*"]({}, id) end
local function post(id, body, headers)
	return http.captcha.route["POST /*"]({ request = { headers = headers or { host = HOST .. ":5443" }, body = body } }, id);
end
local ended = {};
local function challenge(key, kind)
	local c;
	c = captcha.create { prefix = "room@x/<b>'&", key = key, kind = kind or "join", done = function (ok) ended[c.id] = ok end };
	return c;
end
local c = challenge("k");
eq("a challenge has 32 hex digits and its page", c.url, "https://home.test:5443/captcha/" .. c.id:match("^" .. ("%x"):rep(32) .. "$"));
local answer = get(c.id);
eq("the page is there", answer.status_code, 200);
eq("what the client named is escaped in it", answer.body:find("data-prefix='room@x/&lt;b&gt;&apos;&amp;'", 1, true) ~= nil, true);
local script = answer.body:match("<script>(.*)</script>");
eq("its policy allows its script, by the hash",
	answer.headers.content_security_policy:find("script-src 'sha256-" .. base64.encode(hashes.sha256(script)) .. "'", 1, true) ~= nil, true);
eq("it names no other address", answer.body:gsub("http://www.w3.org/1999/xhtml", ""):find("https?://"), nil);
eq("no other site may read it", http.captcha.cors.enabled, false);
eq("looking does not use it up", get(c.id).status_code, 200);
local _, counter = solve(c.prefix, c.label);
eq("a page of another site may not send the answer", post(c.id, "counter=" .. counter, { host = HOST .. ":5443", origin = "https://evil.test" }).status_code, 401);
eq("nor one the browser calls cross-site", post(c.id, "counter=" .. counter, { host = HOST .. ":5443", sec_fetch_site = "cross-site", origin = "null" }).status_code, 401);
eq("nor is anything but digits an answer", post(c.id, "counter=%3Cb%3E").status_code, 401);
eq("and none of that used it up", ended[c.id], nil);
answer = post(c.id, "id=" .. c.id .. "&counter=" .. counter, { host = HOST .. ":5443", origin = "null", sec_fetch_site = "same-origin" });
eq("the page's own form solves it", answer.status_code .. " " .. answer.body:match("<p>(.-)</p>"), "200 The CAPTCHA is valid.");
eq("and who asked is told", ended[c.id], true);
eq("once: then there is none", post(c.id, "counter=" .. counter).status_code, 404);
eq("nor a page", get(c.id).status_code, 404);
eq("an unknown one's page repeats nothing of the address", get("<script>x").body:find("<script>x", 1, true), nil);
c = challenge("k");
_, counter = solve(c.prefix, c.label, true);
eq("a wrong counter is refused", post(c.id, "counter=" .. counter).status_code, 401);
eq("and uses it up", ended[c.id], false);
c = challenge("k");
eq("solved in the client", captcha.solve(c, (solve(c.prefix, c.label))), true);
eq("its page is gone", get(c.id).status_code, 404);
c = challenge("k");
clock = clock + 121;
eq("after two minutes its page is no more", get(c.id).status_code, 404);
tick();
eq("and who asked is told", ended[c.id], false);
eq("nor is an answer after two minutes it is no more", captcha.solve(c, (solve(c.prefix, c.label))), false);

-- a flood
local mine = challenge("me");
local flood = {};
for i = 1, 200 do flood[i] = challenge("flood") end
eq("one address holds five here, its oldest gone", ended[flood[195].id] == false and ended[flood[196].id], nil);
eq("mine is there", captcha.solve(mine, (solve(mine.prefix, mine.label))), true);
mine = challenge("me");
local other = challenge("me", "register");
for i = 1, 200 do challenge("flood" .. i) end
eq("and all of a kind twenty", #captcha.module.save().open, 21);
eq("mine is pushed out by then, and I am told", ended[mine.id], false);
eq("one of another kind is not", captcha.solve(other, (solve(other.prefix, other.label))), true);
clock = clock + 121;
tick();
eq("two minutes on, none", #captcha.module.save().open, 0);
c = captcha.create { prefix = "x", key = "k", kind = "join", done = function () error("a fault") end };
clock = clock + 121;
tick();
eq("a fault where one ends stops nothing", #captcha.module.save().open, 0);

---------------------------------------------------------------------------
-- Registration
---------------------------------------------------------------------------
options[HOST].register_pow_invites = 2;
loaded(HOST, "register_pow");
-- mod_invites_register and mod_register_ibr of Prosody 13.0.9, as much as matters
local taken, reserved, made = { bob = true }, { admin = true }, nil;
new_module(HOST, "block"):hook("user-registering", function (event)
	if reserved[event.username] then event.allowed = false; return true end
end, 10);
new_module(HOST, "invites_register"):hook("user-registering", function (event)
	local invite = event.validated_invite or event.session.validated_invite;
	if invite and invite.used then invite = nil end
	if not invite then event.allowed = false; event.reason = "Registration on this server is through invitation only"; return end
	if event.allowed and not event.validated_invite then
		if invites[invite.token] and not invites[invite.token].used then invite.used = true; event.validated_invite = invite
		else event.allowed = false; event.reason = "The invite token is invalid or expired" end
	end
end);
new_module(HOST, "register_ibr"):hook("stanza/iq/jabber:iq:register:query", function (event)
	local session, stanza = event.origin, event.stanza;
	local query = stanza.tags[1];
	if stanza.attr.type == "get" then session.send(st.reply(stanza):tag("query", { xmlns = "jabber:iq:register" }):tag("username"):up():tag("password")); return true end
	local form = query:get_child("x", "jabber:x:data");
	local username = form and captcha.value(form, "username") or query:get_child_text("username");
	local user = { username = username, ip = session.ip, session = session, allowed = true };
	fire(HOST, "user-registering", user);
	if not user.allowed or taken[username] then
		fire(HOST, "user-registration-failed", user);
		if user.validated_invite and user.validated_invite.token then user.validated_invite.used = nil end
		session.send(st.error_reply(stanza, user.error_type or "cancel", user.error_condition or "conflict", user.reason));
		return true;
	end
	taken[username], accounts[username], made = true, true, username;
	fire(HOST, "user-registered", { username = username, session = session, validated_invite = user.validated_invite });
	session.send(st.reply(stanza));
	return true;
end);

local ip = 0;
local function stream(address)
	ip = ip + 1;
	local s = { type = "c2s_unauthed", secure = true, host = HOST, ip = address or ("192.0.2." .. ip) };
	function s.send(stanza) s.got = stanza end
	return s;
end
local function ask(s, kind, content)
	s.got = nil;
	local iq = st.iq({ type = kind, id = "i1" }):tag("query", { xmlns = "jabber:iq:register" });
	if content then for _, e in ipairs(content) do iq:add_child(e) end end
	fire(HOST, "stanza/iq/jabber:iq:register:query", { origin = s, stanza = iq });
	return s.got;
end
local function outcome(got)
	if got.attr.type ~= "error" then return got.attr.type end
	local _, condition, text = got:get_error();
	return condition .. (text and (": " .. text) or "");
end
local function form_of(s)
	local got = ask(s, "get");
	return got:get_child("query", "jabber:iq:register"):get_child("x", "jabber:x:data");
end
local function submit(s, form, name, solution)
	local x = st.stanza("x", { xmlns = "jabber:x:data", type = "submit" });
	for var, value in pairs { username = name, password = "secret", challenge = captcha.value(form, "challenge"), ["SHA-256"] = solution } do
		x:tag("field", { var = var }):text_tag("value", value):up();
	end
	return outcome(ask(s, "set", { x }));
end
local function label_of(form)
	for f in form:childtags("field") do if f.attr.var == "SHA-256" then return f.attr.label end end
end
local function register(s, name)
	local form = form_of(s);
	return submit(s, form, name, (solve(HOST, label_of(form))));
end

local s = stream();
local form = form_of(s);
eq("the form is ejabberd's: the page's link in its first line", form:get_child_text("instructions"),
	"If your client cannot solve the proof of work, open https://home.test:5443/captcha/" .. captcha.value(form, "challenge")
	.. " and enter the answer it shows.");
local vars = {};
for f in form:childtags("field") do vars[#vars + 1] = f.attr.var end
eq("and its fields", table.concat(vars, ","), "FORM_TYPE,username,password,from,challenge,sid,SHA-256");
eq("a registration's page has no button to send", get(captcha.value(form, "challenge")).body:find("id='pow-send'", 1, true), nil);
eq("and takes no answer", post(captcha.value(form, "challenge"), "counter=1").status_code, 404);
eq("a solved proof registers", submit(s, form, "ann", (solve(HOST, label_of(form)))), "result");
eq("the account", made, "ann");
eq("the same answer again is refused", submit(s, form, "ann2", (solve(HOST, label_of(form)))), "not-allowed: The CAPTCHA verification has failed");
s = stream();
form = form_of(s);
eq("a wrong proof is refused", submit(s, form, "eve", (solve(HOST, label_of(form), true))), "not-allowed: The CAPTCHA verification has failed");
eq("and used up the challenge", submit(s, form, "eve", (solve(HOST, label_of(form)))), "not-allowed: The CAPTCHA verification has failed");
form = form_of(s);
eq("another stream's proof is refused", submit(stream(), form, "eve", (solve(HOST, label_of(form)))), "not-allowed: The CAPTCHA verification has failed");
local before = form;
form = form_of(s);
eq("a new form takes the older one's place", submit(s, before, "eve", (solve(HOST, label_of(before)))), "not-allowed: The CAPTCHA verification has failed");
eq("a form without the proof", submit(s, form, "eve", nil), "bad-request: Incorrect CAPTCHA submit");
eq("no form at all", outcome(ask(s, "set", { st.stanza("username"):text("eve"), st.stanza("password"):text("x") })),
	"not-allowed: You need a client that supports x:data and CAPTCHA to register");
eq("no account came of all that", accounts.eve, nil);
eq("a proof solved once does not let a second name in", (function ()
	s = stream();
	local f = form_of(s);
	submit(s, f, "bob", (solve(HOST, label_of(f))));   -- taken
	return outcome(ask(s, "set", { st.stanza("username"):text("eve"), st.stanza("password"):text("x") }));
end)(), "not-allowed: You need a client that supports x:data and CAPTCHA to register");
s = stream("203.0.113.1");
form = form_of(s);
for _ = 1, 10 do form_of(stream("203.0.113.1")) end
eq("others from the same address push its page out", get(captcha.value(form, "challenge")).status_code, 404);
eq("and not its answer in the app", submit(s, form, "zoe", (solve(HOST, label_of(form)))), "result");
s = stream();
form = form_of(s);
fire("global", "c2s-closed", { session = s });
eq("a stream's end takes its challenge", get(captcha.value(form, "challenge")).status_code, 404);
s = stream();
local function ping() s.got = nil; fire(HOST, "stanza/iq/urn:xmpp:ping:ping", { origin = s, stanza = st.iq({ type = "get", id = "p" }):tag("ping", { xmlns = "urn:xmpp:ping" }) }); return s.got and s.got.attr.type end
eq("a ping before the form is not ours", ping(), nil);
form_of(s);
eq("with the form open it is answered", ping(), "result");
s.type = "c2s";
eq("who is logged in is no business of ours", ask(s, "get"):get_child("query", "jabber:iq:register"):get_child("x", "jabber:x:data"), nil);

-- one an address
eq("a taken name is a conflict", register(stream("198.51.100.1"), "bob"), "conflict");
eq("and leaves the turn: another name is registered", register(stream("198.51.100.1"), "carol"), "result");
eq("the next from there has to wait", register(stream("198.51.100.1"), "dora"), "resource-constraint: Users are not allowed to register accounts so quickly");
eq("a reserved name is refused", register(stream(), "admin"), "conflict");
eq("another address need not", register(stream("198.51.100.2"), "dora"), "result");
clock = clock + 601;
eq("ten minutes on it may", register(stream("198.51.100.1"), "dirk"), "result");
eq("an IPv6 /64 is one address", register(stream("2001:db8::1"), "fay") .. " " .. register(stream("2001:db8::2"), "gus"):match("^[^:]*"), "result resource-constraint");

-- invitations
local n = 0;
local function invited(invite, name)
	n = n + 1;
	invite.token = "t" .. n;
	invites[invite.token] = invite;
	local session = stream("2001:db8:1:" .. string.format("%x", n) .. "::1");
	session.validated_invite = setmetatable({}, { __index = invite, __newindex = function (_, k, v) invite[k] = v end });
	if form_of(session) then return "asked", session end
	return outcome(ask(session, "set", { st.stanza("username"):text(name), st.stanza("password"):text("x") })), session;
end
eq("the server's invitation stands for the proof", invited({}, "i1"), "result");
eq("ann's does", invited({ inviter = "ann" }, "i2"), "result");
eq("and by the command for administrators, which names her otherwise", invited({ additional_data = { source = "ann@home.test/x" } }, "i3"), "result");
local r, session = invited({ inviter = "ann" }, "i4");
eq("after as many as an account may bring (two here) it is asked", r, "asked");
eq("and with the proof it registers, by the invitation", register(session, "i4"), "result");
eq("an invited account's invitation: asked", invited({ inviter = "i2" }, "i5"), "asked");
roles.i1 = "prosody:admin";
eq("an administrator's not, though he was invited himself", invited({ inviter = "i1" }, "i5"), "result");
eq("one of an account that is gone: asked", invited({ inviter = "nobody" }, "i6"), "asked");
eq("a new password by invitation: not", (invited({ inviter = "i2", additional_data = { allow_reset = "i2" } }, "i7")), "result");
local invite = {};
_, session = invited(invite, "i8");
session.validated_invite = invite;   -- used by then
eq("one used meanwhile: asked, and the proof registers", register(session, "i9") , "resource-constraint: Users are not allowed to register accounts so quickly");
clock = clock + 601;
session.validated_invite = invite;
eq("(when it is its address's turn)", register(session, "i9"), "result");

---------------------------------------------------------------------------
-- Rooms
---------------------------------------------------------------------------
local rooms = {};
local function new_room(name)
	local room = { jid = name .. "@" .. ROOMS, _data = { captcha_protected = true }, affiliations = {}, occupants = {}, joined = {} };
	function room:get_affiliation(who) return self.affiliations[jid.bare(who)] end
	function room:get_password() return self._data.password end
	function room:get_members_only() return self._data.members_only end
	function room:handle_normal_presence(origin, stanza)
		local nick = stanza.attr.to;
		self.last = nick .. " " .. stanza.attr.from .. " " .. tostring(stanza:get_child("x", "http://jabber.org/protocol/muc") ~= nil)
			.. " " .. (stanza:get_child_text("status") or "");
		local event = { room = self, origin = origin, stanza = stanza, is_first_session = not self.occupants[nick],
			occupant = { nick = nick, bare_jid = jid.bare(stanza.attr.from) } };
		if fire(ROOMS, "muc-occupant-pre-join", event) then return true end
		self.occupants[nick] = event.occupant;
		self.joined[stanza.attr.from] = nick;
		return true;
	end
	function room:leave(from, put_out)
		local nick = self.joined[from];
		local occupant = self.occupants[nick];
		self.joined[from], self.occupants[nick] = nil, nil;
		fire(ROOMS, "muc-occupant-left", { room = self, nick = nick, occupant = occupant,
			stanza = not put_out and st.presence({ from = from, to = nick, type = "unavailable" }) or nil });
	end
	rooms[room.jid] = room;
	return room;
end
stubs.muc = { get_room_from_jid = function (name) return rooms[name] end };
loaded(ROOMS, "muc_captcha");

local room = new_room("a");
local origin = { send = function (stanza) sent[#sent + 1] = stanza end };
local function join(who, nick, extra)
	sent = {};
	local stanza = st.presence({ from = who, to = room.jid .. "/" .. nick }):tag("x", { xmlns = "http://jabber.org/protocol/muc" }):up();
	if extra then stanza:text_tag("status", extra) end
	room:handle_normal_presence(origin, stanza);
	return sent[1];
end
local function in_room(who) return room.joined[who] ~= nil end
local function answered(who, message, solution)
	sent = {};
	local x = message:get_child("captcha", "urn:xmpp:captcha"):get_child("x", "jabber:x:data");
	local iq = st.iq({ type = "set", id = "a", from = who, to = room.jid }):tag("captcha", { xmlns = "urn:xmpp:captcha" })
		:tag("x", { xmlns = "jabber:x:data", type = "submit" });
	for var, value in pairs { challenge = captcha.value(x, "challenge"), ["SHA-256"] = solution or (solve(captcha.value(x, "from"), label_of(x))) } do
		iq:tag("field", { var = var }):text_tag("value", value):up();
	end
	fire(ROOMS, "iq-set/bare/urn:xmpp:captcha:captcha", { origin = origin, stanza = iq });
	return outcome(sent[1]);
end
local A, B = "ann@home.test/1", "bea@far.test/1";
local message = join(A, "ann");
eq("a stranger is asked, not let in", message.name .. " " .. tostring(in_room(A)), "message false");
eq("by the room, the challenge the message's id", message.attr.from .. " " .. tostring(#message.attr.id), room.jid .. " 32");
eq("its page in the body", message:get_child_text("body"), "Your subscription request and/or messages to a@conference.home.test have been blocked. "
	.. "To unblock your subscription request, visit https://home.test:5443/captcha/" .. message.attr.id);
eq("and beside it", message:get_child("x", "jabber:x:oob"):get_child_text("url"), "https://home.test:5443/captcha/" .. message.attr.id);
eq("the hashed text begins with the address in the room", captcha.value(message:get_child("captcha", "urn:xmpp:captcha").tags[1], "from"), room.jid .. "/ann");
eq("another one's answer is refused", answered(B, message), "not-allowed: The CAPTCHA verification has failed");
eq("hers is taken", answered(A, message), "result");
eq("and she is in", in_room(A), true);
room:leave(A, true);
message = join(A, "ann", "<away> & \"back\" д");
room.last = nil;
answered(A, message);
eq("the join that was held goes on as it came", room.last, room.jid .. "/ann " .. A .. " true <away> & \"back\" д");
room:leave(A);
clock = clock + 3000;
eq("who left comes back within the hour unasked", join("ann@home.test/2", "ann"), nil);
clock = clock + 5000;
room:leave("ann@home.test/2");
eq("the hour counts from the leave", join(A, "ann"), nil);
room:leave(A);
clock = clock + 3601;
eq("after it she is asked again", join(A, "ann").name, "message");
eq("a wrong answer is refused", answered(A, message, "x"), "not-allowed: The CAPTCHA verification has failed");
message = join(A, "ann");
eq("a wrong answer to it too", answered(A, message, (solve(room.jid .. "/ann", label_of(message:get_child("captcha", "urn:xmpp:captcha").tags[1]), true))), "not-allowed: The CAPTCHA verification has failed");
eq("and ends the join with an error from the nick", sent[2].name .. " " .. sent[2].attr.from .. " " .. outcome(sent[2]),
	"presence " .. room.jid .. "/ann not-authorized: The CAPTCHA verification has failed");
message = join(A, "ann");
local second = join(A, "ann");
eq("a second try takes the first one's place, which fails nobody", #sent .. " " .. get(message.attr.id).status_code, "1 404");
clock = clock + 60;
eq("and is answered", answered(A, second), "result");
room:leave(A, true);
eq("who was put out is asked again", join(A, "ann").name, "message");
message = sent[1];
fire(ROOMS, "presence/full", { origin = origin, stanza = st.presence({ type = "unavailable", from = A, to = room.jid .. "/ann" }) });
eq("who leaves while asked is forgotten", get(message.attr.id).status_code, 404);
sent = {};
message = join(A, "ann");
_, counter = solve(room.jid .. "/ann", label_of(message:get_child("captcha", "urn:xmpp:captcha").tags[1]));
eq("a room's page has the button to send", get(message.attr.id).body:find("id='pow-send'", 1, true) ~= nil, true);
eq("and the answer from there lets her in", post(message.attr.id, "counter=" .. counter).status_code .. " " .. tostring(in_room(A)), "200 true");
eq("a second client under her nick is not asked", join("ann@home.test/3", "ann"), nil);
message = join(B, "bea");
clock = clock + 121;
sent = {};
tick();
eq("who does not answer in two minutes is told", #sent .. " " .. outcome(sent[1]), "1 not-authorized: The CAPTCHA verification has failed");
for _, a in ipairs { "member", "admin", "owner" } do
	room.affiliations["bea@far.test"] = a;
	eq("no " .. a .. " is asked", join(B, "bea"), nil);
	room:leave(B);
end
room.affiliations = {};
local firsts = {};
for i = 1, 6 do
	local guest = i .. "@home.test/g";
	prosody.full_sessions[guest] = { guest = tostring(i), ip = "203.0.113.9" };
	firsts[i] = join(guest, "g" .. i);
end
eq("guests count by their address: the first of six has lost its challenge", get(firsts[1].attr.id).status_code .. " " .. get(firsts[2].attr.id).status_code, "404 200");
eq("their leave gave no pass", join(B, "bea").name, "message");
room._data.password = "x";
eq("a room with a password does not ask", join(B, "bea"), nil);
room:leave(B, true);
room._data.password = nil;
eq("a join too large to hold is refused", outcome(join(B, "bea", ("x"):rep(5000))), "policy-violation: This presence is too large for a room behind a CAPTCHA");
message = join(B, "bea");
rooms[room.jid] = nil;
answered(B, message);
eq("a room gone meanwhile is not made anew", outcome(sent[2]), "item-not-found");
rooms[room.jid] = room;
room._data.captcha_protected = nil;
eq("a room whose owner did not want it asks nobody", join(B, "bea"), nil);
room:leave(B);
room._data.captcha_protected = true;
eq("nor was a pass written down there", join(B, "bea").name, "message");
local pow = prosody.hosts[HOST].modules.captcha_pow;
prosody.hosts[HOST].modules.captcha_pow = nil;
eq("without the challenges' module nobody unknown gets in", outcome(join("c@far.test/1", "c")), "internal-server-error: Unable to generate a CAPTCHA");
prosody.hosts[HOST].modules.captcha_pow = pow;

local event = { room = room, form = {}, status_codes = {} };
fire(ROOMS, "muc-config-form", event);
eq("the owner's form has ejabberd's option", event.form[1].name .. " " .. tostring(event.form[1].value), "captcha_protected true");
event.value = false;
fire(ROOMS, "muc-config-submitted/captcha_protected", event);
eq("turned off there", tostring(room._data.captcha_protected) .. " " .. tostring(event.status_codes["104"]), "nil true");

print(("%d checks, %d failed"):format(ran, failed));
os.exit(failed == 0 and 0 or 1);
