# Texturizer — design

A technical write-up of what this is, why it's harder than it sounds, and how it
works. Written for a general software audience; no knowledge of the game or its
modding ecosystem is assumed.

---

## The setting, briefly

World of Warcraft lets people extend its interface with **addons**: sandboxed Lua
programs that the game loads at startup. They can build windows, read game state
through a published API, and draw using the game's own artwork.

That last part is where this tool exists.

The game's UI art is not stored as one file per icon. It's stored as **sprite
sheets** — single large images with dozens or hundreds of individual pieces packed
into a grid. This is a standard graphics optimisation: one texture upload, one
bind, many images.

To draw a single icon from a sheet, you don't reference the icon. You reference the
sheet and supply a **crop rectangle** — four numbers describing which sub-rectangle
of the image you want. Those numbers are *fractions of the whole image*, not pixels:

```lua
tex:SetTexture("Interface\\Minimap\\ObjectIcons")
tex:SetTexCoord(0.4375, 0.46875, 0.46875, 0.5)   -- left, right, top, bottom
```

Those four magic numbers are the entire problem this tool solves.

---

## The problem

You want one specific icon. To get it you must know two things: **which file** it's
in, and **which fractional rectangle** inside that file.

Neither is discoverable from inside the program.

The conventional workflow is therefore: guess a crop, restart the UI, look at what
appeared, adjust, repeat. Each cycle takes several seconds and the feedback is
purely visual — you're eyeballing whether a rectangle landed on an icon. For a
sheet with a few hundred images this is genuinely miserable, and it's how most
people do it.

Texturizer replaces the loop with: look at the sheet, click the thing you want,
paste the code it gives you.

---

## Why you can't just list the art

The obvious design is a file browser: enumerate the game's art, show it, let the
user pick. This is impossible, and it's worth being precise about why, because
three independent barriers each block it on their own.

**1. The Lua sandbox has no filesystem.** Addon code cannot open, list, or stat
files. It can ask the renderer to *draw* a path, but it cannot ask whether that
path exists. A wrong path is not an error — it silently draws nothing.

**2. The art isn't on disk as files.** The client stores its assets in CASC, a
content-addressed archive format. On a normal installation the interface directory
contains only addons and sound configuration; the artwork is inside opaque archive
files, addressed by numeric IDs rather than paths.

**3. No API enumerates it.** There is one relevant function, which answers "does
*this specific* named atlas exist?" — a membership test. There is no listing
operation to build a catalogue from.

So the catalogue cannot be discovered at runtime. It has to be built ahead of time
and shipped with the tool.

---

## Building the catalogue offline

The generator (`tools/gen_sheets.lua`) constructs the sheet list from published
data, then bakes it into a Lua file the addon loads at startup. The sheet list
goes in as one string, a line per sheet, and is only split into rows when the
window first opens: most sessions never open it, and the string is well under
half the memory of the rows.

The join is:

```
UiTextureAtlasMember  ->  UiTextureAtlas  ->  FileDataID  ->  listfile  ->  path
```

Two public data sources feed it. Blizzard ships client database tables (DB2), dumps
of which are available per build; these define **atlases** — Blizzard's own named
rectangles carved out of sheets — and which file each belongs to. Files are
identified only by numeric ID, so a second source, a community-maintained
**listfile**, maps those IDs back to human-readable paths.

The elegant part is that this join does double duty:

- **It's an existence proof.** Every path comes from the client's own tables, so
  nothing in the catalogue is invented. Given barrier #1 above — where a wrong path
  fails silently and invisibly — this matters enormously.
- **It's a relevance filter.** A file that Blizzard has defined atlases on is, by
  definition, a sprite sheet. Files with no atlases are single images and don't
  need this tool. The join therefore selects exactly the interesting subset without
  anyone hand-curating it.

It also yields, for free, the count of art pieces per sheet — which turns out to be
the most useful thing to sort a browse list by, since density is a good proxy for
"is there anything here worth looking at".

Current output: **2,520 sheets holding 17,471 pieces of art**, for client build
12.1.0.69299. It's regenerated per patch.

### Names ship; rectangles don't

From 12.1 the catalogue is two files. `Sheets.lua` is the sheets; `Atlases.lua`
is the name of every piece of art on them, keyed by the sheet's FileDataID.

The rectangles are deliberately **not** shipped. `C_Texture.GetAtlasInfo(name)`
returns them at runtime, which is smaller (~570KB of names against roughly three
times that with coordinates), cannot drift from the client, and stays correct if
Blizzard re-packs a sheet — the same argument that already makes `SetAtlas` the
better thing to emit than raw coordinates.

The names are joined into one string per sheet rather than 17,000 table entries.
That is a third of the file size, it parses far faster, and it makes the browse
filter affordable: matching a needle is ~2,500 `find` calls over big strings
instead of 17,000 over small ones, and only the sheets that matched get split.

### A sheet with no name is still a sheet

Sheets the community listfile has no path for used to be counted into a `missing`
tally and dropped. They're kept now, addressed by FileDataID — which `SetTexture`
takes perfectly well — and labelled from the longest prefix their art agrees on,
so a row reads `#8116297  housing-multiselect-fx` rather than a bare number.

This matters because of a policy change: from 12.1 Blizzard no longer publishes
new interface texture filenames to `ManifestInterfaceData`, on the grounds that
filenames hint at unannounced content. Existing names stay. The first build under
that policy barely moved the count — 3 unnamed sheets, up from 1, because the
community listfile draws on more than that one source — but the mechanism for
browsing unnamed art now exists rather than being needed later.

### Two data-quality traps

Both were learned the hard way and are worth recording, because both produce
plausible-looking wrong output rather than an error.

**Capitalisation in the listfile is best-effort.** Some paths arrive fully
lowercase; the same directory can appear under several spellings. Grouping by raw
path string yields `Store` and `store` as two unrelated groups. The generator
normalises the prefix and settles each directory on whichever spelling dominates
its entries.

**Atlas names in the DB2 dumps look lowercased.** This makes it seem as though the
dump is incomplete — you search for a name you know exists in its documented
capitalisation and find nothing.

Shipping the names made this worth settling rather than working around, and the
worry turned out to be misplaced: `UiTextureAtlasMember.CommittedName` preserves
case exactly as registered (`MainPet-PetFamilyFrame`, not `mainpet-petfamilyframe`).
Most of Blizzard's newer atlas names simply *are* lowercase, which is what the
appearance was. So the generator emits the name verbatim and `GetAtlasInfo` never
has to be case-insensitive for any of this to work.

**Four atlas names contain a space**, and so arrive CSV-quoted. Splitting a line
on commas alone keeps the quotes and produces `"raid frame"` — a name the client
has never heard of, which would fail as an outline that silently isn't there
rather than as an error. The generator's CSV parser handles quoted fields for
exactly these four rows out of 17,471.

---

## The coordinate model

Everything about the crop is expressed in **fractions of the sheet**, never pixels.
That's what the rendering API takes, and it means the tool never needs to know an
image's real dimensions to produce a correct crop.

Three decisions matter here.

**Columns and rows are tracked separately.** The natural first design is a square
grid — 8×8, 16×16, and so on. But a large fraction of the game's sheets aren't
square, and forcing square cells onto them means no cell count ever aligns with the
art. You need to be able to say "twelve across, five down", and no list of square
presets will ever contain that. The grid input is therefore two boxes, columns and
rows, each taking any number; the parser also accepts `12`, `12x5` or `12,5` from a
single string.

**The nudge offsets are fractions of a cell, not pixels.** The art on real sheets
drifts off any regular lattice — spacing is approximate, margins vary. So a grid
that's the right *size* can still be a few pixels off-centre. Fine adjustment
(`dx`, `dy`, and a `pad` that tightens the crop inward) is measured relative to a
cell, so the adjustment stays meaningful when the grid size changes underneath it.

**Changing the grid preserves the view, not the index.** Cell 137 of a 16×16 grid
is somewhere else entirely in a 17×16 grid. Since the main reason to change the
grid is to tune it towards the art you're already looking at, snapping back to
cell 0 is exactly wrong. Instead the current cell's centre is converted to a
fraction of the sheet, and the cell containing that point under the new grid is
selected. You stay looking at the same art while the mesh moves under it.

---

## Drawing and hit-testing

The first implementation created one clickable widget per cell. It doesn't work,
for a reason that only becomes obvious at scale: a grid coarse enough to render
cheaply has cells containing a dozen images each, and a grid fine enough to select
a single image needs thousands of widgets. At 64×64 that's 4,096 frames for one
window.

The working design inverts it. The sheet is drawn as **one image at full size**,
and the cell under the cursor is computed arithmetically from the cursor's position
relative to the image. Cost is constant regardless of grid density.

```
cursor position -> subtract widget origin -> divide by widget size
                -> multiply by grid dimensions -> floor
```

with one wrinkle: screen coordinates increase upward, texture rows increase
downward, so the vertical axis is inverted on the way through.

Selection extends this to rectangles — dragging selects a span of cells, clamped so
a span extending past the edge crops at the edge rather than producing coordinates
outside the image. Plenty of what's worth extracting isn't one cell: background
strips, border pieces, banners.

Two supporting details fall out of the "you're looking at tiny art" problem:

**Highlight boxes are hollow outlines**, four thin lines each, rather than
translucent fills. A fill covers the thing you're trying to evaluate, which may be
only a few pixels across.

**Zoom steps in powers of two.** A 1024-pixel sheet drawn at 380 pixels is nearly a
3:1 downscale — at full view you're selecting from art you cannot actually resolve.
Power-of-two steps keep texels aligned to pixels, so zooming inspects the image
rather than resampling it into mush.

---

## Output: four targets, one crop

The same rectangle gets pasted into four quite different places, so the tool emits
four forms of it:

| Form | Consumer |
|---|---|
| **Lua** | `SetTexture` + `SetTexCoord` — a texture object in addon code |
| **Markup** | an inline image escape, for chat text, tooltips and labels |
| **XML** | a `<Texture>` element, for XML-declared interfaces |
| **Raw numbers** | the four values, for other tools' configuration fields |

Markup is the awkward one and illustrates why "just emit the numbers" isn't
sufficient. The inline-image escape measures its crop **in texels against a
declared texture size**, not in fractions. Only the *ratio* of crop to declared
size matters, so any consistent declared size crops correctly — but a size that
isn't the file's true size produces ugly non-integer values. Real pixel dimensions
are used when they're known (an atlas reports its own size, and the generated
catalogue carries dimensions), and a documented default stands in otherwise, with
the status line saying so rather than silently pretending.

When the loaded thing is an atlas rather than a raw sheet, every format switches to
its atlas-based equivalent — which is both shorter and more robust, since the name
survives Blizzard repacking the underlying sheet.

---

## Constraints the platform imposes

**No clipboard access.** Addons cannot write to the system clipboard. The output is
therefore a focusable text field that selects its whole contents on click, so the
user presses Ctrl+C themselves. This is the standard workaround in this ecosystem
and is why there is deliberately no "Copy" button — one cannot be built.

**No validation of texture paths.** As above, a wrong path draws nothing rather
than raising. The tool leans on this rather than fighting it: the browse catalogue
contains only verified paths, atlas names *can* be membership-tested and are, and
for a hand-typed path the status line states plainly that it cannot confirm
anything. Honest uncertainty beats a validation function that lies.

**Fixed window, single anchor chain.** Widgets are positioned relative to one
another rather than absolutely, but the containing window's size is a constant, so
the chain has to fit inside it. There's no layout engine to catch overflow, and no
automated way to detect it (see below), so the budget is worked out by hand and
documented. Two real overflows have been caught that way — a list one row too tall,
and a text field inheriting a horizontal offset that pushed its right edge outside
the window.

---

## Testing

The addon runs against a **stubbed platform**: a fake implementation of the game's
API sufficient to load the real source and drive it. `luajit tests/test_texturizer.lua`
runs **325 checks** with no game running, covering the coordinate arithmetic, the
cursor-to-cell hit test, rectangle selection and clamping, all four output formats,
grid parsing, the browse panel's filtering, pinning and hover preview, art search
and picking art off the sheet, saved-settings defaults and migration. It loads the
*real* generated catalogue, both files, so a bad generator run fails the suite.

Art mode is the part where a stub earns its keep. The fake client knows three
atlases on `ObjectIconsAtlas` out of the 499 names shipped for it, which is
exactly the real behaviour — a name the client doesn't recognise is one fewer
rectangle, not an error — so the counts are assertable. One of the three sits
inside another on purpose, because nested art is the normal case on Blizzard's
sheets and "smallest rectangle under the cursor wins" is the rule that makes
clicking one feel right.

What it categorically does **not** cover is appearance. The stub widgets are
hollow — positioning calls are no-ops — so anchoring, wrapping, overlap, and
whether anything renders at all are entirely unverified by it. Frame sizes are
asserted as numbers, not as pixels a human has seen.

This split is the honest one for UI work in a closed environment, and worth stating
explicitly rather than letting a green test run imply more than it means: **the
logic is tested, the layout is reviewed by eye.** Conflating the two is how you
ship a window that computes everything correctly and draws it on top of itself.

---

## Known limits

- The catalogue is a build-time snapshot. New patches add and occasionally
  renumber sheets; regenerate per patch.
- Sheets carrying no atlases are absent from the browse list by construction. They
  still load if the path is typed.
- Path resolution is best-effort by nature — see "no validation" above.
- The tool reports what the client will draw. It cannot tell you what a piece of
  art is *for*, only where it is.
