# WinOS Create Link Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a "Create link" button to the WinOS file manager that pins a desktop shortcut icon for any selected `.lua` script — launchable from the desktop, persistent, and fully deletable through the Recycle bin.

**Architecture:** Single-file Lua change in `WinOS.lua`. Links are ordinary `DESKTOP_ICONS` entries (`isLink = true`, `target = <path>`), so they inherit drag-move, drag-into-folder, and recycle behavior for free. A new `links` table (one top-level local — the main chunk sits at 194/200 locals) holds make/serialize/restore/labelFor/create as fields. Persistence: new optional config line 7 `id|label|path`; positions keep using the existing line 5. Verification is the throwaway host-side smoke harness (EdgeTX globals stubbed, real filesystem in `$TMPDIR`) plus `luac -p`, because the codebase has no test runner and the target is a radio.

**Tech Stack:** Lua 5.3/5.4 (EdgeTX subset). Host tooling: `lua`/`luac` 5.4.6 at `/Users/volodymyr.ostapiv/radioconda/bin/`.

**Spec:** `docs/superpowers/specs/2026-12-22-winos-create-link-design.md`

## Global Constraints

- Everything in `WinOS.lua` (repo root), one file; nothing new ships to the radio. Harness lives in `$TMPDIR` and is never committed; the repo `WinOS.lua` is copied + path-rewritten for the harness, never modified by it.
- Lua stays EdgeTX-compatible: no `goto`, no 5.4-only syntax, risky fs calls wrapped in `pcall` like existing code.
- **Exactly one new top-level local**: `local links = {}`. The main chunk currently has 194 top-level locals and `luac -p` enforces the 200 limit ("too many local variables"). All link helpers are fields on `links` (same pattern as `recycleBin`, see the comment at WinOS.lua:2566). If `luac -p` ever reports local overflow, stop and report — do not hack around it.
- Config backwards compatibility: a cfg without line 7 loads with zero links; line 5 keeps storing positions for ALL icons including links; line 7 stores only links.
- Config line 7 format (exact): `id|label|path;id|label|path` — `;` separates entries, `|` separates fields; id matches `[%w_]+`; label sanitized of `[;|=@%c]`, trimmed, ≤ 20 chars (base ≤ 14 + " (n)" suffix); path must be non-empty, start with `/`, and contain none of `;|=@` or control chars (entries failing this are skipped on load and on save).
- `loadConfig` read cap: 512 → 2048 bytes (WinOS.lua:413).
- Comments only where a future reader would hit a trap (project CLAUDE.md rule).
- Commit after each task with trailer `Co-Authored-By: Claude Code <noreply@anthropic.com>`. Commit on the current branch; no worktree.

## Review Focus

Failure modes the spec implies that tasks must pin down:

1. **Old cfg without line 7** loads with zero links; the init-time Recycle re-create + save leaves line 7 empty → Task 2 scenario 1.
2. **Corrupt line 7** (no pipes, empty id, duplicate id, path not starting with `/`) → those entries skipped, valid ones still load → Task 2 scenario 3.
3. **Many links exceed the old 512-byte read cap** → 2048 cap round-trips 20 links → Task 2 scenario 4.
4. **Filenames containing cfg delimiters** (`;`, `|`) → label sanitized; target with delimiters is skipped by `serialize` so a corrupt entry never enters the cfg (link works in-session only) → Task 3 scenario 7 (exercises Task 2's `serialize`).
5. **Link target script deleted** → link stays on desktop; tapping shows the existing "Script Error" box, no crash → Task 3 scenario 6.
6. **Two links to the same script** → ids `link1`/`link2`, second label deduped with " (2)" → Task 3 scenario 2.
7. **Link dragged into a folder** → member ref is the icon id; after restart the icon is in the folder, not the desktop → Task 3 scenario 5.
8. **Purge removes a link everywhere** (line 5, line 7, `DESKTOP_ICONS`); **Recover** keeps it → Task 4 scenarios 1–3.
9. **Built-in icons in the Recycle bin still offer Recover only** (purging them would ghost them) → Task 4 scenario 4.
10. **200-local cap** → `luac -p` gate in every task.

---

### Task 1: Host smoke harness (throwaway, not committed)

**Files:**
- Create: `$TMPDIR/winos-smoke/winos-smoke.lua` (scratch dir; recreate fresh per session)
- Reads: `WinOS.lua` (copied + path-rewritten, never modified)

**Interfaces:**
- Consumes: the base recipe in `docs/superpowers/plans/2026-12-21-winos-folders.md` Task 1 (stub set, path rewrite of `/SCRIPTS/TOOLS` → `$TMPDIR/winos-smoke/radio`, event/draw constants, `node.setup/tick/run/first/slide/brk/tap/tapText/readCfg/writeCfg/assertContains/assertNotContains`, baseline). Build exactly that, PLUS the deltas below.
- Produces (used by Tasks 2–4): everything from the old recipe, plus `node.mkFile`, `node.exit`, `node.findLabel`, `node.tapLabel`, `node.holdLabel`, `node.tapRowEnd`, `node.hasDrawn`, `node.launched`, `node.scriptFails`.

No TDD here — the harness IS the test infrastructure. The repo ships nothing.

- [ ] **Step 1: Build harness per the old recipe + deltas**

`mkdir -p "$TMPDIR/winos-smoke"`. Follow Task 1 of `docs/superpowers/plans/2026-12-21-winos-folders.md` for the base (stubs, rewrite, constants, node API, baseline). Deltas:

1. **io shim** — WinOS uses EdgeTX io signatures (`io.write(f, s)`, `io.read(f, n)`); desktop `io.write(f, s)` would dump to stdout instead of the file. After the other stubs, before `dofile`:

```lua
local realIo = io
io = setmetatable({
  open  = function(path, mode) return realIo.open(path, mode) end,
  read  = function(f, n) return f:read(n) end,
  write = function(f, s) return f:write(s) end,
  close = function(f) return f:close() end,
}, { __index = realIo })
```

2. **`dir`/`fstat` path mapping** — at the top of both stubs: `if path == "/" then path = SCRATCH end` (My Radio opens at `/`; SCRATCH is the rewritten `/SCRIPTS/TOOLS` dir).
3. **loadScript recorder** (replaces the old "no child scripts" error stub):

```lua
local launched, scriptFails = {}, {}
loadScript = function(p)
  if scriptFails[p] then error("no such script") end
  launched[#launched + 1] = p
  return function() return { run = function() end } end
end
```

4. **New node helpers** (labels are drawn twice, shadow then main; the LAST record for a label sits at `(cell.x + 28, cell.y + 34)` for desktop icons, folder labels, and folder-window members alike — cell hitbox is 56×50):

```lua
node.mkFile = function(name) -- write an empty file into SCRATCH
node.findLabel = function(name) -- last draw record with txt == name; nil if none
node.tapLabel = function(name) -- tap at (rec.x, rec.y - 9) = icon cell center
node.holdLabel = function(name) -- first() at the same point
node.exit = function() winos.run(205) end -- EVT_EXIT_BREAK closes the focused window
node.tapRowEnd = function(name) -- last draw record whose txt ends with name
                                 -- (file rows record "      <name>"); tap (rec.x + 30, rec.y + 9)
node.hasDrawn = function(txt) -- true if any draw record this frame has txt == txt
```

5. **Baseline addition** — after `setup(); run(5)` prints BASELINE OK: `setup()`'s default cfg has no Recycle folder, so `init()` re-creates it and calls `saveConfig()`; assert `readCfg()` contains `Recycle|`. This proves the io shim round-trips a real write.

- [ ] **Step 2: Run baseline**

Run: `lua "$TMPDIR/winos-smoke/winos-smoke.lua"`
Expected: prints `BASELINE OK`, exit 0. If `dofile` errors, fix stubs until the unmodified WinOS loads and renders.

- [ ] **Step 3: No commit** (scratch file only).

---

### Task 2: Link persistence (links table, config line 7)

**Files:**
- Modify: `WinOS.lua` — decl (~:84), `saveConfig` (~:343–365), `loadConfig` (~:412–482), new `links` section (~:2528, after the `resolveMember` block, before `parentFolderOf`)

**Interfaces:**
- Consumes: harness from Task 1; `memberById` (~:2507), `DESKTOP_ICONS`, `saveConfig`, `launchToolScript` (~:705).
- Produces (Tasks 3–4 rely on these names/fields):
  - `links` — table declared `local links = {}` after `local RECYCLE_NAME = "Recycle"` (~:84).
  - `links.make(id, label, x, y, target)` → icon table `{ id, label, x, y, isLink = true, target, action = function() launchToolScript(target, label) end }`.
  - `links.serialize()` → string: `;`-joined `ic.id .. "|" .. (ic.label or "") .. "|" .. ic.target` for each `DESKTOP_ICONS` entry with `ic.isLink` and a `target` containing none of `;|=@` and no control chars.
  - `links.restore(line)` → appends link icons parsed from a config line 7 (guards below).

- [ ] **Step 1: Declare the table**

`local links = {}` immediately after `local RECYCLE_NAME = "Recycle"` (~:84), with the trap comment:

```lua
-- link helpers live in one table: the main chunk sits at 194/200 locals
-- (luac -p enforces the cap), so they are fields, not top-level locals
```

- [ ] **Step 2: `links` section**

Insert after the `resolveMember` block (~:2527), before `parentFolderOf` (~:2530). Field assignments only — no new top-level locals.

`links.make`: exact body per the Produces block above.

`links.serialize`: loop `DESKTOP_ICONS or {}`; include entry only if `ic.isLink and ic.target and not string.find(ic.target, "[;|=@\r\n]")`; build `ic.id .. "|" .. (ic.label or "") .. "|" .. ic.target`; `table.concat(list, ";")`.

`links.restore(line)`:
- Guard `if not line or line == "" then return end`.
- Iterate `string.gmatch(line, "([^;]+)")`; match each entry against `"^([%w_]+)|([^|]*)|(.*)$"`.
- Skip the entry unless: id is not already in `DESKTOP_ICONS` (use `memberById`), target is non-empty, starts with `/`, and contains none of `|=@` or control chars.
- Sanitize label: `string.gsub(label or "", "[;|=@%c]", "")`, trim whitespace, cap 20 chars.
- Append `links.make(id, label, 2, 2, target)` — placeholder position; the existing line-5 loop (Step 4) overwrites it with the stored position.

- [ ] **Step 3: `saveConfig` writes line 7**

Change the format string from `"%s\n%s\n%s\n%d,%d,%d\n%s\n%s\n"` to `"%s\n%s\n%s\n%d,%d,%d\n%s\n%s\n%s\n"` and pass `links.serialize()` as the 7th argument (after `table.concat(fold, ";")`).

- [ ] **Step 4: `loadConfig` reads line 7**

1. `readAll(CFG_PATH, 512)` → `readAll(CFG_PATH, 2048)` (~:413).
2. Insert `if lines[7] then links.restore(lines[7]) end` after the line-4 clock block and BEFORE the line-5 position block (~:433), so saved positions apply to restored links. The line-6 folder block and the member/`onDesktop` fixup stay after it, unchanged.

- [ ] **Step 5: Harness scenarios**

Append to the harness (each scenario starts from a fresh `setup()` or explicit `writeCfg`; cfg lines: 1 wallpaper mode, 2 wallpaper value, 3 theme, 4 clock `1,0,0`, 5 icon positions, 6 folders, 7 links):

1. **Old cfg (no line 7):** `writeCfg("theme\nClassic Teal\nWin98 Grey\n1,0,0\n\n")`; `winos.init()`; `run(5)` → no error. `init` re-creates Recycle and saves → assert `readCfg()` contains `Recycle|` and NOT `link`, and the content splits into 7 lines with line 7 empty.
2. **Load + round-trip:** `writeCfg` with the 6 standard lines + line 7 `link1|MyCalc|/SCRIPTS/TOOLS/Calculator.lua` (no Recycle folder → init saves); `winos.init()`; `run(1)` → assert `readCfg()` still contains `link1|MyCalc|/SCRIPTS/TOOLS/Calculator.lua` and `node.hasDrawn("MyCalc")`.
3. **Corrupt entries:** line 7 = `badentry;link2|OKay|/a.lua;|x|y;link2|Dup|/b.lua;link3|Nope|c.lua;link4|Keep|/d.lua` → `init()`; `run(1)` → no error; assert `hasDrawn("OKay")`, `hasDrawn("Keep")`, NOT `hasDrawn("Dup")`, NOT `hasDrawn("Nope")`; after the init-time save, line 7 equals exactly `link2|OKay|/a.lua;link4|Keep|/d.lua`.
4. **Cap:** line 7 with 20 entries `linkN|LblN|/SCRIPTS/TOOLS/SN.lua` (N = 1..20; total cfg > 512 bytes) → `init()`; `run(1)` → assert `readCfg()` contains `link20|Lbl20|/SCRIPTS/TOOLS/S20.lua`.

Run: `lua "$TMPDIR/winos-smoke/winos-smoke.lua"` → all scenarios OK.

- [ ] **Step 6: Syntax check + commit**

Run: `luac -p WinOS.lua` → no output, exit 0 (also proves the 200-local cap).

```bash
git add WinOS.lua
git commit -m "WinOS: link persistence (config line 7)

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 3: Shortcut glyph + "Create link" button

**Files:**
- Modify: `WinOS.lua` — `drawIconGraphic` (~:2781–2853, add branch before the closing `end`), `links` section (~:2528, add `labelFor`/`create`), file-manager draw lua branch (~:899–905), file-manager `onTouch` (~:949–953, after the `actRun` block)

**Interfaces:**
- Consumes: `links.make`, `memberById`, `findFreeSlot` (~:2408), `saveConfig`, `setStatus` (~:136), `launchToolScript`, `getExt` (~:249).
- Produces:
  - `links.labelFor(name)` → string: `name` minus a trailing `.lua` (case-insensitive), sanitized of `[;|=@%c]`, trimmed, capped at 14 chars; if an existing link icon already uses that label, return `base .. " (n)"` for the first n = 2..99 not in use (≤ 20 chars); if all are taken, return the n = 99 candidate anyway.
  - `links.create(item)` — `item` is a file-manager entry `{ name, path }`: id = first `"link" .. n` (n = 1, 2, …) not present in `DESKTOP_ICONS` (use `memberById`); `x, y = findFreeSlot()`; append `links.make(id, links.labelFor(item.name), x, y, item.path)`; `saveConfig()`; `setStatus("Link created")`.
  - Glyph branch in `drawIconGraphic` for any id starting with `link`.
  - `st.rects.actLink` hit rect + touch handler in the My Radio window.

- [ ] **Step 1: Glyph branch**

Add to `drawIconGraphic` before its closing `end` (~:2852). Exact art (same ~28×28 box as other glyphs, `ix = x + 14`, `iy = y + 2`): Win-style shortcut — white sheet, gray text lines, blue corner badge with a white up-right arrow:

```lua
  elseif string.sub(id, 1, 4) == "link" then
    -- Win-style shortcut: sheet + text lines + corner arrow badge
    drawRectFill(ix + 2, iy + 1, 18, 24, C_WHITE)
    drawRectOutline(ix + 2, iy + 1, 18, 24, C_BLACK)
    drawHLine(ix + 5, iy + 6, 12, C_SHADOW)
    drawHLine(ix + 5, iy + 10, 12, C_SHADOW)
    drawHLine(ix + 5, iy + 14, 8, C_SHADOW)
    drawRectFill(ix, iy + 17, 11, 11, C_BLUE)
    drawRectOutline(ix, iy + 17, 11, 11, C_BLACK)
    drawRectFill(ix + 3, iy + 24, 2, 2, C_WHITE)
    drawRectFill(ix + 5, iy + 22, 2, 2, C_WHITE)
    drawRectFill(ix + 7, iy + 20, 2, 2, C_WHITE)
    drawRectFill(ix + 6, iy + 18, 5, 2, C_WHITE)
    drawRectFill(ix + 9, iy + 18, 2, 5, C_WHITE)
```

- [ ] **Step 2: `links.labelFor` + `links.create`**

Add both fields to the `links` section per the Produces block above (exact algorithms).

- [ ] **Step 3: File-manager button (draw)**

Replace the `if ext == "lua" then` body (~:902–905) with:

```lua
        if ext == "lua" then
          local rw = math.max(56, math.min(90, math.floor(cw * 0.18)))
          drawButton(bx, ay, rw, BTN_H, "Run", false, C_GREEN)
          st.rects.actRun = { x = bx, y = ay, w = rw, h = BTN_H }
          local lw = math.max(92, math.min(140, math.floor(cw * 0.32)))
          drawButton(bx + rw + 4, ay, lw, BTN_H, "Create link", false, C_NAVY)
          st.rects.actLink = { x = bx + rw + 4, y = ay, w = lw, h = BTN_H }
```

- [ ] **Step 4: Touch handler**

Insert after the `actRun` block (~:953):

```lua
      if r.actLink and hitRect(tx, ty, r.actLink.x, r.actLink.y, r.actLink.w, r.actLink.h) then
        local item = st.entries[st.selected]
        if item then links.create(item) end
        return
      end
```

- [ ] **Step 5: Harness scenarios**

Scratch files first: `node.mkFile("TestLink.lua")`, `node.mkFile("TestLink2.lua")`, `node.mkFile("Bad;Name.lua")`.

1. **Create:** `setup()`; `run(1)` (draw a frame — label helpers read the draw recorder); `node.tapLabel("My Radio")`; `run(3)` (My Radio window opens at `/`); `node.tapRowEnd("TestLink.lua")`; `run(1)` (row selected → bottom bar); `node.tapText("Create link")`; `run(1)` → assert `readCfg()` contains `link1|TestLink|/TestLink.lua`.
2. **Duplicate:** `node.tapRowEnd("TestLink.lua")`; `run(1)`; `node.tapText("Create link")`; `run(1)` → assert cfg contains `link2|TestLink (2)|/TestLink.lua`.
3. **Launch:** `node.exit()`; `run(1)` (window closes); `node.tapLabel("TestLink")`; `run(3)` → assert `node.launched[1] == "/TestLink.lua"` and no error.
4. **Glyph drew:** after scenario 1's frames, `local rec = node.findLabel("TestLink")`; cell = `(rec.x - 28, rec.y - 34)`; assert ≥ 1 `drawFilledRectangle` record with x,y inside `(cell.x .. cell.x + 58, cell.y .. cell.y + 52)`.
5. **Drag into folder:** `writeCfg` with lines 1–4 standard, line 5 `myradio=10,8;tools=10,66;calendar=10,124;doom=10,182;doom3d=80,8;notepad=150,8;sounds=150,66;calc=150,124;link1=300,50;link2=360,50`, line 6 `Docs|150,190|`, line 7 `link1|TestLink|/TestLink.lua;link2|TestLink (2)|/TestLink.lua`; `winos.init()`; `run(1)`; drag: `node.first(329, 76)`; `node.slide(345, 95)`; `node.tick(60)`; `node.run(1)` (hold fires, moved → iconDrag); `node.slide(178, 215)` (Docs cell center); `node.brk()`; `run(1)` → assert line 6 contains `Docs|150,190|link1`. Then `winos.init()`; `run(1)` → assert NOT `node.hasDrawn("TestLink")` (icon lives in the folder now).
6. **Ghost target:** `writeCfg` line 7 = `link9|Ghost|/gone.lua` (rest of lines standard, no Recycle → init saves); `node.scriptFails["/gone.lua"] = true`; `winos.init()`; `run(1)`; `node.tapLabel("Ghost")`; `run(3)` → no error (loadScript errors → existing "Script Error" message box opens).
7. **Delimiter filename (serialize guard):** `node.exit()`; `node.tapLabel("My Radio")`; `run(3)`; `node.tapRowEnd("Bad;Name.lua")`; `run(1)`; `node.tapText("Create link")`; `run(1)` → assert `node.hasDrawn("BadName")` (label sanitized) and `readCfg()` contains NO `Bad` (target with `;` skipped by `serialize`); `node.exit()`; `winos.init()`; `run(1)` → assert NOT `node.hasDrawn("BadName")` (not persisted).

Run: `lua "$TMPDIR/winos-smoke/winos-smoke.lua"` → all scenarios OK.

- [ ] **Step 6: Syntax check + commit**

Run: `luac -p WinOS.lua` → clean.

```bash
git add WinOS.lua
git commit -m "WinOS: Create link button and shortcut glyph

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 4: Recycle bin — purge and Recover for links

**Files:**
- Modify: `WinOS.lua` — `recycleBin.purge` (~:2623–2637), `openItemContextMenu` recycle branch (~:2732–2747)

**Interfaces:**
- Consumes: `isLink`/`target` fields from Task 2, `recycleBin.purge`, `recycleBin.location`, `saveConfig`, `setStatus`, `DESKTOP_ICONS`.
- Produces: purge fully removes a link icon (from `DESKTOP_ICONS` and thus from cfg lines 5 and 7 on the next save); the Recycle-bin long-press menu offers `Recover` + `Delete` for links. Built-in icons keep `Recover` only. `pruneMissing` needs no change: links have no `SCRIPT_REQ` entry, so they survive pruning.

- [ ] **Step 1: Extend `recycleBin.purge`**

After the existing loop that removes the ref from `rec.members` (~:2628–2630), insert:

```lua
  if item.id and item.isLink then
    for i, ic in ipairs(DESKTOP_ICONS) do
      if ic == item then table.remove(DESKTOP_ICONS, i); break end
    end
  end
```

- [ ] **Step 2: Menu item**

In `openItemContextMenu`'s `loc == "recycle"` branch, after the `items` table with Recover and BEFORE the existing empty-folder Delete block (~:2741), insert:

```lua
    -- a link can be purged for good: it is a removable icon, not a built-in
    if item.isLink then
      items[#items + 1] = { label = "Delete", action = function()
          recycleBin.purge(item)
          saveConfig()
          setStatus("Deleted " .. (item.label or item.name))
        end }
    end
```

- [ ] **Step 3: Harness scenarios**

1. **Move to Recycle:** `writeCfg` with lines 1–4 standard, line 5 `link1=300,50`, line 6 empty, line 7 `link1|TestLink|/TestLink.lua` (no Recycle → init re-creates + saves); `winos.init()`; `run(1)`; `node.holdLabel("TestLink")`; `node.tick(60)`; `node.run(1)` (stationary hold → context menu); `node.tapText("Delete")`; `run(1)` → assert the Recycle folder's line-6 members contain `link1`, line 5 still contains `link1=300,50`, line 7 still contains `link1|TestLink|/TestLink.lua`, and NOT `node.hasDrawn("TestLink")` (off desktop).
2. **Purge:** `writeCfg` with line 5 `link1=300,50`, line 6 `Recycle|400,180|link1|r`, line 7 `link1|TestLink|/TestLink.lua`; `winos.init()`; `run(1)`; `node.tapLabel("Recycle")` (opens bin window); `run(3)`; `node.holdLabel("TestLink")` (a member inside the window); `node.tick(60)`; `node.run(1)`; `node.tapText("Delete")`; `run(1)` → assert line 7 contains NO `link1|` and line 5 contains NO `link1=`.
3. **Recover:** same cfg as scenario 2; `winos.init()`; `run(1)`; `node.tapLabel("Recycle")`; `run(3)`; `node.holdLabel("TestLink")`; `node.tick(60)`; `node.run(1)`; `node.tapText("Recover")`; `run(1)` → assert the Recycle members no longer contain `link1`, line 7 still contains `link1|TestLink|/TestLink.lua`, and `node.hasDrawn("TestLink")` (back on desktop).
4. **Built-ins stay Recover-only:** `setup()`; `run(1)`; `node.holdLabel("Calc")`; `node.tick(60)`; `node.run(1)`; `node.tapText("Delete")`; `run(1)` (Calc → Recycle); `node.tapLabel("Recycle")`; `run(3)`; `node.holdLabel("Calc")`; `node.tick(60)`; `node.run(1)` → assert `node.hasDrawn("Recover")` and NOT `node.hasDrawn("Delete")`.

Run: `lua "$TMPDIR/winos-smoke/winos-smoke.lua"` → all scenarios OK.

- [ ] **Step 4: Syntax check + commit**

Run: `luac -p WinOS.lua` → clean.

```bash
git add WinOS.lua
git commit -m "WinOS: recycle bin purge and Recover for links

Co-Authored-By: Claude Code <noreply@anthropic.com>"
```

---

### Task 5: Manual on-radio verification (user)

**Files:** none (verification only)

- [ ] **Step 1: Hand the user this checklist** (copy `WinOS.lua` to the radio at `/SCRIPTS/TOOLS/` first; an existing `winos.cfg` must keep working):
  1. My Radio → browse to a folder with `.lua` scripts → select one → bottom bar shows **Run** and **Create link**.
  2. Tap **Create link** → "Link created" toast → icon appears on the desktop (white sheet + blue arrow badge).
  3. Tap the link icon → the script runs.
  4. Create a second link to the same script → its label gets a " (2)" suffix.
  5. Restart WinOS → links persist, in place.
  6. Drag a link into a folder → gone from desktop; open the folder → link listed; tap twice → runs.
  7. Long-press the link → **Delete** → moved to Recycle (gone from desktop).
  8. Open Recycle → long-press the link → **Recover** → back on the desktop.
  9. Open Recycle → long-press the link → **Delete** → gone for good; restart → still gone.
  10. Long-press a built-in icon (Calc) → Delete → open Recycle → long-press it → menu shows **Recover** only.
  11. Delete the target script from the SD card → link remains → tap → "Script Error" box, no crash.
  12. With an old `winos.cfg` (no line 7): WinOS starts, zero links, Recycle bin works.