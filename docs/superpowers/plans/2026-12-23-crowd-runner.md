# Stick Masters (Crowd Runner) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Endless crowd-runner game for EdgeTX color LCD (480x320) as a single Lua script `TOOLS/CrowdRunner.lua`, modeled structurally on `TOOLS/Doom3D.lua`.

**Architecture:** Doom3D camera-space projection + painter's algorithm, rect-only draws. Camera fixed behind the crowd looking down +Z on a straight track; content chunks (gates, hordes, bosses) spawn ahead from a pool and recycle. Single z-sorted draw list per frame. State machine: splash → play (with boss-stall sub-state) → game over.

**Tech Stack:** Lua 5.3/5.4 (EdgeTX subset). Host tooling: `lua`/`luac` 5.4.6 at `/Users/volodymyr.ostapiv/radioconda/bin/`.

**Spec:** `docs/superpowers/specs/2026-12-23-crowd-runner-design.md`

## Global Constraints

- Everything ships in one file `TOOLS/CrowdRunner.lua`; no dependencies beyond the EdgeTX Lua API Doom3D already uses. No sound.
- Rect-only primitives: `lcd.drawFilledRectangle`, `lcd.drawLine`, `lcd.drawText`, `lcd.drawCircle`. No images, no polygons, default fonts.
- Sticks read-only via `getValue` wrapped in pcall (`safeGet` pattern, Doom3D.lua:230). Never write outputs.
- Hard caps: player crowd ≤ 120 units, on-screen enemies ≤ 60, bullets ≤ 40. Painter's pass sorts a reused draw list; no per-frame table allocation in hot loops; shade/fog tables precomputed.
- Lua stays EdgeTX-compatible: no `goto`, no 5.4-only syntax. Watch top-level local count — `luac -p` reports "too many local variables" past ~200; group helpers into one table if near the limit.
- Gate resolution: formation center picks exactly one gate of a pair (crowd-wide +N or −N); both never apply.
- Boss: forced milestone every `BOSS_EVERY` meters (ramps), blocking fight — crowd stalls, fights until boss HP 0, reward gate, resume. Boss chunks excluded from the random pool.
- Best distance: session-only (no persistence).
- Comments only where a future reader would hit a trap (project CLAUDE.md rule).
- Verification = throwaway host smoke harness in `$TMPDIR` (EdgeTX globals stubbed) + `luac -p`. Harness is never committed; the repo script is never modified by it.
- Commit after each task with trailer `Co-Authored-By: Claude Code <noreply@anthropic.com>`. Commit on the current branch; no worktree; no push.

## Review Focus

Failure modes the spec implies that tasks must pin down:

1. **Stick input missing/throws** (channel unset, simulator quirks) → `safeGet` pcall returns 0, deadzone applies, game never crashes on input → Task 2.
2. **Crowd straddles both gates of a pair** → exactly one resolves, by formation center → Task 5.
3. **+N beyond the 120 cap / −N below 0** → count clamps at 120; reaching 0 triggers game over, not a negative-count crash → Tasks 4, 7.
4. **Boss stall state must not soft-lock** → boss dies → run resumes; god mode (SD) keeps crowd ≥ 1 through a losing clash → Task 6.
5. **Per-frame draw budget** → harness counts draw calls per frame; worst-case frame (120 crowd + 60 enemies + 40 bullets + gates) must stay ≤ 900 rect calls → Task 7.
6. **Simulator Enter acts as SF** (rush/restart) like Doom3D's EVT_VIRTUAL_ENTER handling → Task 2.

---

### Task 1: Host smoke harness (throwaway, not committed)

**Files:**
- Create: `$TMPDIR/crowd-smoke/crowd-smoke.lua` (scratch; recreate fresh per session)
- Reads: `TOOLS/CrowdRunner.lua` via `dofile` (never modified)

**Interfaces:**
- Produces (used by Tasks 2–7): stub environment + scenario API:
  - `env.setup()` — installs stubs, `dofile`s the script, calls `init()`.
  - `env.run(events)` — drives N frames, returns draw-call recorder.
  - `env.setStick(ch, value)` — sets stubbed `getValue` channel values.
  - `env.press(kind)` — fires a stubbed event (`"enter"`, `"sf"`, `"sd"`).
  - `env.draws` — array of `{kind, x, y, w, h, col, txt}` records for the last frame; `env.drawCount` per frame.
  - `env.ok(cond, name)` / `env.fail(name)` — scenario assertions; prints `SCENARIO <name> OK/FAIL`.
  - `env.reset()` — clears recorder between scenarios.

No TDD here — the harness IS the test infrastructure. The repo ships nothing.

- [ ] **Step 1: Build harness**

`mkdir -p "$TMPDIR/crowd-smoke"`. Stub the globals Doom3D.lua:13–130 and `run()` touch: `LCD_W=480`, `LCD_H=320`, `SOLID=0`, `lcd.RGB(r,g,b)` returns a packed int, `lcd.drawFilledRectangle/drawLine/drawText/drawCircle` record into `env.draws`, `lcd.sync` no-op, `getValue(src)` returns `env.sticks[src] or 0` (throw on channels marked broken), `getTime()` monotonic ms counter, `EVT_VIRTUAL_ENTER/NEXT/PREV` constants, `model`/`playFile`/`abs`/`min`/`max` as Doom3D uses them. Then `dofile` the script and expose the scenario API above.

- [ ] **Step 2: Run baseline against empty script**

Create a minimal `TOOLS/CrowdRunner.lua` stub (`return { init = function() end, run = function() return 0 end }`), run `lua "$TMPDIR/crowd-smoke/crowd-smoke.lua"`.
Expected: `BASELINE OK`, exit 0. (Stub script is replaced in Task 2; harness keeps working.)

---

### Task 2: Skeleton — helpers, input, state machine, splash

**Files:**
- Modify: `TOOLS/CrowdRunner.lua` (replace Task 1 stub)

**Interfaces:**
- Consumes: harness from Task 1.
- Produces: `setCol(col)`, `clipRect(x,y,w,h,col)`, `hudRect(x,y,w,h,col)`, `drawLine3D(x1,y1,x2,y2,col)` (copies of Doom3D.lua:94–152); `clamp(v,lo,hi)`, `safeGet(src)`, `normStick(v)` (Doom3D.lua:224–241); state flags `inSplash`, `dead`, `countdownT`; `readInput(event)`; `run(event)` returning 0; module table `{ init = init, run = run }`.

- [ ] **Step 1: Write failing scenario**

Harness scenarios: (a) script loads and `init()` runs; (b) 200 frames from splash render ≥ 1 draw record each frame (title text present); (c) `setStick("val", 1000)` for 50 frames exits splash without crash; (d) broken `getValue` (throws) on all channels → still renders, no error; (e) `press("enter")` on splash counts as SF.

- [ ] **Step 2: Run, verify fail**

Run: `lua "$TMPDIR/crowd-smoke/crowd-smoke.lua"`
Expected: scenarios (b)–(e) FAIL.

- [ ] **Step 3: Implement skeleton**

Copy the four draw helpers + `clamp`/`safeGet`/`normStick` from Doom3D.lua. State machine mirrors Doom3D.lua:1146–1183: splash (auto-exit after ~150 frames or stick/SF), then countdown 3/2/1/GO, then play. `readInput(event)` copies Doom3D's switch handling: SF → `rushPressed`, SD → `godMode` toggle, `EVT_VIRTUAL_ENTER` → `rushPressed`.

- [ ] **Step 4: Run, verify pass**

Expected: all five scenarios OK.

- [ ] **Step 5: Commit**

```bash
git add TOOLS/CrowdRunner.lua docs/superpowers/specs docs/superpowers/plans
git commit -m "feat: CrowdRunner skeleton — helpers, input, state machine"
```

---

### Task 3: Projection + track rendering

**Files:**
- Modify: `TOOLS/CrowdRunner.lua`

**Interfaces:**
- Produces: constants `W,H,HUD_H=56,VH,HORIZON_Y,FOV_X,FOV_Y,CAM_H,CAM_DIST,TRACK_HALF`; `projScale(cz)` → `FOV_X/cz`; `projX(wx,cz)`, `projY(wy,cz)`; `SKY_BANDS` (5-day-sky gradient, blue, ad-matching); `shadeTable(baseCol, buckets)` → precomputed fog shades; `renderSkyAndTrack()` drawing sky bands, sea, bridge deck strips far→near with fog.

- [ ] **Step 1: Write failing scenario**

(a) one play frame records > 50 draw calls (track strips + sky); (b) strip y-coordinates are monotonically increasing far→near (painter's order); (c) all colors come from precomputed tables (no `lcd.RGB` call after `init()` — harness counts RGB calls).

- [ ] **Step 2: Run, verify fail** — Expected: FAIL.

- [ ] **Step 3: Implement**

Camera fixed: `camX = 0`, `camY = CAM_H`, `camZ = crowdZ - CAM_DIST`. Project world (wx, wy, wz): `cz = wz - camZ`; `sx = projX(wx, cz)`, `sy = projY(wy, cz)`, `s = projScale(cz)`. Track = fixed-length ground strips (Doom3D floor pattern) from horizon to screen bottom, z-bucketed fog shades precomputed at init. Sea = two flat colors either side of deck; rails = thin rects at deck edges.

- [ ] **Step 4: Run, verify pass** — Expected: all OK.

- [ ] **Step 5: Commit** — `git commit -m "feat: CrowdRunner sky, sea, and projected track"`

---

### Task 4: Crowd model + steering

**Files:**
- Modify: `TOOLS/CrowdRunner.lua`

**Interfaces:**
- Produces: `crowd` array of `{x, ph}` (lateral slot, walk-jitter phase); `crowdX` (formation center, lerps toward stick target); `crowdZ` (advance speed); `addUnits(n)` (spawns, clamps to `CROWD_MAX=120`); `removeUnits(n)` (sets `dead` when count hits 0); `CROWD_MAX`, `CROWD_START=10`; formation slot layout helper `slotX(i, n)`; per-unit draw `drawUnit(wx, wz, col, dark, ph)` (3–4 rects: body, head, 2 legs).

- [ ] **Step 1: Write failing scenario**

(a) stick right 100 frames → `crowdX` increases, units' x follow slots; (b) `addUnits(200)` → count == 120; (c) `removeUnits(999)` → `dead` true, game-over path reachable; (d) 120-unit frame still ≤ 900 draw calls (budget check).

- [ ] **Step 2: Run, verify fail** — Expected: FAIL.

- [ ] **Step 3: Implement**

Units lerp toward their slot: `u.x += (target - u.x) * 0.1`. Jitter `ph += 0.25` per frame. Steering: `crowdX` target = `normStick(stickRot) * TRACK_HALF * 0.8`, clamped to track. Forward auto-run: `crowdZ += RUN_SPEED * dt` (rush multiplies).

- [ ] **Step 4: Run, verify pass** — Expected: all OK.

- [ ] **Step 5: Commit** — `git commit -m "feat: CrowdRunner crowd model and stick steering"`

---

### Task 5: Chunk generator + gates

**Files:**
- Modify: `TOOLS/CrowdRunner.lua`

**Interfaces:**
- Produces: `CHUNK_LEN`, chunk pool `chunkPool` (reused tables), `genChunks()` (spawns ahead of `crowdZ + DRAW_DIST`, weighted pick among `"gate"|"horde"|"breather"`, boss excluded), `gates` array `{z, gx, n, good, spanLo, spanHi}`; `resolveGate(g)` — applies `g.n` via `addUnits`/`removeUnits` only if `spanLo <= crowdX <= spanHi`; gate draw `drawGate(g)` (posts + translucent panel + number text).

- [ ] **Step 1: Write failing scenario**

(a) 3000 frames → chunks recycled (pool size bounded, no unbounded growth); (b) seeded run: gate positions deterministic across two `init()`s with same seed; (c) crowd center inside green gate → units += n; inside red → units −= n; (d) straddle test: center between the two halves of a pair → exactly one gate resolves (the one whose span contains center); (e) forced boss milestone: at `dist >= nextBossZ` a `"boss"` chunk spawns even mid-random-sequence.

- [ ] **Step 2: Run, verify fail** — Expected: FAIL.

- [ ] **Step 3: Implement**

Gate pair = two gate objects tiling the track width (green left half, red right half, or reversed); spans tile `[-TRACK_HALF, TRACK_HALF]` so center is always inside exactly one. `nextBossZ` starts at `BOSS_EVERY=300`, then `nextBossZ += BOSS_EVERY * 1.5` (ramps). Difficulty scalar `diff = 1 + dist/1000` feeds horde size and gate |n|.

- [ ] **Step 4: Run, verify pass** — Expected: all OK.

- [ ] **Step 5: Commit** — `git commit -m "feat: CrowdRunner chunk generator and gate resolution"`

---

### Task 6: Enemies, combat, boss

**Files:**
- Modify: `TOOLS/CrowdRunner.lua`

**Interfaces:**
- Produces: `enemies` array `{x, z, ph}` (cap `ENEMY_MAX=60`); `bullets` array `{x, z}` (cap `BULLET_MAX=40`); `FIRE_RANGE`, `FIRE_RATE`; `autoFire()` (nearest enemy in range, fixed rate); `meleeTick()` (per tick: player loses 1 per contacting enemy, kills 1 per fire tick); boss object `{hp, z, active, stall}`; `BOSS_EVERY`; rush: `rushT`, `rushCd` (SF → +speed/+fire-rate, ~5 s cooldown); god mode (SD) keeps count ≥ 1.

- [ ] **Step 1: Write failing scenario**

(a) enemy in range → bullets spawn, enemy dies on hit; (b) enemy reaches crowd → melee trades units both ways; (c) bigger crowd wins clash (enemies cleared); (d) boss chunk: crowd stalls (`crowdZ` frozen), boss hp decreases with fire, hp 0 → reward gate spawns + stall cleared + run resumes; (e) god mode + `removeUnits(999)` → count stays 1; (f) rush: SF press → speed multiplier active, cooldown blocks second press.

- [ ] **Step 2: Run, verify fail** — Expected: FAIL.

- [ ] **Step 3: Implement**

Enemies run toward camera (−Z) at `ENEMY_SPEED * diff`. Auto-fire targets nearest enemy with `z > crowdZ`. Boss: large rect-man, `hp = 20 * diff`, advances slowly during stall, contact damage 3 units/tick. Bullet hit: `enemies[i] = nil` (swap-remove) or `boss.hp -= 1`. Reward gate: `+N` green gate at boss z + small offset.

- [ ] **Step 4: Run, verify pass** — Expected: all OK.

- [ ] **Step 5: Commit** — `git commit -m "feat: CrowdRunner enemies, auto-fire, melee, boss fight"`

---

### Task 7: HUD, game over, perf budget

**Files:**
- Modify: `TOOLS/CrowdRunner.lua`

**Interfaces:**
- Produces: `renderHUD()` (units, dist, best, rush cooldown bar — Doom3D HUD band pattern); `renderGameOver()` (distance, best, "SF restarts"); `best` session-only; restart path resets all state via `resetGame()`.

- [ ] **Step 1: Write failing scenario**

(a) HUD frame records units/dist/best text; (b) `dead` → game-over overlay drawn, `press("sf")` → fresh run (dist 0, count CROWD_START); (c) worst-case frame (120 crowd + 60 enemies + 40 bullets + 4 gates active) → `env.drawCount ≤ 900`; (d) `luac -p TOOLS/CrowdRunner.lua` passes (syntax + local cap).

- [ ] **Step 2: Run, verify fail** — Expected: FAIL.

- [ ] **Step 3: Implement**

HUD: `hudRect` band, `drawText` rows, cooldown bar = filled rect fraction. Game over: Doom3D.lua:1134 pattern. `resetGame()` re-initializes crowd, chunks, gates, enemies, bullets, boss, dist, timers; `best = math.max(best, dist)`.

- [ ] **Step 4: Run, verify pass**

Expected: all OK + `luac -p` clean.

- [ ] **Step 5: Commit** — `git commit -m "feat: CrowdRunner HUD, game over, restart"`

---

## Final verification

- [ ] Full harness suite green: `lua "$TMPDIR/crowd-smoke/crowd-smoke.lua"`
- [ ] `luac -p TOOLS/CrowdRunner.lua` clean
- [ ] Manual check in EdgeTX simulator (user runs): splash → countdown → run → gates → horde → boss → game over → restart