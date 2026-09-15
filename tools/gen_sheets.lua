-- Texturizer - Copyright (c) 2026 KTM (abitofmoss). All Rights Reserved.
-- No redistribution or reuse of this code or assets without permission. See LICENSE.
-- Generates Sheets.lua and Atlases.lua: the browsable catalogue of Blizzard art.
--
--   luajit tools/gen_sheets.lua <listfile-withcapitals.csv> <UiTextureAtlas.csv> \
--                               <UiTextureAtlasMember.csv> <client build> [outdir]
--
-- The client build is the one you fetched the DB2s for -- the same string that
-- goes in wago.tools' ?build= -- and it is stamped into both generated headers.
-- It used to be a hardcoded literal, so every regenerate after the first would
-- have claimed to be 12.0.7.68453 no matter which patch it was really built
-- from. The header is the only record of the catalogue's provenance, so a wrong
-- one is worse than none. Shaped like a version so that passing the outdir here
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
-- Two things changed for 12.1:
--
-- The **atlas names** are now emitted, not counted and thrown away. They are the
-- useful unit of art; the sheet is just where it happens to live. Only the names
-- ship -- the rectangles come back from C_Texture.GetAtlasInfo at runtime, which
-- is smaller, always right, and survives Blizzard re-packing a sheet.
--
-- A sheet with **no name in the listfile** is now kept rather than dropped.
-- SetTexture takes a FileDataID perfectly well, so a missing path is a labelling
-- problem, not an existence problem. From 12.1 Blizzard no longer publishes new
-- interface texture filenames, so this is the case that grows.
--
-- Sources (both public, both versioned):
--   listfile   github.com/wowdev/wow-listfile   (community-listfile-withcapitals.csv)
--   DB2 tables wago.tools/db2/<Table>/csv?build=<client build>
--
-- Re-run it per patch. Sheets get added and, occasionally, renumbered.

local listPath, atlasPath, memberPath, clientBuild, outDir = ...
outDir = outDir or "."
assert(listPath and atlasPath and memberPath and clientBuild,
	"usage: gen_sheets.lua <listfile> <atlas> <member> <client build> [outdir]")
assert(clientBuild:match("^%d+%.%d+%.%d+%.%d+$"),
	("client build should look like 12.1.0.69214, got %q"):format(clientBuild))
outDir = outDir:gsub("[/\\]$", "")

-- Atlas names are joined into one string per sheet rather than shipped as 17,000
-- separate table entries: it is a third of the file size, it parses in a fraction
-- of the time, and searching it is one find() per sheet instead of one per name.
-- The separator has to be a byte no atlas name contains, and this is checked
-- below rather than assumed. Deliberately not a control character -- the
-- generated file stays readable, and '|' is WoW's own escape byte, so a name
-- that did contain one would be a display bug waiting to happen anyway.
local SEP = "|"

--------------------------------------------------------------------------------

-- Splits one CSV line. Quoted fields matter here: four atlas names contain a
-- space, so wago quotes them, and a naive split on commas keeps the quotes and
-- hands GetAtlasInfo a name the client has never heard of.
local function fields(line)
	line = line:gsub("\r$", "") -- the dumps arrive with CRLF
	local out, n, i, pos = {}, #line, 1, 1
	while pos <= n + 1 do
		local field
		if line:sub(pos, pos) == '"' then
			local buf, p = {}, pos + 1
			while p <= n do
				local c = line:sub(p, p)
				if c ~= '"' then
					buf[#buf + 1] = c
					p = p + 1
				elseif line:sub(p + 1, p + 1) == '"' then
					buf[#buf + 1] = '"' -- "" is one escaped quote
					p = p + 2
				else
					p = p + 1
					break
				end
			end
			field = table.concat(buf)
			local comma = line:find(",", p, true)
			pos = comma and comma + 1 or n + 2
		else
			local comma = line:find(",", pos, true)
			if comma then
				field, pos = line:sub(pos, comma - 1), comma + 1
			else
				field, pos = line:sub(pos), n + 2
			end
		end
		out[i] = field
		i = i + 1
	end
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
-- UiTextureAtlasMember: what art sits on each sheet, and what it's called.
--
-- The names are the point of this pass now. They used to be counted and dropped,
-- which meant the addon could only search the ~2,500 filenames rather than the
-- ~17,500 pieces of art on them -- and searching art is what anyone is actually
-- here to do.
--------------------------------------------------------------------------------

local names, counts, totalMembers, unnamedMembers, separatorHits = {}, {}, 0, 0, 0
do
	local f = assert(io.open(memberPath))
	local cols = header(f:read("*l"))
	local ATLAS, NAME = cols.UiTextureAtlasID, cols.CommittedName
	assert(ATLAS, "UiTextureAtlasMember is missing UiTextureAtlasID")
	assert(NAME, "UiTextureAtlasMember is missing CommittedName")
	for line in f:lines() do
		local r = fields(line)
		local file = sheetOf[tonumber(r[ATLAS]) or -1]
		if file then
			counts[file] = (counts[file] or 0) + 1
			totalMembers = totalMembers + 1
			local name = r[NAME] or ""
			if name == "" then
				-- An atlas row with no committed name can't be looked up by one,
				-- so it stays in the count and out of the name list.
				unnamedMembers = unnamedMembers + 1
			else
				if name:find(SEP, 1, true) then separatorHits = separatorHits + 1 end
				names[file] = names[file] or {}
				local list = names[file]
				list[#list + 1] = name
			end
		end
	end
	f:close()
end

-- The joined form is only unambiguous while this holds. Checked rather than
-- trusted: it is one comparison per patch against a silent corruption of every
-- name on an affected sheet.
assert(separatorHits == 0,
	("%d atlas name(s) contain %q, which is the separator -- pick another")
		:format(separatorHits, SEP))

--------------------------------------------------------------------------------
-- listfile: fileID -> path, for the sheets only.
--------------------------------------------------------------------------------

local paths, svg = {}, 0
do
	local f = assert(io.open(listPath))
	for line in f:lines() do
		local id, path = line:match("^(%d+);(.+)$")
		id = tonumber(id)
		if id and counts[id] then
			-- Drop the extension and use WoW's own separator. SetTexture wants
			-- neither the .blp nor a forward slash.
			--
			-- .svg is left on. 12.1 added SVG textures, which are addressed by
			-- their full filename, and the count is reported below: the day
			-- Blizzard ships vector art it turns up as a number that moved rather
			-- than passing unremarked. Same reasoning as the `missing` counter.
			if path:lower():match("%.svg$") then svg = svg + 1 end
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

-- What to call a sheet the listfile has no name for. Blizzard's atlas names are
-- consistently "area-thing-part", so the longest prefix its art agrees on says
-- what the sheet is for far better than a folder would -- and better than the
-- FileDataID, which is all there would otherwise be.
local UNNAMED_GROUP = "(unnamed)"

local function LabelFromAtlases(list)
	if not list or #list == 0 then return nil end
	local prefix = list[1]
	for i = 2, #list do
		local other, keep = list[i], 0
		for c = 1, math.min(#prefix, #other) do
			if prefix:sub(c, c):lower() ~= other:sub(c, c):lower() then break end
			keep = c
		end
		prefix = prefix:sub(1, keep)
		if prefix == "" then break end
	end
	-- Cut back to a separator so the label is whole words: "housing-decor" and
	-- not "housing-deco", which reads like a typo rather than a prefix.
	prefix = prefix:gsub("[^%-_]*$", ""):gsub("[%-_]+$", "")
	if #prefix >= 3 then return prefix end
	return list[1] -- nothing in common: one real name beats a truncated one
end

local sheets, unnamed = {}, 0
for file, count in pairs(counts) do
	local size = sheetSize[file] or { 0, 0 }
	local path = paths[file]
	local group
	if path then
		local folder = path:match("^Interface\\([^\\]+)\\")
		group = folder and canonical[folder:lower()] or "Interface"
	else
		-- In the DB2 but not the listfile. It is still a real file and
		-- SetTexture(id) still draws it, so it is still browsable.
		unnamed = unnamed + 1
		group = UNNAMED_GROUP
	end
	sheets[#sheets + 1] = {
		path = path or "", id = file, count = count,
		w = size[1], h = size[2], group = group,
		label = not path and LabelFromAtlases(names[file]) or nil,
	}
end

table.sort(sheets, function(a, b)
	if a.group ~= b.group then return a.group < b.group end
	if a.count ~= b.count then return a.count > b.count end
	if a.path ~= b.path then return a.path < b.path end
	return a.id < b.id -- unnamed sheets share the empty path
end)

--------------------------------------------------------------------------------

local function banner(out, what)
	out:write("-- Generated by tools/gen_sheets.lua -- do not edit by hand.\n--\n")
	out:write(what)
	out:write(("--\n-- Client build %s. Regenerate per patch: see tools/gen_sheets.lua.\n\n")
		:format(clientBuild))
	out:write("local _, ns = ...\n\n")
end

local out = assert(io.open(outDir .. "/Sheets.lua", "wb"))
banner(out, ([[
-- Every Blizzard texture file that has at least one atlas on it, which is a
-- workable definition of "sprite sheet". Derived from UiTextureAtlas and
-- UiTextureAtlasMember joined against the community listfile, so every path
-- here is one the client really has -- none of it is guessed.
--
-- %d sheets, %d pieces of art. %d sheet(s) have no name in the listfile and
-- carry an empty path: they are addressed by FileDataID and labelled from the
-- art on them.
]]):format(#sheets, totalMembers, unnamed))
-- One line per sheet inside a single long string, not 2,520 table constructors.
-- Everybody who has the addon installed pays for this file at login and hardly
-- anybody opens the browser in a given session: as a string it is 155KB until
-- the window first opens, as tables it was 572KB from the moment you log in.
-- Texturizer.lua splits it on first open, which takes about a millisecond.
--
-- The group isn't written. It only decides the order the rows come out in,
-- which the order of the lines already carries, and nothing at runtime read it.
out:write("-- path, art count, width, height, fileID[, label if unnamed] -- tab-separated\n")
out:write("ns.SHEET_DATA = [[\n")
for _, s in ipairs(sheets) do
	-- A long string has no escapes, so anything that would end it or split a
	-- line has to be refused here rather than corrupt the row it's in.
	for _, text in ipairs({ s.path, s.label or "" }) do
		assert(not text:find("[\t\r\n]") and not text:find("]]", 1, true),
			("can't write %q into the sheet list"):format(text))
	end
	local line = ("%s\t%d\t%d\t%d\t%d"):format(s.path, s.count, s.w, s.h, s.id)
	if s.label then line = line .. "\t" .. s.label end
	out:write(line, "\n")
end
out:write("]]\n")
out:close()

-- Atlas names, keyed by the sheet they sit on and joined with SEP. Only the
-- names: C_Texture.GetAtlasInfo hands back the rectangle at runtime, so shipping
-- coordinates would be bigger, no more accurate, and wrong the moment Blizzard
-- re-packs a sheet.
local withNames = 0
for _, s in ipairs(sheets) do
	if names[s.id] then withNames = withNames + 1 end
end

local atlasOut = assert(io.open(outDir .. "/Atlases.lua", "wb"))
banner(atlasOut, ([[
-- The name of every piece of art on every sheet, keyed by the sheet's
-- FileDataID and joined with %q. Names only -- ask C_Texture.GetAtlasInfo for
-- the rectangle, which is smaller here, always current, and survives Blizzard
-- re-packing a sheet.
--
-- %d names across %d of the %d sheets. %d atlas row(s) have no committed name
-- and cannot be looked up by one, so they are counted in Sheets.lua but absent
-- here -- which is why a sheet can have art and no entry below.
]]):format(SEP, totalMembers - unnamedMembers, withNames, #sheets, unnamedMembers))
atlasOut:write("ns.ATLASES = {\n")
for _, s in ipairs(sheets) do
	local list = names[s.id]
	if list then
		table.sort(list) -- reproducible, and the browse list is sorted anyway
		atlasOut:write(("\t[%d] = %q,\n"):format(s.id, table.concat(list, SEP)))
	end
end
atlasOut:write("}\n")
atlasOut:close()

--------------------------------------------------------------------------------

local groups = {}
for _, s in ipairs(sheets) do groups[s.group] = (groups[s.group] or 0) + 1 end
local names_ = {}
for g in pairs(groups) do names_[#names_ + 1] = g end
table.sort(names_, function(a, b) return groups[a] > groups[b] end)

io.write(("wrote %s/Sheets.lua: %d sheets, %d pieces of art across %d groups\n")
	:format(outDir, #sheets, totalMembers, #names_))
io.write(("wrote %s/Atlases.lua: %d names across %d sheets\n")
	:format(outDir, totalMembers - unnamedMembers, withNames))
-- Two numbers to watch per patch. From 12.1 Blizzard stopped publishing new
-- interface texture filenames, so `unnamed` is the one that says whether the
-- community listfile is keeping up; `svg` is the one that says whether the
-- vector art 12.1 made possible has actually started shipping.
io.write(("  %d sheet(s) unnamed in the listfile (kept, addressed by ID)\n"):format(unnamed))
io.write(("  %d atlas row(s) with no committed name\n"):format(unnamedMembers))
io.write(("  %d .svg sheet(s)\n"):format(svg))
io.write("  biggest groups:")
for i = 1, math.min(8, #names_) do io.write((" %s=%d"):format(names_[i], groups[names_[i]])) end
io.write("\n  busiest sheets:\n")
local busiest = {}
for _, s in ipairs(sheets) do busiest[#busiest + 1] = s end
table.sort(busiest, function(a, b) return a.count > b.count end)
for i = 1, math.min(10, #busiest) do
	local s = busiest[i]
	io.write(("    %5d art  %4dx%-4d  %s\n")
		:format(s.count, s.w, s.h, s.path ~= "" and s.path or ("#" .. s.id .. "  " .. (s.label or ""))))
end
