# WinOS Desktop Folders Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add folders to the WinOS desktop: create via long-press menu with keyboard naming, open by tap, hold app icons in them by drag (move semantics), extract and delete (empty only).

**Architecture:** Single-file Lua change in `WinOS.lua`. New `DESKTOP_FOLDERS` table beside `DESKTOP_ICONS`; icons get an `onDesktop` flag instead of being removed from the static list, so their actions survive moves. Folders persist in a new optional config line 6. The notepad touch keyboard (`npDrawKeys`/`npTapKeys`/`npSpecs`) is reused for the naming dialog. Verification is a throwaway host-side smoke harness (EdgeTX globals stubbed, real filesystem in `$TMPDIR`) plus `luac -p`, because the codebase has no test runner and the target is a radio.

**Tech Stack:** Lua 5.3/5.4 (EdgeTX subset), EdgeTX `lcd`/`io`/`dir`/`fstat`/`mkdir` APIs. Host tooling: `luac -p` (Lua 5.4.6 at `/Users/volodymyr.ostapiv/radioconda/bin/luac`).

**Spec:** `docs/superpowers/specs/2026-12-21-winos-folders-design.md`

## Global Constraints

- Everything in `WinOS.lua` (repo root), one file, no new files shipped to the radio.
- Lua must stay EdgeTX-compatible: no `goto`, no 5.4-only syntax, wrap risky fs calls in `pcall` like existing code.
- Config backwards compatibility: a cfg file without line 6 must load unchanged (no folders).
- Comments only where a future reader would hit a trap (project CLAUDE.md rule).
- Commit after each task with `Co-Authored-By: Claude Code <noreply@anthropic.com>` trailer.
- Config line 6 format (exact): `name|x,y|id,id;name|x,y|id,id` — `;` separates folders, `|` separates name/pos/members, `,` separates member ids.

## Review Focus

Failure modes the spec implies that tasks must pin down:

1. **Old cfg without line 6** loads with zero folders, nothing crashes → Task 2 harness scenario.
2. **Folder name containing `,`** (keyboard row 4 has `,.-`) must not corrupt the members field → Task 3 harness scenario (name `a,b`); `|` and `;` are stripped by sanitize, not typed, but sanitize must still remove them.
3. **Duplicate folder names** → second one gets ` (2)` suffix; window ids `folder:<name>` stay unique → Task 3.
4. **Desktop full** (all grid cells occupied) → new folder still lands somewhere on screen → Task 3.
5. **Moved long-press must not offer delete** (only stationary release does) → Task 5 harness scenario.
6. **Non-empty folder delete attempt** → status toast, folder survives → Task 5.
7. **Extract from an emptied folder** → empty folder remains on desktop, icon back → Task 4.
8. **In-folder icon is not draggable/tappable on desktop** (`onDesktop=false` skips all three loops) → Task 2 draw + Task 4 tap.

---

### Task 1: Host smoke harness (throwaway, not committed)

**Files:**
- Create: `$TMPDIR/winos-smoke/winos-smoke.lua` (scratch dir; recreate fresh per session)
- Reads: `WinOS.lua` (copied + path-rewritten, never modified)

**Interfaces:**
- Produces (used by Tasks 2–5): `node` table with `setup()`, `tick(n)`, `run(frames)`, `first(x,y)`, `slide(x,y)`, `brk()`, `tap(x,y)`, `tapText(label)`, `readCfg()`, `writeCfg(text)`, `assertContains(haystack, needle)`, `assertNotContains(haystack, needle)`.

No TDD here — the harness IS the test infrastructure. The repo ships nothing.

- [ ] **Step 1: Create scratch dir and harness**

`mkdir -p "$TMPDIR/winos-smoke"`. Write `$TMPDIR/winos-smoke/winos-smoke.lua` implementing:

- **Path rewrite:** read repo `WinOS.lua` source, `gsub("/SCRIPTS/TOOLS", SCRATCH)` where `SCRATCH = os.getenv("TMPDIR").."/winos-smoke/radio"` (create it), write to `SCRATCH .. "/WinOS.lua"`. This redirects `CFG_PATH`, `TOOLS_DIR`, `NOTES_DIR` into scratch.
- **Event constants** (any distinct numbers): `EVT_TOUCH_FIRST=201, EVT_TOUCH_SLIDE=202, EVT_TOUCH_TAP=203, EVT_TOUCH_BREAK=204, EVT_EXIT_BREAK=205, EVT_VIRTUAL_EXIT=206, EVT_EXIT_LONG=207, EVT_VIRTUAL_NEXT=208, EVT_VIRTUAL_PREV=209, EVT_VIRTUAL_ENTER=210`. Also `_G` names `EVT_TOUCH_FIRST`... etc. as globals (WinOS builds `EVT_NAME_BY_CODE` from `_G`).
- **Draw constants:** `SMLSIZE=0, MIDSIZE=1, CENTER=2, RIGHT=4, BOLD=8, SOLID=0, CUSTOM_COLOR=1`.
- **`lcd` stub:** table with `RGB = function(r,g,b) return r*65536+g*256+b end`, `sizeText = function(_,__) return 6,10 end`, and recorder functions for `drawText`, `drawFilledRectangle`, `drawRectangle`, `drawLine`, `drawBitmap` — each records its args into `draws` (reset per frame) and returns nil. `drawText` recorder stores `{x=x, y=y, txt=txt}`.
- **`getTime`:** returns upvalue `T`; `tick(n)` does `T = T + (n or 1)`.
- **`dir(path)`:** pcall `io.popen('ls -A ' .. quoted)`; returns an iterator over non-`.`/`..` names, or nil if path missing. (WinOS `safeDir` pcalls `dir` and iterates.)
- **`fstat(path)`:** dir → `{attrib=16, size=0}`; file → `{attrib=32, size=<bytes>}` (read via `io.open`+`*a`+`close`); missing → return nil.
- **`mkdir(path)`:** `os.execute('mkdir -p ' .. quoted)`; return true.
- **Misc stubs:** `getDateTime = function() return {year=2026,mon=12,day=21,hour=1,min=2,sec=3} end`, `getValue = function() return nil end`, `getVersion = function() return nil end`, `playFile = function() end`, `loadScript = function() error("no child scripts in harness") end`, `LCD_W=480, LCD_H=272`.
- **Load:** `local winos = dofile(SCRATCH .. "/WinOS.lua")`.
- **Node API:**
  - `node.setup()` — wipe+recreate `SCRATCH`, write default cfg (lines 1–5: `theme\nClassic Teal\nWin98 Grey\n1,0,0\n` + empty line 5), `winos.init()`.
  - `node.writeCfg(text)` / `node.readCfg()` — write/read `SCRATCH .. "/winos.cfg"`.
  - `node.tick(n)`, `node.run(frames)` — `frames` × `winos.run(0, nil)`.
  - `node.first(x,y)` = `winos.run(201, {x=x,y=y})`; `node.slide(x,y)` = `winos.run(202,{x=x,y=y})`; `node.brk()` = `winos.run(204, {x=lastX, y=lastY})`; `node.tap(x,y)` = `winos.run(203,{x=x,y=y})`. `lastX/lastY` track the most recent coords passed to first/slide/tap.
  - `node.tapText(label)` — after one `run(1)` frame, find last `draws` entry with `txt == label`, tap at `(rec.x, rec.y + 4)`; error if not found.
  - `node.assertContains(h, n)` / `node.assertNotContains(h, n)` — error with message on mismatch.
- [ ] **Step 2: Baseline run**

Run: `lua "$TMPDIR/winos-smoke/winos-smoke.lua"` (harness ends with a baseline: `setup(); run(5)` must not error).
Expected: prints `BASELINE OK`, exit 0. If `dofile` errors, fix stubs until the unmodified WinOS loads and renders 5 frames.

- [ ] **Step 3: No commit** (scratch file only).

---

### Task 2: Data model, persistence, folder glyph & draw

**Files:**
- Modify: `WinOS.lua` — state decls (~:81), `saveConfig` (~:340), `loadConfig` (~:403), `drawIconGraphic` (~:2293), `drawDesktopIcons` (~:2423), `pruneMissing` (~:2862), desktop-icon loops in `handleDesktopTouch` (~:2668–2683, ~:2834–2840)

**Interfaces:**
- Consumes: harness from Task 1.
- Produces: `DESKTOP_FOLDERS` — local table of `{ name = string, x = number, y = number, members = { <icon id string> } }`, declared beside `DESKTOP_ICONS` (near :81, before `saveConfig` uses it). Icon flag `onDesktop` — boolean field on `DESKTOP_ICONS` entries; `nil` or `true` = on desktop, `false` = stored in a folder. Folder glyph id `"folder"` in `drawIconGraphic(id, x, y)`.

- [ ] **Step 1: Declare `DESKTOP_FOLDERS`**

`local DESKTOP_FOLDERS = {}` immediately after the `local DESKTOP_ICONS` declaration (~:81).

- [ ] **Step 2: `saveConfig` writes line 6**

After the existing `pos` concat, build `fold`: for each folder in `DESKTOP_FOLDERS`, `name .. "|" .. x .. "," .. y .. "|" .. table.concat(members, ",")`, joined with `";"`. Add a 6th `%s` to the format string (keep the trailing `\n`). Old 5-line cfgs still parse (loadConfig guards).

- [ ] **Step 3: `loadConfig` parses line 6**

For `lines[6]`, split on `;`, each entry on `|`: name (strip `;|=`, trim, cap 16 chars, skip entry if empty after strip), `x,y` via `^(-?%d+),(-?%d+)$` clamped like icon positions, members split on `,` keeping only non-empty strings. Append to `DESKTOP_FOLDERS`.

- [ ] **Step 4: `pruneMissing` filters folder members**

After the `DESKTOP_ICONS` rebuild, for each folder keep only member ids that still exist in `DESKTOP_ICONS`.

- [ ] **Step 5: `onDesktop` flag honored in draw and hit loops**

In `drawDesktopIcons`, `drawIconGraphic` dispatch unchanged; add a second loop drawing each folder via `drawIconGraphic("folder", f.x, f.y)` + label (same shadow-text style as icons, `fitText` the label to `ICON_CELL_W`). In `handleDesktopTouch`: the FIRST hold-scan loop (~:2670) and the TAP icon loop (~:2835) skip entries with `ic.onDesktop == false`.

- [ ] **Step 6: Folder glyph**

`drawIconGraphic` gains `elseif id == "folder"` branch: classic Win95 folder — yellow (`C_YELLOW`) back tab rect + body rect with `C_BLACK` outline, drawn within the same ~28×28 box the other glyphs use (`ix = x + 14`, `iy = y + 2` offsets).

- [ ] **Step 7: Harness scenario — old cfg + folder load/draw**

Extend harness baseline section:
1. `setup()` with a 4-line cfg (no line 6) → `run(5)` → no error (old-cfg compatibility, Review Focus #1).
2. `writeCfg` with standard lines + `Games|100,100|calc,doom` on line 6 → `winos.init()` → `run(1)` → no error AND the draw recorder shows glyph rectangles inside the folder cell (`x>=100, y>=100, x<100+ICON_CELL_W`) — proves the folder parsed and drew (Review Focus #1, #8 draw side).
3. Persistence WRITE is proven in Task 3 (new-folder flow writes cfg).

Run: `lua "$TMPDIR/winos-smoke/winos-smoke.lua"` → all scenarios print OK.

- [ ] **Step 8: Syntax check + commit**

Run: `luac -p WinOS.lua` → no output, exit 0.
```bash
git add WinOS.lua
git commit -m "WinOS: folder data model, config persistence, folder glyph

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 3: "New Folder" menu item + naming dialog

**Files:**
- Modify: `WinOS.lua` — forward decls (~:616–623), `openContextMenu` desktop items (~:2135), new section after the `DESKTOP_ICONS` table (~:2291)

**Interfaces:**
- Consumes: `DESKTOP_FOLDERS`, `onDesktop` flag, `npDrawKeys(cx, ky, cw, kh, st, specs)`, `npTapKeys(st, tx, ty)`, `npSpecs(st, extra)`, `npInsert(st, s)`, `npBackspace(st)`, `openWindow(spec)`, `iconX(col)`, `iconY(row)`.
- Produces:
  - `sanitizeFolderName(s)` → string: strip `;|=`, trim, cap 16 chars.
  - `uniqueFolderName(base)` → string: `base` or `base .. " (2)"`, `" (3)"`… until unused (compare against `DESKTOP_FOLDERS` names, case-insensitive).
  - `findFreeSlot()` → `x, y`: scan grid cols `0..N`, rows `0..M` with `iconX(c)`, `iconY(r)`; free = no on-desktop icon and no folder within `ICON_CELL_W`×`ICON_CELL_H` of the cell; fallback if none free: `(2 + (#DESKTOP_FOLDERS * 6) % 40, 2 + (#DESKTOP_FOLDERS * 6) % 40)`.
  - `openNewFolderDialog()` — window `id = "newfolder"`, size `w = min(floor(W*0.66), W-16)`, `h = min(floor(DESK_H*0.9), DESK_H-16)`, centered. Draw: label "Folder name:", sunken white field showing `text .. "|"`, then keyboard via `npDrawKeys` with `npSpecs(st, { {label="OK", fn=...}, {label="Cancel", fn=function() closeWindow(w) end} })`. State mimics notepad: `{ text = "Folder", cur = 6, caps = false, rects = { keys = {} } }` so `npInsert`/`npBackspace` work untouched. OK: `name = uniqueFolderName(sanitizeFolderName(st.text))`; if empty after sanitize → `"Folder"`; insert `{ name = name, x, y = findFreeSlot(), members = {} }` into `DESKTOP_FOLDERS`; `saveConfig()`; `closeWindow(w)`.

- [ ] **Step 1: Forward declaration**

Add `local openNewFolderDialog` to the forward-decl block (~:616–623).

- [ ] **Step 2: Context menu item**

Desktop-target items in `openContextMenu` (~:2135): prepend `{ label = "New Folder", action = function() openNewFolderDialog() end }`.

- [ ] **Step 3: Implement dialog + helpers**

Place `sanitizeFolderName`, `uniqueFolderName`, `findFreeSlot`, `openNewFolderDialog` in a new section after the `DESKTOP_ICONS` table (~:2291), before `drawIconGraphic`. Assignment `openNewFolderDialog = function() ... end`.

- [ ] **Step 4: Harness scenarios**

Extend harness:
1. **Create flow:** `setup()`; `first(300, 150)` (empty desktop area right of icons); `tick(60)`; `run(1)` (hold fires → context menu); `tapText("New Folder")`; `run(1)`; type chars: `tapText("g")`, `tapText("a")`, `tapText("m")`, `tapText("e")`, `tapText("s")`; `tapText("OK")`; `run(1)`. Assert `readCfg()` contains `games|` on line 6.
2. **Comma in name:** repeat flow typing `a`, `,`, `b` → cfg line 6 contains `a,b|` as the NAME field (members field empty) — assert the line matches `a,b|%-?%d+,%-?%d+|$`.
3. **Duplicate name:** create `games` again → line 6 contains `games (2)|`.
4. **Cancel:** open dialog, `tapText("Cancel")` → cfg unchanged.

Run: `lua "$TMPDIR/winos-smoke/winos-smoke.lua"` → all OK.

- [ ] **Step 5: Syntax check + commit**

Run: `luac -p WinOS.lua` → clean.
```bash
git add WinOS.lua
git commit -m "WinOS: New Folder context-menu item with naming dialog

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 4: Folder window — open, launch, extract

**Files:**
- Modify: `WinOS.lua` — folder section (from Task 3), `handleDesktopTouch` TAP section (~:2834)

**Interfaces:**
- Consumes: `DESKTOP_FOLDERS`, `onDesktop` flag, `drawIconGraphic`, `openWindow`, `closeWindow`.
- Produces: `openFolderWindow(folder)` — window `id = "folder:" .. folder.name`. Grid of member icons, 4 per row, cell `ICON_CELL_W`×`ICON_CELL_H` using `drawIconGraphic(id, ...)` + label. Tap member: if not selected → select (navy highlight); if already selected → run its master action (look up the `DESKTOP_ICONS` entry by id, call `.action()`). Bottom bar: button `"To Desktop"` — moves selected member back: set master entry `onDesktop = true`, give it `findFreeSlot()` coords if its stored position is occupied, remove id from `folder.members`, `saveConfig()`, keep window open. Window `w = min(W-8, 4*ICON_CELL_W + 24)`, `h` sized for the member count (min 2 rows).

- [ ] **Step 1: Implement `openFolderWindow`**

In the folder section. Also a `memberById(id)` helper iterating `DESKTOP_ICONS`.

- [ ] **Step 2: Tap routing**

In `handleDesktopTouch` TAP section, before the icon loop (~:2834): loop `DESKTOP_FOLDERS`, if tap inside `ICON_CELL_W-2 × ICON_CELL_H-2` of `(f.x, f.y)` → `openFolderWindow(f)`, return.

- [ ] **Step 3: Harness scenarios**

Extend harness:
1. **Open:** `writeCfg` with `Games|100,100|calc,doom` + `winos.init()`; `tap(100, 100)`; `run(3)` → no error, taskbar shows folder window (assert via no-error only; internals are locals).
2. **Extract:** with same setup, `tap(100,100)` opens window; `run(1)`; tap the Calc cell via `tapText("Calc")` (finds the drawn label); then `tapText("To Desktop")`; `run(1)`; assert `readCfg()` line 6 no longer contains `calc` in the members field (note: line 5 always lists all icons including in-folder ones — do not assert on line 5).
3. **Launch:** open window, tap Calc label twice (select, then launch) → `run(3)` no error (calc window opens; `openCalcApp` path exercised).
4. **Emptied folder stays:** after extracting both members, folder line still present with empty members (`|$` at end).

Run harness → all OK.

- [ ] **Step 4: Syntax check + commit**

Run: `luac -p WinOS.lua` → clean.
```bash
git add WinOS.lua
git commit -m "WinOS: folder window with launch and move-to-desktop

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 5: Drag icon into folder + delete empty folder

**Files:**
- Modify: `WinOS.lua` — `handleDesktopTouch` FIRST hold-scan (~:2668–2683), SLIDE `iconDrag` (~:2612–2616), BREAK `iconDrag` (~:2639–2642), folder draw loop (Task 2), folder section

**Interfaces:**
- Consumes: `DESKTOP_FOLDERS`, `openFolderWindow`, `onDesktop` flag.
- Produces:
  - `iconDrag` extended: `{ icon = <entry>, offX, offY, folder = <folder or nil>, startX, startY, lastX, lastY, moved = bool }`. `icon` is the dragged DESKTOP_ICONS entry OR (when `folder` is set) the dragged folder; a folder drag never sets `icon`. `lastX/lastY` = finger position at the last SLIDE (updated in the SLIDE handler), used as the drop point at BREAK.
  - `openFolderDeleteConfirm(folder)` — window `id = "folderdel:<name>"`, centered, text `"Delete folder '" .. name .. "'?"`, buttons `"Yes"` / `"No"`. Yes → remove folder from `DESKTOP_FOLDERS`, `saveConfig()`, `closeWindow(w)`. No → `closeWindow(w)`.
  - Hold-scan: after the `hitIcon` loop, scan `DESKTOP_FOLDERS` for a cell hit → `holdState = { ..., target = "folder", folder = hitFolder }`.
  - Long-press fire (~:2991): `target == "folder"` → `iconDrag = { folder = holdState.folder, offX = ..., offY = ..., startX = tx, startY = ty, moved = false }`.

- [ ] **Step 1: Folder hold + drag**

Extend FIRST hold-scan, the fire block, and SLIDE: when `iconDrag.folder`, update `folder.x/y` (clamped like icons) and set `iconDrag.moved = true` when distance from `(startX, startY)` exceeds 12px. In all SLIDE branches of `iconDrag`, record `iconDrag.lastX/lastY = tx, ty`.

- [ ] **Step 2: BREAK — drop or delete-or-status**

In the BREAK `iconDrag` block: if `iconDrag.icon` (normal icon drag) → existing behavior, plus drop check: if `(iconDrag.lastX, iconDrag.lastY)` is inside a folder cell → set `ic.onDesktop = false`, append `ic.id` to that folder's `members` (skip if already member), `saveConfig()`. If `iconDrag.folder` → if `not iconDrag.moved`: if `#folder.members == 0` → `openFolderDeleteConfirm(folder)` else `setStatus("Folder not empty")`; else `saveConfig()`. Clear `iconDrag` either way.

- [ ] **Step 3: Hover highlight**

In the folder draw loop: if `iconDrag and iconDrag.icon` and the drag point is inside a folder cell, draw that folder's label cell with a `C_NAVY` tint rectangle behind the glyph (visual drop target).

- [ ] **Step 4: Harness scenarios**

Extend harness:
1. **Drop moves icon:** `setup()`; `writeCfg` with `Games|100,100|` line 6; `init()`. Calc icon sits at `iconX(2), iconY(2)` = **(150, 119)** for 480×272 (`ICON_X0=10, ICON_COL_GAP=70, ICON_Y0=7, ICON_ROW_GAP=56`). `first(160, 130)`; `tick(60)`; `run(1)` (iconDrag starts); `slide(120, 120)`; `run(1)`; `brk()`; `run(1)`. Assert line 6 contains `calc` in the members field. (Calc stays in line 5 — position kept for extract.)
2. **Stationary long-press on empty folder → delete:** `first(110, 110)` (folder cell); `tick(60)`; `run(1)`; `brk()`; `run(1)`; `tapText("Yes")`; `run(1)`. Assert line 6 gone/empty.
3. **Moved long-press never deletes:** `writeCfg` folder again; `first(110,110)`; `tick(60)`; `run(1)`; `slide(200, 200)`; `brk()`; `run(1)`. Assert folder still in cfg (Review Focus #5).
4. **Non-empty stationary long-press:** `writeCfg` with `Games|100,100|calc`; `first(110,110)`; `tick(60)`; `run(1)`; `brk()`; `run(1)` → no error, folder still present.

Run harness → all OK.

- [ ] **Step 5: Syntax check + commit**

Run: `luac -p WinOS.lua` → clean.
```bash
git add WinOS.lua
git commit -m "WinOS: drag icons into folders, delete empty folders

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 6: Manual on-radio verification (user)

**Files:** none (verification only)

- [ ] **Step 1: Hand the user this checklist** (copy the script to the radio first — `WinOS.lua` → `/SCRIPTS/TOOLS/`):
  1. Long-press empty desktop → menu shows "New Folder" first.
  2. New Folder → keyboard → type name → OK → folder appears on desktop.
  3. Tap folder → window opens with members (empty at first).
  4. Drag Calc icon onto folder → Calc disappears from desktop.
  5. Open folder → Calc listed → tap twice → Calculator launches.
  6. Select Calc → "To Desktop" → Calc back on desktop.
  7. Restart WinOS → folder + membership persist.
  8. Long-press empty folder, lift without moving → delete confirm → Yes → folder gone.
  9. Long-press non-empty folder, lift without moving → "Folder not empty" toast.
  10. Long-press folder and drag → folder repositions, no delete dialog.