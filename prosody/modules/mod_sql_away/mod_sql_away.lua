-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- PostgreSQL away for a while, a restart of it say: what goes wrong in Prosody
-- 13.0 and LuaDBI 0.7.4 then.
-- * A login that it could not be asked about ended in "wrong password": the
--   authentication module and mod_sasl2_fast take a storage that does not answer
--   for an account, or a token, that is not there. A client asks for the password
--   again then, and may throw its token away. It is temporary-auth-failure.
-- * Prosody crashed (a segmentation fault) as it came back. util.sql drops a
--   dead connection and keeps its statements until there is a new one; LuaDBI's
--   statement, collected after its connection, writes to where that was. They are
--   closed while the connection is there.
-- * Each query tried to connect, twice, and LuaDBI loses about 15 KB at each that
--   fails. After one that failed the next is two seconds later, or as much later
--   as it took: Prosody does nothing else while it tries.
-- * A message that could not be written to the archive went on as if it had been:
--   whoever had it on the screen had it, his other devices and those who were not
--   in the room never. Its sender is told that it was not sent, and nobody gets it.
--   (For somebody signed out Prosody said so already.)
local st = require "prosody.util.stanza";
local monotonic = require "prosody.util.time".monotonic;
local methods = getmetatable(require "prosody.util.sasl".new("", { mechanisms = {} })).__index;

-- a connection's own functions, wrapped for as long as Prosody runs
local function watch(engine)
	engine.failures = 0;   -- queries that failed for good
	local transaction, connect, ondisconnect = engine.transaction, engine.connect, engine.ondisconnect;
	local again, why = 0, nil;
	function engine:connect()
		if self.conn then return true end
		local began = monotonic();
		if began < again then return nil, why end
		local ok, err = connect(self);
		if not ok then
			local now = monotonic();
			again, why = now + math.max(2, now - began), err;
		end
		return ok, err;
	end
	function engine:ondisconnect()
		for _, statement in pairs(self.prepared or {}) do pcall(statement.close, statement) end
		self.prepared = {};
		return ondisconnect(self);
	end
	function engine:transaction(...)
		local conn = self.conn;   -- luacheck: ignore 211/conn (held here, it is not collected before ondisconnect is through)
		local answer = table.pack(transaction(self, ...));
		if not answer[1] then self.failures = self.failures + 1 end
		return table.unpack(answer, 1, answer.n);
	end
end
local function failures()
	local n = 0;
	for _, engine in pairs(module:shared("/*/sql/connections")) do
		if not rawget(engine, "failures") then watch(engine) end
		n = n + engine.failures;
	end
	return n;
end
failures();

local undo = {};
function module.unload() for _, f in ipairs(undo) do f() end end

-- what the archives of this host could not take
local lost = 0;
local names = { [module:get_option_string("archive_store", "archive")] = true, [module:get_option_string("muc_log_store", "muc_log")] = true };
local archive = module:open_store((next(names)), "archive");
local store_methods = getmetatable(archive) and getmetatable(archive).__index;
if type(store_methods) == "table" and store_methods.append then
	local append = store_methods.append;   -- of all archives of this host
	function store_methods:append(...)
		local id, err = append(self, ...);
		if not id and err ~= "quota-limit" and names[self.store] then lost = lost + 1 end
		return id, err;
	end
	local ours = store_methods.append;
	undo[#undo + 1] = function () if store_methods.append == ours then store_methods.append = append end end;
end

local function has_words(stanza)
	if stanza:get_child("body") or stanza:get_child("encryption", "urn:xmpp:eme:0") then return true end
	for _, tag in ipairs(stanza.tags) do if tag.name == "encrypted" then return true end end
	return false;
end
local function refuse(origin, stanza, room)
	module:log("warn", "A message is refused, the archive%s does not take it", room and " of " .. room or "");
	origin.send(st.error_reply(stanza, "wait", "internal-server-error", "The server cannot keep this message now, send it again later", room));
end

if module:get_host_type() == "component" then
	-- a room's line: noted as it comes in, refused before anybody has it
	local sent, before;
	module:hook("muc-occupant-groupchat", function (event) sent = { origin = event.origin, from = event.from, stanza = event.stanza } end, 1000);
	module:hook("muc-broadcast-message", function () before = lost end, 1000);
	-- behind mod_muc_mam (0), before the room's own memory of its last lines (-1)
	module:hook("muc-add-history", function (event)
		if lost ~= before and sent and sent.stanza == event.stanza then return true end
	end, -0.6);
	-- before mod_muc_sub (-1)
	module:hook("muc-broadcast-message", function (event)
		local by = sent;
		sent = nil;
		if lost == before or not by or by.stanza ~= event.stanza or not has_words(event.stanza) then return end
		local back = st.clone(event.stanza);
		back.attr.from, back.attr.to = by.from, event.room.jid;
		refuse(by.origin, back, event.room.jid);
		return true;
	end, -0.6);
	return;
end

-- between two people: the sender's archive, then the other's. Behind mod_mam (0), before the carbons (-0.5)
for _, name in ipairs { "pre-message/bare", "pre-message/full", "message/bare", "message/full" } do
	local before;
	module:hook(name, function () before = lost end, 1000);
	module:hook(name, function (event)
		local stanza = event.stanza;
		if lost == before or stanza.attr.type == "error" or not has_words(stanza) then return end
		refuse(event.origin, stanza);
		return true;
	end, -0.1);
end

-- Every login of every kind (SASL, SASL2, a token) is util.sasl's process(), and
-- Prosody does one thing at a time: a query that failed meanwhile was this login's.
local process = methods.process;
local function ours(self, ...)
	local before = failures();
	local status, condition, text = process(self, ...);
	if status == "failure" and failures() ~= before then
		module:log("warn", "A login is told to come later: the database does not answer");
		return status, "temporary-auth-failure", "The server cannot check this now, try again later";
	end
	return status, condition, text;
end
methods.process = ours;
undo[#undo + 1] = function () if methods.process == ours then methods.process = process end end;
