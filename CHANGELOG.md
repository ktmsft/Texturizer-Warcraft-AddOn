# Changelog

## 1.0.5 — 13 December 2026

- Updated for patch 12.1.7.

## 1.0.4 — 15 September 2026

- About 400 KB lighter at login: the sheet list is only unpacked when you first open
  the window.
- Closing the window frees its art and search data.
- Lighter while typing a filter, panning a sheet or hovering it.

## 1.0.3 — 14 August 2026

- Rebuilt for patch 12.1: **2,520 sheets holding 17,471 pieces of art**, up from
  2,446 and 16,651. New cursor and crosshair art, the Friends revamp, Housing
  showcase panels and the 12.1 Delves entrances.
- **Search the art, not just the filenames.** The browse list has a Sheets / Art
  toggle; Art filters all 17,471 named pieces. Hover a row to see the piece
  itself, click to load it. Art keeps its own pins and history.
- **Click art directly on the sheet.** Set Pick to art and every named piece is
  outlined; clicking one gives you a `SetAtlas` call with no grid to line up.
  Sheets whose art was never named still use the grid, which is what it's for.
- **Radial sweep slider on Test in UI**, using 12.1's new radial masking. Rings
  and arcs are a lot of what these sheets hold, and you couldn't see one working
  as a sweep without leaving the tool.
- Sheets with no filename are now in the list, addressed by file ID and labelled
  from the art on them. From 12.1 Blizzard no longer publishes new interface
  texture filenames, so there will be more of these.
- Loading a sheet by file ID now knows its real size, so it draws at its own
  shape instead of square.
- Drops 12.0.7. This build is for 12.1.

## 1.0.2 — 10 August 2026

- Updated for patch 12.1. Still loads on 12.0.7.
- The licence file in the download is now the right one. Both earlier releases
  shipped an MIT licence by mistake, which is not the licence this addon is
  under.

## 1.0.1 — 22 July 2026

- Test in UI: resizing the rendered object now **locks the crop's aspect ratio**,
  so it scales up or down cleanly instead of stretching. Small crops are scaled
  up keeping their shape too, rather than squared off.

## 1.0.0 — 22 July 2026

First release.

- Browse every sprite sheet in the game — 2,445 of them, holding 16,651 pieces
  of art. Filter as you type, hover a row to preview it, pin the ones you use,
  recents kept underneath.
- Click a cell or drag a rectangle to get its coordinates.
- Any grid size — `16` or `12x5` — with nudge controls for art that doesn't sit
  on a regular lattice.
- Sheets draw at their own shape, so a 2:1 file isn't squashed into a square.
- Load by texture path, file ID, or atlas name — type it into the filter and
  press Enter.
- Copy as Lua, `|T|t` markup, XML, or bare numbers.
- Test in the UI: render the crop as a draggable, resizable on-screen object —
  no copying, and no way to get it wrong.
- Scale the whole window with the corner grip; it remembers the size.
- Zoom and pan over the sheet.
