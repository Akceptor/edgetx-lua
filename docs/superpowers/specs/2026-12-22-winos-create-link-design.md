# WinOS Create Link — Design

Date: 2026-12-22
Status: approved (in conversation, 2026-12-22)
File: `WinOS.lua` (single file)

## Intent

Let the user pin a desktop shortcut ("link") to any `.lua` script from the
My Radio file manager, so the script can be launched from the desktop instead
of browsing to it. Links are ordinary `DESKTOP_ICONS` entries and inherit all
existing icon behavior (drag-move, drag into folders, recycle).

## Goals / Non-goals

- Goals:
  - "Create link" button next to "Run" in the file manager bottom bar when a
    `.lua` file is selected.
  - Link icon gets a recognizable Win-style shortcut glyph (white sheet +
    text lines + corner arrow badge); same glyph for every link.
  - Tapping the link launches the target script via `launchToolScript`.
  - Links persist across restarts (new config line 7).
  - Long-press a link in the Recycle bin: Recover + Delete (full removal —
    icon entry and config line).
- Non-goals:
  - Links to non-`.lua` files.
  - Keyboard path for link creation (ENTER still runs; touch button only).
  - Rename / edit-link-target dialogs.
  - Purge for built-in icons (bin menu stays Recover-only for them; purging
    would ghost them since `purge` never removes built-ins from
    `DESKTOP_ICONS`).

## Current state (what this change touches)

- Run button: bottom action bar, `WinOS.lua:899-905` (draw), `:949-953`
  (touch), shown only for `ext == "lua"`.
- `DESKTOP_ICONS` hardcoded table at `:2362`; positions persisted in config
  line 5 by id (`saveConfig` `:343`, `loadConfig` `:412`).
- Glyphs: `drawIconGraphic(id, x, y)` at `:2781`.
- Config `/SCRIPTS/TOOLS/winos.cfg`: 6 lines, `readAll(CFG_PATH, 512)` cap at
  `:413`; id regex `[%w_]+` at `:435`.
- Recycle bin: `recycleBin.moveTo/recover/purge/location` at `:2568`;
  bin long-press menu at `:2732-2747` (Recover always; Delete only for empty
  folders). `moveTo`/`recover` already work for anything with `.id`.
- `pruneMissing` (`:3515`) keeps icons with no `SCRIPT_REQ` entry — links
  survive pruning untouched.

## Design

1. **Button**: for `ext == "lua"`, draw "Run" (~68 px) and "Create link"
   (~110 px) side by side in the bottom bar; new `st.rects.actLink` hit rect
   and touch handler.
2. **Link creation**: id `link1`, `link2`, … (smallest unused; matches the
   config id regex), label = script name minus `.lua`, deduped with a
   " (2)"-style suffix, position from `findFreeSlot()`,
   `action = function() launchToolScript(path, name) end`, `isLink = true`.
   Status toast "Link created".
3. **Glyph**: `drawIconGraphic` branch for ids starting with `link` — white
   sheet, gray text lines, small arrow badge in the corner.
4. **Persistence**: config line 7, `;`-separated `id|label|path` entries;
   label and path sanitized of `;|=@` and control chars; unparseable entries
   skipped. `loadConfig` rebuilds link icons (clamped positions) after line
   6; `saveConfig` writes the line. Read cap raised 512 → 2048.
5. **Recycle bin**: `purge` extended — for `item.isLink`, remove the icon
   from `DESKTOP_ICONS` as well. Bin context menu offers Delete for links
   (Recover + Delete); built-ins unchanged.
6. **Missing target**: link stays on desktop; launching shows the existing
   "Script Error" box from `launchToolScript`.

## Approach alternatives considered

- **Reuse `TOOLS_DIR` scanning / Start Menu items** — rejected: links must be
  user-creatable at arbitrary paths and live on the desktop; Start Menu items
  are static and pruned by `SCRIPT_REQ`.
- **Store links inside the Recycle-folder config line** — rejected: wrong
  semantics, and line 6 format has no place for a target path.
- **Purge missing-target links in `pruneMissing`** — rejected: Windows keeps
  shortcuts; `launchToolScript` already reports load failure cleanly, and
  pruning would silently destroy user-created items.

## Size

Small change, single file (`WinOS.lua`), ~120-180 added lines.