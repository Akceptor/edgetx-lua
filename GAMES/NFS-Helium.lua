-- TNS|NFS-Helium|TNE
-- NFS-Helium (Need For Stick): Synthwave pseudo-3D racing game for EdgeTX (480x320 / Color LCD)
-- Modeled after Doom3D.lua conventions: single-file, precomputed fog shade tables,
-- color-cached rect-only drawing helpers, back-to-front painter's algorithm.
--
-- Controls:
--   Left stick X  (ch1) : Steer left / right (proportional)
--   Right stick Y (ch2) : Throttle up / Brake down (proportional)
--   SF switch           : Nitro boost (hold) / Start & Restart (also Enter key)
--   SA switch           : Switch 3rd person / 1st person camera (also +/- keys)
--   SD switch           : Ghost / Practice mode (no collisions, infinite nitro)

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
local HALF_VH = math.floor(VIEW_H * 0.5)
local HORIZON_Y = math.floor(VIEW_H * 0.44)

-- ── Projection & Track Constants ──────────────────────────────────────────────
local SEG_LEN = 200
local ROAD_HALF_W = 1000
local RUMBLE_LEN = 3
local DRAW_DIST = 90
local CAM_DEPTH = 0.84
local CAM_H_3RD = 1150
local CAM_H_1ST = 680
local Z_OFF_3RD = 800
local Z_OFF_1ST = 380
local TOTAL_LAPS = 3
local FOG_BUCKETS = 16

local MAX_SPEED = 12000       -- units/sec (~290 km/h arcade display)
local NITRO_SPEED = 16200     -- units/sec (~390 km/h)
local ACCEL = 5200
local BRAKE_DECEL = 11000
local COAST_DECEL = 2600
local OFFROAD_MAX = 4800
local OFFROAD_DECEL = 8500
local CENTRIFUGAL = 0.30
local STEER_SPEED = 2.35
local HIT_STOP_SPEED = 2800

local DT = 0.033              -- fixed step (~30 Hz simulation feel)

-- ── Colors ────────────────────────────────────────────────────────────────────
local C_BLACK    = lcd.RGB(0, 0, 0)
local C_WHITE    = lcd.RGB(255, 255, 255)
local C_GRAY     = lcd.RGB(140, 145, 165)
local C_DKGRAY   = lcd.RGB(44, 46, 60)
local C_RED      = lcd.RGB(240, 45, 55)
local C_DKRED    = lcd.RGB(90, 14, 20)
local C_ORANGE   = lcd.RGB(255, 130, 30)
local C_YELL     = lcd.RGB(255, 225, 65)
local C_GREEN    = lcd.RGB(45, 225, 120)
local C_CYAN     = lcd.RGB(40, 230, 255)
local C_DKCYAN   = lcd.RGB(16, 85, 110)
local C_BLUE     = lcd.RGB(40, 120, 255)
local C_MAGENTA  = lcd.RGB(245, 50, 185)
local C_PURPLE   = lcd.RGB(115, 35, 155)

local C_SUN_TOP  = lcd.RGB(255, 200, 65)
local C_SUN_MID  = lcd.RGB(255, 105, 55)
local C_SUN_BOT  = lcd.RGB(215, 35, 135)
local C_CITY_FAR = lcd.RGB(24, 14, 44)
local C_CITY_NR  = lcd.RGB(16, 10, 30)
local C_WIN_CYAN = lcd.RGB(60, 205, 235)
local C_WIN_YELL = lcd.RGB(255, 205, 90)
local C_WIN_MAG  = lcd.RGB(235, 80, 185)

local C_HUD_BG   = lcd.RGB(12, 12, 22)
local C_HUD_LINE = lcd.RGB(75, 55, 115)
local C_BAR_BG   = lcd.RGB(24, 24, 38)
local C_ASPH_DK  = lcd.RGB(38, 36, 52)
local C_TIRE     = lcd.RGB(22, 22, 28)
local C_GLASS    = lcd.RGB(110, 220, 255)
local C_GLASS_HI = lcd.RGB(210, 248, 255)
local C_SHADOW   = lcd.RGB(14, 10, 24)

local SKY_BANDS = {
  lcd.RGB(8, 6, 22),
  lcd.RGB(14, 8, 34),
  lcd.RGB(24, 12, 48),
  lcd.RGB(42, 16, 62),
  lcd.RGB(72, 22, 72),
  lcd.RGB(108, 30, 78),
}

local FOG_R, FOG_G, FOG_B = 42, 18, 56
local C_FOG_GLOW = lcd.RGB(76, 26, 78)

local function lerpColor(r1, g1, b1, r2, g2, b2, t)
  local r = math.floor(r1 + (r2 - r1) * t)
  local g = math.floor(g1 + (g2 - g1) * t)
  local b = math.floor(b1 + (b2 - b1) * t)
  return lcd.RGB(r, g, b)
end

-- Precomputed distance-fogged shade buckets (zero lcd.RGB calls in hot loop)
local SHADES_LIGHT = {}
local SHADES_DARK  = {}
for i = 1, FOG_BUCKETS do
  local t = (i - 1) / (FOG_BUCKETS - 1)
  local fog = t * t -- quadratic fog: crisp nearby, misty near horizon
  SHADES_LIGHT[i] = {
    road   = lerpColor(58, 54, 74,   FOG_R, FOG_G, FOG_B, fog),
    grass  = lerpColor(20, 32, 46,   FOG_R, FOG_G, FOG_B, fog),
    rumble = lerpColor(235, 55, 165, FOG_R, FOG_G, FOG_B, fog),
    lane   = lerpColor(225, 235, 255, FOG_R, FOG_G, FOG_B, fog),
    edge   = lerpColor(45, 215, 255, FOG_R, FOG_G, FOG_B, fog),
    pole   = lerpColor(95, 105, 130, FOG_R, FOG_G, FOG_B, fog),
    bldg   = lerpColor(34, 24, 58,   FOG_R, FOG_G, FOG_B, fog),
    win    = lerpColor(255, 210, 90, FOG_R, FOG_G, FOG_B, fog),
  }
  SHADES_DARK[i] = {
    road   = lerpColor(48, 44, 64,   FOG_R, FOG_G, FOG_B, fog),
    grass  = lerpColor(14, 24, 38,   FOG_R, FOG_G, FOG_B, fog),
    rumble = lerpColor(245, 245, 255, FOG_R, FOG_G, FOG_B, fog),
    lane   = lerpColor(48, 44, 64,   FOG_R, FOG_G, FOG_B, fog),
    edge   = lerpColor(24, 135, 175, FOG_R, FOG_G, FOG_B, fog),
    pole   = lerpColor(72, 80, 102,  FOG_R, FOG_G, FOG_B, fog),
    bldg   = lerpColor(26, 18, 46,   FOG_R, FOG_G, FOG_B, fog),
    win    = lerpColor(65, 210, 245, FOG_R, FOG_G, FOG_B, fog),
  }
end

local CAR_PAINTS = {
  { name = "HELIUM",  body = lcd.RGB(35, 210, 255), dark = lcd.RGB(18, 120, 165), hi = lcd.RGB(190, 245, 255), wing = lcd.RGB(245, 55, 180) },
  { name = "PLASMA",  body = lcd.RGB(240, 50, 175), dark = lcd.RGB(145, 22, 105), hi = lcd.RGB(255, 185, 230), wing = lcd.RGB(45, 225, 255) },
  { name = "SOLAR",   body = lcd.RGB(255, 145, 25), dark = lcd.RGB(170, 78, 12),  hi = lcd.RGB(255, 225, 135), wing = lcd.RGB(255, 65, 45) },
  { name = "PULSE",   body = lcd.RGB(50, 225, 115), dark = lcd.RGB(22, 135, 64),  hi = lcd.RGB(195, 255, 210), wing = lcd.RGB(255, 225, 60) },
}

-- Parallax city skyline heights (24 segments wrapping 360 deg)
local SKYLINE_FAR = {
  22, 38, 28, 52, 34, 18, 44, 58, 26, 32, 48, 22,
  36, 54, 30, 20, 46, 40, 24, 50, 32, 60, 26, 34,
}
local SKYLINE_NEAR = {
  14, 24, 16, 30, 12, 22, 34, 18, 14, 28, 20, 16,
  26, 18, 32, 14, 20, 26, 12, 24, 30, 16, 22, 14,
}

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

local function clipRectY(x, y, w, h, col, maxY)
  if w <= 0 or h <= 0 then return end
  x = math.floor(x)
  y = math.floor(y)
  w = math.floor(w)
  h = math.floor(h)
  local limitY = maxY
  if limitY > VIEW_H then limitY = VIEW_H end
  if x < 0 then w = w + x; x = 0 end
  if y < 0 then h = h + y; y = 0 end
  if x + w > W then w = W - x end
  if y + h > limitY then h = limitY - y end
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
local function drawLineClip(x1, y1, x2, y2, col)
  local dx = x2 - x1
  local dy = y2 - y1
  local t0, t1 = 0.0, 1.0
  local function clipEdge(p, q)
    if p == 0 then return q >= 0 end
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
  local cx1 = math.floor(x1 + t0 * dx)
  local cy1 = math.floor(y1 + t0 * dy)
  local cx2 = math.floor(x1 + t1 * dx)
  local cy2 = math.floor(y1 + t1 * dy)
  setCol(col)
  lcd.drawLine(cx1, cy1, cx2, cy2, SOLID_STYLE, CUSTOM_COLOR)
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

local function normStick(v)
  local DEAD = 45
  if math.abs(v) <= DEAD then return 0 end
  local sign = (v > 0) and 1 or -1
  local mag = (math.abs(v) - DEAD) / (1024 - DEAD)
  if mag > 1 then mag = 1 end
  return sign * mag
end

local function easeIn(a, b, pct)
  return a + (b - a) * (pct * pct)
end

local function easeInOut(a, b, pct)
  return a + (b - a) * ((-math.cos(pct * math.pi) * 0.5) + 0.5)
end

local function formatTime(sec)
  if sec < 0 then sec = 0 end
  local m = math.floor(sec / 60)
  local s = math.floor(sec % 60)
  local d = math.floor((sec * 10) % 10)
  return string.format("%02d:%02d.%d", m, s, d)
end

local function ordinal(n)
  if n == 1 then return "1ST"
  elseif n == 2 then return "2ND"
  elseif n == 3 then return "3RD"
  else return string.format("%dTH", n) end
end

-- ── Track Builder ─────────────────────────────────────────────────────────────
local segments = {}
local numSegs = 0
local trackLen = 0
local projSegs = {} -- pre-allocated render projection buffer

local function lastY()
  if numSegs == 0 then return 0 end
  return segments[numSegs].y
end

local function addSegment(curve, y)
  numSegs = numSegs + 1
  segments[numSegs] = {
    idx = numSegs,
    curve = curve or 0,
    y = y or 0,
    stripe = (math.floor((numSegs - 1) / RUMBLE_LEN) % 2) + 1,
    sprites = nil,
  }
end

local function addSprite(segIdx, offset, kind, col)
  if segIdx < 1 or segIdx > numSegs then return end
  local seg = segments[segIdx]
  if not seg.sprites then seg.sprites = {} end
  seg.sprites[#seg.sprites + 1] = { off = offset, kind = kind, col = col }
end

local function addRoad(enter, hold, leave, curve, y)
  local startY = lastY()
  local endY = startY + (y or 0) * SEG_LEN
  local total = enter + hold + leave
  for n = 0, enter - 1 do
    addSegment(easeIn(0, curve, n / enter), easeInOut(startY, endY, n / total))
  end
  for n = 0, hold - 1 do
    addSegment(curve, easeInOut(startY, endY, (enter + n) / total))
  end
  for n = 0, leave - 1 do
    local p = n / leave
    addSegment(curve * (1 - p * p), easeInOut(startY, endY, (enter + hold + n) / total))
  end
end

local function addStraight(len)
  len = len or 40
  addRoad(len, len, len, 0, 0)
end

local function addCurve(len, curve, height)
  addRoad(len, len, len, curve, height or 0)
end

local function addHill(len, height)
  addRoad(len, len, len, 0, height)
end

local function addLowRollingHills()
  addRoad(22, 22, 22,  0.0,  18)
  addRoad(22, 22, 22,  0.0, -30)
  addRoad(22, 22, 22,  0.0,  24)
  addRoad(22, 22, 22,  0.0, -12)
end

local function addSCurves()
  addRoad(25, 25, 25, -2.2,   0)
  addRoad(25, 25, 25,  3.2,  14)
  addRoad(25, 25, 25,  2.2, -14)
  addRoad(25, 25, 25, -3.4,   8)
  addRoad(25, 25, 25,  2.0,  -8)
end

local function buildTrack()
  segments = {}
  numSegs = 0

  -- Start / finish straight
  addStraight(28)
  -- Rolling intro hills
  addLowRollingHills()
  -- Fast left sweeper
  addCurve(32, -2.6, 12)
  -- Neon S-curves
  addSCurves()
  -- Hill climb & dramatic drop
  addHill(30, 32)
  addCurve(28, 3.8, -22)
  -- Tight city hairpin
  addCurve(26, -4.6, 0)
  addStraight(20)
  -- High-speed backstretch sweepers
  addCurve(30, 2.2, 16)
  addCurve(24, -2.8, -16)
  -- Final downhill sprint to finish line
  addRoad(25, 45, 25, 0, -lastY() / SEG_LEN)

  trackLen = numSegs * SEG_LEN

  -- Start/finish arch gantry
  addSprite(2, 0, "gantry", C_CYAN)

  -- Populate roadside scenery
  for i = 6, numSegs - 4 do
    local seg = segments[i]
    -- Streetlamps every 7 segments
    if i % 7 == 0 then
      local lampCol = (i % 14 == 0) and C_CYAN or C_MAGENTA
      addSprite(i, -1.28, "lamp", lampCol)
      addSprite(i,  1.28, "lamp", lampCol)
    end
    -- Neon billboards at curve entrances / straights
    if i % 36 == 12 then
      local bCol = (i % 72 == 12) and C_MAGENTA or C_ORANGE
      addSprite(i, -1.95, "billboard", bCol)
    elseif i % 36 == 28 then
      addSprite(i, 1.95, "billboard", C_CYAN)
    end
    -- Distant city buildings flanking the track
    if i % 16 == 4 then
      addSprite(i, -3.1, "building", (i % 32 == 4) and C_WIN_CYAN or C_WIN_YELL)
    elseif i % 16 == 12 then
      addSprite(i,  3.1, "building", (i % 32 == 12) and C_WIN_MAG or C_WIN_CYAN)
    end
    -- Glowing curve chevron pylons on tight bends
    if math.abs(seg.curve) > 2.4 and (i % 4 == 0) then
      local side = (seg.curve > 0) and -1.42 or 1.42
      addSprite(i, side, "pylon", C_YELL)
    end
  end

  -- Pre-allocate projection pool
  projSegs = {}
  for i = 1, DRAW_DIST do
    projSegs[i] = {
      seg = nil, sx = 0, sy = 0, sw = 0, scale = 0, clipY = VIEW_H, fog = 1,
    }
  end
end

-- ── Game State ────────────────────────────────────────────────────────────────
local playerX = 0.0
local playerZ = 0.0
local playerY = 0.0
local speed = 0.0
local lap = 1
local totalDist = 0.0
local position = 4
local nitro = 100.0
local nitroActive = false
local braking = false
local offRoad = false
local paintIdx = 1
local firstPerson = false

local raceTime = 0.0
local lapStartTime = 0.0
local bestLapTime = nil
local countdownT = 0
local inSplash = true
local splashT = 0
local finished = false
local gameTick = 0

local skyOffset = 0.0
local hitFlashT = 0
local bannerText = ""
local bannerCol = C_YELL
local bannerT = 0
local wheelPhase = 0.0

local rivals = {}
local rivalBuckets = {} -- reusable per-segment lookup during render

-- Input
local stickSteer, stickThrottle = 0, 0
local sfPrev, swPrev = false, false
local sfHeld, sfPressed, switchPressed = false, false, false
local ghostMode = false

-- FPS
local fpsCount = 0
local fpsLast = getTime()
local fpsVal = 0

local function getSegAtZ(z)
  local idx = math.floor(z / SEG_LEN) % numSegs
  if idx < 0 then idx = idx + numSegs end
  return segments[idx + 1]
end

local function initRivals()
  rivals = {
    { name = "APEX", x = -0.45, z = 1100, baseSpd = 10450, spd = 0, laneTarget = -0.45, laneT = 40, lap = 1, dist = 1100, body = lcd.RGB(255, 70, 55),  dark = lcd.RGB(150, 28, 22), hi = lcd.RGB(255, 195, 180) },
    { name = "VOLT", x =  0.45, z = 1800, baseSpd = 11050, spd = 0, laneTarget =  0.45, laneT = 55, lap = 1, dist = 1800, body = lcd.RGB(255, 215, 45), dark = lcd.RGB(165, 125, 14), hi = lcd.RGB(255, 245, 175) },
    { name = "NOVA", x =  0.00, z = 2500, baseSpd = 11550, spd = 0, laneTarget =  0.00, laneT = 30, lap = 1, dist = 2500, body = lcd.RGB(185, 70, 255), dark = lcd.RGB(98, 28, 155),  hi = lcd.RGB(235, 185, 255) },
  }
end

local function showBanner(text, col, frames)
  bannerText = text
  bannerCol = col
  bannerT = frames
end

local function resetRace()
  playerX = -0.25
  playerZ = 0.0
  playerY = 0.0
  speed = 0.0
  lap = 1
  totalDist = 0.0
  position = 4
  nitro = 100.0
  nitroActive = false
  braking = false
  offRoad = false
  raceTime = 0.0
  lapStartTime = 0.0
  bestLapTime = nil
  countdownT = 90 -- ~3 seconds at 30 Hz
  finished = false
  skyOffset = 0.0
  hitFlashT = 0
  bannerT = 0
  wheelPhase = 0.0
  initRivals()
end

local function init()
  buildTrack()
  resetRace()
end

-- ── Input ─────────────────────────────────────────────────────────────────────
local function readInput(event)
  local lsx = safeGet("ch1")
  local rsy = safeGet("ch2")
  local sf  = safeGet("sf")
  local sa  = safeGet("sa")
  local sd  = safeGet("sd")

  stickSteer = normStick(lsx)
  stickThrottle = normStick(rsy)
  ghostMode = (sd > 512)

  local sfNow = sf > 512
  sfHeld = sfNow
  sfPressed = (sfNow and not sfPrev)
  sfPrev = sfNow

  local swNow = sa > 512
  switchPressed = (swNow ~= swPrev)
  swPrev = swNow

  if event then
    local evtEnter = rawget(_G, "EVT_VIRTUAL_ENTER")
    local evtNext  = rawget(_G, "EVT_VIRTUAL_NEXT")
    local evtPrev  = rawget(_G, "EVT_VIRTUAL_PREV")
    if evtEnter and event == evtEnter then
      sfPressed = true
      sfHeld = true
    end
    if (evtNext and event == evtNext) or (evtPrev and event == evtPrev) then
      switchPressed = true
    end
  end
end

-- ── Simulation ────────────────────────────────────────────────────────────────
local function updateRivals(canMove)
  if not canMove then return end
  for i = 1, #rivals do
    local r = rivals[i]
    local prevZ = r.z
    local seg = getSegAtZ(r.z)

    -- Slight speed modulation through curves
    local curveSlow = math.abs(seg.curve) * 260
    local target = math.max(7000, r.baseSpd - curveSlow)
    if r.spd < target then
      r.spd = math.min(target, r.spd + 3800 * DT)
    else
      r.spd = math.max(target, r.spd - 3000 * DT)
    end

    r.z = r.z + r.spd * DT
    if r.z >= trackLen then
      r.z = r.z - trackLen
      r.lap = r.lap + 1
    elseif prevZ > trackLen * 0.75 and r.z < trackLen * 0.25 then
      r.lap = r.lap + 1
    end
    r.dist = (r.lap - 1) * trackLen + r.z

    -- Simple lane target & avoidance
    r.laneT = r.laneT - 1
    if r.laneT <= 0 then
      r.laneT = 45 + math.random(0, 45)
      r.laneTarget = (math.random() * 1.4) - 0.7
    end
    for j = 1, #rivals do
      if j ~= i then
        local o = rivals[j]
        local dz = o.z - r.z
        if dz > 0 and dz < 700 and math.abs(o.x - r.x) < 0.45 then
          r.laneTarget = (o.x > 0) and -0.65 or 0.65
        end
      end
    end
    if r.x < r.laneTarget then
      r.x = math.min(r.laneTarget, r.x + 0.75 * DT)
    elseif r.x > r.laneTarget then
      r.x = math.max(r.laneTarget, r.x - 0.75 * DT)
    end
  end
end

local function updatePosition()
  local rank = 1
  for i = 1, #rivals do
    if rivals[i].dist > totalDist then
      rank = rank + 1
    end
  end
  position = rank
end

local function updateSimulation()
  gameTick = gameTick + 1
  if hitFlashT > 0 then hitFlashT = hitFlashT - 1 end
  if bannerT > 0 then bannerT = bannerT - 1 end

  if switchPressed then
    firstPerson = not firstPerson
    showBanner(firstPerson and "1ST PERSON" or "3RD PERSON", C_CYAN, 36)
  end

  -- Countdown phase
  if countdownT > 0 then
    countdownT = countdownT - 1
    if countdownT == 60 then showBanner("2", C_YELL, 26)
    elseif countdownT == 30 then showBanner("1", C_ORANGE, 26)
    elseif countdownT == 0 then showBanner("GO!", C_GREEN, 32)
    elseif countdownT == 89 then showBanner("3", C_RED, 26) end
    return
  end

  if finished then
    -- Gentle coast down after finish
    speed = math.max(0, speed - 3500 * DT)
    playerZ = (playerZ + speed * DT) % trackLen
    local seg = getSegAtZ(playerZ)
    playerY = seg.y
    skyOffset = skyOffset + seg.curve * (speed / MAX_SPEED) * 0.45
    wheelPhase = wheelPhase + (speed / MAX_SPEED) * 0.8
    updateRivals(true)
    return
  end

  raceTime = raceTime + DT
  local prevZ = playerZ
  local seg = getSegAtZ(playerZ)
  local speedRatio = speed / MAX_SPEED

  -- Nitro boost
  nitroActive = false
  if sfHeld and (ghostMode or nitro > 1) and stickThrottle >= -0.2 then
    nitroActive = true
    if not ghostMode then
      nitro = math.max(0, nitro - 34 * DT)
    end
  else
    nitro = math.min(100, nitro + 8.5 * DT)
  end

  -- Acceleration / braking / coasting
  braking = false
  local cap = nitroActive and NITRO_SPEED or MAX_SPEED
  if nitroActive then
    speed = speed + ACCEL * 1.65 * DT
  elseif stickThrottle > 0.05 then
    speed = speed + ACCEL * stickThrottle * DT
  elseif stickThrottle < -0.05 then
    braking = true
    speed = speed - BRAKE_DECEL * (-stickThrottle) * DT
  else
    speed = speed - COAST_DECEL * DT
  end

  -- Off-road penalty
  offRoad = (math.abs(playerX) > 1.02)
  if offRoad and not ghostMode then
    if speed > OFFROAD_MAX then
      speed = speed - OFFROAD_DECEL * DT
    end
  end

  speed = clamp(speed, 0, cap)

  -- Steering + curve centrifugal drift
  local steerFactor = 0.35 + 0.65 * clamp(speedRatio, 0, 1.2)
  if speed > 100 then
    playerX = playerX + stickSteer * STEER_SPEED * steerFactor * DT
    playerX = playerX - (speedRatio * speedRatio * seg.curve * CENTRIFUGAL * DT)
  end

  -- Roadside object collisions (skipped in Ghost mode)
  if not ghostMode and math.abs(playerX) > 1.18 and seg.sprites then
    for i = 1, #seg.sprites do
      local sp = seg.sprites[i]
      if sp.kind ~= "gantry" and sp.kind ~= "building" then
        if math.abs(playerX - sp.off) < 0.28 then
          speed = math.min(speed, HIT_STOP_SPEED)
          playerX = clamp(playerX, -1.05, 1.05)
          hitFlashT = 8
          break
        end
      end
    end
  end

  -- Hard world boundary clamp
  playerX = clamp(playerX, -2.1, 2.1)

  -- Advance Z
  playerZ = playerZ + speed * DT
  if playerZ >= trackLen then
    playerZ = playerZ - trackLen
    local thisLap = raceTime - lapStartTime
    lapStartTime = raceTime
    if (not bestLapTime) or thisLap < bestLapTime then
      bestLapTime = thisLap
    end
    lap = lap + 1
    if lap > TOTAL_LAPS then
      finished = true
      lap = TOTAL_LAPS
      showBanner(ordinal(position) .. " PLACE!", C_CYAN, 180)
    elseif lap == TOTAL_LAPS then
      showBanner("FINAL LAP!", C_MAGENTA, 65)
    else
      showBanner(string.format("LAP %d/%d", lap, TOTAL_LAPS), C_YELL, 55)
    end
  elseif prevZ > trackLen * 0.75 and playerZ < trackLen * 0.25 then
    -- Safety wrap guard
    lap = lap + 1
  end

  totalDist = (lap - 1) * trackLen + playerZ
  local curSeg = getSegAtZ(playerZ)
  playerY = curSeg.y
  skyOffset = skyOffset + curSeg.curve * (speed / MAX_SPEED) * 0.45
  wheelPhase = wheelPhase + (speed / MAX_SPEED) * 0.9

  -- Rival AI + car-to-car bump
  updateRivals(true)
  if not ghostMode then
    for i = 1, #rivals do
      local r = rivals[i]
      local dz = r.z - playerZ
      if dz > trackLen * 0.5 then dz = dz - trackLen end
      if dz < -trackLen * 0.5 then dz = dz + trackLen end
      if math.abs(dz) < 160 and math.abs(r.x - playerX) < 0.34 then
        speed = math.max(HIT_STOP_SPEED, speed * 0.72)
        playerX = playerX + ((playerX < r.x) and -0.18 or 0.18)
        hitFlashT = 7
      end
    end
  end

  updatePosition()
end

-- ── Rendering ─────────────────────────────────────────────────────────────────
local function renderSky()
  local bandH = math.ceil(HORIZON_Y / #SKY_BANDS)
  for i = 1, #SKY_BANDS do
    clipRect(0, (i - 1) * bandH, W, bandH, SKY_BANDS[i])
  end

  -- OutRun / Synthwave striped sun
  local sunX = HALF_W - math.floor((skyOffset * 4) % 90) + 45
  local sunY = HORIZON_Y - 12
  local sunR = 30
  drawCircleClip(sunX, sunY, sunR, C_SUN_BOT)
  drawCircleClip(sunX, sunY - 4, sunR - 5, C_SUN_MID)
  drawCircleClip(sunX, sunY - 8, sunR - 11, C_SUN_TOP)
  -- Classic sun scanline cuts
  for s = 0, 3 do
    local cy = sunY - 2 + s * 6
    clipRect(sunX - sunR, cy, sunR * 2, 2, SKY_BANDS[#SKY_BANDS])
  end

  -- Parallax skyline: Far layer
  local segN = #SKYLINE_FAR
  local segW = math.ceil(W / 12) + 2
  local offFar = (skyOffset * 0.45) % segN
  local baseF = math.floor(offFar)
  local fracF = offFar - baseF
  for s = -1, 13 do
    local idx = ((baseF + s) % segN) + 1
    local h = SKYLINE_FAR[idx]
    local sx = math.floor((s - fracF) * (W / 12))
    clipRect(sx, HORIZON_Y - h, segW, h, C_CITY_FAR)
    if h >= 34 then
      clipRect(sx + 6, HORIZON_Y - h + 7, 3, 4, C_WIN_MAG)
      clipRect(sx + 14, HORIZON_Y - h + 14, 3, 4, C_WIN_CYAN)
    end
  end

  -- Parallax skyline: Near layer
  local offNear = (skyOffset * 1.0) % segN
  local baseN = math.floor(offNear)
  local fracN = offNear - baseN
  for s = -1, 13 do
    local idx = ((baseN + s) % segN) + 1
    local h = SKYLINE_NEAR[idx]
    local sx = math.floor((s - fracN) * (W / 12))
    clipRect(sx, HORIZON_Y - h, segW, h, C_CITY_NR)
    if h >= 20 then
      clipRect(sx + 4, HORIZON_Y - h + 5, 3, 3, C_WIN_YELL)
      clipRect(sx + 12, HORIZON_Y - h + 10, 3, 3, C_WIN_CYAN)
    end
  end

  -- Horizon fog base fill
  clipRect(0, HORIZON_Y, W, VIEW_H - HORIZON_Y, C_FOG_GLOW)
end

local function drawScenerySprite(sp, segX, segY, segW, scale, maxY, sh)
  local kind = sp.kind
  if kind == "gantry" then
    local pillarW = math.max(3, math.floor(segW * 0.08))
    local archH = math.max(6, math.floor(segW * 0.58))
    local beamH = math.max(4, math.floor(archH * 0.22))
    local lx = segX - segW - pillarW
    local rx = segX + segW
    clipRectY(lx, segY - archH, pillarW, archH, sh.pole, maxY)
    clipRectY(rx, segY - archH, pillarW, archH, sh.pole, maxY)
    clipRectY(lx, segY - archH, (rx - lx) + pillarW, beamH, C_BLACK, maxY)
    clipRectY(lx + 2, segY - archH + 2, (rx - lx) + pillarW - 4, math.max(1, beamH - 4), C_CYAN, maxY)
    -- Checkered strip under gantry
    local sqW = math.max(3, math.floor((segW * 2) / 10))
    for c = 0, 9 do
      local col = (c % 2 == 0) and C_WHITE or C_BLACK
      clipRectY(segX - segW + c * sqW, segY - archH + beamH, sqW, math.max(2, math.floor(beamH * 0.6)), col, maxY)
    end
    return
  end

  local sx = segX + math.floor(sp.off * segW)
  if kind == "lamp" then
    local h = math.max(4, math.floor(scale * 1150 * HALF_VH))
    local pw = math.max(1, math.floor(scale * 45 * HALF_W))
    local armDir = (sp.off < 0) and 1 or -1
    local armW = math.max(3, math.floor(scale * 220 * HALF_W))
    local topY = segY - h
    clipRectY(sx - pw * 0.5, topY, pw, h, sh.pole, maxY)
    if armDir > 0 then
      clipRectY(sx, topY, armW, math.max(1, pw), sh.pole, maxY)
      clipRectY(sx + armW - 2, topY + 1, math.max(2, pw * 2), math.max(2, pw * 2), sp.col, maxY)
    else
      clipRectY(sx - armW, topY, armW, math.max(1, pw), sh.pole, maxY)
      clipRectY(sx - armW - 1, topY + 1, math.max(2, pw * 2), math.max(2, pw * 2), sp.col, maxY)
    end
  elseif kind == "billboard" then
    local bw = math.max(6, math.floor(scale * 620 * HALF_W))
    local bh = math.max(4, math.floor(scale * 360 * HALF_VH))
    local poleH = math.max(3, math.floor(scale * 480 * HALF_VH))
    local bx = sx - math.floor(bw * 0.5)
    local by = segY - poleH - bh
    clipRectY(sx - math.floor(bw * 0.25), segY - poleH, math.max(1, math.floor(bw * 0.12)), poleH, sh.pole, maxY)
    clipRectY(sx + math.floor(bw * 0.15), segY - poleH, math.max(1, math.floor(bw * 0.12)), poleH, sh.pole, maxY)
    clipRectY(bx, by, bw, bh, C_BLACK, maxY)
    clipRectY(bx + 1, by + 1, bw - 2, math.max(1, bh - 2), sp.col, maxY)
    clipRectY(bx + 3, by + math.floor(bh * 0.35), math.max(1, bw - 6), math.max(1, math.floor(bh * 0.28)), C_WHITE, maxY)
  elseif kind == "building" then
    local bw = math.max(6, math.floor(scale * 1100 * HALF_W))
    local bh = math.max(10, math.floor(scale * 2200 * HALF_VH))
    local bx = sx - math.floor(bw * 0.5)
    local by = segY - bh
    clipRectY(bx, by, bw, bh, sh.bldg, maxY)
    if bw >= 12 and bh >= 20 then
      local ws = math.max(2, math.floor(bw * 0.16))
      clipRectY(bx + math.floor(bw * 0.2), by + math.floor(bh * 0.15), ws, ws, sh.win, maxY)
      clipRectY(bx + math.floor(bw * 0.6), by + math.floor(bh * 0.25), ws, ws, sh.win, maxY)
      clipRectY(bx + math.floor(bw * 0.2), by + math.floor(bh * 0.45), ws, ws, sp.col, maxY)
      clipRectY(bx + math.floor(bw * 0.6), by + math.floor(bh * 0.55), ws, ws, sh.win, maxY)
    end
  elseif kind == "pylon" then
    local pw = math.max(2, math.floor(scale * 140 * HALF_W))
    local ph = math.max(4, math.floor(scale * 380 * HALF_VH))
    clipRectY(sx - pw * 0.5, segY - ph, pw, ph, sh.pole, maxY)
    clipRectY(sx - pw * 0.5, segY - ph, pw, math.max(2, math.floor(ph * 0.45)), sp.col, maxY)
  end
end

local function drawRivalCar(r, segX, segY, segW, scale, maxY)
  local cw = math.floor(scale * 620 * HALF_W)
  if cw < 6 then return end
  local ch = math.max(4, math.floor(cw * 0.58))
  local cx = segX + math.floor(r.x * segW)
  local x0 = cx - math.floor(cw * 0.5)
  local y0 = segY - ch

  -- Ground shadow
  clipRectY(x0 - 2, segY - 2, cw + 4, 3, C_SHADOW, maxY)
  -- Wheels
  local ww = math.max(2, math.floor(cw * 0.18))
  local wh = math.max(2, math.floor(ch * 0.34))
  clipRectY(x0, segY - wh, ww, wh, C_TIRE, maxY)
  clipRectY(x0 + cw - ww, segY - wh, ww, wh, C_TIRE, maxY)
  -- Body shell
  clipRectY(x0, y0 + math.floor(ch * 0.32), cw, math.floor(ch * 0.56), r.body, maxY)
  clipRectY(x0, y0 + math.floor(ch * 0.72), cw, math.max(1, math.floor(ch * 0.18)), r.dark, maxY)
  -- Cabin & windshield
  local rw = math.floor(cw * 0.66)
  local rx = cx - math.floor(rw * 0.5)
  clipRectY(rx, y0, rw, math.floor(ch * 0.38), C_DKGRAY, maxY)
  clipRectY(rx + 2, y0 + 2, math.max(1, rw - 4), math.max(1, math.floor(ch * 0.24)), r.hi, maxY)
  -- Tail lights
  local tw = math.max(2, math.floor(cw * 0.22))
  local th = math.max(1, math.floor(ch * 0.14))
  local ty = y0 + math.floor(ch * 0.48)
  clipRectY(x0 + 2, ty, tw, th, C_RED, maxY)
  clipRectY(x0 + cw - tw - 2, ty, tw, th, C_RED, maxY)
end

local function renderRoadAndEntities()
  -- Bucket rivals by their current segment index (zero allocation)
  for k in pairs(rivalBuckets) do rivalBuckets[k] = nil end
  for i = 1, #rivals do
    local r = rivals[i]
    local rIdx = (math.floor(r.z / SEG_LEN) % numSegs) + 1
    local b = rivalBuckets[rIdx]
    if b then
      b[#b + 1] = r
    else
      rivalBuckets[rIdx] = { r }
    end
  end

  local baseIdx = math.floor(playerZ / SEG_LEN) % numSegs
  local basePct = (playerZ % SEG_LEN) / SEG_LEN
  local baseSeg = segments[baseIdx + 1]
  local camH = firstPerson and CAM_H_1ST or CAM_H_3RD
  local zOff = firstPerson and Z_OFF_1ST or Z_OFF_3RD
  local camXBase = playerX * ROAD_HALF_W
  local camY = playerY + camH

  local x = 0.0
  local dx = -(baseSeg.curve * basePct)
  local maxY = VIEW_H
  local visCount = 0

  -- Forward pass: project & compute hill occlusion
  for n = 0, DRAW_DIST - 1 do
    local sIdx = ((baseIdx + n) % numSegs) + 1
    local seg = segments[sIdx]
    local relZ = (n * SEG_LEN) + zOff - (basePct * SEG_LEN)
    if relZ < 100 then relZ = 100 end
    local scale = CAM_DEPTH / relZ
    local sx = HALF_W + math.floor(scale * (0 - x - camXBase) * HALF_W)
    local sy = HORIZON_Y - math.floor(scale * (seg.y - camY) * HALF_VH)
    local sw = math.floor(scale * ROAD_HALF_W * HALF_W)

    x = x + dx
    dx = dx + seg.curve

    if sy < maxY then
      visCount = visCount + 1
      local p = projSegs[visCount]
      p.seg = seg
      p.sx = sx
      p.sy = sy
      p.sw = sw
      p.scale = scale
      p.clipY = maxY
      p.fog = clamp(math.floor((n / DRAW_DIST) * (FOG_BUCKETS - 1)) + 1, 1, FOG_BUCKETS)
      maxY = sy
    end
  end

  -- Backward painter's pass: far -> near
  for i = visCount, 1, -1 do
    local p = projSegs[i]
    local seg = p.seg
    local yTop = p.sy
    local yBot = p.clipY
    local h = yBot - yTop
    if h > 0 then
      local sh = (seg.stripe == 1) and SHADES_LIGHT[p.fog] or SHADES_DARK[p.fog]
      -- Grass strip (full width)
      clipRect(0, yTop, W, h, sh.grass)

      -- Rumble strips
      local rumbleW = math.floor(p.sw * 1.18)
      clipRect(p.sx - rumbleW, yTop, rumbleW * 2, h, sh.rumble)

      -- Road asphalt strip
      clipRect(p.sx - p.sw, yTop, p.sw * 2, h, sh.road)

      -- Subtle neon edge accents (close half of road)
      if p.fog <= 9 then
        local ew = math.max(1, math.floor(p.sw * 0.03))
        clipRect(p.sx - p.sw, yTop, ew, h, sh.edge)
        clipRect(p.sx + p.sw - ew, yTop, ew, h, sh.edge)
      end

      -- Dashed 3-lane highway markers
      if seg.stripe == 1 and p.sw >= 18 then
        local lw = math.max(1, math.floor(p.sw * 0.04))
        local lOff = math.floor(p.sw * 0.34)
        clipRect(p.sx - lOff - math.floor(lw * 0.5), yTop, lw, h, sh.lane)
        clipRect(p.sx + lOff - math.floor(lw * 0.5), yTop, lw, h, sh.lane)
      end
    end

    -- Roadside scenery anchored to this segment (hill-clipped)
    if seg.sprites then
      local sh = (seg.stripe == 1) and SHADES_LIGHT[p.fog] or SHADES_DARK[p.fog]
      for s = 1, #seg.sprites do
        drawScenerySprite(seg.sprites[s], p.sx, p.sy, p.sw, p.scale, p.clipY, sh)
      end
    end

    -- Rival cars on this segment
    local rb = rivalBuckets[seg.idx]
    if rb then
      for r = 1, #rb do
        drawRivalCar(rb[r], p.sx, p.sy, p.sw, p.scale, p.clipY)
      end
    end
  end
end

local function renderFirstPerson(paint, bounce)
  local steerShift = math.floor(stickSteer * 12)
  local hy = VIEW_H - 38 + bounce

  -- Sweeping hood nose visible over dash
  local hoodW = 240
  local hx = HALF_W - math.floor(hoodW * 0.5) + math.floor(steerShift * 0.35)
  clipRect(hx + 22, hy - 14, hoodW - 44, 16, paint.dark)
  clipRect(hx + 26, hy - 13, hoodW - 52, 10, paint.body)
  clipRect(hx + 40, hy - 13, hoodW - 80, 3, paint.hi)
  -- Center racing stripe
  clipRect(HALF_W - 8 + math.floor(steerShift * 0.35), hy - 13, 16, 13, paint.wing)

  -- Dashboard cowling
  clipRect(0, VIEW_H - 26 + bounce, W, 28, C_BLACK)
  clipRect(0, VIEW_H - 26 + bounce, W, 3, C_DKGRAY)
  -- Subtle nitro / RPM accent bar across dash
  local dashRpm = clamp(math.floor((speed / MAX_SPEED) * 140), 0, 140)
  clipRect(HALF_W - 70, VIEW_H - 20 + bounce, 140, 4, C_BAR_BG)
  clipRect(HALF_W - 70, VIEW_H - 20 + bounce, dashRpm, 4, nitroActive and C_CYAN or C_MAGENTA)

  -- Windshield A-pillars
  for i = 0, 5 do
    local py = VIEW_H - 26 - i * 16
    local pw = 10 + i * 2
    clipRect(0, py, pw, 16, C_BLACK)
    clipRect(W - pw, py, pw, 16, C_BLACK)
  end

  -- Compact steering wheel rim at bottom-center
  local wx = HALF_W + steerShift
  local wy = VIEW_H - 8 + bounce
  clipRect(wx - 44, wy - 10, 88, 6, C_DKGRAY)
  clipRect(wx - 48, wy - 6, 14, 12, C_DKGRAY)
  clipRect(wx + 34, wy - 6, 14, 12, C_DKGRAY)
  clipRect(wx - 8, wy - 10, 16, 4, C_RED)
end

local function renderPlayerCar()
  local paint = CAR_PAINTS[paintIdx]
  local bounce = 0
  if speed > 800 then
    if offRoad then
      bounce = ((gameTick % 4) < 2) and -2 or 2
    elseif nitroActive then
      bounce = ((gameTick % 2) == 0) and -1 or 1
    else
      bounce = math.floor(math.sin(wheelPhase * 1.4) * 1)
    end
  end

  -- Speed lines during nitro (both views)
  if nitroActive and speed > 4000 then
    for i = 0, 5 do
      local ly = 24 + ((gameTick * 23 + i * 41) % (VIEW_H - 40))
      local lw = 18 + (i % 3) * 14
      if i % 2 == 0 then
        drawLineClip(0, ly, lw, ly + 8, C_CYAN)
      else
        drawLineClip(W - 1, ly, W - 1 - lw, ly + 8, C_MAGENTA)
      end
    end
  end

  if firstPerson then
    renderFirstPerson(paint, bounce)
    return
  end

  local steerShift = math.floor(stickSteer * 10)
  local cx = HALF_W + steerShift
  local by = VIEW_H - 12 + bounce
  local cw = 76
  local x0 = cx - math.floor(cw * 0.5)

  -- Car shadow
  clipRect(x0 - 6, by - 2, cw + 12, 8, C_SHADOW)

  -- Wide rear tires
  clipRect(x0 - 4, by - 20, 14, 22, C_TIRE)
  clipRect(x0 + cw - 10, by - 20, 14, 22, C_TIRE)
  -- Tire tread wobble
  local treadY = by - 16 + (math.floor(wheelPhase) % 3) * 3
  clipRect(x0 - 4, treadY, 14, 2, C_DKGRAY)
  clipRect(x0 + cw - 10, treadY, 14, 2, C_DKGRAY)

  -- Lower bumper / diffuser
  clipRect(x0 + 2, by - 12, cw - 4, 10, C_BLACK)
  clipRect(x0 + 18, by - 8, cw - 36, 4, C_DKGRAY)

  -- Main body shell
  clipRect(x0, by - 32, cw, 22, paint.body)
  clipRect(x0, by - 16, cw, 6, paint.dark)
  -- Top specular highlight
  clipRect(x0 + 6, by - 32, cw - 12, 3, paint.hi)

  -- Cockpit / rear window
  clipRect(x0 + 12, by - 46, cw - 24, 16, C_DKGRAY)
  clipRect(x0 + 16, by - 43, cw - 32, 10, C_GLASS)
  clipRect(x0 + 18, by - 43, 14, 4, C_GLASS_HI)

  -- Rear wing / spoiler
  clipRect(x0 + 6, by - 36, 4, 10, paint.dark)
  clipRect(x0 + cw - 10, by - 36, 4, 10, paint.dark)
  clipRect(x0 - 2, by - 38, cw + 4, 5, paint.wing)

  -- Tail lights (brighter + wider glow when braking)
  local tlCol = braking and C_WHITE or C_RED
  local tlOut = C_RED
  clipRect(x0 + 4, by - 26, 16, 6, tlOut)
  clipRect(x0 + cw - 20, by - 26, 16, 6, tlOut)
  if braking then
    clipRect(x0 + 6, by - 25, 12, 4, tlCol)
    clipRect(x0 + cw - 18, by - 25, 12, 4, tlCol)
  else
    clipRect(x0 + 6, by - 25, 6, 4, C_ORANGE)
    clipRect(x0 + cw - 12, by - 25, 6, 4, C_ORANGE)
  end

  -- Twin exhaust pipes
  clipRect(x0 + 16, by - 10, 8, 5, C_GRAY)
  clipRect(x0 + cw - 24, by - 10, 8, 5, C_GRAY)

  -- Nitro exhaust flames
  if nitroActive and speed > 1000 then
    local fLen = 8 + ((gameTick * 3) % 8)
    drawCircleClip(x0 + 20, by - 5 + math.floor(fLen * 0.4), math.floor(fLen * 0.55), C_CYAN)
    drawCircleClip(x0 + cw - 20, by - 5 + math.floor(fLen * 0.4), math.floor(fLen * 0.55), C_CYAN)
    drawCircleClip(x0 + 20, by - 6, 4, C_WHITE)
    drawCircleClip(x0 + cw - 20, by - 6, 4, C_WHITE)
  end
end

local function renderHUD()
  hudRect(0, HUD_Y, W, HUD_H, C_HUD_BG)
  hudRect(0, HUD_Y, W, 2, C_HUD_LINE)

  -- Left: Speed & Gear & Position
  local kmh = math.floor(speed * 0.024)
  local gear = clamp(math.floor(kmh / 52) + 1, 1, 6)
  setCol(nitroActive and C_CYAN or C_WHITE)
  lcd.drawText(10, HUD_Y + 6, string.format("%3d", kmh), DBLSIZE + CUSTOM_COLOR)
  setCol(C_GRAY)
  lcd.drawText(72, HUD_Y + 20, "KM/H", SMLSIZE + CUSTOM_COLOR)
  setCol(C_MAGENTA)
  lcd.drawText(10, HUD_Y + 38, string.format("GEAR %d", gear), SMLSIZE + CUSTOM_COLOR)

  local posCol = (position == 1) and C_YELL or ((position == 2) and C_CYAN or C_WHITE)
  setCol(posCol)
  lcd.drawText(112, HUD_Y + 10, ordinal(position), MIDSIZE + CUSTOM_COLOR)
  setCol(C_GRAY)
  lcd.drawText(114, HUD_Y + 38, string.format("/ %d", #rivals + 1), SMLSIZE + CUSTOM_COLOR)

  -- Middle: Lap, Timer, Nitro bar
  local mx = 178
  setCol(C_WHITE)
  lcd.drawText(mx, HUD_Y + 6, string.format("LAP %d/%d", lap, TOTAL_LAPS), SMLSIZE + CUSTOM_COLOR)
  setCol(C_YELL)
  lcd.drawText(mx + 64, HUD_Y + 6, formatTime(raceTime), SMLSIZE + CUSTOM_COLOR)

  hudRect(mx, HUD_Y + 24, 130, 10, C_BAR_BG)
  local nFill = math.floor(130 * (ghostMode and 1 or (nitro / 100)))
  local nCol = ghostMode and C_YELL or (nitroActive and C_MAGENTA or C_CYAN)
  hudRect(mx, HUD_Y + 24, nFill, 10, nCol)
  setCol(ghostMode and C_YELL or C_CYAN)
  lcd.drawText(mx, HUD_Y + 38, ghostMode and "GHOST MODE" or "NITRO [SF]", SMLSIZE + CUSTOM_COLOR)

  -- Right: Lap Progress Tracker with Rival Blips
  local rx = 326
  local rw = W - rx - 10
  setCol(C_GRAY)
  lcd.drawText(rx, HUD_Y + 6, "RACE PROGRESS", SMLSIZE + CUSTOM_COLOR)
  hudRect(rx, HUD_Y + 24, rw, 10, C_BAR_BG)
  setCol(C_HUD_LINE)
  lcd.drawRectangle(rx, HUD_Y + 24, rw, 10, CUSTOM_COLOR)

  local totalRaceDist = trackLen * TOTAL_LAPS
  -- Rival blips
  for i = 1, #rivals do
    local p = clamp(rivals[i].dist / totalRaceDist, 0, 1)
    local bx = rx + math.floor(p * (rw - 4))
    hudRect(bx, HUD_Y + 25, 4, 8, rivals[i].body)
  end
  -- Player blip
  local pp = clamp(totalDist / totalRaceDist, 0, 1)
  local pbx = rx + math.floor(pp * (rw - 6))
  hudRect(pbx, HUD_Y + 22, 6, 14, C_WHITE)

  -- Lap tick marks
  for l = 1, TOTAL_LAPS - 1 do
    local tx = rx + math.floor((l / TOTAL_LAPS) * rw)
    hudRect(tx, HUD_Y + 24, 1, 10, C_GRAY)
  end

  if bestLapTime then
    setCol(C_GREEN)
    lcd.drawText(rx, HUD_Y + 38, "BEST " .. formatTime(bestLapTime), SMLSIZE + CUSTOM_COLOR)
  else
    setCol(C_CYAN)
    lcd.drawText(rx, HUD_Y + 38, firstPerson and "1ST CAM [SA]" or "3RD CAM [SA]", SMLSIZE + CUSTOM_COLOR)
  end
end

local function renderOverlays()
  -- Fast border flash on hit / nitro
  if hitFlashT > 0 then
    clipRect(0, 0, W, 6, C_RED)
    clipRect(0, VIEW_H - 6, W, 6, C_RED)
    clipRect(0, 0, 6, VIEW_H, C_RED)
    clipRect(W - 6, 0, 6, VIEW_H, C_RED)
  elseif nitroActive then
    clipRect(0, 0, W, 3, C_CYAN)
    clipRect(0, 0, 3, VIEW_H, C_MAGENTA)
    clipRect(W - 3, 0, 3, VIEW_H, C_MAGENTA)
  end

  if bannerT > 0 then
    setCol(bannerCol)
    lcd.drawText(HALF_W, 24, bannerText, CENTER + DBLSIZE + CUSTOM_COLOR)
  end

  setCol(C_WHITE)
  lcd.drawText(W - 4, 2, string.format("%d FPS", fpsVal), RIGHT + SMLSIZE + CUSTOM_COLOR)
end

local function renderSplash()
  lastCol = -1
  hudRect(0, 0, W, H, C_BLACK)

  -- Decorative synthwave horizon lines
  local hy = math.floor(H * 0.62)
  hudRect(0, hy, W, 2, C_MAGENTA)
  for i = 1, 6 do
    local gy = hy + i * i * 3
    if gy < H then
      hudRect(0, gy, W, 1, C_PURPLE)
    end
  end

  -- Glowing sun behind title
  setCol(C_SUN_BOT)
  lcd.drawFilledCircle(HALF_W, hy - 18, 42, CUSTOM_COLOR)
  setCol(C_SUN_MID)
  lcd.drawFilledCircle(HALF_W, hy - 22, 34, CUSTOM_COLOR)
  setCol(C_SUN_TOP)
  lcd.drawFilledCircle(HALF_W, hy - 26, 24, CUSTOM_COLOR)
  for s = 0, 3 do
    hudRect(HALF_W - 44, hy - 28 + s * 6, 88, 2, C_BLACK)
  end
  hudRect(HALF_W - 46, hy - 18, 92, 24, C_BLACK)
  hudRect(0, hy, W, 2, C_MAGENTA)

  setCol(C_CYAN)
  lcd.drawText(HALF_W, math.floor(H * 0.20), "NFS-HELIUM", CENTER + DBLSIZE + CUSTOM_COLOR)
  setCol(C_MAGENTA)
  lcd.drawText(HALF_W, math.floor(H * 0.36), "NEED FOR STICK", CENTER + MIDSIZE + CUSTOM_COLOR)
  setCol(C_GRAY)
  lcd.drawText(HALF_W, math.floor(H * 0.72), "CH1 STEER  |  CH2 GAS/BRAKE  |  SF NITRO", CENTER + SMLSIZE + CUSTOM_COLOR)
  if (splashT % 36) < 22 then
    setCol(C_YELL)
    lcd.drawText(HALF_W, math.floor(H * 0.84), "MOVE STICK OR FLIP SF TO RACE", CENTER + SMLSIZE + CUSTOM_COLOR)
  end
end

local function renderFinish()
  local bw, bh = 250, 108
  local bx = HALF_W - math.floor(bw * 0.5)
  local by = math.floor(VIEW_H * 0.20)
  clipRect(bx, by, bw, bh, C_BLACK)
  setCol(C_CYAN)
  lcd.drawRectangle(bx, by, bw, bh, CUSTOM_COLOR)
  lcd.drawText(HALF_W, by + 10, "FINISH!  " .. ordinal(position), CENTER + DBLSIZE + CUSTOM_COLOR)
  setCol(C_WHITE)
  lcd.drawText(HALF_W, by + 46, "TIME  " .. formatTime(raceTime), CENTER + SMLSIZE + CUSTOM_COLOR)
  setCol(C_GREEN)
  local bestStr = bestLapTime and formatTime(bestLapTime) or "--:--.-"
  lcd.drawText(HALF_W, by + 64, "BEST  " .. bestStr, CENTER + SMLSIZE + CUSTOM_COLOR)
  setCol(C_YELL)
  lcd.drawText(HALF_W, by + 84, "FLIP SF TO RESTART", CENTER + SMLSIZE + CUSTOM_COLOR)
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
    if math.abs(stickSteer) > 0 or math.abs(stickThrottle) > 0 or sfPressed or splashT > 180 then
      inSplash = false
    end
    renderSplash()
    return 0
  end

  if finished and sfPressed then
    resetRace()
  else
    updateSimulation()
  end

  lastCol = -1
  renderSky()
  renderRoadAndEntities()
  renderPlayerCar()
  renderHUD()
  renderOverlays()
  if finished then renderFinish() end

  return 0
end

return { init = init, run = run }
