-- Texturizer - Copyright (c) 2026 KTM (abitofmoss). All Rights Reserved.
-- No redistribution or reuse of this code or assets without permission. See LICENSE.
local ADDON, ns = ...

--------------------------------------------------------------------------------
-- Texturizer
--
-- Sprite sheets are the awkward part of using WoW's art from an addon: the file
-- is one big image, the icon you want is somewhere inside it, and nothing tells
-- you where. You end up guessing texture coordinates, reloading, and squinting.
--
-- This shows the sheet at size, splits it by a grid, and hands back the exact
-- code for whichever cell you click. The grid rarely lines up with the art on
-- the first try — the icons on Blizzard's sheets drift off any regular lattice —
-- so the crop can be nudged a fraction of a cell at a time until it frames the
-- icon properly.
--
-- Browse is the way in for most people: the sheet list is generated offline (see
-- tools/gen_sheets.lua) because nothing in the API can enumerate the client's
-- art. Typing a path, a file ID or an atlas name still works.
--
-- Since 12.1 the atlas *names* ship too, so the art on a sheet can be searched
-- and clicked directly instead of being guessed at through a grid. The grid is
-- still what you fall back to for the art Blizzard never named.
--------------------------------------------------------------------------------

local DEFAULT_PATH = "Interface\\Minimap\\ObjectIcons"

local SHEET = 380      -- how large the sheet is drawn
local HEADER = 96      -- title, Browse and the grid box (load-by-name moved out)
local FOOTER = 228     -- preview, crop controls, format buttons and the snippet

-- The magnified crop, and the fixed well it's centred in. The well keeps the
-- footer below it still; the crop itself is drawn at its own shape inside.
local PREVIEW = 96

-- The browse list is a panel down the side rather than something covering the
-- sheet, so it can stay open while you work through it. It runs the full height
-- of the window: 14 padding + filter 20 + 3 + the 18px mode row + 6 leaves 643,
-- and 35 rows of 18 is 630. The Sheets/Art toggle cost the row the old layout
-- had spare -- it ran to within a pixel of the bottom edge, which was already
-- one row too many.
local PANEL_W = 360
local ROWS, ROW_H = 35, 18
local RECENT_MAX = 12

-- Art mode outlines every atlas in view. A busy sheet has 499 of them and each
-- outline is four textures, so drawing them all is the same mistake as one frame
-- per grid cell. What's over the cap stays pickable and stays hidden; zooming in
-- brings it into range, which is the only zoom it would be distinguishable at
-- anyway.
local MAX_ART_OUTLINES = 96

-- Filtering art can match most of 17,000 names -- "a" matches nearly all of
-- them. The list is capped rather than left to build a 17,000-entry table on
-- every keystroke, and says so instead of quietly showing a prefix.
local MAX_ART_RESULTS = 1500

-- Grid lines stop being useful long before 64x64, where they'd sit six pixels
-- apart and you'd be reading a mesh instead of the art.
local MAX_GRID_LINES = 31

-- 128 cells across a 380px sheet is a three-pixel cell, which is past useless
-- but harmless. The cap exists to stop a typo asking for a million of them.
local MAX_CELLS = 128

-- A 1024px sheet drawn at 380 is nearly a 3:1 downscale, so at full view you're
-- picking cells out of art you can't actually see. Zoom is in powers of two so
-- the texels stay aligned to pixels rather than resampling into mush.
local MAX_ZOOM = 16
local MIN_CELL_PX = 12 -- below this, grid lines are noise rather than guidance

-- The part of the texture currently on screen, in fractions: left, top, and how
-- much of it fits. Panning is clamped so the sheet can't be dragged off view.
local function ViewRect(state)
	local span = 1 / (state.zoom or 1)
	local x = math.min(math.max(state.panX or 0, 0), 1 - span)
	local y = math.min(math.max(state.panY or 0, 0), 1 - span)
	return x, y, span
end

local frame

--------------------------------------------------------------------------------
-- Input
--------------------------------------------------------------------------------

-- Whatever is in the box is one of three things, and only one of them can be
-- checked: GetAtlasInfo says whether an atlas exists, but nothing in the API
-- will tell you whether a texture file does. A mistyped path is not an error,
-- it is an empty square, which is exactly the failure this addon exists to
-- shorten — so say so in the status line rather than pretending to validate.
local function ResolveInput(text)
	local info = C_Texture.GetAtlasInfo(text)
	if info then
		local res = {
			kind = "atlas",
			atlas = text,
			source = info.file or info.filename,
			left = info.leftTexCoord or 0, right = info.rightTexCoord or 1,
			top = info.topTexCoord or 0, bottom = info.bottomTexCoord or 1,
			width = info.width, height = info.height,
		}
		-- An atlas knows its own pixel size and what fraction of the sheet it
		-- covers, so the sheet's full size falls out of the two. Worth having:
		-- the markup format measures its crop in pixels, not fractions.
		local spanX, spanY = res.right - res.left, res.bottom - res.top
		if info.width and info.height and spanX > 0 and spanY > 0 then
			res.fileW = math.floor(info.width / spanX + 0.5)
			res.fileH = math.floor(info.height / spanY + 0.5)
		end
		return res
	end

	-- Plenty of retail art has no path any more and is only addressable by ID.
	local id = tonumber(text)
	if id then return { kind = "fileid", source = id } end

	return { kind = "path", source = text }
end

-- File IDs are numbers and paths are strings, and the snippet has to quote one
-- and not the other or it won't run when pasted.
local function Literal(source)
	if type(source) == "number" then return tostring(source) end
	return ("%q"):format(source or "")
end

--------------------------------------------------------------------------------
-- Crop maths
--------------------------------------------------------------------------------

-- A cell's rect within the sheet, plus fine adjustment. dx/dy shift the crop and
-- pad tightens it, all measured in fractions of a cell so they stay meaningful
-- if the grid size changes underneath them.
--
-- Columns and rows are counted separately. Plenty of Blizzard's sheets are not
-- square, and forcing square cells onto them means no cell count ever lines up:
-- you need something like 12x5, which no list of presets is going to contain.
-- The selection spans spanCols x spanRows cells from its anchor, because plenty
-- of what you want off a sheet isn't one cell: a background strip, a border
-- piece, a banner. Clamped to the sheet so a span hanging off the right edge
-- crops to the edge rather than past it.
local function CellSpan(state)
	local col, row = state.index % state.cols, math.floor(state.index / state.cols)
	return col, row,
	       math.min(state.spanCols or 1, state.cols - col),
	       math.min(state.spanRows or 1, state.rows - row)
end

local function CellCoords(state)
	local col, row, spanC, spanR = CellSpan(state)
	local cw, ch = 1 / state.cols, 1 / state.rows
	local dx, dy = state.dx * cw, state.dy * ch
	local padX, padY = state.pad * cw, state.pad * ch

	return col * cw + dx + padX, (col + spanC) * cw + dx - padX,
	       row * ch + dy + padY, (row + spanR) * ch + dy - padY
end

-- "12" is 12x12; "12x5" is twelve across and five down. Also accepts a comma,
-- because that's what you get from pasting coordinates back out of somewhere.
local function ParseGrid(text)
	text = (text or ""):lower():gsub("%s", "")
	local cols, rows = text:match("^(%d+)[x,](%d+)$")
	if not cols then
		cols = text:match("^(%d+)$")
		rows = cols
	end
	cols, rows = tonumber(cols), tonumber(rows)
	if not cols or not rows then return nil end
	if cols < 1 or rows < 1 or cols > MAX_CELLS or rows > MAX_CELLS then return nil end
	return cols, rows
end

--------------------------------------------------------------------------------
-- Output formats
--
-- SetTexCoord is the right answer inside addon code, but "tex" is a variable
-- nobody else has, and these coordinates get used in three other places that
-- don't take fractions of a texture at all. So the snippet is offered four ways
-- rather than assuming everyone is pasting into the same kind of file.
--
-- The one that isn't obvious is markup. The |T...|t escape measures its crop in
-- texels against a declared texture size, not in fractions — but only the ratio
-- matters, so a declared size that isn't the file's true size still crops
-- correctly, it just loses precision. Real dimensions are used when they're
-- known (from the atlas, or from the generated sheet list) and a large default
-- stands in when they aren't.
--------------------------------------------------------------------------------

local ASSUMED_FILE_SIZE = 1024

local FORMATS = {
	lua = {
		label = "Lua",
		atlas = function(res, on) return ("%sSetAtlas(%q)"):format(on, res.atlas) end,
		cell = function(res, l, r, t, b, _, _, on)
			return ("%sSetTexture(%s)  %sSetTexCoord(%.5f, %.5f, %.5f, %.5f)")
				:format(on, Literal(res.source), on, l, r, t, b)
		end,
	},
	markup = {
		label = "Markup",
		atlas = function(res) return ("CreateAtlasMarkup(%q, 16, 16)"):format(res.atlas) end,
		-- Blizzard's own helper rather than a hand-built |T...|t escape, for a
		-- blunt reason: an EditBox *renders* escape sequences. Putting the raw
		-- markup in the snippet box drew the icon instead of showing the code,
		-- so the box came out blank. The helper is plain text, and it takes
		-- fractions and does the texel conversion itself, which is what we have.
		cell = function(res, l, r, t, b, w, h)
			-- Sized for a line of text, with the width following the crop's own
			-- shape so a wide strip doesn't get squashed into a square icon.
			local high, wide = 16, 16
			if b > t and h > 0 then
				wide = math.max(1, math.floor(high * ((r - l) * w) / ((b - t) * h) + 0.5))
			end
			return ("CreateTextureMarkup(%s, %d, %d, %d, %d, %.5f, %.5f, %.5f, %.5f)")
				:format(Literal(res.source), w, h, wide, high, l, r, t, b)
		end,
	},
	xml = {
		label = "XML",
		atlas = function(res) return ('<Texture atlas="%s"/>'):format(res.atlas) end,
		cell = function(res, l, r, t, b)
			return ('<Texture file="%s"><TexCoords left="%.5f" right="%.5f" '
				.. 'top="%.5f" bottom="%.5f"/></Texture>')
				:format(tostring(res.source), l, r, t, b)
		end,
	},
	numbers = {
		label = "Numbers",
		atlas = function(res) return res.atlas end,
		cell = function(_, l, r, t, b)
			return ("%.5f, %.5f, %.5f, %.5f"):format(l, r, t, b)
		end,
	},
}

local FORMAT_ORDER = { "lua", "markup", "xml", "numbers" }

-- The Lua format has to call the methods on something. That's `tex` by default
-- (state.varName) -- a conventional throwaway name you rename on paste. The
-- editable box that used to set it was dropped to keep the format row clean;
-- the plumbing stays, so a bare/renamed receiver is a one-line change away if it
-- ever earns its space back. An empty name gives bare calls.
local function Receiver(state)
	local name = (state.varName or ""):match("^%s*(.-)%s*$")
	return name ~= "" and (name .. ":") or ""
end

local function Snippet(state, res, fileW, fileH)
	local fmt = FORMATS[state.format] or FORMATS.lua
	local on = Receiver(state)
	if state.mode == "atlas" and res.atlas then return fmt.atlas(res, on) end
	local l, r, t, b = CellCoords(state)
	return fmt.cell(res, l, r, t, b,
		fileW or ASSUMED_FILE_SIZE, fileH or ASSUMED_FILE_SIZE, on)
end

--------------------------------------------------------------------------------
-- The sheet list
--
-- Sheets.lua is generated, not written: see tools/gen_sheets.lua. Nothing in the
-- API can list what art the client has, so the list is joined offline out of
-- Blizzard's own atlas tables and shipped. If it's missing the addon still works
-- — you just have to know the path you want, which was the status quo.
--
-- A row is { path, art count, width, height, fileID, label if unnamed }.
--
-- The path is empty for a sheet the community listfile has no name for. Those
-- used to be dropped by the generator; they're kept now, because SetTexture
-- takes a FileDataID perfectly well and a missing name is a labelling problem
-- rather than an existence one. From 12.1 Blizzard stopped publishing new
-- interface texture filenames, so it is the case that grows.
--------------------------------------------------------------------------------

-- Sheets.lua ships one string, a line per sheet, rather than a table per sheet.
-- Everyone pays for that file at login and few open the browser in a session,
-- and the string is well under half the memory of the rows it holds. So the
-- rows are split out of it the first time anything asks, and dropped again when
-- the window closes (see ReleaseCatalogue). Splitting is about a millisecond.
local sheetRows
local function Sheets()
	if sheetRows then return sheetRows end
	sheetRows = {}
	local data = ns.SHEET_DATA
	if type(data) ~= "string" then return sheetRows end
	for line in data:gmatch("[^\r\n]+") do
		local path, count, w, h, id, label =
			line:match("^([^\t]*)\t(%d+)\t(%d+)\t(%d+)\t(%d+)\t?([^\t]*)$")
		if path then
			sheetRows[#sheetRows + 1] = { path, tonumber(count), tonumber(w),
				tonumber(h), tonumber(id), label ~= "" and label or nil }
		end
	end
	return sheetRows
end
-- The test suite reads the catalogue through the same door the addon does.
ns.Sheets = Sheets

-- What identifies a sheet everywhere else — to Load, in pins, in recents. An
-- unnamed sheet is its own file ID, which ResolveInput reads straight back as
-- one, so nothing downstream needs a second kind of address.
local function SheetKey(sheet)
	local path = sheet[1]
	if path ~= "" then return path end
	return tostring(sheet[5])
end

-- What it's called on screen. "Interface\" starts every path and helps nobody
-- read a list. An unnamed sheet is labelled from the art on it — "the sheet
-- holding housing-multiselect-fx" says far more than a nine-digit number.
local function SheetLabel(sheet)
	local path = sheet[1]
	if path ~= "" then return (path:gsub("^Interface\\", "")) end
	return ("#%d  %s"):format(sheet[5], sheet[6] or "unnamed")
end

-- Lowercased once. The filter runs over all ~2500 sheets on every keystroke,
-- which is nothing, but lowering 2500 strings each time would not be.
local searchIndex, keyIndex, idIndex
local function BuildIndexes()
	if searchIndex then return end
	searchIndex, keyIndex, idIndex = {}, {}, {}
	for i, sheet in ipairs(Sheets()) do
		-- An unnamed sheet is searched by its label, since that's the only thing
		-- about it anyone could think to type.
		local text = sheet[1] ~= "" and sheet[1] or (sheet[6] or "")
		searchIndex[i] = text:lower()
		keyIndex[SheetKey(sheet):lower()] = sheet
		idIndex[sheet[5]] = sheet
	end
end

local function SheetIndex()
	BuildIndexes()
	return searchIndex
end

-- The generated list's row for a path or a file ID, in either spelling. Taking
-- the number as well as the string is what lets a sheet loaded by ID know its
-- own size and its own art, which before this it never did.
local function SheetRow(source)
	if source == nil then return nil end
	BuildIndexes()
	if type(source) == "number" then return idIndex[source] end
	if type(source) ~= "string" then return nil end
	return keyIndex[source:lower()]
end

-- The generated list carries each sheet's real pixel size, which is the only
-- way to know it for a plain path — the API won't tell you.
local function SheetDims(source)
	local sheet = SheetRow(source)
	if sheet then return sheet[3], sheet[4] end
end

-- The FileDataID of whatever is loaded, which is the key Atlases.lua uses.
local function SheetID(source)
	local id = tonumber(source)
	if id then return id end
	local sheet = SheetRow(source)
	return sheet and sheet[5]
end

--------------------------------------------------------------------------------
-- The art on a sheet
--
-- Atlases.lua holds the name of every piece of art, keyed by the sheet it sits
-- on and joined into one string per sheet. Names only: C_Texture.GetAtlasInfo
-- hands back the rectangle at runtime, so shipping coordinates would be bigger,
-- no more accurate, and wrong the moment Blizzard re-packs a sheet.
--
-- One string per sheet rather than 17,000 table entries is also what makes the
-- filter affordable: matching a needle is 2,500 find() calls over big strings
-- instead of 17,000 over small ones, and the split only happens for the handful
-- of sheets that actually matched.
--------------------------------------------------------------------------------

local splitCache = {}
local function AtlasNames(fileID)
	if not fileID then return nil end
	local cached = splitCache[fileID]
	if cached ~= nil then return cached or nil end
	local blob = ns.ATLASES and ns.ATLASES[fileID]
	if not blob then splitCache[fileID] = false; return nil end
	local list = {}
	-- '|' is the separator the generator joins on, and it asserts that no atlas
	-- name contains one — so this needs no escaping and can't split a name.
	for name in blob:gmatch("[^|]+") do list[#list + 1] = name end
	splitCache[fileID] = list
	return list
end

-- Built on the first art search and kept while the window is open. It's around
-- half a megabyte of lowercased strings, which is worth paying for a search that
-- reaches all 17,000 pieces of art — and not at all if you never search art.
local artIndex
local function ArtIndex()
	if artIndex then return artIndex end
	artIndex = {}
	for i, sheet in ipairs(Sheets()) do
		local blob = ns.ATLASES and ns.ATLASES[sheet[5]]
		artIndex[i] = blob and blob:lower() or ""
	end
	return artIndex
end

-- One sheet's names lowercased, in the same order as AtlasNames gives them.
-- Split out of the lowered blob rather than lowering each name, so a filter
-- matches against these instead of lowering thousands of names per keystroke.
-- Most names are lowercase already, and equal strings are stored once, so this
-- is mostly the list rather than a second copy of the names.
local lowerCache = {}
local function LowerNames(index, fileID)
	local cached = lowerCache[fileID]
	if cached then return cached end
	local list = {}
	for name in ArtIndex()[index]:gmatch("[^|]+") do list[#list + 1] = name end
	lowerCache[fileID] = list
	return list
end

-- Everything above is built from the catalogue on demand, and nothing reads
-- any of it while the window is closed. Kept for good, a session that browsed
-- once would carry a megabyte or two to the end of it; rebuilding on the next
-- open costs a few milliseconds, so it goes when the window does.
local function ReleaseCatalogue()
	sheetRows = nil
	searchIndex, keyIndex, idIndex = nil, nil, nil
	splitCache, lowerCache = {}, {}
	artIndex = nil
end

-- Sheets and art keep separate pins and separate histories. They're both just
-- strings, so one list would work and would then quietly mix atlas names into
-- the sheet list, where loading one shows a sheet whose row isn't in it.
local function FavoriteList(art)
	return art and TexturizerDB.artFavorites or TexturizerDB.favorites
end

local function IsFavorite(key, art)
	for _, pinned in ipairs(FavoriteList(art)) do
		if pinned == key then return true end
	end
	return false
end

-- Kept sorted rather than in the order they were pinned, so the block at the
-- top of the list doesn't reshuffle itself every time you add one.
local function ToggleFavorite(key, art)
	local favorites = FavoriteList(art)
	for i, pinned in ipairs(favorites) do
		if pinned == key then table.remove(favorites, i); return false end
	end
	table.insert(favorites, key)
	table.sort(favorites)
	return true
end

-- Most recently loaded first, no duplicates. Whatever you typed counts, even if
-- it turned out to be a typo — it's a history, not a recommendation.
local function PushRecent(key, art)
	local recent = art and TexturizerDB.artRecent or TexturizerDB.recent
	for i = #recent, 1, -1 do
		if recent[i] == key then table.remove(recent, i) end
	end
	table.insert(recent, 1, key)
	for i = #recent, RECENT_MAX + 1, -1 do recent[i] = nil end
end

--------------------------------------------------------------------------------
-- A flat rectangular outline: four thin textures rather than one translucent
-- fill. A fill covers the very art you're trying to look at, which at cell size
-- is only a few pixels across to begin with.
--------------------------------------------------------------------------------

local function CreateOutline(parent, layer, subLayer, r, g, b, a, thick)
	local outline = { edges = {}, thick = thick }
	for i = 1, 4 do
		local edge = parent:CreateTexture(nil, layer, nil, subLayer)
		edge:SetColorTexture(r, g, b, a)
		edge:Hide()
		outline.edges[i] = edge
	end

	function outline:Show() for _, edge in ipairs(self.edges) do edge:Show() end end
	function outline:Hide() for _, edge in ipairs(self.edges) do edge:Hide() end end

	-- x and y measure from the anchor's top-left with y running downward, to
	-- match texture space rather than screen space.
	function outline:SetRect(anchor, x, y, w, h)
		local t = self.thick
		local top, bottom, left, right = self.edges[1], self.edges[2], self.edges[3], self.edges[4]
		top:ClearAllPoints()
		top:SetPoint("TOPLEFT", anchor, "TOPLEFT", x, -y)
		top:SetSize(w, t)
		bottom:ClearAllPoints()
		bottom:SetPoint("TOPLEFT", anchor, "TOPLEFT", x, -(y + h - t))
		bottom:SetSize(w, t)
		left:ClearAllPoints()
		left:SetPoint("TOPLEFT", anchor, "TOPLEFT", x, -y)
		left:SetSize(t, h)
		right:ClearAllPoints()
		right:SetPoint("TOPLEFT", anchor, "TOPLEFT", x + w - t, -y)
		right:SetSize(t, h)
		self:Show()
	end

	return outline
end

--------------------------------------------------------------------------------
-- Frame
--------------------------------------------------------------------------------

local function Build()
	if frame then return frame end

	frame = CreateFrame("Frame", "TexturizerFrame", UIParent, "BackdropTemplate")
	frame:SetSize(SHEET + 40, HEADER + SHEET + FOOTER)
	frame:SetPoint("CENTER")
	frame:SetBackdrop({
		bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
		edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
		tile = true, tileSize = 32, edgeSize = 16,
		insets = { left = 4, right = 4, top = 4, bottom = 4 },
	})
	frame:SetFrameStrata("DIALOG")
	frame:SetMovable(true)
	frame:EnableMouse(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", frame.StartMoving)
	frame:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local point, _, relPoint, x, y = self:GetPoint()
		TexturizerDB.point, TexturizerDB.relPoint = point, relPoint
		TexturizerDB.x, TexturizerDB.y = x, y
	end)
	tinsert(UISpecialFrames, "TexturizerFrame") -- Escape closes it

	frame.state = TexturizerDB.state
	frame.res = ResolveInput(frame.state.path)

	frame.title = frame:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	frame.title:SetPoint("TOPLEFT", 14, -12)
	frame.title:SetText("Texturizer")

	frame.close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	frame.close:SetPoint("TOPRIGHT", 2, 2)

	-- A corner grip that scales the whole window. The layout is a fixed-size
	-- anchor chain worked out by hand (see the budget in KICKOFF) and can't
	-- reflow, so "resize" here is uniform SetScale -- the sheet and every control
	-- grow together, which is what you want when the art is too small to pick.
	-- Drag down to grow, up to shrink; clamped to something usable and saved. The
	-- picker is a child of the frame, so it scales along with it.
	frame.sizer = CreateFrame("Button", nil, frame)
	frame.sizer:SetSize(16, 16)
	frame.sizer:SetPoint("BOTTOMRIGHT", -4, 4)
	frame.sizer:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
	frame.sizer:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
	frame.sizer:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
	frame.sizer:SetScript("OnMouseDown", function(self)
		local _, cy = GetCursorPosition()
		self.startY, self.startScale = cy, frame:GetScale()
		self:SetScript("OnUpdate", function()
			local _, y = GetCursorPosition()
			-- ~250px of travel spans the whole range; dragging down (y falling)
			-- grows it. Cursor coords stay in UIParent space as the frame scales,
			-- so the delta is stable mid-drag.
			local s = math.max(0.6, math.min(2.0, self.startScale + (self.startY - y) / 250))
			frame:SetScale(s)
		end)
	end)
	frame.sizer:SetScript("OnMouseUp", function(self)
		self:SetScript("OnUpdate", nil)
		TexturizerDB.scale = frame:GetScale()
	end)

	local function MakeButton(label, width, onClick)
		local b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
		b:SetSize(width, 20)
		b:SetText(label)
		b:SetScript("OnClick", onClick)
		return b
	end

	----------------------------------------------------------------------------
	-- Header: Browse first, then the path box
	--
	-- Browse leads because it's how most people will get anywhere. Knowing the
	-- path you want is the exception, not the normal case — that's the whole
	-- problem the addon started from.
	----------------------------------------------------------------------------

	frame.browse = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
	frame.browse:SetSize(170, 22)
	frame.browse:SetPoint("TOPLEFT", frame.title, "BOTTOMLEFT", 6, -8)
	frame.browse:SetScript("OnClick", function()
		frame:SetBrowseOpen(not frame.picker:IsShown())
	end)

	frame.browseHint = frame:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	frame.browseHint:SetPoint("LEFT", frame.browse, "RIGHT", 10, 0)
	frame.browseHint:SetWidth(SHEET - 190)
	frame.browseHint:SetJustifyH("LEFT")

	-- Loading by name (a path, a file ID, an atlas) used to be its own header box.
	-- It moved into the sheet list's filter, which now does both: filter as you
	-- type, Enter to load exactly what you typed. That took two rows off the top
	-- of the window, which was the point.

	-- Grid size. The 4/8/16/32/64 preset buttons were dropped: with cropping,
	-- nudging and rectangle drag doing the real work, a one-click square preset
	-- earned less than the row it took up. The box takes any grid, square or not
	-- (`12` or `12x5`), and doubles as the readout for whatever's currently set.
	frame.gridLabel = frame:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
	frame.gridLabel:SetPoint("TOPLEFT", frame.browse, "BOTTOMLEFT", 0, -12)
	frame.gridLabel:SetText("split into")

	-- One box per axis, so you can bump columns without retyping rows. Both feed
	-- ParseGrid as "colsxrows", which keeps the validation and the MAX_CELLS clamp
	-- in the one place the typed-string version already used.
	local function applyGrid()
		local cols, rows = ParseGrid(
			frame.gridColsBox:GetText() .. "x" .. frame.gridRowsBox:GetText())
		if cols then frame:SetGrid(cols, rows) else frame:Refresh() end
	end

	frame.gridColsBox = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
	frame.gridColsBox:SetSize(34, 20)
	frame.gridColsBox:SetPoint("LEFT", frame.gridLabel, "RIGHT", 10, 0)
	frame.gridColsBox:SetAutoFocus(false)
	frame.gridColsBox:SetNumeric(true) -- digits only; ParseGrid still guards range

	frame.gridX = frame:CreateFontString(nil, "ARTWORK", "GameFontNormal")
	frame.gridX:SetPoint("LEFT", frame.gridColsBox, "RIGHT", 5, 0)
	frame.gridX:SetText("×")

	frame.gridRowsBox = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
	frame.gridRowsBox:SetSize(34, 20)
	frame.gridRowsBox:SetPoint("LEFT", frame.gridX, "RIGHT", 5, 0)
	frame.gridRowsBox:SetAutoFocus(false)
	frame.gridRowsBox:SetNumeric(true)

	for _, box in ipairs({ frame.gridColsBox, frame.gridRowsBox }) do
		box:SetScript("OnEnterPressed", function(self) applyGrid(); self:ClearFocus() end)
		box:SetScript("OnEscapePressed", function(self) frame:Refresh(); self:ClearFocus() end)
		box:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:SetText("How many cells to split the sheet into -- columns "
				.. "then rows. Click a cell or drag a box across them to select art. "
				.. "Finer if a cell holds several icons, coarser if it cuts one in half.",
				nil, nil, nil, nil, true)
			GameTooltip:Show()
		end)
		box:SetScript("OnLeave", GameTooltip_Hide)
	end
	-- Tab hops between the two, so both axes are settable without the mouse.
	frame.gridColsBox:SetScript("OnTabPressed", function() frame.gridRowsBox:SetFocus() end)
	frame.gridRowsBox:SetScript("OnTabPressed", function() frame.gridColsBox:SetFocus() end)

	frame.gridSet = MakeButton("Set", 40, applyGrid)
	frame.gridSet:SetPoint("LEFT", frame.gridRowsBox, "RIGHT", 6, 0)

	-- The row reads as a sentence -- "split into [40] x [40] cells" -- so the
	-- numbers are obviously the grid the sheet is diced into, not some setting.
	-- Narrow, because the pick toggle now owns the right end of the row; it also
	-- carries art mode's "96 of 499 shown" note, which is why it truncates
	-- rather than wraps.
	frame.gridHint = frame:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	frame.gridHint:SetPoint("LEFT", frame.gridSet, "RIGHT", 10, 0)
	frame.gridHint:SetWidth(84)
	frame.gridHint:SetJustifyH("LEFT")
	frame.gridHint:SetWordWrap(false)
	frame.gridHint:SetText("cells — click or drag")

	-- Grid or art. The grid exists because nothing told us where the art was;
	-- now that the atlas names ship, the sheet can say where its own art is and
	-- you click the real thing. The grid stays for everything Blizzard never
	-- named, which on a busy sheet is still plenty.
	--
	-- At the right end of the row rather than beside Set: it isn't part of the
	-- "split into N x N cells" sentence, and sitting inside it made the row say
	-- something it doesn't mean. gridHint's fixed width is what holds it there.
	frame.pickToggle = MakeButton("Pick: grid", 84, function()
		frame:SetPickMode(frame.state.pick == "art" and "grid" or "art")
	end)
	frame.pickToggle:SetPoint("LEFT", frame.gridHint, "RIGHT", 6, 0)
	frame.pickToggle:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:SetText("Grid dices the sheet into cells you click. Art outlines "
			.. "the pieces Blizzard named on this sheet and lets you click those "
			.. "directly, which gives you a SetAtlas call instead of coordinates.",
			nil, nil, nil, nil, true)
		GameTooltip:Show()
	end)
	frame.pickToggle:SetScript("OnLeave", GameTooltip_Hide)

	----------------------------------------------------------------------------
	-- The sheet
	--
	-- Drawn whole and hit-tested, rather than as one button per cell. At 64x64
	-- that would be 4096 frames, and a grid coarse enough to render cheaply is
	-- too coarse to pick a single icon out of.
	----------------------------------------------------------------------------

	-- A permanently square area holding the sheet. The footer's anchor chain
	-- hangs off *this*, not off the sheet, so a 4:1 file drawing 380x95 doesn't
	-- drag the preview and the snippet up 285px with it. The layout budget in
	-- KICKOFF.md is written against this frame and stays true whatever loads.
	frame.sheetArea = CreateFrame("Frame", nil, frame)
	frame.sheetArea:SetSize(SHEET, SHEET)
	frame.sheetArea:SetPoint("TOPLEFT", frame.gridLabel, "BOTTOMLEFT", 0, -14)

	frame.sheetArea.bg = frame.sheetArea:CreateTexture(nil, "BACKGROUND")
	frame.sheetArea.bg:SetAllPoints()
	frame.sheetArea.bg:SetColorTexture(0.04, 0.04, 0.05, 0.95)

	-- A plain Frame, not a Button. Nothing here uses OnClick any more — selection
	-- is press-and-drag — and a Frame's OnMouseDown reports every button, which
	-- is what lets the right button pan without fighting the left one.
	--
	-- Sized to the file's aspect by SetSheetAspect and centred, so it covers the
	-- drawn art and nothing else. Everything derived from the cursor divides by
	-- this frame's own width and height, which is what makes the hit test follow
	-- the art rather than the square it sits in.
	frame.sheet = CreateFrame("Frame", nil, frame.sheetArea)
	frame.sheet:SetSize(SHEET, SHEET)
	frame.sheet:SetPoint("CENTER", frame.sheetArea, "CENTER")
	frame.sheet:EnableMouse(true)
	frame.sheet:EnableMouseWheel(true)

	frame.sheet.tex = frame.sheet:CreateTexture(nil, "ARTWORK")
	frame.sheet.tex:SetAllPoints()

	-- The image surface, marked out permanently so it's obvious where the
	-- texture stops and the window begins — most sheets have transparent edges
	-- and simply fade into the background otherwise. On a non-square file this
	-- is also what shows the letterboxing is deliberate.
	frame.sheetEdge = CreateOutline(frame.sheet, "BORDER", 1, 0.45, 0.45, 0.5, 0.9, 1)
	frame.sheetEdge:SetRect(frame.sheet, 0, 0, SHEET, SHEET)

	-- Cell divisions, so the grid you're picking from is visible rather than
	-- implied. Allocated once and reused; hidden entirely at 64x64.
	frame.gridLines = { v = {}, h = {} }
	for i = 1, MAX_GRID_LINES do
		local v = frame.sheet:CreateTexture(nil, "ARTWORK", nil, 1)
		v:SetSize(1, SHEET)
		v:Hide()
		frame.gridLines.v[i] = v

		local h = frame.sheet:CreateTexture(nil, "ARTWORK", nil, 1)
		h:SetSize(SHEET, 1)
		h:Hide()
		frame.gridLines.h[i] = h
	end

	frame.atlasBox = CreateOutline(frame.sheet, "OVERLAY", 1, 0.3, 0.7, 1, 0.9, 1)
	frame.hover = CreateOutline(frame.sheet, "OVERLAY", 2, 1, 0.82, 0, 0.9, 1)
	frame.selection = CreateOutline(frame.sheet, "OVERLAY", 3, 0.2, 1, 0.3, 1, 2)

	-- Art mode's outlines, grown on demand up to MAX_ART_OUTLINES and then
	-- reused. Built lazily rather than up front because most sessions never turn
	-- art mode on, and 96 outlines is 384 textures to create for nothing. Dimmer
	-- and a layer below the others: there are a lot of them at once, and they're
	-- the backdrop you pick from rather than the thing you picked.
	frame.artOutlines = {}

	-- Draw the sheet at the file's own shape, fitted inside the square area on
	-- whichever axis is longer. Blizzard's sheets are routinely 2:1 or 1:4, and
	-- squaring one up distorts the art *and* puts the grid on a lattice the file
	-- never had — a 12x5 that lines up on a stretched image lines up on nothing
	-- real. Dimensions come from the atlas or from Sheets.lua; a bare path has
	-- none that anything can know, so that keeps the old square behaviour.
	function frame:SetSheetAspect(fileW, fileH)
		local w, h = SHEET, SHEET
		if fileW and fileH and fileW > 0 and fileH > 0 then
			if fileW >= fileH then
				h = math.max(1, math.floor(SHEET * fileH / fileW + 0.5))
			else
				w = math.max(1, math.floor(SHEET * fileW / fileH + 0.5))
			end
		end
		if w == self.sheet:GetWidth() and h == self.sheet:GetHeight() then return end

		self.sheet:SetSize(w, h)
		self.sheetEdge:SetRect(self.sheet, 0, 0, w, h)
		-- The grid lines span the sheet, so they change length with it. Sized
		-- here rather than in LayoutGridLines because only the length depends on
		-- the file; where each one goes is a per-frame view question.
		for i = 1, MAX_GRID_LINES do
			self.gridLines.v[i]:SetSize(1, h)
			self.gridLines.h[i]:SetSize(w, 1)
		end
	end

	-- Where the cursor is inside the sheet frame, 0..1 across the drawn area, or
	-- nil when it's outside. Everything else here is derived from this.
	local function CursorOnSheet()
		local sheet = frame.sheet
		local scale = sheet:GetEffectiveScale()
		local cx, cy = GetCursorPosition()
		cx, cy = cx / scale, cy / scale

		local left, bottom = sheet:GetLeft(), sheet:GetBottom()
		if not (left and bottom) then return nil end

		local relX = (cx - left) / sheet:GetWidth()
		-- Texture rows run top-down; screen coordinates run bottom-up.
		local relY = 1 - (cy - bottom) / sheet:GetHeight()
		if relX < 0 or relX >= 1 or relY < 0 or relY >= 1 then return nil end
		return relX, relY
	end

	-- The same point as a fraction of the whole texture, which is what the view
	-- is expressed in and what zooming has to hold still.
	local function CursorOnTexture()
		local relX, relY = CursorOnSheet()
		if not relX then return nil end
		local vx, vy, span = ViewRect(frame.state)
		return vx + relX * span, vy + relY * span
	end

	-- Which cell is under the cursor, or nil when it's off the sheet.
	local function CellUnderCursor()
		local fx, fy = CursorOnTexture()
		if not fx then return nil end
		local cols, rows = frame.state.cols, frame.state.rows
		-- Clamped because at the far edge of a zoomed view the arithmetic can
		-- land exactly on the boundary and index a cell that isn't there.
		local col = math.min(math.floor(fx * cols), cols - 1)
		local row = math.min(math.floor(fy * rows), rows - 1)
		return row * cols + col, col, row
	end

	-- A rect given in texture fractions, drawn where the current view puts it.
	-- Clamped to the sheet: textures aren't clipped by their parent, so a box
	-- half off-screen would otherwise draw over the footer.
	local function PlaceRect(outline, fl, ft, fw, fh)
		local vx, vy, span = ViewRect(frame.state)
		-- The sheet's live size, not SHEET: on a non-square file the two differ
		-- on one axis, and a box measured against the square would sit outside
		-- the art it is supposed to be marking.
		local sw, sh = frame.sheet:GetWidth(), frame.sheet:GetHeight()
		local x = (fl - vx) / span * sw
		local y = (ft - vy) / span * sh
		local w = fw / span * sw
		local h = fh / span * sh

		if x + w <= 0 or y + h <= 0 or x >= sw or y >= sh then
			outline:Hide()
			return
		end
		if x < 0 then w = w + x; x = 0 end
		if y < 0 then h = h + y; y = 0 end
		w = math.min(w, sw - x)
		h = math.min(h, sh - y)
		outline:SetRect(frame.sheet, x, y, w, h)
	end

	local function PlaceBox(outline, index, spanC, spanR)
		local cols, rows = frame.state.cols, frame.state.rows
		local col, row = index % cols, math.floor(index / cols)
		spanC = math.min(spanC or 1, cols - col)
		spanR = math.min(spanR or 1, rows - row)
		PlaceRect(outline, col / cols, row / rows, spanC / cols, spanR / rows)
	end

	-- The current sheet's art, and how much of it the last draw could show.
	-- Deliberately locals rather than fields on the frame: the test harness
	-- fabricates a no-op function for any unset field, so `self.rects` would
	-- read back as truthy after being cleared and send the hit test into a
	-- function. A local is nil when it's nil.
	local artRects, artDrawn, artInView

	-- Which piece of art is under the cursor, in art mode. Smallest wins:
	-- Blizzard's sheets routinely sit a small icon inside a larger frame or a
	-- full-sheet background, and the small one on top is always what's being
	-- aimed at. artRects is sorted largest first, so counting back finds it.
	local function ArtUnderCursor()
		if not artRects then return nil end
		local fx, fy = CursorOnTexture()
		if not fx then return nil end
		for i = #artRects, 1, -1 do
			local rect = artRects[i]
			if fx >= rect.l and fx < rect.r and fy >= rect.t and fy < rect.b then
				return rect
			end
		end
	end

	-- The rectangle two cells bound, in either direction. Dragging up-left has
	-- to mean the same thing as dragging down-right.
	local function RangeRect(from, to)
		local cols = frame.state.cols
		local c1, r1 = from % cols, math.floor(from / cols)
		local c2, r2 = to % cols, math.floor(to / cols)
		if c2 < c1 then c1, c2 = c2, c1 end
		if r2 < r1 then r1, r2 = r2, r1 end
		return r1 * cols + c1, c2 - c1 + 1, r2 - r1 + 1
	end

	-- Polled rather than driven by OnEnter, because the interesting event is
	-- moving between cells of one frame, which OnEnter never fires for. Only the
	-- transitions do any work; the rest of the time this is a couple of
	-- subtractions per frame.
	--
	-- dragOver is the cell the drag preview was last drawn for, so holding a
	-- drag still doesn't redraw the same box every frame.
	local hovered, hoveredArt, dragFrom, dragOver, panFrom
	local function PollSheet()
		-- Panning first: while the right button is down nothing else matters,
		-- and this deliberately calls UpdateView rather than Refresh — redoing
		-- the snippet and the browse list every frame would be wasteful.
		if panFrom then
			local relX, relY = CursorOnSheet()
			-- Holding the button still is most of a pan, and UpdateView re-lays
			-- every grid line and outline. Only a cursor that moved changes it.
			if relX and (relX ~= panFrom.lastX or relY ~= panFrom.lastY) then
				panFrom.lastX, panFrom.lastY = relX, relY
				local _, _, span = ViewRect(frame.state)
				frame.state.panX = panFrom.panX - (relX - panFrom.relX) * span
				frame.state.panY = panFrom.panY - (relY - panFrom.relY) * span
				frame:UpdateView()
			end
			return
		end

		-- Art mode hit-tests the atlas rectangles instead of the grid. Same
		-- shape of work as below — only the transitions do anything — over a few
		-- hundred rectangles rather than one division.
		if frame.state.pick == "art" and artRects then
			local rect = ArtUnderCursor()
			if rect == hoveredArt then return end
			hoveredArt = rect
			if not rect then
				frame.hover:Hide()
				frame.hoverLabel:SetText("")
				return
			end
			PlaceRect(frame.hover, rect.l, rect.t, rect.r - rect.l, rect.b - rect.t)
			frame.hoverLabel:SetText(rect.name)
			return
		end

		local index, col, row = CellUnderCursor()

		-- Mid-drag the selection box follows the cursor, so the rectangle you're
		-- about to get is the rectangle you can see.
		if dragFrom and index then
			if index == dragOver then return end
			dragOver = index
			local at, spanC, spanR = RangeRect(dragFrom, index)
			PlaceBox(frame.selection, at, spanC, spanR)
			frame.hover:Hide()
			frame.hoverLabel:SetText(("dragging: %d x %d cells"):format(spanC, spanR))
			hovered = nil
			return
		end

		if index == hovered then return end
		hovered = index

		if not index then
			frame.hover:Hide()
			frame.hoverLabel:SetText("")
			return
		end
		PlaceBox(frame.hover, index)
		frame.hoverLabel:SetText(("hover: cell %d  (col %d, row %d)"):format(index, col, row))
	end

	-- The poll only runs while it can find something: the cursor is over the
	-- sheet, or a drag or pan is under way. An open window with the mouse
	-- elsewhere used to poll every frame for nothing. A drag or pan keeps it
	-- running after the cursor leaves, because the box and the view still
	-- follow it out there, and the button coming up is what ends it.
	local overSheet = false
	local function StartPolling() frame.sheet:SetScript("OnUpdate", PollSheet) end
	local function StopPolling()
		frame.sheet:SetScript("OnUpdate", nil)
		hovered, hoveredArt = nil, nil
		frame.hover:Hide()
		frame.hoverLabel:SetText("")
	end

	frame.sheet:SetScript("OnEnter", function()
		overSheet = true
		hovered, hoveredArt = nil, nil
		StartPolling()
	end)

	frame.sheet:SetScript("OnLeave", function()
		overSheet = false
		if dragFrom or panFrom then
			hovered, hoveredArt = nil, nil
			frame.hover:Hide()
			frame.hoverLabel:SetText("")
		else
			StopPolling()
		end
	end)

	-- Press and release rather than OnClick, so a drag across cells can pick a
	-- rectangle. Pressing and releasing on the same cell is just a click, and
	-- still selects one cell. The right button pans instead, which is the only
	-- spare gesture left once the left one means "select this region".
	frame.sheet:SetScript("OnMouseDown", function(_, button)
		-- A press can only land here with the cursor on the sheet, so this is
		-- belt and braces for OnEnter having been missed, not a second path.
		StartPolling()
		dragOver = nil
		if button == "RightButton" then
			local relX, relY = CursorOnSheet()
			if relX then
				local vx, vy = ViewRect(frame.state)
				panFrom = { relX = relX, relY = relY, panX = vx, panY = vy }
			end
		else
			dragFrom = CellUnderCursor()
		end
	end)

	frame.sheet:SetScript("OnMouseUp", function(_, button)
		if button == "RightButton" then
			panFrom = nil
		elseif frame.state.pick == "art" and artRects then
			-- One atlas is one whole answer, so there's no range to drag out
			-- here and a click is the entire gesture.
			local rect = ArtUnderCursor()
			if rect then frame:PickAtlas(rect.name) end
			dragFrom = nil
		else
			local to = CellUnderCursor()
			if dragFrom and to then frame:SelectRange(dragFrom, to) end
			dragFrom = nil
		end
		dragOver = nil
		-- Released out past the edge: the drag or pan is what kept the poll
		-- going, and with the cursor gone there's nothing left for it to find.
		if not overSheet and not dragFrom and not panFrom then StopPolling() end
	end)

	-- Powers of two, held around the cursor: whatever you're pointing at is
	-- still under the pointer afterwards, which is the only way zooming towards
	-- a specific icon works without a lot of panning.
	frame.sheet:SetScript("OnMouseWheel", function(_, delta)
		local state = frame.state
		local from = state.zoom or 1
		local to = math.min(math.max(from * (delta > 0 and 2 or 0.5), 1), MAX_ZOOM)
		if to == from then return end

		local fx, fy = CursorOnTexture()
		local vx, vy, span = ViewRect(state)
		if not fx then -- zoom on the middle if the cursor isn't over the sheet
			fx, fy = vx + span / 2, vy + span / 2
		end

		local newSpan = 1 / to
		state.zoom = to
		state.panX = fx - (fx - vx) / span * newSpan
		state.panY = fy - (fy - vy) / span * newSpan
		frame:UpdateView()
		frame:ShowZoom()
	end)

	function frame:SelectRange(from, to)
		local at, spanC, spanR = RangeRect(from, to)
		local state = self.state
		state.index, state.spanCols, state.spanRows = at, spanC, spanR
		state.dx, state.dy, state.pad = 0, 0, 0
		state.mode = "cell"
		self:Refresh()
	end

	-- Clicking art on the sheet is loading its atlas by name, minus the part
	-- where Load refits the view. You pick your way around one sheet, usually
	-- zoomed in on a corner of it, and being thrown back to a fitted view on
	-- every click would make that unusable.
	function frame:PickAtlas(name)
		local res = ResolveInput(name)
		if res.kind ~= "atlas" then return end
		self.state.path, self.res, self.state.mode = name, res, "atlas"
		PushRecent(name, true)
		self:Refresh()
	end

	-- The rectangles for one sheet's art, asked of the client rather than
	-- shipped. Cached per file: a 499-atlas sheet is 499 GetAtlasInfo calls, and
	-- picking your way across it would otherwise redo them on every click. Kept
	-- while the window is open, like the rest of the catalogue.
	local rectCache = {}
	function frame:BuildRects(fileID)
		if not fileID then artRects = nil; return end

		local cached = rectCache[fileID]
		if cached ~= nil then artRects = cached or nil; return end

		local list = AtlasNames(fileID)
		if not list then rectCache[fileID] = false; artRects = nil; return end

		local rects = {}
		for _, name in ipairs(list) do
			-- A name in the catalogue the client doesn't know is possible (the
			-- data is a patch old the moment Blizzard ships a hotfix), and is
			-- simply one fewer rectangle rather than an error.
			local info = C_Texture.GetAtlasInfo(name)
			if info then
				rects[#rects + 1] = {
					name = name,
					l = info.leftTexCoord or 0, r = info.rightTexCoord or 1,
					t = info.topTexCoord or 0, b = info.bottomTexCoord or 1,
				}
			end
		end
		-- Largest first, so the hit test can count back and find the smallest
		-- rectangle covering the cursor without sorting anything per frame.
		table.sort(rects, function(a, b)
			local areaA, areaB = (a.r - a.l) * (a.b - a.t), (b.r - b.l) * (b.b - b.t)
			if areaA ~= areaB then return areaA > areaB end
			return a.name < b.name -- stable, so the same click always picks the same art
		end)

		if #rects == 0 then rects = false end
		rectCache[fileID] = rects
		artRects = rects or nil
	end

	function frame:SetPickMode(mode)
		local state = self.state
		state.pick = (mode == "art") and "art" or "grid"
		-- Going back to the grid means you want to crop this sheet yourself, so
		-- the snippet has to stop being the SetAtlas call for whatever was
		-- picked last -- a green cell box over a snippet naming a different
		-- rectangle is the one reading of the window that can't be true.
		if state.pick == "grid" and state.mode == "atlas" then state.mode = "cell" end
		hoveredArt = nil
		self:Refresh()
	end

	----------------------------------------------------------------------------
	-- Browse
	--
	-- A panel down the side rather than something covering the sheet, so it
	-- stays open while you work through a filter: pick a row, look at the sheet,
	-- pick the next one, without the list or the search term going anywhere.
	--
	-- Thirty-six row buttons are recycled over the results rather than one
	-- button per sheet — 2400 frames to show 36 of them at a time is the same
	-- mistake the grid itself avoids.
	----------------------------------------------------------------------------

	local picker = CreateFrame("Frame", nil, frame, "BackdropTemplate")
	frame.picker = picker
	picker:SetSize(PANEL_W, HEADER + SHEET + FOOTER)
	picker:SetPoint("TOPLEFT", frame, "TOPRIGHT", -4, 0)
	picker:SetBackdrop({
		bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
		edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
		tile = true, tileSize = 32, edgeSize = 16,
		insets = { left = 4, right = 4, top = 4, bottom = 4 },
	})
	picker:SetFrameLevel(frame.sheet:GetFrameLevel() + 10)
	picker:EnableMouse(true)      -- swallow clicks so they don't reach the sheet
	picker:EnableMouseWheel(true)
	picker:Hide()
	picker.offset = 0

	-- Dismissable from itself, so it reads as a drawer attached to the window
	-- rather than as half of one window that mysteriously has no close button.
	picker.close = CreateFrame("Button", nil, picker, "UIPanelCloseButton")
	picker.close:SetPoint("TOPRIGHT", 2, 2)
	picker.close:SetScript("OnClick", function() frame:SetBrowseOpen(false) end)

	picker.filter = CreateFrame("EditBox", nil, picker, "InputBoxTemplate")
	picker.filter:SetSize(PANEL_W - 66, 20)
	picker.filter:SetPoint("TOPLEFT", 18, -14)
	picker.filter:SetAutoFocus(false)
	picker.filter:SetScript("OnTextChanged", function() picker:Rebuild() end)
	-- Escape empties the filter before it gives up focus, so the key does the
	-- obvious thing twice rather than closing a panel you asked to keep.
	picker.filter:SetScript("OnEscapePressed", function(self)
		if self:GetText() ~= "" then self:SetText("") else self:ClearFocus() end
	end)
	-- The filter doubles as the load-by-name box (the header no longer has one).
	-- If what you typed is a confirmable atlas, a file ID, or a full Interface\
	-- path, Enter loads exactly that -- which is how atlases and typed paths get
	-- in now. Anything else (a partial word you were filtering by) means "load the
	-- top match", so filtering down to one row and pressing Enter still works.
	picker.filter:SetScript("OnEnterPressed", function(self)
		local text = (self:GetText() or ""):match("^%s*(.-)%s*$")
		local res = text ~= "" and ResolveInput(text)
		if res and (res.kind == "atlas" or res.kind == "fileid"
			or text:lower():sub(1, 10) == "interface\\") then
			frame:Load(text)
		else
			local first = picker.results and picker.results[1]
			if first then frame:Load(first.key) end
		end
	end)
	-- Says what the one box does, since it does two things now.
	picker.filter:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
		GameTooltip:SetText("Type to filter the list. Press Enter to load a path, "
			.. "file ID or atlas name directly.", nil, nil, nil, nil, true)
		GameTooltip:Show()
	end)
	picker.filter:SetScript("OnLeave", GameTooltip_Hide)

	picker.count = picker:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	picker.count:SetPoint("TOPLEFT", picker.filter, "BOTTOMLEFT", -4, -6)
	-- Stops short of the toggle: the two buttons end at x196 and a count running
	-- under them reads as a rendering fault rather than a long number.
	picker.count:SetWidth(PANEL_W - 190)
	picker.count:SetJustifyH("LEFT")
	picker.count:SetWordWrap(false)

	-- Sheets or art. The same filter box drives both, so the toggle is next to
	-- the count rather than being a third thing to find: type "housing", flip,
	-- and you're looking at the pieces instead of the files they live on.
	--
	-- Two lists rather than one merged one. 17,000 pieces of art would bury
	-- 2,500 sheets completely, and "which file is this on" and "what art exists"
	-- are different questions asked at different points in the same job.
	local MODES = { { "sheets", "Sheets" }, { "art", "Art" } }
	picker.modeButtons = {}
	for i = #MODES, 1, -1 do
		local key, label = MODES[i][1], MODES[i][2]
		local b = CreateFrame("Button", nil, picker, "UIPanelButtonTemplate")
		b:SetSize(58, 18)
		b:SetText(label)
		if i == #MODES then
			b:SetPoint("TOPRIGHT", picker.filter, "BOTTOMRIGHT", 4, -4)
		else
			b:SetPoint("RIGHT", picker.modeButtons[i + 1], "LEFT", -4, 0)
		end
		b:SetScript("OnClick", function() picker:SetMode(key) end)
		picker.modeButtons[i] = b
	end

	-- Art needs Atlases.lua. Without it the sheet list still works, so say the
	-- toggle is unavailable rather than letting it open an empty list that
	-- reads as a broken addon.
	if not ns.ATLASES then picker.modeButtons[2]:Disable() end

	function picker:SetMode(mode)
		if not ns.ATLASES then mode = "sheets" end
		self.mode = (mode == "art") and "art" or "sheets"
		TexturizerDB.browseMode = self.mode
		for i, def in ipairs(MODES) do
			if def[1] == self.mode then self.modeButtons[i]:LockHighlight()
			else self.modeButtons[i]:UnlockHighlight() end
		end
		self:Rebuild()
	end

	picker.rows = {}
	for i = 1, ROWS do
		local row = CreateFrame("Button", nil, picker)
		row:SetSize(PANEL_W - 28, ROW_H)
		if i == 1 then
			-- Off the filter rather than the count, because the mode buttons
			-- make that row taller than the text in it.
			row:SetPoint("TOPLEFT", picker.filter, "BOTTOMLEFT", -4, -28)
		else
			row:SetPoint("TOPLEFT", picker.rows[i - 1], "BOTTOMLEFT", 0, 0)
		end

		-- Marks the sheet that's currently loaded. With the panel staying open
		-- across picks, losing your place in a 2400-row list is the easiest
		-- thing in the world.
		row.current = row:CreateTexture(nil, "BACKGROUND")
		row.current:SetAllPoints()
		row.current:SetColorTexture(0.2, 1, 0.3, 0.15)
		row.current:Hide()

		-- A texture in the HIGHLIGHT layer is shown on mouseover by the client,
		-- which saves having to name a highlight texture file.
		local hl = row:CreateTexture(nil, "HIGHLIGHT")
		hl:SetAllPoints()
		hl:SetColorTexture(1, 0.82, 0, 0.18)

		-- Its own button on top of the row, so pinning something doesn't also
		-- load it. FavoritesIcon is a real file (922035 in the listfile), not a
		-- guessed path; unpinned is the same art desaturated and dimmed.
		row.star = CreateFrame("Button", nil, row)
		row.star:SetSize(14, 14)
		row.star:SetPoint("LEFT", 5, 0)
		row.star.tex = row.star:CreateTexture(nil, "ARTWORK")
		row.star.tex:SetAllPoints()
		row.star.tex:SetTexture("Interface\\Common\\FavoritesIcon")
		row.star:SetScript("OnClick", function()
			local key = rawget(row, "key")
			if not key then return end
			ToggleFavorite(key, rawget(row, "art"))
			picker:Rebuild()
		end)

		row.label = row:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
		row.label:SetPoint("LEFT", 24, 0)
		-- Leaves room for the detail column on the right: "494 art  1024x1024" is
		-- about 95px, and a label running under it looks like a rendering bug.
		row.label:SetWidth(PANEL_W - 178)
		row.label:SetJustifyH("LEFT")
		row.label:SetWordWrap(false) -- truncate rather than spill onto a second line

		row.detail = row:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
		row.detail:SetPoint("RIGHT", -8, 0)

		-- Deliberately does not close the panel. Picking is not a commitment,
		-- it's a look, and you usually want the next one straight after.
		row:SetScript("OnClick", function(self)
			local key = rawget(self, "key")
			if key then frame:Load(key) end
		end)

		-- Hovering a row previews its sheet. On the row itself, not the star, so
		-- leaving over the tiny star (a child, which fires the row's OnLeave when
		-- you enter it) can't strand the preview on screen.
		row:SetScript("OnEnter", function(self) picker:ShowPreview(self) end)
		row:SetScript("OnLeave", function() picker.preview:Hide() end)
		picker.rows[i] = row
	end

	-- Hover preview: the sheet under the cursor, drawn whole, off to the left of
	-- the list. Deliberately ONE texture, loaded only when a row's OnEnter fires
	-- -- which is once per row you move onto, the same cost as loading a sheet you
	-- clicked, i.e. nothing. A thumbnail on all ~36 rows at once is what would
	-- churn VRAM and hitch on every scroll; this shows exactly one at a time.
	local HOVER_SIZE = 190
	picker.preview = CreateFrame("Frame", nil, picker)
	picker.preview:SetSize(HOVER_SIZE, HOVER_SIZE)
	picker.preview:SetFrameLevel(picker:GetFrameLevel() + 20)
	picker.preview:Hide()

	picker.preview.bg = picker.preview:CreateTexture(nil, "BACKGROUND")
	picker.preview.bg:SetAllPoints()
	picker.preview.bg:SetColorTexture(0.04, 0.04, 0.05, 0.95)

	-- Centred and sized to the file's aspect, so a 2:1 sheet is a wide band in the
	-- box rather than a squashed square -- the backing shows the letterbox.
	picker.preview.tex = picker.preview:CreateTexture(nil, "ARTWORK")
	picker.preview.tex:SetPoint("CENTER")

	picker.preview.edge = CreateOutline(picker.preview, "BORDER", 1, 0.45, 0.45, 0.5, 0.9, 1)
	picker.preview.edge:SetRect(picker.preview, 0, 0, HOVER_SIZE, HOVER_SIZE)

	function picker:ShowPreview(row)
		-- rawget throughout: an empty row clears these to nil, and the test
		-- harness fabricates a no-op function for any absent field, so a plain
		-- read would slip a function past the guard. Real frames just return nil.
		local key = rawget(row, "key")
		if not key then self.preview:Hide(); return end
		local pv = self.preview

		-- An art row previews the piece itself, not the sheet it came off. That
		-- is the whole reason for browsing art: seeing "housing-decor-frame"
		-- spelt out tells you nothing, seeing it does.
		if rawget(row, "art") then
			pv.tex:SetTexCoord(0, 1, 0, 1) -- SetAtlas sets its own; undo a stale one
			pv.tex:SetAtlas(key)
		else
			pv.tex:SetTexCoord(0, 1, 0, 1)
			pv.tex:SetTexture(rawget(row, "source") or key)
		end

		local box = HOVER_SIZE - 8
		local w, h, dw, dh = rawget(row, "w"), rawget(row, "h"), box, box
		if w and h and w > 0 and h > 0 then
			if w >= h then dh = math.max(1, math.floor(box * h / w + 0.5))
			else dw = math.max(1, math.floor(box * w / h + 0.5)) end
		end
		-- A 32x32 icon blown up to fill a 182px box is a mush of four texels.
		-- Art is shown at its own size unless it's too big for the box, which
		-- also makes the size differences between pieces visible.
		if rawget(row, "art") and w and h and w < box and h < box then
			dw, dh = w, h
		end
		pv.tex:SetSize(dw, dh)

		-- To the left of the hovered row, which puts it over the main window --
		-- always on screen, since the list only exists alongside that window.
		pv:ClearAllPoints()
		pv:SetPoint("TOPRIGHT", row, "TOPLEFT", -8, 4)
		pv:Show()
	end

	picker:SetScript("OnMouseWheel", function(self, delta)
		self:SetOffset(self.offset - delta * 3)
	end)

	function picker:SetOffset(v)
		local limit = math.max(0, #(self.results or {}) - ROWS)
		self.offset = math.min(math.max(v, 0), limit)
		self:Update()
	end

	function picker:Rebuild()
		local needle = (self.filter:GetText() or ""):lower():match("^%s*(.-)%s*$")
		-- Rebuilding on every keystroke would otherwise leave you scrolled into
		-- a list that no longer has that many rows. Switching mode counts as a
		-- different list too, even when the filter didn't change.
		local keepOffset = (needle == self.needle and self.mode == self.builtMode)
		self.needle, self.builtMode = needle, self.mode

		if self.mode == "art" then self:RebuildArt(needle) else self:RebuildSheets(needle) end

		if not keepOffset then self.offset = 0 end
		self:SetOffset(self.offset)
	end

	-- The list's rows are reused from one rebuild to the next rather than made
	-- fresh. An empty filter is 2,500 rows, and building a new table for each on
	-- every keystroke threw away most of a megabyte a time. The pool only grows
	-- to the longest list this window has shown, and goes when the window does.
	-- `seen` is kept the same way; it's what stops a pinned or recent sheet
	-- appearing again further down.
	picker.results, picker.pool, picker.seen = {}, {}, {}

	function picker:ReleaseResults()
		self.results, self.pool, self.seen = {}, {}, {}
	end

	-- Empties the list for a rebuild without letting go of its tables.
	function picker:ClearResults()
		local results, seen = self.results, self.seen
		for i = #results, 1, -1 do
			seen[results[i].key] = nil
			results[i] = nil
		end
		self.truncated = false
	end

	-- The next row, or nil if that key is already listed. Every field a row can
	-- carry is written by the caller, so nothing from its last use survives.
	function picker:AddEntry(key, kind)
		if self.seen[key] then return nil end
		self.seen[key] = true
		local n = #self.results + 1
		local entry = self.pool[n]
		if not entry then
			entry = {}
			self.pool[n] = entry
		end
		self.results[n] = entry
		entry.key, entry.kind = key, kind
		return entry
	end

	local function AddSheet(key, kind, sheet)
		local entry = picker:AddEntry(key, kind)
		if not entry then return end
		sheet = sheet or SheetRow(key)
		-- A typed path has no row in the generated list, so it is its own label
		-- and knows nothing else about itself.
		entry.label = sheet and SheetLabel(sheet) or (key:gsub("^Interface\\", ""))
		entry.source = sheet and (sheet[1] ~= "" and sheet[1] or sheet[5]) or key
		entry.count, entry.w, entry.h = sheet and sheet[2], sheet and sheet[3], sheet and sheet[4]
		entry.id, entry.art = sheet and sheet[5], nil
	end

	-- No size carried: a piece of art's own pixel size comes from GetAtlasInfo,
	-- and asking for 17,000 of them to fill in a column that shows 35 would be
	-- the expensive way to learn nothing.
	local function AddArt(name, kind)
		if picker.seen[name] then return end
		if #picker.results >= MAX_ART_RESULTS then picker.truncated = true; return end
		local entry = picker:AddEntry(name, kind)
		entry.label, entry.art = name, true
		entry.source, entry.count, entry.w, entry.h, entry.id = nil, nil, nil, nil, nil
	end

	function picker:RebuildSheets(needle)
		self:ClearResults()
		local sheets, index = Sheets(), SheetIndex()

		-- Pinned first — that's what pinning is for — and they stay pinned to the
		-- top of a filtered list too, as long as they match it.
		for _, key in ipairs(TexturizerDB.favorites) do
			if needle == "" or key:lower():find(needle, 1, true) then AddSheet(key, "pinned") end
		end

		-- With no filter typed, what you've used recently is far more likely to
		-- be what you want than the alphabetical top of 2500 sheets.
		if needle == "" then
			for _, key in ipairs(TexturizerDB.recent) do AddSheet(key, "recent") end
		end

		for i = 1, #sheets do
			if needle == "" or index[i]:find(needle, 1, true) then
				AddSheet(SheetKey(sheets[i]), "sheet", sheets[i])
			end
		end
	end

	-- The same list over the art rather than the files. The sheet-level blobs do
	-- the rejecting: a needle that isn't on a sheet at all skips its names
	-- without ever splitting them, which is what keeps 17,000 names filterable
	-- on every keystroke.
	function picker:RebuildArt(needle)
		self:ClearResults()
		local sheets, index = Sheets(), ArtIndex()

		for _, name in ipairs(TexturizerDB.artFavorites) do
			if needle == "" or name:lower():find(needle, 1, true) then AddArt(name, "pinned") end
		end

		if needle == "" then
			for _, name in ipairs(TexturizerDB.artRecent) do AddArt(name, "recent") end
		end

		for i = 1, #sheets do
			if needle == "" or index[i]:find(needle, 1, true) then
				local id = sheets[i][5]
				local list = AtlasNames(id)
				if list then
					-- Matched against the precomputed lowercase names, which line
					-- up one for one with the real ones.
					local lower = needle ~= "" and LowerNames(i, id)
					for n, name in ipairs(list) do
						if not lower or lower[n]:find(needle, 1, true) then
							AddArt(name, "art")
						end
					end
				end
			end
			if self.truncated then break end
		end
	end

	function picker:Update()
		local results = self.results or {}
		local art = self.mode == "art"
		for i, row in ipairs(self.rows) do
			local entry = results[i + self.offset]
			row.key = entry and entry.key or nil
			row.art = entry and entry.art or nil
			row.source = entry and entry.source or nil
			-- Art rows get a wider label: an atlas name runs to 77 characters
			-- and the detail beside it is only "204x204", where a sheet row has
			-- to leave room for "499 art   2048x2048".
			row.label:SetWidth(art and (PANEL_W - 128) or (PANEL_W - 178))
			-- Carried for the hover preview's aspect; nil for a typed path with no
			-- row in the generated list, which the preview then shows square.
			row.w, row.h = entry and entry.w, entry and entry.h
			if entry then
				if entry.kind == "pinned" then
					row.label:SetText("|cff66ccff" .. entry.label .. "|r")
				elseif entry.kind == "recent" then
					row.label:SetText("|cffffd100" .. entry.label .. "|r")
				else
					row.label:SetText(entry.label)
				end

				if entry.art then
					-- A piece of art's real pixel size, asked for only for the
					-- rows on screen. The preview reads these back too, which is
					-- why they're written onto the row.
					local info = C_Texture.GetAtlasInfo(entry.key)
					row.w, row.h = info and info.width, info and info.height
					row.detail:SetText(info and ("%dx%d"):format(info.width or 0, info.height or 0)
						or "|cffff7f7fnot in this client|r")
				elseif entry.count then
					row.detail:SetText(("%d art   %dx%d"):format(entry.count, entry.w, entry.h))
				else
					-- Anything typed by hand rather than picked has no row in
					-- the generated list, so there's nothing to say about it.
					row.detail:SetText(entry.kind == "sheet" and "" or entry.kind)
				end

				local pinned = IsFavorite(entry.key, entry.art)
				row.star.tex:SetDesaturated(not pinned)
				row.star.tex:SetAlpha(pinned and 1 or 0.3)
				-- "You are here" follows the sheet, not the string: picking art
				-- off a sheet makes state.path an atlas name, and the row for
				-- the sheet you're still looking at should stay marked.
				row.current:SetShown(entry.key == frame.state.path
					or (not entry.art and entry.id ~= nil and entry.id == frame.fileID))
				row:Show()
			else
				row:Hide()
			end
		end

		local total = #results
		local noun = art and "pieces" or "sheets"
		if total == 0 then
			self.count:SetText("|cffff7f7fnothing matches|r")
		elseif self.truncated then
			self.count:SetText(("%d-%d of %d+   —   narrow the filter"):format(
				self.offset + 1, math.min(self.offset + ROWS, total), total))
		elseif total <= ROWS then
			self.count:SetText(("%d %s"):format(total, noun))
		else
			self.count:SetText(("%d-%d of %d   —   scroll for more"):format(
				self.offset + 1, math.min(self.offset + ROWS, total), total))
		end
	end

	-- The filter is deliberately not cleared here. Reopening the panel mid-task
	-- and losing the search you were working through is worse than the odd stale
	-- one, which is a single Escape away.
	picker:SetScript("OnShow", function(self)
		self:SetMode(TexturizerDB.browseMode) -- also rebuilds
		self.filter:SetFocus()
	end)
	-- The preview holds a whole sheet, and a hidden texture still keeps its file
	-- referenced, so the last one you hovered would sit in video memory for the
	-- rest of the session. Every show sets it again first, so clearing is free.
	picker.preview:SetScript("OnHide", function(self) self.tex:SetTexture(nil) end)
	picker:SetScript("OnHide", function(self)
		self.filter:ClearFocus()
		-- Explicitly, not via the preview's own OnHide: that only fires if it was
		-- visible, and one left flagged as shown would come back empty on reopen.
		self.preview:Hide()
		self.preview.tex:SetTexture(nil)
	end)

	function frame:SetBrowseOpen(open)
		TexturizerDB.browseOpen = open and true or false
		self.picker:SetShown(TexturizerDB.browseOpen)
		self.browse:SetText(TexturizerDB.browseOpen and "Hide sheet list"
			or "Browse sprite sheets")
	end

	-- Art mode needs Atlases.lua. Without it the grid still works on everything,
	-- so the toggle goes dead rather than offering a mode with nothing in it.
	if not ns.ATLASES then frame.pickToggle:Disable() end

	local sheetCount = #Sheets()
	if sheetCount > 0 then
		if ns.ATLASES then
			frame.browseHint:SetText(("%d sheets and the art on them"):format(sheetCount))
		else
			frame.browseHint:SetText(("%d sheets, filter as you type"):format(sheetCount))
		end
	else
		-- Sheets.lua didn't load. Say so rather than opening an empty list that
		-- looks like the addon is broken.
		frame.browse:Disable()
		frame.browseHint:SetText("|cffff7f7fSheets.lua is missing|r")
	end

	----------------------------------------------------------------------------
	-- Footer: the selected piece, magnified and adjustable
	----------------------------------------------------------------------------

	-- A fixed-size well, so nothing below it moves, with the plate and its edge
	-- drawn at the crop's own shape inside. Letterboxing the image inside a
	-- permanent square still says "square" — the box has to change shape too.
	frame.previewWell = CreateFrame("Frame", nil, frame)
	frame.previewWell:SetSize(PREVIEW, PREVIEW)
	frame.previewWell:SetPoint("TOPLEFT", frame.sheetArea, "BOTTOMLEFT", 0, -12)

	frame.previewPlate = frame:CreateTexture(nil, "BACKGROUND")
	frame.previewPlate:SetPoint("CENTER", frame.previewWell, "CENTER")
	frame.previewPlate:SetColorTexture(0.04, 0.04, 0.05, 0.95)

	-- Same flat edge as the sheet, in the selection's green, so it reads as "this
	-- panel is that box up there".
	frame.previewEdge = CreateOutline(frame, "BORDER", 1, 0.2, 1, 0.3, 0.8, 1)

	frame.preview = frame:CreateTexture(nil, "ARTWORK")
	frame.preview:SetPoint("CENTER", frame.previewWell, "CENTER")

	-- What the path box actually resolved to. Worth its own line: an atlas name
	-- and a mistyped path look identical until something says which happened.
	frame.status = frame:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall")
	frame.status:SetPoint("TOPLEFT", frame.previewWell, "TOPRIGHT", 12, -2)
	frame.status:SetWidth(SHEET - 80)
	frame.status:SetJustifyH("LEFT")

	-- Fixed bottom edge, anchored to the plate rather than to the status line, so
	-- text appearing and vanishing on hover doesn't shuffle the footer.
	frame.hoverLabel = frame:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	frame.hoverLabel:SetPoint("BOTTOMLEFT", frame.previewWell, "BOTTOMRIGHT", 12, 2)
	frame.hoverLabel:SetWidth(SHEET - 80)
	frame.hoverLabel:SetJustifyH("LEFT")

	local STEP = 0.05
	local nudges = {
		{ "<", -STEP, 0, 0 }, { ">", STEP, 0, 0 },
		{ "^", 0, -STEP, 0 }, { "v", 0, STEP, 0 },
		{ "+", 0, 0, STEP },  { "-", 0, 0, -STEP },
	}

	frame.cropLabel = frame:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
	frame.cropLabel:SetPoint("TOPLEFT", frame.previewWell, "BOTTOMLEFT", 2, -14)
	frame.cropLabel:SetText("crop")

	frame.nudgeButtons = {}
	for i, def in ipairs(nudges) do
		local b = MakeButton(def[1], 24, function()
			frame.state.dx = frame.state.dx + def[2]
			frame.state.dy = frame.state.dy + def[3]
			frame.state.pad = frame.state.pad + def[4]
			frame.state.mode = "cell"
			frame:Refresh()
		end)
		if i == 1 then
			b:SetPoint("TOPLEFT", frame.previewWell, "BOTTOMLEFT", 52, -10)
		else
			b:SetPoint("LEFT", frame.nudgeButtons[i - 1], "RIGHT", 4, 0)
		end
		frame.nudgeButtons[i] = b
	end

	frame.recentre = MakeButton("Reset", 60, function()
		frame.state.dx, frame.state.dy, frame.state.pad = 0, 0, 0
		frame.state.mode = "cell"
		frame:Refresh()
	end)
	frame.recentre:SetPoint("LEFT", frame.nudgeButtons[#nudges], "RIGHT", 8, 0)

	-- Drag on the sheet to span cells; this is the same thing typed, and the
	-- readout for whatever's currently selected.
	frame.sizeLabel = frame:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
	frame.sizeLabel:SetPoint("LEFT", frame.recentre, "RIGHT", 12, 0)
	frame.sizeLabel:SetText("size")

	frame.sizeBox = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
	frame.sizeBox:SetSize(46, 20)
	frame.sizeBox:SetPoint("LEFT", frame.sizeLabel, "RIGHT", 10, 0)
	frame.sizeBox:SetAutoFocus(false)
	frame.sizeBox:SetScript("OnEnterPressed", function(self)
		local spanC, spanR = ParseGrid(self:GetText())
		if spanC then
			frame.state.spanCols, frame.state.spanRows = spanC, spanR
			frame.state.mode = "cell"
		end
		frame:Refresh()
		self:ClearFocus()
	end)
	frame.sizeBox:SetScript("OnEscapePressed", function(self)
		frame:Refresh()
		self:ClearFocus()
	end)

	----------------------------------------------------------------------------
	-- Output format
	----------------------------------------------------------------------------

	frame.formatLabel = frame:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
	frame.formatLabel:SetPoint("TOPLEFT", frame.cropLabel, "BOTTOMLEFT", 0, -14)
	frame.formatLabel:SetText("copy as")

	frame.formatButtons = {}
	for i, key in ipairs(FORMAT_ORDER) do
		-- Back to 58 now the name box is gone: five buttons at this width end at
		-- x378, comfortably inside the 400 the sheet occupies.
		local b = MakeButton(FORMATS[key].label, 58, function()
			frame.state.format = key
			frame:Refresh()
		end)
		if i == 1 then
			b:SetPoint("TOPLEFT", frame.nudgeButtons[1], "BOTTOMLEFT", 0, -8)
		else
			b:SetPoint("LEFT", frame.formatButtons[i - 1], "RIGHT", 4, 0)
		end
		frame.formatButtons[i] = b
	end

	-- The snippet is in an EditBox rather than a label so it can be selected and
	-- copied with Ctrl+C, which is the entire point of the addon. Addons can't
	-- write to the system clipboard, so this is as close to a Copy button as the
	-- API allows: clicking it selects the whole line, leaving only Ctrl+C to do.
	frame.snippet = CreateFrame("EditBox", nil, frame, "InputBoxTemplate")
	frame.snippet:SetSize(SHEET - 10, 20)
	-- Anchored to the row label, not to the buttons: the buttons are indented
	-- past the label column, and hanging a full-width box off them would put its
	-- right edge outside the window.
	frame.snippet:SetPoint("TOPLEFT", frame.formatLabel, "BOTTOMLEFT", 4, -10)
	frame.snippet:SetAutoFocus(false)
	frame.snippet:SetScript("OnEscapePressed", frame.snippet.ClearFocus)
	frame.snippet:SetScript("OnEditFocusGained", function(self) self:HighlightText() end)
	-- Typing in it would be meaningless, so put back what it's meant to show.
	frame.snippet:SetScript("OnEditFocusLost", function(self)
		self:HighlightText(0, 0)
		frame:Refresh()
	end)

	-- Renders the current crop as a real, draggable object in the UI. Sits where
	-- the removed hint line was. The addon draws it directly, so it's the honest
	-- way to see a pick in game -- nothing is copied, pasted or run.
	frame.test = MakeButton("Test in UI", 96, function() frame:ShowTest() end)
	frame.test:SetPoint("TOPLEFT", frame.snippet, "BOTTOMLEFT", -4, -6)

	frame.testHint = frame:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall")
	frame.testHint:SetPoint("LEFT", frame.test, "RIGHT", 8, 0)
	frame.testHint:SetText("drops it on screen — drag to move, right-click to dismiss")

	----------------------------------------------------------------------------

	-- Columns and rows are decided independently, so a 40x6 grid still draws its
	-- six row lines even though forty columns is too dense to draw. Whether it's
	-- too dense is judged on how far apart the lines land *on screen*, so zooming
	-- in brings back the lines a coarse view had to drop.
	local function LayoutGridLines(cols, rows)
		local vx, vy, span = ViewRect(frame.state)
		-- Per axis against the sheet's own size. On a 1:4 file the rows are
		-- drawn into a quarter of the height, so they thin out into a mesh far
		-- sooner than the columns do — which is exactly the right answer.
		local sw, sh = frame.sheet:GetWidth(), frame.sheet:GetHeight()
		local colPx, rowPx = sw / (cols * span), sh / (rows * span)
		local drawCols, drawRows = colPx >= MIN_CELL_PX, rowPx >= MIN_CELL_PX

		-- Only the lines inside the view need drawing, which is also what keeps
		-- a 128-column grid within the pool once it's zoomed enough to see.
		local firstCol = math.floor(vx * cols) + 1
		local firstRow = math.floor(vy * rows) + 1

		for i = 1, MAX_GRID_LINES do
			local v, h = frame.gridLines.v[i], frame.gridLines.h[i]

			local col = firstCol + i - 1
			if drawCols and col < cols then
				local at = (col / cols - vx) / span * sw
				v:ClearAllPoints()
				v:SetPoint("TOPLEFT", frame.sheet, "TOPLEFT", at, 0)
				v:SetColorTexture(1, 1, 1, colPx >= 24 and 0.22 or 0.12)
				v:SetShown(at < sw)
			else
				v:Hide()
			end

			local row = firstRow + i - 1
			if drawRows and row < rows then
				local at = (row / rows - vy) / span * sh
				h:ClearAllPoints()
				h:SetPoint("TOPLEFT", frame.sheet, "TOPLEFT", 0, -at)
				h:SetColorTexture(1, 1, 1, rowPx >= 24 and 0.22 or 0.12)
				h:SetShown(at < sh)
			else
				h:Hide()
			end
		end
	end

	-- Changing the grid keeps you looking at the same part of the sheet. The
	-- index means a different cell under a new grid, but the point it covered
	-- hasn't moved, so re-find whichever cell now contains it. Tuning a grid
	-- towards the art is the main use, and snapping back to cell 0 every time
	-- would make that unusable.
	function frame:SetGrid(cols, rows)
		local state = self.state
		local cx = (state.index % state.cols + 0.5) / state.cols
		local cy = (math.floor(state.index / state.cols) + 0.5) / state.rows

		state.cols, state.rows = cols, rows
		local col = math.min(math.floor(cx * cols), cols - 1)
		local row = math.min(math.floor(cy * rows), rows - 1)
		state.index = row * cols + col
		-- A span counted in cells means something else entirely once the cells
		-- change size, so it goes back to one rather than silently resizing.
		state.spanCols, state.spanRows = 1, 1
		state.mode = "cell"
		self:Refresh()
	end

	-- Everything that depends on where the view is, and nothing that doesn't.
	-- Split out from Refresh because panning calls it every frame.
	function frame:UpdateView()
		local state, res = self.state, self.res
		local vx, vy, span = ViewRect(state)
		local art = state.pick == "art" and artRects

		self.sheet.tex:SetTexCoord(vx, vx + span, vy, vy + span)

		-- In art mode the grid isn't what you're picking from, so a lattice over
		-- the outlines is noise drawn on top of the answer. Same for the cell
		-- selection: what's selected is an atlas, and atlasBox marks that.
		if art then
			for i = 1, MAX_GRID_LINES do
				self.gridLines.v[i]:Hide()
				self.gridLines.h[i]:Hide()
			end
			self.selection:Hide()
		else
			LayoutGridLines(state.cols, state.rows)
			local _, _, spanC, spanR = CellSpan(state)
			PlaceBox(self.selection, state.index, spanC, spanR)
		end

		-- Outline the named atlas where it sits on its sheet.
		if res.kind == "atlas" then
			PlaceRect(self.atlasBox, res.left, res.top,
				res.right - res.left, res.bottom - res.top)
		else
			self.atlasBox:Hide()
		end

		-- Every piece of art in view, outlined up to the cap. Counted past it as
		-- well as drawn up to it: what's left out stays clickable, and the hint
		-- says how much of it there is rather than the sheet quietly looking
		-- like it holds 96 things.
		local drawn, inView = 0, 0
		if art then
			for _, rect in ipairs(artRects) do
				if rect.r > vx and rect.l < vx + span
					and rect.b > vy and rect.t < vy + span then
					inView = inView + 1
					if drawn < MAX_ART_OUTLINES then
						drawn = drawn + 1
						local outline = self.artOutlines[drawn]
						if not outline then
							outline = CreateOutline(self.sheet, "ARTWORK", 2,
								0.3, 0.7, 1, 0.45, 1)
							self.artOutlines[drawn] = outline
						end
						PlaceRect(outline, rect.l, rect.t,
							rect.r - rect.l, rect.b - rect.t)
					end
				end
			end
		end
		for i = drawn + 1, #self.artOutlines do self.artOutlines[i]:Hide() end

		-- Only when it changes: this runs every frame while panning.
		if drawn ~= artDrawn or inView ~= artInView then
			artDrawn, artInView = drawn, inView
			self:UpdateHint()
		end

		hovered, hoveredArt, dragOver = nil, nil, nil
		self.hover:Hide()
	end

	-- What the grid row says under the controls. It's the one line that has to
	-- explain two different ways of picking, so it changes with the mode rather
	-- than describing a grid you aren't using.
	function frame:UpdateHint()
		if self.state.pick ~= "art" then
			self.gridHint:SetText("cells — click or drag")
		elseif not artRects then
			self.gridHint:SetText("|cffff7f7fno named art|r")
		elseif (artDrawn or 0) < (artInView or 0) then
			self.gridHint:SetText(("|cffffd100%d of %d|r — zoom in")
				:format(artDrawn, artInView))
		else
			self.gridHint:SetText(("%d pieces — click one"):format(artInView or 0))
		end
	end

	function frame:ShowZoom()
		local zoom = self.state.zoom or 1
		if zoom > 1 then
			self.hoverLabel:SetText(("zoom %dx  —  right-drag to pan, wheel out to fit")
				:format(zoom))
		else
			self.hoverLabel:SetText("wheel over the sheet to zoom in")
		end
	end

	-- A live render of the current crop, created once and reused. This is the
	-- honest way to see a pick in game: the addon builds the texture itself, with
	-- nothing copied or run. Left-drag to move it, drag the corner to resize it
	-- (aspect locked to the crop, so it never distorts), right-click to dismiss.
	function frame:ShowTest()
		local res, state = self.res, self.state
		if not res or not res.source then return end

		-- rawget, not self.testObject: the test harness fabricates a no-op function
		-- for any unset field, so a plain read would look "already built" on the
		-- first call. Real frames just return nil, so this is a harness guard that
		-- costs nothing in game.
		local obj = rawget(self, "testObject")
		if not obj then
			obj = CreateFrame("Frame", "TexturizerTestObject", UIParent)
			obj:SetFrameStrata("FULLSCREEN_DIALOG")
			obj:SetClampedToScreen(true)
			obj:SetMovable(true)
			obj:EnableMouse(true)
			obj:RegisterForDrag("LeftButton")
			obj:SetScript("OnDragStart", obj.StartMoving)
			obj:SetScript("OnDragStop", obj.StopMovingOrSizing)
			obj:SetScript("OnMouseUp", function(self, button)
				if button == "RightButton" then
					-- Let go of the sheet, and of a resize still in progress.
					-- ShowTest sets the texture again before it shows this, so
					-- nothing is lost; left set, the file stays in video memory.
					-- Here rather than OnHide, because hiding the whole UI hides
					-- this too and it has to come back intact.
					self.grip:SetScript("OnUpdate", nil)
					self.tex:SetTexture(nil)
					self:Hide()
				end
			end)
			obj:SetPoint("CENTER")

			-- A dark backing so art with transparent edges is still visible and
			-- grabbable, and a green border -- the selection's colour -- so a
			-- small crop is easy to find and drag.
			obj.bg = obj:CreateTexture(nil, "BACKGROUND")
			obj.bg:SetAllPoints()
			obj.bg:SetColorTexture(0.04, 0.04, 0.05, 0.9)
			obj.edge = CreateOutline(obj, "OVERLAY", 1, 0.2, 1, 0.3, 0.9, 1)
			-- The border is drawn to an explicit size rather than anchored, so it
			-- has to be redrawn whenever a resize changes the frame.
			obj:SetScript("OnSizeChanged", function(self, w, h)
				self.edge:SetRect(self, 0, 0, w, h)
			end)

			obj.tex = obj:CreateTexture(nil, "ARTWORK")
			obj.tex:SetAllPoints()

			-- Above it, so what it is and how to move, size or close it isn't a
			-- mystery the first time it appears.
			obj.caption = obj:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
			obj.caption:SetPoint("BOTTOM", obj, "TOP", 0, 4)
			obj.caption:SetText("drag to move  ·  corner to resize  ·  right-click to close")

			-- A grip in the bottom-right corner. Dragging it resizes the object,
			-- but the aspect is locked to the crop's own ratio -- you scale the
			-- same picture up or down, never stretch it -- so it always shows the
			-- art as it really looks. Driven by hand, because the built-in
			-- StartSizing only does free (aspect-breaking) resize. Width follows
			-- the cursor; height is derived from the locked ratio.
			obj.grip = CreateFrame("Button", nil, obj)
			obj.grip:SetSize(16, 16)
			obj.grip:SetPoint("BOTTOMRIGHT", 0, 0)
			obj.grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
			obj.grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
			obj.grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
			obj.grip:SetScript("OnMouseDown", function(self)
				local startX = GetCursorPosition() / obj:GetEffectiveScale()
				local startW = obj:GetWidth()
				self:SetScript("OnUpdate", function()
					local aspect = obj.aspect or 1
					local w = startW + (GetCursorPosition() / obj:GetEffectiveScale() - startX)
					local h = w / aspect
					-- Keep both sides grabbable while preserving the ratio.
					if w < 24 then w, h = 24, 24 / aspect end
					if h < 24 then w, h = 24 * aspect, 24 end
					obj:SetSize(w, h)
				end)
			end)
			obj.grip:SetScript("OnMouseUp", function(self) self:SetScript("OnUpdate", nil) end)

			-- 12.1 put radial masking on textures directly, so "does this work
			-- as a sweep?" can be answered here instead of by leaving the tool
			-- and writing a cooldown hack. A lot of what is worth lifting off
			-- these sheets is rings, arcs and circular frames, and that is the
			-- question they raise.
			--
			-- Built only when the client has the API, so on anything older the
			-- slider simply isn't there rather than erroring on first drag.
			-- Deliberately no template: OptionsSliderTemplate wants $parent-named
			-- children, which means naming this frame globally to get a label.
			if obj.tex.SetRadialProgressBarPercent then
				local slider = CreateFrame("Slider", nil, obj)
				slider:SetOrientation("HORIZONTAL")
				slider:SetSize(140, 16)
				slider:SetPoint("TOP", obj, "BOTTOM", 0, -10)
				slider:SetMinMaxValues(0, 1)
				slider:SetValueStep(0.01)
				slider:SetObeyStepOnDrag(true)
				slider:SetThumbTexture("Interface\\Buttons\\UI-SliderBar-Button-Horizontal")

				slider.track = slider:CreateTexture(nil, "BACKGROUND")
				slider.track:SetPoint("LEFT")
				slider.track:SetPoint("RIGHT")
				slider.track:SetHeight(4)
				slider.track:SetColorTexture(0.2, 1, 0.3, 0.35)

				slider.label = slider:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
				slider.label:SetPoint("TOP", slider, "BOTTOM", 0, -2)

				slider:SetScript("OnValueChanged", function(self, value)
					frame.state.radial = value
					obj.tex:SetRadialProgressBarPercent(value)
					self.label:SetText(("radial sweep %d%%"):format(
						math.floor(value * 100 + 0.5)))
				end)
				obj.radial = slider
			end

			self.testObject = obj
		end

		local pw, ph
		if state.mode == "atlas" and res.atlas then
			obj.tex:SetAtlas(res.atlas)
			pw, ph = res.width or 64, res.height or 64
		else
			local l, r, ct, cb = CellCoords(state)
			obj.tex:SetTexture(res.source)
			obj.tex:SetTexCoord(l, r, ct, cb)
			pw = math.max(1, math.floor((r - l) * (self.fileW or ASSUMED_FILE_SIZE) + 0.5))
			ph = math.max(1, math.floor((cb - ct) * (self.fileH or ASSUMED_FILE_SIZE) + 0.5))
		end
		-- Lock the frame to the crop's real aspect and scale it up so the smaller
		-- side clears a grabbable minimum -- never distorted into a square. The
		-- grip resize keeps this same ratio.
		obj.aspect = pw / ph
		local fit = math.max(1, 32 / math.min(pw, ph))
		local w, h = pw * fit, ph * fit
		obj:SetSize(w, h)
		obj.edge:SetRect(obj, 0, 0, w, h)

		-- Re-applied on every show rather than left to the slider: SetTexture
		-- and SetAtlas above both reset the mask, so a slider sitting at 40%
		-- would otherwise be describing an object that isn't masked at all.
		local radial = rawget(obj, "radial")
		if radial then
			local value = state.radial or 1
			radial:SetValue(value)
			obj.tex:SetRadialProgressBarPercent(value)
			radial.label:SetText(("radial sweep %d%%"):format(math.floor(value * 100 + 0.5)))
		end

		obj:Show()
	end

	-- Read the path box, work out what it points at, and show it.
	function frame:Load(text)
		text = text and text:match("^%s*(.-)%s*$") or ""
		if text == "" then return end
		self.state.path = text
		self.res = ResolveInput(text)
		-- Sheets and art keep separate histories, so picking art doesn't push
		-- atlas names into a list of sheets where loading one shows a sheet with
		-- no row in it.
		PushRecent(text, self.res.kind == "atlas")
		-- A new sheet starts fitted. Carrying a zoomed-in corner across to a
		-- different image lands you somewhere arbitrary with no way to tell.
		self.state.zoom, self.state.panX, self.state.panY = 1, 0, 0
		-- An atlas name is already a complete answer, so lead with SetAtlas and
		-- fall back to the grid only once a cell is actually clicked.
		self.state.mode = (self.res.kind == "atlas") and "atlas" or "cell"
		self:Refresh()
	end

	function frame:Refresh()
		local state, res = self.state, self.res

		-- The hover box is cached by cell index, and a grid change makes the same
		-- index mean a different rect, so drop the cache whenever anything moves.
		hovered = nil
		self.hover:Hide()

		self.sheet.tex:SetTexture(res.source)

		-- Real pixel dimensions, when anything knows them: the atlas carries its
		-- own, and the generated list carries every sheet's. Resolved here rather
		-- than down beside the preview because the sheet's *shape* comes from
		-- them, and everything UpdateView places is measured against that shape.
		local fileW, fileH = res.fileW, res.fileH
		if not fileW then fileW, fileH = SheetDims(res.source) end
		self.fileW, self.fileH = fileW, fileH
		self:SetSheetAspect(fileW, fileH)

		-- Which sheet this is, whatever it was addressed as. The browse list
		-- marks its row from this, and art mode looks its art up by it.
		self.fileID = SheetID(res.source)

		-- Only in art mode: asking the client for a few hundred rectangles is
		-- cheap once and pointless if nothing is going to draw them.
		self:BuildRects(state.pick == "art" and self.fileID or nil)
		self.pickToggle:SetText(state.pick == "art" and "Pick: art" or "Pick: grid")
		-- Forces UpdateView to re-run the hint, which is otherwise only touched
		-- when the counts move — and they don't when the sheet changes under a
		-- view that happens to hold the same number of pieces.
		artDrawn, artInView = nil, nil

		self:UpdateView()

		-- Skip while either box is being typed in, so Refresh doesn't clobber a
		-- half-entered number out from under the cursor.
		if not self.gridColsBox:HasFocus() and not self.gridRowsBox:HasFocus() then
			self.gridColsBox:SetText(tostring(state.cols))
			self.gridColsBox:SetCursorPosition(0)
			self.gridRowsBox:SetText(tostring(state.rows))
			self.gridRowsBox:SetCursorPosition(0)
		end

		for i, key in ipairs(FORMAT_ORDER) do
			if key == state.format then self.formatButtons[i]:LockHighlight()
			else self.formatButtons[i]:UnlockHighlight() end
		end

		local _, _, spanC, spanR = CellSpan(state)

		if not self.sizeBox:HasFocus() then
			self.sizeBox:SetText(("%dx%d"):format(spanC, spanR))
			self.sizeBox:SetCursorPosition(0)
		end

		self.preview:SetTexture(res.source)
		local cropW, cropH
		if state.mode == "atlas" and res.kind == "atlas" then
			self.preview:SetTexCoord(res.left, res.right, res.top, res.bottom)
			cropW, cropH = res.right - res.left, res.bottom - res.top
		else
			local l, r, t, b = CellCoords(state)
			self.preview:SetTexCoord(l, r, t, b)
			cropW, cropH = r - l, b - t
		end

		-- Fit the preview to the crop's own shape instead of forcing it into a
		-- square. A background strip can be eight to one, and squaring it up
		-- misrepresents the one thing the preview exists to show. The crop is in
		-- fractions of the file, so the true ratio needs the file's pixel size;
		-- without it, assume square and at least get the relative shape right.
		local aspect = 1
		if cropW > 0 and cropH > 0 then
			aspect = (cropW * (fileW or 1)) / (cropH * (fileH or 1))
		end

		local inner = PREVIEW - 4
		local pw, ph
		if aspect >= 1 then pw, ph = inner, math.max(2, inner / aspect)
		else pw, ph = math.max(2, inner * aspect), inner end
		self.preview:SetSize(pw, ph)

		-- The plate and its edge take the same shape, centred in the well.
		self.previewPlate:SetSize(pw + 4, ph + 4)
		self.previewEdge:SetRect(self.previewWell,
			(PREVIEW - pw - 4) / 2, (PREVIEW - ph - 4) / 2, pw + 4, ph + 4)

		local status
		if res.kind == "atlas" then
			status = ("|cff66ccffatlas|r %s — %dx%d, on file %s")
				:format(res.atlas, res.width or 0, res.height or 0, tostring(res.source))
		elseif res.kind == "fileid" then
			status = ("|cff66ccfffile ID|r %d"):format(res.source)
		elseif fileW then
			status = ("|cff66ccffsheet|r %dx%d pixels"):format(fileW, fileH)
		else
			status = "|cff888888file path — nothing in the API can confirm a texture "
				.. "file exists; a blank sheet usually means a typo.|r"
		end
		-- Markup is the one format that can be quietly approximate, so say when
		-- it's working from an assumed texture size rather than a real one. It
		-- goes here rather than under the snippet because this line is about
		-- what we know, and the line down there has no room to spare.
		if state.format == "markup" and state.mode ~= "atlas" and not fileW then
			status = status .. ("\n|cff888888markup is assuming %dpx — the crop is still "
				.. "right, the numbers just aren't the file's own.|r"):format(ASSUMED_FILE_SIZE)
		end

		self.status:SetText(status)

		self.snippet:SetText(Snippet(state, res, fileW, fileH))
		self.snippet:SetCursorPosition(0)

		-- Keeps the panel's "you are here" marker honest when the sheet was
		-- changed from somewhere other than the list.
		if self.picker:IsShown() then self.picker:Update() end
	end

	-- A hidden texture keeps its file referenced, so a closed window would hold
	-- a sheet of up to 2048x2048 in video memory for the rest of the session.
	-- Let go of it on the way out and put it back on the way in. Refresh rather
	-- than just the texture: it's what sets the crop and everything else from
	-- state, and it's also what brings the sheet back after the whole UI was
	-- hidden (Alt+Z, a cinematic), which never goes through the slash command.
	frame:SetScript("OnHide", function(self)
		self.sheet.tex:SetTexture(nil)
		self.preview:SetTexture(nil)
		-- A drag, pan or resize still held when the window closes can miss its
		-- mouse-up, and would carry on following the cursor on reopen.
		panFrom, dragFrom, dragOver = nil, nil, nil
		self.sizer:SetScript("OnUpdate", nil)
		-- A hidden sheet isn't under the cursor. Showing it again under one
		-- fires OnEnter, which starts the poll back up.
		overSheet = false
		StopPolling()
		-- Everything built from the catalogue goes with the window, down to the
		-- list's rows. Reopening rebuilds what it needs in a few milliseconds.
		ReleaseCatalogue()
		rectCache, artRects = {}, nil
		self.picker:ReleaseResults()
	end)
	frame:SetScript("OnShow", function(self) self:Refresh() end)

	frame:Hide()
	return frame
end

--------------------------------------------------------------------------------
-- Saved variables, events, slash command
--------------------------------------------------------------------------------

local defaults = {
	point = "CENTER", relPoint = "CENTER", x = 0, y = 0,
	scale = 1,
	recent = {},
	favorites = {},
	-- Art keeps its own pins and history. They're both lists of strings, so one
	-- pair would work and would then mix atlas names into the sheet list.
	artRecent = {},
	artFavorites = {},
	browseOpen = true, -- it's the main way in, so it's open until you close it
	browseMode = "sheets",
	state = { path = DEFAULT_PATH, cols = 16, rows = 16, index = 0,
		spanCols = 1, spanRows = 1, zoom = 1, panX = 0, panY = 0,
		dx = 0, dy = 0, pad = 0, mode = "cell", format = "lua", varName = "tex",
		-- Grid, not art, for a new profile: it's the mode that works on every
		-- sheet, and art mode announces itself well enough from the toggle.
		pick = "grid", radial = 1 },
}

local function ApplyDefaults(target, source)
	for k, v in pairs(source) do
		if type(v) == "table" then
			if type(target[k]) ~= "table" then target[k] = {} end
			ApplyDefaults(target[k], v)
		elseif target[k] == nil then
			target[k] = v
		end
	end
end

local loader = CreateFrame("Frame")
loader:RegisterEvent("ADDON_LOADED")
loader:SetScript("OnEvent", function(self, _, name)
	if name ~= ADDON then return end
	-- Every addon loaded after this one, Blizzard's load-on-demand ones through
	-- the whole session included, would otherwise still call in here for nothing.
	self:UnregisterEvent("ADDON_LOADED")
	-- Dev vs live saved variables. A DEV build carries "[DEV]" in its Title (the
	-- gitignored dev loader) and declares its own TexturizerDevDB, so dev experiments never
	-- touch a live profile and both copies can sit installed side by side.
	local isDev = C_AddOns and C_AddOns.GetAddOnMetadata
		and ((C_AddOns.GetAddOnMetadata(ADDON, "Title") or ""):find("%[DEV%]") ~= nil)
	if isDev then TexturizerDB = TexturizerDevDB end
	TexturizerDB = TexturizerDB or {}

	-- The grid used to be one number, back when cells were always square. Carry
	-- it across before the defaults land, or a saved 64 silently becomes 16.
	local state = TexturizerDB.state
	if state and state.grid and not state.cols then
		state.cols, state.rows = state.grid, state.grid
		state.grid = nil
	end
	-- The standalone-render format ("frame", then "run") was removed in favour of
	-- the Test button. Point any saved selection at a format that still exists.
	if state and (state.format == "frame" or state.format == "run") then
		state.format = "lua"
	end

	ApplyDefaults(TexturizerDB, defaults)
	if isDev then TexturizerDevDB = TexturizerDB end   -- persist to the dev saved variable
end)

-- /texture is the one to reach for -- the addon's own name is awkward to type.
-- /tex is the short form, /texturizer kept for anyone who guesses the full name.
SLASH_TEXTURIZER1 = "/texture"
SLASH_TEXTURIZER2 = "/tex"
SLASH_TEXTURIZER3 = "/texturizer"

SlashCmdList.TEXTURIZER = function(msg)
	local f = Build()

	f:ClearAllPoints()
	f:SetPoint(TexturizerDB.point, UIParent, TexturizerDB.relPoint,
		TexturizerDB.x, TexturizerDB.y)
	f:SetScale(TexturizerDB.scale or 1)

	f:SetBrowseOpen(TexturizerDB.browseOpen)

	msg = msg and msg:match("^%s*(.-)%s*$") or ""
	if msg ~= "" then
		-- Anything typed is treated as a texture path, file ID or atlas name, so
		-- you can jump straight to a sheet without going via the box.
		f:Load(msg)
	else
		f:Refresh()
	end

	f:Show()
end
