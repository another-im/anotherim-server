-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- apush-v2's sealed box, as anotherim-server's mod_apush seals a summary and
-- libtacky's `tackycrypto::box_open apush-v2` opens it:
--
--   1 || ephemeral X25519 public key (32) || nonce (12) || AES-256-GCM tag (16) || ciphertext
--
-- the AES key the first 32 bytes of HKDF-SHA256(shared secret, salt: 32 zero
-- bytes, info: "apush-v2"), "apush-v2" the associated data too.
--
-- Prosody's util.crypto has neither X25519 nor GCM with associated data, so
-- X25519 is here in Lua (TweetNaCl's crypto_scalarmult, 16 limbs of 16 bits
-- in Lua 5.3+'s 64-bit integers) and GCM is its CTR mode (util.crypto's
-- aes_256_ctr_encrypt, which counts as GCM does for anything under 64 GiB)
-- with GHASH beside it.
--
-- The two X25519 are nearly all of a seal's time (README.md, "What it
-- keeps"), so box_to makes a device's box key once and seal_with seals any
-- number of summaries with it, each under a nonce of its own; mod_apush
-- keeps a box key 10 minutes. The ephemeral private key is dropped at once.

local crypto = require "prosody.util.crypto";
local hashes = require "prosody.util.hashes";
local random = require "prosody.util.random";

local INFO = "apush-v2";

---------------------------------------------------------------------------
-- X25519 (RFC 7748), after TweetNaCl
---------------------------------------------------------------------------

local function gf(init)
	local r = {};
	for i = 1, 16 do r[i] = 0 end
	if init then for i = 1, #init do r[i] = init[i] end end
	return r;
end

local _121665 = gf({ 0xDB41, 1 });

-- Carries each limb into the next; the top one wraps around times 38.
local function car(o)
	for i = 1, 16 do
		o[i] = o[i] + 65536;
		local c = o[i] // 65536; -- floor: an arithmetic shift, also below zero
		if i < 16 then
			o[i + 1] = o[i + 1] + c - 1;
		else
			o[1] = o[1] + 38 * (c - 1);
		end
		o[i] = o[i] - c * 65536;
	end
end

-- p, q swapped when b is 1, in constant time.
local function sel(p, q, b)
	local c = ~(b - 1);
	for i = 1, 16 do
		local t = c & (p[i] ~ q[i]);
		p[i] = p[i] ~ t;
		q[i] = q[i] ~ t;
	end
end

local function pack(n)
	local m, t = gf(), gf();
	for i = 1, 16 do t[i] = n[i] end
	car(t); car(t); car(t);
	for _ = 1, 2 do
		m[1] = t[1] - 0xffed;
		for i = 2, 15 do
			m[i] = t[i] - 0xffff - ((m[i - 1] >> 16) & 1);
			m[i - 1] = m[i - 1] & 0xffff;
		end
		m[16] = t[16] - 0x7fff - ((m[15] >> 16) & 1);
		local b = (m[16] >> 16) & 1;
		m[15] = m[15] & 0xffff;
		sel(t, m, 1 - b);
	end
	local out = {};
	for i = 1, 16 do
		out[2 * i - 1] = string.char(t[i] & 0xff);
		out[2 * i] = string.char((t[i] >> 8) & 0xff);
	end
	return table.concat(out);
end

local function unpack(s)
	local o = gf();
	for i = 1, 16 do
		o[i] = s:byte(2 * i - 1) + (s:byte(2 * i) << 8);
	end
	o[16] = o[16] & 0x7fff;
	return o;
end

local function A(o, a, b) for i = 1, 16 do o[i] = a[i] + b[i] end end
local function Z(o, a, b) for i = 1, 16 do o[i] = a[i] - b[i] end end

local function M(o, a, b)
	local t = {};
	for i = 1, 31 do t[i] = 0 end
	for i = 1, 16 do
		local ai = a[i];
		for j = 1, 16 do
			t[i + j - 1] = t[i + j - 1] + ai * b[j];
		end
	end
	for i = 1, 15 do t[i] = t[i] + 38 * t[i + 16] end
	for i = 1, 16 do o[i] = t[i] end
	car(o); car(o);
end

local function S(o, a) M(o, a, a) end

local function inv(o, i)
	local c = gf();
	for k = 1, 16 do c[k] = i[k] end
	for a = 253, 0, -1 do
		S(c, c);
		if a ~= 2 and a ~= 4 then M(c, c, i) end
	end
	for k = 1, 16 do o[k] = c[k] end
end

-- X25519(scalar, point): both 32-byte strings, the result one too.
local function scalarmult(n, p)
	local z = { n:byte(1, 32) };
	z[32] = (z[32] & 127) | 64;
	z[1] = z[1] & 248;
	local x = unpack(p);
	local a, b, c, d, e, f = gf(), gf(), gf(), gf(), gf(), gf();
	for i = 1, 16 do b[i] = x[i] end
	a[1], d[1] = 1, 1;
	for i = 254, 0, -1 do
		local r = (z[(i >> 3) + 1] >> (i & 7)) & 1;
		sel(a, b, r); sel(c, d, r);
		A(e, a, c); Z(a, a, c); A(c, b, d); Z(b, b, d);
		S(d, e); S(f, a); M(a, c, a); M(c, b, e);
		A(e, a, c); Z(a, a, c); S(b, a); Z(c, d, f);
		M(a, c, _121665); A(a, a, d); M(c, c, a);
		M(a, d, f); M(d, b, x); S(b, e);
		sel(a, b, r); sel(c, d, r);
	end
	inv(c, c);
	M(a, a, c);
	return pack(a);
end

local BASE = "\9" .. string.rep("\0", 31);

-- The points of low order, every encoding of them (the top bit is not
-- read): X25519 with one of these is 32 zero bytes whatever the private
-- key, so a box sealed to it opens for anyone (RFC 7748, section 6.1).
local LOW_ORDER = {
	["0000000000000000000000000000000000000000000000000000000000000000"] = true; -- 0
	["0100000000000000000000000000000000000000000000000000000000000000"] = true; -- 1
	["e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800"] = true; -- of order 8
	["5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157"] = true; -- of order 8
	["ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"] = true; -- p - 1
	["edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"] = true; -- p
	["eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f"] = true; -- p + 1
};
local function is_low_order(public_key)
	local k = public_key:sub(1, 31) .. string.char(public_key:byte(32) & 127);
	return LOW_ORDER[(k:gsub(".", function (c) return string.format("%02x", c:byte()) end))] == true;
end

---------------------------------------------------------------------------
-- AES-256-GCM (NIST SP 800-38D) over util.crypto's CTR
---------------------------------------------------------------------------

local function be64(s, i)
	local v = 0;
	for k = i, i + 7 do v = (v << 8) | s:byte(k) end
	return v;
end

local function bytes64(v)
	local t = {};
	for k = 8, 1, -1 do t[k] = string.char(v & 0xff); v = v >> 8 end
	return table.concat(t);
end

-- X * Y in GF(2^128), each two 64-bit halves, high first.
local R = 0xE1 << 56;
local function gmul(xh, xl, yh, yl)
	local zh, zl, vh, vl = 0, 0, yh, yl;
	for i = 0, 127 do
		local bit;
		if i < 64 then bit = (xh >> (63 - i)) & 1 else bit = (xl >> (127 - i)) & 1 end
		if bit == 1 then zh, zl = zh ~ vh, zl ~ vl end
		local lsb = vl & 1;
		vl = (vl >> 1) | ((vh & 1) << 63);
		vh = vh >> 1;
		if lsb == 1 then vh = vh ~ R end
	end
	return zh, zl;
end

local function ghash(hh, hl, aad, ct)
	local yh, yl = 0, 0;
	local function blocks(s)
		local n = #s;
		local pad = (16 - n % 16) % 16;
		s = s .. string.rep("\0", pad);
		for i = 1, #s, 16 do
			yh, yl = gmul(yh ~ be64(s, i), yl ~ be64(s, i + 8), hh, hl);
		end
	end
	blocks(aad);
	blocks(ct);
	yh, yl = gmul(yh ~ (#aad * 8), yl ~ (#ct * 8), hh, hl);
	return bytes64(yh) .. bytes64(yl);
end

local function xor(a, b)
	local t = {};
	for i = 1, #a do t[i] = string.char(a:byte(i) ~ b:byte(i)) end
	return table.concat(t);
end

-- ciphertext, tag (16) for a 12-byte nonce.
local function gcm_encrypt(key, nonce, plain, aad)
	local zero = string.rep("\0", 16);
	local h = crypto.aes_256_ctr_encrypt(key, zero, zero); -- E(K, 0^128)
	local j0 = nonce .. "\0\0\0\1";
	local ek_j0 = crypto.aes_256_ctr_encrypt(key, j0, zero);
	local ct = #plain > 0 and crypto.aes_256_ctr_encrypt(key, nonce .. "\0\0\0\2", plain) or "";
	local s = ghash(be64(h, 1), be64(h, 9), aad, ct);
	return ct, xor(s, ek_j0);
end

-- The plaintext, or nil when the tag does not match (the tests' use).
local function gcm_decrypt(key, nonce, ct, tag, aad)
	local zero = string.rep("\0", 16);
	local h = crypto.aes_256_ctr_encrypt(key, zero, zero);
	local ek_j0 = crypto.aes_256_ctr_encrypt(key, nonce .. "\0\0\0\1", zero);
	local s = ghash(be64(h, 1), be64(h, 9), aad, ct);
	if not hashes.equals(xor(s, ek_j0), tag) then return nil end
	return #ct > 0 and crypto.aes_256_ctr_decrypt(key, nonce .. "\0\0\0\2", ct) or "";
end

---------------------------------------------------------------------------
-- The box
---------------------------------------------------------------------------

local function box_key(shared)
	local prk = hashes.hmac_sha256(string.rep("\0", 32), shared);
	return hashes.hmac_sha256(prk, INFO .. "\1");
end

-- What seals to a device's raw 32-byte X25519 public key: an ephemeral
-- public key and the AES key agreed with it.
local function box_to(public_key, ephemeral_private)
	assert(#public_key == 32, "an X25519 key is 32 bytes");
	local priv = ephemeral_private or random.bytes(32);
	return { epub = scalarmult(priv, BASE), key = box_key(scalarmult(priv, public_key)) };
end

-- The summary sealed with box_to's; the nonce is the tests' to give.
local function seal_with(box, plain, nonce)
	nonce = nonce or random.bytes(12);
	local ct, tag = gcm_encrypt(box.key, nonce, plain, INFO);
	return "\1" .. box.epub .. nonce .. tag .. ct;
end

-- What seal_with made, opened with the device's private key (the tests' use).
local function open(private_key, box)
	if #box < 61 or box:byte(1) ~= 1 then return nil end
	local epub, nonce, tag, ct = box:sub(2, 33), box:sub(34, 45), box:sub(46, 61), box:sub(62);
	return gcm_decrypt(box_key(scalarmult(private_key, epub)), nonce, ct, tag, INFO);
end

return {
	scalarmult = scalarmult;
	public_key = function (private_key) return scalarmult(private_key, BASE) end;
	gcm_encrypt = gcm_encrypt;
	gcm_decrypt = gcm_decrypt;
	is_low_order = is_low_order;
	box_to = box_to;
	seal_with = seal_with;
	open = open;
};
