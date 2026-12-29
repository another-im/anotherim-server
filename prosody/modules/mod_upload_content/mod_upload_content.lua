-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- An upload service (a Component of Prosody's http_file_share) whose files'
-- content goes to a store: a file that is hollow here is not given out. And a
-- large file is read faster.
--
local dm = require "prosody.core.storagemanager".olddm;
local lfs = require "lfs";
local ENOENT = require "prosody.util.pposix".ENOENT;

local function path(slot)
	return dm.getpath(slot, module.host, "http_file_share", "bin");
end

-- A file whose content went to a store (UPLOAD_STORE=s3 of anotherim-server, docs/uploads.md) lies
-- here hollow, zeros but for its first page and a mark behind it: it is never
-- given out for content, whatever the settings say, on whatever port it is
-- asked. With upload_downloads = false (the store's program gives the files
-- out) none is, since one may be made hollow while it is read. HEAD and PUT are
-- answered as ever. The mark: components/s3uploads/proxy/files.go.
local PAGE, MARK = 4096, "\0hollow, in S3\0\1";
local downloads = module:get_option_boolean("upload_downloads", true);
-- Nor is one with the mark taken in: nobody could be given it.
-- false: hollow; nil: it cannot be told; a file that is not there is http_file_share's to answer
function is_content(slot)
	local name = path(slot);
	local f = io.open(name, "rb");
	if not f then
		local a, _, errno = lfs.attributes(name);
		return not a and errno == ENOENT or nil;
	end
	local at = f:seek("set", PAGE);
	local bytes, err = f:read(#MARK);
	f:close();
	if at ~= PAGE or err then return nil end
	return bytes ~= MARK;
end
-- Prosody reads 4096 bytes at once and waits about a millisecond in between: 35 s for 100 MiB, with this 5 s. Others
-- wait a few milliseconds more meanwhile, about 30 (3 before) with twenty uploads at once. For the body of a file alone, once its slot is found good (http_file_share says true
-- then, and has the rest come); a client's or a guest's own connection stays as it was, and this one is again after it.
local function read_more(request, answer)
	local conn = request.conn;
	if not (conn and conn.set_mode) then return end
	if answer == true and not request.read_before then
		request.read_before = conn.read_size or 4096;
		conn:set_mode(65536);
	elseif answer ~= true and request.read_before then
		conn:set_mode(request.read_before);
		request.read_before = nil;
	end
end

local share = module:depends("http_file_share");
-- before http_file_share's own handler (0) and behind mod_http's, which gives every answer its CORS headers (1)
for event in pairs(module:depends("http").apps.file_share or {}) do
	if event:match("^GET .*/%*$") then
		local base = #event:match("/.+$");
		module:hook_object_event(require "prosody.net.http.server", event, function (e)
			if e.request.method == "HEAD" then return end
			local slot = e.request.path:sub(base):match("^[^/]+");   -- as http_file_share takes it
			if downloads and (not slot or is_content(slot)) then return end
			e.response.headers.retry_after = "60";
			return 503;
		end, 0.5);
	elseif event:match("^PUT .*/%*$") then
		local base = #event:match("/.+$");
		module:hook_object_event(require "prosody.net.http.server", event, function (e)
			local at = e.request.path:sub(base);
			local answer = share.handle_upload(e, at);
			read_more(e.request, answer);
			local slot = at:match("^[^/]+");
			if answer ~= 201 or is_content(slot) ~= false then return answer end
			os.remove(path(slot));
			return 403;
		end, 0.5);
	end
end
