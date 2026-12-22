-- TNS|NFS-Qwen|TNE
-- NFS (Need For Stick) - OutRun-style pseudo-3D night-city arcade racer for EdgeTX
-- Segmented road + Painter's Algorithm (far -> near), rect-only primitives, no images
--
-- Controls (same base mapping as Doom3D.lua, proportional sticks):
--   Left stick X  (ch1) : Steer left / right
--   Right stick Y (ch2) : Throttle (push up) / brake (pull down)
--   SF switch           : Nitro boost (also virtual Enter in simulator)
--   SA / +/-            : Toggle chase / FPV (cockpit) camera
--   SD switch           : Practice mode (no rivals, infinite nitro)
--
-- Flow: splash -> 3/2/1/GO countdown -> 3 laps vs 3 rivals -> finish overlay -> SF restart
--
-- Mutable state lives in the R / I tables rather than as loose file-scope locals:
-- LuaJIT caps a function at 60 upvalues and a racer touches a lot of them.

local W = rawget(_G, "LCD_W") or 480
local H = rawget(_G, "LCD_H") or 320
local HUD_H = 56
local VIEW_H = H - HUD_H
if VIEW_H % 2 == 1 then
  VIEW_H = VIEW_H - 1
  HUD_H = H - VIEW_H
end
local HUD_Y = VIEW_H
local HALF_W = math.floor(W * 0.5)
-- Vanishing point sits a little above the middle of the viewport
local CX = HALF_W
local CY = math.floor(VIEW_H * 0.44)

-- ── Road model constants ──────────────────────────────────────────────────────
local SEG_LEN       = 200
local RUMBLE_LEN    = 4      -- segments per light/dark colour alternation
local ROAD_WIDTH    = 2000   -- world units, road HALF width
local CAM_HEIGHT    = 1000
local CAM_DEPTH     = 1 / math.tan(50 * math.pi / 180)   -- fov 100 deg
local DRAW_DISTANCE = 64
-- Scenery farther than this sits in near-total fog; sprites there cost LCD
-- calls nobody can see.
local SCENERY_CUT = 44
local TRACK_LAPS    = 3
local RIVAL_COUNT   = 3

local MAX_SPEED     = SEG_LEN * 60          -- world units / second
local NITRO_SPEED   = MAX_SPEED * 1.28
local ACCEL         = MAX_SPEED / 4.6
local BRAKING       = -MAX_SPEED / 1.6
local DECEL         = -MAX_SPEED / 5.5
local OFFROAD_DECEL = -MAX_SPEED / 2.2
local OFFROAD_LIMIT = MAX_SPEED / 1.9
local CENTRIFUGAL   = 0.07
local STEER_RATE    = 2.1
-- The x/dx accumulator is in road-width units and grows quadratically inside a
-- bend, so raw curve values (2..6) throw the road thousands of pixels off screen.
-- This scales them into the range where the bend stays inside the viewport.
local CURVE_K       = 0.0010
local NITRO_MAX     = 100
local NITRO_DRAIN   = 34
local NITRO_FILL    = 11
local DT            = 1 / 60
-- Real elapsed seconds per frame, refreshed from getTime() at the top of
-- updateSimulation. The radio's tick rate varies (~13-60Hz); integrating
-- physics with a fixed 1/60 DT puts the whole sim in slow motion on slower
-- radios. DT is only the fallback/clamp value.
local simDt         = DT

-- ── Colors ────────────────────────────────────────────────────────────────────
local C_BLACK   = lcd.RGB(0, 0, 0)
local C_WHITE   = lcd.RGB(255, 255, 255)
local C_GRAY    = lcd.RGB(130, 130, 140)
local C_DKGRAY  = lcd.RGB(55, 55, 65)
local C_RED     = lcd.RGB(220, 40, 40)
local C_ORANGE  = lcd.RGB(255, 130, 20)
local C_YELL    = lcd.RGB(255, 220, 60)
local C_GREEN   = lcd.RGB(40, 210, 90)
local C_CYAN    = lcd.RGB(50, 220, 255)
local C_BLUE    = lcd.RGB(30, 110, 220)

local C_HUD_BG   = lcd.RGB(14, 14, 20)
local C_HUD_LINE = lcd.RGB(70, 70, 82)
local C_BAR_BG   = lcd.RGB(28, 30, 40)

local C_SKY_FOG  = lcd.RGB(22, 16, 44)   -- everything fades toward this
local C_SKY_FAR  = lcd.RGB(13, 13, 26)
local C_SKY_FARW = lcd.RGB(120, 96, 60)
local C_LAMP_POLE = lcd.RGB(38, 40, 52)
local C_LAMP_GLOW = lcd.RGB(255, 214, 130)
local C_LAMP_SPILL = lcd.RGB(96, 78, 44)
local C_BLDG      = lcd.RGB(20, 20, 32)
local C_BLDG_SIDE = lcd.RGB(32, 32, 48)
local C_BLDG_WIN  = lcd.RGB(255, 196, 92)
local C_BLDG_WIN2 = lcd.RGB(90, 210, 255)
local C_BILL_FRAME = lcd.RGB(58, 58, 72)
local C_BILL_A = lcd.RGB(150, 22, 44)
local C_BILL_B = lcd.RGB(14, 60, 110)
local C_BILL_C = lcd.RGB(96, 70, 8)
local C_GROUND = lcd.RGB(10, 10, 20)

local C_CAR_GLASS = lcd.RGB(120, 190, 235)
local C_CAR_TYRE  = lcd.RGB(16, 16, 20)
local C_CAR_TAIL  = lcd.RGB(255, 40, 30)
local C_EXHAUST   = lcd.RGB(90, 190, 255)
local C_DUST      = lcd.RGB(120, 104, 78)
local C_DUST2     = lcd.RGB(150, 132, 100)

-- Night sky gradient bands (Doom3D SKY_BANDS style)
local SKY_BANDS = {
  lcd.RGB(6, 6, 18),
  lcd.RGB(10, 10, 28),
  lcd.RGB(16, 14, 40),
  lcd.RGB(24, 18, 54),
  lcd.RGB(34, 22, 62),
  lcd.RGB(46, 26, 66),
}

local C_MOON     = lcd.RGB(214, 220, 236)
local C_MOON_HI  = lcd.RGB(246, 248, 255)
local C_MOON_GLO = lcd.RGB(58, 62, 92)

-- Player car liveries: { body, bodyDark }
local CAR_COLORS = {
  { lcd.RGB(222, 42, 62),  lcd.RGB(122, 14, 32) },
  { lcd.RGB(64, 152, 255), lcd.RGB(20, 70, 152) },
  { lcd.RGB(250, 200, 44), lcd.RGB(150, 106, 12) },
  { lcd.RGB(84, 232, 142), lcd.RGB(20, 122, 72) },
  { lcd.RGB(232, 62, 202), lcd.RGB(126, 20, 110) },
}

-- Rival liveries
local RIVAL_COLORS = {
  { lcd.RGB(48, 200, 220), lcd.RGB(16, 96, 112) },
  { lcd.RGB(240, 150, 40), lcd.RGB(132, 74, 12) },
  { lcd.RGB(160, 120, 240), lcd.RGB(74, 48, 130) },
}

-- ── Depth fog shade buckets ───────────────────────────────────────────────────
-- 16 buckets exactly like Doom3D PILLAR_SHADES: index 1 = nearest, 16 = farthest.
-- Each bucket pre-mixes both light/dark ground, road and rumble variants toward
-- the sky colour, so the per-frame render does zero colour math (lookup only).
local FOG_SHADES = {}
local function mix(a, b, f)
  return lcd.RGB(math.floor(a[1] + (b[1] - a[1]) * f),
                 math.floor(a[2] + (b[2] - a[2]) * f),
                 math.floor(a[3] + (b[3] - a[3]) * f))
end
do
  -- lcd.RGB hands back the colour itself, so mixing works on plain triples
  local gA = { 14, 34, 24 }
  local gB = { 20, 44, 30 }
  local rA = { 30, 30, 40 }
  local rB = { 38, 38, 50 }
  local uA = { 190, 44, 66 }    -- red rumble
  local uB = { 212, 212, 224 }  -- white rumble
  local ln = { 196, 196, 210 }
  local sky = { 22, 16, 44 }
  for i = 1, 16 do
    local f = 1 - math.exp(-3.1 * ((i - 1) / 15))
    FOG_SHADES[i] = {
      gA = mix(gA, sky, f), gB = mix(gB, sky, f),
      rA = mix(rA, sky, f), rB = mix(rB, sky, f),
      uA = mix(uA, sky, f), uB = mix(uB, sky, f),
      ln = mix(ln, sky, f),
    }
  end
end

-- ── Color-cached Drawing Helpers ──────────────────────────────────────────────
local lastCol = -1
local function setCol(col)
  if col ~= lastCol then
    lcd.setColor(CUSTOM_COLOR, col)
    lastCol = col
  end
end

local function clipRect(x, y, w, h, col)
  if w <= 0 or h <= 0 then return end
  x = math.floor(x)
  y = math.floor(y)
  w = math.floor(w)
  h = math.floor(h)
  if x < 0 then w = w + x; x = 0 end
  if y < 0 then h = h + y; y = 0 end
  if x + w > W then w = W - x end
  if y + h > VIEW_H then h = VIEW_H - y end
  if w <= 0 or h <= 0 then return end
  setCol(col)
  lcd.drawFilledRectangle(x, y, w, h, CUSTOM_COLOR)
end

local function hudRect(x, y, w, h, col)
  if w <= 0 or h <= 0 then return end
  setCol(col)
  lcd.drawFilledRectangle(math.floor(x), math.floor(y), math.floor(w), math.floor(h), CUSTOM_COLOR)
end

local SOLID_STYLE = rawget(_G, "SOLID") or 0
local function drawLine3D(x1, y1, x2, y2, col)
  local dx = x2 - x1
  local dy = y2 - y1
  local t0, t1 = 0.0, 1.0
  local function clipEdge(p, q)
    if p == 0 then
      return q >= 0
    end
    local r = q / p
    if p < 0 then
      if r > t1 then return false end
      if r > t0 then t0 = r end
    else
      if r < t0 then return false end
      if r < t1 then t1 = r end
    end
    return true
  end
  if not clipEdge(-dx, x1) then return end
  if not clipEdge( dx, (W - 1) - x1) then return end
  if not clipEdge(-dy, y1) then return end
  if not clipEdge( dy, (VIEW_H - 1) - y1) then return end
  setCol(col)
  lcd.drawLine(math.floor(x1 + t0 * dx), math.floor(y1 + t0 * dy),
               math.floor(x1 + t1 * dx), math.floor(y1 + t1 * dy),
               SOLID_STYLE, CUSTOM_COLOR)
end

local function drawCircleClip(cx, cy, r, col)
  if r < 1 then return end
  if cx + r < 0 or cx - r >= W or cy + r < 0 or cy - r >= VIEW_H then return end
  if cy + r >= VIEW_H then
    clipRect(cx - r, cy - r, r * 2, r * 2, col)
    return
  end
  setCol(col)
  lcd.drawFilledCircle(math.floor(cx), math.floor(cy), math.floor(r), CUSTOM_COLOR)
end

-- Trapezoid as stacked horizontal rects (rect-only primitives, stepped scanline).
-- Tall spans (near the camera) get more bands; distant ones collapse to one rect.
local function trapRect(x1, y1, w1, x2, y2, w2, col)
  local dy = y1 - y2
  if dy <= 0 then return end
  if dy <= 8 then
    clipRect(x1 - w1, y2, w1 * 2, dy + 1, col)
    return
  end
  local bands = math.ceil(dy / 12)
  if bands > 6 then bands = 6 end
  local step = dy / bands
  for b = 0, bands - 1 do
    local ta = (b * step) / dy
    local tb = ((b + 1) * step) / dy
    local xa = x1 + (x2 - x1) * ta
    local xb = x1 + (x2 - x1) * tb
    local wa = w1 + (w2 - w1) * ta
    local wb = w1 + (w2 - w1) * tb
    local la, lb = xa - wa, xb - wb
    local ra, rb = xa + wa, xb + wb
    local lx = (la < lb) and la or lb
    local rx = (ra > rb) and ra or rb
    clipRect(lx, y1 - tb * dy, rx - lx, (tb - ta) * dy + 1, col)
  end
end

-- ── Helpers ───────────────────────────────────────────────────────────────────
local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function safeGet(src)
  local ok, v = pcall(getValue, src)
  return (ok and type(v) == "number") and v or 0
end

local DEAD = 45
local function normStick(v)
  if math.abs(v) <= DEAD then return 0 end
  local sign = (v > 0) and 1 or -1
  local mag = (math.abs(v) - DEAD) / (1024 - DEAD)
  if mag > 1 then mag = 1 end
  return sign * mag
end

local function easeIn(a, b, p)    return a + (b - a) * p * p end
local function easeInOut(a, b, p) return a + (b - a) * (-math.cos(p * math.pi) / 2 + 0.5) end

local function formatTime(ms)
  if not ms or ms <= 0 then return "--:--.--" end
  local total = ms / 1000
  local m = math.floor(total / 60)
  return string.format("%d:%05.2f", m, total - m * 60)
end

-- ── Track ─────────────────────────────────────────────────────────────────────
local SEGMENTS = {}
local TRACK_N = 0
local TRACK_LEN = 0

local LEN = { SHORT = 25, MEDIUM = 50, LONG = 100 }
local CRV = { EASY = 2, MEDIUM = 4, HARD = 6 }
local HIL = { NONE = 0, LOW = 10, MEDIUM = 20, HIGH = 32 }

local function lastY()
  return (#SEGMENTS == 0) and 0 or SEGMENTS[#SEGMENTS].y
end

local function addSegment(curve, y)
  local n = #SEGMENTS + 1
  SEGMENTS[n] = { curve = curve, y = y or lastY(), scenery = {}, finish = false }
end

local function addRoad(enter, hold, leave, curve, y)
  local startY = lastY()
  local endY = startY + (y or 0) * SEG_LEN
  local total = enter + hold + leave
  if total <= 0 then return end
  for n = 1, enter do
    addSegment(easeIn(0, curve, n / enter), easeInOut(startY, endY, n / total))
  end
  for n = 1, hold do
    addSegment(curve, easeInOut(startY, endY, (enter + n) / total))
  end
  for n = 1, leave do
    addSegment(easeInOut(curve, 0, n / leave), easeInOut(startY, endY, (enter + hold + n) / total))
  end
end

local function addStraight(num)
  num = num or LEN.MEDIUM
  addRoad(num, num, num, 0, 0)
end

local function addCurve(num, curve, height)
  addRoad(num, num, num, curve or 0, height or 0)
end

-- Every helper below sums its hill terms to zero so the circuit closes smoothly
-- at the seam instead of stepping off a cliff when the lap wraps.
local function addSCurves()
  addRoad(LEN.MEDIUM, LEN.MEDIUM, LEN.MEDIUM, -CRV.EASY,   HIL.NONE)
  addRoad(LEN.MEDIUM, LEN.MEDIUM, LEN.MEDIUM,  CRV.MEDIUM,  HIL.MEDIUM)
  addRoad(LEN.MEDIUM, LEN.MEDIUM, LEN.MEDIUM,  CRV.EASY,   -HIL.MEDIUM)
  addRoad(LEN.MEDIUM, LEN.MEDIUM, LEN.MEDIUM, -CRV.EASY,   HIL.NONE)
end

local function addHills()
  addRoad(LEN.SHORT, LEN.SHORT, LEN.SHORT, 0,        HIL.HIGH)
  addRoad(LEN.SHORT, LEN.SHORT, LEN.SHORT, 0,       -HIL.HIGH)
  addRoad(LEN.SHORT, LEN.SHORT, LEN.SHORT, CRV.EASY,  HIL.LOW)
  addRoad(LEN.SHORT, LEN.SHORT, LEN.SHORT, 0,       -HIL.LOW)
end

local function addLowRollingHills()
  addRoad(LEN.SHORT, LEN.SHORT, LEN.SHORT, 0,         HIL.LOW)
  addRoad(LEN.SHORT, LEN.SHORT, LEN.SHORT, 0,        -HIL.LOW)
  addRoad(LEN.SHORT, LEN.SHORT, LEN.SHORT, CRV.EASY,  HIL.LOW / 2)
  addRoad(LEN.SHORT, LEN.SHORT, LEN.SHORT, 0,        -HIL.LOW / 2)
end

local function addBlobCurves()
  addRoad(LEN.MEDIUM, LEN.MEDIUM, LEN.MEDIUM, -CRV.HARD,   HIL.LOW)
  addRoad(LEN.MEDIUM, LEN.MEDIUM, LEN.MEDIUM,  CRV.HARD,  -HIL.LOW)
  addRoad(LEN.MEDIUM, LEN.MEDIUM, LEN.MEDIUM, -CRV.MEDIUM,  0)
end

-- Roadside scenery: lamps hug the tarmac, billboards and towers sit further out.
-- `off` is in road-half-width units, so 1.0 is the edge of the paint. Lamps and
-- billboards stay inside the barrier at 1.85 so they can actually be hit; the
-- towers are backdrop only.
local function addScenery()
  for i = 1, TRACK_N do
    local seg = SEGMENTS[i]
    if i % 14 == 0 then
      local side = ((math.floor(i / 14) % 2) == 0) and -1 or 1
      seg.scenery[#seg.scenery + 1] = { t = 1, off = side * 1.24, v = 0 }
    elseif i % 37 == 0 then
      local side = ((math.floor(i / 37) % 2) == 0) and -1 or 1
      seg.scenery[#seg.scenery + 1] = { t = 2, off = side * 1.72, v = (i % 3) + 1 }
    elseif i % 23 == 0 then
      local side = ((math.floor(i / 23) % 2) == 0) and -1 or 1
      seg.scenery[#seg.scenery + 1] = { t = 3, off = side * (2.4 + (i % 5) * 0.3), v = 2 + (i % 6) }
    end
  end
end

local function buildTrack()
  SEGMENTS = {}
  addStraight(LEN.SHORT)
  addLowRollingHills()
  addSCurves()
  addCurve(LEN.MEDIUM, CRV.MEDIUM, HIL.LOW)
  addBlobCurves()
  addStraight(LEN.MEDIUM)
  addHills()
  addCurve(LEN.LONG, -CRV.MEDIUM, -HIL.LOW)

  TRACK_N = #SEGMENTS
  TRACK_LEN = TRACK_N * SEG_LEN

  -- Far-edge elevation of each segment (the second projected point of its strip)
  for i = 1, TRACK_N do
    SEGMENTS[i].yn = SEGMENTS[(i % TRACK_N) + 1].y
  end
  for i = 1, 3 do
    SEGMENTS[i].finish = true   -- start/finish line
  end

  addScenery()
end

-- ── Precomputed skyline (two parallax layers) ─────────────────────────────────
-- Window offsets are baked in at build time so the render loop just walks a list.
local function buildSkyline(pattern, winCols, winRows)
  local out = {}
  for i = 1, #pattern do
    local h = pattern[i]
    local wins = {}
    if h > 22 then
      local rows = math.max(1, math.floor((h - 8) / 9))
      if rows > winRows then rows = winRows end
      for r = 0, rows - 1 do
        for c = 0, winCols - 1 do
          if ((i * 7 + r * 3 + c * 5) % 4) < 2 then
            wins[#wins + 1] = {
              x = 3 + c * 7, y = 5 + r * 9, w = 3, h = 4,
              cool = (((i + r + c) % 5) == 0),
            }
          end
        end
      end
    end
    out[i] = { h = h, wins = wins }
  end
  return out
end

local SKYLINE_FAR_PAT  = { 16, 28, 12, 34, 20, 10, 26, 40, 18, 14, 30, 22, 12, 32, 24, 10 }
local SKYLINE_NEAR_PAT = { 26, 44, 20, 58, 32, 16, 48, 66, 28, 22, 52, 38, 18, 60, 34, 46, 24, 54 }
-- Far layer is a windowless dim silhouette: every window rect is an LCD call,
-- and the far layer is too dark for them to read anyway.
local SKYLINE_FAR  = buildSkyline(SKYLINE_FAR_PAT, 0, 0)
local SKYLINE_NEAR = buildSkyline(SKYLINE_NEAR_PAT, 2, 3)
local SKY_FAR_W  = 28
local SKY_NEAR_W = 44

-- ── Game state ────────────────────────────────────────────────────────────────
local STATE_SPLASH, STATE_COUNT, STATE_RACE, STATE_FINISH = 0, 1, 2, 3

local R = {
  state = STATE_SPLASH,
  camPos = 0,        -- absolute world z (monotonic; lap = floor(camPos / TRACK_LEN))
  playerX = 0,       -- road-half-width units, 1 = right edge of the paint
  speed = 0,
  steer = 0,
  tilt = 0,
  wheel = 0,
  carCol = 1,
  camFpv = false,
  nos = NITRO_MAX,
  boost = false,
  flash = 0,
  stun = 0,
  rumble = 0,
  lap = 0,
  tRace = 0,
  tLap = 0,
  best = 0,
  cur = 0,
  fin = 0,
  count = 0,
  tCount = 0,
  tSplash = 0,
  tPrev = 0,
  skyFar = 0,
  skyNear = 0,
  tick = 0,
  prac = false,
}

local I = {
  steer = 0,
  throttle = 0,
  sfPrev = false,
  swPrev = false,
  nitro = false,
  cycle = false,
}

local inSplash = true
local splashT = 0

-- Rivals: { z, off, targetOff, spd, vmax, colorIdx, phase, aiTimer }
local rivals = {}
local rivalRel = {}   -- relative segment index this frame (0..DRAW_DISTANCE-1) or -1

-- Off-road dust: fixed slot pool, never reallocated
local DUST_MAX = 16
local dust = {}
for i = 1, DUST_MAX do
  dust[i] = { alive = false, x = 0, y = 0, vx = 0, vy = 0, life = 0, c = C_DUST }
end

-- Nitro speed lines: fixed pool
local SPEEDLINES = 10
local speedLines = {}
for i = 1, SPEEDLINES do
  speedLines[i] = { x = 0, y = 0, len = 0, side = 0 }
end

-- Projection scratch (preallocated, reused every frame)
local pX1, pY1, pW1, pX2, pY2, pW2, pVis = {}, {}, {}, {}, {}, {}, {}
for i = 1, DRAW_DISTANCE do
  pX1[i] = 0; pY1[i] = 0; pW1[i] = 0
  pX2[i] = 0; pY2[i] = 0; pW2[i] = 0
  pVis[i] = false
end

-- FPS
local fpsCount = 0
local fpsLast = getTime()
local fpsVal = 0

-- ── Race setup ────────────────────────────────────────────────────────────────
local function resetRivals()
  rivals = {}
  for i = 1, RIVAL_COUNT do
    rivals[i] = {
      z = 240 + i * 70,
      off = (i - 2) * 0.52,
      targetOff = (i - 2) * 0.52,
      spd = 0,
      vmax = MAX_SPEED * (0.78 + i * 0.02),
      colorIdx = i,
      phase = i * 1.7,
      aiTimer = 20 + i * 11,
    }
    rivalRel[i] = -1
  end
end

local function resetDust()
  for i = 1, DUST_MAX do dust[i].alive = false end
end

local function resetRace()
  R.camPos = 0
  R.playerX = 0
  R.speed = 0
  R.steer = 0
  R.tilt = 0
  R.wheel = 0
  R.nos = NITRO_MAX
  R.boost = false
  R.flash = 0
  R.stun = 0
  R.rumble = 0
  R.lap = 0
  R.best = 0
  R.cur = 0
  R.fin = 0
  R.skyFar = 0
  R.skyNear = 0
  R.tLap = getTime()
  R.tRace = R.tLap
  resetRivals()
  resetDust()
  R.state = STATE_COUNT
  R.count = 0
  R.tCount = getTime()
  R.tPrev = R.tCount
end

local function init()
  buildTrack()
  resetRace()
  R.state = STATE_SPLASH
  inSplash = true
  splashT = 0
  R.tSplash = getTime()
end

-- ── Input ─────────────────────────────────────────────────────────────────────
local function readInput(event)
  I.steer = normStick(safeGet("ch1"))
  I.throttle = normStick(safeGet("ch2"))
  R.prac = (safeGet("sd") > 512)

  local sfNow = safeGet("sf") > 512
  I.nitro = (sfNow and not I.sfPrev)
  I.sfPrev = sfNow

  local swNow = safeGet("sa") > 512
  I.cycle = (swNow ~= I.swPrev)
  I.swPrev = swNow

  if event then
    local evtEnter = rawget(_G, "EVT_VIRTUAL_ENTER")
    local evtNext  = rawget(_G, "EVT_VIRTUAL_NEXT")
    local evtPrev  = rawget(_G, "EVT_VIRTUAL_PREV")
    if evtEnter and event == evtEnter then I.nitro = true end
    if (evtNext and event == evtNext) or (evtPrev and event == evtPrev) then
      I.cycle = true
    end
  end
end

-- ── Simulation ────────────────────────────────────────────────────────────────
local function spawnDust()
  for i = 1, DUST_MAX do
    local d = dust[i]
    if not d.alive then
      d.alive = true
      d.x = HALF_W + (math.random() - 0.5) * 90
      d.y = VIEW_H - 18 - math.random(0, 10)
      d.vx = (math.random() - 0.5) * 5.5
      d.vy = -1.2 - math.random() * 2.6
      d.life = 14 + math.random(0, 12)
      d.c = ((i % 3) == 0) and C_DUST2 or C_DUST
      return
    end
  end
end

local function onImpact(amount, stun)
  R.speed = R.speed * (1 - amount)
  R.flash = 10
  if stun then R.stun = 14 end
  R.rumble = 8
end

local function updateRivals()
  if R.prac then return end
  for i = 1, RIVAL_COUNT do
    local r = rivals[i]
    r.phase = r.phase + 0.1
    r.aiTimer = r.aiTimer - 1

    local seg = SEGMENTS[(math.floor(r.z / SEG_LEN) % TRACK_N) + 1]
    -- Ease off the throttle in tight corners
    local target = r.vmax
    if math.abs(seg.curve) > 3.5 then target = r.vmax * 0.9 end
    if r.spd < target then
      r.spd = r.spd + ACCEL * 0.82 * simDt
      if r.spd > target then r.spd = target end
    else
      r.spd = r.spd + DECEL * 0.6 * simDt
    end

    -- Lane nudge: drift around whoever is directly ahead in our own lane
    if r.aiTimer <= 0 then
      r.aiTimer = 45 + math.random(0, 40)
      r.targetOff = clamp(((math.random() * 3) - 1) * 0.7, -0.85, 0.85)
    end
    for k = 1, RIVAL_COUNT do
      if k ~= i then
        local o = rivals[k]
        local dz = o.z - r.z
        if dz > 0 and dz < 900 and math.abs(o.off - r.off) < 0.5 then
          r.targetOff = clamp(r.off + ((o.off > r.off) and -0.75 or 0.75), -0.9, 0.9)
        end
      end
    end
    -- The player is just another obstacle to the AI
    local pdz = R.camPos - r.z
    if pdz > 0 and pdz < 900 and math.abs(R.playerX - r.off) < 0.5 then
      r.targetOff = clamp(r.off + ((R.playerX > r.off) and -0.8 or 0.8), -0.9, 0.9)
    end

    r.off = r.off + (r.targetOff - r.off) * 0.035
    -- Centrifugal shove keeps rivals honest through the bends
    r.off = r.off - simDt * CENTRIFUGAL * (r.spd / MAX_SPEED) * seg.curve * 0.55
    r.off = clamp(r.off, -1.05, 1.05)
    if math.abs(r.off) > 0.95 then r.spd = r.spd * 0.985 end

    r.z = r.z + r.spd * simDt
  end
end

local function updateSimulation()
  R.tick = R.tick + 1

  local tNow = getTime()
  simDt = (tNow - R.tPrev) / 100   -- getTime ticks in 10ms units
  R.tPrev = tNow
  if simDt <= 0 then simDt = DT elseif simDt > 0.25 then simDt = 0.25 end

  if I.cycle then
    R.camFpv = not R.camFpv
  end

  if R.state == STATE_COUNT then
    R.count = R.count + 1
    R.speed = 0   -- revving is allowed, the car stays planted until GO
    -- Wall-clock countdown (getTime = 10ms units): 300 = 3s regardless of
    -- how slow the device ticks run()
    if getTime() - R.tCount >= 300 then
      R.state = STATE_RACE
      R.tRace = getTime()
      R.tLap = R.tRace
      -- Rivals launch the instant GO hits; without a rocket start the player
      -- is left at speed 0 and they pull away before throttle kicks in.
      -- Bigger boost if the gas was already held during the countdown.
      R.speed = MAX_SPEED * ((I.throttle > 0) and 0.55 or 0.25)
    end
    return
  end

  if R.state == STATE_FINISH then
    R.fin = R.fin + 1
    R.boost = false
    R.speed = R.speed * 0.96
    if R.speed < 40 then R.speed = 0 end
    R.camPos = R.camPos + R.speed * simDt
    updateRivals()
    return
  end

  -- ── Nitro ──
  R.boost = I.nitro and (R.prac or R.nos > 0) and (I.throttle > -0.1)
  if R.prac then
    R.nos = NITRO_MAX
  elseif R.boost then
    R.nos = R.nos - NITRO_DRAIN * simDt
    if R.nos < 0 then R.nos = 0 end
  else
    R.nos = R.nos + NITRO_FILL * simDt
    if R.nos > NITRO_MAX then R.nos = NITRO_MAX end
  end

  -- ── Steering ──
  if R.stun > 0 then
    R.stun = R.stun - 1
    R.steer = R.steer * 0.86
  else
    R.steer = I.steer
  end
  R.tilt = R.tilt + (R.steer - R.tilt) * 0.25

  local pSegIdx = (math.floor(R.camPos / SEG_LEN) % TRACK_N) + 1
  local speedPercent = R.speed / MAX_SPEED
  local dx = simDt * STEER_RATE * speedPercent
  R.playerX = R.playerX + R.steer * dx
  -- Corners pull the car outward; you have to steer into them
  R.playerX = R.playerX - dx * speedPercent * SEGMENTS[pSegIdx].curve * CENTRIFUGAL

  -- ── Throttle ──
  if I.throttle > 0 then
    R.speed = R.speed + ACCEL * (R.boost and 1.75 or 1.0) * simDt * I.throttle
  elseif I.throttle < 0 then
    R.speed = R.speed + BRAKING * simDt * (-I.throttle)
  else
    R.speed = R.speed + DECEL * simDt
  end

  -- ── Off-road ──
  if math.abs(R.playerX) > 1 then
    if R.speed > OFFROAD_LIMIT then R.speed = R.speed + OFFROAD_DECEL * simDt end
    R.rumble = 3
    if (R.tick % 2) == 0 then spawnDust() end
  end

  -- ── Scenery collision: only when actually level with a prop ──
  if math.abs(R.playerX) > 1.1 then
    local seg = SEGMENTS[pSegIdx]
    for i = 1, #seg.scenery do
      local s = seg.scenery[i]
      if s.t < 3 and s.off * R.playerX > 0 and math.abs(R.playerX - s.off) < 0.3 then
        onImpact(0.5, true)
        R.playerX = (R.playerX > 0) and (s.off - 0.45) or (s.off + 0.45)
        break
      end
    end
  end
  if R.playerX > 1.85 or R.playerX < -1.85 then
    -- Outer barrier: scraping it costs speed every frame you stay pinned to it
    if R.speed > 400 then onImpact(0.22, false) end
    R.playerX = clamp(R.playerX, -1.8, 1.8)
  end

  local topSpeed = R.boost and NITRO_SPEED or MAX_SPEED
  if R.speed > topSpeed then R.speed = topSpeed end
  if R.speed < 0 then R.speed = 0 end

  -- ── Rival collision ──
  if not R.prac then
    for i = 1, RIVAL_COUNT do
      local r = rivals[i]
      local dz = r.z - R.camPos
      if dz > -260 and dz < 300 and math.abs(R.playerX - r.off) < 0.52 then
        onImpact(0.32, true)
        local push = (R.playerX > r.off) and 0.28 or -0.28
        R.playerX = R.playerX + push
        r.off = r.off - push * 0.5
        r.spd = r.spd * 0.86
      end
    end
  end

  updateRivals()

  -- ── Advance ──
  R.camPos = R.camPos + R.speed * simDt
  R.wheel = R.wheel + 0.14 + speedPercent * 0.3

  -- Parallax skyline slides with the bends
  local curveHere = SEGMENTS[pSegIdx].curve
  R.skyNear = R.skyNear + curveHere * R.speed * simDt * 0.010
  R.skyFar  = R.skyFar  + curveHere * R.speed * simDt * 0.004

  -- ── Lap bookkeeping ──
  local newLap = math.floor(R.camPos / TRACK_LEN)
  if newLap > R.lap then
    local now = getTime()
    R.cur = now - R.tLap
    if R.best == 0 or R.cur < R.best then R.best = R.cur end
    R.tLap = now
    R.lap = newLap
    if R.lap >= TRACK_LAPS then
      R.state = STATE_FINISH
      R.fin = 0
      R.cur = getTime() - R.tRace
    end
  end

  if R.flash > 0 then R.flash = R.flash - 1 end
  if R.rumble > 0 then R.rumble = R.rumble - 1 end

  -- Dust
  for i = 1, DUST_MAX do
    local d = dust[i]
    if d.alive then
      d.x = d.x + d.vx
      d.y = d.y + d.vy
      d.vy = d.vy + 0.22
      d.life = d.life - 1
      if d.life <= 0 then d.alive = false end
    end
  end

  -- Nitro speed lines
  if R.boost then
    for i = 1, SPEEDLINES do
      local s = speedLines[i]
      s.side = (i % 2 == 0) and 1 or -1
      s.y = 20 + ((i * 37 + R.tick * 23) % (VIEW_H - 40))
      s.len = 26 + ((i * 13) % 46)
      local tail = (i * 17) % 60
      if s.side < 0 then s.x = 4 + tail else s.x = W - 4 - s.len - tail end
    end
  end
end

-- ── Sky & skyline ─────────────────────────────────────────────────────────────
local function renderSky()
  local bandH = math.ceil(CY / #SKY_BANDS)
  for i = 1, #SKY_BANDS do
    clipRect(0, (i - 1) * bandH, W, bandH, SKY_BANDS[i])
  end
  -- Ground haze right at the horizon so the road melts into the city
  clipRect(0, CY - 2, W, 12, C_SKY_FOG)
  drawLine3D(0, CY - 3, W, CY - 3, C_MOON_GLO)

  -- Moon drifts against the far skyline
  local mx = W - 62 - ((R.skyFar * 0.02) % W) * 0.35
  local my = math.floor(CY * 0.30)
  drawCircleClip(mx, my, 24, C_MOON_GLO)
  drawCircleClip(mx, my, 18, C_MOON)
  drawCircleClip(mx - 5, my - 5, 11, C_MOON_HI)

  -- Far layer (dimmer, slower)
  local off = R.skyFar % (SKY_FAR_W * #SKYLINE_FAR)
  local startI = math.floor(off / SKY_FAR_W)
  local frac = off - startI * SKY_FAR_W
  for i = 0, math.ceil(W / SKY_FAR_W) + 1 do
    local b = SKYLINE_FAR[((startI + i) % #SKYLINE_FAR) + 1]
    local bx = i * SKY_FAR_W - frac
    local top = CY - b.h
    clipRect(bx, top, SKY_FAR_W - 1, b.h, C_SKY_FAR)
    for k = 1, #b.wins do
      local wn = b.wins[k]
      clipRect(bx + wn.x, top + wn.y, wn.w, wn.h, C_SKY_FARW)
    end
  end

  -- Near layer (taller, lit windows)
  off = R.skyNear % (SKY_NEAR_W * #SKYLINE_NEAR)
  startI = math.floor(off / SKY_NEAR_W)
  frac = off - startI * SKY_NEAR_W
  for i = 0, math.ceil(W / SKY_NEAR_W) + 1 do
    local b = SKYLINE_NEAR[((startI + i) % #SKYLINE_NEAR) + 1]
    local bx = i * SKY_NEAR_W - frac
    local top = CY - b.h
    clipRect(bx, top, SKY_NEAR_W - 2, b.h, C_BLDG)
    clipRect(bx + SKY_NEAR_W - 6, top, 4, b.h, C_BLDG_SIDE)
    for k = 1, #b.wins do
      local wn = b.wins[k]
      clipRect(bx + wn.x, top + wn.y, wn.w, wn.h, wn.cool and C_BLDG_WIN2 or C_BLDG_WIN)
    end
  end
end

-- ── Roadside scenery sprites ──────────────────────────────────────────────────
local function drawLamp(sx, sy, scale, off)
  local poleW = math.max(1, scale * 55 * W * 0.5)
  local poleH = scale * 1650 * VIEW_H * 0.5
  if poleH < 3 then return end
  local dir = (off > 0) and -1 or 1     -- arm reaches over the tarmac
  clipRect(sx - poleW * 0.5, sy - poleH, poleW, poleH, C_LAMP_POLE)
  local armW = math.max(1, poleW * 3.2)
  clipRect(sx + ((dir > 0) and 0 or -armW), sy - poleH, armW, poleW, C_LAMP_POLE)
  local headW = math.max(2, poleW * 3.6)
  local headH = math.max(2, poleW * 1.4)
  clipRect(sx + dir * poleW * 2.4 - headW * 0.5, sy - poleH, headW, headH, C_LAMP_GLOW)
  -- Pool of light thrown onto the grass (near lamps only — far ones are fog)
  if poleH > 20 then
    clipRect(sx + dir * poleW * 2.4 - headW, sy - headH * 0.4, headW * 2, headH * 0.6, C_LAMP_SPILL)
  end
end

local function drawBillboard(sx, sy, scale, v)
  local panelW = scale * 1500 * W * 0.5
  local panelH = scale * 620 * VIEW_H * 0.5
  local legH = scale * 520 * VIEW_H * 0.5
  if panelH < 3 then return end
  local legW = math.max(1, scale * 90 * W * 0.5)
  clipRect(sx - panelW * 0.30 - legW * 0.5, sy - legH, legW, legH, C_LAMP_POLE)
  clipRect(sx + panelW * 0.30 - legW * 0.5, sy - legH, legW, legH, C_LAMP_POLE)
  local py = sy - legH - panelH
  clipRect(sx - panelW * 0.5, py, panelW, panelH, C_BILL_FRAME)
  local bw, bh = panelW - 4, panelH - 4
  if bw < 2 or bh < 2 then return end
  local px, pty = sx - panelW * 0.5 + 2, py + 2
  if v == 1 then
    clipRect(px, pty, bw, bh, C_BILL_A)
    clipRect(px, pty + bh * 0.34, bw, bh * 0.16, C_WHITE)
    clipRect(px + bw * 0.12, pty + bh * 0.62, bw * 0.76, bh * 0.14, C_YELL)
  elseif v == 2 then
    clipRect(px, pty, bw, bh, C_BILL_B)
    clipRect(px + bw * 0.10, pty + bh * 0.20, bw * 0.80, bh * 0.18, C_CYAN)
    clipRect(px + bw * 0.10, pty + bh * 0.52, bw * 0.46, bh * 0.18, C_WHITE)
  else
    clipRect(px, pty, bw, bh, C_BILL_C)
    clipRect(px + bw * 0.08, pty + bh * 0.16, bw * 0.30, bh * 0.66, C_YELL)
    clipRect(px + bw * 0.46, pty + bh * 0.30, bw * 0.44, bh * 0.16, C_WHITE)
    clipRect(px + bw * 0.46, pty + bh * 0.56, bw * 0.30, bh * 0.16, C_ORANGE)
  end
end

local function drawBuilding(sx, sy, scale, v)
  local bw = scale * (1250 + v * 300) * W * 0.5
  local bh = scale * (1700 + v * 820) * VIEW_H * 0.5
  if bh < 4 then return end
  local bx = sx - bw * 0.5
  clipRect(bx, sy - bh, bw, bh, C_BLDG)
  clipRect(bx + bw - bw * 0.16, sy - bh, bw * 0.16, bh, C_BLDG_SIDE)
  if bw < 9 then return end
  local cols = 3
  local rows = math.max(1, math.floor(bh / 14))
  if rows > 4 then rows = 4 end
  local cw, ch = bw / (cols + 1), bh / (rows + 1)
  for r = 0, rows - 1 do
    for c = 0, cols - 1 do
      if ((v * 7 + r * 3 + c * 5) % 4) < 2 then
        local col = (((v + r + c) % 6) == 0) and C_BLDG_WIN2 or C_BLDG_WIN
        clipRect(bx + cw * (c + 0.5), sy - bh + ch * (r + 0.5), cw * 0.5, ch * 0.42, col)
      end
    end
  end
end

local function drawScenery(seg, n)
  local list = seg.scenery
  if #list == 0 or not pVis[n] then return end
  local sx, sy = pX1[n], pY1[n]
  -- pW1 already equals scale * ROAD_WIDTH * W/2, so divide it back out for scale
  local scale = pW1[n] / (ROAD_WIDTH * W * 0.5)
  if scale <= 0 then return end
  for i = 1, #list do
    local s = list[i]
    local px = sx + s.off * pW1[n]
    if s.t == 1 then
      drawLamp(px, sy, scale, s.off)
    elseif s.t == 2 then
      drawBillboard(px, sy, scale, s.v)
    else
      drawBuilding(px, sy, scale, s.v)
    end
  end
end

-- ── Rival car sprite (rect only) ──────────────────────────────────────────────
local function drawRivalCar(r, sx, sy, scale)
  local cw = scale * 980 * W * 0.5
  local ch = scale * 620 * VIEW_H * 0.5
  if cw < 4 or ch < 3 then return end
  local body, dark = RIVAL_COLORS[r.colorIdx][1], RIVAL_COLORS[r.colorIdx][2]
  local bx = sx - cw * 0.5
  local by = sy - ch

  clipRect(bx - cw * 0.06, sy - ch * 0.10, cw * 1.12, ch * 0.14, C_BLACK)  -- shadow
  local wh = ch * 0.34
  local ww = cw * 0.16
  clipRect(bx, sy - wh, ww, wh, C_CAR_TYRE)
  clipRect(bx + cw - ww, sy - wh, ww, wh, C_CAR_TYRE)
  clipRect(bx + cw * 0.04, by + ch * 0.34, cw * 0.92, ch * 0.58, body)
  clipRect(bx + cw * 0.04, by + ch * 0.80, cw * 0.92, ch * 0.14, dark)
  clipRect(bx + cw * 0.22, by, cw * 0.56, ch * 0.40, dark)                 -- cabin
  clipRect(bx + cw * 0.27, by + ch * 0.08, cw * 0.46, ch * 0.24, C_CAR_GLASS)
  clipRect(bx + cw * 0.10, by + ch * 0.30, cw * 0.80, ch * 0.09, dark)     -- spoiler
  if ch > 6 then
    clipRect(bx + cw * 0.10, by + ch * 0.52, cw * 0.20, ch * 0.13, C_CAR_TAIL)
    clipRect(bx + cw * 0.70, by + ch * 0.52, cw * 0.20, ch * 0.13, C_CAR_TAIL)
  end
end

-- ── Road rendering (single far -> near pass) ──────────────────────────────────
local function renderRoad()
  local baseIdx = math.floor(R.camPos / SEG_LEN)
  local camOff = R.camPos - baseIdx * SEG_LEN
  local segPct = camOff / SEG_LEN
  local baseSeg = SEGMENTS[(baseIdx % TRACK_N) + 1]
  local nxtSeg = SEGMENTS[((baseIdx + 1) % TRACK_N) + 1]

  -- FPV drops the eye point toward the tarmac; chase keeps the high rig
  local camH = R.camFpv and (CAM_HEIGHT * 0.55) or CAM_HEIGHT
  local camYWorld = baseSeg.y + (nxtSeg.y - baseSeg.y) * segPct + camH
  local playerWorldX = R.playerX * ROAD_WIDTH

  -- Curve bend comes from this accumulating pair: x shifts the road, dx bends it
  local x = 0
  local dx = -(baseSeg.curve * CURVE_K * segPct)

  -- Where does each rival sit in this frame's segment window?
  for i = 1, RIVAL_COUNT do
    if R.prac then
      rivalRel[i] = -1
    else
      local rel = (math.floor(rivals[i].z / SEG_LEN) - baseIdx) % TRACK_N
      rivalRel[i] = (rel < DRAW_DISTANCE) and rel or -1
    end
  end

  for n = 0, DRAW_DISTANCE - 1 do
    local idx = ((baseIdx + n) % TRACK_N) + 1
    local seg = SEGMENTS[idx]
    local z1 = n * SEG_LEN - camOff
    if z1 <= 1 then
      pVis[n] = false
    else
      local z2 = z1 + SEG_LEN
      local scale1 = CAM_DEPTH / z1
      local scale2 = CAM_DEPTH / z2
      pX1[n] = CX + scale1 * (x * ROAD_WIDTH - playerWorldX) * W * 0.5
      pY1[n] = CY - scale1 * (seg.y - camYWorld) * VIEW_H * 0.5
      pW1[n] = scale1 * ROAD_WIDTH * W * 0.5
      pX2[n] = CX + scale2 * ((x + dx) * ROAD_WIDTH - playerWorldX) * W * 0.5
      pY2[n] = CY - scale2 * (seg.yn - camYWorld) * VIEW_H * 0.5
      pW2[n] = scale2 * ROAD_WIDTH * W * 0.5
      -- Cull: inverted (facing away over a crest), or wholly above/below the viewport
      pVis[n] = not (pY2[n] >= pY1[n] or pY1[n] <= 0 or pY2[n] >= VIEW_H)
    end
    x = x + dx
    dx = dx + seg.curve * CURVE_K
  end

  -- Far -> near: nearer geometry overdraws farther, which also resolves hill crests
  for n = DRAW_DISTANCE - 1, 0, -1 do
    if pVis[n] then
      local idx = ((baseIdx + n) % TRACK_N) + 1
      local seg = SEGMENTS[idx]
      local sh = FOG_SHADES[math.floor((n / (DRAW_DISTANCE - 1)) * 15) + 1]
      local parity = (math.floor(n / RUMBLE_LEN) % 2) == 0
      local x1, y1, w1 = pX1[n], pY1[n], pW1[n]
      local x2, y2, w2 = pX2[n], pY2[n], pW2[n]
      local band = y1 - y2
      if seg.finish and band >= 1 then
        clipRect(0, y2, W, band + 1, parity and sh.gB or sh.gA)
        for c = 0, 9 do                       -- checkered start/finish band
          local t0, t1 = c / 10, (c + 1) / 10
          local a0, b0 = x1 + (x2 - x1) * t0, x1 + (x2 - x1) * t1
          local wa0, wb0 = w1 + (w2 - w1) * t0, w1 + (w2 - w1) * t1
          local la, lb = a0 - wa0, b0 - wb0
          local ra, rb = a0 + wa0, b0 + wb0
          local lx = (la < lb) and la or lb
          local rx = (ra > rb) and ra or rb
          clipRect(lx, y2, rx - lx, band + 1, ((c % 2) == 0) and C_WHITE or C_BLACK)
        end
      elseif band >= 3 then
        clipRect(0, y2, W, band + 1, parity and sh.gB or sh.gA)
        -- Rumble strips first (wider), then the tarmac laid on top of them
        trapRect(x1, y1, w1 * 1.14, x2, y2, w2 * 1.14, parity and sh.uA or sh.uB)
        trapRect(x1, y1, w1, x2, y2, w2, parity and sh.rB or sh.rA)
        if parity then
          -- Lane markings only on the light parity, so they read as dashes
          local lw = w1 * 0.014
          trapRect(x1 - w1 * 0.34, y1, lw, x2 - w2 * 0.34, y2, w2 * 0.014, sh.ln)
          trapRect(x1 + w1 * 0.34, y1, lw, x2 + w2 * 0.34, y2, w2 * 0.014, sh.ln)
        end
      elseif band >= 1 then
        clipRect(0, y2, W, band + 1, parity and sh.gB or sh.gA)
        -- LOD: distant strips get tarmac only, no rumble or lane dashes
        trapRect(x1, y1, w1, x2, y2, w2, parity and sh.rB or sh.rA)
      else
        -- Sub-pixel strip: still clear the row with a 1px full-width fog rect.
        -- This is the only overdraw near the horizon — skipping it leaves
        -- stale rival/scenery sprites ghosting on screen.
        clipRect(0, y2, W, 1, sh.gA)
      end

      if n <= SCENERY_CUT then drawScenery(seg, n) end

      -- Rivals parked in this segment ride along with it, so hills hide them too
      for i = 1, RIVAL_COUNT do
        if rivalRel[i] == n then
          local r = rivals[i]
          drawRivalCar(r, pX1[n] + r.off * pW1[n], pY1[n], pW1[n] / (ROAD_WIDTH * W * 0.5))
        end
      end
    end
  end
end

-- ── Player car ────────────────────────────────────────────────────────────────
local function renderPlayerCar()
  local body, dark = CAR_COLORS[R.carCol][1], CAR_COLORS[R.carCol][2]

  if R.camFpv then
    -- Cockpit: dash strip + hood nose + steering wheel instead of the car sprite
    local jit = 0
    if R.rumble > 0 then jit = math.floor(math.sin(R.tick * 1.9) * 3) end
    local dh = 30
    local dy = VIEW_H - dh + jit
    clipRect(0, dy, W, dh, C_DKGRAY)
    clipRect(0, dy, W, 3, C_BLACK)
    local hw = 170
    clipRect(HALF_W - hw * 0.5, dy - 8, hw, 10, body)
    clipRect(HALF_W - hw * 0.5 + 8, dy - 8, hw - 16, 3, dark)
    local wx = HALF_W + math.floor(R.tilt * 26)
    clipRect(wx - 22, dy + 8, 44, 7, C_BLACK)
    clipRect(wx - 4, dy + 6, 8, 11, C_BLACK)
    if R.boost then clipRect(wx - 22, dy + 8, 44, 2, C_CYAN) end
    return
  end

  local cw, ch = 128, 60
  local wobble = math.floor(math.sin(R.wheel) * (R.speed / MAX_SPEED) * 2)
  local jitter = 0
  if R.rumble > 0 then jitter = math.floor(math.sin(R.tick * 1.9) * 3) end
  local cx = HALF_W + math.floor(R.tilt * 22)
  local cy = VIEW_H - ch - 4 + wobble + jitter
  local bx = cx - cw * 0.5

  clipRect(bx - 6, cy + ch - 8, cw + 12, 8, C_BLACK)   -- shadow

  if R.boost then
    clipRect(bx + cw * 0.30, cy + ch - 6, cw * 0.14, 8, C_EXHAUST)
    clipRect(bx + cw * 0.56, cy + ch - 6, cw * 0.14, 8, C_EXHAUST)
    clipRect(bx + cw * 0.34, cy + ch + 1, cw * 0.06, 5, C_WHITE)
    clipRect(bx + cw * 0.60, cy + ch + 1, cw * 0.06, 5, C_WHITE)
  end

  local wh = ch * 0.42
  clipRect(bx - 4, cy + ch - wh - 2, 16, wh, C_CAR_TYRE)
  clipRect(bx + cw - 12, cy + ch - wh - 2, 16, wh, C_CAR_TYRE)

  clipRect(bx + 6, cy - 6, cw - 12, 8, dark)           -- rear wing
  clipRect(bx + 12, cy - 2, 8, 12, dark)
  clipRect(bx + cw - 20, cy - 2, 8, 12, dark)

  clipRect(bx, cy + 4, cw, ch - 12, body)
  clipRect(bx, cy + ch - 16, cw, 10, dark)
  clipRect(bx + 4, cy + ch - 8, cw - 8, 5, C_CAR_TYRE)

  clipRect(bx + cw * 0.24, cy + 6, cw * 0.52, 20, dark)          -- cockpit
  clipRect(bx + cw * 0.29, cy + 9, cw * 0.42, 13, C_CAR_GLASS)

  clipRect(bx + 8, cy + ch - 22, 22, 7, C_CAR_TAIL)               -- tail lights
  clipRect(bx + cw - 30, cy + ch - 22, 22, 7, C_CAR_TAIL)
  clipRect(bx + cw * 0.36, cy + ch - 12, cw * 0.28, 5, C_DKGRAY)  -- diffuser
  clipRect(bx + cw * 0.47, cy + 4, cw * 0.06, ch - 14, C_WHITE)   -- centre stripe
end

-- ── Effects ───────────────────────────────────────────────────────────────────
local function renderEffects()
  for i = 1, DUST_MAX do
    local d = dust[i]
    if d.alive then
      local s = 3 + math.floor((d.life / 26) * 4)
      clipRect(d.x, d.y, s, s, d.c)
    end
  end

  if R.boost then
    for i = 1, SPEEDLINES do
      local s = speedLines[i]
      clipRect(s.x, s.y, s.len, 2, C_CYAN)
      clipRect(s.x + ((s.side > 0) and -8 or s.len), s.y, 8, 2, C_WHITE)
    end
    if (R.tick % 6) < 2 then
      clipRect(0, 0, W, 3, C_CYAN)
      clipRect(0, VIEW_H - 3, W, 3, C_CYAN)
    end
  end

  -- Impact flash: Doom3D hitFlash border pattern
  if R.flash > 0 then
    clipRect(0, 0, W, 6, C_RED)
    clipRect(0, VIEW_H - 6, W, 6, C_RED)
    clipRect(0, 0, 6, VIEW_H, C_RED)
    clipRect(W - 6, 0, 6, VIEW_H, C_RED)
  end
end

-- ── HUD ───────────────────────────────────────────────────────────────────────
local function playerPosition()
  if R.prac then return 1 end
  local pos = 1
  for i = 1, RIVAL_COUNT do
    if rivals[i].z > R.camPos then pos = pos + 1 end
  end
  return pos
end

local POS_SUFFIX = { "ST", "ND", "RD" }

local function renderHUD()
  hudRect(0, HUD_Y, W, HUD_H, C_HUD_BG)
  hudRect(0, HUD_Y, W, 2, C_HUD_LINE)

  -- Speed block
  local kmhTxt = string.format("%3d", math.floor(R.speed * 0.025))
  setCol(R.boost and C_CYAN or C_WHITE)
  lcd.drawText(8, HUD_Y + 8, kmhTxt, DBLSIZE + CUSTOM_COLOR)
  setCol(C_GRAY)
  lcd.drawText(8 + #kmhTxt * 12 + 4, HUD_Y + 22, "KM/H", SMLSIZE + CUSTOM_COLOR)

  -- Lap / position
  setCol(C_YELL)
  lcd.drawText(120, HUD_Y + 6, string.format("LAP %d/%d", clamp(R.lap + 1, 1, TRACK_LAPS), TRACK_LAPS),
               MIDSIZE + CUSTOM_COLOR)
  local pos = playerPosition()
  setCol((pos == 1) and C_GREEN or C_WHITE)
  lcd.drawText(120, HUD_Y + 26, string.format("POS %d/%d %s", pos, RIVAL_COUNT + 1,
               POS_SUFFIX[pos] or "TH"), SMLSIZE + CUSTOM_COLOR)

  -- Nitro bar
  local nx, ny, nw, nh = 120, HUD_Y + 40, 96, 9
  hudRect(nx, ny, nw, nh, C_BAR_BG)
  hudRect(nx, ny, nw * (R.nos / NITRO_MAX), nh,
          R.prac and C_GREEN or (R.boost and C_CYAN or C_ORANGE))
  setCol(C_GRAY)
  lcd.drawText(nx + nw + 5, ny - 1, "NOS", SMLSIZE + CUSTOM_COLOR)

  -- Lap progress bar with rival blips
  local px0, py0, pw = 246, HUD_Y + 12, 150
  local prog = (R.camPos % TRACK_LEN) / TRACK_LEN
  hudRect(px0, py0, pw, 7, C_BAR_BG)
  hudRect(px0, py0, pw * prog, 7, C_BLUE)
  setCol(C_WHITE)
  lcd.drawText(px0 + pw * prog - 2, py0 - 2, "|", SMLSIZE + CUSTOM_COLOR)
  if not R.prac then
    for i = 1, RIVAL_COUNT do
      hudRect(px0 + pw * ((rivals[i].z % TRACK_LEN) / TRACK_LEN), py0 + 9, 4, 4,
              RIVAL_COLORS[rivals[i].colorIdx][1])
    end
  end

  -- Timings
  local now = getTime()
  setCol(C_GRAY)
  lcd.drawText(W - 6, HUD_Y + 6,  "BEST " .. formatTime(R.best), RIGHT + SMLSIZE + CUSTOM_COLOR)
  lcd.drawText(W - 6, HUD_Y + 20, "LAP  " .. formatTime(now - R.tLap), RIGHT + SMLSIZE + CUSTOM_COLOR)
  lcd.drawText(W - 6, HUD_Y + 34, "TOT  " .. formatTime(now - R.tRace), RIGHT + SMLSIZE + CUSTOM_COLOR)
  if R.prac then
    setCol(C_GREEN)
    lcd.drawText(W - 6, HUD_Y + 46, "PRACTICE", RIGHT + SMLSIZE + CUSTOM_COLOR)
  end

  setCol(C_GRAY)
  lcd.drawText(W - 4, 2, string.format("%d FPS", fpsVal), RIGHT + SMLSIZE + CUSTOM_COLOR)
end

-- ── Overlays ──────────────────────────────────────────────────────────────────
local function renderCountdown()
  local e = getTime() - R.tCount   -- 10ms units; 3-2-1 at 0.8s each, GO 0.6s
  local label, col
  if e < 80 then label, col = "3", C_YELL
  elseif e < 160 then label, col = "2", C_YELL
  elseif e < 240 then label, col = "1", C_YELL
  elseif e < 300 then label, col = "GO!", C_GREEN
  else return end
  setCol(col)
  lcd.drawText(HALF_W, math.floor(VIEW_H * 0.30), label, DBLSIZE + CENTER + CUSTOM_COLOR)
  setCol(C_GRAY)
  lcd.drawText(HALF_W, math.floor(VIEW_H * 0.46), "CH2 GAS - SF NITRO", CENTER + SMLSIZE + CUSTOM_COLOR)
end

local function renderFinish()
  local bw, bh = 280, 150
  local bx = HALF_W - bw * 0.5
  local by = math.floor(VIEW_H * 0.5) - bh * 0.5
  clipRect(bx, by, bw, bh, C_BLACK)
  setCol(C_YELL)
  lcd.drawRectangle(bx, by, bw, bh, CUSTOM_COLOR)
  local pos = playerPosition()
  setCol((pos == 1) and C_GREEN or C_WHITE)
  lcd.drawText(HALF_W, by + 12, "FINISH", DBLSIZE + CENTER + CUSTOM_COLOR)
  setCol(C_YELL)
  lcd.drawText(HALF_W, by + 44, string.format("POSITION %d/%d (%s)", pos, RIVAL_COUNT + 1,
               POS_SUFFIX[pos] or "TH"), CENTER + SMLSIZE + CUSTOM_COLOR)
  setCol(C_WHITE)
  lcd.drawText(HALF_W, by + 66, "TOTAL  " .. formatTime(R.cur), CENTER + SMLSIZE + CUSTOM_COLOR)
  lcd.drawText(HALF_W, by + 84, "BEST   " .. formatTime(R.best), CENTER + SMLSIZE + CUSTOM_COLOR)
  if (R.fin % 36) < 22 then
    setCol(C_CYAN)
    lcd.drawText(HALF_W, by + 114, "FLIP SF TO RESTART", CENTER + SMLSIZE + CUSTOM_COLOR)
  end
end

local function renderSplash()
  lastCol = -1
  hudRect(0, 0, W, H, C_BLACK)

  -- Cheap skyline strip so the title screen matches the game
  local base = math.floor(H * 0.62)
  for i = 0, math.ceil(W / SKY_NEAR_W) + 1 do
    local b = SKYLINE_NEAR[(i % #SKYLINE_NEAR) + 1]
    clipRect(i * SKY_NEAR_W, base - b.h, SKY_NEAR_W - 2, b.h, C_BLDG)
    for k = 1, #b.wins do
      local wn = b.wins[k]
      clipRect(i * SKY_NEAR_W + wn.x, base - b.h + wn.y, wn.w, wn.h, C_BLDG_WIN)
    end
  end
  clipRect(0, base, W, H - base, lcd.RGB(10, 10, 20))
  clipRect(0, base, W, 2, C_LAMP_GLOW)

  setCol(C_RED)
  lcd.drawText(HALF_W, math.floor(H * 0.14), "NFS", DBLSIZE + CENTER + CUSTOM_COLOR)
  setCol(C_CYAN)
  lcd.drawText(HALF_W, math.floor(H * 0.30), "NEED  FOR  STICK", MIDSIZE + CENTER + CUSTOM_COLOR)
  setCol(C_GRAY)
  lcd.drawText(HALF_W, math.floor(H * 0.44), "NIGHT CITY - 3 LAPS - 3 RIVALS", CENTER + SMLSIZE + CUSTOM_COLOR)
  if (splashT % 36) < 22 then
    setCol(C_YELL)
    lcd.drawText(HALF_W, math.floor(H * 0.74), "MOVE STICK TO START", CENTER + SMLSIZE + CUSTOM_COLOR)
  end
  setCol(C_DKGRAY)
  lcd.drawText(HALF_W, math.floor(H * 0.86), "CH1 STEER   CH2 GAS/BRAKE   SF NITRO", CENTER + SMLSIZE + CUSTOM_COLOR)
  lcd.drawText(HALF_W, math.floor(H * 0.93), "SA CAR COLOR   SD PRACTICE", CENTER + SMLSIZE + CUSTOM_COLOR)
end

-- ── Main Loop ─────────────────────────────────────────────────────────────────
local function run(event)
  fpsCount = fpsCount + 1
  local now = getTime()
  if now - fpsLast >= 100 then
    fpsVal = fpsCount
    fpsCount = 0
    fpsLast = now
  end

  readInput(event)

  if inSplash then
    splashT = splashT + 1
    if I.steer ~= 0 or I.throttle ~= 0 or I.nitro or getTime() - R.tSplash > 1000 then
      inSplash = false
      resetRace()
    end
    renderSplash()
    return 0
  end

  updateSimulation()

  lastCol = -1
  renderSky()
  renderRoad()
  renderEffects()
  renderPlayerCar()
  renderHUD()

  if R.state == STATE_COUNT then
    renderCountdown()
  elseif R.state == STATE_FINISH then
    renderFinish()
    if I.nitro and R.fin > 24 then resetRace() end
  end

  return 0
end

return { init = init, run = run }