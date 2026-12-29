-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_guests.lua itself against Prosody's own util libraries (its SASL
-- among them), the server around it a stub: who is counted as a guest and
-- when, whose anonymous logins it answers, what its sweep removes. No
-- network (tests/prosody.sh has a live guest).
--   lua5.4 test_guests.lua DIR (in the Prosody image; the image's build runs it)
local dir = arg[1] or "..";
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
local HOST = "home.test";
local purged = {};
package.loaded["prosody.core.storagemanager"] = { purge = function (name) purged[#purged + 1] = name; return true end };
local tasks = {};   -- util.timer's, which outlive a module
package.loaded["prosody.util.timer"] = { add_task = function (_, f) tasks[#tasks + 1] = f end };
local function next_turn() local due = tasks; tasks = {}; for _, f in ipairs(due) do f() end end
local sasl = require "prosody.util.sasl";
local st = require "prosody.util.stanza";

local options = { guests_services = { "conference." .. HOST }, guests_pow = 0, guests_max = 3, guests_max_per_ip = 0 };
local hooks, timers = {}, {};
local stores = {};          -- name -> { [user] = data }; broken[name]: its users() fails
local broken, unread, accounts = {}, {}, {};
local module = { host = HOST };
function module:get_option_set(name, default)
	local set = require "prosody.util.set";
	return set.new(options[name] or default);
end
function module:get_option_integer(name, default) return options[name] == nil and default or options[name] end
function module:log() end
local env;
function module:require(lib) return assert(loadfile(dir .. "/" .. lib .. ".lib.lua", "t", env))() end
function module:add_timer(delay, f) timers[#timers + 1] = { delay = delay, f = f } end
local function pass(seconds)   -- SECONDS go by: what is due by then runs once
	local all = timers; timers = {};
	for _, t in ipairs(all) do
		if t.delay <= seconds then t.f() else t.delay = t.delay - seconds; timers[#timers + 1] = t end
	end
end
function module:hook(name, f) hooks[name] = hooks[name] or {}; table.insert(hooks[name], f) end
function module:hook_global(name, f) self:hook("global/" .. name, f) end
function module:open_store(name)
	stores[name] = stores[name] or {};
	local s = stores[name];
	return {
		get = function (_, user)
			if unread[name] then return nil, "the store does not answer" end
			return s[user];
		end,
		set = function (_, user, data) s[user] = data; return true end,
		users = function ()
			if broken[name] then error("the store does not answer") end
			return next, s, nil;
		end,
	};
end
local function fire(name, event)
	for _, f in ipairs(hooks[name] or {}) do
		local r = f(event);
		if r ~= nil then return r end
	end
end

-- the accounts' provider, as mod_auth_internal_hashed gives a handler
local provider = {
	user_exists = function (name)   -- as Prosody's own says it: nil and a message for nobody, and for no answer alike
		if accounts[name] then return true end
		return nil, "Auth failed. Invalid username";
	end,
	get_sasl_handler = function () return sasl.new(HOST, { plain_test = function () return false end }) end,
};
local sessions = {};
local prosody = { hosts = { [HOST] = { users = provider, sessions = sessions, modules = {},
	authz = { get_role_by_name = function (name) return { name = name } end } } } };
env = setmetatable({ module = module, prosody = prosody }, { __index = _G });
local function load_guests() hooks, timers = {}, {}; assert(loadfile(dir .. "/mod_guests.lua", "t", env))() end
load_guests();
-- F(...), stopped with an error where it does not end
local function ending(f, ...)
	debug.sethook(function () error("it never ends", 0) end, "", 10000000);
	local r = table.pack(pcall(f, ...));
	debug.sethook();
	return table.unpack(r, 1, r.n);
end

-- An anonymous login as mod_saslauth runs it; the session, or nil and why
local function login()
	local session = { type = "c2s_unauthed", ip = "192.0.2.1", secure = true, host = HOST };
	function session:close(reason)
		self.closed = reason and reason.condition or "closed";
		if self.resource then sessions[self.username] = nil; fire("resource-unbind", { session = self }) end
	end
	local handler = provider.get_sasl_handler(session);
	if not handler:select("ANONYMOUS") then return nil, "ANONYMOUS is not offered" end
	local status, condition, text = handler:process("");
	if status ~= "success" then return nil, text or condition end
	session.username, session.type = handler.username, "c2s_unbound";
	fire("authentication-success", { session = session });
	return session;
end
local function bind(session)   -- as core.sessionmanager; true, or nil and the condition
	local event = { session = session };
	if fire("pre-resource-bind", event) == false then return nil, event.error and event.error.condition or "not-allowed" end
	session.type, session.resource = "c2s", "r";
	sessions[session.username] = { sessions = { r = session } };
	fire("resource-bind", { session = session });
	return true;
end
local function unbind(session)
	sessions[session.username] = nil;
	fire("resource-unbind", { session = session });
	pass(1);
end

---------------------------------------------------------------------------
-- Another host's own anonymous logins (authentication = "anonymous")
---------------------------------------------------------------------------
local function elsewhere()
	local handler = sasl.new("guest.elsewhere.test", { anonymous = function () return true end });
	if not handler:select("ANONYMOUS") then return "ANONYMOUS is not offered" end
	local ok, status, condition = ending(handler.process, handler, "");
	if not ok then return "error: " .. tostring(status):gsub("^.-:%d+: ", "") end
	return status == "success" and handler.username ~= nil and handler.role == nil and "success as Prosody's own" or condition;
end
eq("a host with Prosody's own anonymous logins goes on as before", elsewhere(), "success as Prosody's own");
---------------------------------------------------------------------------
-- What a start sweeps: the names this module wrote down, and no other
---------------------------------------------------------------------------
local third = login(); bind(third);
local crashed = third.username;         -- bound, never unbound: as a crash leaves it
local by_hand = "12345678901234567890";  -- an account made by hand with a guest's kind of name, data and all
stores.roster = { [crashed] = {}, [by_hand] = {} };
accounts[by_hand] = nil;                 -- and a lookup that does not find it
purged = {};
sessions[crashed] = nil;
fire("global/server-started", {});
table.sort(purged);
eq("a start removes the guest a crash left, and no other name of digits", table.concat(purged, " "), crashed);

stores.roster[crashed] = {};

purged = {};
-- written down again, and then the store of the names does not answer
for name, s in pairs(stores) do if name ~= "roster" then s[crashed] = { guest = true }; broken[name] = true end end
fire("global/server-started", {});
eq("when the store of its names does not answer, nothing is removed", #purged, 0);
for name in pairs(broken) do broken[name] = nil end
unread.guests = true;
fire("global/server-started", {});
eq("nor when a name cannot be read back from it", #purged, 0);
unread.guests = nil;
accounts[crashed] = true;
fire("global/server-started", {});
eq("nor a name written down that has become an account", #purged, 0);
accounts[crashed] = nil;
fire("global/server-started", {});
eq("and once the store answers and the name is nobody's, the guest is removed", table.concat(purged, " "), crashed);

---------------------------------------------------------------------------
-- Who is counted (guests_max is 3 here)
---------------------------------------------------------------------------
for _ = 1, 4 do login() end   -- four that log in and never bind: a dropped connection (one guest is bound from above)
local guest, why = login();
eq("four logins that never bound do not fill the three places", guest and "let in" or why, "let in");
bind(guest);
local second = login();
bind(second);   -- with the one the sweep's part left bound: three
guest, why = login();
eq("three bound guests do", guest and "let in" or why, "too many guests, try again later");
unbind(second);
guest, why = login();
eq("and one that left makes room", guest and "let in" or why, "let in");
eq("what the one that left kept is removed", purged[#purged], second.username);

---------------------------------------------------------------------------
-- The limit of an address: so many in any minute, not in each of the clock's or of its first login's
---------------------------------------------------------------------------
local time = require "prosody.util.time";
local real_now, clock = time.now, 1000;
time.now = function () return clock end;
module.unload();
options.guests_max, options.guests_max_per_ip = 0, 3;
stores.guests = {};
load_guests();
local function logins_at(t, n)     -- how many of N at T are let in
	clock = t;
	local let_in = 0;
	for _ = 1, n do if login() then let_in = let_in + 1 end end
	return let_in;
end
eq("three logins of one address: one, and two 59 seconds later", logins_at(1000, 1) + logins_at(1059, 2), 3);
eq("a minute after the first there is room for one more, not for three", logins_at(1060, 3), 1);
eq("none before the next two are a minute old", logins_at(1118, 1), 0);
eq("then for two; those refused did not count", logins_at(1119, 3), 2);
pass(60);
eq("the timer drops none that still counts", logins_at(1119, 1), 0);
module.unload();
time.now = real_now;
options.guests_max, options.guests_max_per_ip = 3, 0;
stores.guests = {}; purged = {};
load_guests();

---------------------------------------------------------------------------
-- Unloaded
---------------------------------------------------------------------------
local ours = provider.get_sasl_handler;
module.unload();
eq("unloaded: the accounts' handler is the one it was", provider.get_sasl_handler ~= ours, true);
eq("unloaded: the other host's anonymous logins still work", elsewhere(), "success as Prosody's own");
local h = provider.get_sasl_handler({ type = "c2s_unauthed" });
eq("unloaded: no ANONYMOUS among the accounts' mechanisms", h:select("ANONYMOUS") and "offered" or "not offered", "not offered");

---------------------------------------------------------------------------
-- Another module's own ANONYMOUS, one that refuses (a token is asked for),
-- registered with util.sasl before this module is loaded, or after it
---------------------------------------------------------------------------
local function theirs(_, message)
	return "failure", "not-authorized", message == "" and "a token is required" or "a wrong token";
end
sasl.registerMechanism("ANONYMOUS", { "their_token" }, theirs);
local function their_host()
	local handler = sasl.new("theirs.test", { their_token = true, anonymous = function () return false end });
	if not handler:select("ANONYMOUS") then return "ANONYMOUS is not offered" end
	local ok, status, _, text = ending(handler.process, handler, "");
	return not ok and "error: " .. tostring(status) or text or status;
end
load_guests();
eq("another module's ANONYMOUS, there first, refuses as before, and ends", their_host(), "a token is required");
guest, why = login();
eq("and a guest logs in beside it", guest and "let in" or why, "let in");
module.unload();
eq("unloaded: it is still there", their_host(), "a token is required");
load_guests();
sasl.registerMechanism("ANONYMOUS", { "their_token" }, theirs);
eq("another module's ANONYMOUS, there later, refuses as before", their_host(), "a token is required");
guest, why = login();
eq("and a guest logs in beside that one", guest and "let in" or why, "let in");

local session = { type = "c2s_unauthed", ip = "192.0.2.1", secure = true, host = HOST };
h = provider.get_sasl_handler(session);
h:select("PLAIN");
eq("an account's mechanism is the accounts' own, whatever is asked for after it", h:process("\0ann\0wrong") == "failure" and not h:select("ANONYMOUS"), true);
h = h:clean_clone();
eq("after a failed login the stream's next one may be a guest's", h:select("ANONYMOUS") and h:process(""), "success");
h = provider.get_sasl_handler({ type = "c2s_unauthed", ip = "192.0.2.1", secure = true, host = HOST });
h:select("ANONYMOUS");
module.unload();
eq("unloaded: a stream that was offered ANONYMOUS before gets no guest", h:process(""), "failure");

---------------------------------------------------------------------------
-- Accounts whose backend says yes to every name (OAuth, Dovecot, HTTP)
---------------------------------------------------------------------------
load_guests();
local user_exists = provider.user_exists;
provider.user_exists = function () return true end;
local ok, one, text = ending(login);
eq("a backend that knows every name does not hold the server up, and lets a guest in", ok and (one and "let in" or text) or one, "let in");
if ok and one then
	purged = {};
	bind(one); unbind(one);
	eq("and what the guest kept there is removed", table.concat(purged, " "), one.username);
end
provider.user_exists = user_exists;

---------------------------------------------------------------------------
-- A login that never binds
---------------------------------------------------------------------------
stores.guests = {}; purged = {};
load_guests();
local silent, soon = login(), login();
eq("a guest's name is written down when it logs in", stores.guests[silent.username] ~= nil and stores.guests[soon.username] ~= nil, true);
pass(30); bind(soon); pass(29);
eq("within a minute nothing is done to it", silent.closed or #purged, 0);
pass(1);
eq("one that has not bound after a minute is closed", silent.closed, "connection-timeout");
eq("what its login left is removed, and nobody else's", table.concat(purged, " "), silent.username);
eq("the one that bound in time stays", soon.closed, nil);
eq("and the closed one cannot bind any more", bind(silent), nil);

for _ = 1, 4 do login() end
local waiting = {};
for i = 1, 3 do waiting[i] = login() end   -- before the places are taken
bind(waiting[1]); bind(waiting[2]);        -- with SOON: three
local bound, condition = bind(waiting[3]);
eq("logins gathered beforehand do not bind past the three places", bound or condition, "resource-constraint");
unbind(waiting[1]);
eq("and one that left makes room for it", bind(waiting[3]), true);

---------------------------------------------------------------------------
-- Guests that are in when the module is reloaded, or unloaded
---------------------------------------------------------------------------
stores.guests = {}; purged = {};
load_guests();
local here, waits = login(), login(); bind(here);
module.reloading = true;
local saved = module.save and module.save();
module.unload();
load_guests();
if module.restore then module.restore(saved) end
module.reloading = nil;
eq("reloaded: the guests stay", here.closed or waits.closed, nil);
eq("and one that had not bound yet binds", bind(waits), true);
bind((login()));
eq("they are counted as before", select(2, login()), "too many guests, try again later");
unbind(waits);
eq("and what they leave is removed as before", purged[1], waits.username);
local fresh = login();
purged = {};
module.unload();
eq("unloaded: the fence is gone, so they are closed, bound or not", tostring(here.closed) .. " " .. tostring(fresh.closed), "policy-violation policy-violation");
eq("and what they left is removed", #purged, 3);

-- a reload whose new file does not start: no module, and so no fence
stores.guests = {}; purged = {}; tasks = {};
load_guests();
prosody.hosts[HOST].modules.guests = module;
here, waits = login(), login(); bind(here);
module.reloading = true;
module.save();
module.unload();
prosody.hosts[HOST].modules.guests = nil;
module.reloading = nil;
next_turn();
eq("a reload that failed closes the guests", tostring(here.closed) .. " " .. tostring(waits.closed), "policy-violation policy-violation");
eq("and removes what they left", #purged, 2);
load_guests();
prosody.hosts[HOST].modules.guests = module;
here = login(); bind(here);
module.reloading = true;
saved = module.save();
module.unload();
load_guests();
module.restore(saved);
module.reloading = nil;
next_turn();
eq("one that did not keeps them", here.closed, nil);

-- one guest whose close fails
purged = {};
local broken_one, others = login(), { login(), login() };
bind(broken_one);
function broken_one:close() error("its connection is broken") end
local ended = pcall(module.unload);
eq("unloaded: a guest whose close fails holds nobody else up", tostring(ended) .. " " .. tostring(others[1].closed) .. " "
	.. tostring(others[2].closed) .. " " .. tostring(here.closed), "true policy-violation policy-violation policy-violation");
eq("and what it left is removed too", #purged, 4);

print(string.format("%d of %d", ran - failed, ran));
os.exit(failed == 0 and 0 or 1);
