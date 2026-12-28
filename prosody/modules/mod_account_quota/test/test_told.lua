-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- What the hourly run of mod_account_quota.lua says to people, and when: the
-- module itself with its libraries, the database a stub that knows how large
-- each archive is and answers the module's own queries.
--   lua5.4 test_told.lua DIR (in the Prosody image; the image's build runs it)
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

local HOST = "home.test";
local accounts, archive, offline = { ann = true }, {}, {};   -- archive: bytes by user, in messages of ten
package.loaded["prosody.core.usermanager"] = { user_exists = function (user) return accounts[user] or false end };

local engine = { params = { driver = "SQLite3" } };
function engine:transaction(f) f(); return true end
function engine:select(sql, ...)
	local args, out = { ... }, {};
	if sql:find("OCTET_LENGTH('x')", 1, true) then out = { { 1 } };
	elseif sql:find("HAVING", 1, true) then
		for _, sizes in ipairs { archive, offline } do for user, n in pairs(sizes) do if n >= args[2] then out[#out + 1] = { user } end end end
	elseif sql:find("LIMIT", 1, true) then
		for i = 1, math.min(500, (args[3] == "archive" and archive or offline)[args[2]] // 10) do out[i] = { i, 10 } end
	else out = { { 70, 0, offline[args[2]] or 0, archive[args[2]] or 0 } } end
	local i = 0;
	return function () i = i + 1; return out[i] end;
end
function engine:delete(_, _, user, store, last) local s = store == "archive" and archive or offline; s[user] = s[user] - last * 10 end

local stores, broken = {}, nil;   -- broken: what cannot be done with the marks
local function open_store(name)
	stores[name] = stores[name] or {};
	local data, s = stores[name], {};
	local function down(what) return name == "account_quota_told" and broken == what end
	function s:get(user) if down "get" then return nil, "down" end return data[user] end
	function s:set(user, value) if down "set" then return nil, "down" end data[user] = value; return true end
	function s:users() return next, data end
	return s;
end

local hourly, commands, sent;
local function start(limit)
	local module = { host = HOST };
	local env = setmetatable({ module = module }, { __index = function (_, name) return _G[name] or error("read a non-existent global '" .. name .. "'", 2) end });
	function module:get_host_type() return "local" end
	function module:get_option(name, default) return name == "account_quota" and limit or default end
	function module:open_store(name) return open_store(name) end
	function module:shared() return { engine } end
	function module:hook() end
	function module:hook_global() end
	function module:hourly(_, f) hourly = f end
	function module:log() end
	function module:send(stanza) sent[#sent + 1] = stanza end
	function module:add_item(_, item) commands[item.name] = item.handler end
	function module:require(name) return assert(loadfile(dir .. "/" .. name .. ".lib.lua", "t", env))() end
	commands = {};
	assert(loadfile(dir .. "/mod_account_quota.lua", "t", env))();
end
prosody = { hosts = {} };

-- what a run says when ann's archive has BYTES
local function run(bytes)
	archive.ann, sent = bytes, {};
	hourly();
	local said = {};
	for i, m in ipairs(sent) do said[i] = m:get_child_text("body") end
	return table.concat(said, "|");
end
local function quiet(name, ...)
	for _, bytes in ipairs { ... } do eq(name .. ": nothing at " .. bytes, run(bytes), "") end
end
local function says(name, bytes, begin) eq(name, run(bytes):sub(1, #begin), begin) end

start(1000);
quiet("a new account", 0, 790);
eq("80", run(800), "80 % of your space for message history on home.test is used (800 bytes of 1000 bytes). When it is full, your oldest messages "
	.. "are deleted from your history on the server; new ones still arrive.");
eq("an ordinary message of the server to the account", ("%s %s %s %s"):format(sent[1].attr.type, sent[1].attr.from, sent[1].attr.to, sent[1].attr["xml:lang"]),
	"chat home.test ann@home.test en");
quiet("around the mark", 800, 790, 810, 750, 800, 940);
start(1000);
quiet("after a restart", 800);
quiet("five points below it", 740);
says("... and again", 810, "81 % ");
says("95", 950, "95 % ");
quiet("around that one", 940, 960, 900, 1000);
for _, bytes in ipairs { 1200, 1100, 1300 } do
	quiet("trimmed at each run", bytes);
	eq("... to the limit", archive.ann, 1000);
end
quiet("five points below that", 890);
says("... and again", 950, "95 % ");
quiet("no archive any more", 0);
eq("... the mark is given up", next(stores.account_quota_told), nil);
eq("past the limit at once: one word", run(1500), "Your space for message history on home.test is full (1000 bytes). Your oldest messages are deleted "
	.. "from your history on the server; new ones still arrive.");
eq("... and it is so", archive.ann, 1000);

-- limits of its own
stores.account_quota.ann = { messages = 10000 }; start(1000);
quiet("a larger one of its own", 1500);
says("... counts", 8000, "80 % ");
stores.account_quota.ann = { messages = -1 }; start(1000);
quiet("without a limit", 20000);
eq("... no mark stays", next(stores.account_quota_told), nil);
eq("... nor is anything deleted", archive.ann, 20000);
stores.account_quota.ann = { messages = 500 }; start("unlimited");
says("one of its own where nobody has any", 400, "80 % ");
stores.account_quota.ann = nil; start("unlimited");
quiet("nobody has any", 5000);
eq("... no mark stays", next(stores.account_quota_told), nil);

-- the offline messages are held to the limit by themselves, and are no history
start(1000);
offline.ann = 1500;
quiet("waiting messages past the limit", 100);
eq("... are trimmed", offline.ann, 1000);
offline.ann = nil;
accounts.ann = nil;
quiet("an account that is gone", 900);
accounts.ann = true;
broken = "set"; quiet("the mark cannot be written", 900);
broken = "get"; quiet("nor read", 900);
broken = nil; says("and then", 900, "90 % ");

print(("%d checks, %d failed"):format(ran, failed));
os.exit(failed == 0);
