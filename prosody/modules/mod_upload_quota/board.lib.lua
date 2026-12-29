-- Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
-- One limit on a person's files over several programs, as the ejabberd of
-- anotherim-server has it (ejabberd/modules/mod_account_quota/src/mod_account_quota_board.erl
-- says why so): each program publishes how many bytes it has of a person, and
-- each refuses by the same sum, room = limit - what the others published -
-- what it has itself.
--
--   <board>/limit/<name>         the person's own limit in bytes, or `none`
--   <board>/used/chat/<name>     ours
--   <board>/used/<other>/<name>  another program's (cloud: Nextcloud)
--
-- <name> is the address, its bytes in small hex digits. An entry is a symbolic
-- link whose target is the number, at most 16 digits. Nobody follows it: reading
-- where a link leads opens nothing, so that whoever has another program in hand
-- cannot make Prosody wait at a pipe. Anything else is not known, and counts
-- nothing.
--
-- Returns a function: board(DIR) is nil when DIR has no used/chat (there is
-- no other program), else a table of functions.
local lfs = require "lfs";
local prep = require "prosody.util.jid".prep;
local LONGEST = 240;   -- how long a name may be

local function name_of(address)
	return (address:gsub(".", function (c) return ("%02x"):format(c:byte()) end));
end

-- the address a name says, if this server spells it so
local function address_of(name)
	if #name % 2 ~= 0 or not name:find("^[0-9a-f]+$") then return end
	local address = name:gsub("..", function (x) return string.char(tonumber(x, 16)) end);
	if address:find("^[^@/]+@[^@/]+$") and prep(address) == address then return address end
end

-- where a link leads, which is not looked at; nil for none, false for anything else
local function content(file)
	local text, _, errno = lfs.symlinkattributes(file, "target");
	if not text and errno ~= 2 then return false end
	return text;
end

local function number(file)
	local text = content(file);
	if not text then return text end
	local n = #text <= 16 and text:find("^%d+$") and math.tointeger(tonumber(text));
	return n and n <= 2^53 and n or false;
end

return function (dir, most)
	most = most or 50000;   -- names a directory may have
	if lfs.attributes(dir .. "/used/chat", "mode") ~= "directory" then return end
	local board = { name_of = name_of, address_of = address_of, number = number };
	local chat, limits = dir .. "/used/chat/", dir .. "/limit/";

	-- all of a directory's names, or none: nil for an error, or far too many
	local function names(path)
		local list = {};
		local ok, iter, state = pcall(lfs.dir, path);
		if not ok then return end
		for name in iter, state do
			if #list >= most + 2 then return end   -- (. and .. are among them)
			list[#list + 1] = name;
		end
		table.sort(list);
		return list;
	end

	local function programs()
		local list = {};
		for _, name in ipairs(names(dir .. "/used") or {}) do
			if name ~= "chat" and name:find("^[a-z]+$") then list[#list + 1] = name end
		end
		return list;
	end

	-- { { program, bytes }, ... } of what the others have of ADDRESS, and
	-- their sum; nil when none has any
	function board.others(address)
		local list, sum, name = {}, 0, name_of(address);
		if #name > LONGEST then return end
		for _, program in ipairs(programs()) do
			local n = number(dir .. "/used/" .. program .. "/" .. name);
			if n ~= nil then list[#list + 1] = { program, n or 0 }; sum = sum + (n or 0) end
		end
		if list[1] then return list, sum end
	end

	-- whole or not at all, and only what changes
	local function write(path, name, text)
		if content(path .. name) == text then return end
		local fresh = path .. "." .. name;
		os.remove(fresh);
		local ok, err = lfs.link(text, fresh, true);
		if ok then ok, err = os.rename(fresh, path .. name) end
		if not ok then
			module:log("error", "Cannot write %s, for the other programs that keep people's files: %s", path .. name, err);
		end
	end

	-- ADDRESS has BYTES here. LIMIT: its own in bytes, math.huge for none at
	-- all, nil for the deployment's, false when it cannot be read (it stays)
	function board.publish(address, bytes, limit)
		if not board.others(address) then return end
		local name = name_of(address);
		write(chat, name, ("%d"):format(bytes));
		if limit then write(limits, name, limit == math.huge and "none" or ("%d"):format(limit));
		elseif limit == nil then os.remove(limits .. name) end
	end

	-- The names the others have, as a set; nil when not every one can be read
	local function all_theirs()
		local theirs, some = {}, programs();
		if not some[1] then return end   -- without any other program there would be no board: one that is gone is a fault
		for _, program in ipairs(some) do
			local list = names(dir .. "/used/" .. program);
			if not list then return end
			for _, name in ipairs(list) do theirs[name] = true end
		end
		return theirs;
	end

	-- The addresses of HOST whom the others have: ALL, or those alone whom we
	-- have told nothing of. Whom we have and they do not is taken away. When not
	-- every name of theirs can be read, nobody goes and nobody comes: ALL are
	-- those we have told of. Every minute, so what is known is told apart by the
	-- names as they are.
	local whole = true;
	function board.people(host, all)
		local function of_host(name)
			local address = address_of(name);
			return address and address:match("@(.*)$") == host and address;
		end
		local ours, list = {}, {};
		for _, name in ipairs(names(chat) or {}) do ours[name] = true end
		local theirs = all_theirs();
		if theirs then
			for _, path in ipairs { chat, limits } do
				for _, name in ipairs(names(path) or {}) do
					if not theirs[name] and of_host(name) then os.remove(path .. name) end
				end
			end
		elseif whole then
			module:log("error", "Not every name in %s/used can be read, or there are more than %d: until then nobody new is counted for the other programs",
				dir, most);
		end
		whole = theirs ~= nil;
		for name in pairs(theirs or ours) do
			local address = (all or not ours[name]) and of_host(name);
			if address then list[#list + 1] = address end
		end
		return list;
	end

	-- a round is over; the programs whose own last was a day ago are said, once
	local silent = {};
	function board.round(now)
		local f = io.open(chat .. "round", "w");
		if f then f:close() end
		for _, program in ipairs(programs()) do
			local path = dir .. "/used/" .. program;
			local last = lfs.symlinkattributes(path .. "/round", "modification") or lfs.attributes(path, "modification");
			local is = now - last > 86400;
			if is and not silent[program] then
				module:log("warn", "%s has not counted its files for a day: the room people have here is by its last numbers", program);
			end
			silent[program] = is;
		end
		return silent;
	end

	return board;
end
