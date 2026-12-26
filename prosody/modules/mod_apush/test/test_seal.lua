-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- apush_seal.lib.lua against published vectors and a box made by Python's
-- cryptography (the device's side): RFC 7748 X25519, NIST GCM test case 16
-- (AES-256 with associated data), and the apush-v2 box byte for byte.
--   lua5.4 test_seal.lua (in the Prosody image, whose build runs it)
package.path = (arg[1] or "..") .. "/?.lib.lua;/usr/share/lua/5.4/?.lua;" .. package.path;
package.cpath = "/usr/lib/x86_64-linux-gnu/lua/5.4/?.so;" .. package.cpath;
local seal = require "apush_seal";

local function unhex(h) return (h:gsub("..", function (c) return string.char(tonumber(c, 16)) end)) end
local function hex(s) return (s:gsub(".", function (c) return string.format("%02x", c:byte()) end)) end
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

-- RFC 7748 §5.2
eq("x25519 vector 1", hex(seal.scalarmult(
	unhex "a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4",
	unhex "e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c")),
	"c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552");
eq("x25519 vector 2", hex(seal.scalarmult(
	unhex "4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d",
	unhex "e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493")),
	"95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957");
-- RFC 7748 §6.1
eq("x25519 alice public", hex(seal.public_key(unhex "77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")),
	"8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a");

-- NIST GCM test case 16
local ct, tag = seal.gcm_encrypt(
	unhex "feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308",
	unhex "cafebabefacedbaddecaf888",
	unhex "d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39",
	unhex "feedfacedeadbeeffeedfacedeadbeefabaddad2");
eq("gcm 16 ciphertext", hex(ct), "522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662");
eq("gcm 16 tag", hex(tag), "76fc6ece0f4e1768cddf8853bb2d551b");
-- NIST GCM test case 13 (empty everything)
local ct13, tag13 = seal.gcm_encrypt(string.rep("\0", 32), string.rep("\0", 12), "", "");
eq("gcm 13 tag", hex(ct13) .. hex(tag13), "530f8afbc74536b9a963b4f1c4cb738b");

-- The box as Python's cryptography makes it (scratch: device key 01..20,
-- ephemeral 65..84, nonce c8..d3).
local dev = ""; for i = 1, 32 do dev = dev .. string.char(i) end
local eph = ""; for i = 101, 132 do eph = eph .. string.char(i) end
local nonce = ""; for i = 200, 211 do nonce = nonce .. string.char(i) end
local plain = '{"v":2,"kind":"message","account":"ann@example.org","chat":"bob@example.org","name":"Bob","count":3}';
eq("device public", hex(seal.public_key(dev)), "07a37cbc142093c8b755dc1b10e86cb426374ad16aa853ed0bdfc0b2b86d1c7c");
eq("box as python makes it", hex(seal.seal_with(seal.box_to(seal.public_key(dev), eph), plain, nonce)),
	"015714769d116bf76436ae74bc793d2c30ad1903c59ac5273805c7e2698b410c36c8c9cacbcccdcecfd0d1d2d32cf5b59b13d5ddd1f91929a41653c9c0f8f31d82ed323767e944816123d9db8f41b8b0c52ad9d680a11c2ee47a74f0fc7923bc13da454965907967413b3f6f4bd0c6801721c8de8c1bc64a1b8518493fea7f86d476025b74786a83482298436780d2411ac08b3f7aab5c17493eea1630d730eda1");
-- A random box opens; a flipped byte does not. One box key seals many, each
-- under its own nonce.
local to_dev = seal.box_to(seal.public_key(dev));
local box, box2 = seal.seal_with(to_dev, plain), seal.seal_with(to_dev, plain);
eq("random box opens", seal.open(dev, box), plain);
eq("a second one of the same key opens", seal.open(dev, box2), plain);
eq("each has its own nonce", box:sub(34, 45) ~= box2:sub(34, 45), true);
local bad = box:sub(1, 70) .. string.char(box:byte(71) ~ 1) .. box:sub(72);
eq("tampered box refused", seal.open(dev, bad), nil);

-- The points of low order: X25519 with each is zeros, whatever the key.
for _, h in ipairs { "00" .. ("00"):rep(31), "01" .. ("00"):rep(31),
	"e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
	"5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
	"ec" .. ("ff"):rep(30) .. "7f", "ed" .. ("ff"):rep(30) .. "7f", "ee" .. ("ff"):rep(30) .. "7f" } do
	local p = unhex(h);
	eq("low order " .. h:sub(1, 8) .. " gives zeros", hex(seal.scalarmult(eph, p)), ("00"):rep(32));
	eq("and is known, its top bit set or not", seal.is_low_order(p)
		and seal.is_low_order(p:sub(1, 31) .. string.char(p:byte(32) | 128)), true);
end
eq("a device's key is not", seal.is_low_order(seal.public_key(dev)), false);

local function ms(n, f)
	local t0 = os.clock();
	for _ = 1, n do f() end
	return (os.clock() - t0) / n * 1000;
end
local pub = seal.public_key(dev);
print(string.format("a box key: %.1f ms, a seal with it: %.2f ms (%d bytes)", ms(20, function () seal.box_to(pub) end),
	ms(200, function () seal.seal_with(to_dev, plain) end), #plain));
print(string.format("%d of %d", ran - failed, ran));
os.exit(failed == 0 and 0 or 1);
