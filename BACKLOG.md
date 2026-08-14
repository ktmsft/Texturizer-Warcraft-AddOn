# Texturizer — backlog

Things wanted but not built, with what is known about whether they are possible.

Each entry says what has been **verified**, what is **assumed**, and what would have to be
checked in a live client before committing to an approach.

Dev-only. `tools/build.ps1` ships an explicit `$files` allowlist, so this never goes out.

Opened August 2026 off the patch 12.1.0 API review. Current version 1.0.3, Interface
`120100`, catalogue built for client `12.1.0.69299` — the live 12.1 build.

---

## Done in 1.0.3

**1 and 2 — ship atlas names, and key the catalogue on FileDataID.** Both shipped, as one
change to the generator and the data format. `Atlases.lua` carries the name of every piece
of art (~570KB), joined one string per sheet and keyed by the sheet's FileDataID; the
rectangles come back from `GetAtlasInfo` at runtime as argued. Unnamed sheets are kept and
labelled from the longest prefix their art agrees on. The browse list gained a Sheets / Art
toggle, and the sheet gained an art pick mode that outlines every named piece and hands
back `SetAtlas`.

Two things the plan got wrong, both cheap:

- **The outline cost was real but the fix was smaller than feared.** Capping drawn outlines
  at 96 and counting the rest is enough — the hint says "96 of 499, zoom in" and zooming is
  the only view they'd be distinguishable at anyway. No per-cell frames, no hover-only
  compromise.
- **The DB2 lowercasing worry was unfounded.** `UiTextureAtlasMember.CommittedName`
  preserves case as committed, so the generator emits the exact registered name and
  `GetAtlasInfo` never has to be case-insensitive. What *did* bite: four names contain a
  space and arrive CSV-quoted, and the old naive comma split kept the quotes.

**4 — radial masking in Test in UI.** A sweep slider under the test object, built only when
`SetRadialProgressBarPercent` exists. Takes 0–1, confirmed against the 12.1 API notes.
Re-applied on every show, because `SetTexture` and `SetAtlas` both clear the mask.

**3, the cheap half.** The generator reports `.svg` sheets each run. Currently zero.

---

## The filename freeze — the number to keep watching

Patch 12.1.0, verbatim from the API changes page:

> Starting in 12.1, new interface texture filenames will no longer be published to the
> ManifestInterfaceData DB, and as a result will not be available via
> `exportinterfacefiles art`. **Existing filenames will remain in the DB.**

Blizzard's stated reason is that texture names hint at unannounced content.

On the live 12.1 build the freeze is **still not biting**: 3 sheets unnamed, up from 1.
The community listfile draws on more than ManifestInterfaceData, so it is not simply
downstream of the thing Blizzard turned off.

Items 1 and 2 are done, so an unnamed sheet is now browsable rather than invisible — the
tool no longer degrades when this number climbs, it just shows more rows labelled by art.
**The patch after 12.1 is still the real test.** Watch the generator's `unnamed` count.

---

## 3. SVG / VectorGraphics output — still waiting for the art

12.1 added SVG texture support: `file="Path/To/Texture.svg"` on ordinary textures, plus a
new `VectorGraphics` object type that renders them at higher quality.

**The wrinkle:** `VectorGraphics` does not support texture coordinates, rotation, or
masking. So for a `VectorGraphics` object there is no crop to emit and Texturizer's entire
output model does not apply. SVG on a *regular* texture is croppable normally, and that
path is fine.

**Still not building it.** Blizzard shipped the capability, not the art — the generator
reports **0 `.svg` sheets** on 12.1.0.69299. A fifth output format pointing at zero files
is wasted work, and the shape of the format depends on what the art turns out to look like.

The reporting is in place, so this becomes a number that moved rather than a thing anyone
has to remember to check.

---

## 5. `ResizeToBoundsRect`

12.1 added `ResizeToBoundsRect`, an addon-safe API that resizes a frame to the bounds of
its children.

The README names the matching limitation: *"Widgets anchor to each other but the window is
a constant size, with no layout engine and no automated overflow detection — so the budget
is worked out by hand."*

This is not reflow and does not make the window resizable in the real sense — "resize" is
still uniform `SetScale` off the corner grip. But it does mean panels can size to their
contents instead of the budget being arithmetic done by hand.

**The layout budget just bit**, which is what this entry said to wait for. Adding the
Sheets / Art toggle to the browse panel meant hand-counting the panel down from 36 rows to
35 — and that count found the old layout was already one row over, running to within a
pixel of the bottom edge. Worth reaching for next time something is added to that panel.

---

## 6. Load-on-demand + the `[Bootstrap]` directive — now the strongest item here

12.1 lets a load-on-demand addon mark specific TOC files to load at startup, via a per-file
`[Bootstrap]` directive. It still requires the addon be enabled.

Texturizer is close to the ideal candidate: an author tool that does nothing until someone
types `/texture`, and it now carries **~790KB** of generated catalogue on every login
(225KB `Sheets.lua` + 570KB `Atlases.lua`) where 1.0.2 carried 193KB.

Item 1 is what made this worth doing. On its own, 193KB was not a problem anyone had;
790KB on every login for a tool used occasionally is a different argument.

Shape: make the addon LoD, `[Bootstrap]` a small file that registers `/texture`, `/tex`
and `/texturizer` and nothing else, and let the catalogue plus the UI load on first open.

**Check first:** the slash-command stub has to load the rest and then open the window in
one go, so a first `/texture` is not a no-op that needs typing twice. Also confirm what LoD
does to `SavedVariables` (`TexturizerDB`) — the window position, pins, recents, scale,
browse mode and pick mode all live there and must survive a session where the addon never
loads.

---

## 7. Not from 12.1, but adjacent

- **`Frame:SetOnUpdateMode(mode)`** — new in 12.1, modes `Disabled`, `RunWhenVisible`
  (default), `RunWhenVisibleOnce`, `RunOnce`, `RunAlways`. Looked at while doing art mode:
  the `OnUpdate` handlers here are all genuine polling loops (cursor tracking on the sheet,
  the sizer and grip drags), not settle-once handlers, so none of them wants `RunOnce`. The
  one thing worth considering is `Disabled` on the sheet's tracker while the browse panel
  covers it. Marginal; not doing it.
- **More of the radial API.** `SetRadialProgressBarStartOffset`, `EndOffset`, `Reverse` and
  `Feather` all exist and are all unexposed. The sweep slider answers the question people
  actually have; four more controls hanging off the test object would not. Add them if a
  real need turns up.
- **Nothing else in 12.1 touches this addon.** The patch is overwhelmingly about secret
  auras, aura containers and Forbidden Aspects, none of which apply to a texture browser.
  Checked: no aura APIs, no unit APIs, no secure frames, no removed function in use.

---

## Order

6 is now the one with an argument behind it, and it falls out naturally from the data file
having quadrupled. 3 is waiting on Blizzard. 5 whenever the browse panel next changes.
