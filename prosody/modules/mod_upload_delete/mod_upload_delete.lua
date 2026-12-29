-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- Who uploaded a file deletes it, from any of their clients, by an IQ with
-- its URL, as proposed for XEP-0363 in https://github.com/xsf/xeps/pull/1584
-- (open: the text may still change). On an upload service: a Component of
-- Prosody's http_file_share.
if _VERSION < "Lua 5.3" then
	error("mod_upload_delete needs Lua 5.3 or later, and this Prosody runs on " .. _VERSION, 0);
end
local DELETE = "urn:xmpp:http:upload:delete:0";
local jid = require "prosody.util.jid";
local st = require "prosody.util.stanza";
local urldecode = require "prosody.util.http".urldecode;
local lfs = require "lfs";
local dm = require "prosody.core.storagemanager".olddm;
local files = module:require "files";
local path, there, store = files.path, files.there, files.store;
module:depends("http_file_share");

if module:get_option_string("http_file_share_base_url") then
	module:log("error", "does nothing: http_file_share_base_url keeps the files on another server");
	return;
end

-- the entry's slot, uploader, time for the URL of a file, "bad" for what is no URL,
-- nil for one of no file here
local function file_of(url)
	if not url or not url:match("^https?://[^/]+/") or url:find("%%%X") or url:find("%%%x%X") or url:find("%%.?$") then return "bad" end
	local slot = url:match("/([^/]+)/[^/]+$");
	if not slot or not slot:match("^[%w_-]+$") then return end
	local request, when, uploader = store:get(nil, slot);
	if not request or type(there(path(slot))) ~= "table" then return end
	local share = prosody.hosts[module.host].modules.http_file_share;
	-- (a client may have written the name's letters another way)
	if urldecode(share.get_url(slot, request.attr.filename)) ~= urldecode(url) then return end
	return slot, uploader, when;
end

module:hook("iq-set/host/" .. DELETE .. ":delete", function (event)
	local stanza, origin = event.stanza, event.origin;
	local slot, uploader, when = file_of(stanza.tags[1].attr.url);
	local asker = jid.bare(stanza.attr.from);
	if slot == "bad" then
		origin.send(st.error_reply(stanza, "modify", "bad-request", "Not the URL of a file"));
	elseif not slot then
		origin.send(st.error_reply(stanza, "cancel", "item-not-found"));
	elseif uploader ~= asker then
		origin.send(st.error_reply(stanza, "auth", "forbidden"));
	else
		if not files.remove(asker, { { slot, when } })[1] then
			origin.send(st.error_reply(stanza, "wait", "internal-server-error"));
		else
			module:log("info", "The upload %s is deleted, as %s asked", slot, asker);
			origin.send(st.reply(stanza));
		end
	end
	return true;
end);
module:add_feature(DELETE);
files.disown_deleted(function () end);

-- What bars the tokens of files deleted before a restart goes when they are dead
do
	local dir = path("x"):gsub("[^/]*$", "");
	local now, dead = os.time(), {};
	for name in (lfs.attributes(dir, "mode") == "directory" and lfs.dir or function () return function () end end)(dir) do
		local slot = name:match("^(.+)%.bin~$");
		slot = slot and dm.path_decode(slot);
		local a = slot and lfs.attributes(dir .. name);
		if a and a.mode == "directory" then
			local left = a.modification + files.DEAD - now;
			if left > 0 then module:add_timer(left, function () files.drop({ slot }) end) else dead[#dead + 1] = slot end
		end
	end
	local ok, why = files.drop(dead);
	if not ok then module:log("warn", "Entries of deleted files stay: %s", why) end
end
