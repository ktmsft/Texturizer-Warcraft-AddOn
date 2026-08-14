# Texturizer

Tired of guessing texture coordinates and reloading to see if you got it right?
🎨 Texturizer is a sprite sheet browser for addon authors that lists every sheet
in the game, draws the one you pick at size, and hands you the exact
`SetTexCoord` line for whichever cell you click — so you can see the art you're
picking instead of doing arithmetic against a file you can't open.

## ✨ Features

🔍 **Every sheet in the game, searchable**: 2,520 sprite sheets holding 17,471
pieces of art, filtered as you type. Pin the ones you keep coming back to and
they stay at the top.

🖼️ **Search the art, not just the filenames**: flip the list to **Art** and the
filter runs over all 17,471 named pieces instead of the files they sit on.
Searching `housing` finds the actual art rather than folders with that name in
the path. Hover a row to see the piece itself.

🖱️ **Click the real art**: switch **Pick** to **art** and the sheet outlines
every piece Blizzard named on it. Click one and you get a `SetAtlas` call — no
grid to line up, and nothing to get wrong.

🎯 **Click a cell, get the code**: hover to magnify, click to select, or drag a
rectangle for a background strip or a banner. The snippet is ready to paste.

📐 **Grids that fit real art**: set any grid — `16 × 16` or `12 × 5` — with nudge
controls for the sheets that drift off a regular lattice, which is most of them.
Sheets draw at their own shape, so a 2:1 file looks like one and your grid
matches the art.

🧩 **Atlas-aware**: type an atlas name and the sheet it lives on loads with its
region outlined in blue and the snippet already set to `SetAtlas`. Click any cell
to drop back to coordinates.

📋 **Four output formats**: Lua for addon code, `|T|t` markup for chat and
tooltips, XML for frame definitions, or bare numbers for WeakAuras and other
addons' config.

👁️ **Test in the UI**: one click drops the crop on screen as a draggable,
resizable object, so you can see the exact art at its real size — or blown up —
without copying anything anywhere. A **radial sweep** slider answers "does this
work as an arc?" for the rings and circular frames these sheets are full of.

🔍 **Scales to taste**: drag the corner grip to make the whole window bigger or
smaller; it remembers the size.

## Compatibility

World of Warcraft Retail (patch 12.1)

No dependencies required — works standalone.

Every path in the list is one the client really has, joined offline from
Blizzard's own atlas tables rather than guessed. Regenerated per patch.

Also known as "Texturizer." A texture browser, sprite sheet viewer, TexCoord
calculator, atlas name picker, and `SetTexCoord` snippet generator for World of
Warcraft addon development.

---

Sprite sheets are the awkward part of using Blizzard's art in an addon. The file
is one big image, the icon you want is somewhere inside it, and nothing tells you
where. The usual approach is to guess coordinates, `/reload`, squint, repeat.

Built for my own addon work, where finding one icon in a sheet of several hundred
was tedious enough to be worth a tool.

## Using it

```
/texture
```

`/tex` and `/texturizer` do the same thing. The sheet list slides out down the
side. Type to filter it, click a row to load it, or **hover a row to preview the
sheet** without loading it. The list stays put while you work — picking a sheet
doesn't close it or clear what you searched for, so you can walk down a filtered
list looking at each one in turn. The sheet you're on is marked. Close it from
its own corner, or from the button.

The **Sheets / Art** buttons decide what the list holds. Sheets is the files;
Art is the 17,471 individual pieces on them. The filter drives both, so you can
type `housing`, look at the files, then flip and look at the art without
retyping. Art rows preview the piece itself, and clicking one loads it as an
atlas. The two lists keep separate pins and separate histories.

The filter box also loads by name: type a **texture path**, a **file ID**, or an
**atlas name** and press Enter to jump straight to it, even if it isn't in the
list. (A partial word just loads the top match.)

**Pin** anything with the star at the left of its row. Pinned sheets sit at the
top of the list, and stay at the top of a filtered list too when they match. Your
recently loaded sheets sit under them.

Hover a cell to magnify it, click to select. The snippet box at the bottom holds
the code — click it, which selects the whole line, then Ctrl+C.

Escape closes the window. It remembers where you left it, what you pinned, and
whether the list was open.

## Selecting more than one cell

Plenty of what's worth lifting off a sheet isn't one cell — a background strip, a
border piece, a banner. **Drag across the sheet** to select a rectangle; the box
follows while you drag. Or type the shape into the **size** box: `3x2` for three
cells across and two down.

The preview takes the crop's own shape rather than squaring it up, so an 8:1
background strip looks like an 8:1 background strip. A plain click goes back to a
single cell.

## Picking the art directly

The grid exists because nothing told us where the art was. For anything Blizzard
named, that's no longer true — the client knows the rectangle, so the tool can
just ask.

Set **Pick** to **art** and the sheet outlines every named piece on it. Hover one
and its name shows below; click it and the snippet is a `SetAtlas` call. There's
no grid to line up and no coordinates to get subtly wrong, and `SetAtlas` keeps
working if Blizzard re-packs the sheet, which raw coordinates don't.

A busy sheet holds hundreds of pieces, so only the first 96 in view are outlined
and the hint says how many were left out — zoom in and the rest appear, which is
also the only zoom you could tell them apart at.

Sheets whose art was never named fall back to the grid, and the hint says so.
That's what the grid is really for.

## The grid

The **split into** boxes up top decide how the sheet is diced into cells — two
boxes, columns `×` rows, so `16 × 16` or `12 × 5`, and clicking or dragging
selects from those cells. Tab hops between the two. It usually won't fit on the
first try, and often won't fit at all:

- **Cells contain several icons** — go finer.
- **Cells cut icons in half** — go coarser.
- **Nothing square fits.** Plenty of Blizzard's sheets aren't square, and forcing
  square cells onto them means no count ever lines up. That's why the box takes
  any size, not a fixed set of presets: `12` for 12×12, or `12x5` for twelve
  across and five down.

  Sheets are drawn at their **own shape** rather than squashed into a square, so
  a 2:1 file looks like a 2:1 file and the grid you lay over it matches the art's
  real lattice. A typed path is the one case that can't be measured — nothing in
  the API gives a bare file's dimensions — so those still draw square.
- **The cell is the right size but off-centre** — nudge it. `<` `>` `^` `v` shift
  the crop a twentieth of a cell at a time; `+` and `-` tighten and loosen it.
  Blizzard's sheets drift off any regular lattice, so this is normal.

Changing the grid keeps you looking at the same part of the sheet rather than
snapping back to the top-left, because tuning a grid towards the art is the main
reason to change it.

The nudge offsets are folded into the coordinates you copy, so what you paste is
what you saw.

## Copy as

`SetTexCoord` is the right answer inside addon code, but `tex` is a variable
nobody else has, and the same crop gets used in three other places that don't
take fractions of a texture at all. So the snippet comes four ways:

| | for |
|---|---|
| **Lua** | `tex:SetTexture(...)` + `tex:SetTexCoord(...)` — a texture object in addon code |
| **Markup** | `\|T...\|t` — an inline icon in chat, a tooltip or a label |
| **XML** | `<Texture>` with `<TexCoords>` — an XML frame definition |
| **Numbers** | just the four values, for WeakAuras and other addons' config |

The Lua form calls its methods on `tex`, a throwaway name you rename when you
paste.

## Test in the UI

The **Test in UI** button under the snippet renders the current crop as a real
object in the middle of your screen — the art at its true size, with a border so
you can grab it. **Drag it** to move, **drag the corner** to resize it as large
as you like, **right-click** to dismiss. Because the addon draws it directly,
there's no snippet, no copy and no length limit; it's the surest way to see
exactly what a pick looks like in game.

Under it is a **radial sweep** slider. A lot of what's worth lifting off these
sheets is rings, arcs and circular frames, and until 12.1 the only way to find
out whether one worked as a sweep was to leave the tool and write a cooldown
hack. Drag it and watch. The setting sticks between tests.

## Resizing the window

The whole window scales — grab the grip in the bottom-right corner and drag down
to enlarge it, up to shrink it. The sheet and every control grow together, which
helps when the art is small and fiddly to pick. It remembers where you left it.

Markup is the odd one: the escape measures its crop in texels against a declared
texture size, not in fractions. Only the ratio matters, so the crop is right
either way, but real pixel dimensions give exact whole numbers. Those are known
for any sheet in the list and for any atlas — when they aren't, the status line
says so.

When you've loaded an atlas rather than a sheet, each format switches to its
atlas form (`SetAtlas`, `CreateAtlasMarkup`, `atlas="..."`).

## Loading by name

The sheet list's filter box also loads by name: type a **texture path**, a **file
ID** — much retail art has no path any more — or an **atlas name**, and press
Enter. Filtering and loading share the one box.

Atlases are the useful case. They're Blizzard's own index into these same sheets,
so if you know one piece of art you get everything near it: the sheet it lives on
loads, its rectangle is outlined in blue, and the snippet starts as `SetAtlas`.
Click any cell to drop back to coordinates.

An atlas name is also the only input that can be checked. Nothing in the API can
confirm a texture *file* exists, so a typo isn't an error — it's an empty square.
The status line says which of the three you gave it, and admits when it can't
tell you anything.

## Where the sheet list comes from

It isn't discovered at runtime; it can't be. WoW's Lua has no filesystem access,
the art lives inside CASC rather than as files on disk, and no API enumerates
textures or atlases.

So it's built offline instead, by joining Blizzard's own `UiTextureAtlas` tables
against the community listfile — a file with an atlas on it is a sprite sheet by
definition. **2,520 sheets holding 17,471 pieces of art**, every path one the
client really has. See `tools/gen_sheets.lua`; re-run it per patch.

The art names ship too, but not their rectangles: the client hands those back at
runtime, which is smaller, always current, and survives Blizzard re-packing a
sheet.

A handful of sheets have no filename at all — the listfile never got one. They're
in the list anyway, addressed by file ID and labelled from the art on them, since
`SetTexture` takes a number perfectly well. From patch 12.1 Blizzard stopped
publishing new interface texture filenames, so expect more of these over time.

Sheets carrying no atlases aren't in the list — `Interface\Minimap\ObjectIcons`
is one — but still load if you type them.

## Working on it

```
luajit tests/test_texturizer.lua
```

280 checks against a stubbed WoW API, covering the coordinate maths, the hit
test, rectangle selection, every output format, the grid parsing, the browse
panel, art search and picking, pinning and the saved variables. It loads the real
generated `Sheets.lua` and `Atlases.lua`, so a bad generator run fails the suite.

It does not cover anything about how the thing *looks* — the widgets are hollow,
so frame sizes are checked as numbers, not as pixels anyone has seen.

```
.\tools\build.ps1
```

Builds the upload zip into `dist\`. Runs the suite first and refuses to package
on a failure, on a `Sheets.lua` or `Atlases.lua` that doesn't match its own
header, on the two being generated from different client builds, or on a TOC
that disagrees with what's being shipped.

Copyright (c) 2026 KTM (abitofmoss). All rights reserved. See LICENSE.
