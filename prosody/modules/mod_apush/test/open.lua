-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- Opens apush-v2 envelopes as the device does, for tests/prosody.sh:
--   lua5.4 open.lua PRIVATE_KEY_HEX < envelopes (base64, one a line)
-- prints each summary's JSON on a line of its own, or "unopened".
package.path = "/etc/prosody/apush/mod_apush/?.lib.lua;/usr/share/lua/5.4/?.lua;" .. package.path;
package.cpath = "/usr/lib/x86_64-linux-gnu/lua/5.4/?.so;" .. package.cpath;
local seal = require "apush_seal";
local base64 = require "prosody.util.encodings".base64;
local key = (arg[1]:gsub("..", function (c) return string.char(tonumber(c, 16)) end));
for line in io.lines() do
	local box = base64.decode(line);
	print(box and seal.open(key, box) or "unopened");
end
