-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_push_fence.lua itself, the server around it a stub; run at the image's build:
--   lua5.4 test_module.lua DIR
local st = require "prosody.util.stanza";
local failed, ran, hooks, sent = 0, 0, {}, {};
local function eq(name, got, want)
	ran = ran + 1;
	if got ~= want then failed = failed + 1; print("FAIL " .. name .. "\n  got  " .. tostring(got) .. "\n  want " .. tostring(want)); else print("ok   " .. name); end
end
local module = { host = "push.home.test", log = function () end };
function module:hook(name, f, priority) hooks[name] = { f = f, priority = priority or 0 } end
assert(loadfile((arg[1] or "..") .. "/mod_push_fence.lua", "t", setmetatable({ module = module }, { __index = _G })))();

-- a stanza of KIND to push., come over a session of TYPE: "through", "dropped" or the error's condition
local function comes(type, stanza, to)
	sent = {};
	local h = hooks[stanza.name .. "/" .. (to or "host")];
	local origin = { type = type:gsub(" dummy", ""), dummy = type:find("dummy") ~= nil, send = function (s) sent[#sent + 1] = s end };
	if not (h and h.f { origin = origin, stanza = stanza }) then return "through" end
	if not sent[1] then return "dropped" end
	local _, condition = sent[1]:get_error();
	return condition .. " to " .. sent[1].attr.to;
end
local function iq(type) return st.iq({ type = type, id = "1", from = "eve@away.test", to = "push.home.test" }) end
local function message() return st.message({ from = "eve@away.test", to = "push.home.test" }) end

for _, way in ipairs { "s2sin", "s2sout" } do    -- s2sout: a two-way connection (XEP-0288)
	eq(way .. ": a publish is refused", comes(way, iq "set"), "forbidden to eve@away.test");
	eq(way .. ": a query too", comes(way, iq "get"), "forbidden to eve@away.test");
	eq(way .. ": an answer is dropped", comes(way, iq "result"), "dropped");
	eq(way .. ": an error is dropped", comes(way, iq "error"), "dropped");
	eq(way .. ": a message is dropped", comes(way, message()), "dropped");
	eq(way .. ": a presence is dropped", comes(way, st.presence { from = "eve@away.test" }), "dropped");
	for _, to in ipairs { "bare", "full" } do
		eq(way .. ": nor to an address there (" .. to .. ")", comes(way, iq "set", to), "forbidden to eve@away.test");
	end
end
for _, way in ipairs { "c2s", "component", "local" } do
	eq(way .. ": this server's own go through", comes(way, iq "set") .. " " .. comes(way, message()), "through through");
end
eq("Prosody's own bounce of a stanza to another server goes through", comes("s2sin dummy", iq "error"), "through");
for name, h in pairs(hooks) do
	eq(name .. ": before the component's own handler (-1)", h.priority > 0, true);
end
print(string.format("%d of %d", ran - failed, ran));
os.exit(failed == 0 and 0 or 1);
