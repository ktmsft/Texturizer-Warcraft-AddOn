# Changelog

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
