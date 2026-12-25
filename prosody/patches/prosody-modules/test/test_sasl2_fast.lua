-- mod_sasl2_fast, the community module as patches/prosody-modules/03 leaves
-- it, on Prosody's own util libraries, the server around it a stub: a login
-- token is taken for an account that is enabled, and refused for one that is
-- disabled or whose password was changed since. No network (tests/prosody.sh asks a live server).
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
package.loaded["core.usermanager"] = { get_account_info = function () return account end };
local now = os.time();
local key = hash.sha256("phone", true) .. "-cur";
local tokens = {};
module = { _log = function () end; host = "home.test" };
function module:get_option_number(_, default) return default end
function module:open_store()
	return { get = function (_, _, k) return tokens[k] end; set = function (_, _, k, v) tokens[k] = v; return true end };
end
function module:depends() end
function module:hook() end
function module:hook_tag() end
function module:log() end
assert(loadfile(dir .. "/mod_sasl2_fast.lua", "t", setmetatable({}, { __index = _G, __newindex = _G })))();

local function login()
	tokens = { [key] = { mechanism = "HT-SHA-256-NONE", secret = "s", issued_at = now + 0.3, expires_at = now + 1000 } };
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
	eq("and what the list of clients says of the token", is_client_fast("ann", "phone", now + change), want == "success");
end
os.exit(failed == 0 and 0 or 1);
