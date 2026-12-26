-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_password_fence.lua on the image's own mod_sasl2, mod_sasl2_bind2,
-- mod_sasl2_fast, mod_saslauth and util.sasl; accounts and binding are
-- stand-ins. Each case runs without the module too, where the old password
-- gets in: so a case that shows nothing is seen. Run at the image's build:
--   lua5.4 test_module.lua DIR
local FENCE = (arg[1] or "..") .. "/mod_password_fence.lua";
local OURS, PROSODY = "/usr/local/lib/prosody/modules/", "/usr/lib/prosody/modules/";
local HOST, S2, S1, FAST = "home.test", "urn:xmpp:sasl:2", "urn:ietf:params:xml:ns:xmpp-sasl", "urn:xmpp:fast:0";

-- what the modules require by the older names, too
for _, name in ipairs { "stanza", "error", "encodings", "jid", "set", "id", "hashes", "datetime", "time", "sasl" } do
	package.preload["util." .. name] = function () return require("prosody.util." .. name) end;
end
local function both(name, lib) package.loaded[name], package.loaded["prosody." .. name] = lib, lib end
for _, name in ipairs { "portmanager", "certmanager" } do both("core." .. name, {}) end
local clock = 1000;
package.loaded["prosody.util.time"] = setmetatable({ monotonic = function () return clock end,
	now = function () return 1700000000 + clock end }, { __index = require "prosody.util.time" });

local base64 = require "prosody.util.encodings".base64;
local hashes = require "prosody.util.hashes";
local new_events = require "prosody.util.events".new;
local new_set = require "prosody.util.set".new;
local sasl = require "prosody.util.sasl";
local scram = require "prosody.util.sasl.scram";
local st = require "prosody.util.stanza";

local failed, ran = 0, 0;
local function eq(name, got, want)
	ran = ran + 1;
	if got ~= want then failed = failed + 1; print("FAIL " .. name .. "\n  got  " .. tostring(got) .. "\n  want " .. tostring(want)); else print("ok   " .. name); end
end

-- A server with the modules, with the fence or without; what one does at it
local function server(fenced)
	local events, account, password, tokens = new_events(), nil, "p0", {};
	local function set_password(new)
		clock = clock + 2;
		local salt = "salt" .. clock;
		local _, stored_key, server_key = scram.getAuthenticationDatabaseSHA1(new, salt, 4096);
		account = { stored = stored_key, server = server_key, salt = salt, updated = math.floor(1700000000 + clock) };
		events.fire_event("user-password-changed", { username = "ann", host = HOST });
		clock = clock + 2;
	end
	both("core.usermanager", {
		get_sasl_handler = function ()
			return sasl.new(HOST, { scram_sha_1 = function () return account.stored, account.server, 4096, account.salt, true end });
		end;
		get_account_info = function () return { password_updated = account.updated, enabled = true } end;
	});
	local function bind_resource(session, resource)
		local event = { session = session, resource = resource };
		if events.fire_event("pre-resource-bind", event) == false then return nil, event.error.type, event.error.condition, event.error.text end
		session.resource = resource or "r";
		session.full_jid = session.username .. "@" .. HOST .. "/" .. session.resource;
		return true;
	end
	both("core.sessionmanager", { bind_resource = bind_resource, make_authenticated = function (session, username) session.username = username; return true end });

	local function load(path)
		local module = setmetatable({ host = HOST, _log = function () end }, { __index = function () return function () end end });
		for _, kind in ipairs { "boolean", "number", "integer", "string", "array" } do
			module["get_option_" .. kind] = function (_, _, default) return default end;
		end
		function module:get_option(_, default) return default end
		function module:get_option_set(_, default) return new_set(default) end
		function module:get_host_type() return "local" end
		function module:hook(name, f, priority) events.add_handler(name, f, priority) end
		module.hook_global = module.hook;
		function module:hook_tag(xmlns, name, f, priority)   -- as core.moduleapi has it
			return self:hook("stanza/" .. xmlns .. ":" .. name, function (data) return f(data.origin, data.stanza, data) end, priority);
		end
		function module:fire_event(name, event) return events.fire_event(name, event) end
		function module:open_store()
			return { remove = tokens;
				get = function (_, _, key) return tokens[key] end;
				set = function (_, _, key, value) tokens[key] = value; return true end;
				set_keys = function (_, _, keys)
					for key, value in pairs(keys) do tokens[key] = value ~= tokens and value or nil end
					return true;
				end };
		end
		assert(loadfile(path, "t", setmetatable({ module = module, prosody = { events = events } }, { __index = _G })))();
	end
	load(OURS .. "mod_sasl2/mod_sasl2.lua");
	load(OURS .. "mod_sasl2_bind2/mod_sasl2_bind2.lua");
	load(OURS .. "mod_sasl2_fast/mod_sasl2_fast.lua");
	load(PROSODY .. "mod_saslauth.lua");
	if fenced then load(FENCE) end
	set_password(password);

	local self = {};
	function self.change() local old = password; password = password .. "+"; set_password(password); return old end
	function self.password() return password end
	function self.stream()
		local s = { type = "c2s_unauthed", base_type = "c2s", secure = true, host = HOST, sent = {},
			log = function () end, reset_stream = function () end, close = function () end };
		s.send = function (stanza) s.sent[#s.sent + 1] = stanza end;
		events.fire_event("stream-features", { origin = s, features = st.stanza "features", stream = { from = "ann@" .. HOST } });
		return s;
	end
	-- a stanza of the client's; the name of the answer. An error in a hook ends nothing (mod_c2s logs it)
	function self.send(s, stanza)
		s.sent, clock = {}, clock + 0.01;
		local ok = pcall(events.fire_event, "stanza/" .. stanza.attr.xmlns .. ":" .. stanza.name, { origin = s, stanza = stanza });
		return ok and s.sent[1] and s.sent[1].name or ok and "nothing" or "an error";
	end
	function self.first(s, sasl2)   -- SCRAM's first step
		s.bare = "n=ann,r=abc" .. clock;
		local text, stanza = base64.encode("n,," .. s.bare), nil;
		if sasl2 then
			stanza = st.stanza("authenticate", { xmlns = S2, mechanism = "SCRAM-SHA-1" }):text_tag("initial-response", text)
				:tag("user-agent", { id = "device" }):up():tag("bind", { xmlns = "urn:xmpp:bind:0" }):up()
				:tag("request-token", { xmlns = FAST, mechanism = "HT-SHA-256-NONE" }):up();
		else
			stanza = st.stanza("auth", { xmlns = S1, mechanism = "SCRAM-SHA-1" }):text(text);
		end
		local got = self.send(s, stanza);
		s.challenge = got == "challenge" and base64.decode(s.sent[1]:get_text());
		return got;
	end
	function self.last(s, sasl2, with)   -- and its last, WITH a password
		local nonce, salt = s.challenge:match "r=([^,]+),s=([^,]+)";
		local final = "c=" .. base64.encode "n,," .. ",r=" .. nonce;
		local key = hashes.hmac_sha1(hashes.pbkdf2_hmac_sha1(with, base64.decode(salt), 4096), "Client Key");
		local signature = hashes.hmac_sha1(hashes.sha1(key), s.bare .. "," .. s.challenge .. "," .. final);
		local proof = key:gsub("()(.)", function (i, c) return string.char(c:byte() ~ signature:byte(i)) end);
		local got = self.send(s, st.stanza("response", { xmlns = sasl2 and S2 or S1 }):text(base64.encode(final .. ",p=" .. base64.encode(proof))));
		s.token = got == "success" and s.sent[1]:get_child_text("token") or got == "success" and s.sent[1]:get_child("token", FAST);
		return got .. (s.full_jid and ", bound" or "") .. (s.token and ", a token" or "");
	end
	function self.bind(s) local ok, _, condition = bind_resource(s, "x"); return ok and "bound" or condition end
	return self;
end

local IN, OUT = "success, bound, a token", "failure";
for _, fenced in ipairs { false, true } do
	local v = server(fenced);
	local with = fenced and "fence: " or "without: ";
	local function late(name, got, want, open) eq(with .. name, got, fenced and want or open) end   -- the old password's
	local s = v.stream();
	v.first(s, true);
	eq(with .. "nothing was changed, SASL2", v.last(s, true, v.password()), IN);
	s = v.stream(); v.first(s, true);
	late("changed between the steps", v.last(s, true, v.change()), OUT, IN);
	if fenced then
		v.first(s, true);
		eq(with .. "the new password on the same stream", v.last(s, true, v.password()), IN);
	end
	for name, stanza in pairs {
		["no mechanism"] = st.stanza("authenticate", { xmlns = S2 });
		["a token refused"] = st.stanza("authenticate", { xmlns = S2, mechanism = "HT-SHA-256-NONE" }):tag("fast", { xmlns = FAST }):up();
	} do
		s = v.stream(); v.first(s, true);
		local old = v.change();
		v.send(s, stanza);
		-- (whether the resource it asked for is forgotten goes by which of two modules hears of the stanza first)
		late("and an <authenticate/> in between, " .. name, (v.last(s, true, old):gsub(", bound", "")), OUT, "success, a token");
	end
	s = v.stream(); v.first(s);
	v.last(s, false, v.change());
	late("SASL, changed between the steps, binds", v.bind(s), "not-authorized", "bound");
	s = v.stream(); v.first(s);
	eq(with .. "SASL before the change", v.last(s, false, v.password()), "success");
	v.change();
	late("binds after it", v.bind(s), "not-authorized", "bound");
	s = v.stream(); v.first(s); v.change(); v.first(s);
	eq(with .. "SASL begun again with the new password", v.last(s, false, v.password()) .. ", " .. v.bind(s), "success, bound");
	s = v.stream(); v.change(); v.first(s, true);
	eq(with .. "a stream opened before, a login begun after the change", v.last(s, true, v.password()), IN);
end
print(string.format("%d of %d", ran - failed, ran));
os.exit(failed == 0 and 0 or 1);
