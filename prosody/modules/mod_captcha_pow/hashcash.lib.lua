-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- A proof of work, ejabberd's captcha_pow: a text that begins with PREFIX, is
-- at most 256 bytes, and whose SHA-256 in lowercase hex ends with LABEL, some
-- random hex digits. mod_captcha_pow, mod_registration and mod_guests each have
-- this file, the same one, so that none needs another's directory.
local hashes = require "prosody.util.hashes";
local hex = require "prosody.util.hex";
local ip_util = require "prosody.util.ip";
local random = require "prosody.util.random";

local M = { LIFETIME = 120 };   -- seconds a challenge may be answered, as on ejabberd

function M.label(digits)
	return (hex.encode(random.bytes(math.floor((digits + 1) / 2))):sub(1, digits));
end

function M.solves(solution, prefix, label)
	return label ~= "" and #solution <= 256 and solution:sub(1, #prefix) == prefix
		and hashes.sha256(solution, true):sub(-#label) == label;
end

-- What limits count by: an IPv4 address, an IPv6 one's /64
local V4_MAPPED = ("\0"):rep(10) .. "\255\255";
function M.address(ip)
	local addr = ip and ip_util.new_ip(ip);
	if not addr then return tostring(ip) end
	local packed = addr.packed;
	if #packed == 16 then
		-- an IPv4 address written as an IPv6 one is that address
		return packed:sub(1, 12) == V4_MAPPED and packed:sub(13) or packed:sub(1, 8);
	end
	return packed;
end

return M;
