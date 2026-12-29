-- mod_apush: what another.im's devices are woken for, and what they are told,
-- on Prosody. A plugin for mod_cloud_notify (XEP-0357), as the community
-- mod_cloud_notify_* modules are: mod_cloud_notify stores registrations and
-- publishes; this module has one its App Server refuses dropped (below) and
-- decides each push of an apush registration (README.md) and rewrites what
-- it carries: the summary sealed to the device's key ("apush-v2"), its kind
-- and the chat's collapse tag. Anotherim-server's mod_apush (ejabberd) is the
-- model; README.md says what is the same and what is not.
--
-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0

-- Before anything else is loaded, in what Lua 5.2 can read too.
if _VERSION < "Lua 5.3" then
	error("mod_apush needs Lua 5.3 or later, and this Prosody runs on " .. _VERSION
		.. ": run it on lua5.4 (README.md, Install)", 0);
end

local st = require "prosody.util.stanza";
local jid_util = require "prosody.util.jid";
local hashes = require "prosody.util.hashes";
local random = require "prosody.util.random";
local json = require "prosody.util.json";
local cache = require "prosody.util.cache";
local datetime = require "prosody.util.datetime";
local base64 = require "prosody.util.encodings".base64;
local idna = require "prosody.util.encodings".idna;
local filters = require "prosody.util.filters";
local array = require "prosody.util.array";
local it = require "prosody.util.iterators";
local rostermanager = require "prosody.core.rostermanager";
local watchdog = require "prosody.util.watchdog";
local seal_lib = module:require "apush_seal";

local jid_bare, jid_split, jid_prep = jid_util.bare, jid_util.split, jid_util.prep;

-- A hook on the way of a stanza. An error in it is ours: raised, it would end
-- the event, and the message would reach nobody and no archive. So it is
-- logged, and the stanza goes on; OTHERWISE is what the hook answers then.
local function hook(name, f, priority, otherwise)
	module:hook(name, function (event)
		local ok, ret = pcall(f, event);
		if ok then return ret end
		module:log("error", "apush: %s failed, the stanza goes on without it: %s", name, tostring(ret));
		return otherwise;
	end, priority);
end

local xmlns_push = "urn:xmpp:push:0";
local xmlns_data = "jabber:x:data";
local xmlns_pubsub = "http://jabber.org/protocol/pubsub";
local NS = {
	carbons = "urn:xmpp:carbons:2";
	forward = "urn:xmpp:forward:0";
	jmi = "urn:xmpp:jingle-message:0";
	rtp = "urn:xmpp:jingle:apps:rtp:1";
	omemo_legacy = "eu.siacs.conversations.axolotl";
	omemo2 = "urn:xmpp:omemo:2";
	megolm = "https://ns.another.im/megolm/0";
	hints = "https://ns.another.im/hints/0";
	markers = "urn:xmpp:chat-markers:0";
	mds = "urn:xmpp:mds:displayed:0";
	bookmarks = "urn:xmpp:bookmarks:1";
	reference = "urn:xmpp:reference:0";
	mentions = "urn:xmpp:mentions:0";
	sfs = "urn:xmpp:sfs:0";
	attaching = "urn:xmpp:message-attaching:1";
	fallback = "urn:xmpp:fallback:0";
	correct = "urn:xmpp:message-correct:0";
	fasten = "urn:xmpp:fasten:0";
	reactions = "urn:xmpp:reactions:0";
	reply = "urn:xmpp:reply:0";
	markup = "urn:xmpp:markup:0";
	muc = "http://jabber.org/protocol/muc";
	muc_user = "http://jabber.org/protocol/muc#user";
	nick = "http://jabber.org/protocol/nick";
	stanza_id = "urn:xmpp:sid:0";
	occupant_id = "urn:xmpp:occupant-id:0";
	delay = "urn:xmpp:delay";
	pubsub_event = "http://jabber.org/protocol/pubsub#event";
	mucsub_messages = "urn:xmpp:mucsub:nodes:messages";
	mmn = "urn:xmpp:mmn:0";
	chatstates = "http://jabber.org/protocol/chatstates";
	xep0334 = "urn:xmpp:hints";
};
local NS_RETRACT = { "urn:xmpp:message-retract:1", "urn:xmpp:message-retract:0" };
local NS_MODERATE = { "urn:xmpp:message-moderate:1", "urn:xmpp:message-moderate:0" };
-- What this account's server does with an apush enable (the client's cue to
-- send the apush fields, which never reach the App Server), and the
-- sealed-signals hint anotherim-server names too.
local FEATURE = "https://ns.another.im/push/apush/0";
-- The wake for encrypted messages in mentions-only rooms (apushSealed)
local SEALED_WAKE = "https://ns.another.im/push/sealed/0";
local SEALED_SIGNALS = "https://ns.another.im/hints/0#sealed-signals";
local CLIENT_FIELDS = { "apushEncryptionPublicKey", "apushCalls", "apushMuted", "apushMentionsOnly", "apushQuiet" };

local grace_ms = module:get_option_number("apush_grace_period", 120) * 1000;
local window_s = module:get_option_number("apush_push_window", 20);
local sealed_window_s = module:get_option_number("apush_sealed_window", 60);
local deferred_max_ms = module:get_option_number("apush_deferred_max", 120) * 1000;
local unacked_message = module:get_option_number("apush_unacked_message", 5);
local unacked_call = module:get_option_number("apush_unacked_call", 2);
local read_push = module:get_option_boolean("apush_read_push", true);

local enabled = module:get_option_boolean("apush_enabled", true);

local host = module.host;
local host_sessions = prosody.hosts[host].sessions;

module:depends("cloud_notify");
if not module:get_option_inherited_set("modules_enabled", {}):contains("smacks") then
	module:log("warn", "mod_smacks is not enabled: a phone that lost its connection gets its pushes late or not at all");
end

local function now_ms() return math.floor(require "prosody.util.time".now() * 1000) end

---------------------------------------------------------------------------
-- Small things
---------------------------------------------------------------------------

-- A bare JID as the lists keep it and a sender is compared: nodeprepped,
-- lower case, the domain as an A-label. nil for anything that is not one.
local function key(j)
	if not j then return nil end
	local bare = jid_prep(jid_bare(j));
	if not bare then return nil end
	local node, domain = jid_split(bare);
	domain = idna.to_ascii(domain) or domain;
	return ((node and (node .. "@") or "") .. domain):lower();
end

local function child(s, name, ns) return s:get_child(name, ns) end
local function child_any(s, name, nss)
	for _, ns in ipairs(nss) do
		local c = s:get_child(name, ns);
		if c then return c end
	end
end

local function field_values(form, var)
	local out = {};
	if not form then return out end
	for f in form:childtags("field") do
		if f.attr.var == var then
			for v in f:childtags("value") do out[#out + 1] = v:get_text() or "" end
		end
	end
	return out;
end
local function field(form, var) return field_values(form, var)[1] end

local function text_field(name, value)
	return st.stanza("field", { var = name }):text_tag("value", value);
end

---------------------------------------------------------------------------
-- The registration (cloud_notify/registration)
---------------------------------------------------------------------------

local MAX_ENTRIES, MAX_VALUE, MAX_LIST = 1000, 3071, 128 * 1024;

-- A list field's values, normalised (each value's JID as key/1, the rest
-- as sent) and within the limits.
local function list(form, var, parse)
	local out, size = {}, 0;
	for _, v in ipairs(field_values(form, var)) do
		if #out >= MAX_ENTRIES then break end
		if #v <= MAX_VALUE then
			size = size + #v;
			if size > MAX_LIST then break end
			local entry = parse(v);
			if entry then out[#out + 1] = entry end
		end
	end
	return out;
end

local function parse_muted(v)
	local j, untl = v:match("^(%S+) (%d+)$");
	local k = key(j or v);
	if not k then return nil end
	return { chat = k, until_s = untl and tonumber(untl) or nil };
end

local function parse_room_nick(v)
	local room, nick = v:match("^(%S+) (.+)$");
	local k = key(room or v);
	if not k then return nil end
	return { chat = k, nick = nick };
end

-- The apush part of an enable, or nil for any other registration, or
-- false and the reason for one to refuse.
local function apush_of(form, origin)
	local is_apush = false;
	for _, var in ipairs(CLIENT_FIELDS) do
		if field(form, var) then is_apush = true; break end
	end
	if not is_apush then return nil end
	local reg = {
		account = origin.username .. "@" .. (idna.to_ascii(origin.host) or origin.host):lower();
		resource = origin.resource;
		sealed = field(form, "apushSealed") == "1" or field(form, "apushSealed") == "true";
		read = field(form, "apushRead") == "1" or field(form, "apushRead") == "true";
		nick_mentions = field(form, "apushNickMentions") == "1" or field(form, "apushNickMentions") == "true";
		muted = list(form, "apushMuted", parse_muted);
		mentions = list(form, "apushMentionsOnly", parse_room_nick);
		quiet = list(form, "apushQuiet", parse_room_nick);
	};
	reg.account = key(reg.account);
	local k = field(form, "apushEncryptionPublicKey");
	if k then
		local raw = base64.decode(k);
		if not raw or #raw ~= 32 then return false, "apushEncryptionPublicKey is not a 32-byte X25519 key in base64" end
		if seal_lib.is_low_order(raw) then return false, "apushEncryptionPublicKey is a point of low order" end
		reg.key = k;
	end
	local calls = field(form, "apushCalls");
	if calls and calls ~= "only" and calls ~= "also" then
		return false, "apushCalls is only or also";
	end
	reg.calls = calls;
	return reg;
end

-- The publish-options as the App Server gets them: the registration's, less
-- every apush* field but apushTag (apushd's public path signs it into the
-- secret).
local function public_options(form)
	local out = st.stanza("x", { xmlns = xmlns_data, type = form.attr.type or "submit" });
	for f in form:childtags("field") do
		local var = f.attr.var or "";
		if var:sub(1, 5) ~= "apush" or var == "apushTag" then out:add_child(st.clone(f)) end
	end
	return out;
end

local function identifier_of(push_info)
	return push_info.jid .. "<" .. (push_info.node or "");
end

local cn_store = module:open_store("cloud_notify");
local sealed_seen; -- below
local phones = cache.new(10000); -- username -> { untl, list } (tell_phones)

-- An App Server that is a component of this server and is not connected now.
local function is_away_service(service)
	local h = prosody.hosts[service];
	local component = h and h.type == "component" and h.modules and h.modules.component;
	return component ~= nil and component ~= false and not component.connected;
end

-- This server's own push service: push.<domain> of one of its domains.
local function is_own_service(service)
	local domain = service:match("^push%.(.+)$");
	local h = domain and prosody.hosts[domain];
	return h ~= nil and (domain == host or h.type == "local");
end

module:hook("cloud_notify/registration", function (event)
	local origin, stanza, push_info = event.origin, event.stanza, event.push_info;
	local form = stanza.tags[1]:get_child("x", xmlns_data);
	local reg, err = apush_of(form, origin);
	if reg == nil then return end
	if reg == false and enabled then
		origin.log("info", "Refusing an apush push registration: %s", err);
		origin.send(st.error_reply(stanza, "modify", "bad-request", err));
		return false;
	end
	push_info.options = st.preserialize(public_options(form));
	if not reg then return end
	push_info.apush = reg;
	if sealed_seen then sealed_seen(reg.account, identifier_of(push_info), false) end
	phones:set(origin.username, nil);
	origin.log("info", "apush registration at %s (%d muted, %d mentions-only, %d quiet, key %s, calls %s, read %s)",
		push_info.jid, #reg.muted, #reg.mentions, #reg.quiet, reg.key and "yes" or "no",
		tostring(reg.calls), tostring(reg.read));
end, 10);

local function sessions_of(username)
	local u = host_sessions[username];
	return u and u.sessions or {};
end

-- The account's registrations as mod_cloud_notify stores them now
-- (identifier -> push_info), read each time: it says nothing when one goes
-- (push_max_devices), and only a read of a chat with pushes behind it asks.
local function registrations(username)
	return cn_store:get(username) or {};
end

-- A registration goes by mod_cloud_notify's own disable, which alone knows
-- what it has in memory. (One without a node takes its App Server's others along.)
local function drop_registration(username, push_info)
	local identifier = identifier_of(push_info);
	local session = { username = username, log = module._log };
	for _, s in pairs(sessions_of(username)) do
		if s.push_identifier == identifier then session = s; break end
	end
	-- the session, but for the reply
	local origin = setmetatable({ send = function (reply)
		if reply.attr.type == "error" then module:log("error", "apush: a registration of %s at %s is dropped in memory alone, the store is not written", username, push_info.jid) end
	end }, { __index = session, __newindex = session });
	module:fire_event("iq-set/self/" .. xmlns_push .. ":disable", { origin = origin,
		stanza = st.iq({ type = "set", id = "apush-drop" })
			:tag("disable", { xmlns = xmlns_push, jid = push_info.jid, node = push_info.node }):reset() });
end

-- A new password ends the account's other sessions (mod_c2s, at 200), and
-- before them their registrations, whoever's App Server they name: a lost
-- phone rings no more, not for what its session was still to get either. What
-- the client that changed it registered stays; changed by an administrator or
-- by a link there is no such client, and all go.
module:hook_global("user-password-changed", function (event)
	if event.host ~= host then return end
	local by = event.resource and sessions_of(event.username)[event.resource];
	local gone = {};
	for identifier, push_info in pairs(registrations(event.username)) do
		if not by or identifier ~= by.push_identifier
			and not (push_info.client_id and push_info.client_id == by.client_id)
			and not (push_info.resource and push_info.resource == by.resource) then
			gone[#gone + 1] = push_info;
		end
	end
	for _, push_info in ipairs(gone) do drop_registration(event.username, push_info) end
	if #gone > 0 then module:log("info", "apush: the password of %s changed, %d registrations of other sessions dropped", event.username, #gone) end
end, 300);

-- A deleted account's registrations: the storage is emptied by Prosody, but
-- mod_cloud_notify has them in memory until a restart, and whoever was given
-- the name would have had their messages told to the old one's phone.
module:hook_global("user-deleted", function (event)
	if event.host ~= host then return end
	for _, push_info in pairs(registrations(event.username)) do drop_registration(event.username, push_info) end
end, 300);

-- Off (apush_enabled = false; anotherim-server's APUSHD=0): push is
-- mod_cloud_notify's alone, for whatever App Server a client names; nothing
-- below this runs. What stays is what keeps the registrations: a
-- registration of ours is stored as ever, its apush fields kept from the
-- App Server (above), and none is pushed at this server's own address, where
-- another App Server may be that knows nothing of it. And nothing goes to a
-- component that is not connected.
if not enabled then
	module:hook("cloud_notify/push", function (event)
		local push_info = event.push_info;
		if is_away_service(push_info.jid) then
			event.reason = "apush: the push service is not connected";
		elseif push_info.apush and is_own_service(push_info.jid) then
			event.reason = "apush: off, and a registration of our own at this server's push service";
		else
			return;
		end
		module:log("debug", "%s: no push to %s", event.reason, identifier_of(push_info));
		return true;
	end, -10);
	module:log("info", "apush: off (apush_enabled = false), push is mod_cloud_notify's alone; the registrations are kept");
	do return end
end

-- An iPhone makes two registrations in one session, its alerts' and
-- PushKit's (apushCalls "only"). mod_cloud_notify keeps both, and takes the
-- last one for the session's: that stays the alerts', in whichever order
-- they came. PushKit's calls are call_siblings' below.
module:wrap_event("iq-set/self/" .. xmlns_push .. ":enable", function (handlers, name, event)
	local session = event.origin;
	local identifier, settings = session.push_identifier, session.push_settings;
	local ret = handlers(name, event);
	local new = session.push_settings;
	if settings and new ~= settings and new and new.apush and new.apush.calls == "only"
		and not (settings.apush and settings.apush.calls == "only") then
		session.push_identifier, session.push_settings = identifier, settings;
	end
	return ret;
end);

-- The registration's own name in this module's memory. mod_cloud_notify's
-- identifier names a phone's token alone, and two accounts of this server on
-- one phone share it.
local function registration_of(push_info)
	return push_info.apush.account .. " " .. identifier_of(push_info);
end

module:hook("account-disco-info", function (event)
	local reply = event.reply or event.stanza;
	reply:tag("feature", { var = FEATURE }):up();
	if sealed_window_s > 0 then reply:tag("feature", { var = SEALED_WAKE }):up() end
end);
module:add_feature(SEALED_SIGNALS);

---------------------------------------------------------------------------
-- Sessions
---------------------------------------------------------------------------

-- A session the client has not acknowledged a pushed stanza of (below):
-- away until it does.
local function is_away(session)
	local q = session.outgoing_stanza_queue;
	return session.apush_away_h ~= nil and q ~= nil and q:count_acked() < session.apush_away_h;
end

-- Online, not held for resumption, answering.
local function is_active(session)
	return session and not session.hibernating and not session.destroyed and not is_away(session);
end

-- The registration's own session, if there is one now.
local function session_of(username, identifier, push_info)
	local resource = push_info.apush and push_info.apush.resource;
	local by_resource;
	for r, s in pairs(sessions_of(username)) do
		if s.push_identifier == identifier then return s end
		if r == resource then by_resource = s end
	end
	return by_resource;
end

---------------------------------------------------------------------------
-- What a stanza is
---------------------------------------------------------------------------

local function own_carbon(msg, account)
	if key(msg.attr.from) ~= account then return msg, false end
	local received = msg:get_child("received", NS.carbons);
	local inner = received and received:find("{urn:xmpp:forward:0}forwarded/{jabber:client}message");
	if inner then return inner, false end
	if msg:get_child("sent", NS.carbons) then return msg, true end
	return msg, false;
end

-- A room's message for a member who has no session in the room, as the
-- group rooms (MUX) and ejabberd's MUC/Sub send it to the bare JID: a
-- message from the room with an event of the node of messages, the room's
-- groupchat message inside; or, for one that mentions the member (at MUX's
-- levels `all` and `mentions`), XEP-0452's notification with the message
-- forwarded in it. Opened only when it comes from a room's bare address (a
-- name before the @, no resource, and a service that is neither one of this
-- server's account hosts nor a pubsub service of its, whose items anyone
-- may write) and holds a message of that very room; the message's `to` is
-- the wrapper's. It should name its namespace, jabber:client; the one of
-- prosody-modules' mod_muc_mention_notifications names none, so it comes in
-- the wrapper's from another server and in no namespace from a room here,
-- and is taken as well. What the room said of it stays with the message:
-- apush_mention, XEP-0452's (filter takes it for a room the user knows).
-- Second: the wrapper is the sender's own copy (the push hint of kind own),
-- for which nothing is pushed.
local function room_event(msg)
	local t = msg.attr.type;
	if t == "error" or t == "groupchat" or t == "headline" then return nil end
	local node, service, resource = jid_split(msg.attr.from);
	if not node or resource then return nil end
	local h = prosody.hosts[service];
	if h and (h.type == "local" or (h.modules and h.modules.pubsub)) then return nil end
	local event = msg:get_child("event", NS.pubsub_event);
	local items = event and event:get_child("items");
	local holder = items and items.attr.node == NS.mucsub_messages and items:get_child("item");
	local notice = not holder and msg:get_child("mentions", NS.mmn);
	if notice then holder = notice:get_child("forwarded", NS.forward) end
	if not holder then return nil end
	for _, el in ipairs(holder.tags) do
		local ns = el.attr.xmlns;
		if el.name == "message" and (ns == nil or ns == "jabber:client" or ns == holder.attr.xmlns) then
			if el.attr.type ~= "groupchat" or key(el.attr.from) ~= key(msg.attr.from) then return nil end
			if notice and not select(3, jid_split(el.attr.from)) then return nil end
			-- as a stanza of the stream is: its namespace the default one
			local inner = st.clone(el);
			inner.attr.xmlns, inner.attr.to = nil, msg.attr.to;
			for _, c in ipairs(inner.tags) do
				if c.attr.xmlns == ns and c.name ~= "forwarded" then c.attr.xmlns = nil end
			end
			inner.apush_mention = notice and true or nil;
			local hint = msg:get_child("no-push", NS.hints);
			return inner, hint ~= nil and hint.attr.kind == "own";
		end
	end
	return nil;
end

local function is_album(msg) return child(msg, "file-sharing", NS.sfs) ~= nil end

-- Under OMEMO 2 only a payload with a body beside it is a message; under
-- OMEMO 0.3 any payload is.
local function has_content(msg)
	local body = msg:get_child_text("body");
	if body and body ~= "" then return true end
	if is_album(msg) then return true end
	local enc = msg:get_child("encrypted", NS.omemo_legacy);
	return enc ~= nil and enc:get_child("payload") ~= nil;
end

local function is_fastened_change(el)
	if el.name ~= "apply-to" or el.attr.xmlns ~= NS.fasten then return false end
	return child_any(el, "retract", NS_RETRACT) ~= nil or child_any(el, "moderated", NS_MODERATE) ~= nil;
end

-- Archived, but no new thing to see.
local function is_quiet_kind(msg)
	if child(msg, "attach-to", NS.attaching) and child(msg, "sources", NS.sfs) then return true end
	if child(msg, "replace", NS.correct) then return true end
	if child_any(msg, "retract", NS_RETRACT) or child_any(msg, "moderated", NS_MODERATE) then return true end
	if child(msg, "reactions", NS.reactions) then return true end
	for _, el in ipairs(msg.tags) do
		if is_fastened_change(el) then return true end
	end
	return false;
end

local function is_megolm(el)
	return el.name == "event" and el.attr.xmlns == NS.megolm and el.attr.type == "m.room.encrypted";
end

-- A message whose text the server cannot read, by the encryptions
-- another.im's apps know: OMEMO 0.3 with a payload, OMEMO 2, Megolm. (That
-- it says something, a body beside the last two, is has_content's.)
local function is_encrypted(msg)
	for _, el in ipairs(msg.tags) do
		if el.name == "encrypted" and (el.attr.xmlns == NS.omemo2 or el.attr.xmlns == NS.omemo_legacy and el:get_child("payload"))
			or is_megolm(el) then
			return true;
		end
	end
	return false;
end

-- What the sender of an encrypted message says in the clear: "1", somebody
-- is mentioned in it (never who); "0", nobody. Anything else is no word.
local function any_sign(msg)
	local el = child(msg, "mention", NS.hints);
	return el and el.attr.any;
end

local function is_caption(msg)
	if not child(msg, "attach-to", NS.attaching) then return false end
	for el in msg:childtags("fallback", NS.fallback) do
		if el.attr["for"] == NS.sfs then return true end
	end
	return false;
end

local function is_no_push(msg) return child(msg, "no-push", NS.hints) ~= nil end
local function is_silent(msg)
	return child(msg, "silent", NS.hints) ~= nil or child(msg, "no-notify", NS.xep0334) ~= nil;
end

local function is_muc_private(msg)
	if msg.attr.type == "groupchat" then return false end
	local _, _, res = jid_split(msg.attr.from);
	return res ~= nil and child(msg, "x", NS.muc_user) ~= nil;
end

-- The XEP-0461 reply's to: bare key and full JID.
local function reply_to(msg)
	local r = child(msg, "reply", NS.reply);
	local to = r and r.attr.to;
	if not to then return {} end
	local full = jid_prep(to);
	return { key(to), full and full:lower() or to:lower() };
end

local function may_concern(msg, account)
	if msg.attr.type == "groupchat" or is_muc_private(msg) then return true end
	for _, j in ipairs(reply_to(msg)) do if j == account then return true end end
	return false;
end

-- A room's private message is its own chat, room@service/nick.
local function chat_of(msg)
	if is_muc_private(msg) then
		local _, _, res = jid_split(msg.attr.from);
		return key(msg.attr.from) .. "/" .. res;
	end
	return key(msg.attr.from);
end

-- SEALED: the registration asked for sealed wakes.
-- What a stanza wakes the device for: "call", "message", "wake" (no
-- stanza: mod_cloud_notify's ping) or "skip"; and the message itself.
local function classify(stanza, account, sealed)
	if not stanza then return "wake" end
	if stanza.name ~= "message" then return "skip" end
	local msg, sent = own_carbon(stanza, account);
	if sent then return "skip", msg end
	local wrapped, own = room_event(msg);
	if wrapped then
		if own then return "skip", wrapped end
		msg = wrapped;
	end
	local t = msg.attr.type;
	if t == "error" or t == "headline" then return "skip", msg end
	-- no from, or none that is a JID (a carbon's inner message is not checked by Prosody)
	local from = key(msg.attr.from);
	if not from or from == account then return "skip", msg end
	if t ~= "groupchat" and child(msg, "propose", NS.jmi) then return "call", msg end
	if t == "groupchat" and msg:get_child("subject") and not msg:get_child_text("body") then return "skip", msg end
	if has_content(msg) and (not is_quiet_kind(msg) and (not is_no_push(msg) or may_concern(msg, account))
		-- also what is no push otherwise, a correction that adds a mention (filter)
		or sealed and t == "groupchat" and any_sign(msg) == "1" and is_encrypted(msg)) then
		return "message", msg;
	end
	return "skip", msg;
end

---------------------------------------------------------------------------
-- Mentions, muted chats
---------------------------------------------------------------------------

-- Our XEP-0421 occupant id in a room of this server's Prosody MUC (the
-- room's salt and our bare JID, as muc/occupant_id.lib.lua makes it); nil
-- for a room elsewhere.
local function occupant_id(room, account)
	local _, room_host = jid_split(room);
	local h = room_host and prosody.hosts[room_host];
	local muc = h and h.modules and h.modules.muc;
	if not (muc and muc.get_room_from_jid) then return nil end
	local ok, r = pcall(muc.get_room_from_jid, room);
	if not ok or not r or not r.get_salt then return nil end
	return base64.encode(hashes.hmac_sha256(account, r:get_salt()));
end

local function nicks_in(entries, room)
	local out = {};
	for _, e in ipairs(entries) do
		if e.chat == room and e.nick then out[#out + 1] = e.nick end
	end
	return out;
end

local function contains(t, v)
	for _, x in ipairs(t) do if x == v then return true end end
	return false;
end

local function names_us(uri, room, nicks, account)
	local address = uri:gsub("^xmpp:", ""):gsub("%?.*$", "");
	address = address:gsub("%%(%x%x)", function (h) return string.char(tonumber(h, 16)) end);
	local bare, res = address:match("^([^/]+)/(.+)$");
	if bare then return key(bare) == room and contains(nicks, res) end
	return key(address) == account;
end

local function is_modified(el)
	return el:get_child("noping", NS.mentions) ~= nil or el:get_child("noping") ~= nil
		or el:get_child("active", NS.mentions) ~= nil or el:get_child("active") ~= nil;
end

-- Our nick written as a whole word, caseless, outside links and code; the
-- legacy rule (apushNickMentions). Prosody's rooms' occupants are not read
-- here: the nick ends at no "." or "-" a letter or digit follows.
local function text_mentions(text, nick)
	if not text or text == "" or nick == "" then return false end
	text = text:gsub("```.-```", " "):gsub("`[^`\n]+`", " ")
		:gsub("%a[%w+.-]*://%S+", " "):gsub("www%.%S+", " "):gsub("xmpp:%S+", " "):gsub("mailto:%S+", " ");
	local lt, ln = text:lower(), nick:lower();
	local init = 1;
	while true do
		local s, e = lt:find(ln, init, true);
		if not s then return false end
		local before = s > 1 and lt:sub(s - 1, s - 1) or "";
		local after = lt:sub(e + 1, e + 1);
		local after2 = lt:sub(e + 2, e + 2);
		local word_before = before:match("[%w_\128-\255]") ~= nil;
		local word_after = after:match("[%w_\128-\255]") ~= nil;
		local joined = (after == "." or after == "-") and after2:match("[%w\128-\255]") ~= nil;
		if not word_before and not word_after and not joined then return true end
		init = s + 1;
	end
end

local function is_unreadable(msg)
	for _, el in ipairs(msg.tags) do
		if el.name == "encrypted" or is_megolm(el) or (el.name == "openpgp" and el.attr.xmlns == "urn:xmpp:openpgp:0")
			or (el.name == "x" and el.attr.xmlns == "jabber:x:encrypted") then
			return true;
		end
	end
	return false;
end

-- Our own message, from another device: under one of our nicks, or with our
-- occupant id (second, where it was looked for).
local function is_own(msg, room, nicks, account)
	local _, _, sender = jid_split(msg.attr.from);
	if sender and contains(nicks, sender) then return true end
	local oid = msg:get_child("occupant-id", NS.occupant_id);
	local ours = oid and oid.attr.id and occupant_id(room, account);
	return ours ~= nil and oid.attr.id == ours, ours;
end

local function mentions(msg, room, nicks, account, legacy)
	local own, ours = is_own(msg, room, nicks, account);
	if own then return false end
	if legacy and not is_unreadable(msg) then
		local body = msg:get_child_text("body");
		for _, n in ipairs(nicks) do
			if text_mentions(body, n) then return true end
		end
	end
	for el in msg:childtags("reference", NS.reference) do
		if el.attr.type == "mention" and el.attr.uri and names_us(el.attr.uri, room, nicks, account) then return true end
	end
	local r = child(msg, "reply", NS.reply);
	if r and r.attr.to and names_us(r.attr.to, room, nicks, account) then return true end
	local function our_occupant(id)
		if not id or id == "" then return false end
		ours = ours or occupant_id(room, account);
		return ours ~= nil and id == ours;
	end
	for el in msg:childtags("mention", NS.mentions) do
		if not is_modified(el) and (el.attr.mentions == NS.mentions .. "#channel"
			or (el.attr.jid and key(el.attr.jid) == account) or our_occupant(el.attr.occupantid)) then
			return true;
		end
	end
	local markup = child(msg, "markup", NS.markup);
	if markup then
		for span in markup:childtags("span") do
			for m in span:childtags("mention", NS.mentions) do
				local active = m.attr.active == "true" or m.attr.active == "1";
				if not active and (m.attr.type == NS.mentions .. "#channel"
					or (m.attr.type == NS.mentions .. "#occupant" and our_occupant(m.attr.target))) then
					return true;
				end
			end
		end
	end
	return false;
end

local function is_muted(chat, muted, now_s)
	for _, e in ipairs(muted) do
		if e.chat == chat and (not e.until_s or e.until_s > now_s) then return true end
	end
	return false;
end

local function is_quiet_chat(chat, reg)
	for _, e in ipairs(reg.quiet) do if e.chat == chat then return true end end
	return false;
end

local function not_quiet(msg, room, nicks, account)
	local hint = is_no_push(msg);
	if not hint and not is_caption(msg) then return "push" end
	local ours = { account };
	if room then for _, n in ipairs(nicks) do ours[#ours + 1] = (room .. "/" .. n):lower() end end
	for _, j in ipairs(reply_to(msg)) do
		if contains(ours, j) then return "push" end
	end
	return nil, hint and "the sender's no-push hint" or "a caption: its album or file was pushed";
end

-- The room's item in the user's bookmarks (XEP-0402), where mod_pep runs.
local function bookmark(username, room)
	local ok, item = pcall(function ()
		local pep = prosody.hosts[host].modules.pep;
		if not (pep and pep.get_pep_service) then return nil end
		local service = pep.get_pep_service(username);
		local ok, items = service:get_items(NS.bookmarks, true, room);
		return ok and items and items[room];
	end);
	return ok and item or nil;
end

-- The room said that it mentions us (a XEP-0452 notification), and the user
-- knows the room: it is on one of the registration's lists with their nick,
-- or in their bookmarks. Another's is a room's message as any.
local function is_forwarded_mention(msg, room, nicks, account)
	return msg.apush_mention == true and (#nicks > 0 or bookmark((jid_split(account)), room) ~= nil);
end

-- A mentions-only room's message with no mention the server can see:
-- "signed" or "unknown", a sealed wake (below), for a registration that asked
-- for them (apushSealed) and has a key, when it is encrypted and not our own.
local function sealed_verdict(reg, msg, room, nicks)
	if reg.sealed and reg.key and sealed_window_s > 0 and is_encrypted(msg) and not is_own(msg, room, nicks, reg.account) then
		local any = any_sign(msg);
		if any == "1" then return "signed" end
		if any ~= "0" and not is_no_push(msg) and not is_caption(msg) then return "unknown" end
	end
	return nil, "a mentions-only room, and no mention";
end

-- "push", "mention", "quiet", "signed", "unknown", or nil and why not.
local function filter(reg, msg)
	local chat = key(msg.attr.from);
	local now_s = os.time();
	local private = is_muc_private(msg);
	if not private and is_muted(chat, reg.muted, now_s) then return nil, "the chat is muted" end
	if msg.attr.type == "groupchat" then
		local only = nicks_in(reg.mentions, chat);
		local ours = nicks_in(reg.mentions, chat);
		for _, n in ipairs(nicks_in(reg.quiet, chat)) do ours[#ours + 1] = n end
		local change = is_quiet_kind(msg); -- signed (classify): a sealed wake or nothing
		if not change and (is_forwarded_mention(msg, chat, ours, reg.account)
			or mentions(msg, chat, ours, reg.account, reg.nick_mentions)) then return "mention" end
		if #only > 0 then return sealed_verdict(reg, msg, chat, only) end
		if change then return nil, "a change of a message already there" end
		local v, why = not_quiet(msg, chat, ours, reg.account);
		if v and is_quiet_chat(chat, reg) then return "quiet" end
		return v, why;
	end
	local room = private and chat or nil;
	local v, why = not_quiet(msg, room, room and nicks_in(reg.mentions, room) or {}, reg.account);
	if v and not private and is_quiet_chat(chat, reg) then return "quiet" end
	return v, why;
end

---------------------------------------------------------------------------
-- The user's activity: grace periods, counts, reads
---------------------------------------------------------------------------

local counts = cache.new(10000);    -- account\0chat -> { n = , last = message key }
local read_at = cache.new(10000);   -- account\0chat -> ms of the last read or write
local activity = cache.new(10000);  -- account\0chat -> { [resource] = ms }
local noticed = cache.new(20000);   -- account\0chat\0identifier -> true: a message pushed there since its read push

local function ck(a, b, c) return a .. "\0" .. b .. (c and ("\0" .. c) or "") end

local function bump(account, chat, mkey)
	local c = counts:get(ck(account, chat));
	if not c then c = { n = 1, last = mkey }
	elseif c.last ~= mkey then c = { n = c.n + 1, last = mkey } end
	counts:set(ck(account, chat), c);
	return c.n;
end

local function read_since(account, chat, at)
	local k = chat:match("^([^/]+)") or chat;
	local t = read_at:get(ck(account, k));
	return t ~= nil and t > at;
end

-- Milliseconds the chat's grace period still holds a push to resource's
-- registration: another resource of the account was in the chat, and is
-- still there and answering.
local function held_ms(username, account, chat, resource)
	local a = activity:get(ck(account, chat));
	if not a then return 0 end
	local now, held = now_ms(), 0;
	local sessions = sessions_of(username);
	for r, t in pairs(a) do
		if r ~= resource and t + grace_ms > now and is_active(sessions[r]) then
			held = math.max(held, t + grace_ms - now);
		end
	end
	return held;
end

---------------------------------------------------------------------------
-- The summary and the notification
---------------------------------------------------------------------------

local seal_cache = cache.new(10000);

local function has_box(key_b64)
	local c = seal_cache:get(key_b64);
	return c ~= nil and c.expires >= os.time();
end

-- Sealed to the device's key. The box key is kept 10 minutes per device
-- key (a fresh nonce per seal): making one is two X25519 in Lua, tens of
-- milliseconds in which Prosody does nothing else.
local function seal(key_b64, plain)
	local c = seal_cache:get(key_b64);
	if not has_box(key_b64) then
		c = { box = seal_lib.box_to(base64.decode(key_b64)), expires = os.time() + 600 };
		seal_cache:set(key_b64, c);
	end
	return seal_lib.seal_with(c.box, plain);
end

local collapse_secret;
local function collapse(account, chat)
	if not collapse_secret then
		-- the host's (no user: a name here would be an account's)
		local store = module:open_store("apush_state");
		local s = store:get(nil);
		if not (s and s.secret and #base64.decode(s.secret) == 32) then
			s = { secret = base64.encode(random.bytes(32)) };
			store:set(nil, s);
		end
		collapse_secret = base64.decode(s.secret);
	end
	local tag = hashes.hmac_sha256(collapse_secret, account .. "\0" .. chat):sub(1, 16);
	return (base64.encode(tag):gsub("+", "-"):gsub("/", "_"):gsub("=", ""));
end

-- What a sender chooses decides no push's shape, as in the ejabberd module:
-- apushd leaves out an envelope past 3072 characters. A name or a nick is
-- cut to NAME_MAX characters (one that is no UTF-8 is left out) and is one
-- line: control characters are spaces, marks of direction and characters of
-- no width left out; an id longer than ID_MAX bytes is left out. What still does not fit (a chat's
-- JID may have 3071 bytes, and JSON writes some characters as two) is
-- fitted's.
local NAME_MAX, ID_MAX = 128, 128;
local PLAIN_MAX = 3072 / 4 * 3 - 61; -- the bytes in 3072 characters of base64, less the box's own
local function shown(name)
	return name:gsub("[\0-\31\127]", " "):gsub("\xC2[\x80-\x9F]", " "):gsub("\xE2\x80[\xA8\xA9]", " ")
		:gsub("\xD8\x9C", ""):gsub("\xE2\x80[\x8B\x8E\x8F\xAA-\xAE]", ""):gsub("\xE2\x81[\xA0-\xAF]", "")
		:gsub("\xEF\xBB\xBF", ""):match("^ *(.-) *$");
end
local function capped(name)
	if not (name and utf8.len(name)) then return nil end
	name = shown(name);
	local n = utf8.len(name);
	if n == 0 then return nil end
	return n > NAME_MAX and name:sub(1, utf8.offset(name, NAME_MAX + 1) - 1) or name;
end
local function short_id(id)
	return id and #id <= ID_MAX and id or nil;
end

-- The summary to seal and its JSON, within PLAIN_MAX: without its claimed
-- name, name, nick and ids, one after the other, as far as needed; a wake when the chat
-- alone is too long.
local function fitted(summary)
	local plain = json.encode(summary);
	for _, f in ipairs { "claimed", "name", "nick", "archive_id", "id" } do
		if #plain <= PLAIN_MAX then return summary, plain end
		summary[f] = nil;
		plain = json.encode(summary);
	end
	if #plain <= PLAIN_MAX then return summary, plain end
	summary = { v = 2, kind = "wake", account = summary.account };
	return summary, json.encode(summary);
end

-- `name` is the contact list's name for the sender, or their bare address
-- (a long one loses the end of its local part, never the domain): apps show
-- it as it is. With no name in the list, the one the sender gives themselves
-- (XEP-0172) is `claimed`.
local function named(s, username, from, msg)
	local roster = rostermanager.load_roster(username, host);
	local item = roster and roster[jid_bare(from)];
	s.name = capped(item and item.name);
	if s.name then return s end
	s.name, s.claimed = shown(key(from)), capped(msg:get_child_text("nick", NS.nick));
	local node, domain = s.name:match("^([^@]+)@(.+)$");
	if node and (utf8.len(s.name) or 0) > NAME_MAX then
		local keep = math.max(0, NAME_MAX - 2 - utf8.len(domain));
		if utf8.len(node) > keep then node = node:sub(1, utf8.offset(node, keep + 1) - 1) end
		s.name = node .. "…@" .. domain;
	end
	return s;
end

-- The room's name in the user's bookmarks.
local function bookmark_name(username, room)
	local item = bookmark(username, room);
	local conf = item and item:get_child("conference", NS.bookmarks);
	local name = conf and conf.attr.name;
	if name and name ~= "" then return name end
end

local function archive_id(msg, account, chat)
	for sid in msg:childtags("stanza-id", NS.stanza_id) do
		local by = key(sid.attr.by);
		if by == account or by == chat then return sid.attr.id end
	end
end

-- One message, whichever way it comes: a room's by the stanza-id the room
-- gave it (another's may be a sender's own invention, the same on each).
local function message_key(msg)
	local room = msg.attr.type == "groupchat" and key(msg.attr.from);
	for sid in msg:childtags("stanza-id", NS.stanza_id) do
		if sid.attr.id and (not room or key(sid.attr.by) == room) then
			return "sid:" .. (room or "") .. "\0" .. sid.attr.id;
		end
	end
	if msg.attr.id then return (msg.attr.from or "") .. "\0" .. msg.attr.id end
	local same = st.clone(msg); -- to whichever device
	same.attr.to = nil;
	return "x:" .. hashes.sha256(tostring(same), true);
end

local function message_summary(username, account, msg, verdict)
	local chat = chat_of(msg);
	local s = { v = 2, kind = "message", account = account, chat = chat,
		count = bump(account, chat, message_key(msg)), t = now_ms() };
	if verdict == "mention" then s.mention = true end
	if verdict == "quiet" then s.quiet, s.silent = true, true end
	if is_silent(msg) then s.silent = true end
	if msg.attr.type == "groupchat" or is_muc_private(msg) then
		local _, _, nick = jid_split(msg.attr.from);
		s.nick = capped(nick);
		s.name = capped(bookmark_name(username, key(msg.attr.from)));
	else
		named(s, username, msg.attr.from, msg);
	end
	s.id = short_id(msg.attr.id);
	s.archive_id = short_id(archive_id(msg, account, chat));
	return s;
end

-- A sealed wake's: the message that made it, and of a signed one the room,
-- which a phone that cannot decrypt it names. All are of one length, spaces
-- after the JSON (sealed_plain): the push service sees how long a box is, and
-- would know by it that somebody was mentioned. The room's name is cut to
-- fit, then the room left out; nil when even that is too long.
local SEALED_SIZE = 1024;
local function sealed_summary(username, account, msg, signed)
	local room = signed and chat_of(msg) or nil;
	local s = { v = 2, kind = "sealed", account = account, any = signed, chat = room,
		name = room and capped(bookmark_name(username, room)) or nil, id = short_id(msg.attr.id), t = now_ms() };
	while #json.encode(s) > SEALED_SIZE do
		if s.name then
			s.name = s.name:sub(1, utf8.offset(s.name, -1) - 1);
			if s.name == "" then s.name = nil end
		elseif s.chat then
			s.chat = nil;
		else
			return nil;
		end
	end
	return s;
end

local function sealed_plain(summary)
	local plain = json.encode(summary);
	return plain .. (" "):rep(SEALED_SIZE - #plain);
end

local function call_summary(username, account, msg)
	local propose = msg:get_child("propose", NS.jmi);
	local media, seen = {}, {};
	for d in propose:childtags("description", NS.rtp) do
		local m = d.attr.media;
		if (m == "audio" or m == "video") and not seen[m] then seen[m] = true; media[#media + 1] = m end
	end
	table.sort(media);
	return named({ v = 2, kind = "call", account = account, chat = key(msg.attr.from),
		id = short_id(propose.attr.id), media = array(media), t = now_ms() }, username, msg.attr.from, msg);
end

-- The form apushd gets: the summary sealed (not without a key: a
-- contentless push); the kind in the clear on every publish that is not a
-- message, key or no key (apushd 0.6 takes a publish without a field of
-- ours for a stock module's: a message if it has a body, else a wake-up
-- held with others); a message's collapse tag; and a placeholder
-- last-message-body for a message and for a call without a key: an apushd
-- before 0.6 makes a wake, which rings no phone, of a public publish with
-- neither an envelope nor a body (any without a body before 0.5.0).
local function notification_form(reg, summary)
	local form = st.stanza("x", { xmlns = xmlns_data, type = "submit" })
		:tag("field", { var = "FORM_TYPE" }):text_tag("value", "urn:xmpp:push:summary"):up();
	if reg.key then
		local plain;
		if summary.kind == "sealed" then plain = sealed_plain(summary) else summary, plain = fitted(summary) end
		form:add_child(text_field("apushEncrypted", base64.encode(seal(reg.key, plain))));
	end
	if summary.kind == "sealed" then
		-- a wake-up to an App Server that does not know the second field
		form:add_child(text_field("apushKind", "wake"));
		form:add_child(text_field("apushSealed", summary.any and "any" or "1"));
	elseif summary.kind ~= "message" then
		form:add_child(text_field("apushKind", summary.kind == "call" and "voip" or summary.kind));
	end
	if summary.kind == "message" then
		form:add_child(text_field("apushCollapse", collapse(summary.account, summary.chat)));
	end
	if summary.kind == "message" or (summary.kind == "call" and not reg.key) then
		form:add_child(text_field("last-message-body", "New message"));
	end
	return form;
end

---------------------------------------------------------------------------
-- Pushing
---------------------------------------------------------------------------

-- A push of our own (a trailing, deferred, read, call-end or unacknowledged
-- one) goes through mod_cloud_notify as its ping does, so its error
-- handling (push_max_errors) holds; the hook below puts this summary in.
local forced;
local function send_summary(username, identifier, push_info, summary)
	forced = summary;
	local ok, err = pcall(module.fire_event, module, "cloud-notify-ping",
		{ user = username, push_services = { [identifier] = push_info } });
	forced = nil;
	if not ok then module:log("error", "apush: a push to %s failed: %s", identifier, tostring(err)) end
end

local function note_pushed(account, chat, identifier)
	noticed:set(ck(account, chat, identifier), true);
end

-- Per registration and chat: the first message push goes now and opens a
-- window; the next ones in it are held, the latest sent when it closes.
local windows = {}; -- registration\0chat -> { account, held = { username, push_info, msg, at } }
local deferred = {}; -- registration\0chat -> { username, push_info, msg, at, timer }

local decide; -- below

local function close_window(wkey)
	local w = windows[wkey];
	windows[wkey] = nil;
	if w and w.held then
		local h = w.held;
		decide(h.username, h.push_info, h.msg, { trailing = true, at = h.at });
	end
end

-- A line in a room may be for a thousand phones of this server, and a box key
-- for each stops it for tens of milliseconds (seal): measured, the server
-- stood still for a minute. So a push that needs a new key goes at once only
-- when none was made just now; else it waits its turn, one key at a time and
-- KEY_GAP between them for the server's other work. What was read or
-- disabled meanwhile is not sent. A call never waits.
local takes_turn; -- (username, push_info, summary) -> true: it waits
do
	local KEY_GAP, WAITING_MAX = 0.05, 10000;
	local waiting, first, last = {}, 1, 0; -- first..last -> { username, identifier, summary }
	local of = {};                         -- account\0identifier -> how many wait: its next one goes behind them
	local is_running, is_turn = false, false;

	local function give(w)
		local push_info = registrations(w.username)[w.identifier];
		local reg, s = push_info and push_info.apush, w.summary;
		if not reg or is_active(session_of(w.username, w.identifier, push_info)) and s.kind ~= "callend"
			or s.kind == "message" and read_since(reg.account, s.chat, s.t) then
			return false;
		end
		local is_new = reg.key ~= nil and not has_box(reg.key);
		send_summary(w.username, w.identifier, push_info, s);
		return is_new;
	end

	local function next_ones()
		for _ = 1, 50 do
			if first > last then
				is_running, first, last = false, 1, 0;
				return nil;
			end
			local w = waiting[first];
			waiting[first], first = nil, first + 1;
			of[w.k] = of[w.k] > 1 and of[w.k] - 1 or nil;
			-- an error here would end the timer, and with it all that waits
			is_turn = true;
			local ok, made = pcall(give, w);
			is_turn = false;
			if not ok then module:log("error", "apush: a waiting push to %s failed: %s", w.identifier, tostring(made)) end
			if made then break end
		end
		return KEY_GAP;
	end

	function takes_turn(username, push_info, summary)
		local reg = push_info.apush;
		if is_turn or not reg.key or summary.kind == "call" then return false end
		local identifier = identifier_of(push_info);
		local k = ck(reg.account, identifier);
		if not of[k] then
			if has_box(reg.key) then return false end
			if not is_running then
				is_running = true;
				module:add_timer(KEY_GAP, next_ones);
				return false;
			end
		end
		if last - first + 1 >= WAITING_MAX then
			module:log("warn", "apush: a push to %s is lost: %d wait for their keys", identifier, WAITING_MAX);
			return true;
		end
		last = last + 1;
		waiting[last] = { k = k, username = username, identifier = identifier, summary = summary };
		of[k] = (of[k] or 0) + 1;
		return true;
	end
end

-- A push whose App Server is a component of this server and is not
-- connected now (apushd restarting, or not up yet at a start of the whole
-- deployment): published, it would be bounced and lost. Held instead, as
-- the ejabberd module does: a registration's latest message of each chat,
-- decided again when the service is back (so gone when the chat was read or
-- the app opened) or dropped once older than apush_deferred_max; and a call,
-- by its id, for a minute, unless it ended. Any other push is lost. At most
-- AWAY_MAX are held; when the service is back they go AWAY_BATCH every
-- AWAY_POLL seconds, calls first, then the oldest: a seal for a device new
-- to seal_cache takes tens of milliseconds.
local AWAY_POLL, AWAY_BATCH, AWAY_MAX, CALL_HOLD_MS = 0.5, 5, 1000, 60000;
local HELD_AWAY = "the push service is not connected: held";
local held_away, held_away_n = {}, 0; -- registration\0chat or \0call\0id -> { username, identifier, msg, at, call = the call's id }

local function unhold(hkey)
	if held_away[hkey] then
		held_away[hkey] = nil;
		held_away_n = held_away_n - 1;
	end
end

local release; -- below
local is_polling = false; -- look_away's one timer runs

local function look_away()
	local now, due = now_ms(), {};
	for hkey, h in pairs(held_away) do
		if now - h.at > (h.call and CALL_HOLD_MS or deferred_max_ms) then
			unhold(hkey);
		elseif not is_away_service(h.service) then
			due[#due + 1] = hkey;
		end
	end
	table.sort(due, function (a, b)
		local x, y = held_away[a], held_away[b];
		if (x.call ~= nil) ~= (y.call ~= nil) then return x.call ~= nil end
		return x.at < y.at;
	end);
	for i = 1, math.min(#due, AWAY_BATCH) do
		local h = held_away[due[i]];
		unhold(due[i]);
		-- an error here would end the timer, and with it all that is held
		local ok, err = pcall(release, h);
		if not ok then module:log("error", "apush: a held push to %s failed: %s", h.identifier, tostring(err)) end
	end
	is_polling = held_away_n > 0;
	return is_polling and AWAY_POLL or nil;
end

-- nil and why, as decide says it.
local function hold_away(hkey, h)
	if not held_away[hkey] then
		if held_away_n >= AWAY_MAX then
			module:log("warn", "apush: %s is not connected and %d pushes are held: one is lost", h.service, held_away_n);
			return nil, "the push service is not connected: lost, too many are held";
		end
		held_away_n = held_away_n + 1;
		if not is_polling then
			is_polling = true;
			module:log("info", "apush: %s is not connected: pushes are held", h.service);
			module:add_timer(AWAY_POLL, look_away);
		end
	end
	held_away[hkey] = h;
	return nil, HELD_AWAY;
end

-- The sealed wake. Whom an encrypted message mentions the server cannot
-- read, and a mentions-only room was silent for a phone whose app is closed.
-- A registration with apushSealed is woken for such a room's messages: the
-- app connects, decrypts, and rings if it is named. For one whose sender says
-- that somebody is mentioned at once. For one that says nothing of it
-- ("unknown") at once, and then one per apush_sealed_window for all its rooms
-- together, after SEALED_ROW wakes in a row one per SEALED_LONG, until a
-- window ends with nothing in it or the app is in use. All of a
-- registration's wakes are counted (brake): apushd drops what passes its own
-- limit without a word, so what is over it is held here and goes later as
-- one. The rules are the ejabberd module's.
--
-- A registration has one row for each of the two, while it is needed: the
-- unknown one's is its window, the signed one's is there while something is
-- held. Either holds the newest message of each room; what the
-- user has read since, or does not want any more, is found out when it would go.
local SEALED_ROW, SEALED_LONG, SEALED_MAX, SEALED_ACCOUNT_MAX = 10, 600, 10000, 20; -- rows: a host's, an account's
local sealed_rows, sealed_n = {}, 0; -- account -> { identifier\0any -> { username, identifier, account, resource, signed, held = { room -> { msg, at } }, wakes, turn, grace } }
local wakes_back = cache.new(10000); -- registration -> when (ms) all its wakes are back

local sealed_close; -- below

local function sealed_open(row, seconds, grace)
	local rows = sealed_rows[row.account] or {};
	sealed_rows[row.account] = rows;
	local rkey = ck(row.identifier, tostring(row.signed));
	if not rows[rkey] then sealed_n = sealed_n + 1 end
	rows[rkey] = row;
	local turn = {};
	row.turn, row.grace = turn, grace;
	module:add_timer(seconds, function ()
		if row.turn == turn then sealed_close(row) end
	end);
end

-- A wake for the unknown one's: its window, longer after many in a row.
local function sealed_window(row)
	row.wakes = row.wakes + 1;
	sealed_open(row, row.wakes >= SEALED_ROW and math.max(SEALED_LONG, sealed_window_s) or sealed_window_s);
end

local function sealed_over(row)
	local rows = sealed_rows[row.account];
	row.turn = nil;
	rows[ck(row.identifier, tostring(row.signed))] = nil;
	if next(rows) == nil then sealed_rows[row.account] = nil end
	sealed_n = sealed_n - 1;
end

-- How long until an App Server that is away is looked for again: longer the
-- more wait, so that they go some ten a second when it is back.
local function sealed_away_s() return 1 + math.random() * sealed_n / 10 end

-- How many wakes a registration has at once, and the ms until one more: at
-- this server's own App Server, push.<domain> of one of its domains, or at
-- another, whose limit is lower. (apushd's 6 and 12 minutes, and five seconds
-- against a push that overtakes the one before.)
local function brake_measure(service)
	if is_own_service(service) then return 10, 365000 end
	return 5, 725000;
end

-- When all of the registration's wakes are back: now at the earliest, and
-- never further than a whole store away, whatever the clock did.
local function wakes_back_at(push_info)
	local now, burst, every = now_ms(), brake_measure(push_info.jid);
	local back = wakes_back:get(registration_of(push_info)) or now;
	if back > now + burst * every then
		back = now + burst * every;
		wakes_back:set(registration_of(push_info), back);
	end
	return math.max(back, now);
end

-- 0, or the ms until the registration has a wake for such a message; an
-- unknown one leaves the last half of them to the signed ones.
local function brake(push_info, signed)
	local burst, every = brake_measure(push_info.jid);
	return math.max(0, wakes_back_at(push_info) - now_ms() - ((signed and burst or math.floor(burst / 2)) - 1) * every);
end

local function send_sealed(row, push_info, msg)
	local summary = sealed_summary(row.username, row.account, msg, row.signed);
	if not summary then return end
	local _, every = brake_measure(push_info.jid);
	wakes_back:set(registration_of(push_info), wakes_back_at(push_info) + every);
	send_summary(row.username, row.identifier, push_info, summary);
end

-- A row's time has come: one wake for what it holds, for the newest message
-- that still wants one, by the registration as it is stored now.
function sealed_close(row)
	local lines = {};
	for _, line in pairs(row.held) do lines[#lines + 1] = line end
	table.sort(lines, function (a, b) return a.n > b.n end);
	local push_info = registrations(row.username)[row.identifier];
	local reg = push_info and push_info.apush;
	if not lines[1] or not reg or is_active(session_of(row.username, row.identifier, push_info)) then return sealed_over(row) end
	if is_away_service(push_info.jid) then return sealed_open(row, sealed_away_s()) end
	local wait = brake(push_info, row.signed);
	if wait > 0 then return sealed_open(row, wait / 1000) end
	local busy, busy_ms = {}, nil;
	for _, line in ipairs(lines) do
		local room = chat_of(line.msg);
		if not read_since(row.account, room, line.at) and filter(reg, line.msg) == (row.signed and "signed" or "unknown") then
			local ms = held_ms(row.username, row.account, room, reg.resource);
			if ms > 0 then
				busy[room], busy_ms = line, math.min(ms, busy_ms or ms);
			else
				if row.signed then
					sealed_over(row);
				else
					row.held = {};
					sealed_window(row);
				end
				return send_sealed(row, push_info, line.msg);
			end
		end
	end
	if not busy_ms then return sealed_over(row) end
	row.held = busy;
	sealed_open(row, busy_ms / 1000 + 0.05, true);
end

-- One message for the sealed wake: sent, or held for later. Nil and why, as
-- decide says it, and whether it was sent.
local batch; -- a queue's messages while it is gone through (one_wake)
local line_n = 0;
local function sealed_line(username, push_info, msg, at, signed, n)
	local reg, identifier = push_info.apush, identifier_of(push_info);
	if not n then
		line_n = line_n + 1;
		n = line_n;
	end
	if batch then
		batch[#batch + 1] = { username, push_info, msg, at, signed, n };
		return nil, "a sealed wake, one for the queue";
	end
	local room, line = chat_of(msg), { msg = msg, at = at, n = n };
	local rows = sealed_rows[reg.account];
	local row = rows and rows[ck(identifier, tostring(signed))];
	local busy_ms = held_ms(username, reg.account, room, reg.resource);
	local function hold()
		local older = row.held[room];
		if not older or older.n < n then row.held[room] = line end
		return nil, "a sealed wake, held";
	end
	-- a row that waits for a room the user is in on another device holds no other room's line
	if row and not (row.grace and busy_ms == 0) then return hold() end
	local wait = busy_ms > 0 and busy_ms / 1000 + 0.05
		or is_away_service(push_info.jid) and sealed_away_s()
		or brake(push_info, signed) / 1000;
	if not row then
		if (wait > 0 or not signed) and (sealed_n >= SEALED_MAX or rows and it.count(pairs(rows)) >= SEALED_ACCOUNT_MAX) then
			return nil, "a sealed wake, lost: too many windows";
		end
		row = { username = username, identifier = identifier, account = reg.account, resource = reg.resource, signed = signed, held = {}, wakes = 0 };
	end
	if wait > 0 then
		sealed_open(row, wait, busy_ms > 0);
		return hold();
	end
	row.held[room] = nil; -- an older one: this stands for it
	if not signed then sealed_window(row) end
	send_sealed(row, push_info, msg);
	return nil, "a sealed wake, sent", true;
end

-- A session's queue gone through by F: of all its messages one sealed wake at
-- most, for the newest signed one or else the newest, and none beside a push
-- the user hears of. The others are let go only once a wake has gone, which
-- stands for them: a line that is held may be dropped, its room read, and then
-- it stands for nothing. So all are held then, as those of a room the user is
-- in on another device always are.
local function one_wake(f, ...)
	if batch then return f(...) end
	batch = {};
	local r = table.pack(pcall(f, ...));
	local lines = batch;
	batch = nil;
	table.sort(lines, function (a, b)
		if a[5] ~= b[5] then return a[5] end
		return a[6] > b[6];
	end);
	local told = lines; -- registration -> a push went: a loud one (decide), or the wake
	for _, line in ipairs(lines) do
		local push_info = line[2];
		local reg, registration = push_info.apush, registration_of(push_info);
		local busy = held_ms(line[1], reg.account, chat_of(line[3]), reg.resource) > 0;
		if busy or not told[registration] then
			local _, _, sent = sealed_line(table.unpack(line, 1, 6));
			told[registration] = told[registration] or sent;
		end
	end
	if not r[1] then error(r[2], 0) end
	return table.unpack(r, 2, r.n);
end

-- Push disabled: what was held for the registration goes with it.
module:wrap_event("iq-set/self/" .. xmlns_push .. ":disable", function (handlers, name, event)
	local ret = handlers(name, event);
	local username = event.origin.username;
	if username then phones:set(username, nil) end
	local account = username and key(username .. "@" .. host);
	local regs = account and sealed_rows[account] and registrations(username);
	for _, row in pairs(regs and sealed_rows[account] or {}) do
		if not regs[row.identifier] then sealed_over(row) end
	end
	return ret;
end);

-- The registration's phone is connected: it fetches what its wakes were held
-- for. In use (XEP-0352), its windows are over too: merely connecting does
-- not end them, since every wake makes it connect.
function sealed_seen(account, identifier, in_use)
	for _, row in pairs(sealed_rows[account] or {}) do
		if row.identifier == identifier then
			row.held = {};
			if in_use then sealed_over(row) end
		end
	end
end

local function open_window(wkey, account)
	if window_s <= 0 then return end
	windows[wkey] = { account = account };
	module:add_timer(window_s, function () close_window(wkey) end);
end

local function defer(username, push_info, msg, chat, ms, at)
	local identifier = identifier_of(push_info);
	local dkey = ck(registration_of(push_info), chat);
	local d = deferred[dkey];
	deferred[dkey] = { username = username, push_info = push_info, msg = msg, at = at };
	if d then return end -- its timer is set
	module:add_timer(ms / 1000 + 0.05, function ()
		local cur = deferred[dkey];
		deferred[dkey] = nil;
		if not cur then return end
		-- (a second more: a line just after the typing waits all of the grace period)
		if now_ms() - cur.at > deferred_max_ms + 1000 then
			module:log("debug", "apush: a deferred push for %s went stale", identifier);
			return;
		end
		decide(cur.username, cur.push_info, cur.msg, { deferred = true, at = cur.at });
	end);
end

-- The verdict for one message to one registration: a summary to push now,
-- or nil (dropped or held for later). opts: trailing, deferred, at.
function decide(username, push_info, msg, opts)
	opts = opts or {};
	local reg = push_info.apush;
	local identifier = identifier_of(push_info);
	local account = reg.account;
	local chat = chat_of(msg);
	local at = opts.at or now_ms();
	local mkey = message_key(msg);
	if read_since(account, chat, at) then
		return nil, "read or written on a device of the account since it came";
	end
	if opts.trailing or opts.deferred then
		-- its own session took it meanwhile
		if is_active(session_of(username, identifier, push_info)) then return nil, "its session is active again" end
	end
	local verdict, why = filter(reg, msg);
	if not verdict then return nil, why end
	if verdict == "signed" or verdict == "unknown" then
		return sealed_line(username, push_info, msg, at, verdict == "signed");
	end
	local wkey = ck(registration_of(push_info), chat);
	unhold(wkey); -- an older one: this stands for it
	local held = held_ms(username, account, chat, reg.resource);
	if held > 0 then
		bump(account, chat, mkey);
		defer(username, push_info, msg, chat, held, at);
		return nil, "the chat's grace period: deferred";
	end
	local w = windows[wkey];
	if is_away_service(push_info.jid) then
		bump(account, chat, mkey);
		if w then w.held = nil end
		deferred[wkey] = nil; -- as an older one waiting elsewhere
		return hold_away(wkey, { username = username, identifier = identifier, service = push_info.jid, msg = msg, at = at });
	end
	if w and not opts.trailing and verdict ~= "mention" then
		bump(account, chat, mkey);
		w.held = { username = username, push_info = push_info, msg = msg, at = at };
		return nil, "held for the window's trailing push";
	end
	if batch then batch[registration_of(push_info)] = true end -- it goes now: one put off may never go
	local summary = message_summary(username, account, msg, verdict);
	if w and verdict == "mention" then w.held = nil end
	if not w and not opts.trailing then open_window(wkey, account) end
	note_pushed(account, chat, identifier);
	if opts.trailing or opts.deferred then
		send_summary(username, identifier, push_info, summary);
		return nil, "sent";
	end
	return summary;
end

-- Calls pushed, for their call-end push: account\0call id -> { caller, at, regs = { identifier -> push_info } }
local calls = cache.new(1000);

-- A push held for its service, which is back: to the registration as it is
-- stored now, if it is.
function release(h)
	local push_info = registrations(h.username)[h.identifier];
	local reg = push_info and push_info.apush;
	if not reg then return end
	if not h.call then
		decide(h.username, push_info, h.msg, { deferred = true, at = h.at });
		return;
	end
	local c = calls:get(ck(reg.account, h.call));
	if not c or is_active(session_of(h.username, h.identifier, push_info)) then return end
	c.regs[h.identifier] = push_info;
	send_summary(h.username, h.identifier, push_info, call_summary(h.username, reg.account, h.msg));
end

-- Each message and call is decided once per registration, whichever path
-- brings it first: the session's queue (below), mod_cloud_notify's offline
-- or archive path, a session that does not acknowledge.
local seen = cache.new(20000); -- registration\0message key -> true

local own_lines = cache.new(10000); -- account\0room\0id -> true: what the account wrote into a room (on_user_message)

-- What a room sends back to its sender, from whichever device: by its id, or
-- the address the room gave one of the account's sessions (session.apush_rooms).
local function is_from_us(username, account, msg)
	local room = key(msg.attr.from);
	if not room then return false end
	if msg.attr.id and own_lines:get(ck(account, room, msg.attr.id)) then return true end
	for _, session in pairs(sessions_of(username)) do
		local entered = session.apush_rooms and session.apush_rooms[room];
		if entered and entered.as == msg.attr.from then return true end
	end
	return false;
end

-- at: when the stanza came (unix ms), where the caller knows.
local function verdict_for(username, push_info, stanza, at)
	local reg = push_info.apush;
	local kind, msg = classify(stanza, reg.account, reg.sealed);
	if kind == "skip" then return nil, "nothing to wake for" end
	if kind == "message" and msg.attr.type == "groupchat" and is_from_us(username, reg.account, msg) then
		return nil, "our own line";
	end
	local identifier = identifier_of(push_info);
	if kind == "call" or kind == "message" then
		local propose = kind == "call" and msg:get_child("propose", NS.jmi);
		local sk = ck(registration_of(push_info), propose and ("call:" .. tostring(propose.attr.id)) or message_key(msg));
		if seen:get(sk) then return nil, "decided already" end
		seen:set(sk, true);
	end
	if kind == "call" then
		if not reg.calls then return nil, "a call, and the registration takes no calls" end
		local s = call_summary(username, reg.account, msg);
		local is_away_now = is_away_service(push_info.jid);
		if s.id then
			local c = calls:get(ck(reg.account, s.id)) or { caller = s.chat, regs = {} };
			c.at = os.time();
			-- one held is not ringing yet: its end is only remembered
			if not is_away_now then c.regs[identifier] = push_info end
			calls:set(ck(reg.account, s.id), c);
		end
		if not is_away_now then
			if batch then batch[registration_of(push_info)] = true end
			return s;
		end
		if not s.id then return nil, "the push service is not connected: lost, a call without an id" end
		return hold_away(ck(registration_of(push_info), "call", s.id), { username = username, identifier = identifier,
			service = push_info.jid, msg = msg, at = at or now_ms(), call = s.id });
	end
	if reg.calls == "only" then return nil, "not a call, and the registration takes only calls" end
	if kind == "wake" then return { v = 2, kind = "wake", account = reg.account } end
	-- When it came: mod_smacks' own mark on a stanza it queued (from the
	-- account itself), else now. A <delay/> the sender or a gateway put
	-- there says when it was written, which is no arrival here. The mark
	-- is in whole seconds: the end of that second.
	local delay = not at and stanza:get_child("delay", NS.delay);
	if delay and key(delay.attr.from) == reg.account then
		local t = datetime.parse(delay.attr.stamp);
		if t then at = math.floor(t * 1000) + 999 end
	end
	return decide(username, push_info, msg, { at = at });
end

-- Prosody 13's mod_cloud_notify never drops a registration for its App
-- Server's errors: its handler expects a stanza and gets an error object. So
-- one that is refused for good (a dead token, no valid secret) is dropped
-- here. Not for a wait, nor for what a
-- server on the way answers when the App Server is not reached.
local published = cache.new(5000); -- a publish's id -> { username, push_info }
local REFUSED = { ["forbidden"] = true, ["item-not-found"] = true, ["not-acceptable"] = true, ["policy-violation"] = true };

hook("iq/host", function (event)
	local iq = event.stanza;
	local p = iq.attr.type == "error" and published:get(iq.attr.id);
	if not p or iq.attr.from ~= p.push_info.jid or not p.push_info.node then return end
	local error_type, condition = iq:get_error();
	if error_type == "wait" or not REFUSED[condition] then return end
	module:log("info", "apush: %s refused a push (%s), dropping the registration", iq.attr.from, condition);
	drop_registration(p.username, p.push_info);
end, 10);

hook("cloud_notify/push", function (event)
	local push_info = event.push_info;
	local reg = push_info and push_info.apush;
	if not reg then return end -- not ours: mod_cloud_notify's as it is
	local summary, why;
	if forced then
		summary = forced;
		if not reg.key and (summary.kind == "read" or summary.kind == "callend") then
			summary, why = nil, "a " .. summary.kind .. " push says nothing without a key";
		end
	elseif event.original_stanza == nil then
		summary = verdict_for(event.username, push_info, nil);
	elseif reg.calls == "only" and classify(event.original_stanza, reg.account) == "call"
		and is_active(session_of(event.username, identifier_of(push_info), push_info)) then
		-- iOS wants each PushKit push shown as a call; if the app does not
		-- acknowledge this one, call_siblings pushes it
		summary, why = nil, "a PushKit call, and the app is online";
	else
		summary, why = verdict_for(event.username, push_info, event.original_stanza);
	end
	if not summary then
		event.reason = "apush: " .. tostring(why);
		module:log("debug", "apush: no push to %s: %s", identifier_of(push_info), tostring(why));
		return true;
	end
	if takes_turn(event.username, push_info, summary) then
		event.reason = "apush: waits for its turn to be sealed";
		return true;
	end
	published:set(event.notification_stanza.attr.id, { username = event.username, push_info = push_info });
	local payload = event.notification_payload;
	payload:remove_children("x", xmlns_data);
	payload:add_child(notification_form(reg, summary));
	module:log("info", "apush: %s push to %s (%s)", summary.kind, push_info.jid,
		summary.chat and summary.kind ~= "sealed" and ("count " .. tostring(summary.count or "-")) or "");
end, -10, true); -- (failed: no push, not mod_cloud_notify's own, which may say more)

-- mod_cloud_notify holds a hibernated session with push for
-- push_max_hibernation_timeout (72 h) until its first push of something
-- important, then gives it smacks' own time from there; a push of ours is
-- that push.
local function first_push(session)
	if not session.hibernating or session.first_hibernated_push then return end
	session.first_hibernated_push = os.time();
	if session.hibernating_watchdog and session.original_smacks_callback and session.original_smacks_timeout then
		session.hibernating_watchdog:cancel();
		session.hibernating_watchdog = watchdog.new(session.original_smacks_timeout, session.original_smacks_callback);
	end
end

-- A call to a session that sleeps or does not acknowledge, for the PushKit
-- registration made in it beside its own.
local function call_siblings(session, stanza, at)
	for identifier, push_info in pairs(registrations(session.username)) do
		local reg = push_info.apush;
		if reg and reg.calls == "only" and reg.resource == session.resource and identifier ~= session.push_identifier
			and classify(stanza, reg.account) == "call" then
			local summary = verdict_for(session.username, push_info, stanza, at);
			if summary then send_summary(session.username, identifier, push_info, summary) end
		end
	end
end

-- A hibernated session's queue, and what is queued while it sleeps or does
-- not acknowledge: each stanza decided here, mod_cloud_notify pushing one
-- "important" stanza per batch only (its hook then finds each decided). At
-- the hibernation's start after mod_cloud_notify, whose hook decides the
-- first message and which keeps smacks' watchdog then.
local function on_queue(session, stanzas)
	local push_info = session.push_settings;
	if not (session.push_identifier and push_info and push_info.apush and stanzas) then return end
	for _, stanza in ipairs(stanzas) do
		if st.is_stanza(stanza) and stanza.name == "message" then
			local summary, why = verdict_for(session.username, push_info, stanza);
			if summary then
				send_summary(session.username, session.push_identifier, push_info, summary);
				if summary.kind == "message" or summary.kind == "call" then first_push(session) end
			elseif why ~= "nothing to wake for" and why ~= "decided already" then
				session.log("debug", "apush: no push for a queued stanza: %s", tostring(why));
			end
			if child(stanza, "propose", NS.jmi) then call_siblings(session, stanza) end
		end
	end
end
hook("smacks-hibernation-start", function (event) on_queue(event.origin, event.queue) end, -10);
module:wrap_event("smacks-hibernation-start", one_wake); -- mod_cloud_notify's look at the queue and ours
hook("smacks-hibernation-stanza-queued", function (event) on_queue(event.origin, { event.stanza }) end, 10);
hook("smacks-ack-delayed", function (event)
	one_wake(on_queue, event.origin, event.stanza and { event.stanza } or event.queue);
end, 10);

-- A room's message that reaches a session of the account, and the phones
-- whose session is over. mod_cloud_notify asks about those only for what
-- mod_mam archives, or when the account has no session at all; so a desktop
-- left on made their rooms silent. Two ways: a message to the bare address
-- for a member with no session in the room (room_event), which is
-- archived only where it asks for it (mod_muc_sub's, and a XEP-0452
-- notification of MUX 0.4); and the room's groupchat message to a session
-- that is in it, which never is. Both are decided as if they had come for the
-- phone alone, once, whichever way comes first (`seen`). A desktop that is
-- used holds or drops them as ever (the grace period, a read); one that
-- merely stands there does not. A sleeping phone's are in its queue.

do -- a block of its own: Lua allows a file 200 local names at a time

-- The account's registrations of ours, read again after PHONES_S or a
-- change: a room asks for each line and each account in it.
local PHONES_S = 30;
local function phones_of(username)
	local known, now = phones:get(username), os.time();
	if not known or known.untl <= now then
		known = { untl = now + PHONES_S, list = {} };
		for identifier, push_info in pairs(registrations(username)) do
			if push_info.apush then known.list[identifier] = push_info end
		end
		phones:set(username, known);
	end
	return known.list;
end

-- MSG for each phone without a session; WANTED(push_info), where given, is
-- asked for one that would be told.
local function tell_phones(username, msg, wanted)
	for identifier, push_info in pairs(phones_of(username)) do
		local session = session_of(username, identifier, push_info);
		if not (session and (session.push_identifier == identifier or is_active(session))) and (not wanted or wanted(push_info)) then
			local summary, why = verdict_for(username, push_info, msg, now_ms());
			if summary then
				send_summary(username, identifier, push_info, summary);
			else
				module:log("debug", "apush: no push to %s for a room's message: %s", identifier, tostring(why));
			end
		end
	end
end

-- After mod_blocklist and mod_mam, before the delivery. With no session at
-- all the message goes the offline way.
hook("message/bare", function (event)
	local msg = event.stanza;
	local username = jid_split(msg.attr.to);
	if username and host_sessions[username] and room_event(msg) then tell_phones(username, msg) end
end, -0.7);

-- An old line, sent at a join. A room sends its history and then its
-- subject (XEP-0045, 7.2.2): until that has come to the session any delay is
-- history, whoever it names (an Openfire's room names the author). Later
-- only the room's own: anybody may put another into a line of his.
-- session.apush_rooms: room -> { entering = its subject has not come, as =
-- the address the room says is the session's (status 110): what a session
-- asked for may be refused, and somebody else's.
hook("pre-presence/full", function (event)
	local origin, room, t = event.origin, key(event.stanza.attr.to), event.stanza.attr.type;
	if not room or origin.type ~= "c2s" then return end
	local rooms = origin.apush_rooms or {};
	if t == "unavailable" then
		rooms[room] = nil;
	elseif t == nil and child(event.stanza, "x", NS.muc) then
		rooms[room] = { entering = true, as = rooms[room] and rooms[room].as };
		origin.apush_rooms = rooms;
	end
end, 100);
hook("presence/full", function (event)
	local p = event.stanza;
	local username, _, resource = jid_split(p.attr.to);
	local session = username and sessions_of(username)[resource];
	local entered = session and session.apush_rooms and session.apush_rooms[key(p.attr.from) or ""];
	local x = entered and (p.attr.type == nil or p.attr.type == "unavailable") and child(p, "x", NS.muc_user);
	if not x then return end
	for status in x:childtags("status") do
		if status.attr.code == "110" then
			entered.as = p.attr.type == nil and p.attr.from or nil;
			return;
		end
	end
end, 10);
local function is_old_line(msg, room, is_entering)
	for delay in msg:childtags("delay", NS.delay) do
		local _, _, resource = jid_split(delay.attr.from);
		if is_entering or key(delay.attr.from) == room and not resource then return true end
	end
	return false;
end

-- A room the phone's app knows: on one of its lists, or in the bookmarks.
-- Another is one somebody looks into with another client, elsewhere.
local function is_known_room(username, reg, room)
	for _, entries in ipairs { reg.mentions, reg.quiet, reg.muted } do
		for _, e in ipairs(entries) do if e.chat == room then return true end end
	end
	return bookmark(username, room) ~= nil;
end

hook("message/full", function (event)
	local msg = event.stanza;
	if msg.attr.type ~= "groupchat" then return end
	local username, _, resource = jid_split(msg.attr.to);
	if not username or not host_sessions[username] then return end
	local session, room = sessions_of(username)[resource], key(msg.attr.from);
	local entered = room and session and session.apush_rooms and session.apush_rooms[room];
	if entered and entered.entering and msg:get_child("subject") and not msg:get_child("body") then entered.entering = nil end
	if next(phones_of(username)) == nil then return end
	if not room or not select(3, jid_split(msg.attr.from)) or is_old_line(msg, room, entered and entered.entering) then return end
	local kind;
	tell_phones(username, msg, function (push_info)
		local reg = push_info.apush;
		kind = classify(msg, reg.account, reg.sealed);
		return kind == "message" and filter(reg, msg) ~= nil and is_known_room(username, reg, room);
	end);
end, -0.7);

end

---------------------------------------------------------------------------
-- What the user does: reads, writes, typing, answers to calls
---------------------------------------------------------------------------

do -- a block of its own: Lua allows a file 200 local names at a time

-- One read push per chat to each registration that asked for it, was
-- pushed a message of the chat since its last read push, is another
-- resource's, and whose session is not active.
local function read_pushes(username, account, resource, chat)
	if not read_push then return end
	local t = now_ms();
	for identifier, push_info in pairs(registrations(username)) do
		local reg = push_info.apush;
		if reg and reg.read and reg.calls ~= "only" and reg.resource ~= resource
			and noticed:get(ck(account, chat, identifier))
			and not is_active(session_of(username, identifier, push_info)) then
			noticed:set(ck(account, chat, identifier), nil);
			send_summary(username, identifier, push_info, { v = 2, kind = "read", account = account, chat = chat, t = t });
		end
	end
end

-- The user read or wrote chat on resource: its count starts over, its
-- grace period starts there, the windows' trailing pushes go, and the
-- other devices' notices are withdrawn. A session without a resource is a
-- gateway's, in the user's name (XEP-0356: written or read in the other
-- network's own app): read is read, so all their devices' notices go, but
-- whether they are still at it is not known here, so no grace period starts.
local function note_activity(session, chat, read)
	local account = key(session.username .. "@" .. session.host);
	local k = ck(account, chat);
	if session.resource then
		local a = activity:get(k) or {};
		a[session.resource] = now_ms();
		activity:set(k, a);
	end
	session.apush_chat = chat;
	if not read then return end
	local had = counts:get(k) ~= nil;
	counts:set(k, nil);
	read_at:set(k, now_ms());
	for wkey, w in pairs(windows) do
		if w.account == account and wkey:sub(-#chat - 1) == "\0" .. chat then w.held = nil end
	end
	-- (held for up to an hour by the brake, longer than read_at may remember)
	for _, row in pairs(sealed_rows[account] or {}) do row.held[chat] = nil end
	if had then read_pushes(session.username, account, session.resource, chat) end
end

local function callend(username, account, id, caller, reason, by_resource)
	local c = calls:get(ck(account, id));
	if not c or (caller and c.caller ~= caller) then
		module:log("debug", "apush: no call-end push for %s's call %s: %s", account, id, c and "another caller" or "no call pushed");
		return;
	end
	calls:set(ck(account, id), nil);
	for identifier, push_info in pairs(c.regs) do
		local reg = push_info.apush;
		local s = session_of(username, identifier, push_info);
		if reg.resource ~= by_resource and not (reg.calls == "only" and is_active(s)) then
			send_summary(username, identifier, push_info,
				{ v = 2, kind = "callend", account = account, chat = c.caller, id = id, reason = reason, t = now_ms() });
		end
	end
end

local function jmi_answer(msg)
	for _, el in ipairs(msg.tags) do
		if el.attr.xmlns == NS.jmi and (el.name == "proceed" or el.name == "accept" or el.name == "reject") then
			return el.attr.id;
		end
	end
end

local function on_user_message(event)
	local origin, msg = event.origin, event.stanza;
	if origin.type ~= "c2s" or not origin.username then return end
	local to = msg.attr.to;
	local chat = to and key(to);
	local account = key(origin.username .. "@" .. origin.host);
	local id = jmi_answer(msg);
	if id then callend(origin.username, account, id, nil, "elsewhere", origin.resource) end
	if not chat or chat == account then return end
	local t = msg.attr.type;
	if t ~= "chat" and t ~= "groupchat" and t ~= "normal" and t ~= nil then return end
	if t == "groupchat" and msg.attr.id then own_lines:set(ck(account, chat, msg.attr.id), true) end
	if (has_content(msg) or child(msg, "displayed", NS.markers)) then
		note_activity(origin, chat, true);
	elseif child(msg, "composing", NS.chatstates) or child(msg, "paused", NS.chatstates)
		or child(msg, "active", NS.chatstates) or child(msg, "reactions", NS.reactions)
		or child(msg, "replace", NS.correct) or child_any(msg, "retract", NS_RETRACT) then
		note_activity(origin, chat, false);
	end
end
hook("pre-message/bare", on_user_message, 100);
hook("pre-message/full", on_user_message, 100);
hook("pre-message/host", on_user_message, 100);

-- A XEP-0490 read position: the chat its item names.
hook("pre-iq/bare", function (event)
	local origin, iq = event.origin, event.stanza;
	if origin.type ~= "c2s" or iq.attr.type ~= "set" then return end
	if iq.attr.to and jid_bare(iq.attr.to) ~= jid_bare(origin.full_jid) then return end
	local publish = iq:find("{http://jabber.org/protocol/pubsub}pubsub/publish");
	if not publish or publish.attr.node ~= NS.mds then return end
	for item in publish:childtags("item") do
		local chat = item.attr.id and key(item.attr.id);
		if chat then note_activity(origin, chat, true) end
	end
end, 100);

-- XEP-0352: an <active/> after <inactive/> is the user back in the chat
-- the session was last in.
hook("csi-client-active", function (event)
	local session = event.origin;
	if session.push_settings and session.push_settings.apush then
		sealed_seen(session.push_settings.apush.account, session.push_identifier, true);
	end
	if session.apush_csi == "inactive" and session.apush_chat then
		note_activity(session, session.apush_chat, false);
	end
	session.apush_csi = "active";
end);
module:hook("csi-client-inactive", function (event) event.origin.apush_csi = "inactive" end);

-- An incoming retract or finish of a call pushed: its end.
local function on_incoming(event)
	local msg = event.stanza;
	local username = jid_split(msg.attr.to);
	if not username then return end
	for _, el in ipairs(msg.tags) do
		if el.attr.xmlns == NS.jmi and (el.name == "retract" or el.name == "finish") and el.attr.id then
			local account = key(username .. "@" .. host);
			callend(username, account, el.attr.id, key(msg.attr.from),
				el.name == "retract" and "retracted" or "elsewhere", nil);
		end
	end
end
hook("message/bare", on_incoming, 100);
hook("message/full", on_incoming, 100);

end

---------------------------------------------------------------------------
-- A session that does not acknowledge (XEP-0198)
---------------------------------------------------------------------------
-- A phone's app the system froze keeps a connection that looks open; the
-- core mod_smacks fires smacks-ack-delayed once per <r/> (30 s), and
-- nothing for what is queued while that ack is owed. So a message (a call)
-- sent to a session with stream management and an apush registration that
-- the client has not acknowledged unacked_message (unacked_call) seconds
-- later is pushed, the session marked away until it acknowledges.

local function watch_unacked(stanza, session)
	if not (session.smacks and session.push_identifier and session.push_settings
		and session.push_settings.apush and st.is_stanza(stanza) and stanza.name == "message"
		and not session.hibernating) then
		return stanza;
	end
	local q = session.outgoing_stanza_queue;
	if not q then return stanza end
	local push_info = session.push_settings;
	local kind = classify(stanza, push_info.apush.account, push_info.apush.sealed);
	if kind ~= "message" and kind ~= "call" then return stanza end
	local delay = kind == "call" and unacked_call or unacked_message;
	if delay <= 0 then return stanza end
	local h, at = q:count_acked() + q:count_unacked(), now_ms();
	local copy = st.clone(stanza);
	module:add_timer(delay, function ()
		if session.destroyed or session.hibernating or not session.push_identifier then return end
		local sq = session.outgoing_stanza_queue;
		if not sq or sq:count_acked() >= h then return end
		session.apush_away_h = math.max(session.apush_away_h or 0, h);
		session.log("debug", "apush: stanza %d not acknowledged after %ds, pushing", h, delay);
		local summary = verdict_for(session.username, session.push_settings, copy, at);
		if summary then
			send_summary(session.username, session.push_identifier, session.push_settings, summary);
		end
		if kind == "call" then call_siblings(session, copy, at) end
	end);
	return stanza;
end

local function unacked_filter(stanza, session)
	local ok, ret = pcall(watch_unacked, stanza, session);
	if ok then return ret end
	module:log("error", "apush: a stanza sent is not watched: %s", tostring(ret));
	return stanza;
end

-- add_filter adds a filter once.
module:hook("resource-bind", function (event)
	filters.add_filter(event.session, "stanzas/out", unacked_filter, -1000);
end);
-- A resumed session has the new connection's filters, not its own.
module:hook("smacks-hibernation-end", function (event)
	local session = event.resumed;
	if not session then return end
	filters.add_filter(session, "stanzas/out", unacked_filter, -1000);
	if session.push_settings and session.push_settings.apush then
		sealed_seen(session.push_settings.apush.account, session.push_identifier, false);
	end
end);
for _, user in pairs(host_sessions) do
	for _, session in pairs(user.sessions or {}) do
		if session.type == "c2s" then filters.add_filter(session, "stanzas/out", unacked_filter, -1000) end
	end
end

function module.unload()
	for _, user in pairs(host_sessions) do
		for _, session in pairs(user.sessions or {}) do
			filters.remove_filter(session, "stanzas/out", unacked_filter);
		end
	end
end

module:log("info", "apush: ready (grace %ds, window %ds, unacked %ds/%ds, read pushes %s)",
	math.floor(grace_ms / 1000), window_s, unacked_message, unacked_call, tostring(read_push));
