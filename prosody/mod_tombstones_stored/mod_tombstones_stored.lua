-- Copyright (C) 2026 Paavel A. SPDX-License-Identifier: MIT
-- Beside mod_tombstones of Prosody 13.0: a registration is checked against
-- the stored tombstones themselves. 13.0's module remembers "no tombstone"
-- from an account's own registration and does not forget it when the account
-- is deleted, so until a restart the name could be registered again. Fixed
-- in Prosody's trunk; this module goes with the first release that has it.
module:depends("tombstones");
module:log("info", "ready: a deleted name is refused at once");

local graveyard = module:open_store("tombstones", "map");

module:hook("user-registering", function (event)
	local tombstone, err = graveyard:get(nil, event.username);
	if not (tombstone or err) then return end
	event.allowed = false;
	event.error_type, event.error_condition = "cancel", "conflict";
	event.reason = err and "Try again later" or "This username was used before and cannot be registered again";
	return true;
end, 10);
