# NFS (Need For Stick) — design

## Intent

Arcade pseudo-3D racing game for EdgeTX color LCD (480x320), single Lua script
`TOOLS/NFS.lua`. Structured and styled after `TOOLS/Doom3D.lua`: same `init()`/`run(event)`
shape, same color-cached draw helpers (`setCol`, `clipRect`, `hudRect`, `drawLine3D`), same
stick input plumbing (`safeGet`, `normStick`, deadzone), same splash → play → overlay flow.

"Need For Stick": pure stick driving, arcade feel, night city.

## Goals

- Segmented pseudo-3D road with curves and hills, classic scanline rendering.
- Depth fog: segments fade toward night-sky color with distance.
- Night city skyline that parallax-scrolls with road curvature.
- Roadside scenery: lamps, billboards, buildings — rect-only sprites.
- Painter's algorithm: everything drawn back-to-front in one z-sorted pass.
- 3 laps vs 3 AI rivals, nitro boost, position/lap/speed HUD, finish overlay + restart.
- Touch/simulator fallbacks (virtual Enter = nitro, virtual Next/Prev = pause or nothing).

## Non-goals

- No sound (EdgeTX Lua audio is limited; skip).
- No track editor, no multiple tracks (one hand-built circuit).
- No physics sim: arcade model only (speed, steering offset, off-road slowdown, wall bump).
- No touch-only UI beyond Doom3D's existing event handling.

## Constraints

- Rect-only primitives (`lcd.drawFilledRectangle`, `drawLine`, `drawText`, `drawCircle` where
  Doom3D already uses it for glow dots). No polygons, no images, no fonts beyond defaults.
- Must run at playable FPS on 480x320 color LCD — precompute shade tables like
  `PILLAR_SHADES`, avoid per-frame allocation in hot loops.
- Stick inputs must not fight flight controls: read via `getValue`, never write outputs.

## Approach

Chosen: **segmented pseudo-3D road** (OutRun/Jake-Gordon style), adapted to Doom3D's
rect-only helpers and palette discipline.

Considered and dropped:
- First-person 3D track race reusing Doom3D's camera projection — driving POV on sticks
  feels floaty; user picked road-style view instead.
- Top-down circuit — simplest but least spectacular; rejected.

### Track model

- `segments[]`: fixed-length circuit, each segment holds `curve` (bend strength), `y`
  (elevation), and optional scenery list. Built from helper functions
  (`addStraight`, `addCurve`, `addHill`, `addSCurves`, `addLowRollingHills`) so the circuit
  is data, not hand-typed numbers.
- Camera rides at player z; per frame, project `DRAW_DISTANCE` (~120) segments ahead:
  `scale = camDepth / z`, screen x/y/w from world offset, curve accumulated as
  `x += dx; dx += segment.curve` so curves bend the road visually.
- Hills: segment elevation feeds `y`; painter's far→near pass means near segments (and
  crests) naturally overdraw farther ones.

### Rendering (single back-to-front pass)

1. Sky bands (precomputed night gradient, Doom3D `SKY_BANDS` style).
2. City skyline: two parallax layers of rect buildings; scroll offset accumulates from
   `segment.curve * speed` so the city slides with curves. Windows = tiny lit rects.
3. Road: iterate segments far → near; per segment draw grass strip, rumble strips, road
   strip as horizontal rects (scanline style), colored from precomputed shade tables.
4. Fog: each segment's colors lerp toward horizon color by `z / DRAW_DISTANCE` — shade
   tables precomputed per distance bucket (16 buckets, like `PILLAR_SHADES`).
5. Scenery & rivals: collected into one draw list with their segment's projected
   `scale`/`x`/`y`, sorted by z descending, drawn after their road segment — lamps,
   billboards (rect panels with text-ish stripe art), buildings (rect blocks with window
   grids), rival cars (rect body + roof + tail lights, scaled by distance).
6. Player car: fixed bottom-center rect sprite, steers/tilts slightly with stick, wheel
   wobble; nitro = speed-line rects + screen flash.

### Gameplay

- Controls: left stick X (ch1) steer, right stick Y (ch2) throttle/brake, SF nitro,
  SA switch car color (cosmetic), SD = practice/no-rivals toggle (debug-ish, mirrors
  Doom3D god mode pattern).
- Arcade physics: speed ramps toward throttle target; steering shifts player x offset and
  accumulates curve drift; off-road (|playerX| > 1) slows hard + rumble; scenery hit =
  speed loss + flash; rivals follow track with per-rival speed/line variance and simple
  avoidance (lane nudge when close ahead).
- Race: 3 laps, lap = crossing segment 0; position = rank by total distance; HUD shows
  speed (km/h), lap x/3, position, nitro bar, rival blips on a lap-progress bar.
- Splash screen → countdown (3/2/1/GO) → race → finish overlay (position, total time,
  best lap) → SF restarts.

## Structure

Mirror Doom3D.lua sections: constants/colors → draw helpers → track build → input →
simulation → render → overlays → `run()`. Single file, ~900–1200 lines, no dependencies
beyond EdgeTX Lua API already used by Doom3D.

## Left to builder

- Exact segment counts, curve/hill tuning values, shade bucket granularity.
- Skyline silhouette shapes and billboard art (rect-only).
- Rival AI tuning so 3 laps feels winnable-but-not-trivial.
- Anything unspecified here follows Doom3D.lua conventions.