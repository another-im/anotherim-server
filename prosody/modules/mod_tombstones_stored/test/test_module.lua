-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_tombstones_stored.lua beside Prosody's own mod_tombstones and
-- core.usermanager; the storage and the authentication module are stand-ins
-- (tests/heir.sh has it live). Run at the image's build:
--   lua5.4 test_module.lua DIR
local failed, ran = 0, 0;
local function eq(name, got, want)
	ran = ran + 1;
	if got ~= want then failed = failed + 1; print("FAIL " .. name .. "\n  got  " .. tostring(got) .. "\n  want " .. tostring(want)); else print("ok   " .. name); end
end
local HOST = "home.test";
local new_events = require "prosody.util.events".new;
local st = require "prosody.util.stanza";
local graves, accounts, broken, expiry = {}, { bob = "pw" }, false, nil;
local provider = { name = "stand-in";
	create_user = function (user, password) accounts[user] = password or ""; return true end;
	delete_user = function (user) if user == "nan" then return nil, "read only" end accounts[user] = nil; return true end;
	user_exists = function (user) return accounts[user] ~= nil end };
local host = { type = "local", events = new_events(), sessions = {}, users = provider };
prosody = { hosts = { [HOST] = host }, events = new_events(), bare_sessions = {}, full_sessions = {} };
hosts = prosody.hosts;
package.loaded["prosody.core.modulemanager"] = { load = function () end };
local archive, stuck, down = {}, false, false;   -- what is stored of a name; it does not go; nothing is written
local driver = { purge = function (_, user) if stuck then return false, "the archive is locked" end archive[user] = nil; return true end };
local storagemanager = { purge = function (user) driver:purge(user); return true end, get_driver = function () return driver, "sql" end };
package.loaded["prosody.core.storagemanager"] = storagemanager;
package.loaded["prosody.core.configmanager"] = { get = function () end };
local usermanager = require "prosody.core.usermanager";

local commands, envs, parts = {}, {}, "MUX";
local sent, kept = {}, 0;   -- what the module sends; how many requests came as far as mod_presence
local function load(name, path)
	local module = { host = HOST };
	local env = setmetatable({ module = module }, { __index = _G });
	function module:depends(other) return envs[other] end
	function module:get_option_integer(_, default) return default end
	function module:get_option_period() return expiry end
	function module:get_option_string() return parts end
	function module:log() end
	function module:send(s) sent[#sent + 1] = s.attr.type .. " from " .. s.attr.from .. " to " .. s.attr.to end
	function module:open_store(store, kind)
		if store == "accounts" then return { get = function (_, user) if broken then return nil, "down" end return accounts[user] end } end
		if kind ~= "map" then return { get = function () if broken then return nil, "down" end return next(graves) and graves or nil end } end
		return { get = function (_, _, key) if broken then return nil, "down" end return graves[key] end,
			set = function (_, _, key, value) if down then return nil, "read only" end graves[key] = value; return true end };
	end
	function module:hook(event, f, priority) host.events.add_handler(event, f, priority) end
	function module:hook_global(event, f, priority) prosody.events.add_handler(event, f, priority) end
	function module:handle_items(kind, added) assert(kind == "auth-provider"); added { item = provider } end
	function module:add_item(_, item) commands[item.name] = item.handler end
	assert(loadfile(path, "t", env))();
	envs[name] = env;
	return module;
end
load("tombstones", "/usr/lib/prosody/modules/mod_tombstones.lua");
local module = load("tombstones_stored", (arg[1] or "..") .. "/mod_tombstones_stored.lua");

local function make(user) local ok, err = usermanager.create_user(user, "new", HOST); return ok and "made" or err end
local function registers(user)   -- in a client
	local event = { username = user, host = HOST, allowed = true };
	host.events.fire_event("user-registering", event);
	return event.allowed and "let in" or event.error_condition or "refused";
end
local function gone(user)   -- somebody's presence to USER
	local said = {};
	host.events.fire_event("presence/bare", { origin = { send = function (s) said[#said + 1] = s.attr.type end }, stanza = st.presence { from = "bob@away.test", to = user .. "@" .. HOST } });
	return table.concat(said, " ");
end
local function asks(user, resource)   -- somebody who wants to see USER
	sent, kept = {}, 0;
	host.events.fire_event(resource and "presence/full" or "presence/bare", { origin = { send = function () end },
		stanza = st.presence { type = "subscribe", from = "bob@away.test/phone", to = user .. "@" .. HOST .. (resource or "") } });
	return (sent[1] or "nothing sent") .. ", kept " .. kept;
end
for _, event in ipairs { "presence/bare", "presence/full" } do host.events.add_handler(event, function (e) if e.stanza.attr.type == "subscribe" then kept = kept + 1; return true end end, 0) end
local printed;
local function shell(name, arg, word)
	printed = {};
	local ok, text = commands[name]({ session = { print = function (...) printed[#printed + 1] = table.concat({ ... }, " ") end } }, arg, word);
	return ok and text or "refused: " .. text;
end

eq("a name nobody had: in a client, by the operator", registers "zoe" .. ", " .. make "zoe", "let in, made");
usermanager.delete_user("zoe", HOST);
eq("a deleted name is refused in a client, at once", registers "zoe", "conflict");
eq("and by every other way, with the way out", make "zoe", "zoe@home.test was a deleted account's name. To give it away: prosodyctl shell tombstones free zoe@home.test");
eq("no account came of it", accounts.zoe, nil);
eq("who writes to it is told that it is gone", gone "zoe", "error unsubscribe");
eq("who asks to see it is told no, and is not kept for the next owner", asks "zoe", "unsubscribed from zoe@home.test to bob@away.test, kept 0");
eq("nor by the address of a device", asks("zoe", "/phone"), "unsubscribed from zoe@home.test to bob@away.test, kept 0");
eq("a living account is asked", asks "bob", "nothing sent, kept 1");
host.roster_cache = { cleared = {}, set = function (self, who, what) self.cleared[#self.cleared + 1] = who .. " " .. tostring(what) end };
eq("it is listed", shell("list", HOST) .. ": " .. (printed[1] or ""):match "^%S+", "1 names: zoe@home.test");

local asked = {};
prosody.events.add_handler("deleted-name-free", function (event) asked[#asked + 1] = event.username .. "@" .. event.host; event.failed = event.username == "stuck" and "the disk is full" or nil; event.done[#event.done + 1] = "its files stay" end);
eq("with MUX on it is not freed by this alone", shell("free", "zoe@home.test"), "refused: Not freed: MUX may keep what was the old one's. On the host, with the deployment's domain: scripts/free-name.sh <domain> zoe@home.test");
eq("and nothing is touched", (make "zoe" ~= "made" and "shut" or "free") .. " " .. #asked, "shut 0");
eq("freed, once that is said to be done", shell("free", "zoe@home.test", "parts-done"), "zoe@home.test can be registered again. Of the old account: its files stay");
eq("nothing of the old one's contact list is left in the memory", table.concat(host.roster_cache.cleared, ", "), "zoe@home.test nil");
eq("what the old one left was asked about, before", asked[1], "zoe@home.test");
eq("then it can be registered", registers "zoe" .. ", " .. make "zoe", "let in, made");
eq("and nobody is told that it is gone", gone "zoe", "");
eq("a living account is not freed", shell("free", "zoe@home.test"), "refused: No deleted account had the name zoe@home.test");

graves.both, accounts.both = 1700000000, "pw";   -- given away by adduser of 202612.2
eq("a name with an account and a tombstone: not called gone", gone "both", "");
eq("... and is asked as any other", asks "both", "nothing sent, kept 1");
eq("nothing of the account's is touched", shell("free", "both@home.test") .. "; asked " .. #asked, "refused: both@home.test has an account: nothing was done; asked 1");
archive.both = "words";
eq("nor by clearing after a deletion", shell("clear", "both@home.test") .. "; " .. archive.both, "refused: both@home.test: it has an account, nothing was done; words");
eq("the list says so", shell("list", HOST) .. (printed[1] or ""):match "has an account.*", "1 nameshas an account all the same");

-- deleting: the tombstone first, and what the storage says is said
local function delete(user) local ok, err = usermanager.delete_user(user, HOST); return ok and "deleted" or err end
accounts.kim, archive.kim, down = "pw", "words", true;
eq("no tombstone, no deletion", delete "kim", "the account is not deleted, the storage does not answer: read only");
eq("the account is whole", tostring(accounts.kim) .. " " .. tostring(archive.kim), "pw words");
down = false;
accounts.nan, archive.nan = "pw", "words";
eq("the account does not go: it is said", delete "nan", "the account is not deleted: read only");
eq("it is whole, without a tombstone", tostring(accounts.nan) .. " " .. tostring(archive.nan) .. " " .. tostring(graves.nan), "pw words nil");
accounts.lee, archive.lee = "pw", "words";
stuck = true;
eq("what stays behind is said", delete "lee", "the account is deleted, but not all that belonged to it: the archive is locked. Its name stays shut. To clear the rest: prosodyctl shell tombstones clear lee@home.test");
eq("the name is shut", registers "lee", "conflict");
eq("and not given away with it", shell("free", "lee@home.test", "parts-done"), "refused: Not freed, what the old account left cannot be cleared now: the archive is locked");
eq("still shut", registers "lee", "conflict");
eq("nor cleared by itself", shell("clear", "lee@home.test"), "refused: Not cleared: the archive is locked");
stuck = false;
eq("cleared, the name shut", shell("clear", "lee@home.test") .. "; " .. tostring(archive.lee) .. ", " .. registers "lee", "nothing of lee@home.test is left, and its name stays shut; nil, conflict");
eq("a living account is not", shell("clear", "bob@home.test"), "refused: No deleted account had the name bob@home.test");
archive.lee = "words";
stuck = false;
eq("given away once it can be cleared", shell("free", "lee@home.test", "parts-done"):match "^%S+ can be registered again", "lee@home.test can be registered again");
eq("and cleared", archive.lee, nil);
eq("the same again brings a deletion to its end", delete "kim" .. " " .. tostring(archive.kim), "deleted nil");
broken = true;
eq("whether there is an account is not known: nothing is cleared", (shell("free", "kim@home.test", "parts-done"):match "^refused"), "refused");
broken = false;
eq("another host's purge is Prosody's own", storagemanager.purge("bob", "away.test"), true);

graves.stuck = 1700000000;
eq("what cannot be taken away keeps the name shut", shell("free", "stuck@home.test", "parts-done"), "refused: Not freed, what the old account left cannot be taken away now: the disk is full");
eq("still", make "stuck" ~= "made", true);
broken = true;
eq("the storage away: refused, not let through", make "new" ~= "made" and registers "new2", "conflict");
broken = false;
eq("another name goes through", make "carl", "made");
module.unload();
graves.dan = 1700000000;
eq("unloaded, the authentication module is as it was", make "dan", "made");

expiry = 1000;   -- names come back by themselves (user_tombstone_expiry)
load("tombstones", "/usr/lib/prosody/modules/mod_tombstones.lua");
load("tombstones_stored", (arg[1] or "..") .. "/mod_tombstones_stored.lua");
graves.fay, graves.stuck, graves.gus, asked = os.time() - 2000, os.time() - 2000, os.time() - 10, {};
eq("an expired name is taken, and what the old one left is asked about", make "fay" .. " " .. tostring(asked[1]), "made fay@home.test");
eq("if that does not go, it is not", make "stuck" ~= "made" and accounts.stuck == nil, true);
graves.hal, accounts.hal, asked = os.time() - 2000, "pw", {};
make "hal";
eq("one that somebody has already is not freed under them", #asked, 0);
eq("one that has not expired is refused", make "gus" ~= "made", true);
print(string.format("%d of %d", ran - failed, ran));
os.exit(failed == 0 and 0 or 1);
