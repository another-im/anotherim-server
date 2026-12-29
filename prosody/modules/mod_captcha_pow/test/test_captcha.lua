-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_captcha_pow, mod_registration and mod_muc_captcha against Prosody's own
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
local set = require "prosody.util.set";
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
	module.get_option = option;
	function module:get_option_set(key, default) return set.new(option(nil, key, default)) end
	function module:log(level, ...) if level == "error" then print("LOG", string.format(...)) end end
	local function hook(where, event, f, priority)
		local list = hooks[where][event] or {};
		hooks[where][event] = list;
		list[#list + 1] = { f = f, priority = priority or 0, n = #list, of = name };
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
	function module:require(lib) return assert(loadfile(dir .. "/mod_" .. name .. "/" .. lib .. ".lib.lua", "t", env))() end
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

local hashcash = new_module(HOST, "captcha_pow"):require("hashcash");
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
options[HOST].registration_invites_max = 2;
options[HOST].allow_user_invites = true;
options[HOST].registration_via = { "invite", "captcha" };
loaded(HOST, "registration");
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
eq("a wrong answer from another stream is refused", submit(stream(), form, "eve", (solve(HOST, label_of(form), true))), "not-allowed: The CAPTCHA verification has failed");
eq("and used the challenge up for its own too", submit(s, form, "eve", (solve(HOST, label_of(form)))), "not-allowed: The CAPTCHA verification has failed");
form = form_of(s);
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
-- Dino takes the form on one stream, closes it, and answers on another
s = stream("203.0.113.2");
form = form_of(s);
fire("global", "c2s-closed", { session = s });
eq("a stream's end leaves its challenge and the page", get(captcha.value(form, "challenge")).status_code, 200);
eq("answered on another stream, from another address, it registers", submit(stream("203.0.113.3"), form, "dino", (solve(HOST, label_of(form)))), "result");
eq("once: a third stream is refused", submit(stream(), form, "dino2", (solve(HOST, label_of(form)))), "not-allowed: The CAPTCHA verification has failed");
s = stream();
form = form_of(s);
submit(stream(), form, "bob", (solve(HOST, label_of(form))));   -- a taken name
eq("nor may the first stream use it again", submit(s, form, "dino3", (solve(HOST, label_of(form)))), "not-allowed: The CAPTCHA verification has failed");
form = form_of(s);
fire("global", "c2s-closed", { session = s });
clock = clock + 121;
eq("after two minutes it is no more", submit(stream(), form, "dino4", (solve(HOST, label_of(form)))), "not-allowed: The CAPTCHA verification has failed");
do   -- a room's challenge
	local mine = challenge("k");
	eq("a room's challenge registers nobody", outcome(ask(stream(), "set", { st.stanza("x", { xmlns = "jabber:x:data", type = "submit" })
		:tag("field", { var = "username" }):text_tag("value", "eve"):up()
		:tag("field", { var = "challenge" }):text_tag("value", mine.id):up()
		:tag("field", { var = "SHA-256" }):text_tag("value", (solve(mine.prefix, mine.label))):up() })), "not-allowed: The CAPTCHA verification has failed");
	eq("and is left to whom it was given", get(mine.id).status_code, 200);
end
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
eq("and with the proof it registers", register(session, "i4"), "result");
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

-- who uses an administrator's invitation up does not wait for the address's turn, but takes it
local WAIT = "resource-constraint: Users are not allowed to register accounts so quickly";
local function invited_from(address, invite, name)
	n = n + 1;
	invite.token = "t" .. n;
	invites[invite.token] = invite;
	local s = stream(address);
	s.validated_invite = setmetatable({}, { __index = invite, __newindex = function (_, k, v) invite[k] = v end });
	return outcome(ask(s, "set", { st.stanza("username"):text(name), st.stanza("password"):text("x") }));
end
accounts.ann2 = true;
eq("two invited from one address, one right after the other", invited_from("198.51.100.7", {}, "j1") .. " " .. invited_from("198.51.100.7", {}, "j2"), "result result");
eq("who comes after them without one has to wait", register(stream("198.51.100.7"), "j3"), WAIT);
clock = clock + 599;
eq("an invited one does not", invited_from("198.51.100.7", {}, "j4"), "result");
clock = clock + 2;
eq("the ten minutes begin with the last account, the invited one's too", register(stream("198.51.100.7"), "j5"), WAIT);
eq("nor after one without an invitation", register(stream("198.51.100.8"), "j6") .. " " .. invited_from("198.51.100.8", {}, "j7"), "result result");
eq("an account's invitation waits like none", invited_from("198.51.100.8", { inviter = "ann2" }, "j8"), WAIT);
roles.ann2 = "prosody:admin";
eq("an administrator's does not", invited_from("198.51.100.8", { inviter = "ann2" }, "k1"), "result");
eq("nor by the command that names him otherwise", invited_from("198.51.100.8", { additional_data = { source = "ann2@home.test/x" } }, "k2"), "result");
roles.ann2 = nil;
eq("who is an administrator no more spares nobody", invited_from("198.51.100.8", { inviter = "ann2" }, "k3"), WAIT);
eq("an account's invitation where nobody has to wait", invited_from("198.51.100.9", { inviter = "ann2" }, "k4"), "result");
eq("takes the turn: a second one of his has to wait", invited_from("198.51.100.9", { inviter = "ann2" }, "k5"), WAIT);
eq("an administrator's, before the time is over", invited_from("198.51.100.9", {}, "k5"), "result");
eq("an invitation for many spares nobody the wait", invited_from("198.51.100.8", { reusable = true }, "j8"), WAIT);
eq("an invited one who fails", invited_from("198.51.100.8", {}, "bob"), "conflict");
eq("frees nobody else", register(stream("198.51.100.8"), "j9"), WAIT);
eq("the proof on a stream whose invitation is used is no invitation", (function ()
	local s = stream("198.51.100.8");
	s.validated_invite = { token = "t1", used = true };
	return register(s, "j9");
end)(), WAIT);
clock = clock + 601;
eq("an account's invitation, once the time is over", invited_from("198.51.100.9", { inviter = "ann2" }, "k6"), "result");
clock = clock + 601;

-- the other ways, each a new start of the module
local function again(opts)
	for _, list in pairs { hooks[HOST], hooks.global } do
		for event, l in pairs(list) do
			local kept = {};
			for _, h in ipairs(l) do if h.of ~= "registration" then kept[#kept + 1] = h end end
			list[event] = kept;
		end
	end
	for _, k in ipairs { "registration_open", "registration_via", "registration_lan", "registration_not_lan", "registration_own_networks" } do options[HOST][k] = opts[k] end
	prosody.hosts[HOST].modules.registration = nil;
	loaded(HOST, "registration");
end
local function asked(address, more)
	local session = stream(address);
	for k, v in pairs(more or {}) do session[k] = v end
	local got = ask(session, "get");
	if got.attr.type == "error" then return outcome(got), session end
	return got:get_child("query", "jabber:iq:register"):get_child("x", "jabber:x:data") and "proof" or "plain", session;
end
local function plain(session, name) return outcome(ask(session, "set", { st.stanza("username"):text(name), st.stanza("password"):text("x") })) end
local function announced()
	local features = st.stanza("features"):tag("register", { xmlns = "http://jabber.org/features/iq-register" }):up()
		:tag("register", { xmlns = "urn:xmpp:ibr-token:0" }):up():tag("sm");
	features:reset();
	fire(HOST, "stream-features", { origin = stream(), features = features });
	local names = {};
	for _, tag in ipairs(features.tags) do names[#names + 1] = tag.attr.xmlns or tag.name end
	return table.concat(names, " ");
end
local function preauth()
	local session = stream();
	fire(HOST, "stanza/iq/urn:xmpp:pars:0:preauth", { origin = session, stanza = st.iq({ type = "set", id = "p" }):tag("preauth", { xmlns = "urn:xmpp:pars:0", token = "t1" }) });
	return session.got and outcome(session.got);
end
local both = "http://jabber.org/features/iq-register urn:xmpp:ibr-token:0 sm";
local INVITED = "not-allowed: Registration on this server is by invitation only";

again { registration_via = { "invite" } };
local got, session = asked();
eq("by invitation only: nobody else gets a form", got, INVITED);
eq("nor an account", plain(session, "x1"), INVITED);
eq("both features are announced (Conversations wants the first)", announced(), both);
eq("the server's invitation registers", (invited({}, "x1")), "result");
eq("an invited account's too, for there is no proof to ask", (invited({ inviter = "x1" }, "x2")), "result");
eq("and its second", (invited({ inviter = "x1" }, "x3")), "result");
invites.t = { inviter = "x1", token = "t" };
eq("not its third (two an account here)", (asked(nil, { validated_invite = invites.t })), INVITED);
options[HOST].allow_user_invites = false;
again { registration_via = { "invite" } };
invites.u, invites.s, invites.a = { inviter = "x3", token = "u" }, { token = "s" }, { inviter = "i1", token = "a" };
eq("INVITES_ENABLED=0: somebody's from before does not count", (asked(nil, { validated_invite = invites.u })), INVITED);
eq("the server's does, and an administrator's", (asked(nil, { validated_invite = invites.s })) .. " " .. (asked(nil, { validated_invite = invites.a })), "plain plain");
options[HOST].allow_user_invites = true;

again { registration_via = { "captcha" } };
eq("by the proof alone: everybody is asked", (asked()), "proof");
eq("an invitation spares nothing", (asked(nil, { validated_invite = { token = "t" } })), "proof");
eq("nor is it announced", announced(), "http://jabber.org/features/iq-register sm");
eq("nor taken", preauth(), "not-allowed: Invitations make no accounts on this server");

local invites_register = prosody.hosts[HOST].modules.invites_register;
prosody.hosts[HOST].modules.invites_register = nil;
again { registration_via = {} };
eq("closed: the module that makes accounts of invitations is not loaded", prosody.hosts[HOST].modules.invites_register, nil);
prosody.hosts[HOST].modules.invites_register = invites_register;
got, session = asked();
eq("closed: nobody", got .. " / " .. plain(session, "x4"), "not-allowed: Registration is closed on this server / not-allowed: Registration is closed on this server");
eq("nothing is announced", announced(), "sm");
eq("no invitation is taken", preauth(), "not-allowed: Invitations make no accounts on this server");
eq("nor one that is on the stream", (asked(nil, { validated_invite = { token = "t" } })), "not-allowed: Registration is closed on this server");

again { registration_open = true, registration_via = { "invite" } };
got, session = asked("192.0.2.200");
eq("open: a name and a password", got .. " " .. plain(session, "x5"), "plain result");
eq("and another from the same address at once", plain(stream("192.0.2.200"), "x6"), "result");
eq("a reserved name is refused all the same", plain(stream("192.0.2.200"), "admin"), "conflict");
eq("both features", announced(), both);

-- the operator's own network, and the addresses that only look like it
local LAN = { registration_via = { "invite", "lan" }, registration_lan = { "192.168.0.0/16", "10.0.0.0/8", "fd00::/8" },
	registration_not_lan = { "192.168.1.1", "192.168.1.5", "fd00:1::1" }, registration_own_networks = { "10.89.0.0/24", "fd00:89::/64" } };
local BOTH = "not-allowed: Registration on this server is by invitation, or from its own network";
again(LAN);
got, session = asked("192.168.1.20");
eq("from the LAN a name and a password", got .. " " .. plain(session, "x7"), "plain result");
eq("one an address there too", plain(stream("192.168.1.20"), "x8"), "resource-constraint: Users are not allowed to register accounts so quickly");
for address, what in pairs { ["::ffff:192.168.1.21"] = "an IPv4 address written as IPv6 is that address", ["fd00:7::9"] = "IPv6 from the LAN",
	["10.1.2.3"] = "another of its networks" } do eq(what, (asked(address)), "plain") end
for address, what in pairs { ["203.0.113.5"] = "from outside", ["2001:db8::5"] = "from outside over IPv6", ["10.89.0.1"] = "the engine's side of the container's own network",
	["::ffff:10.89.0.7"] = "the same written as IPv6", ["fd00:89::1"] = "the engine's IPv6 side", ["127.0.0.1"] = "the loopback", ["::1"] = "the loopback over IPv6",
	["169.254.3.4"] = "a link-local address", ["fe80::1"] = "a link-local IPv6 address", ["192.168.1.1"] = "the router", ["192.168.1.5"] = "the host",
	["fd00:1::1"] = "the router's IPv6 address", ["no address"] = "an address nobody can read" } do eq("not " .. what, (asked(address)), BOTH) end
eq("not over the WebSocket", (asked("192.168.1.22", { websocket_request = {} })), BOTH);
eq("nor over BOSH", (asked("192.168.1.22", { bosh_version = "1.6" })), BOTH);
session = stream(); session.ip = nil;
eq("nor without an address at all", outcome(ask(session, "get")), BOTH);
LAN.registration_own_networks = nil;
again(LAN);
eq("without the container's networks nobody counts", (asked("192.168.1.23")), "not-allowed: Registration on this server is by invitation only");
LAN.registration_own_networks = { "0.0.0.0/0", "::/0" };
again(LAN);
eq("nor where they could not be read", (asked("192.168.1.23")) .. (asked("fd00:7::9")), BOTH .. BOTH);
LAN.registration_own_networks = {};
again(LAN);
eq("nor where there is nothing of them", (asked("192.168.1.23")), "not-allowed: Registration on this server is by invitation only");
LAN.registration_own_networks, LAN.registration_via = { "10.89.0.0/24" }, { "captcha", "lan" };
again(LAN);
eq("beside the proof the LAN spares it, and others are asked", (asked("192.168.1.24")) .. " " .. (asked("203.0.113.6")), "plain proof");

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

---------------------------------------------------------------------------
-- The same three with pictures (captcha_image), drawn by a stand-in
---------------------------------------------------------------------------
local program = os.tmpname();
local function draws(what)
	local f = assert(io.open(program, "w"));
	f:write("#!/bin/sh\n", what, "\n");
	f:close();
	assert(os.execute("chmod 755 " .. program));
end
local PNG = "\137PNG\r\n\26\nsome\0bytes\n";
draws([[printf 'ACEF37\n\211PNG\r\n\032\nsome\000bytes\n']]);
options[HOST].captcha_image, options[HOST].captcha_image_program, options[HOST].captcha_image_rate = true, program, 8;
options[HOST].registration_open, options[HOST].registration_via = nil, { "captcha" };
for _, where in ipairs { HOST, ROOMS } do
	for _, name in ipairs { "captcha_pow", "registration", "muc_captcha" } do
		prosody.hosts[where].modules[name] = nil;
		for event, list in pairs(hooks[where]) do
			local kept = {};
			for _, h in ipairs(list) do if h.of ~= name then kept[#kept + 1] = h end end
			hooks[where][event] = kept;
		end
	end
end
captcha = loaded(HOST, "captcha_pow");
loaded(HOST, "registration");
loaded(ROOMS, "muc_captcha");
clock = clock + 1000;

local function picture_form(from)
	local s = stream(from);
	local got = ask(s, "get");
	local query = got:get_child("query", "jabber:iq:register");
	return s, query and query:get_child("x", "jabber:x:data"), query, got;
end
local function typed(s, form, name, text)
	local x = st.stanza("x", { xmlns = "jabber:x:data", type = "submit" });
	for var, v in pairs { username = name, password = "secret", challenge = captcha.value(form, "challenge"), ocr = text } do
		x:tag("field", { var = var }):text_tag("value", v):up();
	end
	return outcome(ask(s, "set", { x }));
end
local function has(form, var)
	for f in form:childtags("field") do if f.attr.var == var then return f end end
end
local P, form, query = picture_form("203.0.113.1");
local id = captcha.value(form, "challenge");
local uri = has(form, "ocr"):get_child("media", "urn:xmpp:media-element"):get_child("uri");
local data = query:get_child("data", "urn:xmpp:bob");
eq("a picture's form: the field ocr, whose picture is beside the form", uri.attr.type .. " " .. uri:get_text(), "image/png cid:" .. data.attr.cid);
eq("whole", base64.decode(data:get_text()), PNG);
eq("named by its sum", data.attr.cid, "sha1+" .. hashes.sha1(PNG, true) .. "@bob.xmpp.org");
eq("and its address in the web", captcha.value(form, "captcha-fallback-url"), "https://home.test:5443/captcha/" .. id .. "/image");
eq("no proof of work beside it", has(form, "SHA-256"), nil);
eq("the text stands nowhere", tostring(query):find("ACEF37", 1, true), nil);
answer = get(id .. "/image");
eq("there it is, as the client got it", answer.headers.content_type .. " " .. tostring(answer.body == PNG), "image/png true");
answer = get(id);
eq("a registration's page shows it and takes nothing", tostring(answer.body:find(id .. "/image", 1, true) ~= nil) .. " " .. tostring(answer.body:find("<form", 1, true)), "true nil");
eq("nor is anything taken there", post(id, "key=ACEF37").status_code, 404);
eq("the text registers", typed(P, form, "pat", "ACEF37"), "result");
eq("once", typed(stream("203.0.113.2"), form, "pam", "ACEF37"), "not-allowed: The CAPTCHA verification has failed");
P, form = picture_form("203.0.113.3");
eq("in small letters and with spaces too", typed(P, form, "paul", " acef37 "), "result");
P, form = picture_form("203.0.113.4");
eq("a wrong one does not", typed(P, form, "quin", "ACEF39"), "not-allowed: The CAPTCHA verification has failed");
eq("and uses the picture up", typed(P, form, "quin", "ACEF37"), "not-allowed: The CAPTCHA verification has failed");
P, form = picture_form("203.0.113.4");
eq("nor does a proof of work", submit(P, form, "quin", "home.test1"), "bad-request: Incorrect CAPTCHA submit");
P, form = picture_form("203.0.113.5");
clock = clock + 290;
eq("five minutes it is good", typed(P, form, "rosa", "ACEF37"), "result");
P, form = picture_form("203.0.113.6");
clock = clock + 301;
eq("and no longer", typed(P, form, "rob", "ACEF37"), "not-allowed: The CAPTCHA verification has failed");
for _ = 1, 8 do picture_form("203.0.113.7") end
eq("eight a minute for an address (here)", outcome(select(4, picture_form("203.0.113.7"))), "resource-constraint: Too many CAPTCHA requests");
eq("not for another", select(4, picture_form("203.0.113.8")).attr.type, "result");
clock = clock + 61;
eq("a minute on again", select(4, picture_form("203.0.113.7")).attr.type, "result");

room._data.captcha_protected, room._data.password = true, nil;
local V = "vera@far.test/1";
message = join(V, "vera");
form = message:get_child("captcha", "urn:xmpp:captcha"):get_child("x", "jabber:x:data");
eq("a room's message has the picture beside its form", message:get_child("data", "urn:xmpp:bob").attr.cid, has(form, "ocr"):get_child("media", "urn:xmpp:media-element"):get_child_text("uri"):sub(5));
id = captcha.value(form, "challenge");
eq("its page takes the answer", get(id).body:find("name='key'", 1, true) ~= nil, true);
eq("the text lets in", post(id, "id=" .. id .. "&key=+acef37&enter=OK").status_code .. " " .. tostring(in_room(V)), "200 true");
room:leave(V, true);
message = join(V, "vera");
form = message:get_child("captcha", "urn:xmpp:captcha"):get_child("x", "jabber:x:data");
local iq = st.iq({ type = "set", id = "b", from = V, to = room.jid }):tag("captcha", { xmlns = "urn:xmpp:captcha" })
	:tag("x", { xmlns = "jabber:x:data", type = "submit" })
	:tag("field", { var = "challenge" }):text_tag("value", captcha.value(form, "challenge")):up()
	:tag("field", { var = "ocr" }):text_tag("value", "ACEF37"):reset();
local told;
fire(ROOMS, "iq-set/bare/urn:xmpp:captcha:captcha", { origin = { send = function (r) told = r end }, stanza = iq });
eq("and so in the client", told.attr.type .. " " .. tostring(in_room(V)), "result true");
room:leave(V, true);

draws("exit 1");
eq("a program that draws nothing registers nobody", outcome(select(4, picture_form("203.0.113.9"))), "internal-server-error: Unable to generate a CAPTCHA");
eq("and lets nobody in", outcome(join(V, "vera")), "internal-server-error: Unable to generate a CAPTCHA");
draws("echo ACEF37; echo no picture");
eq("nor one without a picture", outcome(select(4, picture_form("203.0.113.9"))), "internal-server-error: Unable to generate a CAPTCHA");
os.remove(program);

print(("%d checks, %d failed"):format(ran, failed));
os.exit(failed == 0 and 0 or 1);
