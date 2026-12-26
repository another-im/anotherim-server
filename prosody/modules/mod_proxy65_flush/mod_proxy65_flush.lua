-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- For mod_proxy65 on Prosody 13.0's epoll backend: a file's last block goes
-- on at once, not when the sender hangs up.
--
-- server.link reads 4096 bytes, pauses the reading side, writes, and resumes
-- it when the write is done. LuaSocket reads up to 8192 from the kernel and
-- keeps the rest; resume() waits for the kernel to have more, so what
-- LuaSocket holds waits for the next bytes, or for the end of the
-- connection. Here the reading side, resumed, is asked for that rest. The
-- place to fix it is interface:resume() in net/server_epoll.lua (offered
-- upstream); this module goes when it is.
module:set_global();

local server = require "prosody.net.server";
local link = server.link;

if server.get_backend() ~= "epoll" then
	module:log("warn", "does nothing: it is for the epoll network backend, and this is %s", server.get_backend());
	return;
end
module:log("info", "ready: a bytestream's last block goes on at once");

function server.link(from, to, read_size)
	link(from, to, read_size);
	function to:ondrain() -- luacheck: ignore 212/self
		if from.pausefor and from.conn and from.conn.dirty and from.conn:dirty() then
			from:pausefor(0);   -- then reads what is held
		else
			from:resume();
		end
	end
end

function module.unload()
	server.link = link;
end
