-- mod_sasl2_fast, the community module as patches/prosody-modules/03 leaves
-- it, on Prosody's own util libraries, the server around it a stub: a login
-- token is taken for an account that is enabled, and refused for one that is
-- disabled or whose password was changed since, to the millisecond. No network (tests/prosody.sh asks a live server).
--   lua5.4 test_sasl2_fast.lua DIR (in the Prosody image; the image's build runs it)
local dir = arg[1];
package.cpath = "/usr/lib/x86_64-linux-gnu/lua/5.4/?.so;" .. package.cpath;
package.path = "/usr/share/lua/5.4/?.lua;" .. package.path;
-- the module asks for util.* and core.*, as before Prosody 13
table.insert(package.searchers, function (name)
	if name:find("^util%.") then return function () return require("prosody." .. name) end end
end);
local hash = require "prosody.util.hashes";

local failed = 0;
local function eq(name, got, want)
	if got == want then print("ok   " .. name); return end
	failed = failed + 1;
	print("FAIL " .. name .. "\n  got  " .. tostring(got) .. "\n  want " .. tostring(want));
end

local account = {};
local clock = { now = require "prosody.util.time".now() };
package.preload["prosody.util.time"] = nil;
package.loaded["prosody.util.time"] = { now = function () return clock.now end };
package.loaded["core.usermanager"] = { get_account_info = function () return account end };
local now = math.floor(clock.now);
local key = hash.sha256("phone", true) .. "-cur";
local tokens = {};
module = { _log = function () end; host = "home.test" };
function module:get_option_number(_, default) return default end
local changes, changes_fail = {}, false;
function module:open_store(name)
	if name == "fast_password_change" then
		return { get = function (_, user) if changes_fail then return nil, "down" end return changes[user] end,
			set = function (_, user, value) if changes_fail then return nil, "down" end changes[user] = value; return true end };
	end
	return { get = function (_, _, k) return tokens[k] end; set = function (_, _, k, v) tokens[k] = v; return true end };
end
function module:depends() end
function module:hook() end
local events = {};
function module:hook_global(name, f) events[name] = f end
function module:hook_tag() end
function module:log() end
assert(loadfile(dir .. "/mod_sasl2_fast.lua", "t", setmetatable({}, { __index = _G, __newindex = _G })))();

local function login(at)
	tokens = { [key] = { mechanism = "HT-SHA-256-NONE", secret = "s", issued_at = now + (at or 0.3), expires_at = now + 1000 } };
	local handler = get_sasl_handler("ann", nil);
	handler.client_id = "phone";
	assert(handler:select("HT-SHA-256-NONE"));
	local status, what = handler:process("ann\0" .. hash.hmac_sha256("s", "Initiator"));
	return status == "success" and status or status .. " " .. tostring(what);
end
account = { enabled = true };
eq("an enabled account's token", login(), "success");
account = { enabled = false };
eq("a disabled account's", login(), "failure account-disabled");
account = {};
eq("an account of a server that knows no disabling", login(), "success");
for change, want in pairs({ [-60] = "success", [-1] = "success", [0] = "failure credentials-expired", [1] = "failure credentials-expired" }) do
	account = { enabled = true, password_updated = now + change };
	eq("a password changed at " .. change, login(), want);
	eq("and what the list of clients says of the token", is_client_fast("ann", "phone"), want == "success");
end
-- the same second
local function change(at, event, user, host)
	clock.now = now + at;
	account = { enabled = true, created = account.created, password_updated = now };
	events[event or "user-password-changed"] { username = user or "ann", host = host or "home.test" };
	clock.now = now + 0.9;
end
local late, early = "success", "failure credentials-expired";
account = { enabled = true, created = now, password_updated = now };
eq("given in the second the account was made", login(0.3), late);
account.created = now - 1000; change(0.5);
eq("given before the change, within its second", login(0.3), early);
eq("in the same millisecond", login(0.5004), early);
eq("after it", login(0.51), late);
eq("the list of clients says the same", is_client_fast("ann", "phone"), true);
change(0.7);
eq("a second change within it ends the one given between them", login(0.6), early);
eq("and not the one after both", login(0.8), late);
change(0.4, nil, "bob"); change(0.95, nil, "ann", "elsewhere.test");
eq("another's change, or another host's, is not hers", login(0.8), late);
for _, event in ipairs { "user-disabled", "user-enabled" } do change(0.85, event); eq(event .. " ends it too", login(0.8), early) end
account.created = now; changes = {}; change(0.5);
eq("an account made and changed within the second: before the change", login(0.3), early);
eq("and after", login(0.6), late);
changes = {}; account.created = now - 1000;
eq("a change from before this was kept: all of its second", login(0.8), early);
changes = { ann = { at = now - 50.5 } };
eq("what is kept is an older change's: the same", login(0.8), early);
changes, account.created = {}, now; changes_fail = true;
eq("it cannot be told: the same", login(0.8), early);
change(0.5);
eq("the change could not be stored: it is known until a restart", login(0.3) .. ", " .. login(0.6), early .. ", " .. late);
changes_fail = false; change(0.7);
eq("and the next one is", login(0.6) .. ", " .. tostring(changes.ann ~= nil), early .. ", true");
os.exit(failed == 0 and 0 or 1);
