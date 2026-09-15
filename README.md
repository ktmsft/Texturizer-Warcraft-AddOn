# Texturizer

A developer tool for a closed platform, and a small case study in what you build
when the environment refuses to tell you anything.

Texturizer is an addon for *World of Warcraft* that helps other addon authors use
the game's built-in artwork. The narrow purpose is real, but the interesting part
is **why a tool like this has to exist**, and the constraints are general enough
that the repo is worth a read even if you'll never launch the game. To use it, see
[USAGE.md](USAGE.md); for the long-form rationale, [DESIGN.md](DESIGN.md).

Not affiliated with or endorsed by Blizzard Entertainment. All rights reserved.

---

## The 30-second version

- WoW's UI is extensible through **addons**: sandboxed Lua programs the game loads
  at startup, with a published API and no access to the outside world.
- The game's UI art ships as **sprite sheets**: one big image with dozens or
  hundreds of icons packed in. To draw one icon you reference the *sheet* plus a
  **crop rectangle** — four numbers, expressed as *fractions of the image*.
- Those four numbers are undiscoverable from inside the program, so the normal
  workflow is **guess, restart the UI, squint, adjust, repeat.**
- Texturizer replaces that loop: browse the sheets, click the icon, copy the
  generated code — or drop it straight on screen to see it.

Two things make it more than a form over a table:

1. You **can't enumerate the game's art at runtime**, so the catalogue is built
   offline from public data and shipped as a table.
2. The sheet is **drawn once and hit-tested arithmetically**, not built from one
   widget per cell, because the naïve version needs thousands of frames.

---

## Background for non-players

**Addons are Lua.** The game embeds a Lua 5.1 runtime, loads addon folders at
startup, and exposes a large C-backed API. It's sandboxed: no `io`, no sockets, no
filesystem. An addon can *draw* with the client's textures but can't inspect the
machine it runs on.

**Drawing means a texture plus a crop:**

```lua
tex:SetTexture("Interface\\Minimap\\ObjectIcons")   -- the whole sheet
tex:SetTexCoord(0.4375, 0.46875, 0.46875, 0.5)      -- left, right, top, bottom
```

`SetTexCoord`'s four arguments are the fraction of the image to show, in `[0,1]`.
The values above pull one ~32px icon out of a 1024px sheet; get them slightly
wrong and you render half of two neighbours.

**Atlases** are Blizzard's own named crops — the client ships a table mapping
`questnormal` to `(file, left, right, top, bottom)`. When a name exists,
`SetAtlas("questnormal")` is more robust than raw coordinates, since it survives
Blizzard re-packing the sheet. Texturizer prefers atlases and falls back to
coordinates.

---

## Why you can't just list the art

The obvious design — enumerate the textures, show thumbnails, let the user pick —
is impossible, and three independent barriers each block it alone:

1. **No filesystem.** Addon code can't open, list, or stat files. It can ask the
   renderer to *draw* a path, but not whether that path exists. A wrong path
   throws nothing — it draws nothing.
2. **The art isn't on disk as files.** The client stores assets in **CASC**, a
   content-addressed archive keyed by numeric file IDs, not paths.
3. **No enumeration API.** The one relevant function answers *"does this named
   atlas exist?"* — a membership test, with no list operation behind it.

So the catalogue can't be discovered at runtime. It's built **ahead of time** and
shipped with the tool.

---

## Building the catalogue offline

[`tools/gen_sheets.lua`](tools/gen_sheets.lua) builds the sheet list from published
data and bakes it into [`Sheets.lua`](Sheets.lua): one string, a line per sheet,
which the addon only splits into rows the first time the window opens. The join:

```
UiTextureAtlasMember  →  UiTextureAtlas  →  FileDataID  →  listfile  →  path
```

It draws on Blizzard's client database dumps (DB2, via `wago.tools`), which define
the atlases and which file each sits on by numeric ID, plus a community
**listfile** that maps those IDs back to paths. The one join does three jobs:

- **Existence proof** — every path comes from the client's own tables, so nothing
  is invented. Given barrier #1, where wrong paths fail silently, that's the whole
  ballgame.
- **Relevance filter** — a file with an atlas on it *is* a sprite sheet; files
  without are single images that don't need this tool. The subset selects itself.
- **Sort key** — it yields art-count per sheet, the best thing to sort a browse
  list by.

Current output: **2,520 sheets holding 17,471 pieces of art**, for build
`12.1.0.69299`. Regenerated per patch.

The atlas *names* ship as a second generated file; their rectangles don't.
`C_Texture.GetAtlasInfo` hands those back at runtime, which is a third the size,
can't drift from the client, and survives Blizzard re-packing a sheet — the same
argument that makes `SetAtlas` the better output.

Sheets the listfile has no name for are kept and addressed by FileDataID rather
than dropped. That case matters more from 12.1 on, where Blizzard stopped
publishing new interface texture filenames; the generator reports the count each
run, so the day the community listfile stops keeping up is a number that moved
rather than a silence.

Two data-quality traps, both producing plausible-but-wrong output rather than an
error: the listfile's capitalisation is best-effort (the same directory appears
under several spellings, so the generator settles each on its dominant spelling),
and DB2 atlas names are lowercased (which makes the dump *look* incomplete when it
isn't).

On that second one — shipping the names made it worth settling rather than
working around. `UiTextureAtlasMember.CommittedName` preserves case as committed
(`MainPet-PetFamilyFrame`, not `mainpet-petfamilyframe`), so the generator emits
the name exactly as the client registered it and `GetAtlasInfo` never has to be
case-insensitive for this to work. Four names contain a space and arrive
CSV-quoted, which is why the parser handles quoted fields: splitting on commas
alone keeps the quotes and hands the client a name it has never heard of.

---

## The coordinate model

A crop is always in **fractions of the sheet**, never pixels — that's what
`SetTexCoord` takes, so the tool never needs an image's real size to be correct.
Three decisions:

- **Columns and rows are independent.** Many sheets aren't square, so forcing
  square cells means no count ever aligns with the art. You need "twelve across,
  five down", which no square preset contains — hence a `cols × rows` grid.
- **Nudge offsets are fractions of a cell.** Real sheets drift off any regular
  lattice, so a cell that's the right *size* can still be off-centre. `dx`, `dy`
  and an inward `pad` are measured per-cell, staying meaningful as the grid changes.
- **Changing the grid preserves the view, not the index.** Cell 137 of 16×16 is
  elsewhere in 17×16. The current cell's centre is converted to a sheet fraction
  and re-found under the new grid, so the mesh moves while your eye stays put.

---

## Drawing and hit-testing

The first cut made **one clickable widget per cell** — which doesn't scale: a grid
coarse enough to render cheaply has cells holding a dozen icons, and one fine
enough to pick a single icon needs thousands of widgets (a 64×64 grid is 4,096
frames). The working design draws the sheet as **one image** and computes the cell
under the cursor arithmetically:

```
cursor position → subtract origin → divide by size → multiply by grid → floor
```

Constant cost at any density. (Screen y increases upward and texture rows
downward, so the vertical axis inverts on the way through; the read is also
divided by the frame's effective scale, so it survives window scaling.)

Related details, all downstream of "you're picking tiny art":

- **Sheets draw at their own aspect.** A 512×1024 file is a tall rectangle in the
  square draw area, not stretched square, with the grid and hit-test following the
  drawn rectangle. A bare typed path, whose size is unknowable, falls back to
  square.
- **Selection boxes are hollow outlines**, not fills — a fill covers the few-pixel
  thing you're evaluating.
- **Rectangle selection** drags a span of cells, clamped so a span past the edge
  crops at the edge rather than emitting coordinates past `1.0`.

### Seeing it for real: the Test button

The **Test** button builds the texture itself and drops it on screen as a
draggable, resizable object. It exists because the obvious alternative fails: the
game's `/run` chat command executes Lua, but chat input caps near **255
characters** and silently truncates past it, turning a long snippet into a syntax
error. Rendering from inside the addon has no string, so there's no length to
overflow.

---

## Output formats

The same rectangle lands in four different places, so it's emitted four ways:

| Form | Consumer |
|---|---|
| **Lua** | `SetTexture` + `SetTexCoord` in addon code |
| **Markup** | an inline-image escape, for chat, tooltips and labels |
| **XML** | a `<Texture>` element for XML-declared frames |
| **Numbers** | the four raw values, for other addons' config (e.g. WeakAuras) |

Markup is the awkward one: its escape measures the crop **in texels against a
declared texture size**, not fractions, so real pixel dimensions are used when
known (from the atlas or the catalogue) and a default stands in otherwise, with
the status line saying which. When an atlas is loaded, every format switches to
its atlas-based variant.

---

## Platform constraints the tool leans into

- **No clipboard access.** Addons can't write the system clipboard, so output is a
  text field that selects itself on click; you press Ctrl+C. There's deliberately
  no "Copy" button — one can't be built.
- **No path validation.** A wrong path draws nothing rather than raising, so the
  catalogue holds only verified paths, atlas names are membership-tested, and a
  typed path's status line admits it can't confirm anything. Honest uncertainty
  beats a validation function that lies.
- **Fixed-size window.** Widgets anchor to each other but the window is a constant
  size, with no layout engine and no automated overflow detection — so the budget
  is worked out by hand. "Resize" is uniform `SetScale` off a corner grip, not a
  true reflow.

---

## Building

```sh
luajit tests/test_texturizer.lua      # run the suite (no game required)
.\tools\build.ps1                     # package a release zip
```

`build.ps1` produces `dist\Texturizer-<version>.zip` laid out the way the client's
loader expects (a `Texturizer/` folder containing a matching `.toc`). It reads the
version from the TOC, runs the suite and refuses to build on a failure or a
`Sheets.lua`/TOC mismatch, strips `--@debug@` blocks, and writes zip entries with
forward slashes (PowerShell's `Compress-Archive` uses `\`, which the zip spec
forbids).

---

## Repository layout

| Path | What |
|---|---|
| `Texturizer.lua` | The addon. One file, ~1,640 lines. |
| `Sheets.lua` | Generated catalogue. Do not hand-edit. |
| `Texturizer.toc` | Addon manifest the client reads. |
| `tools/gen_sheets.lua` | Offline catalogue generator. Re-run per patch. |
| `tools/build.ps1` | Packaging + release checks. |
| `tools/check_order.lua` | Forward-reference linter (runs in the build). |
| `tests/test_texturizer.lua` | Stubbed-API test suite. |
| `USAGE.md` · `DESIGN.md` | Usage guide · design rationale. |

`luajit` runs the tests and syntax-checks the source; the build script is
PowerShell. The addon itself needs a retail WoW client to run.

---

## License

Copyright (c) 2026 KTM (abitofmoss). All rights reserved. See [LICENSE](LICENSE).

Releases 1.0.0 and 1.0.1 shipped an MIT `LICENSE.txt` by mistake while the TOC
already reserved rights. An MIT grant can't be withdrawn from anyone who has it,
so those two releases stand as they went out; everything from 1.0.2 on is under
the licence above. The build fails now if the shipped licence text disagrees with
what the TOC claims.
