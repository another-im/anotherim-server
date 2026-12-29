-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- The challenges of the proof of work (XEP-0158's field SHA-256), as
-- ejabberd's captcha_pow has them, for mod_registration (a registration) and
-- mod_muc_captcha (a room's join), and their web page, /captcha/<id> of this
-- host's HTTP, where a browser computes what a client cannot.
--
-- * A challenge is answered once, within 120 seconds: a room's by whom it was
--   given to or from its page, a registration's by whoever has its id (128
--   random bits). The server checks it.
-- * What a stranger can make it hold: 5000 challenges of a KIND at most
--   (captcha_pow_max: registrations, joins from here, joins from elsewhere),
--   100 of them of one KEY (captcha_pow_max_per_key: an address, an account,
--   another server). Past either the oldest goes. Nobody new is refused, for
--   one address may be everybody's (rootless Podman).
-- * One costs the server some random bytes, an answer one SHA-256.
--
-- With captcha_image a picture of characters takes the proof's place for both
-- (image.lib.lua): 300 seconds, and 60 pictures a minute for a KEY
-- (captcha_image_rate), since each costs a process.
local cache = require "prosody.util.cache";
local hex = require "prosody.util.hex";
local random = require "prosody.util.random";
local now = require "prosody.util.time".monotonic;
local urldecode = require "prosody.util.http".urldecode;
local hashcash = module:require "hashcash";
local page = module:require "page";
local image = module:get_option_boolean("captcha_image", false) and module:require "image" or nil;
local lifetime = image and image.LIFETIME or hashcash.LIFETIME;

module:depends("http");

local digits = module:get_option_integer("captcha_pow", 6, 1, 64);
local max = module:get_option_integer("captcha_pow_max", 5000, 1);
local max_per_key = module:get_option_integer("captcha_pow_max_per_key", 100, 1);

local open = {};    -- id -> challenge
local lists = {};   -- a kind's or a key's name -> its own of them, id -> challenge, the oldest at the tail

address = hashcash.address;   -- what a limit counts by, for mod_muc_captcha

local function names(challenge) return challenge.kind, challenge.kind .. " " .. challenge.key end

local function drop(challenge)
	open[challenge.id] = nil;
	for _, name in ipairs { names(challenge) } do
		local list = lists[name];
		if list then
			list:set(challenge.id, nil);
			if list:count() == 0 then lists[name] = nil end
		end
	end
end

-- Tells who made CHALLENGE how it ended, when that was asked for
local function finish(challenge, solved)
	if not challenge.done then return end
	local ok, err = pcall(challenge.done, solved);
	if not ok then module:log("error", "The end of a challenge: %s", tostring(err)) end
end

local function evict(_, challenge)
	drop(challenge);
	finish(challenge, false);
end

local function add(challenge)
	open[challenge.id] = challenge;
	local kind, key = names(challenge);
	for name, size in pairs { [kind] = max, [key] = max_per_key } do
		local list = lists[name] or cache.new(size, evict);
		list:set(challenge.id, challenge);
		lists[name] = list;
	end
end

-- A new challenge: { prefix = what the solution begins with; kind, key = whom
-- it counts for; done = nil or a function(solved), called when it ends, and
-- then its page can answer it too }. It gets id, label, url. With pictures nil
-- and why there is none: "limit" or "failed".
function create(challenge)
	if image then
		if not image.allowed(challenge.kind .. " " .. challenge.key) then return nil, "limit" end
		challenge.text, challenge.png = image.draw();
		if not challenge.text then return nil, "failed" end
	end
	challenge.id = hex.encode(random.bytes(16));
	challenge.label = hashcash.label(digits);
	challenge.url = module:http_url("captcha", "/captcha"):gsub("/*$", "/") .. challenge.id;
	challenge.at = now();
	add(challenge);
	return challenge;
end

local function alive(challenge)
	return challenge and not challenge.used and now() - challenge.at < lifetime and challenge or nil;
end

-- The open challenge ID of KIND, or nil
function find(kind, id)
	local challenge = alive(open[id]);
	return challenge and challenge.kind == kind and challenge or nil;
end

-- Forgets CHALLENGE, telling nobody
function cancel(challenge)
	drop(challenge);
end

-- Whether SOLUTION solves CHALLENGE, which it uses up. (One pushed out by newer
-- ones has no page any more, but whoever still holds it may try it.)
function solve(challenge, solution)
	drop(challenge);
	if not alive(challenge) then return false end
	challenge.used = true;
	if challenge.text then return image.same(challenge.text, solution) end
	return hashcash.solves(solution, challenge.prefix, challenge.label);
end

-- The form's fields and first line for CHALLENGE, ejabberd's: FORM is an
-- open jabber:x:data element
function add_instructions(form, challenge)
	if challenge.text then return form end
	return form:text_tag("instructions", "If your client cannot solve the proof of work, open "
		.. challenge.url .. " and enter the answer it shows.");
end
local function field(form, var, kind, label, value, required)
	form:tag("field", { var = var, type = kind, label = label });
	if required then form:tag("required"):up() end
	if value then form:text_tag("value", value) end
	return form:up();
end
function add_fields(form, challenge, stanza_id)
	field(form, "from", "hidden", "Attribute 'to' of stanza that triggered challenge", challenge.prefix);
	field(form, "challenge", "hidden", "Challenge ID", challenge.id, true);
	field(form, "sid", "hidden", "Stanza ID", stanza_id or "");
	if challenge.text then return image.add_fields(form, challenge) end
	return field(form, "SHA-256", "text-single", challenge.label, nil, true);
end

-- What belongs beside the form, in the same STANZA: the picture
function add_picture(stanza, challenge)
	return challenge.text and image.add_picture(stanza, challenge) or stanza;
end

-- FORM's value of the field VAR, or nil
function value(form, var)
	for f in form:childtags("field") do
		if f.attr.var == var then return f:get_child_text("value") end
	end
end

-- The answer FORM has for a challenge, or nil
function answer(form)
	return value(form, image and "ocr" or "SHA-256");
end

module:add_timer(5, function ()
	local old = {};
	for _, challenge in pairs(open) do
		if not alive(challenge) then old[#old + 1] = challenge end
	end
	for _, challenge in ipairs(old) do evict(nil, challenge) end
	return 5;
end);

-- The page

-- Whether a browser says that another site's page sends this. (`null` is
-- what it says of our own form, whose page has no referrer; an address has
-- 128 random bits that another site does not know.)
local function foreign(headers)
	local site, origin = headers.sec_fetch_site, headers.origin;
	return site and site ~= "same-origin" and site ~= "none"
		or origin and origin ~= "null" and origin:gsub("^https?://", "") ~= headers.host;
end

module:provides("http", {
	name = "captcha";
	default_path = "/captcha";
	cors = { enabled = false };
	route = {
		["GET /*"] = function (_, id)
			local picture = id:match("^(%x+)/image$");
			local challenge = alive(open[picture or id]);
			if picture then return challenge and challenge.png and page.picture(challenge.png) or page.unknown end
			if not challenge then return page.unknown end
			local send = challenge.done ~= nil;
			return challenge.text and page.image(image.body(challenge, send)) or page.challenge(challenge, send);
		end;
		["POST /*"] = function (event, id)
			local challenge = alive(open[id]);
			-- a registration's answer goes into the client's form
			if not challenge or not challenge.done then return page.unknown end
			local body = not foreign(event.request.headers) and "&" .. (event.request.body or "");
			local solution = body and body:match(challenge.text and "&key=([^&]*)" or "&counter=(%d+)");
			if not solution then return page.wrong end
			solution = challenge.text and urldecode((solution:gsub("+", " "))) or challenge.prefix .. solution;
			local solved = solve(challenge, solution);
			finish(challenge, solved);
			return solved and page.valid or page.wrong;
		end;
	};
});

-- A reload keeps the open challenges; an unload fails them.
function module.save()
	local list = {};
	for _, challenge in pairs(open) do list[#list + 1] = challenge end
	table.sort(list, function (a, b) return a.at < b.at end);
	return { open = list };
end
function module.restore(saved)
	for _, challenge in ipairs(saved.open or {}) do add(challenge) end
end
function module.unload()
	if module.reloading then return end
	for _, challenge in ipairs(module.save().open) do evict(nil, challenge) end
end

module:log("info", "ready: %s, its page at %s", image and "a picture" or "a proof of work of " .. digits .. " digits", module:http_url("captcha", "/captcha"));
