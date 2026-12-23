# Crowd Runner ("Stick Masters") — design

## Intent

Endless arcade crowd-runner for EdgeTX color LCD (480x320), single Lua script
`TOOLS/CrowdRunner.lua`. Same tech base as `TOOLS/Doom3D.lua`: 3D camera-space
projection + painter's algorithm, rect-only draw helpers (`setCol`, `clipRect`,
`hudRect`, `drawLine3D`), color/shade caching, stick input plumbing (`safeGet`,
`normStick`, deadzone), splash → play → overlay flow.

Viewpoint matches the ad genre: camera behind the crowd, looking down a straight
track; crowd runs away from camera through +/- gates, auto-fights enemy hordes.

## Goals

- Endless procedurally generated track: content chunks spawned ahead of camera,
  old chunks recycled; difficulty (enemy count, gate frequency) ramps with distance.
- Boss at forced distance milestones (every N meters, N ramps); boss chunks are
  excluded from the random chunk pool.
- Crowd of rect-figures (head/body/legs, ~4 rects each) with per-unit lateral
  offset and walk jitter, scaled by projected distance.
- Gate pairs straddling track: green +N (adds units), red −N (removes units).
  Gate resolution is formation-center-based: the center's x picks which gate of
  a pair the whole crowd takes (+N or −N crowd-wide); both never apply.
- Enemy hordes: red rect-crowds that run toward the player; auto-fire kills
  enemies; contact melee trades units.
- Boss rect-man at distance milestones: HP bar, must be worn down by crowd fire.
- Auto-fire at nearest enemy in range; SF = rush burst (speed + fire-rate boost,
  cooldown); SD = god/debug toggle (mirrors Doom3D pattern).
- HUD: unit count, distance, best distance, rush cooldown bar.
- Game over at 0 units: overlay (distance, best), SF restarts.

## Non-goals

- No curves/hills: straight track only. Variety comes from content chunks, not
  geometry. (Bridge-over-water look from the ad; sea = sky-band gradient + horizon.)
- No sound (same reason as NFS: EdgeTX Lua audio limited).
- No touch UI beyond existing Doom3D event handling (Enter = SF equivalent).
- No obstacles (tire stacks etc.), power-ups, weapons variety.
- No persistent high score across power cycles unless EdgeTX script-data API is
  trivially available — builder's call; in-session best is the fallback.

## Constraints

- Rect-only primitives: `lcd.drawFilledRectangle`, `drawLine`, `drawText`,
  `drawCircle`. No images, no polygons, default fonts.
- Playable FPS on 480x320: hard caps — player crowd ≤ 120 units, enemies ≤ 60 on
  screen, bullets ≤ 40; precomputed shade tables (Doom3D `PILLAR_SHADES` style);
  no per-frame table allocation in hot loops; painter's pass sorts a reused draw
  list.
- Sticks read-only via `getValue` (never fight flight controls).
- Single file, no dependencies beyond EdgeTX Lua API Doom3D already uses.

## Approach

Chosen: **Doom3D camera projection** (3D world coords → screen via FOV/Z scale,
painter's far→near pass). The ad's viewpoint is a behind-the-crowd 3D view; this
reuses Doom3D's projection math and helpers directly.

Considered and dropped:
- NFSU scanline pseudo-3D — crowd sprites on a curved road fight the scanline
  model; worse fit for gate traversal.
- Top-down 2D — simplest, least spectacular; rejected (same as NFS).

### World & camera

- Track is the +Z axis; camera fixed behind crowd at `camZ = crowdZ - CAM_DIST`,
  height `CAM_H`, looking down +Z. Project: `sx = (x - camX) * FOV_X / z`, etc.
- Track width fixed (~8 world units); gates span it. Lateral position in
  [-TRACK_HALF, +TRACK_HALF].
- Chunks: each chunk is a content block (gate pair, horde, boss, empty breather)
  of fixed length with a spawn Z. Generator keeps `DRAW_DISTANCE` ahead of
  camera, weighted-random pick (seeded `math.random`), difficulty scalar from
  distance. Chunk objects recycled from a pool.

### Crowd

- Player units: array of `{x, phase}` — x = lateral slot, phase = walk-jitter
  offset. Formation: grid/cluster behind leader; steering shifts a target
  formation center, units lerp toward slots.
- Draw: per unit 3–4 rects (head, body, 2 leg stripes), color from precomputed
  shade table by projected z bucket (fog/darkening), size = base * scale.
- +N gate: spawn N units (capped). −N gate: remove N.

### Enemies & combat

- Horde chunks spawn enemy crowd with its own count/speed; they run toward camera
  (−Z). Enemy units drawn same as player, red palette.
- Auto-fire: player crowd shoots nearest enemy within range at fixed rate;
  bullets = small rects traveling +Z; hit = 1 enemy kill (bosses have HP).
- Clash: when enemy Z reaches crowd Z, melee tick — each tick trades K units
  (player loses 1 per enemy in contact, kills 1 per fire-rate tick); bigger
  surviving crowd wins the encounter.
- Boss: single large rect-man, HP = f(distance), **blocking encounter** — the
  crowd stalls at the boss chunk (auto-run halts, sim enters a stall state) and
  fights until boss HP hits 0. Cannot run past; no escape state. Killed →
  reward gate (+N) spawns and the run resumes.

### Controls

- Left stick X (ch1): steer crowd laterally.
- Right stick Y (ch2): not used for throttle (auto-run); builder may map to
  nothing or pause-hold.
- SF: rush burst — +speed, +fire-rate, ~5 s cooldown bar.
- SD: god mode (invincible, infinite units floor of 1).
- Simulator: Enter = SF.

### Rendering (single painter's pass, far→near)

1. Sky bands + sea horizon (precomputed gradients).
2. Track: long ground rect + edge rails, projected; distance fog via z-bucket
   shade tables.
3. One z-sorted draw list: gates, enemy units, boss, player units, bullets,
   muzzle flashes — each entry projected, sorted by z descending.
4. HUD band (Doom3D `HUD_H` pattern): units, distance, best, cooldown bar.

### Game flow

Splash (title, controls) → countdown → endless run → game over overlay (distance,
best, SF restarts). Same state machine as Doom3D/NFSU.

## Structure

Mirror Doom3D.lua sections: constants/colors → shade tables → draw helpers →
chunk generator → input → simulation → render → overlays → `run()`. Single file,
~1000–1300 lines.

## Left to builder

- Exact projection constants, chunk lengths, difficulty curve values.
- Formation slot layout and steering lerp feel.
- Shade-table granularity for crowd/enemy fog.
- Whether best score persists via EdgeTX script-data API (fallback: session-only).
- Anything unspecified follows Doom3D.lua conventions.