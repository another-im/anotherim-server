-- mod_account_quota.lua and uploads.lib.lua themselves, on an accounts' host
-- and an upload service, against Prosody's own util libraries, the server
-- around them a stub and the files real ones in a directory of the test's:
-- what counts, what is refused and in what words, own limits, the commands.
-- The first quota (messages) needs a database: tests/prosody.sh has it live.
--   lua5.4 test_uploads.lua DIR (in the Prosody image; the image's build runs it)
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
local HOST, UPLOAD = "home.test", "upload.home.test";
local files = os.tmpname(); os.remove(files); assert(require "lfs".mkdir(files));
local clock, shift = os.time, 0;
os.time = function (t) return t and clock(t) or clock() + shift end;

package.loaded["prosody.core.storagemanager"] = { olddm = { getpath = function (slot) return files .. "/" .. slot end } };
local accounts = { ann = true, bob = true };
package.loaded["prosody.core.usermanager"] = { user_exists = function (user) return accounts[user] or false end };
package.loaded["prosody.util.async"] = { ready = function () return false end };
prosody = { hosts = {} };
local st = require "prosody.util.stanza";

local slots, order, broken = {}, {}, false;   -- http_file_share's store
local archive = {};
function archive:find(_, q)
	if broken then return nil, "down" end
	local i = 0;
	return function ()
		while i < #order do
			i = i + 1;
			local s = slots[order[i]];
			if s and (not q or s.with == q.with and (not q.start or s.when >= q.start)) then return order[i], s.request, s.when, s.with end
		end
	end;
end
function archive:get(_, id) local s = slots[id]; if s then return s.request, s.when, s.with end return nil, "item-not-found" end
function archive:summary()
	if broken then return nil, "down" end
	local counts = {};
	for _, s in pairs(slots) do counts[s.with] = (counts[s.with] or 0) + 1 end
	return { counts = counts };
end
function archive:delete(_, q) for _, id in ipairs(q.ids) do slots[id] = nil end return #q.ids end

local own, own_broken = {}, false;   -- the limits' store
local keyval = {};
function keyval:get(user) if own_broken then return nil, "down" end return own[user] end
function keyval:set(user, data) if own_broken then return nil, "down" end own[user] = data; return true end
function keyval:users() return next, own end

local handlers, commands, timers = {}, {}, {};
local function due()   -- the timers whose time has come
	local all = timers; timers = {};
	for _, t in ipairs(all) do if t.at <= os.time() then t.f() else timers[#timers + 1] = t end end
end
local function load_module(host, kind, options)
	local env = setmetatable({}, { __index = _G });
	local module = { host = host };
	function module:get_host_type() return kind end
	function module:get_option(name, default) if options[name] == nil then return default end return options[name] end
	module.get_option_string, module.get_option_integer, module.get_option_boolean = module.get_option, module.get_option, module.get_option;
	function module:open_store(name) return name == "uploads" and archive or name == "account_quota" and keyval or {} end
	function module:hook(name, f) handlers[name] = f end
	function module:hook_global(name, f) handlers["global/" .. name] = f end
	function module:shared() return {} end
	function module:hourly() end
	function module:add_timer(delay, f) timers[#timers + 1] = { at = os.time() + delay, f = f } end
	function module:add_feature(name) handlers.feature = name end
	function module:log() end
	function module:may(action, who) return action == "http_file_share:upload" and not who:find "^guest" end
	function module:add_item(_, item) commands[item.name] = item.handler end
	function module:require(name) return assert(loadfile(dir .. "/" .. name .. ".lib.lua", "t", env))() end
	env.module = module;
	assert(loadfile(dir .. "/mod_account_quota.lua", "t", env))();
	prosody.hosts[host] = { modules = { account_quota = env } };
end
load_module(UPLOAD, "component", { http_file_share_size_limit = 5000, upload_quota_pause = 0 });
eq("deleting is off unless turned on", handlers.feature or handlers["iq-set/host/urn:xmpp:http:upload:delete:0:delete"], nil);
load_module(UPLOAD, "component", { http_file_share_size_limit = 5000, upload_quota_pause = 0, upload_delete = true });
load_module(HOST, "local", { upload_quota = 1000 });
prosody.hosts[UPLOAD].modules.http_file_share = { get_url = function (id, name) return "https://up.test/files/" .. id .. "/" .. name end };

local n = 0;
-- what http_file_share does with a slot that nothing before it refused
local function slot(who, size)
	local answer;
	local iq = st.iq({ from = who .. "/r", to = UPLOAD, type = "get", id = "x" })
		:tag("request", { xmlns = "urn:xmpp:http:upload:0", filename = "f", size = tostring(size) }):reset();
	if handlers["iq-get/host/urn:xmpp:http:upload:0:request"] { stanza = iq, origin = { send = function (s) answer = s end } } then
		local kind, condition, text = answer:get_error();
		return ("%s %s: %s"):format(kind, condition, text);
	end
	n = n + 1;
	local id = "slot" .. n;
	order[#order + 1] = id;
	slots[id] = { with = who, when = os.time(), request = iq.tags[1] };
	return "slot", id;
end
local function put(id, size, suffix)
	local f = assert(io.open(files .. "/" .. id .. (suffix or ""), "w")); f:write(("x"):rep(size)); f:close();
end
local function send(who, size) local r, id = slot(who, size); assert(r == "slot", r); put(id, size); return id end
local function run(name, ...)
	local printed;
	local ok, err = commands[name]({ session = { print = function (s) printed = s end } }, ...);
	return ok and printed or "error: " .. tostring(err);
end
local FULL = "wait resource-constraint: Your storage for files on this server is full (1000 bytes)";
local ann, bob = "ann@" .. HOST, "bob@" .. HOST;

---------------------------------------------------------------------------
-- Slots and files
---------------------------------------------------------------------------
local first = send(ann, 600);
eq("past the limit", (slot(ann, 401)), FULL);
send(ann, 400);
eq("full", (slot(ann, 1)), FULL);
eq("another account has its own", (slot(bob, 1000)), "slot");
eq("an open slot counts", (slot(bob, 1)), FULL);
shift = shift + 599;
eq("... for as long as it is good", (slot(bob, 1)), FULL);
shift = shift + 2;
local _, slow = slot(bob, 700);
eq("... and no longer", _, "slot");
put(slow, 10, "~");
shift = shift + 700;
assert(require "lfs".touch(files .. "/" .. slow .. "~", os.time()));
eq("one being received counts whole past that", (slot(bob, 301)), FULL);
shift = shift + 901;
eq("one given up for does not", (slot(bob, 1000)), "slot");
eq("a piece stays with its entry", slots[slow] ~= nil, true);
os.remove(files .. "/" .. first);
eq("a deleted file no longer counts", (slot(ann, 600)), "slot");
eq("too large for one file: left to http_file_share", (slot(ann, 5001)), "slot");
eq("a guest: left to it", (slot("guest1@" .. HOST, 9)), "slot");
eq("a gateway has no limit", (slot("1@telegram." .. HOST, 4000)), "slot");
broken = true; shift = shift + 3601;
eq("what cannot be counted is let through", (slot(ann, 1)), "slot");
broken = false;

---------------------------------------------------------------------------
-- A file deleted by its uploader
---------------------------------------------------------------------------
local DELETE = "urn:xmpp:http:upload:delete:0";
local function delete(who, url)
	local answer;
	assert(handlers["iq-set/host/" .. DELETE .. ":delete"] { origin = { send = function (s) answer = s end };
		stanza = st.iq({ from = who .. "/other", to = UPLOAD, type = "set", id = "d" }):tag("delete", { xmlns = DELETE, url = url }):reset() });
	if answer.attr.type == "result" then return #answer.tags == 0 and "result" or "more" end
	return (("%s %s"):format(answer:get_error()));
end
local dan = "dan@" .. HOST; accounts.dan = true;
eq("deleting is announced", handlers.feature, DELETE);
local id = send(dan, 600);
eq("full before", (slot(dan, 401)), FULL);
eq("another's file", delete(ann, "https://up.test/files/" .. id .. "/f"), "auth forbidden");
for _, url in ipairs { "https://up.test/files/" .. id .. "/g", "https://else.test/files/" .. id .. "/f", "https://up.test/files/none/f",
	"https://up.test/files/../f", "https://up.test/files/%2e%2e/f", "https://up.test/f" } do eq("no file: " .. url, delete(dan, url), "cancel item-not-found") end
eq("no URL", delete(dan, nil), "modify bad-request");
for _, url in ipairs { "", "f", "https://up.test/files/" .. id .. "/%zz" } do eq("no URL: " .. url, delete(dan, url), "modify bad-request") end
eq("still there", require "lfs".attributes(files .. "/" .. id, "size"), 600);
eq("one's own, however it is written", delete(dan, "https://up.test/files/" .. id .. "/%66"), "result");
eq("... gone", require "lfs".attributes(files .. "/" .. id, "size"), nil);
eq("... there is room at once", (slot(dan, 1000)), "slot");
eq("the same token again finds no way in", io.open(files .. "/" .. id .. "~", "w"), nil);
eq("... and is no file nor slot", run("get", dan):match('"used":(%d+)'), "0");
shift = shift + 590; due();
eq("... to its end", io.open(files .. "/" .. id .. "~", "w"), nil);
do   -- a second upload of the same token, open since before, breaks off (http_file_share's on_destroy) or ends (its rename)
	os.remove(files .. "/" .. id .. "~");
	eq("... nor through another connection that breaks off", io.open(files .. "/" .. id .. "~", "w"), nil);
	eq("one that ends moves the bar to the file's place", (os.rename(files .. "/" .. id .. "~", files .. "/" .. id)), true);
	eq("... which is no file", run("get", dan):match('"used":(%d+)') .. delete(dan, "https://up.test/files/" .. id .. "/f"), "0cancel item-not-found");
end
shift = shift + 80; due();
eq("then nothing is left of it", tostring(slots[id]) .. tostring(require "lfs".attributes(files .. "/" .. id .. "~", "mode")), "nilnil");
do   -- whatever comes in all the same is somebody's
	local a, b = send(dan, 10), send(dan, 10);
	for _, x in ipairs { a, b } do
		delete(dan, "https://up.test/files/" .. x .. "/f");
		local l = require "lfs"; l.rmdir(files .. "/" .. x .. "~/x"); l.rmdir(files .. "/" .. x .. "~");
	end
	put(a, 10); put(b, 4, "~");
	shift = shift + 700; due();
	assert(require "lfs".touch(files .. "/" .. b .. "~", os.time()));
	eq("a file there when the timer comes keeps its entry, one under way too", tostring(slots[a] ~= nil and slots[b] ~= nil), "true");
	eq("... it counts", run("get", dan):match('"used":(%d+)'), "10");
	eq("... and can be deleted", delete(dan, "https://up.test/files/" .. a .. "/f"), "result");
	os.remove(files .. "/" .. b .. "~");
end
do   -- a restart in between: no timer, the next look does it
	local again = send(dan, 10);
	delete(dan, "https://up.test/files/" .. again .. "/f");
	timers = {}; shift = shift + 700;
	eq("nor after a restart", run("get", dan):match('"used":(%d+)') .. tostring(slots[again]) .. tostring(require "lfs".attributes(files .. "/" .. again .. "~", "mode")), "0nilnil");
end
eq("... once more", delete(dan, "https://up.test/files/" .. id .. "/f"), "cancel item-not-found");
eq("a slot with no file yet", delete(dan, "https://up.test/files/slot" .. n .. "/f"), "cancel item-not-found");
id = send("7@telegram." .. HOST, 5);
eq("a gateway's own", delete("7@telegram." .. HOST, "https://up.test/files/" .. id .. "/f"), "result");

---------------------------------------------------------------------------
-- Many slots
---------------------------------------------------------------------------
accounts.joe = true;
local joe = "joe@" .. HOST;
for _ = 1, 200 do assert(slot(joe, 1) == "slot") end
eq("no more than 200 open", (slot(joe, 1)), "wait resource-constraint: Too many files are announced and not sent yet, try again in some minutes");
local last = "slot" .. n;
shift = shift + 700;
eq("... until they are dead", (slot(joe, 1)), "slot");
eq("... whose entries are dropped", slots[last], nil);
local keep = send(joe, 1);
os.remove(files .. "/" .. keep); shift = shift + 90000;
run("get", joe);
eq("not those of another day: the disk may be away", slots[keep] ~= nil, true);

do   -- a file the server may not see is there
	local l = require "lfs";
	local hidden, attributes = send(joe, 1), l.attributes;
	shift = shift + 700;
	l.attributes = function (name, what) if name:find(hidden, 1, true) then return nil, "Permission denied", 13 end return attributes(name, what) end;
	run("get", joe);
	l.attributes = attributes;
	eq("what cannot be looked at is not dropped", slots[hidden] ~= nil, true);
end

---------------------------------------------------------------------------
-- No look at all files again and again
---------------------------------------------------------------------------
accounts.kim = true;
local kim = "kim@" .. HOST;
local seen, find = 0, archive.find;
function archive:find(user, q)   -- counts the entries looked at
	local iter, err = find(self, user, q);
	if not iter then return nil, err end
	return function () local id, request, when, with = iter(); if id then seen = seen + 1 end return id, request, when, with end;
end
local kims = {};
for i = 1, 100 do kims[i] = send(kim, 5) end
shift = shift + 700;
slot(kim, 1); seen = 0;
for _ = 1, 20 do assert(slot(kim, 600) == FULL) end
-- (all of them twice, at the first: then the one slot that is new)
eq("refused again and again: what is new alone is looked at", seen < 250, true);
seen = 0;
for i = 1, 50 do delete(kim, "https://up.test/files/" .. kims[i] .. "/f"); send(kim, 5) end
eq("deleted and sent again and again: nothing is", seen, 0);
eq("... and the sum is right", (slot(kim, 499)), "slot");
eq("... to the byte", (slot(kim, 1)), FULL);
local _, slow2 = nil, nil;
shift = shift + 700;
_, slow2 = slot(kim, 100);
put(slow2, 10, "~");
for _ = 1, 3 do
	shift = shift + 800; assert(require "lfs".touch(files .. "/" .. slow2 .. "~", os.time()));
	eq("a long upload counts at every look", (slot(kim, 401)), FULL);
end
os.remove(files .. "/" .. slow2 .. "~"); put(slow2, 100);
eq("... and once when it is there", (slot(kim, 401)), FULL);
eq("... and no more", (slot(kim, 400)), "slot");
accounts.lou = true;
local lou, rounds = "lou@" .. HOST, {};
for round = 1, 4 do   -- slow uploads to the limit, looked at under way, ended, deleted before the next look
	local under = {};
	while true do
		local given, id = slot(lou, 200);
		if given ~= "slot" then break end
		under[#under + 1] = id; put(id, 10, "~");
	end
	rounds[round] = #under;
	shift = shift + 720;
	for _, id in ipairs(under) do assert(require "lfs".touch(files .. "/" .. id .. "~", os.time())) end
	slot(lou, 200);
	for _, id in ipairs(under) do os.remove(files .. "/" .. id .. "~"); put(id, 200) end
	if round < 4 then for _, id in ipairs(under) do assert(delete(lou, "https://up.test/files/" .. id .. "/f") == "result") end end
end
eq("slow uploads deleted as they end make their own room and no more", table.concat(rounds, " "), "5 5 5 5");
eq("... the limit is not passed", run("get", lou):match('"used":(%d+)'), "1000");
archive.find = find;

---------------------------------------------------------------------------
-- The commands
---------------------------------------------------------------------------
shift = shift + 601;   -- no slot is open
local MESSAGES = [["messages":{"limit":134217728,"own":false,"used":0}}]];
eq("get", run("get", ann), [[{"account":"ann@home.test","uploads":{"limit":1000,"own":false,"used":400},]] .. MESSAGES);
eq("set", run("set", ann, "uploads", "2K"), [[{"account":"ann@home.test","uploads":{"limit":2048,"own":true,"used":400},]] .. MESSAGES);
eq("... holds at once", (slot(ann, 1648)), "slot");
eq("... to its end, in its words", (slot(ann, 1)), "wait resource-constraint: Your storage for files on this server is full (2 KiB)");
shift = shift + 601;
send(ann, 1500);
eq("lower than what is there", run("set", ann, "uploads", "500"):match('"limit":%d+,"own":%a+,"used":%d+'), '"limit":500,"own":true,"used":1900');
eq("... takes nothing more", (slot(ann, 1)), "wait resource-constraint: Your storage for files on this server is full (500 bytes)");
eq("unlimited", run("set", ann, "uploads", "unlimited"):match('"limit":(%a+)'), "null");
send(ann, 3000);
eq("... what came meanwhile counts", run("set", ann, "uploads", "5K") and (slot(ann, 221)), "wait resource-constraint: Your storage for files on this server is full (5 KiB)");
eq("... to the byte", (slot(ann, 220)), "slot");
run("set", ann, "uploads", "0");
eq("0", (slot(ann, 1)), "auth forbidden: This account cannot send files on this server");
eq("messages, another", run("set", ann, "messages", "64M"):match('"messages":(.*)}'), '{"limit":67108864,"own":true,"used":0}');
put(send("1@telegram." .. HOST, 7), 7); send("2@telegram." .. HOST, 8);
eq("list", run("list", HOST), [[{"accounts":[{"account":"ann@home.test","uploads":0,"messages":67108864}],"gateways":[{"address":"telegram.home.test","files":2,"bytes":15}]}]]);
eq("reset", run("reset", ann, "uploads"):match('"limit":%d+,"own":%a+'), '"limit":1000,"own":false');
eq("... of the one alone", own.ann.messages, 67108864);
run("reset", ann, "messages");
eq("... nothing left", own.ann, nil);
eq("no such account", run("get", "zed@" .. HOST), "error: There is no account zed@home.test");
eq("no such limit", run("set", ann, "files", "5G"), "error: `uploads` or `messages`, not `files`");
for _, bad in ipairs { "", "5g", "-1", "05", "1.5G", "lots", "99999999T" } do eq("not a limit: " .. bad, run("set", ann, "uploads", bad):match("^error"), "error") end
for _, bad in ipairs { "0", "128", "1000K" } do eq("not one of messages: " .. bad, run("set", ann, "messages", bad):match("^error"), "error") end
own_broken = true;
eq("the limits' store down: set says so", run("set", bob, "uploads", "5G"), "error: down");
eq("... the default holds", (slot(bob, 1001)), FULL);
own_broken = false;

---------------------------------------------------------------------------
-- Files by age
---------------------------------------------------------------------------
shift = shift + 100 * 86400;
send(bob, 30);
eq("files", run("files", bob), [[{"account":"bob@home.test","files":[{"older_than_days":0,"files":1,"bytes":30},{"older_than_days":30,"files":0,"bytes":0},{"older_than_days":90,"files":0,"bytes":0},{"older_than_days":365,"files":0,"bytes":0}]}]]);
eq("older, counted", run("files", ann, "90"), [[{"account":"ann@home.test","older_than_days":90,"files":3,"bytes":4900,"deleted":false}]]);
eq("... another word deletes nothing", run("files", ann, "90", "YES"):match('"deleted":(%a+)'), "false");
eq("... deleted with yes", run("files", ann, "90", "yes"), [[{"account":"ann@home.test","older_than_days":90,"files":3,"bytes":4900,"deleted":true}]]);
eq("... they are gone", run("files", ann, "90"):match('"files":(%d+)'), "0");
eq("... and there is room", (slot(ann, 1000)), "slot");
send("old@" .. HOST, 8);
eq("the files of an account that is gone", run("files", "old@" .. HOST):match('"files":(%d+),"bytes":8'), "1");
eq("not days", run("files", ann, "0", "yes"):match("^error"), "error");

os.execute("rm -r '" .. files .. "'");
print(("%d checks, %d failed"):format(ran, failed));
os.exit(failed == 0);
