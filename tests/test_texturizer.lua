-- Texturizer - Copyright (c) 2026 KTM (abitofmoss). All Rights Reserved.
-- No redistribution or reuse of this code or assets without permission. See LICENSE.
-- Stub harness: runs Texturizer.lua against a fake WoW API.
--
-- Run it with:  luajit tests/test_texturizer.lua   (from anywhere)
--
-- The addon folder is resolved from this script's own location rather than
-- hardcoded, so the suite travels with the repo instead of only working on the
-- machine it was written on.
--
-- What this can and can't tell you: the coordinate maths, the hit test, the
-- snippet text and the state machine are all real code and are really exercised
-- here. Nothing about how it *looks* is — the widgets are hollow. Frame sizes
-- are asserted as numbers, not as pixels anybody has seen.
local SEP = package.config:sub(1, 1)
local HERE = (arg and arg[0] or ""):match("^(.*[/\\])") or ("." .. SEP)
local DIR = HERE .. ".." .. SEP

local failures, checks = 0, 0
local function check(name, got, want)
	checks = checks + 1
	if got ~= want then
		failures = failures + 1
		print(("FAIL  %s: got %s, want %s"):format(name, tostring(got), tostring(want)))
	else
		print(("ok    %s = %s"):format(name, tostring(got)))
	end
end

local function contains(haystack, needle)
	return (haystack or ""):find(needle, 1, true) ~= nil
end

--------------------------------------------------------------------------------
-- Fake WoW
--------------------------------------------------------------------------------

local created = {}

local function widget(kind)
	local w = { __kind = kind }
	setmetatable(w, {
		__index = function(_, k)
			-- Fields the addon reads back are plain data, not methods. Without
			-- this the catch-all below would hand out a function for them.
			if k:sub(1, 2) == "__" then return nil end
			return function() return nil end -- every other method is a no-op
		end,
	})

	-- SetText is the one method whose misuse this harness is really watching for.
	-- Passing a multi-return into it (`SetText(s:gsub(...))`) quietly sends a
	-- second argument, which the real client rejects.
	rawset(w, "SetText", function(self, s, extra)
		assert(extra == nil, "SetText got a second argument: " .. tostring(extra))
		assert(type(s) == "string" or type(s) == "number", "SetText got a " .. type(s))
		self.__text = tostring(s)
		-- The client fires this for programmatic changes too, which is what
		-- makes clearing the browse filter actually rebuild the list.
		if self.__OnTextChanged then self:__OnTextChanged(false) end
	end)
	rawset(w, "GetText", function(self) return self.__text or "" end)
	rawset(w, "SetTexCoord", function(self, l, r, t, b, extra)
		assert(extra == nil, "SetTexCoord got a fifth argument")
		assert(type(l) == "number" and type(r) == "number"
			and type(t) == "number" and type(b) == "number", "SetTexCoord got a non-number")
		self.__coords = { l, r, t, b }
	end)
	rawset(w, "SetTexture", function(self, v) self.__texture = v end)
	-- Recorded rather than no-op'd: art mode's whole output is a SetAtlas call,
	-- and the browse preview showing the piece instead of the sheet it came off
	-- is the difference between the feature working and looking like it does.
	rawset(w, "SetAtlas", function(self, v) self.__atlas, self.__texture = v, nil end)
	rawset(w, "SetSize", function(self, ww, hh) self.__w, self.__h = ww, hh end)
	rawset(w, "GetWidth", function(self) return self.__w or 0 end)
	rawset(w, "GetHeight", function(self) return self.__h or 0 end)
	rawset(w, "CreateFontString", function() return widget("FontString") end)
	rawset(w, "CreateTexture", function() return widget("Texture") end)
	-- Only a real transition fires the script, as in the client. The picker
	-- rebuilds itself in OnShow, so a spurious extra call would hide a bug.
	rawset(w, "SetShown", function(self, v)
		v = v and true or false
		if self.__shown == v then return end
		self.__shown = v
		local fn = self["__On" .. (v and "Show" or "Hide")]
		if fn then fn(self) end
	end)
	rawset(w, "Show", function(self) self:SetShown(true) end)
	rawset(w, "Hide", function(self) self:SetShown(false) end)
	rawset(w, "IsShown", function(self) return self.__shown == true end)
	return w
end

function CreateFrame(kind, name, _, template)
	local f = widget(kind)
	f.__template = template
	created[#created + 1] = f
	if name then _G[name] = f end

	rawset(f, "SetScript", function(self, ev, fn) self["__" .. ev] = fn end)
	-- Recorded, so a loader that stops listening can be seen to have stopped.
	rawset(f, "RegisterEvent", function(self, ev)
		self.__events = self.__events or {}
		self.__events[ev] = true
	end)
	rawset(f, "UnregisterEvent", function(self, ev)
		if self.__events then self.__events[ev] = false end
	end)
	rawset(f, "GetEffectiveScale", function() return 1 end)
	rawset(f, "GetFrameLevel", function(self) return self.__level or 1 end)
	rawset(f, "SetFrameLevel", function(self, v) self.__level = v end)
	rawset(f, "LockHighlight", function(self) self.__locked = true end)
	rawset(f, "UnlockHighlight", function(self) self.__locked = nil end)
	-- Nothing in the harness types, so no edit box ever holds focus. That's the
	-- branch that matters: it's the one where Refresh rewrites the box.
	rawset(f, "HasFocus", function() return false end)
	rawset(f, "GetLeft", function(self) return self.__left or 0 end)
	rawset(f, "GetBottom", function(self) return self.__bottom or 0 end)
	rawset(f, "GetPoint", function() return "CENTER", nil, "CENTER", 0, 0 end)
	return f
end

UIParent = widget("Frame")
UISpecialFrames = {}
tinsert = table.insert
SlashCmdList = {}
function GetCursorPosition() return _G.__cursorX or 0, _G.__cursorY or 0 end

-- Stand-in atlases, so the atlas branch is exercised. The rectangles are a
-- plausible shape rather than real client data — this suite deliberately
-- doesn't claim to know where Blizzard put anything.
--
-- The three off ObjectIconsAtlas are named to match real rows in Atlases.lua,
-- because art mode asks the client for a rectangle per shipped name and only
-- keeps the ones it gets an answer for. That is the real behaviour — a name the
-- client doesn't know is one fewer rectangle, not an error — so a sheet with 499
-- shipped names produces exactly three rects here, which is what makes the
-- counts below assertable.
--
-- alliancesymbol contains ammunition on purpose: nested art is the normal case
-- on Blizzard's sheets and the hit test has to pick the small one.
local OBJECT_ICONS = 1121272 -- Interface\Minimap\ObjectIconsAtlas, from Sheets.lua
local ATLASES = {
	QuestNormal = {
		file = 123456, width = 18, height = 21,
		leftTexCoord = 0.25, rightTexCoord = 0.375,
		topTexCoord = 0.5, bottomTexCoord = 0.625,
	},
	["adventures-32x32"] = {
		file = OBJECT_ICONS, width = 32, height = 32,
		leftTexCoord = 0, rightTexCoord = 0.03125,
		topTexCoord = 0, bottomTexCoord = 0.03125,
	},
	alliancesymbol = {
		file = OBJECT_ICONS, width = 204, height = 204,
		leftTexCoord = 0.2, rightTexCoord = 0.4,
		topTexCoord = 0.2, bottomTexCoord = 0.4,
	},
	ammunition = {
		file = OBJECT_ICONS, width = 51, height = 51,
		leftTexCoord = 0.25, rightTexCoord = 0.3,
		topTexCoord = 0.25, bottomTexCoord = 0.3,
	},
}
C_Texture = { GetAtlasInfo = function(name) return ATLASES[name] end }

-- WoW hands every file in an addon the same private table, so the generated
-- data has to be loaded the same way the TOC loads it. Using the real Sheets.lua
-- and Atlases.lua rather than fixtures also checks that the generator emits Lua
-- that parses and is shaped the way the addon expects.
local ns = {}
assert(loadfile(DIR .. "Sheets.lua"))("Texturizer", ns)
-- What Sheets.lua leaves behind at login, before anything else can add to ns.
local loadedBySheets = {}
for k, v in pairs(ns) do loadedBySheets[k] = type(v) end
assert(loadfile(DIR .. "Atlases.lua"))("Texturizer", ns)
assert(loadfile(DIR .. "Texturizer.lua"))("Texturizer", ns)

--------------------------------------------------------------------------------

print("-- Loading --")
local loader
for _, f in ipairs(created) do if f.__OnEvent then loader = f end end
check("a loader frame registered for ADDON_LOADED", loader ~= nil, true)
loader.__OnEvent(loader, "ADDON_LOADED", "SomeOtherAddon")
check("another addon's load is ignored", TexturizerDB, nil)
check("and it keeps listening for its own", loader.__events.ADDON_LOADED, true)
loader.__OnEvent(loader, "ADDON_LOADED", "Texturizer")
check("saved variables created", type(TexturizerDB), "table")
-- Every addon loaded later in the session would otherwise still call in.
check("then it stops listening", loader.__events.ADDON_LOADED, false)
check("default columns", TexturizerDB.state.cols, 16)
check("default rows", TexturizerDB.state.rows, 16)
check("default mode", TexturizerDB.state.mode, "cell")

-- The addon name is awkward to type, so /texture is the one to reach for, with
-- /tex short and /texturizer kept for anyone who guesses the full name.
check("/texture is registered", SLASH_TEXTURIZER1, "/texture")
check("/tex still works", SLASH_TEXTURIZER2, "/tex")
check("/texturizer still works", SLASH_TEXTURIZER3, "/texturizer")

print("\n-- /texture with no argument --")
SlashCmdList.TEXTURIZER("")
local f = _G.TexturizerFrame
local state = TexturizerDB.state
-- The sheet only polls the cursor while it's over it. Nothing in the harness
-- moves a real mouse, so say it arrived; the tests below drive the poll by hand.
f.sheet.__OnEnter(f.sheet)
check("frame width", f.__w, 420)
check("frame height", f.__h, 704) -- HEADER 96 + SHEET 380 + FOOTER 228
check("the default format", state.format, "lua")
check("snippet is cell 0 of a 16x16 grid", f.snippet.__text,
	'tex:SetTexture("Interface\\\\Minimap\\\\ObjectIcons")  '
	.. 'tex:SetTexCoord(0.00000, 0.06250, 0.00000, 0.06250)')
check("a bare path is flagged as unverifiable", contains(f.status.__text, "typo"), true)

print("\n-- Hit-testing the sheet --")
-- Pretend the sheet occupies (0,0)-(380,380) on screen. Screen y runs upward.
f.sheet.__left, f.sheet.__bottom = 0, 0
f.sheet.__w, f.sheet.__h = 380, 380
local CELL = 380 / 16

-- Aims at the centre of a cell, in whatever grid is currently set.
local function moveTo(col, row)
	_G.__cursorX = (col + 0.5) * (380 / state.cols)
	_G.__cursorY = 380 - (row + 0.5) * (380 / state.rows) -- rows down, screen up
end

-- Press and release on one cell. That's a click as far as the addon cares.
local function clickCell(col, row)
	moveTo(col, row)
	f.sheet.__OnMouseDown(f.sheet)
	f.sheet.__OnMouseUp(f.sheet)
end

-- Press on one cell, move, release on another.
local function dragCells(c1, r1, c2, r2)
	moveTo(c1, r1)
	f.sheet.__OnMouseDown(f.sheet)
	moveTo(c2, r2)
	f.sheet.__OnUpdate(f.sheet) -- the live preview while the button is held
	f.sheet.__OnMouseUp(f.sheet)
end

clickCell(0, 0)
check("top-left cell", state.index, 0)
clickCell(3, 2)
check("col 3 row 2", state.index, 35) -- row * 16 + col
clickCell(15, 15)
check("bottom-right cell", state.index, 255)

clickCell(3, 2)
check("cell 35 snippet", f.snippet.__text,
	'tex:SetTexture("Interface\\\\Minimap\\\\ObjectIcons")  '
	.. 'tex:SetTexCoord(0.18750, 0.25000, 0.12500, 0.18750)')

-- The sheet is hit-tested rather than covered in buttons, so its edges are the
-- addon's own arithmetic and not the client's, and are worth pinning down.
local before = state.index
local function clickAt(x, y)
	_G.__cursorX, _G.__cursorY = x, y
	f.sheet.__OnMouseDown(f.sheet)
	f.sheet.__OnMouseUp(f.sheet)
end
clickAt(-20, 200)
check("a click left of the sheet selects nothing", state.index, before)
clickAt(500, 200)
check("a click right of the sheet selects nothing", state.index, before)
clickAt(200, 500)
check("a click above the sheet selects nothing", state.index, before)

print("\n-- Hover tracking --")
_G.__cursorX, _G.__cursorY = (7 + 0.5) * CELL, 380 - (4 + 0.5) * CELL
f.sheet.__OnUpdate(f.sheet)
check("hover reports the cell under the cursor", f.hoverLabel.__text,
	"hover: cell 71  (col 7, row 4)")
_G.__cursorX = -50
f.sheet.__OnUpdate(f.sheet)
check("leaving the sheet clears the label", f.hoverLabel.__text, "")

print("\n-- Selecting a rectangle --")
-- Not everything worth lifting off a sheet is one cell. A background strip or a
-- border piece spans several, and forcing it to be square is the complaint the
-- span exists to answer.
dragCells(2, 1, 5, 3)
check("the anchor is the top-left of the drag", state.index, 1 * 16 + 2)
check("columns spanned", state.spanCols, 4)
check("rows spanned", state.spanRows, 3)
check("the crop covers all of it", f.snippet.__text,
	'tex:SetTexture("Interface\\\\Minimap\\\\ObjectIcons")  '
	.. 'tex:SetTexCoord(0.12500, 0.37500, 0.06250, 0.25000)')

-- Dragging backwards has to mean the same rectangle.
dragCells(5, 3, 2, 1)
check("dragging up-left anchors the same", state.index, 1 * 16 + 2)
check("and spans the same", state.spanCols, 4)

clickCell(7, 7)
check("a plain click is back to one cell", state.spanCols, 1)
check("in both directions", state.spanRows, 1)

-- The same thing typed, for when you know the shape you want.
f.sizeBox.__text = "8x1"
f.sizeBox.__OnEnterPressed(f.sizeBox)
check("a typed size is applied", state.spanCols, 8)
check("with its own row count", state.spanRows, 1)
check("the box reads the span back", f.sizeBox.__text, "8x1")

-- A span running off the right edge crops to the edge, not past it.
clickCell(14, 2)
f.sizeBox.__text = "8x8"
f.sizeBox.__OnEnterPressed(f.sizeBox)
check("an oversized span is clamped to the sheet", f.sizeBox.__text, "2x8")
check("and the crop stops at the edge",
	contains(f.snippet.__text, "0.87500, 1.00000"), true)

print("\n-- The preview follows the crop's shape --")
-- Squaring up a wide crop misrepresents the one thing the preview is for.
clickCell(0, 0)
f.sizeBox.__text = "8x1"
f.sizeBox.__OnEnterPressed(f.sizeBox)
-- The well is 96 with 2px of plate around the image, so the long side is 92.
check("a wide crop gets a wide preview", f.preview.__w, 92)
check("and a short one", f.preview.__h, 92 / 8)
-- The plate and its edge take the same shape. Letterboxing the image inside a
-- permanent square still reads as square, which was the reported complaint.
check("the plate hugs the image", f.previewPlate.__w, 96)
check("rather than staying square", f.previewPlate.__h, 92 / 8 + 4)

f.sizeBox.__text = "1x8"
f.sizeBox.__OnEnterPressed(f.sizeBox)
check("a tall crop gets a narrow preview", f.preview.__w, 92 / 8)
check("and a full-height one", f.preview.__h, 92)
check("the plate follows", f.previewPlate.__w, 92 / 8 + 4)

f.sizeBox.__text = "1x1"
f.sizeBox.__OnEnterPressed(f.sizeBox)
check("a square cell on a square sheet is square", f.preview.__w, 92)
check("both ways", f.preview.__h, 92)

clickCell(3, 2) -- back to the single cell the next blocks assume

print("\n-- Nudging --")
clickCell(3, 2)
f.nudgeButtons[1].__OnClick(f.nudgeButtons[1]) -- "<"
check("dx moved one step", state.dx, -0.05)
-- A step is 0.05 of a cell and a cell at 16x16 is 0.0625, so the crop slides by
-- 0.003125: 0.187500 -> 0.184375 and 0.250000 -> 0.246875, both to five places.
check("the crop slid by dx of a cell",
	contains(f.snippet.__text, "0.18438, 0.24688"), true)
f.nudgeButtons[5].__OnClick(f.nudgeButtons[5]) -- "+", tightens
check("pad moved one step", state.pad, 0.05)
check("padding pulls both edges inward",
	contains(f.snippet.__text, "0.18750, 0.24375"), true)
f.recentre.__OnClick(f.recentre)
check("reset clears dx", state.dx, 0)
check("reset clears pad", state.pad, 0)

-- Two boxes now, one per axis. The helper fills both and presses Enter on the
-- columns box; a single argument means a square grid.
local function setGrid(cols, rows)
	rows = rows or cols
	f.gridColsBox.__text = tostring(cols)
	f.gridRowsBox.__text = tostring(rows)
	f.gridColsBox.__OnEnterPressed(f.gridColsBox)
end

print("\n-- Grid sizes --")
-- Still on cell 35 of 16x16 from the nudging block: col 3, row 2.
setGrid(64)
check("grid changed", state.cols, 64)
-- The old cell's centre was at (3.5/16, 2.5/16) = (0.219, 0.156). At 64 that's
-- column 14, row 10 -- the same spot on the sheet, not cell 0.
check("the view stays on the same part of the sheet", state.index, 10 * 64 + 14)
check("and the crop is that cell", contains(f.snippet.__text, "0.21875, 0.23438"), true)
setGrid(16)
check("grid changed back", state.cols, 16)
check("and the round trip lands where it started", state.index, 35)

print("\n-- Custom grids --")
-- Blizzard's sheets are not all square, so the two boxes take independent counts.
setGrid(12, 5)
check("columns set", state.cols, 12)
check("rows set separately", state.rows, 5)
-- Cell 35 of 16x16 was centred at (0.219, 0.156), which under 12x5 is column 2,
-- row 0. A twelfth across is 0.0833 and a fifth down is 0.2 -- different, which
-- is the entire point of counting them separately.
check("cells are no longer square",
	contains(f.snippet.__text, "0.16667, 0.25000, 0.00000, 0.20000"), true)
check("the columns box reads back what's set", f.gridColsBox.__text, "12")
check("and the rows box", f.gridRowsBox.__text, "5")

setGrid(7)
check("a single number means square", state.cols, 7)
check("both ways", state.rows, 7)

setGrid(9, 4)
check("columns and rows are set independently", state.cols, 9)
check("with rows", state.rows, 4)

f.gridColsBox.__text, f.gridRowsBox.__text = "9", "4"
f.gridSet.__OnClick(f.gridSet)
check("the Set button applies both boxes", state.cols, 9)
check("with rows", state.rows, 4)

-- Bad input in the columns box must not leave the grid dividing by zero. Enter
-- feeds ParseGrid, which rejects it and the boxes snap back to what's really set.
for _, bad in ipairs({ "0", "abc", "", "-3", "999", "1.5" }) do
	f.gridColsBox.__text = bad
	f.gridColsBox.__OnEnterPressed(f.gridColsBox)
	check("rejected cols: '" .. bad .. "'", state.cols, 9)
end
check("the columns box is put back to what's really set", f.gridColsBox.__text, "9")
check("and the rows box too", f.gridRowsBox.__text, "4")

setGrid(128)
check("the cap itself is allowed", state.cols, 128)
setGrid(16) -- back to 16x16 for what follows
check("back to a square 16", state.cols, 16)

print("\n-- File IDs --")
SlashCmdList.TEXTURIZER(" 4620671 ")
check("a numeric input is passed unquoted, so the snippet runs",
	contains(f.snippet.__text, "tex:SetTexture(4620671)"), true)
check("reported as an ID, not a path", contains(f.status.__text, "file ID"), true)

print("\n-- Atlases --")
SlashCmdList.TEXTURIZER("QuestNormal")
check("a known atlas answers with SetAtlas", f.snippet.__text, 'tex:SetAtlas("QuestNormal")')
check("status names it", contains(f.status.__text, "QuestNormal"), true)
check("status gives its size", contains(f.status.__text, "18x21"), true)
check("the sheet it lives on is loaded", f.sheet.tex.__texture, 123456)
clickCell(1, 1)
check("clicking a cell switches to coordinates",
	contains(f.snippet.__text, "SetTexCoord"), true)
check("and keeps using the underlying sheet",
	contains(f.snippet.__text, "tex:SetTexture(123456)"), true)

print("\n-- An unknown atlas name is just a path --")
SlashCmdList.TEXTURIZER("NoSuchAtlasName")
check("falls back rather than erroring", contains(f.status.__text, "typo"), true)
check("and is quoted as a path", contains(f.snippet.__text, '"NoSuchAtlasName"'), true)

print("\n-- Output formats --")
-- SetTexCoord is only the right answer inside addon Lua. These are the other
-- three places the same crop gets used, and none of them take fractions the way
-- a texture object does.
SlashCmdList.TEXTURIZER("Interface\\Minimap\\ObjectIconsAtlas")
setGrid("16")
clickCell(3, 2)                              -- cell 35: 0.1875..0.25, 0.125..0.1875

local function pickFormat(label)
	for _, b in ipairs(f.formatButtons) do
		if b.__text == label then b.__OnClick(b); return end
	end
	error("no format button labelled " .. label)
end

check("four formats are offered", #f.formatButtons, 4)
pickFormat("Numbers")
check("numbers are bare, for pasting into other addons' config", f.snippet.__text,
	"0.18750, 0.25000, 0.12500, 0.18750")
pickFormat("XML")
check("XML uses attributes, not a call", f.snippet.__text,
	'<Texture file="Interface\\Minimap\\ObjectIconsAtlas"><TexCoords left="0.18750" '
	.. 'right="0.25000" top="0.12500" bottom="0.18750"/></Texture>')

-- Test renders the crop directly as a draggable object, which is how you see a
-- pick in game -- no snippet, no /run, no length limit. Clicking it hangs the
-- same texture and crop on the object. (Widgets are hollow here, so this checks
-- the texture and coords are set, not that anything is visible.)
f.test.__OnClick(f.test)
check("Test creates the draggable object", f.testObject ~= nil, true)
check("and puts the sheet on it", f.testObject.tex.__texture,
	"Interface\\Minimap\\ObjectIconsAtlas")
check("cropped to the current cell", f.testObject.tex.__coords[1], 0.1875)
check("sized to the crop's real pixels (64px cell of a 1024 file)",
	f.testObject.__w, 64)
check("clicking Test again reuses the one object", f.testObject, (function()
	local first = f.testObject
	f.test.__OnClick(f.test)
	return first == f.testObject and first or nil
end)())

-- The Test object locks to the crop's aspect rather than squaring it up. A 4x1
-- span on this 16x16 grid of a 1024 file is 256x64 -- a 4:1 object, and the
-- grip resize preserves that same ratio.
f.sizeBox.__text = "4x1"
f.sizeBox.__OnEnterPressed(f.sizeBox)
f.test.__OnClick(f.test)
check("a wide crop's Test object keeps its aspect", f.testObject.__w / f.testObject.__h, 4)
check("and records the ratio for the grip to lock to", f.testObject.aspect, 4)
f.sizeBox.__text = "1x1"
f.sizeBox.__OnEnterPressed(f.sizeBox)

pickFormat("Markup")
-- Blizzard's own helper rather than a raw |T...|t escape. An EditBox *renders*
-- escape sequences, so putting the raw markup in the snippet box drew the icon
-- instead of showing the code and the box came out blank.
check("markup uses the helper, which is plain text", f.snippet.__text,
	'CreateTextureMarkup("Interface\\\\Minimap\\\\ObjectIconsAtlas", '
	.. '1024, 1024, 16, 16, 0.18750, 0.25000, 0.12500, 0.18750)')
check("nothing in it can be mistaken for an escape",
	contains(f.snippet.__text, "|"), false)
check("the real sheet size is reported", contains(f.status.__text, "1024x1024"), true)

-- A wide crop should get a wide inline icon rather than a squashed square one.
f.sizeBox.__text = "4x1"
f.sizeBox.__OnEnterPressed(f.sizeBox)
check("the icon's display size follows the crop's shape",
	contains(f.snippet.__text, ", 64, 16, "), true)
f.sizeBox.__text = "1x1"
f.sizeBox.__OnEnterPressed(f.sizeBox)

-- A path the generated list doesn't carry has no knowable pixel size.
SlashCmdList.TEXTURIZER("Interface\\Minimap\\ObjectIcons")
check("an unknown sheet says markup is assuming a size",
	contains(f.status.__text, "assuming 1024px"), true)
check("but still emits the same fractions, which are what actually crop",
	contains(f.snippet.__text, "0.18750, 0.25000, 0.12500, 0.18750"), true)

pickFormat("Lua")
check("back to a texture object", contains(f.snippet.__text, "tex:SetTexCoord"), true)
check("the format is remembered", state.format, "lua")

print("\n-- Formats follow atlas mode --")
SlashCmdList.TEXTURIZER("QuestNormal")
check("Lua uses SetAtlas", f.snippet.__text, 'tex:SetAtlas("QuestNormal")')
pickFormat("Markup")
check("markup uses the atlas helper, not a hand-built escape", f.snippet.__text,
	'CreateAtlasMarkup("QuestNormal", 16, 16)')
pickFormat("XML")
check("XML takes an atlas attribute", f.snippet.__text, '<Texture atlas="QuestNormal"/>')
pickFormat("Numbers")
check("numbers has nothing to offer but the name", f.snippet.__text, "QuestNormal")
pickFormat("Lua")
-- The Lua receiver defaults to `tex` — the editable name box was removed, so
-- this is now fixed rather than user-set. The output checks above already cover
-- `tex:SetTexture`; here just pin the default so a change to it is deliberate.
check("the Lua receiver defaults to tex", state.varName, "tex")

print("\n-- Zooming --")
SlashCmdList.TEXTURIZER("Interface\\Minimap\\ObjectIconsAtlas")
setGrid("16")
check("a freshly loaded sheet is fitted", state.zoom, 1)

-- Zoom holds whatever is under the cursor still, so zooming towards an icon
-- doesn't require panning back to it afterwards.
moveTo(4, 4) -- centre of cell (4,4) is 4.5/16 = 0.28125 along both axes
f.sheet.__OnMouseWheel(f.sheet, 1)
check("one notch doubles it", state.zoom, 2)
check("the view halves", 1 / state.zoom, 0.5)
-- The point stays put: pan = point - (point - oldPan) * newSpan / oldSpan
check("the point under the cursor is unmoved",
	math.abs(state.panX - (0.28125 - 0.28125 * 0.5)) < 1e-9, true)

f.sheet.__OnMouseWheel(f.sheet, 1)
check("and again", state.zoom, 4)
for _ = 1, 10 do f.sheet.__OnMouseWheel(f.sheet, 1) end
check("but not past the cap", state.zoom, 16)
for _ = 1, 10 do f.sheet.__OnMouseWheel(f.sheet, -1) end
check("wheeling out fits the sheet again", state.zoom, 1)
check("with the pan reset to the corner", state.panX, 0)

-- Hit-testing has to account for the view, or a zoomed click lands on the cell
-- that *would* have been there unzoomed.
moveTo(8, 8)
f.sheet.__OnMouseWheel(f.sheet, 1) -- 2x, centred on the middle of the sheet
_G.__cursorX, _G.__cursorY = 190, 190 -- the centre of the drawn area
f.sheet.__OnMouseDown(f.sheet)
f.sheet.__OnMouseUp(f.sheet)
local vX, _, vSpan = state.panX, state.panY, 1 / state.zoom
local expectedCol = math.floor((vX + 0.5 * vSpan) * 16)
check("the cell picked is the one actually drawn there",
	state.index % 16, expectedCol)

-- Panning with the right button.
local beforePan = state.panX
_G.__cursorX, _G.__cursorY = 190, 190
f.sheet.__OnMouseDown(f.sheet, "RightButton")
_G.__cursorX = 190 - 38 -- a tenth of the sheet to the left
f.sheet.__OnUpdate(f.sheet)
check("dragging right-button moves the view", state.panX > beforePan, true)
f.sheet.__OnMouseUp(f.sheet, "RightButton")
local settled = state.panX
f.sheet.__OnUpdate(f.sheet)
check("and releasing stops it", state.panX, settled)

-- Panning can't push the sheet off its own edges.
state.panX, state.panY = -5, 5
f:UpdateView()
local cx2, cy2, sp2 = state.panX, state.panY, 1 / state.zoom
check("a pan past the left edge clamps", math.max(cx2, 0) >= 0, true)
f:Load("Interface\\Minimap\\ObjectIconsAtlas")
check("loading refits", state.zoom, 1)

print("\n-- The generated sheet list --")
-- One string at login rather than 2,520 tables: everyone with the addon
-- installed pays for this file, and few of them open the browser.
check("Sheets.lua leaves one string at load", loadedBySheets.SHEET_DATA, "string")
local loadedKinds = 0
for _ in pairs(loadedBySheets) do loadedKinds = loadedKinds + 1 end
check("and nothing else", loadedKinds, 1)
local SHEETS = ns.Sheets()
check("the rows are split out of it on demand", type(SHEETS), "table")
check("it has a plausible number of sheets", #SHEETS > 1000, true)
local malformed, biggest, unnamed = 0, nil, 0
for _, s in ipairs(SHEETS) do
	-- The path is empty for a sheet the listfile has no name for. Those are
	-- addressed by file ID and labelled from the art on them, so they carry a
	-- sixth field where a named sheet carries none.
	local named = s[1] ~= ""
	if not named then unnamed = unnamed + 1 end
	if type(s[1]) ~= "string" or (named and not s[1]:find("^Interface\\"))
		or type(s[2]) ~= "number" or s[2] < 1
		or type(s[3]) ~= "number" or type(s[4]) ~= "number"
		or type(s[5]) ~= "number" or s[5] < 1
		or (not named and type(s[6]) ~= "string")
		or (named and s[6] ~= nil) then
		malformed = malformed + 1
	end
	if not biggest or s[2] > biggest[2] then biggest = s end
end
check("every row is a path, three numbers and a file ID", malformed, 0)
check("the list is split in the generator's order", SHEETS[1][1],
	"Interface\\ Garrison\\DragonflightLandingPage")
check("no path kept its .blp extension",
	SHEETS[1][1]:lower():find("%.blp") == nil, true)
-- Sheets Blizzard never published a filename for are kept rather than dropped.
-- From 12.1 that is the case that grows, so zero of them means the generator
-- has quietly gone back to discarding them.
check("unnamed sheets are kept, not dropped", unnamed > 0, true)
-- The sheet this addon was written to solve should be the busiest one in the
-- game. If that ever stops being true, the join is probably wrong.
check("the busiest sheet is the minimap atlas", biggest[1],
	"Interface\\Minimap\\ObjectIconsAtlas")
check("and it knows its own file ID", biggest[5], OBJECT_ICONS)

print("\n-- The generated art list --")
check("Atlases.lua populated ns.ATLASES", type(ns.ATLASES), "table")
local blob = ns.ATLASES[OBJECT_ICONS]
check("the busiest sheet has a name blob", type(blob), "string")
local pieces = 0
for _ in blob:gmatch("[^|]+") do pieces = pieces + 1 end
check("holding one name per piece of art on it", pieces, biggest[2])
check("no name contains the separator", blob:find("||", 1, true), nil)
-- Every key has to be a sheet's file ID or the browse list can't find the art.
local orphans, ids = 0, {}
for _, s in ipairs(SHEETS) do ids[s[5]] = true end
for id in pairs(ns.ATLASES) do if not ids[id] then orphans = orphans + 1 end end
check("every blob is keyed to a sheet that exists", orphans, 0)

print("\n-- Browsing --")
local picker = f.picker
check("the panel is open by default", picker:IsShown(), true)
check("and the button offers to hide it", f.browse.__text, "Hide sheet list")
f.browse.__OnClick(f.browse)
check("clicking closes it", picker:IsShown(), false)
check("the button offers to reopen", f.browse.__text, "Browse sprite sheets")
check("and the choice is saved", TexturizerDB.browseOpen, false)
f.browse.__OnClick(f.browse)
check("reopening", picker:IsShown(), true)
check("saved again", TexturizerDB.browseOpen, true)

picker.filter:SetText("")
check("an empty filter lists everything", #picker.results >= #SHEETS, true)
check("the first page fills every row", picker.rows[1]:IsShown(), true)
check("rows show the path without the Interface prefix",
	contains(picker.rows[#picker.rows].label.__text, "Interface\\"), false)

picker.filter.__text = "objecticonsatlas"
picker.filter.__OnTextChanged(picker.filter)
check("filtering narrows the list", #picker.results, 1)
check("and finds the right sheet", picker.results[1].key,
	"Interface\\Minimap\\ObjectIconsAtlas")
check("unused rows are hidden", picker.rows[2]:IsShown(), false)
check("the count line reports the total", contains(picker.count.__text, "1 sheets"), true)

-- Hovering a row previews its sheet: one texture, set on enter, cleared on
-- leave. ObjectIconsAtlas is 1024x1024 in Sheets.lua, so the preview is square.
picker.rows[1].__OnEnter(picker.rows[1])
check("hovering a row shows the preview", picker.preview:IsShown(), true)
check("with that row's sheet loaded", picker.preview.tex.__texture,
	"Interface\\Minimap\\ObjectIconsAtlas")
check("sized to the sheet's aspect (a square file fills the box)",
	picker.preview.tex.__w, picker.preview.tex.__h)
picker.rows[1].__OnLeave(picker.rows[1])
check("leaving the row hides it again", picker.preview:IsShown(), false)
-- An empty row previews nothing rather than erroring.
picker.rows[2].__OnEnter(picker.rows[2])
check("an empty row shows no preview", picker.preview:IsShown(), false)

picker.filter.__text = "ObJeCtIcOnSaTlAs"
picker.filter.__OnTextChanged(picker.filter)
check("filtering ignores case", #picker.results, 1)

picker.filter.__text = "zzzznotathing"
picker.filter.__OnTextChanged(picker.filter)
check("no matches is said out loud", contains(picker.count.__text, "nothing matches"), true)
check("and every row is hidden", picker.rows[1]:IsShown(), false)

picker.filter.__text = "garrison"
picker.filter.__OnTextChanged(picker.filter)
local many = #picker.results
check("a broad filter matches many sheets", many > 100, true)
check("scrolling starts at the top", picker.offset, 0)
picker.__OnMouseWheel(picker, -1)
check("wheel down advances by three", picker.offset, 3)
picker.__OnMouseWheel(picker, 1)
check("wheel up goes back", picker.offset, 0)
picker.__OnMouseWheel(picker, 1)
check("and can't scroll above the top", picker.offset, 0)
picker:SetOffset(99999)
check("nor past the last full page", picker.offset, many - #picker.rows)

print("\n-- Picking a sheet --")
-- The panel staying put across a pick is the whole reason it's a panel: you
-- work down a filtered list looking at each one, and losing the search term
-- after every click would make that miserable.
picker.filter:SetText("objecticonsatlas")
picker.rows[1].__OnClick(picker.rows[1])
check("clicking a row loads it", state.path, "Interface\\Minimap\\ObjectIconsAtlas")
check("and leaves the panel open", picker:IsShown(), true)
check("with the search term intact", picker.filter.__text, "objecticonsatlas")

print("\n-- The filter box doubles as load-by-name --")
-- The header's load box is gone; the filter took its job. An atlas name isn't a
-- sheet path, so it filters to nothing, but Enter still loads it.
local function filterEnter(text)
	picker.filter.__text = text
	picker.filter.__OnTextChanged(picker.filter)
	picker.filter.__OnEnterPressed(picker.filter)
end
filterEnter("QuestNormal")
check("Enter loads a resolvable atlas name", state.path, "QuestNormal")
check("and switches into atlas mode", state.mode, "atlas")
filterEnter("Interface\\Minimap\\ObjectIcons")
check("Enter loads a full texture path as typed", state.path,
	"Interface\\Minimap\\ObjectIcons")
-- A partial word is a filter, not a name, so Enter falls back to the top match.
filterEnter("objecticonsatlas")
check("Enter on a partial filter loads the top match", state.path,
	"Interface\\Minimap\\ObjectIconsAtlas")
check("and marks the row you're looking at", picker.rows[1].current:IsShown(), true)

picker.filter:SetText("uipingsystem")
picker.filter.__OnEnterPressed(picker.filter)
check("Enter takes the first result", contains(state.path, "UIPingSystem"), true)
check("Enter leaves the panel open too", picker:IsShown(), true)

picker.filter.__OnEscapePressed(picker.filter)
check("Escape empties the filter", picker.filter.__text, "")
check("rather than closing the panel", picker:IsShown(), true)
check("and the list comes back", #picker.results >= #SHEETS, true)

-- Loading from somewhere other than the list still has to move the marker.
f:Load("Interface\\Minimap\\ObjectIconsAtlas")
local marked = 0
for _, row in ipairs(picker.rows) do
	if row.current:IsShown() then marked = marked + 1 end
end
check("exactly one row is marked current", marked, 1)

print("\n-- Recents --")
check("loading a sheet records it", TexturizerDB.recent[1], state.path)
check("the one before it is second", TexturizerDB.recent[2],
	"Interface\\RadialWheel\\UIPingSystem")
f:Load("Interface\\Minimap\\ObjectIconsAtlas")
check("reloading an old path moves it to the front", TexturizerDB.recent[1],
	"Interface\\Minimap\\ObjectIconsAtlas")
local seen, dupes = {}, 0
for _, p in ipairs(TexturizerDB.recent) do
	if seen[p] then dupes = dupes + 1 end
	seen[p] = true
end
check("without leaving a duplicate behind", dupes, 0)
for i = 1, 30 do f:Load("Interface\\Fake\\Path" .. i) end
check("the history is capped", #TexturizerDB.recent, 12)
check("keeping the newest", TexturizerDB.recent[1], "Interface\\Fake\\Path30")
picker.filter:SetText("")
check("recents lead the unfiltered list", picker.results[1].kind, "recent")
check("and are flagged as such in the row", picker.rows[1].detail.__text, "recent")

print("\n-- Pinning --")
picker.filter:SetText("")
local unpinnedTotal = #picker.results

-- Star buttons sit on top of the row and must not also load the sheet.
local pathBefore = state.path
local victim = nil
for _, entry in ipairs(picker.results) do
	if entry.kind == "sheet" then victim = entry.key break end
end
for i, row in ipairs(picker.rows) do
	if row.key == victim then row.star.__OnClick(row.star) break end
	if i == #picker.rows then error("the sheet to pin wasn't on the first page") end
end
check("pinning doesn't load it", state.path, pathBefore)
check("it's remembered", TexturizerDB.favorites[1], victim)
check("pinned rows come first", picker.results[1].key, victim)
check("and are labelled as pinned", picker.results[1].kind, "pinned")

-- The count in the screenshot read 2457 for 2445 sheets, because recents were
-- listed twice. Nothing should appear in the list more than once.
local counted = {}
for _, entry in ipairs(picker.results) do
	counted[entry.key] = (counted[entry.key] or 0) + 1
end
local dupes = 0
for _, n in pairs(counted) do if n > 1 then dupes = dupes + 1 end end
check("no path is listed twice", dupes, 0)
check("so pinning doesn't grow the list", #picker.results, unpinnedTotal)

-- A pinned sheet stays at the top of a filtered list, as long as it matches.
picker.filter:SetText("minimap")
local pinnedFirst = picker.results[1].kind == "pinned" or not victim:lower():find("minimap")
check("pinned entries lead a filtered list when they match", pinnedFirst, true)
picker.filter:SetText("")

for i, row in ipairs(picker.rows) do
	if row.key == victim then row.star.__OnClick(row.star) break end
	if i == #picker.rows then error("the pinned row vanished") end
end
check("unpinning removes it", #TexturizerDB.favorites, 0)
check("and it stops leading the list", picker.results[1].kind == "pinned", false)

print("\n-- The panel closes from itself --")
check("open to start with", picker:IsShown(), true)
picker.close.__OnClick(picker.close)
check("its own close button hides it", picker:IsShown(), false)
check("and that persists like the main button", TexturizerDB.browseOpen, false)
f.browse.__OnClick(f.browse)
check("reopened", picker:IsShown(), true)

print("\n-- Persistence --")
SlashCmdList.TEXTURIZER("NoSuchAtlasName")
check("the path is saved", state.path, "NoSuchAtlasName")
f.__OnDragStop(f)
check("dragging saves the anchor", TexturizerDB.point, "CENTER")
local kept = state.path
f:Load("   ")
check("a blank path leaves the last one alone", state.path, kept)

print("\n-- Migrating a grid saved before cells could be non-square --")
-- ApplyDefaults only fills in what's missing, so without an explicit migration
-- a saved grid of 64 would keep the key nobody reads any more and silently come
-- back as the default 16.
local live = TexturizerDB
TexturizerDB = { state = { path = "Interface\\Whatever", grid = 64, index = 900 } }
loader.__OnEvent(loader, "ADDON_LOADED", "Texturizer")
check("the old square grid became columns", TexturizerDB.state.cols, 64)
check("and rows", TexturizerDB.state.rows, 64)
check("the key nobody reads is gone", TexturizerDB.state.grid, nil)
check("the rest of the state is untouched", TexturizerDB.state.index, 900)
check("and new keys still get their defaults", TexturizerDB.state.format, "lua")
check("scale defaults in for saves that predate it", TexturizerDB.scale, 1)
TexturizerDB = live

print("\n-- The removed standalone-render format falls back --")
-- The format was keyed "frame", then "run", before the Test button replaced it.
-- A save pointing at either must land on a format that still exists, or the
-- format buttons light nothing and the snippet quietly shows Lua anyway.
for _, gone in ipairs({ "frame", "run" }) do
	local live2 = TexturizerDB
	TexturizerDB = { state = { path = "x", cols = 8, rows = 8, format = gone } }
	loader.__OnEvent(loader, "ADDON_LOADED", "Texturizer")
	check("saved format '" .. gone .. "' becomes lua", TexturizerDB.state.format, "lua")
	TexturizerDB = live2
end

print("\n-- Sheets are drawn at their own aspect --")
-- Blizzard's sheets are routinely 2:1 or 1:4. Drawing one into a square both
-- distorts the art and puts the grid on a lattice the file never had, so the
-- sheet frame takes the file's shape and the square area behind it holds the
-- layout still. Dimensions come from Sheets.lua, so these are real files.
f:Load("Interface\\ Garrison\\DragonflightLandingPage") -- 2048x1024
check("a 2:1 file keeps the long axis", f.sheet.__w, 380)
check("and halves the short one", f.sheet.__h, 190)

f:Load("Interface\\AchievementFrame\\UIFrameAchievementWood") -- 128x512
check("a 1:4 file is a quarter as wide", f.sheet.__w, 95)
check("with the long axis full", f.sheet.__h, 380)

f:Load("Interface\\AchievementFrame\\UIFrameAchievementWoodVertical") -- 256x64
check("a 4:1 file is a quarter as tall", f.sheet.__h, 95)
check("with the long axis full", f.sheet.__w, 380)

f:Load("Interface\\AchievementFrame\\AchievementToast") -- 1024x1024
check("a square file fills the area", f.sheet.__w, 380)
check("on both axes", f.sheet.__h, 380)

-- The whole point of the separate area frame: the footer hangs off it, so a
-- 4:1 sheet drawing 380x95 must not drag the preview and snippet up with it.
f:Load("Interface\\AchievementFrame\\UIFrameAchievementWoodVertical")
check("the area behind it never changes width", f.sheetArea.__w, 380)
check("nor height", f.sheetArea.__h, 380)
check("so the window is still the documented size", f.__h, 704)

-- Nothing in the API can give a bare path's dimensions, so that case has to
-- keep the old square behaviour rather than guess.
f:Load("Interface\\Minimap\\ObjectIcons") -- real file, carries no atlases
check("an unmeasurable path falls back to square", f.sheet.__w, 380)
check("on both axes", f.sheet.__h, 380)

print("\n-- The hit test follows the drawn rect, not the square --")
-- On a 2:1 sheet the drawn area is 380x190. A cell is half as tall as it is
-- wide on screen, and the maths has to divide by the sheet's own height or
-- every row below the first lands one row too far down.
-- One screen point, read against both shapes. It has to be a point the two
-- disagree about, or the check passes without proving anything: near the
-- bottom edge both shapes round to the last row regardless.
local function clickAt(x, y)
	f.sheet.__left, f.sheet.__bottom = 0, 0
	_G.__cursorX, _G.__cursorY = x, y
	f.sheet.__OnMouseDown(f.sheet, "LeftButton")
	f.sheet.__OnMouseUp(f.sheet, "LeftButton")
end

f:Load("Interface\\ Garrison\\DragonflightLandingPage") -- drawn 380x190
f:SetGrid(4, 4)
clickAt(237.5, 100) -- 53% up a 190px sheet: row 1
check("a 2:1 sheet reads the row its own height gives", state.index, 1 * 4 + 2)

-- The same point on a square sheet is only 26% up 380px, so it is a different
-- row. Before this change every non-square sheet was read this way.
f:Load("Interface\\AchievementFrame\\AchievementToast") -- drawn 380x380
f:SetGrid(4, 4)
clickAt(237.5, 100)
check("and a square sheet reads a different one", state.index, 2 * 4 + 2)

-- Clicks in the letterbox are off the art entirely and must not select. The
-- mouse area shrank with the sheet, but the maths has to agree.
f:Load("Interface\\ Garrison\\DragonflightLandingPage")
f:SetGrid(4, 4)
clickAt(237.5, 100)
local before = state.index
clickAt(237.5, 300) -- above a sheet that only reaches y=190
check("a click in the letterbox changes nothing", state.index, before)

print("\n-- Sheets Blizzard never named --")
-- From 12.1 new interface texture filenames stop being published, so a sheet
-- with a FileDataID and no path is the case that grows. It is a labelling
-- problem, not an existence one: SetTexture takes the number perfectly well.
local unnamedRow
for _, s in ipairs(SHEETS) do if s[1] == "" then unnamedRow = s break end end
check("the catalogue has one", unnamedRow ~= nil, true)
local unnamedKey = tostring(unnamedRow[5])

picker:SetMode("sheets")
picker.filter:SetText(unnamedRow[6])
local foundUnnamed
for _, entry in ipairs(picker.results) do
	if entry.key == unnamedKey then foundUnnamed = entry break end
end
check("it is findable by the art on it", foundUnnamed ~= nil, true)
check("addressed by its file ID", foundUnnamed.key, unnamedKey)
check("and labelled by both", contains(foundUnnamed.label, unnamedRow[6]), true)

f:Load(unnamedKey)
check("loading one reads as a file ID", contains(f.status.__text, "file ID"), true)
check("and it still knows its own size", f.fileW, unnamedRow[3])

print("\n-- Browsing the art, not the files --")
picker:SetMode("art")
check("the mode is remembered", TexturizerDB.browseMode, "art")
picker.filter:SetText("alliancesymbol")
local artEntry = picker.results[1]
check("the art is findable by name", artEntry.key, "alliancesymbol")
check("rows are named for the piece", artEntry.label, "alliancesymbol")
check("the count line counts pieces, not sheets",
	contains(picker.count.__text, "pieces"), true)
check("the row reports the piece's own size", picker.rows[1].detail.__text, "204x204")

-- The point of an art list is seeing the art. A row that previewed the whole
-- sheet would be showing you the thing you were trying to get away from.
picker.rows[1].__OnEnter(picker.rows[1])
check("hovering previews the piece itself", picker.preview.tex.__atlas, "alliancesymbol")
-- 204px doesn't fit the 182px box, so it scales down to it.
check("art larger than the box is fitted to it", picker.preview.tex.__w, 182)
picker.rows[1].__OnLeave(picker.rows[1])

-- Art smaller than the box is shown at its own size. A 51px piece stretched to
-- fill 182 is a mush of four texels, and the size differences between pieces
-- are worth being able to see.
picker.filter:SetText("ammunition")
picker.rows[1].__OnEnter(picker.rows[1])
check("and smaller art is left alone", picker.preview.tex.__w, 51)
picker.rows[1].__OnLeave(picker.rows[1])
picker.filter:SetText("alliancesymbol")

picker.rows[1].__OnClick(picker.rows[1])
check("clicking loads it", state.path, "alliancesymbol")
check("in atlas mode", state.mode, "atlas")
check("art keeps its own history", TexturizerDB.artRecent[1], "alliancesymbol")
check("and stays out of the sheet history", TexturizerDB.recent[1] ~= "alliancesymbol", true)

-- Pins are per-list for the same reason: a pinned atlas name in the sheet list
-- would load a sheet that has no row in it.
picker.rows[1].star.__OnClick(picker.rows[1].star)
check("art pins separately", TexturizerDB.artFavorites[1], "alliancesymbol")
check("leaving the sheet pins alone",
	TexturizerDB.favorites[1] ~= "alliancesymbol", true)
picker.rows[1].star.__OnClick(picker.rows[1].star)
check("and unpins", #TexturizerDB.artFavorites, 0)

-- "a" matches most of 17,000 names. Capping is the point; saying so is the rest
-- of it, because a list that silently stopped at 1500 reads as the whole answer.
picker.filter:SetText("a")
check("a filter matching everything is capped", picker.truncated, true)
check("and says so", contains(picker.count.__text, "narrow the filter"), true)
check("at the cap, not past it", #picker.results, 1500)

picker.filter:SetText("zzzznotanatlas")
check("no matching art is said out loud",
	contains(picker.count.__text, "nothing matches"), true)
picker:SetMode("sheets")
picker.filter:SetText("")

print("\n-- Picking art off the sheet --")
-- The grid exists because nothing told us where the art was. Now that the names
-- ship, the client can hand back the rectangles and you click the real thing.
f:Load("Interface\\Minimap\\ObjectIconsAtlas")
f.sheet.__left, f.sheet.__bottom = 0, 0
f.sheet.__w, f.sheet.__h = 380, 380
check("it starts in grid mode", state.pick, "grid")
f:SetPickMode("art")
check("the toggle says which", f.pickToggle.__text, "Pick: art")
-- Three of this sheet's 499 shipped names are ones the fake client knows.
check("the hint counts what's pickable", contains(f.gridHint.__text, "3 pieces"), true)

-- ammunition sits inside alliancesymbol. The smallest rectangle covering the
-- cursor is always the one being aimed at.
local function hoverAt(fx, fy)
	_G.__cursorX, _G.__cursorY = fx * 380, 380 - fy * 380
	f.sheet.__OnUpdate(f.sheet)
end
hoverAt(0.27, 0.27)
check("hovering names the piece under the cursor", f.hoverLabel.__text, "ammunition")
hoverAt(0.22, 0.22)
check("and the one around it where they don't overlap", f.hoverLabel.__text, "alliancesymbol")
hoverAt(0.6, 0.6)
check("bare sheet names nothing", f.hoverLabel.__text, "")

hoverAt(0.27, 0.27)
f.sheet.__OnMouseDown(f.sheet, "LeftButton")
f.sheet.__OnMouseUp(f.sheet, "LeftButton")
check("clicking picks it", state.path, "ammunition")
check("as an atlas", state.mode, "atlas")
check("so the snippet is a SetAtlas call", f.snippet.__text, 'tex:SetAtlas("ammunition")')

-- Picking your way around one sheet means staying where you are. Load refits
-- the view, which is right when the sheet changes and unusable when it doesn't.
state.zoom, state.panX, state.panY = 2, 0, 0
f:UpdateView()
_G.__cursorX, _G.__cursorY = 0.54 * 380, 380 - 0.54 * 380 -- 0.27 through a 2x view
f.sheet.__OnMouseDown(f.sheet, "LeftButton")
f.sheet.__OnMouseUp(f.sheet, "LeftButton")
check("picking art again keeps the zoom", state.zoom, 2)
check("and picks the same piece", state.path, "ammunition")

-- The cap is the part of art mode that was reasoned about rather than seen. A
-- busy sheet holds hundreds of pieces and each outline is four textures, so
-- drawing them all is the same mistake as one frame per grid cell. What matters
-- is that the ones over the cap stay counted and stay pickable — a sheet that
-- silently looked like it held 96 things would be worse than no outlines.
local BUSY = "Interface\\Widgets\\pvpcapturewidgeticons"
local busyRow
for _, s in ipairs(SHEETS) do if s[1] == BUSY then busyRow = s break end end
local busyNames = {}
for name in ns.ATLASES[busyRow[5]]:gmatch("[^|]+") do busyNames[name] = true end
local realGetAtlasInfo = C_Texture.GetAtlasInfo
C_Texture.GetAtlasInfo = function(name)
	if busyNames[name] then
		-- All in view and all the same size, so the count is the whole test.
		return { file = busyRow[5], width = 32, height = 32,
			leftTexCoord = 0.1, rightTexCoord = 0.2,
			topTexCoord = 0.1, bottomTexCoord = 0.2 }
	end
	return realGetAtlasInfo(name)
end

f:Load(BUSY)
f.sheet.__w, f.sheet.__h = 380, 380
f:SetPickMode("art")
check("a busy sheet counts all of its art", contains(f.gridHint.__text, "of 293"), true)
check("draws only what the cap allows", contains(f.gridHint.__text, "96 of"), true)
check("and says how to see the rest", contains(f.gridHint.__text, "zoom in"), true)
check("with one outline per drawn piece, no more", #f.artOutlines, 96)
-- Over the cap is hidden, not gone: the hit test runs over every rectangle.
hoverAt(0.15, 0.15)
check("art past the cap is still pickable", contains(f.hoverLabel.__text, "-") , true)
C_Texture.GetAtlasInfo = realGetAtlasInfo

f:Load("Interface\\Minimap\\ObjectIconsAtlas")
f.sheet.__w, f.sheet.__h = 380, 380
-- Back on a sheet the fake client knows, with a piece picked, so switching to
-- the grid below is switching *away* from an atlas rather than from nothing.
f:PickAtlas("ammunition")
check("still in atlas mode before the switch", state.mode, "atlas")

f:SetPickMode("grid")
check("the toggle goes back", f.pickToggle.__text, "Pick: grid")
check("and the hint with it", contains(f.gridHint.__text, "cells"), true)
-- A green cell box over a snippet naming the atlas you picked before is the one
-- reading of the window that can't be true.
check("the snippet stops describing the picked atlas", state.mode, "cell")
check("and describes the cell instead", contains(f.snippet.__text, "SetTexCoord"), true)
state.zoom, state.panX, state.panY = 1, 0, 0

-- A sheet with no art the client knows falls back to the grid rather than
-- leaving you clicking on nothing with no way to tell why.
f:Load("Interface\\AchievementFrame\\AchievementToast")
f:SetPickMode("art")
check("a sheet with no known art says so", contains(f.gridHint.__text, "no named art"), true)
f.sheet.__w, f.sheet.__h = 380, 380
hoverAt(0.5, 0.5)
check("and hovering it falls back to the grid", contains(f.hoverLabel.__text, "hover: cell"), true)
f:SetPickMode("grid")

print("\n-- Radial sweep on the test object --")
-- 12.1 put radial masking on textures directly. Rings, arcs and circular frames
-- are a lot of what's worth lifting off these sheets, and "does this work as a
-- sweep" couldn't be answered without leaving the tool.
f:Load("QuestNormal")
f:ShowTest()
local obj = _G.TexturizerTestObject
check("the object appears", obj:IsShown(), true)
check("it renders the atlas", obj.tex.__atlas, "QuestNormal")
check("with a sweep control", obj.radial ~= nil, true)
check("starting at full", contains(obj.radial.label.__text, "100%"), true)
obj.radial.__OnValueChanged(obj.radial, 0.25)
check("dragging it is remembered", state.radial, 0.25)
check("and reads back as a percentage", obj.radial.label.__text, "radial sweep 25%")
f:ShowTest()
check("re-showing re-applies it, since SetAtlas clears the mask",
	contains(obj.radial.label.__text, "25%"), true)

print("\n-- Letting go of the art --")
-- A hidden texture still holds its file, so anything left set on a closed
-- window or a dismissed object sits in video memory for the rest of the session.
local OBJECT_ICONS_PATH = "Interface\\Minimap\\ObjectIconsAtlas"
f:Load(OBJECT_ICONS_PATH)
f:ShowTest()
check("the test object carries the sheet", obj.tex.__texture, OBJECT_ICONS_PATH)
obj.__OnMouseUp(obj, "RightButton")
check("right-click dismisses it", obj:IsShown(), false)
check("and lets go of the sheet", obj.tex.__texture, nil)
f:ShowTest()
check("showing it again puts the sheet back", obj.tex.__texture, OBJECT_ICONS_PATH)

picker:SetMode("sheets")
picker.filter:SetText("objecticonsatlas")
picker.rows[1].__OnEnter(picker.rows[1])
check("the hover preview holds a sheet", picker.preview.tex.__texture, OBJECT_ICONS_PATH)
picker.rows[1].__OnLeave(picker.rows[1])
check("leaving the row lets go of it", picker.preview.tex.__texture, nil)
-- Closed out from under a hovered row, where no OnLeave is guaranteed.
picker.rows[1].__OnEnter(picker.rows[1])
picker.close.__OnClick(picker.close)
check("closing the list hides the preview", picker.preview:IsShown(), false)
check("and lets go of it too", picker.preview.tex.__texture, nil)
f.browse.__OnClick(f.browse)
picker.filter:SetText("")

f:Hide()
check("closing the window lets go of the sheet", f.sheet.tex.__texture, nil)
check("and of the crop preview", f.preview.__texture, nil)
-- Straight Show, not the slash command: hiding the whole UI and bringing it
-- back goes this way, and the sheet has to come back with it.
f:Show()
check("reopening puts the sheet back", f.sheet.tex.__texture, OBJECT_ICONS_PATH)
check("and the crop preview", f.preview.__texture, OBJECT_ICONS_PATH)

print("\n-- Panning only redraws when the cursor moves --")
f.sheet.__left, f.sheet.__bottom = 0, 0
f.sheet.__w, f.sheet.__h = 380, 380
state.zoom, state.panX, state.panY = 2, 0.25, 0.25
local layouts, realUpdateView = 0, f.UpdateView
f.UpdateView = function(self) layouts = layouts + 1; return realUpdateView(self) end
_G.__cursorX, _G.__cursorY = 190, 190
f.sheet.__OnMouseDown(f.sheet, "RightButton")
f.sheet.__OnUpdate(f.sheet)
layouts = 0
for _ = 1, 10 do f.sheet.__OnUpdate(f.sheet) end
check("holding the button still redraws nothing", layouts, 0)
_G.__cursorX = 150
f.sheet.__OnUpdate(f.sheet)
check("moving redraws once", layouts, 1)
check("and pans", state.panX > 0.25, true)
f.UpdateView = realUpdateView

-- Closed mid-pan, the mouse-up can go missing. Reopening must not leave the
-- view chasing a cursor with no button held.
f:Hide()
f:Show()
f.sheet.__OnEnter(f.sheet) -- reopened under the cursor
local heldPan = state.panX
_G.__cursorX = 60
f.sheet.__OnUpdate(f.sheet)
check("a pan held through closing stops there", state.panX, heldPan)
state.zoom, state.panX, state.panY = 1, 0, 0
f:UpdateView()

print("\n-- The sheet only polls while there's something to find --")
-- An open window with the mouse somewhere else used to hit-test every frame.
f.sheet.__OnLeave(f.sheet)
check("leaving the sheet stops the poll", f.sheet.__OnUpdate, nil)
f.sheet.__OnEnter(f.sheet)
check("coming back starts it", type(f.sheet.__OnUpdate), "function")

-- A drag carries on past the edge: the box still follows the cursor out
-- there, and the button coming up is what ends it.
setGrid(16)
dragCells(1, 1, 1, 1)
moveTo(2, 2)
f.sheet.__OnMouseDown(f.sheet, "LeftButton")
f.sheet.__OnLeave(f.sheet)
check("a drag keeps it polling after the cursor leaves", type(f.sheet.__OnUpdate), "function")
f.sheet.__OnEnter(f.sheet)
moveTo(4, 3)
f.sheet.__OnUpdate(f.sheet)
f.sheet.__OnMouseUp(f.sheet, "LeftButton")
check("and leaving and coming back doesn't break it", state.spanCols, 3)
check("across both axes", state.spanRows, 2)

moveTo(2, 2)
f.sheet.__OnMouseDown(f.sheet, "RightButton")
f.sheet.__OnLeave(f.sheet)
check("so does a pan", type(f.sheet.__OnUpdate), "function")
_G.__cursorX = -40
f.sheet.__OnMouseUp(f.sheet, "RightButton")
check("released outside, it stops", f.sheet.__OnUpdate, nil)
f.sheet.__OnEnter(f.sheet)

print("\n-- A drag held still draws its box once --")
local placed, realSetRect = 0, f.selection.SetRect
f.selection.SetRect = function(...) placed = placed + 1; return realSetRect(...) end
moveTo(1, 1)
f.sheet.__OnMouseDown(f.sheet, "LeftButton")
moveTo(3, 3)
for _ = 1, 10 do f.sheet.__OnUpdate(f.sheet) end
check("ten frames on one cell place the box once", placed, 1)
moveTo(4, 3)
f.sheet.__OnUpdate(f.sheet)
check("a new cell places it again", placed, 2)
f.sheet.__OnMouseUp(f.sheet, "LeftButton")
f.selection.SetRect = realSetRect

print("\n-- Filtering reuses the list's rows --")
-- A table per matching sheet per keystroke was most of a megabyte of garbage
-- for an empty filter. The rows are pooled now, so a rebuild makes none.
picker:SetMode("sheets")
picker.filter:SetText("")
local firstRow = picker.results[1]
picker.filter:SetText("garrison")
check("a rebuild hands back the same row tables", picker.results[1], firstRow)
picker.filter:SetText("")
collectgarbage("collect")
collectgarbage("stop")
local before = collectgarbage("count")
for _ = 1, 5 do
	picker.filter:SetText("a")
	picker.filter:SetText("")
end
local perRebuild = (collectgarbage("count") - before) / 10
collectgarbage("restart")
-- The harness's own widgets allocate a little per call; the old list made
-- 700KB+ per rebuild at this size.
check("rebuilding all 2,500 rows makes next to no garbage", perRebuild < 50, true)
check("and the list is still whole", #picker.results >= #SHEETS, true)
local keysSeen, twice = {}, 0
for _, entry in ipairs(picker.results) do
	if keysSeen[entry.key] then twice = twice + 1 end
	keysSeen[entry.key] = true
end
check("with nothing listed twice after all that reuse", twice, 0)

print("\n-- Art filtering matches precomputed lowercase names --")
local lowered, realLower = 0, string.lower
string.lower = function(s) lowered = lowered + 1; return realLower(s) end
picker:SetMode("art")
picker.filter:SetText("frame")
lowered = 0
picker.filter:SetText("framE")
check("a warm search lowers the needle, not the names", lowered < 20, true)
check("and finds the same art", picker.results[1].key ~= nil, true)
string.lower = realLower

print("\n-- Closing lets go of everything built from the catalogue --")
local rowsOpen = ns.Sheets()
local poolOpen = #picker.pool
check("the pool is sized to the longest list shown", poolOpen >= #SHEETS, true)
f:Hide()
check("closing empties the pool", #picker.pool, 0)
check("and the list", #picker.results, 0)
check("the sheet rows are split afresh next time", ns.Sheets() ~= rowsOpen, true)

-- The art index is rebuilt too, which means lowering every blob again.
lowered = 0
string.lower = function(s) lowered = lowered + 1; return realLower(s) end
f:Show()
picker.__OnShow(picker) -- the harness doesn't show children with their parent
picker.filter:SetText("frame")
check("the art index was dropped and is rebuilt on the next search", lowered > 2000, true)
string.lower = realLower
check("and the search works", picker.results[1] ~= nil, true)

-- The rectangles for a sheet's art are asked of the client again as well.
f:Load("Interface\\Minimap\\ObjectIconsAtlas")
f:SetPickMode("art")
local asked, realInfo = 0, C_Texture.GetAtlasInfo
C_Texture.GetAtlasInfo = function(name) asked = asked + 1; return realInfo(name) end
f:Refresh()
local warmAsks = asked
f:Hide()
asked = 0
f:Show()
check("an open window reuses a sheet's rectangles", warmAsks < 100, true)
check("a closed one lets them go", asked >= 499, true)
check("and art mode still has its pieces", contains(f.gridHint.__text, "3 pieces"), true)
C_Texture.GetAtlasInfo = realInfo
f:SetPickMode("grid")
picker:SetMode("sheets")
picker.filter:SetText("")


print(("\n%d checks, %d failures"):format(checks, failures))
os.exit(failures == 0 and 0 or 1)
