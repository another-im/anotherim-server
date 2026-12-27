-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- mod_captcha_pow's other CAPTCHA (captcha_image = true; make env
-- CAPTCHA_ENABLED=image): a picture of characters in place of the proof of
-- work, as ejabberd's captcha_cmd has it: the form's field ocr, whose
-- picture is beside the form (XEP-0221, XEP-0231), and the web page with it.
--
-- The program captcha-image (captcha/ of this repository) chooses the text
-- and writes it, a line, and the PNG: the text stands in no argument. The
-- server waits those few milliseconds for it.
local base64 = require "prosody.util.encodings".base64;
local cache = require "prosody.util.cache";
local hashes = require "prosody.util.hashes";
local now = require "prosody.util.time".monotonic;

local program = module:get_option_string("captcha_image_program", "/usr/local/bin/captcha-image");
local a_minute = module:get_option_integer("captcha_image_rate", 60, 1);

local M = { LIFETIME = 300 };   -- seconds: a person reads it, who chooses a name and a password meanwhile

-- The text and its PNG, or nil
function M.draw()
	local pipe = io.popen(program, "r");
	local all = pipe and pipe:read("a") or "";
	if pipe then pipe:close() end
	local text, png = all:match("^([%u%d]+)\n(\137PNG\r\n\26\n.+)$");
	if not text or #png > 65536 then
		module:log("error", "%s gave no picture", program);
		return nil;
	end
	return text, png;
end

-- Whether KEY (an address, an account, another server) may have one more this minute
local rates = cache.new(10000);
function M.allowed(key)
	local rate = rates:get(key);
	if not rate or now() - rate.from >= 60 then
		rate = { from = now(), count = 0 };
		rates:set(key, rate);
	end
	rate.count = rate.count + 1;
	return rate.count <= a_minute;
end

-- Capitals or small letters, and spaces around it: a phone's keyboard makes them
function M.same(text, answer)
	return #answer <= 64 and answer:match("^%s*(.-)%s*$"):upper() == text;
end

function M.cid(png) return "sha1+" .. hashes.sha1(png, true) .. "@bob.xmpp.org" end

local function field(form, var, kind, label, value)
	return form:tag("field", { var = var, type = kind, label = label }):text_tag("value", value):up();
end
-- The form's fields for CHALLENGE, ejabberd's; FORM is an open jabber:x:data element
function M.add_fields(form, challenge)
	field(form, "captcha-fallback-text", "fixed", nil, "If you don't see the CAPTCHA image here, visit the web page.");
	field(form, "captcha-fallback-url", "text-single", "CAPTCHA web page", challenge.url .. "/image");
	return form:tag("field", { var = "ocr", type = "text-single", label = "Enter the text you see" }):tag("required"):up()
		:tag("media", { xmlns = "urn:xmpp:media-element" })
			:text_tag("uri", "cid:" .. M.cid(challenge.png), { type = "image/png" }):up():up();
end
-- The picture itself, beside the form
function M.add_picture(stanza, challenge)
	return stanza:text_tag("data", base64.encode(challenge.png), { xmlns = "urn:xmpp:bob", cid = M.cid(challenge.png), type = "image/png", ["max-age"] = "0" });
end

-- What the page of CHALLENGE shows; with SEND the answer can be sent from it
function M.body(challenge, send)
	local picture = "<img src='" .. challenge.id .. "/image' alt=''/>";
	if not send then
		return "<div align='center'>" .. picture .. "<p>Enter the text you see in the field your client shows for this challenge.</p></div>";
	end
	return "<div align='center'><form action='" .. challenge.id .. "' name='captcha' method='POST'>" .. picture
		.. "<br/>Enter the text you see<br/><input type='hidden' name='id' value='" .. challenge.id .. "'/>"
		.. "<input type='text' name='key' size='10' autocomplete='off' autocapitalize='characters'/><br/>"
		.. "<input type='submit' name='enter' value='OK'/></form></div>";
end

return M;
