# Texturizer — backlog

Things wanted but not built, with what is known about whether they are possible.

Each entry says what has been **verified**, what is **assumed**, and what would have to be
checked in a live client before committing to an approach.

Dev-only. `tools/build.ps1` ships an explicit `$files` allowlist, so this never goes out.

Opened August 2026 off the patch 12.1.0 API review. Current version 1.0.2, Interface
`120007, 120100` (one build covering the live client and the 12.1 PTR), catalogue built for
client `12.0.7.68453`.

---

## The thing that forces items 1 and 2

Patch 12.1.0, verbatim from the API changes page:

> Starting in 12.1, new interface texture filenames will no longer be published to the
> ManifestInterfaceData DB, and as a result will not be available via
> `exportinterfacefiles art`. **Existing filenames will remain in the DB.**

Blizzard's stated reason is that texture names hint at unannounced content.

Nothing breaks today. Existing names stay, `gen_sheets.lua` builds from `UiTextureAtlas`
+ `UiTextureAtlasMember` joined against the community listfile rather than from
ManifestInterfaceData, and every path already in `Sheets.lua` keeps resolving.

What breaks is the **future**. The community listfile is downstream of published
filenames. From 12.1 on, new art arrives in the DB2s with a FileDataID and atlas names
but no path — which is exactly the case `gen_sheets.lua` currently discards into its
`missing` counter ("in the DB2 but unnamed in the listfile"). So the catalogue freezes at
2,445 sheets and that counter climbs every patch, silently, while the tool quietly stops
covering new content.

Items 1 and 2 are the same piece of work and together they make Texturizer indifferent to
Blizzard's naming policy. That is the point of doing them.

### Measured against the 12.1 PTR, 10 August 2026

The regenerate was rehearsed end to end against build `12.1.0.69214` (wago.tools carries the
PTR DB2s, so this did not need waiting for the patch). Result:

| | live `12.0.7.68974` | PTR `12.1.0.69214` |
|---|---|---|
| sheets | 2,446 | 2,517 |
| pieces of art | 16,651 | 17,471 |
| skipped, unnamed in the listfile | 1 | 3 |

**The freeze is not biting yet.** Of the 74 sheet files 12.1 adds, **72 are already named** in
the community listfile — the `missing` counter moves 1 → 3, not the cliff this section
assumed. The listfile draws on more than ManifestInterfaceData, so it is not simply
downstream of the thing Blizzard turned off.

That lowers the urgency of 1 and 2 but does not remove it: this is one build, most of whose
art was probably named before the policy changed. **The patch after 12.1 is the real test** —
watch whether that counter climbs. It is now the number to watch, which is exactly what it
was put there for.

Two new groups appear in 12.1: `Friends` and `UICrosshairEngineerSkin2x`.

---

## 1. Ship atlas names; let the client hand back the rectangles

**Wanted:** browse and search the ~16,651 atlases, not just the 2,445 sheets they sit on.

Today an atlas name only works if you already know one — type it in the filter, press
Enter, the sheet loads with a blue outline (`ResolveInput`, `Texturizer.lua` ~75). There
is no way to *discover* a name. That is backwards: the atlas is the useful unit of art and
the sheet is just where it happens to live.

### Verified

- `tools/gen_sheets.lua` already downloads and parses `UiTextureAtlasMember` — and throws
  away everything except a row count (the `counts[file] = ... + 1` loop, ~69-87). The
  atlas **name** column is sitting in a file the generator already reads.
- The addon already calls `C_Texture.GetAtlasInfo(name)` and gets back
  `leftTexCoord` / `rightTexCoord` / `topTexCoord` / `bottomTexCoord`, plus `width` and
  `height` in real pixels (`Texturizer.lua` ~76-93).

**So the rectangles do not need shipping — only the names.** Ask the client for each rect
at runtime. That is smaller, it is always right, and it survives Blizzard re-packing a
sheet, which is the same argument that already makes `SetAtlas` preferred over raw
coordinates in the output.

### What it unlocks

- **Search by art, not by file.** Filtering `housing` today finds sheets whose *path*
  says housing. Against atlas names it finds the actual pieces.
- **The grid problem largely goes away for named art.** The current loop is "guess 16×16,
  it halves the icons, try 12×5, nudge." If the sheet knows its own atlas rectangles, draw
  them and let someone click real art. The `cols × rows` grid stays for the unnamed
  remainder — which is the case it is genuinely for.
- **Unnamed sheets become browsable** — see item 2. This is the dependency.

### Cost, and the thing to decide

Roughly 16.6k strings. Call it 400–600KB of Lua on top of the 193KB `Sheets.lua` already
is. Real, but not disqualifying for a tool only addon authors install.

Two notes if it becomes its own file:

- Add it to **both** `Texturizer.toc` and the `$files` list in `tools/build.ps1`. The
  build already guards that pair in both directions (TOC-loads-but-unshipped, and
  shipped-but-never-loaded), so a mismatch fails the build rather than shipping broken —
  but it *will* fail the build, so do both.
- `check_order.lua` skips `Sheets.lua` as generated data with no functions in it. A
  generated atlas table wants the same exemption.

### Assumed, not checked

- That `UiTextureAtlasMember`'s name column is populated for the rows we care about, and
  that DB2 lowercasing does not break `GetAtlasInfo` lookups. DB2 atlas names being
  lowercased is a known trap already documented in the README — confirm `GetAtlasInfo`
  is case-insensitive before relying on it, or normalise at generation time.
- That drawing several hundred atlas outlines on one sheet stays cheap. The existing
  design deliberately draws **one** image and hit-tests arithmetically because one widget
  per cell does not scale (a 64×64 grid is 4,096 frames). Outlining every atlas on a busy
  sheet risks re-introducing exactly that. Likely wants the same treatment: draw outlines
  only for what is on screen, or only on hover.

---

## 2. Key the catalogue on FileDataID, not on path

**Wanted:** a sheet with no name is still browsable.

`SetTexture(fileID)` takes a number, and `USAGE.md` already tells people to type file IDs
because "much retail art has no path any more." The generator is the only part still
treating a listfile hit as mandatory.

### Shape

- Emit `{ fileID, path or nil, group, count, w, h }` — stop dropping rows that miss the
  listfile.
- Where there is no path, **label the row from its atlas names** (item 1). For browsing
  that is arguably a better label than a directory path anyway: "the sheet holding
  `housing-decor-frame`" tells you more than a folder does.
- Snippet output falls back to `tex:SetTexture(5678901)` for the Lua form. Check what the
  XML and markup forms want for a bare ID — markup measures in texels against a declared
  size, so the catalogue's `w`/`h` still carry it.
- Group unnamed sheets by a common atlas-name prefix rather than by directory.

### Needs deciding

Whether unnamed sheets mix into the main list or sit behind a filter. Mixing is more
honest about what exists; a filter avoids burying the named art people came for. Lean
mixed, with the row visibly labelled by ID.

---

## 3. SVG / VectorGraphics output — wait for the art

12.1 added SVG texture support: `file="Path/To/Texture.svg"` on ordinary textures, plus a
new `VectorGraphics` object type that renders them at higher quality.

**The wrinkle:** `VectorGraphics` does not support texture coordinates, rotation, or
masking. So for a `VectorGraphics` object there is no crop to emit and Texturizer's entire
output model does not apply. SVG on a *regular* texture is croppable normally, and that
path is fine.

**Not building it yet.** Blizzard shipped the capability, not the art. A fifth output
format pointing at zero files is wasted work, and the shape of the format depends on what
the art turns out to look like.

**Do now, cheaply:** have `gen_sheets.lua` notice and report `.svg` extensions, so the day
one appears in `UiTextureAtlas` it shows up in the generator's output instead of passing
unremarked. Same reasoning as the `missing` counter — a number that moves is how you find
out the ground shifted.

---

## 4. Radial masking in Test in UI

12.1 added `SetRadialProgressBarPercent`, `SetRadialProgressBarStartOffset`,
`SetRadialProgressBarEndOffset`, `SetRadialProgressBarReverse` and
`SetRadialProgressBarFeather` on textures and status bars — radial masks without the old
mask-texture workaround.

A lot of what is worth lifting off these sheets is rings, arcs and circular frames, and
"does this work as a radial sweep" currently cannot be answered without leaving the tool
and writing code. A percent slider on the Test-in-UI object answers it in place.

Fits the existing design: Test in UI already exists precisely because `/run` truncates near
255 characters, so anything that avoids a copy-paste round trip belongs there.

Optional. Behind 1 and 2.

---

## 5. `ResizeToBoundsRect`

12.1 added `ResizeToBoundsRect`, an addon-safe API that resizes a frame to the bounds of
its children.

The README names the matching limitation: *"Widgets anchor to each other but the window is
a constant size, with no layout engine and no automated overflow detection — so the budget
is worked out by hand."*

This is not reflow and does not make the window resizable in the real sense — "resize" is
still uniform `SetScale` off the corner grip. But it does mean panels can size to their
contents instead of the budget being arithmetic done by hand. Worth reaching for the next
time the layout budget bites, rather than as a change on its own.

---

## 6. Load-on-demand + the `[Bootstrap]` directive

12.1 lets a load-on-demand addon mark specific TOC files to load at startup, via a per-file
`[Bootstrap]` directive. It still requires the addon be enabled.

Texturizer is close to the ideal candidate: an author tool that does nothing until someone
types `/texture`, currently carrying 193KB of generated catalogue on every login — and
item 1 would roughly quadruple that.

Shape: make the addon LoD, `[Bootstrap]` a small file that registers `/texture`, `/tex`
and `/texturizer` and nothing else, and let the catalogue plus the UI load on first open.

**Check first:** the slash-command stub has to load the rest and then open the window in
one go, so a first `/texture` is not a no-op that needs typing twice. Also confirm what LoD
does to `SavedVariables` (`TexturizerDB`) — the window position, pins, recents and scale
all live there and must survive a session where the addon never loads.

Only worth doing alongside item 1. On its own, 193KB is not a problem anyone has.

---

## 7. Not from 12.1, but adjacent

- **`Frame:SetOnUpdateMode(mode)`** — new in 12.1, modes `Disabled`, `RunWhenVisible`
  (default), `RunWhenVisibleOnce`, `RunOnce`, `RunAlways`. There are 5 `OnUpdate`
  references in `Texturizer.lua`; any that exist to settle layout once become `RunOnce`
  instead of a handler that unsets its own script. Housekeeping.
- **Nothing else in 12.1 touches this addon.** The patch is overwhelmingly about secret
  auras, aura containers and Forbidden Aspects, none of which apply to a texture browser.
  Checked: no aura APIs, no unit APIs, no secure frames, no removed function in use.

---

## Order

1 and 2 together, as one change to `gen_sheets.lua` and the `Sheets.lua` format plus
whatever in `Texturizer.lua` reads it. They are what keeps the tool alive past this patch;
everything else is nice-to-have. 6 falls out naturally once the data file grows. 3 is a
one-line generator change now and a real feature later. 4, 5 and 7 whenever.
