-- Copyright (C) 2026 Paavel A. SPDX-License-Identifier: MIT
-- A number of bytes for people: `1 GiB`, `1.5 GiB`, `300 bytes`.
return function (bytes)
	for _, unit in ipairs { { 2^40, "TiB" }, { 2^30, "GiB" }, { 2^20, "MiB" }, { 2^10, "KiB" } } do
		if bytes >= unit[1] then return (("%.1f"):format(math.floor(bytes * 10 / unit[1]) / 10):gsub("%.0$", "")) .. " " .. unit[2] end
	end
	return ("%d bytes"):format(bytes);
end
