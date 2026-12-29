-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_upload_quota, mod_upload_delete and mod_upload_content themselves, with
-- mod_account_quota on the accounts' domain, and an upload service, against Prosody's own util libraries, the server
-- around them a stub and the files real ones in a directory of the test's:
-- what counts, what is refused and in what words, own limits, the commands.
-- The quota of messages needs a database: tests/prosody.sh has it live.
--   lua5.4 test_uploads.lua MODULES (in the Prosody image; the image's build runs it)
local modules = arg[1] or "../..";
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

package.loaded["prosody.core.storagemanager"] = { olddm = { getpath = function (slot) return files .. "/" .. slot end, path_decode = function (s) return s end } };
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
local came = {};   -- http_file_share's own handler of a PUT: `answer`, once `content` is there
local function took(e, at)
	eq("the handler is given the address behind the service's", at, "asked/f"); eq("... and the event", e.mine, true);
	if came.content then local f = assert(io.open(files .. "/asked", "wb")); f:write(came.content); f:close(); end
	return came.answer;
end
package.loaded["prosody.net.http.server"] = {};   -- (it wants a running Prosody; mod_upload_content only names it)
local function due()   -- the timers whose time has come
	local all = timers; timers = {};
	for _, t in ipairs(all) do 
		local again;
		if t.at > os.time() then timers[#timers + 1] = t else again = t.f() end
		if again then timers[#timers + 1] = { at = os.time() + math.ceil(again), f = t.f } end
	 end
end
local alone;   -- without mod_account_quota
local function load_one(name, host, kind, options)
	local dir = modules .. "/mod_" .. name;
	-- a name that is nobody's: Prosody warns of it, with a traceback, each time
	local env = setmetatable({}, { __index = function (_, name) return _G[name] or error("read a non-existent global '" .. name .. "'", 2) end });
	local module = { host = host };
	function module:get_host_type() return kind end
	function module:get_option(name, default) if options[name] == nil then return default end return options[name] end
	module.get_option_string, module.get_option_integer, module.get_option_boolean = module.get_option, module.get_option, module.get_option;
	function module:open_store(name) return name == "uploads" and archive or name == "account_quota" and keyval or {} end
	function module:hook(name, f) handlers[name] = f end
	function module:hook_global(name, f)
		local before = handlers["global/" .. name];
		handlers["global/" .. name] = function (event) if before then before(event) end f(event) end;
	end
	function module:shared() return options.sql or {} end
	function module:hourly() end
	function module:add_timer(delay, f) timers[#timers + 1] = { at = os.time() + delay, f = f } end
	function module:add_feature(name) handlers.feature = name end
	function module:log() end
	function module:fire_event(event, data) if handlers[event] then handlers[event](data) end end
	function module:may(action, who) return action == "http_file_share:upload" and not who:find "^guest" end
	function module:depends(name) return name == "http" and { apps = { file_share = { ["GET up.test/files/*"] = true, ["GET up.test/files/"] = true, ["PUT up.test/files/*"] = true } } } or { handle_upload = took } end
	function module:hook_object_event(_, name, f, at) handlers[name], handlers["at " .. name] = f, at end
	function module:add_item(_, item) commands[item.name] = item.handler end
	function module:require(name) return assert(loadfile(dir .. "/" .. name .. ".lib.lua", "t", env))() end
	env.module = module;
	prosody.hosts[host] = prosody.hosts[host] or { type = kind, modules = {} };
	prosody.hosts[host].modules[name] = env;
	assert(loadfile(dir .. "/mod_" .. name .. ".lua", "t", env))();
end
local function load_module(host, kind, options)
	prosody.hosts[host] = nil;
	load_one("upload_quota", host, kind, options);
	if kind == "local" then
		if not alone then load_one("account_quota", host, kind, options) end
		return;
	end
	load_one("upload_content", host, kind, options);
	if options.upload_delete then load_one("upload_delete", host, kind, options) end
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
local MESSAGES = [["messages":{"limit":134217728,"own":false,"used":0}]];
-- (uploads: what files was called before, until 2027.02)
local function answer(files) return [[{"account":"ann@home.test","files":]] .. files .. "," .. MESSAGES .. [[,"uploads":]] .. files .. "}" end
eq("get", run("get", ann), answer [[{"limit":1000,"own":false,"used":400}]]);
eq("set", run("set", ann, "files", "2K"), answer [[{"limit":2048,"own":true,"used":400}]]);
eq("... by its old name", run("set", ann, "uploads", "2K"), answer [[{"limit":2048,"own":true,"used":400}]]);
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
eq("messages, another", run("set", ann, "messages", "64M"):match('"messages":(%b{})'), '{"limit":67108864,"own":true,"used":0}');
put(send("1@telegram." .. HOST, 7), 7); send("2@telegram." .. HOST, 8);
eq("list", run("list", HOST), [[{"accounts":[{"account":"ann@home.test","files":0,"messages":67108864,"uploads":0}],"gateways":[{"address":"telegram.home.test","files":2,"bytes":15}]}]]);
eq("reset", run("reset", ann, "files"):match('"limit":%d+,"own":%a+'), '"limit":1000,"own":false');
eq("... of the one alone", own.ann.messages, 67108864);
run("reset", ann, "messages");
eq("... nothing left", own.ann, nil);
run("set", ann, "files", "5G"); run("set", ann, "messages", "64M");
eq("reset of both", run("reset", ann, "all"), answer [[{"limit":1000,"own":false,"used":4900}]]);
eq("... nothing left of them", own.ann, nil);
eq("no such account", run("get", "zed@" .. HOST), "error: There is no account zed@home.test");
eq("no such limit", run("set", ann, "total", "5G"), "error: `files` or `messages`, not `total`");
eq("all is a word of reset alone", run("set", ann, "all", "5G"), "error: `files` or `messages`, not `all`");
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

---------------------------------------------------------------------------
-- A reset that would delete messages (a database that says 5000 bytes of them)
---------------------------------------------------------------------------
local engine = { params = { driver = "PostgreSQL" } };
function engine:transaction(f) f(); return true end
function engine:select(sql)
	local row = sql:find "prosodyarchive" and { 0, 0, 0, 5000 } or { 1 };
	return function () local r = row; row = nil; return r end;
end
load_module("big.test", "local", { account_quota = 1000, sql = { engine } });
own.ann = { uploads = 7, messages = 9000 };
eq("reset of both, refused", run("reset", "ann@big.test", "all"):match("DELETES the oldest messages"), "DELETES the oldest messages");
eq("... changes neither", own.ann and own.ann.uploads .. " " .. own.ann.messages, "7 9000");
eq("... with yes both go", run("reset", "ann@big.test", "all", "yes"):match("^{") and own.ann, nil);

---------------------------------------------------------------------------
-- A file whose content is in a store is given out by nobody (UPLOAD_STORE)
---------------------------------------------------------------------------
local MARK, P = "\0hollow, in S3\0\1", ("p"):rep(4096);
local function ask(content, method, tail)
	if content then local f = assert(io.open(files .. "/asked", "wb")); f:write(content); f:close(); end
	local e = { request = { method = method or "GET", path = "/files/asked/" .. (tail or "f") }, response = { headers = {} } };
	return handlers["GET up.test/files/*"](e);
end
for name, content in pairs { empty = "", small = "x", ["a page"] = P, ["cut mark"] = P .. MARK:sub(1, 15), ["other bytes"] = P .. "\0hollow, in S3\0\2x",
	["mark elsewhere"] = MARK .. P .. P .. MARK } do eq("whole goes on: " .. name, ask(content), nil) end
eq("hollow", ask(P .. MARK .. ("\0"):rep(80000)), 503);
eq("... its mark alone", ask(P .. MARK), 503);
eq("... another way of the address", ask(nil, "GET", "x/whole/f"), 503);
eq("... HEAD goes on", ask(nil, "HEAD"), nil);
os.remove(files .. "/asked");
local function put(answer, content)
	came.answer, came.content = answer, content;
	local a = handlers["PUT up.test/files/*"]({ mine = true, request = { method = "PUT", path = "/files/asked/f" }, response = { headers = {} } });
	local f = io.open(files .. "/asked", "rb"); if f then f:close(); end
	return tostring(a) .. (f and " there" or " gone");
end
for _, m in ipairs { "GET", "PUT" } do
	local at = handlers["at " .. m .. " up.test/files/*"];
	eq(m .. ": behind the CORS headers, before http_file_share", at < 1 and at > 0, true);
end
eq("one with the mark is not taken in", put(201, P .. MARK .. ("\0"):rep(80000)), "403 gone");
eq("... any other is", put(201, P .. P), "201 there"); os.remove(files .. "/asked");
eq("... what http_file_share says goes on", put(413), "413 gone");
eq("... that it waits for more too", put(true), "true gone");
do   -- more is read at once for the body of a good slot alone, and no more behind it
	local conn = { read_size = 4096 };
	function conn:set_mode(n) self.read_size = n end
	local request = { method = "PUT", path = "/files/asked/f", conn = conn };
	local function step(answer) came.answer, came.content = answer, nil;
		handlers["PUT up.test/files/*"]({ mine = true, request = request, response = { headers = {} } }); return conn.read_size end
	eq("a slot that is refused reads on as before", step(403), 4096);
	eq("the body of a good one is read in larger pieces", step(true), 65536);
	eq("... and the connection is as before when it is there", step(201), 4096);
	step(true); eq("... or has failed", step(500), 4096);
end
eq("no such file is not ours to answer", ask(nil), nil);
os.execute("mkdir '" .. files .. "/asked'");
eq("what cannot be read is not given out", ask(nil), 503);
os.execute("rmdir '" .. files .. "/asked'");
load_module(UPLOAD, "component", { http_file_share_size_limit = 5000, upload_quota_pause = 0, upload_downloads = false });
eq("with a store none is, whole ones neither", ask("x"), 503);
eq("... HEAD goes on", ask(nil, "HEAD"), nil);

---------------------------------------------------------------------------
-- A deleted account's files stay: the operator's to delete by its name, nobody's once that is freed
---------------------------------------------------------------------------
os.remove(files .. "/asked");
function archive:set(_, id, _, _, with) if broken then return nil, "down" end slots[id].with = with; return true end
do
	local env = prosody.hosts[UPLOAD].modules.upload_quota;
	local function store(id, who, size, age)
		order[#order + 1] = id;
		slots[id] = { with = who, when = os.time() - age, request = st.stanza("request", { size = tostring(size) }) };
	end
	local function lies(id, size) local f = assert(io.open(files .. "/" .. id, "w")); f:write(("x"):rep(size)); f:close() end
	local function is(id) return tostring(require "lfs".attributes(files .. "/" .. id, "mode")) end
	local function has(who) return ("%d bytes in %d"):format(env.used(who)) end
	store("eve-1", "eve@home.test", 10, 9000); lies("eve-1", 10);
	store("eve-2", "eve@home.test", 10, 5); lies("eve-2", 10);
	store("eve-3", "eve@home.test", 10, 5);   -- still to come
	store("eva-1", "eva@home.test", 10, 9000); lies("eva-1", 10);
	local gone = handlers["global/user-deleted"];
	gone { username = "eve", host = "other.test" };
	eq("deleted at another domain: her files are hers", has "eve@home.test", "20 bytes in 2");
	gone { username = "eve", host = HOST };
	eq("a deleted account's files stay", is "eve-1" .. " " .. is "eve-2", "file file");
	eq("whoever gets the name has none of them", has "eve@home.test", "0 bytes in 0");
	lies("eve-3", 10);
	eq("with no tombstone of it: at once", tostring(prosody.hosts[HOST].modules.tombstones), "nil");
	eq("nor what came after", has "eve@home.test" .. "; " .. slots["eve-3"].with, "0 bytes in 0; null");
	eq("another's are another's", has "eva@home.test", "10 bytes in 1");
	local listed = {};
	for _, sum in ipairs(env.others()) do if sum[1] == "null" then listed = sum end end
	eq("they are listed under null", ("%s: %s files, %s bytes"):format(listed[1], listed[2], listed[3]), "null: 3 files, 30 bytes");
	-- the name is shut: they are listed and deleted by it
	load_module(HOST, "local", { upload_quota = 1000 });   -- (the commands are the last one's)
	prosody.hosts[HOST].modules.tombstones = { has_tombstone = function (user) return user ~= "eve" and 1 end };
	accounts.una = true;
	store("una-1", "una@home.test", 10, 40 * 86400); lies("una-1", 10);
	store("una-2", "una@home.test", 20, 9000); lies("una-2", 20);
	store("una-3", "una@home.test", 30, 5); lies("una-3", 30);
	eq("a living account's are not all to be had by 0 days", run("files", "una@home.test", "0", "yes"), "error: a number of days, 1 or more, not `0`");
	accounts.una = nil; gone { username = "una", host = HOST };
	eq("a shut name has its files", has "una@home.test" .. "; " .. slots["una-1"].with, "60 bytes in 3; una@home.test");
	eq("... by age", run("files", "una@home.test"):match [["files":%[(.-}),]], [[{"older_than_days":0,"files":3,"bytes":60}]]);
	eq("... older ones deleted", run("files", "una@home.test", "30", "yes"), [[{"account":"una@home.test","older_than_days":30,"files":1,"bytes":10,"deleted":true}]]);
	eq("... all counted", run("files", "una@home.test", "0"), [[{"account":"una@home.test","older_than_days":0,"files":2,"bytes":50,"deleted":false}]]);
	eq("... and deleted, today's too", run("files", "una@home.test", "0", "yes") .. " " .. is "una-2" .. " " .. is "una-3" .. " " .. has "una@home.test",
		[[{"account":"una@home.test","older_than_days":0,"files":2,"bytes":50,"deleted":true} nil nil 0 bytes in 0]]);
	store("ola", "ola@home.test", 10, 9000); lies("ola", 10);
	local event = { username = "ola", host = HOST, done = {} };
	handlers["global/deleted-name-free"](event);
	eq("deleted before there was this: at the freeing, and it is said", is "ola" .. " " .. has "ola@home.test" .. " " .. tostring(event.done[1]), "file 0 bytes in 0 the 1 files it sent stay, and count for nobody");
	eq("not by its name any more", run("files", "ola@home.test", "0", "yes"):match '"files":(%d+)' .. " " .. is "ola", "0 file");
	store("old-1", "null", 40, 40 * 86400); lies("old-1", 40);
	eq("nobody's by age", run("nobodys_files", HOST):match [["files":%[(.-}),]], [[{"older_than_days":0,"files":5,"bytes":80}]]);
	eq("... no 0 days for them", run("nobodys_files", HOST, "0", "yes"), "error: a number of days, 1 or more, not `0`");
	eq("... old ones deleted", run("nobodys_files", HOST, "30", "yes") .. " " .. is "old-1" .. " " .. is "ola", [[{"account":null,"older_than_days":30,"files":1,"bytes":40,"deleted":true} nil file]]);
	event = { username = "nobody", host = HOST, done = {} };
	handlers["global/deleted-name-free"](event);
	eq("nothing to say of one without files", #event.done, 0);
	broken = true; event = { username = "ola", host = HOST, done = {} };
	handlers["global/deleted-name-free"](event); broken = false;
	eq("the store away: said", event.failed, "down");
end

---------------------------------------------------------------------------
-- By itself, without mod_account_quota; the limit set on the service
---------------------------------------------------------------------------
do
	local before = commands;
	alone, commands = true, {};
	load_module("upload.one.test", "component", { http_file_share_size_limit = 5000, upload_quota_pause = 0, upload_quota = 300 });
	prosody.start_time = 1;
	package.loaded["prosody.core.modulemanager"] = { load = function (host, name) return load_one(name, host, "local", {}) end };
	prosody.hosts["one.test"] = { type = "local", modules = {} };
	load_module("upload.one.test", "component", { http_file_share_size_limit = 5000, upload_quota_pause = 0, upload_quota = 300 });
	eq("the service has the domain's part loaded", type(prosody.hosts["one.test"].modules.upload_quota), "table");
	accounts.tom = true;
	eq("no commands of the messages' module", commands.get, nil);
	eq("the service's limit", run("files_limit", "tom@one.test"), [[{"account":"tom@one.test","files":{"limit":300,"own":false,"used":0}}]]);
	own.tom = { messages = 5000000 };
	eq("one of its own", run("files_limit", "tom@one.test", "2K"), [[{"account":"tom@one.test","files":{"limit":2048,"own":true,"used":0}}]]);
	eq("... the messages' stays", own.tom.messages .. " " .. own.tom.uploads, "5000000 2048");
	eq("... and the default again", run("files_limit", "tom@one.test", "default"):match('"limit":%d+,"own":%a+'), '"limit":300,"own":false');
	eq("... which leaves the messages'", own.tom.messages .. " " .. tostring(own.tom.uploads), "5000000 nil");
	eq("no limit", run("files_limit", "tom@one.test", "much"):match("^error"), "error");
	eq("no such account", run("files_limit", "zed@one.test"), "error: There is no account zed@one.test");
	alone, commands, prosody.start_time, own.tom = nil, before, nil, nil;
	-- the domain's comes before the service's
	load_module("one.test", "local", { upload_quota = 700 });
	eq("set on both: the domain's", prosody.hosts["one.test"].modules.upload_quota.limit("tom"), 700);
	prosody.hosts["one.test"], prosody.hosts["upload.one.test"] = nil, nil;
end

---------------------------------------------------------------------------
-- An upload service that still names account_quota (until 202612.8)
---------------------------------------------------------------------------
do
	local got = {};
	for _, delete in ipairs { true, false } do
		local env = { require = require, _VERSION = _VERSION };
		env.module = { get_host_type = function () return "component" end, log = function (_, level) got[#got + 1] = level end,
			depends = function (_, name) got[#got + 1] = name end, get_option_boolean = function () return delete end };
		assert(loadfile(modules .. "/mod_account_quota/mod_account_quota.lua", "t", env))();
	end
	eq("the three modules of today, and it is said", table.concat(got, " "), "warn upload_quota upload_content upload_delete warn upload_quota upload_content");
end

---------------------------------------------------------------------------
-- The board: one limit with another program
---------------------------------------------------------------------------
eq("no other program: no board", prosody.hosts[UPLOAD].modules.upload_quota.board, false);
local lfs = require "lfs";
local dir = files .. "/board";
for _, d in ipairs { "", "/used", "/limit", "/used/chat", "/used/cloud", "/used/Odd.1" } do assert(lfs.mkdir(dir .. d)) end
timers = {}; own = {}; shift = shift + 700;
local HERE, UP = "b.test", "upload.b.test";
load_module(UP, "component", { http_file_share_size_limit = 5000, upload_quota_pause = 0, upload_delete = true, quota_board = dir, quota_board_most = 12 });
prosody.hosts[UP].modules.http_file_share = { get_url = function (id, name) return "https://up.test/files/" .. id .. "/" .. name end };
load_module(HERE, "local", { upload_quota = 1000 });
local b = prosody.hosts[UP].modules.upload_quota.board;
local function says(file) return (lfs.symlinkattributes(dir .. "/" .. file, "target")) end
local function write(file, text) os.remove(file); assert(lfs.link(text, file, true)) end
local function cloud(who, text) write(dir .. "/used/cloud/" .. b.name_of(who), text) end
local function chat(who) return says("used/chat/" .. b.name_of(who)) end
local function own_limit(who) return says("limit/" .. b.name_of(who)) end
local kay, lee, max, ned = "kay@" .. HERE, "lee@" .. HERE, "max@" .. HERE, "ned@" .. HERE;
local K = b.name_of(kay);
eq("a name", b.name_of("ann@example.com"), "616e6e406578616d706c652e636f6d");
for _, a in ipairs { "ann@example.com", "a.b_c-d@example.com", "йод@example.com" } do eq("... and back: " .. a, b.address_of(b.name_of(a)), a) end
for _, bad in ipairs { "Ann@example.com", "ann@Example.com", "@example.com", "ann", "example.com", "ann@b@example.com", "ann@example.com/r",
	"a/../b@example.com", "ann@example.com\n", "\255@example.com", "" } do
	eq("no address here: " .. bad:gsub("\n", "~"), b.address_of(b.name_of(bad)), nil);
end
for _, bad in ipairs { "round", "." .. K, K .. "6", K .. "\n", K:upper(), "../" .. K } do eq("no name: " .. bad:gsub("\n", "~"), b.address_of(bad), nil) end
local one = dir .. "/one";
eq("no file", b.number(one), nil);
for text, want in pairs { ["0"] = 0, ["700"] = 700, ["700\n"] = false, ["/etc/passwd"] = false, ["9007199254740992"] = 9007199254740992, ["9007199254740993"] = false, ["none"] = false,
	["-1"] = false, ["1 "] = false, ["1\n\n"] = false, ["1e3"] = false, ["0x1"] = false, ["12345678901234567"] = false, [("1"):rep(1000)] = false } do
	write(one, text);
	eq("a number: " .. text:sub(1, 20):gsub("\n", "~"), b.number(one), want);
end
os.remove(one); do local f = io.open(one, "w"); f:write "5"; f:close() end
eq("a file is not opened", b.number(one), false);
eq("a name too long for a file is on no board", b.others(("a"):rep(200) .. "@" .. HERE), nil);
eq("nor a directory read", b.number(dir), false);
eq("nor a pipe", os.execute("mkfifo '" .. one .. "p'") and b.number(one .. "p"), false);

accounts.kay, accounts.lee = true, true;
send(kay, 100);
eq("whom no other program has is not on it", chat(kay), nil);
cloud(kay, "a lot");
send(kay, 100);
eq("what is not known counts nothing, and ours is told", chat(kay), "200");
cloud(kay, "300");
send(kay, 500);
eq("full with the other's", (slot(kay, 1)), "wait resource-constraint: Your storage for files on this server is full (1000 bytes: chats 700 bytes, Nextcloud 300 bytes)");
eq("... a slot refused is not told", chat(kay), "700");
lfs.mkdir(dir .. "/used/voicemail"); cloud(kay, "200"); write(dir .. "/used/voicemail/" .. K, "100");
eq("a program nobody here has heard of joins by its directory", (slot(kay, 1)):match("%(.*"), "(1000 bytes: chats 700 bytes, Nextcloud 200 bytes, voicemail 100 bytes)");
os.remove(dir .. "/used/voicemail/" .. K); lfs.rmdir(dir .. "/used/voicemail");
cloud(kay, "0");
eq("the other has less: room at once", (slot(kay, 1)), "slot");
do   -- the other takes the room between the two looks
	local others, first = b.others, true;
	b.others = function (who)
		if first then first = false; return others(who) end
		return { { "cloud", 299 } }, 299;
	end
	eq("taken meanwhile", (slot(kay, 1)), "wait resource-constraint: Your storage for files on this server is full (1000 bytes: chats 701 bytes, Nextcloud 299 bytes)");
	b.others = others;
end
eq("... and taken back", chat(kay), "701");
shift = shift + 700; cloud(kay, "70");
eq("get has the parts", run("set", kay, "files", "5000"), [[{"account":"kay@b.test","files":{"limit":5000,"own":true,"used":770,"chats":700,"cloud":70},]]
	.. [["messages":{"limit":134217728,"own":false,"used":0},"uploads":{"limit":5000,"own":true,"used":700}}]]);
eq("... the others are told the limit", own_limit(kay) .. " " .. chat(kay), "5000 700");
run("set", kay, "files", "unlimited");
eq("... or none", own_limit(kay), "none");
send(kay, 100);
run("reset", kay, "files");
eq("... or the default again; what came without a limit counts", tostring(own_limit(kay)) .. " " .. chat(kay), "nil 800");
delete(kay, "https://up.test/files/slot" .. n .. "/f");
eq("deleted here, room there", chat(kay), "700");
os.remove(dir .. "/used/chat/" .. K); lfs.mkdir(dir .. "/used/chat/" .. K);
eq("a number that cannot be written holds nobody up", (slot(kay, 1)), "slot");
lfs.rmdir(dir .. "/used/chat/" .. K);

-- the rounds: their timer is the first
local function rounds() for _ = 1, 9 do due(); shift = shift + 1 end end
cloud(lee, "5"); cloud(max, "6"); own.lee = { uploads = 800 };
rounds();
eq("a round tells of all", chat(lee) .. " " .. own_limit(lee), "0 800");
eq("no such account: nothing may be stored for it", chat(max) .. " " .. own_limit(max), "0 0");
eq("a round leaves its mark", lfs.attributes(dir .. "/used/chat/round", "mode"), "file");
write(dir .. "/used/chat/" .. b.name_of(lee), "wrong"); os.remove(dir .. "/used/cloud/" .. b.name_of(max));
accounts.ned = true; cloud(ned, "1");
shift = shift + 61; rounds();
eq("within the hour: who is new", chat(ned), "0");
eq("... who is gone", tostring(chat(max)) .. tostring(own_limit(max)), "nilnil");
eq("... and no more", chat(lee), "wrong");
run("set", lee, "files", "unlimited"); send(lee, 25); own.lee = nil;
shift = shift + 3600; rounds();
eq("after it all is right again, and what came without a limit counted", chat(lee), "25");
slot(kay, 5);
eq("a slot is told", chat(kay), "705");
shift = shift + 700; rounds();
eq("... and within a minute that it ran out", chat(kay), "700");
for id, s in pairs(slots) do if s.with == lee then os.remove(files .. "/" .. id) end end
shift = shift + 3600; rounds();
eq("a file taken away by hand: within the hour", chat(lee), "0");
-- the others' names cannot be read, or are far too many: nobody goes, nobody comes, and whom we have is told of
accounts.pia = true;
local pia, away = "pia@" .. HERE, dir .. "/away";
for name, how in pairs { ["too many names"] = { function () cloud(pia, "1"); for i = 1, 13 do write(dir .. "/used/cloud/" .. i, "1") end end,
		function () os.remove(dir .. "/used/cloud/" .. b.name_of(pia)); for i = 1, 13 do os.remove(dir .. "/used/cloud/" .. i) end end },
	["an error"] = { function () os.rename(dir .. "/used/cloud", away) end, function () os.rename(away, dir .. "/used/cloud") end } } do
	how[1](); shift = shift + 61; rounds();
	eq(name .. ": nobody goes, nobody comes", tostring(chat(ned)) .. " " .. tostring(chat(kay)) .. " " .. tostring(chat(pia)), "0 700 nil");
	how[2](); write(dir .. "/used/chat/" .. K, "wrong"); shift = shift + 3600; rounds();
	eq("... and it is well again", chat(kay) .. " " .. chat(ned), "700 0");
end
own_broken = true; cloud(max, "6"); shift = shift + 61; rounds(); own_broken = false;
eq("the storage away: nobody is taken for gone", own_limit(max), nil);
do local f = io.open(dir .. "/used/cloud/round", "w"); f:close() end
lfs.touch(dir .. "/used/cloud/round", os.time());
eq("not silent yet", b.round(os.time()).cloud, false);
eq("silent for a day", b.round(os.time() + 90000).cloud, true);
lfs.touch(dir .. "/used/cloud/round", os.time() + 90000);
eq("... and no longer", b.round(os.time() + 90000).cloud, false);
handlers["global/user-deleted"] { username = "lee", host = HERE };
eq("an account deleted", chat(lee) .. " " .. own_limit(lee), "0 0");
accounts.lee = nil; shift = shift + 61; rounds();
eq("... and stays so", own_limit(lee), "0");
accounts.lee = true; shift = shift + 61; rounds();
eq("... until the name is an account's again, whoever made it", chat(lee) .. " " .. tostring(own_limit(lee)), "0 nil");
do   -- a name with files on both sides goes to somebody else
	local oda = "oda@" .. HERE;
	accounts.oda = true; send(oda, 300); cloud(oda, "70");
	run("set", oda, "files", "5000"); shift = shift + 61; rounds();
	eq("oda's files", chat(oda) .. " " .. own_limit(oda), "300 5000");
	accounts.oda, own.oda = nil, nil;
	handlers["global/user-deleted"] { username = "oda", host = HERE };
	eq("she is deleted: nothing more for the name", chat(oda) .. " " .. own_limit(oda), "0 0");
	prosody.hosts[HERE].modules.tombstones = { has_tombstone = function () return 1 end };
	send(oda, 5);   -- (one more, still under way as she went)
	run("files", oda, "0", "yes"); shift = shift + 3700; rounds();
	eq("... nor after files of hers are deleted by the operator, nor an hour later", chat(oda) .. " " .. own_limit(oda), "0 0");
	handlers["global/deleted-name-free"] { username = "oda", host = HERE, done = {} };
	shift = shift + 61; rounds();
	eq("the name is free and nobody's: still so", chat(oda) .. " " .. own_limit(oda), "0 0");
	accounts.oda = true; shift = shift + 61; rounds();
	eq("somebody else has it: none of her files, and the limit of all", chat(oda) .. " " .. tostring(own_limit(oda)), "0 nil");
	eq("... and room for all of it but what Nextcloud has", (slot(oda, 931)) .. " / " .. (slot(oda, 930)), "wait resource-constraint: Your storage for files on this server is full (1000 bytes: chats 0 bytes, Nextcloud 70 bytes) / slot");
end
eq("a size that is none is left to http_file_share", (slot(kay, 10.5)), "slot");

os.execute("rm -r '" .. files .. "'");
print(("%d checks, %d failed"):format(ran, failed));
os.exit(failed == 0);
