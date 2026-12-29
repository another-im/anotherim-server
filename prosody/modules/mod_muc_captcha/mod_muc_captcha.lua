-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- Rooms behind a proof of work (XEP-0158), as ejabberd's mod_muc has them:
-- on the rooms' component, beside mod_captcha_pow on muc_captcha_host (the
-- component's name without its first label). A room's owner turns it on, in
-- its form (captcha_protected, ejabberd's name for it).
--
-- * Who joins and has no affiliation with the room gets a challenge in a
--   message from it and is in once that is solved, in the client or on its
--   web page. Not asked: members, admins, owners; whoever knows the
--   password of a room that has one; a second client under the nick.
-- * Solved, or left the room, within muc_captcha_grace_period (an hour): not
--   asked again. A kick or a ban ends that. 10000 such passes are kept.
-- * A second try to join takes the place of the first and its challenge; who
--   leaves or disconnects meanwhile is forgotten. A join is held as text, 4 KiB
--   at most: as tables a stranger's could take a hundred times that.
local cache = require "prosody.util.cache";
local jid = require "prosody.util.jid";
local now = require "prosody.util.time".monotonic;
local st = require "prosody.util.stanza";
local parse = require "prosody.util.xml".parse;

local xmlns_captcha, xmlns_data = "urn:xmpp:captcha", "jabber:x:data";
local option = "captcha_protected";
local captcha_host = module:get_option_string("muc_captcha_host", (module.host:gsub("^[^.]*%.", "")));
local grace = module:get_option_period("muc_captcha_grace_period", 3600);
local MAX_JOIN = 4096;

local muc = module:depends("muc");

-- Looked up at each use: it is another host's module, and may be reloaded
local function captcha()
	local host = prosody.hosts[captcha_host];
	return host and host.modules.captcha_pow;
end

---------------------------------------------------------------------------
-- The room's option
---------------------------------------------------------------------------
module:hook("muc-config-form", function (event)
	table.insert(event.form, {
		name = option;
		type = "boolean";
		label = "Make room CAPTCHA protected";
		value = event.room._data.captcha_protected or false;
	});
end, 90-4);
module:hook("muc-config-submitted/" .. option, function (event)
	local protected = event.value and true or nil;
	if event.room._data.captcha_protected == protected then return end
	event.room._data.captcha_protected = protected;
	event.status_codes["104"] = true;
end);

---------------------------------------------------------------------------
-- The passes
---------------------------------------------------------------------------
local passes = cache.new(10000);   -- room and bare JID -> when it was given

local function pass_key(room_jid, bare) return room_jid .. "\0" .. bare end
local function has_pass(room_jid, bare)
	local at = passes:get(pass_key(room_jid, bare));
	return at and now() - at < grace;
end

module:hook("muc-occupant-left", function (event)
	local room, bare = event.room, event.occupant.bare_jid;
	if not room._data.captcha_protected or room:get_affiliation(bare) then return end
	if event.stanza then
		passes:set(pass_key(room.jid, bare), now());
	elseif not room:get_members_only() then   -- put out, not by the room's becoming members-only
		passes:set(pass_key(room.jid, bare), nil);
	end
end);

---------------------------------------------------------------------------
-- The join
---------------------------------------------------------------------------
local pending = {};   -- room and full JID -> the challenge of the join held there

local function pending_key(room_jid, from) return room_jid .. "\0" .. from end
local function forget(key)
	local challenge = pending[key];
	pending[key] = nil;
	local pow = challenge and captcha();
	if pow then pow.cancel(challenge) end
end

local function refuse(stanza, kind, condition, text)
	module:send(st.error_reply(stanza, kind, condition, text, jid.bare(stanza.attr.to)));
end

local function finish_join(key, held, solved)
	pending[key] = nil;
	local stanza = parse(held);
	if not solved then return refuse(stanza, "auth", "not-authorized", "The CAPTCHA verification has failed") end
	local room_jid = jid.bare(stanza.attr.to);
	local room = muc.get_room_from_jid(room_jid);
	if not room or room._data.destroyed then return refuse(stanza, "cancel", "item-not-found") end
	passes:set(pass_key(room_jid, jid.bare(stanza.attr.from)), now());
	room:handle_normal_presence(prosody.hosts[module.host], stanza);
end

-- Whom a challenge counts for: an account of ours, a guest's address (mod_guests:
-- each login of theirs is a new name), or another server
local function counts_for(from)
	local domain, session = jid.host(from), prosody.full_sessions[from];
	if session and session.guest then return "join", captcha().address(session.ip) end
	if prosody.hosts[domain] then return "join", jid.bare(from) end
	return "join from elsewhere", domain;
end

-- After everything else that may refuse a join (the last of the room's own is at -30)
module:hook("muc-occupant-pre-join", function (event)
	local room, stanza, occupant = event.room, event.stanza, event.occupant;
	if not room._data.captcha_protected or event.is_new_room or room:get_password() then return end
	local from = stanza.attr.from;
	local bare = jid.bare(from);
	-- under a nick that is there already: another client of the same person, or a conflict, which the room tells
	if room:get_affiliation(from) or event.is_first_session == false or has_pass(room.jid, bare) then return end

	local pow = captcha();
	if not pow then
		event.origin.send(st.error_reply(stanza, "cancel", "internal-server-error", "Unable to generate a CAPTCHA", room.jid));
		return true;
	end
	local key, held = pending_key(room.jid, from), tostring(stanza);
	if #held > MAX_JOIN then
		event.origin.send(st.error_reply(stanza, "modify", "policy-violation", "This presence is too large for a room behind a CAPTCHA", room.jid));
		return true;
	end
	forget(key);
	local kind, whom = counts_for(from);
	local challenge, why = pow.create {
		prefix = occupant.nick, kind = kind, key = whom;
		done = function (solved) return finish_join(key, held, solved) end;
	};
	if not challenge then
		event.origin.send(why == "limit" and st.error_reply(stanza, "wait", "resource-constraint", "Too many CAPTCHA requests", room.jid)
			or st.error_reply(stanza, "wait", "internal-server-error", "Unable to generate a CAPTCHA", room.jid));
		return true;
	end
	pending[key] = challenge;
	local message = st.message({ from = room.jid, to = from, id = challenge.id },
			"Your subscription request and/or messages to " .. room.jid .. " have been blocked. "
			.. "To unblock your subscription request, visit " .. challenge.url)
		:tag("no-store", { xmlns = "urn:xmpp:hints" }):up()
		:tag("x", { xmlns = "jabber:x:oob" }):text_tag("url", challenge.url):up()
		:tag("captcha", { xmlns = xmlns_captcha }):tag("x", { xmlns = xmlns_data, type = "form" });
	pow.add_instructions(message, challenge);
	message:tag("field", { var = "FORM_TYPE", type = "hidden" }):text_tag("value", xmlns_captcha):up();
	pow.add_fields(message, challenge, stanza.attr.id):up():up();
	pow.add_picture(message, challenge);
	module:send(message);
	return true;
end, -100);

-- Before the room, which would not know who that is
module:hook("presence/full", function (event)
	local attr = event.stanza.attr;
	if attr.type == "unavailable" or attr.type == "error" then
		forget(pending_key(jid.bare(attr.to), attr.from));
	end
end, 10);

module:hook("iq-set/bare/urn:xmpp:captcha:captcha", function (event)
	local origin, stanza = event.origin, event.stanza;
	local form, pow = stanza.tags[1]:get_child("x", xmlns_data), captcha();
	local id, solution = form and pow and pow.value(form, "challenge"), form and pow and pow.answer(form);
	if not id or not solution then
		origin.send(st.error_reply(stanza, "modify", "bad-request", "Incorrect CAPTCHA submit"));
		return true;
	end
	local challenge = pending[pending_key(stanza.attr.to, stanza.attr.from)];
	if challenge and challenge.id ~= id then challenge = nil end
	local solved = challenge and pow.solve(challenge, solution);
	if solved then
		origin.send(st.reply(stanza));
	else
		origin.send(st.error_reply(stanza, "cancel", "not-allowed", "The CAPTCHA verification has failed"));
	end
	if challenge then challenge.done(solved) end
	return true;
end);

function module.unload()
	for key, challenge in pairs(pending) do
		forget(key);
		challenge.done(false);
	end
end

local function ready()
	if captcha() then return module:log("info", "ready: a room may ask a proof of work of who joins") end
	module:log("error", "%s has no mod_captcha_pow: nobody can join a room behind a CAPTCHA (muc_captcha_host)", captcha_host);
end
if prosody.start_time then ready() else module:hook_global("server-started", ready) end
