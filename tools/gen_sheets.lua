-- Texturizer - Copyright (c) 2026 KTM (abitofmoss). All Rights Reserved.
-- No redistribution or reuse of this code or assets without permission. See LICENSE.
-- Generates Sheets.lua: the browsable list of Blizzard sprite sheets.
--
--   luajit tools/gen_sheets.lua <listfile-withcapitals.csv> <UiTextureAtlas.csv> \
--                               <UiTextureAtlasMember.csv> <client build> [outfile]
--
-- The client build is the one you fetched the DB2s for -- the same string that
-- goes in wago.tools' ?build= -- and it is stamped into the generated header.
-- It used to be a hardcoded literal, so every regenerate after the first would
-- have claimed to be 12.0.7.68453 no matter which patch it was really built
-- from. The header is the only record of the catalogue's provenance, so a wrong
-- one is worse than none. Shaped like a version so that passing the outfile here
-- by mistake fails immediately rather than silently mislabelling the data.
--
-- Nothing here is hand-written, which is the point. The rule in KICKOFF is that a
-- guessed texture path isn't an error, it's an empty square — so the list is
-- derived from data rather than from memory:
--
--   UiTextureAtlasMember -> UiTextureAtlas -> FileDataID -> listfile -> path
--
-- A file that Blizzard has hung an atlas on is, by definition, a sprite sheet, so
-- that join is both the existence proof and the relevance filter in one. It also
-- yields how many pieces of art are on each sheet, which is the single most
-- useful thing to sort by: the 300-icon sheets are what you came here for.
--
-- Sources (both public, both versioned):
--   listfile   github.com/wowdev/wow-listfile   (community-listfile-withcapitals.csv)
--   DB2 tables wago.tools/db2/<Table>/csv?build=<client build>
--
-- Re-run it per patch. Sheets get added and, occasionally, renumbered.

local listPath, atlasPath, memberPath, clientBuild, outPath = ...
outPath = outPath or "Sheets.lua"
assert(listPath and atlasPath and memberPath and clientBuild,
	"usage: gen_sheets.lua <listfile> <atlas> <member> <client build> [out]")
assert(clientBuild:match("^%d+%.%d+%.%d+%.%d+$"),
	("client build should look like 12.1.0.69214, got %q"):format(clientBuild))

--------------------------------------------------------------------------------

local function fields(line)
	local out, i = {}, 1
	line = line:gsub("\r$", "") -- the dumps arrive with CRLF
	for field in (line .. ","):gmatch("([^,]*),") do out[i] = field; i = i + 1 end
	return out
end

-- Splits a CSV header into name -> column index, so the generator doesn't break
-- the next time wago reorders a column.
local function header(line)
	local cols = {}
	for i, name in ipairs(fields(line)) do cols[name] = i end
	return cols
end

--------------------------------------------------------------------------------
-- UiTextureAtlas: which file each atlas sheet is, and how big it is.
--------------------------------------------------------------------------------

local sheetOf, sheetSize = {}, {}
do
	local f = assert(io.open(atlasPath))
	local cols = header(f:read("*l"))
	local ID, FILE = cols.ID, cols.FileDataID
	local W, H = cols.AtlasWidth, cols.AtlasHeight
	assert(ID and FILE, "UiTextureAtlas is missing ID/FileDataID")
	for line in f:lines() do
		local r = fields(line)
		local id, file = tonumber(r[ID]), tonumber(r[FILE])
		if id and file and file > 0 then
			sheetOf[id] = file
			sheetSize[file] = { tonumber(r[W]) or 0, tonumber(r[H]) or 0 }
		end
	end
	f:close()
end

--------------------------------------------------------------------------------
-- UiTextureAtlasMember: how many pieces of art sit on each sheet.
--------------------------------------------------------------------------------

local counts, totalMembers = {}, 0
do
	local f = assert(io.open(memberPath))
	local cols = header(f:read("*l"))
	local ATLAS = cols.UiTextureAtlasID
	assert(ATLAS, "UiTextureAtlasMember is missing UiTextureAtlasID")
	for line in f:lines() do
		local r = fields(line)
		local file = sheetOf[tonumber(r[ATLAS]) or -1]
		if file then
			counts[file] = (counts[file] or 0) + 1
			totalMembers = totalMembers + 1
		end
	end
	f:close()
end

--------------------------------------------------------------------------------
-- listfile: fileID -> path, for the sheets only.
--------------------------------------------------------------------------------

local paths = {}
do
	local f = assert(io.open(listPath))
	for line in f:lines() do
		local id, path = line:match("^(%d+);(.+)$")
		id = tonumber(id)
		if id and counts[id] then
			-- Drop the extension and use WoW's own separator. SetTexture wants
			-- neither the .blp nor a forward slash.
			path = path:gsub("%.[Bb][Ll][Pp]$", ""):gsub("/", "\\")
			-- The listfile's capitalisation is best-effort, and a handful of
			-- paths arrive entirely lowercase. WoW doesn't care, since texture
			-- paths are case-insensitive, but the grouping below matches on the
			-- literal prefix and a list that reads "interface\..." looks broken.
			path = path:gsub("^[Ii][Nn][Tt][Ee][Rr][Ff][Aa][Cc][Ee]\\", "Interface\\")
			-- The listfile occasionally holds more than one name for a file;
			-- keep the shortest, which is reliably the real one rather than a
			-- variant with a suffix.
			if not paths[id] or #path < #paths[id] then paths[id] = path end
		end
	end
	f:close()
end

--------------------------------------------------------------------------------

-- Group by the folder under Interface\, which is how Blizzard's art is actually
-- organised and how anyone looking for it thinks. The same folder still turns up
-- under more than one spelling, so settle each on whichever the data uses most
-- rather than letting "Store" and "store" become two groups.
local spellings = {}
for file in pairs(counts) do
	local group = paths[file] and paths[file]:match("^Interface\\([^\\]+)\\")
	if group then
		local key = group:lower()
		spellings[key] = spellings[key] or {}
		spellings[key][group] = (spellings[key][group] or 0) + 1
	end
end

local canonical = {}
for key, seen in pairs(spellings) do
	local best, bestCount
	for spelling, n in pairs(seen) do
		-- Ties go to the lexicographically first, so the result doesn't depend
		-- on pairs() order and the generator stays reproducible.
		if not bestCount or n > bestCount or (n == bestCount and spelling < best) then
			best, bestCount = spelling, n
		end
	end
	canonical[key] = best
end

local sheets, missing = {}, 0
for file, count in pairs(counts) do
	if paths[file] then
		local size = sheetSize[file] or { 0, 0 }
		local group = paths[file]:match("^Interface\\([^\\]+)\\")
		sheets[#sheets + 1] = {
			path = paths[file], id = file, count = count,
			w = size[1], h = size[2],
			group = group and canonical[group:lower()] or "Interface",
		}
	else
		missing = missing + 1 -- in the DB2 but not the listfile: unnamed file
	end
end

table.sort(sheets, function(a, b)
	if a.group ~= b.group then return a.group < b.group end
	if a.count ~= b.count then return a.count > b.count end
	return a.path < b.path
end)

--------------------------------------------------------------------------------

local out = assert(io.open(outPath, "wb"))
out:write("-- Generated by tools/gen_sheets.lua -- do not edit by hand.\n")
out:write("--\n")
out:write("-- Every Blizzard texture file that has at least one atlas on it, which is a\n")
out:write("-- workable definition of \"sprite sheet\". Derived from UiTextureAtlas and\n")
out:write("-- UiTextureAtlasMember joined against the community listfile, so every path\n")
out:write("-- here is one the client really has -- none of it is guessed.\n")
out:write("--\n")
out:write(("-- %d sheets, %d pieces of art, client build %s.\n")
	:format(#sheets, totalMembers, clientBuild))
out:write("-- Regenerate per patch: see tools/gen_sheets.lua.\n\n")
out:write("local _, ns = ...\n\n")
out:write("-- { path, group, art count, width, height }\n")
out:write("ns.SHEETS = {\n")
for _, s in ipairs(sheets) do
	out:write(("\t{ %q, %q, %d, %d, %d },\n"):format(s.path, s.group, s.count, s.w, s.h))
end
out:write("}\n")
out:close()

--------------------------------------------------------------------------------

local groups = {}
for _, s in ipairs(sheets) do groups[s.group] = (groups[s.group] or 0) + 1 end
local names = {}
for g in pairs(groups) do names[#names + 1] = g end
table.sort(names, function(a, b) return groups[a] > groups[b] end)

io.write(("wrote %s: %d sheets, %d pieces of art across %d groups\n")
	:format(outPath, #sheets, totalMembers, #names))
if missing > 0 then
	io.write(("  %d sheets skipped: in the DB2 but unnamed in the listfile\n"):format(missing))
end
io.write("  biggest groups:")
for i = 1, math.min(8, #names) do io.write((" %s=%d"):format(names[i], groups[names[i]])) end
io.write("\n  busiest sheets:\n")
local busiest = {}
for _, s in ipairs(sheets) do busiest[#busiest + 1] = s end
table.sort(busiest, function(a, b) return a.count > b.count end)
for i = 1, math.min(10, #busiest) do
	local s = busiest[i]
	io.write(("    %5d art  %4dx%-4d  %s\n"):format(s.count, s.w, s.h, s.path))
end
