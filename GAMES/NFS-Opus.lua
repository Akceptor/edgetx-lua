-- TNS|NFS-Opus|TNE
-- NFSU - Need For Stick: neon night street race for EdgeTX (480x320 / Color LCD)
-- Segment-based pseudo-3D road (OutRun style), 3 laps against 5 rivals.
--
-- Controls:
--   Right stick X (ch1) : Steer (proportional)
--   Right stick Y (ch2) : Up = gas, down = brake (proportional)
--   Throttle stick (ch3): Upper half acts as gas when ch2 is centered
--   SF switch           : Nitro (hold). Restart after the finish (also Enter key)
--   SD switch           : Ghost mode (no collisions)
--   SA flip / +/-       : Toggle chase cam / hood cam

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
local HORIZON_Y = math.floor(VIEW_H * 0.44)

local floor, min, max, abs = math.floor, math.min, math.max, math.abs

local C = {}

-- Projection
local DRAW_DIST = 72
local CAM_DEPTH = 0.84
local ROAD_W = 5.5
local CAM_H_CHASE = 3.4
local CAM_H_HOOD = 1.5
local CAM_BACK_CHASE = 5.0
local CAM_BACK_HOOD = 0.8
local YK = VIEW_H * 0.9
local WK = HALF_W
local CAR_W = 2.2

-- Gameplay tuning (all speeds in track segments per frame)
local N_LAPS = 3
local N_RIVALS = 5
local MAX_SPEED = 0.75
local NITRO_MULT = 1.25
local ACCEL = 0.0115
local BRAKE_DEC = 0.024
local COAST_DEC = 0.0035
local OFF_MAX = 0.28
local STEER_RATE = 0.11
local CF_K = 6.0
local SKY_K = 180

-- ── Colors ────────────────────────────────────────────────────────────────────
C.BLACK    = lcd.RGB(0, 0, 0)
C.WHITE    = lcd.RGB(255, 255, 255)
C.GRAY     = lcd.RGB(130, 130, 145)
C.RED      = lcd.RGB(230, 40, 60)
C.ORANGE   = lcd.RGB(255, 140, 20)
C.YELL     = lcd.RGB(255, 225, 70)
C.GREEN    = lcd.RGB(50, 220, 100)
C.CYAN     = lcd.RGB(40, 235, 255)
C.PINK     = lcd.RGB(255, 60, 190)
C.BLUE     = lcd.RGB(40, 120, 255)

C.HUD_BG   = lcd.RGB(14, 12, 24)
C.HUD_LINE = lcd.RGB(90, 60, 140)
C.BAR_BG   = lcd.RGB(36, 32, 52)
C.MM_BG    = lcd.RGB(10, 10, 20)
C.MM_TRACK = lcd.RGB(110, 100, 160)

C.MOON     = lcd.RGB(240, 236, 214)
C.MOON_DK  = lcd.RGB(206, 200, 184)
C.HAZE     = lcd.RGB(74, 26, 96)
C.SKY_FAR  = lcd.RGB(34, 18, 60)
C.SKY_NEAR = lcd.RGB(22, 12, 40)
local WIN_COLS   = { lcd.RGB(255, 205, 90), lcd.RGB(90, 225, 255), lcd.RGB(255, 100, 200) }

C.POLE     = lcd.RGB(70, 70, 90)
C.BILL_BG  = lcd.RGB(12, 8, 24)
C.BLD_COLS = { lcd.RGB(30, 22, 52), lcd.RGB(24, 28, 56), lcd.RGB(38, 20, 46) }
C.TRUNK    = lcd.RGB(86, 56, 32)
C.PALM_A   = lcd.RGB(24, 120, 70)
C.PALM_B   = lcd.RGB(40, 160, 90)

C.TIRE     = lcd.RGB(10, 10, 14)
C.GLASS    = lcd.RGB(18, 26, 46)
C.TAIL     = lcd.RGB(150, 16, 24)
C.TAIL_HI  = lcd.RGB(255, 50, 50)
C.PLATE    = lcd.RGB(230, 230, 210)
C.FLAME    = lcd.RGB(60, 150, 255)
C.FLAME_HI = lcd.RGB(200, 240, 255)
C.STREAK   = lcd.RGB(170, 190, 255)

local FOG = { 44, 18, 64 }
local FOG_LV = 6
local FOG_T = { 0.0, 0.14, 0.30, 0.48, 0.66, 0.82 }

local function mixc(r, g, b, t)
  return lcd.RGB(floor(r + (FOG[1] - r) * t), floor(g + (FOG[2] - g) * t), floor(b + (FOG[3] - b) * t))
end

local function shades(r, g, b)
  local a = {}
  for i = 1, FOG_LV do a[i] = mixc(r, g, b, FOG_T[i]) end
  return a
end

local GRASS_A = shades(18, 46, 54)
local GRASS_B = shades(13, 36, 46)
local ROAD_A  = shades(66, 66, 84)
local ROAD_B  = shades(54, 54, 70)
local RUM_R   = shades(215, 30, 62)
local RUM_W   = shades(228, 228, 238)
local LANE    = shades(240, 230, 120)
local GROUND_BASE = mixc(18, 46, 54, 0.7)

local SKY_BANDS = {
  lcd.RGB(8, 4, 28),
  lcd.RGB(18, 8, 48),
  lcd.RGB(34, 12, 70),
  lcd.RGB(60, 18, 88),
  lcd.RGB(98, 26, 104),
}

local function palette(r, g, b, gr, gg, gb)
  return {
    body = lcd.RGB(r, g, b),
    dark = lcd.RGB(floor(r * 0.55), floor(g * 0.55), floor(b * 0.55)),
    roof = lcd.RGB(floor(r * 0.78), floor(g * 0.78), floor(b * 0.78)),
    glow = lcd.RGB(gr, gg, gb),
  }
end

local PAL_PLAYER = palette(36, 120, 255, 0, 255, 240)
local RIVAL_PALS = {
  palette(225, 30, 60, 255, 0, 160),
  palette(255, 140, 20, 255, 230, 40),
  palette(40, 205, 90, 160, 255, 40),
  palette(150, 70, 230, 190, 90, 255),
  palette(250, 220, 40, 255, 120, 20),
}
local RIVAL_TOP = { 0.84, 0.88, 0.91, 0.94, 0.97 }

-- ── Color-cached Drawing Helpers ──────────────────────────────────────────────
local lastCol = -1
local function setCol(col)
  if col ~= lastCol then
    lcd.setColor(CUSTOM_COLOR, col)
    lastCol = col
  end
end

local clipB = VIEW_H
local function clipRect(x, y, w, h, col)
  if w <= 0 or h <= 0 then return end
  x = floor(x)
  y = floor(y)
  w = floor(w)
  h = floor(h)
  if x < 0 then w = w + x; x = 0 end
  if y < 0 then h = h + y; y = 0 end
  if x + w > W then w = W - x end
  if y + h > clipB then h = clipB - y end
  if w <= 0 or h <= 0 then return end
  setCol(col)
  lcd.drawFilledRectangle(x, y, w, h, CUSTOM_COLOR)
end

local function hudRect(x, y, w, h, col)
  if w <= 0 or h <= 0 then return end
  setCol(col)
  lcd.drawFilledRectangle(floor(x), floor(y), floor(w), floor(h), CUSTOM_COLOR)
end

local function txt(x, y, s, flags, col)
  setCol(col)
  lcd.drawText(floor(x), floor(y), s, flags + CUSTOM_COLOR)
end

local SOLID_STYLE = rawget(_G, "SOLID") or 0
local lt0, lt1 = 0.0, 1.0
local function lbEdge(p, q)
  if p == 0 then return q >= 0 end
  local r = q / p
  if p < 0 then
    if r > lt1 then return false end
    if r > lt0 then lt0 = r end
  else
    if r < lt0 then return false end
    if r < lt1 then lt1 = r end
  end
  return true
end

local function drawLine3D(x1, y1, x2, y2, col)
  local dx = x2 - x1
  local dy = y2 - y1
  lt0, lt1 = 0.0, 1.0
  if not lbEdge(-dx, x1) then return end
  if not lbEdge(dx, (W - 1) - x1) then return end
  if not lbEdge(-dy, y1) then return end
  if not lbEdge(dy, (VIEW_H - 1) - y1) then return end
  setCol(col)
  lcd.drawLine(floor(x1 + lt0 * dx), floor(y1 + lt0 * dy), floor(x1 + lt1 * dx), floor(y1 + lt1 * dy), SOLID_STYLE, CUSTOM_COLOR)
end

local function drawCircleClip(cx, cy, r, col)
  if r < 1 then return end
  if cx + r < 0 or cx - r >= W or cy + r < 0 or cy - r >= VIEW_H then return end
  if cy + r >= VIEW_H then
    clipRect(cx - r, cy - r, r * 2, r * 2, col)
    return
  end
  setCol(col)
  lcd.drawFilledCircle(floor(cx), floor(cy), floor(r), CUSTOM_COLOR)
end

-- ── Helpers ───────────────────────────────────────────────────────────────────
local DEAD = 45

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
  if abs(v) <= DEAD then return 0 end
  local sign = (v > 0) and 1 or -1
  local mag = (abs(v) - DEAD) / (1024 - DEAD)
  if mag > 1 then mag = 1 end
  return sign * mag
end

local function fmtTime(cs)
  if not cs then return "-:--.--" end
  cs = floor(cs)
  return string.format("%d:%02d.%02d", floor(cs / 6000), floor(cs / 100) % 60, cs % 100)
end

local lcgSeed = 12345
local function rnd(a, b)
  lcgSeed = (lcgSeed * 16807) % 2147483647
  return a + floor((lcgSeed / 2147483647) * (b - a + 1))
end

-- ── Track ─────────────────────────────────────────────────────────────────────
-- segCurve[k] for k in 0..N-1; segY[k] is road height at the start of segment k (segY[N] == 0).
local N = 0
local segCurve = {}
local segY = { [0] = 0 }
local spr = {}
local mmFx, mmFy = {}, {}
local mmPts = {}
local MM_SZ = 52
local MM_SAMPLES = 26

local K_LAMP, K_BILL, K_BUILD, K_TREE, K_CONE, K_GANTRY = 1, 2, 3, 4, 5, 6
local BILL_TEXT = { "NEED FOR STICK", "EDGETX", "SPEED" }

local function easeIn(a, b, p) return a + (b - a) * p * p end
local function easeInOut(a, b, p) return a + (b - a) * ((-math.cos(p * math.pi)) / 2 + 0.5) end

local function addRoad(enter, hold, leave, curve, hill)
  local startY = segY[N]
  local endY = startY + hill
  local total = enter + hold + leave
  for n = 0, total - 1 do
    local c
    if n < enter then
      c = easeIn(0, curve, n / enter)
    elseif n < enter + hold then
      c = curve
    else
      c = easeInOut(curve, 0, (n - enter - hold) / leave)
    end
    segCurve[N] = c
    segY[N + 1] = easeInOut(startY, endY, (n + 1) / total)
    N = N + 1
  end
end

local function addSpr(k, s)
  local l = spr[k]
  if not l then
    l = {}
    spr[k] = l
  end
  l[#l + 1] = s
end

local function buildSprites()
  addSpr(1, { kind = K_GANTRY, off = 0, hitT = 0 })
  for k = 4, N - 1 do
    local grp = floor(k / 10)
    if k % 10 == 5 then
      local side = (grp % 2 == 0) and 1 or -1
      addSpr(k, { kind = K_LAMP, off = side * 1.28, solid = true, hr = 0.3, hitT = 0,
                  col = (grp % 4 < 2) and C.PINK or C.CYAN })
    end
    if k % 7 == 3 then
      local side = (floor(k / 7) % 2 == 0) and -1 or 1
      local w = rnd(5, 9)
      local half = w / 2 / ROAD_W
      addSpr(k, { kind = K_BUILD, off = side * (2.3 + half + rnd(0, 10) / 10), solid = true,
                  hr = half + 0.2, hitT = 0, w = w, h = rnd(7, 16),
                  col = C.BLD_COLS[rnd(1, 3)], win = WIN_COLS[rnd(1, 3)],
                  neon = (rnd(0, 1) == 0) and C.PINK or C.CYAN })
    end
    if k % 9 == 4 then
      local side = (floor(k / 9) % 2 == 0) and 1 or -1
      addSpr(k, { kind = K_TREE, off = side * (1.7 + rnd(0, 6) / 10), solid = true, hr = 0.3, hitT = 0 })
    end
  end
  local bills = { 60, 230, 420, 610, 790 }
  for i = 1, #bills do
    local k = bills[i]
    if k < N then
      addSpr(k, { kind = K_BILL, off = ((i % 2 == 0) and -1 or 1) * 2.0, solid = true, hr = 0.75, hitT = 0,
                  txt = ((i - 1) % 3) + 1, col = (i % 2 == 0) and C.PINK or C.CYAN })
    end
  end
  local cones = { 95, 340, 505, 700 }
  for i = 1, #cones do
    for j = 0, 2 do
      local k = cones[i] + j
      if k < N then
        addSpr(k, { kind = K_CONE, off = ((i % 2 == 0) and -1 or 1) * (1.03 + j * 0.04), solid = true,
                    soft = true, hr = 0.26, hitT = 0 })
      end
    end
  end
end

local function buildMinimap()
  local sum = 0
  for k = 0, N - 1 do sum = sum + segCurve[k] end
  if abs(sum) < 1e-6 then sum = 1e-6 end
  local turn = (2 * math.pi) / sum
  local hd, x, y = 0, 0, 0
  local rx, ry = {}, {}
  for k = 0, N - 1 do
    rx[k], ry[k] = x, y
    hd = hd + segCurve[k] * turn
    x = x + math.cos(hd)
    y = y + math.sin(hd)
  end
  local minX, maxX, minY, maxY = 1e9, -1e9, 1e9, -1e9
  for k = 0, N - 1 do
    rx[k] = rx[k] - x * k / N
    ry[k] = ry[k] - y * k / N
    if rx[k] < minX then minX = rx[k] end
    if rx[k] > maxX then maxX = rx[k] end
    if ry[k] < minY then minY = ry[k] end
    if ry[k] > maxY then maxY = ry[k] end
  end
  local span = max(maxX - minX, maxY - minY, 1)
  local sc = (MM_SZ - 10) / span
  local offX = (MM_SZ - (maxX - minX) * sc) * 0.5
  local offY = (MM_SZ - (maxY - minY) * sc) * 0.5
  for k = 0, N - 1 do
    mmFx[k] = offX + (rx[k] - minX) * sc
    mmFy[k] = offY + (ry[k] - minY) * sc
  end
  for i = 0, MM_SAMPLES do
    local k = floor(i * N / MM_SAMPLES) % N
    mmPts[i * 2 + 1] = floor(mmFx[k])
    mmPts[i * 2 + 2] = floor(mmFy[k])
  end
end

local function buildTrack()
  N = 0
  segCurve = {}
  segY = { [0] = 0 }
  spr = {}
  addRoad(10, 40, 10, 0, 0)
  addRoad(20, 40, 20, 0.012, 0)
  addRoad(25, 30, 25, 0, 16)
  addRoad(25, 20, 25, -0.010, -16)
  addRoad(15, 10, 15, 0.014, 0)
  addRoad(15, 10, 15, -0.014, 0)
  addRoad(10, 40, 10, 0, 0)
  addRoad(20, 30, 20, -0.017, 0)
  addRoad(20, 20, 20, 0, -10)
  addRoad(20, 20, 20, 0, 10)
  addRoad(25, 40, 25, 0.007, 8)
  addRoad(20, 30, 20, -0.011, -8)
  addRoad(20, 40, 20, 0.017, 0)
  addRoad(20, 30, 20, 0, 0)
  while N % 6 ~= 0 do addRoad(1, 0, 0, 0, 0) end
  segY[N] = 0
  lcgSeed = 12345
  buildSprites()
  buildMinimap()
end

-- ── Skyline (two parallax layers) ─────────────────────────────────────────────
local SKY_P1, SKY_P2 = 640, 640
local sky1 = { x = {}, w = {}, h = {}, n = 0 }
local sky2 = { x = {}, w = {}, h = {}, n = 0, wx = {}, wy = {}, wc = {} }

local function buildSkyline()
  local x = 0
  local i = 0
  while x < SKY_P1 do
    i = i + 1
    local w = rnd(18, 46)
    sky1.x[i], sky1.w[i], sky1.h[i] = x, w, rnd(16, 46)
    x = x + w + rnd(0, 8)
  end
  sky1.n = i
  x, i = 0, 0
  while x < SKY_P2 do
    i = i + 1
    local w = rnd(26, 60)
    sky2.x[i], sky2.w[i], sky2.h[i] = x + 12, w, rnd(24, 72)
    sky2.wx[i] = rnd(3, max(4, w - 12))
    sky2.wy[i] = rnd(4, max(5, sky2.h[i] - 10))
    sky2.wc[i] = WIN_COLS[rnd(1, 3)]
    x = x + w + rnd(0, 14)
  end
  sky2.n = i
end

-- ── Game State ────────────────────────────────────────────────────────────────
local ST_SPLASH, ST_COUNT, ST_RACE, ST_FINISH = 0, 1, 2, 3
local state = ST_SPLASH
local splashT = 0
local gameTick = 0

local position, playerX, speed = 0, 0, 0
local lean = 0
local nitro, nitroLock, nitroOn = 50, false, false
local lapsDone = 0
local raceStart, lapStart, cdStart = 0, 0, 0
local lastLap, bestLap = nil, nil
local totalTime, finRank = 0, 1
local newRecord = false
local bestTotal = nil
local rank, prevRank = 1, 1
local shake, shakeX, hitCD, bounceT = 0, 0, 0, 0
local skyShift = 0
local camHood = false
local ghost = false
local bannerT, bannerTxt, bannerCol = 0, "", 0
local smallT, smallTxt = 0, ""
local braking = false
local rivals = {}

local fpsCount = 0
local fpsLast = getTime()
local fpsVal = 0

local steer, thr, brk = 0, 0, 0
local nitroHeld, sfPrev, saPrev = false, false, nil
local restartReq, camReq = false, false

local function wrapDiff(a, b)
  local d = (a - b) % N
  if d > N * 0.5 then d = d - N end
  return d
end

local function roadYAt(z)
  local k = floor(z)
  local t = z - k
  k = k % N
  return segY[k] + (segY[k + 1] - segY[k]) * t
end

local function resetRace()
  position, playerX, speed, lean = 4, 0, 0, 0
  nitro, nitroLock, nitroOn = 50, false, false
  lapsDone = 0
  lastLap, bestLap = nil, nil
  newRecord = false
  rank, prevRank = N_RIVALS + 1, N_RIVALS + 1
  shake, shakeX, hitCD, bounceT = 0, 0, 0, 0
  skyShift = 0
  bannerT, smallT = 0, 0
  braking = false
  local grid = { { 7, -0.45 }, { 7, 0.45 }, { 11, -0.45 }, { 11, 0.45 }, { 15, 0 } }
  for i = 1, N_RIVALS do
    local r = rivals[i]
    if not r then
      r = {}
      rivals[i] = r
    end
    r.z, r.x = grid[i][1], grid[i][2]
    r.v, r.tx, r.home = 0, grid[i][2], grid[i][2]
    r.top = RIVAL_TOP[i]
    r.pal = RIVAL_PALS[i]
    r.laps, r.fin, r.brk, r.nm = 0, false, false, 0
    r.delay = rnd(2, 16)
  end
  for k = 0, N - 1 do
    local l = spr[k]
    if l then
      for i = 1, #l do l[i].hitT = 0 end
    end
  end
  state = ST_COUNT
  cdStart = getTime()
end

local function init()
  buildTrack()
  buildSkyline()
  resetRace()
  state = ST_SPLASH
  splashT = 0
end

-- ── Input ─────────────────────────────────────────────────────────────────────
local function readInput(event)
  steer = normStick(safeGet("ch1"))
  local y = normStick(safeGet("ch2"))
  thr, brk = 0, 0
  if y > 0 then
    thr = y
  elseif y < 0 then
    brk = -y
  else
    local t3 = normStick(safeGet("ch3"))
    if t3 > 0 then thr = t3 end
  end

  nitroHeld = safeGet("sf") > 512
  ghost = safeGet("sd") > 512

  restartReq = (nitroHeld and not sfPrev)
  sfPrev = nitroHeld

  local saNow = safeGet("sa") > 512
  camReq = (saPrev ~= nil and saNow ~= saPrev)
  saPrev = saNow

  if event then
    local evtEnter = rawget(_G, "EVT_VIRTUAL_ENTER")
    local evtNext  = rawget(_G, "EVT_VIRTUAL_NEXT")
    local evtPrev  = rawget(_G, "EVT_VIRTUAL_PREV")
    if evtEnter and event == evtEnter then restartReq = true end
    if (evtNext and event == evtNext) or (evtPrev and event == evtPrev) then camReq = true end
  end
end

-- ── Simulation ────────────────────────────────────────────────────────────────
local function setBanner(s, col, frames)
  bannerTxt, bannerCol, bannerT = s, col, frames
end

local function checkScenery()
  if ghost or abs(playerX) < 1.1 then return end
  local k0 = floor(position) % N
  for d = -1, 0 do
    local l = spr[(k0 + d) % N]
    if l then
      for i = 1, #l do
        local s = l[i]
        if s.solid and gameTick >= s.hitT and abs(playerX - s.off) < s.hr then
          s.hitT = gameTick + 40
          if s.soft then
            speed = speed * 0.8
            shake = max(shake, 4)
          else
            speed = speed * 0.25
            shake = 12
            playerX = (playerX > 0) and 0.9 or -0.9
          end
        end
      end
    end
  end
end

local function updatePlayer()
  local racing = (state == ST_RACE)
  local t, b, st = thr, brk, steer
  if state == ST_FINISH then
    t, b, st = 0.45, 0, clamp(-playerX * 1.5, -1, 1)
  elseif not racing then
    t, b, st = 0, 0, 0
  end

  nitroOn = false
  if racing and nitroHeld and nitro > 0 and not nitroLock then
    nitroOn = true
    t = 1
  end

  local offroad = abs(playerX) > 1.05
  local topSpeed = MAX_SPEED * (nitroOn and NITRO_MULT or 1.0)
  if offroad then topSpeed = min(topSpeed, OFF_MAX) end
  local target = topSpeed * t
  local sp = speed / MAX_SPEED

  braking = false
  if b > 0 then
    speed = speed - BRAKE_DEC * b
    braking = speed > 0.02
  elseif speed < target then
    speed = speed + ACCEL * (nitroOn and 1.6 or 1.0) * (1 - 0.55 * speed / (MAX_SPEED * NITRO_MULT))
  elseif t > 0 then
    speed = max(target, speed - 0.008)
  else
    speed = speed - COAST_DEC
  end
  if offroad and speed > OFF_MAX then speed = max(OFF_MAX, speed - 0.025) end
  if speed < 0 then speed = 0 end

  if nitroOn then
    nitro = nitro - 0.9
    if nitro <= 0 then
      nitro = 0
      nitroLock = true
    end
  else
    nitro = min(100, nitro + 0.05)
    if nitroLock and nitro >= 15 then nitroLock = false end
  end

  local sfac = min(1, speed / (0.25 * MAX_SPEED))
  playerX = playerX + st * STEER_RATE * sfac * (0.55 + 0.45 * min(1, sp))
  lean = lean + (st - lean) * 0.3
  playerX = playerX - segCurve[floor(position) % N] * CF_K * sp * sp
  playerX = clamp(playerX, -2.5, 2.5)

  if offroad and speed > 0.05 then bounceT = bounceT + 1 else bounceT = 0 end

  if racing then checkScenery() end

  skyShift = skyShift - segCurve[floor(position) % N] * speed * SKY_K

  position = position + speed
  if position >= N then
    position = position - N
    lapsDone = lapsDone + 1
    local now = getTime()
    lastLap = now - lapStart
    if not bestLap or lastLap < bestLap then bestLap = lastLap end
    lapStart = now
    if racing then
      if lapsDone >= N_LAPS then
        totalTime = now - raceStart
        finRank = 1
        for i = 1, N_RIVALS do
          if rivals[i].fin then finRank = finRank + 1 end
        end
        if not bestTotal or totalTime < bestTotal then
          bestTotal = totalTime
          newRecord = true
        end
        state = ST_FINISH
      elseif lapsDone == N_LAPS - 1 then
        setBanner("FINAL LAP", C.RED, 50)
      else
        setBanner(string.format("LAP %d", lapsDone + 1), C.YELL, 50)
      end
    end
  end
end

local function carAhead(r, oz, ox, ov, tgt)
  local d = wrapDiff(oz, r.z)
  if d > 0.2 and d < 9 and abs(ox - r.x) < 0.55 then
    local tx
    if ox >= r.x then tx = ox - 0.65 else tx = ox + 0.65 end
    r.tx = clamp(tx, -0.82, 0.82)
    if d < 3 and ov < r.v then tgt = min(tgt, ov * 0.97) end
    return tgt, true
  end
  return tgt, false
end

local function updateRivals()
  local running = (state == ST_RACE or state == ST_FINISH)
  for i = 1, N_RIVALS do
    local r = rivals[i]
    if running then
      if r.delay > 0 then
        r.delay = r.delay - 1
      else
        local k = floor(r.z) % N
        local tgt = r.top * MAX_SPEED * (1 - min(0.25, abs(segCurve[k]) * 9))
        local dz = wrapDiff(r.z, position)
        if dz > 40 then tgt = tgt * 0.96 elseif dz < -30 then tgt = tgt * 1.05 end
        r.tx = r.home
        local blocked = false
        local hit
        tgt, hit = carAhead(r, position, playerX, speed, tgt)
        blocked = hit
        for j = 1, N_RIVALS do
          if j ~= i then
            local o = rivals[j]
            tgt, hit = carAhead(r, o.z, o.x, o.v, tgt)
            blocked = blocked or hit
          end
        end
        r.brk = false
        if r.v < tgt then
          r.v = r.v + 0.008
        elseif r.v > tgt + 0.004 then
          r.v = r.v - 0.01
          r.brk = true
        end
        r.x = r.x + clamp(r.tx - r.x, -0.022, 0.022)
        r.z = r.z + r.v
        if r.z >= N then
          r.z = r.z - N
          r.laps = r.laps + 1
          if r.laps >= N_LAPS then r.fin = true end
        end
      end
    end
    if r.nm > 0 then r.nm = r.nm - 1 end
  end
end

local function carCollisions()
  if ghost or state ~= ST_RACE then return end
  if hitCD > 0 then hitCD = hitCD - 1 end
  for i = 1, N_RIVALS do
    local r = rivals[i]
    local dz = wrapDiff(r.z, position)
    if abs(dz) < 1.2 then
      local dxa = abs(r.x - playerX)
      if dxa < 0.40 then
        if hitCD <= 0 then
          local side = (playerX >= r.x) and 1 or -1
          if dz > 0 then
            speed = min(speed, r.v * 0.85)
            r.v = r.v + 0.04
          else
            speed = speed + 0.03
            r.v = r.v * 0.85
          end
          playerX = playerX + side * 0.10
          r.x = r.x - side * 0.06
          shake = 10
          hitCD = 12
        end
      elseif dxa < 0.62 and r.nm == 0 and speed > 0.4 * MAX_SPEED then
        r.nm = 40
        nitro = min(100, nitro + 5)
        smallTxt, smallT = "CLOSE CALL +N2O", 30
      end
    end
  end
end

local function updateRank()
  local pd = lapsDone * N + position
  local rk = 1
  for i = 1, N_RIVALS do
    local r = rivals[i]
    if r.laps * N + r.z > pd then rk = rk + 1 end
  end
  if rk < rank and state == ST_RACE and rank <= N_RIVALS then
    nitro = min(100, nitro + 12)
    smallTxt, smallT = "OVERTAKE +N2O", 30
  end
  rank = rk
end

local function updateSimulation()
  gameTick = gameTick + 1
  if camReq then camHood = not camHood end

  if state == ST_COUNT then
    if getTime() - cdStart >= 240 then
      state = ST_RACE
      raceStart = getTime()
      lapStart = raceStart
      setBanner("GO!", C.GREEN, 30)
    end
  end

  updatePlayer()
  updateRivals()
  carCollisions()
  if state == ST_RACE then updateRank() end

  if shake > 0 then
    shakeX = ((gameTick % 2 == 0) and 1 or -1) * min(4, floor(shake * 0.5) + 1)
    shake = shake - 1
  else
    shakeX = 0
  end
  if bannerT > 0 then bannerT = bannerT - 1 end
  if smallT > 0 then smallT = smallT - 1 end
end

-- ── Rendering: sky ────────────────────────────────────────────────────────────
local function renderSky()
  local gy = HORIZON_Y + 2
  local y0 = 0
  for i = 1, #SKY_BANDS do
    local y1 = floor(gy * (i == 1 and 0.25 or (i == 2 and 0.45 or (i == 3 and 0.65 or (i == 4 and 0.82 or 1.0)))))
    clipRect(0, y0, W, y1 - y0, SKY_BANDS[i])
    y0 = y1
  end

  drawCircleClip(floor(W * 0.74 + skyShift * 0.04) % W, 34, 16, C.MOON)
  local mx = floor(W * 0.74 + skyShift * 0.04) % W
  drawCircleClip(mx - 5, 29, 4, C.MOON_DK)
  drawCircleClip(mx + 6, 40, 3, C.MOON_DK)

  local off1 = skyShift * 0.3
  for i = 1, sky1.n do
    local px = ((sky1.x[i] - off1 + 70) % SKY_P1) - 70
    if px < W and px + sky1.w[i] > 0 then
      local h = sky1.h[i]
      clipRect(px, gy - h, sky1.w[i], h, C.SKY_FAR)
    end
  end
  local off2 = skyShift * 0.6
  for i = 1, sky2.n do
    local px = ((sky2.x[i] - off2 + 70) % SKY_P2) - 70
    if px < W and px + sky2.w[i] > 0 then
      local h = sky2.h[i]
      clipRect(px, gy - h, sky2.w[i], h, C.SKY_NEAR)
      clipRect(px + sky2.wx[i], gy - h + sky2.wy[i], 4, 3, sky2.wc[i])
    end
  end
  clipRect(0, HORIZON_Y - 3, W, 5, C.HAZE)
  clipRect(0, gy, W, VIEW_H - gy, GROUND_BASE)
end

-- ── Rendering: cars ───────────────────────────────────────────────────────────
local function drawCar(cx, by, w, pal, lc, brake, flame)
  if w < 4 then return end
  local u = w / 100
  if w < 14 then
    clipRect(cx - w * 0.5, by - w * 0.4, w, w * 0.4, pal.body)
    clipRect(cx - w * 0.32, by - w * 0.62, w * 0.64, w * 0.24, pal.roof)
    clipRect(cx - w * 0.5, by - w * 0.36, max(1, w * 0.22), max(1, w * 0.1), brake and C.TAIL_HI or C.TAIL)
    clipRect(cx + w * 0.28, by - w * 0.36, max(1, w * 0.22), max(1, w * 0.1), brake and C.TAIL_HI or C.TAIL)
    return
  end
  local lb = lc * 4 * u
  clipRect(cx - 48 * u, by - 2 * u, 96 * u, max(2, 5 * u), pal.glow)
  clipRect(cx - 50 * u, by - 22 * u, 15 * u, 22 * u, C.TIRE)
  clipRect(cx + 35 * u, by - 22 * u, 15 * u, 22 * u, C.TIRE)
  clipRect(cx - 50 * u + lb, by - 36 * u, 100 * u, 22 * u, pal.body)
  clipRect(cx - 46 * u + lb, by - 14 * u, 92 * u, 8 * u, pal.dark)
  local cb = lc * 9 * u
  clipRect(cx - 38 * u + cb, by - 48 * u, 76 * u, 12 * u, pal.roof)
  clipRect(cx - 30 * u + cb, by - 58 * u, 60 * u, 10 * u, pal.roof)
  clipRect(cx - 26 * u + cb, by - 55 * u, 52 * u, 14 * u, C.GLASS)
  local tl = brake and C.TAIL_HI or C.TAIL
  clipRect(cx - 47 * u + lb, by - 34 * u, 22 * u, 8 * u, tl)
  clipRect(cx + 25 * u + lb, by - 34 * u, 22 * u, 8 * u, tl)
  if w >= 30 then
    clipRect(cx - 48 * u + lb, by - 42 * u, 96 * u, 4 * u, pal.dark)
    clipRect(cx - 9 * u + lb, by - 27 * u, 18 * u, 7 * u, C.PLATE)
    if brake then clipRect(cx - 22 * u + lb, by - 31 * u, 44 * u, 3 * u, C.TAIL_HI) end
    if flame then
      local len = (12 + (gameTick % 3) * 7) * u
      clipRect(cx - 34 * u, by - 8 * u, 9 * u, len, C.FLAME)
      clipRect(cx + 25 * u, by - 8 * u, 9 * u, len, C.FLAME)
      clipRect(cx - 31 * u, by - 8 * u, 3 * u, len * 0.6, C.FLAME_HI)
      clipRect(cx + 28 * u, by - 8 * u, 3 * u, len * 0.6, C.FLAME_HI)
    end
  end
end

-- ── Rendering: roadside sprites ───────────────────────────────────────────────
local function drawSprite(s, cx, yb, sc)
  local u = sc * WK
  local sx = cx + u * (s.off * ROAD_W)
  local kind = s.kind
  if sx + 10 * u < 0 or sx - 10 * u > W then return end

  if kind == K_LAMP then
    local hgt = 6 * u
    local pw = max(1, 0.18 * u)
    clipRect(sx - pw * 0.5, yb - hgt, pw, hgt, C.POLE)
    local dir = (s.off > 0) and -1 or 1
    local armw = 1.5 * u
    clipRect((dir < 0) and (sx - armw) or sx, yb - hgt, armw, max(1, 0.15 * u), C.POLE)
    clipRect(sx + dir * armw - 0.45 * u, yb - hgt, 0.9 * u, max(1, 0.35 * u), s.col)
  elseif kind == K_BILL then
    local bw, bh = 6 * u, 3 * u
    local top = yb - 5.5 * u
    local pw = max(1, 0.25 * u)
    clipRect(sx - bw * 0.35 - pw * 0.5, top + bh, pw, 2.5 * u, C.POLE)
    clipRect(sx + bw * 0.35 - pw * 0.5, top + bh, pw, 2.5 * u, C.POLE)
    clipRect(sx - bw * 0.5, top, bw, bh, s.col)
    local bd = max(1, 0.15 * u)
    clipRect(sx - bw * 0.5 + bd, top + bd, bw - 2 * bd, bh - 2 * bd, C.BILL_BG)
    if bw >= 70 and sx - bw * 0.5 >= 0 and sx + bw * 0.5 <= W and top >= 0 and top + bh <= min(clipB, VIEW_H) then
      txt(sx, top + bh * 0.5 - 6, BILL_TEXT[s.txt], CENTER + SMLSIZE, s.col)
    else
      clipRect(sx - bw * 0.3, top + bh * 0.4, bw * 0.6, max(1, bh * 0.2), s.col)
    end
  elseif kind == K_BUILD then
    local bw, bh = s.w * u, s.h * u
    clipRect(sx - bw * 0.5, yb - bh, bw, bh, s.col)
    if u > 1.2 then clipRect(sx - bw * 0.5, yb - bh, bw, max(1, 0.2 * u), s.neon) end
    if u > 3 then
      clipRect(sx - bw * 0.5 + bw * 0.18, yb - bh * 0.72, bw * 0.24, 1.2 * u, s.win)
      clipRect(sx + bw * 0.05, yb - bh * 0.42, bw * 0.24, 1.2 * u, s.win)
    end
  elseif kind == K_TREE then
    clipRect(sx - 0.15 * u, yb - 3.2 * u, max(1, 0.3 * u), 3.2 * u, C.TRUNK)
    clipRect(sx - 1.6 * u, yb - 3.6 * u, 3.2 * u, 0.6 * u, C.PALM_A)
    clipRect(sx - 1.0 * u, yb - 4.2 * u, 2.0 * u, 0.6 * u, C.PALM_B)
  elseif kind == K_CONE then
    clipRect(sx - 0.3 * u, yb - 0.8 * u, 0.6 * u, 0.8 * u, C.ORANGE)
    if u > 3 then clipRect(sx - 0.22 * u, yb - 0.5 * u, 0.44 * u, 0.18 * u, C.WHITE) end
  elseif kind == K_GANTRY then
    local half = 1.25 * ROAD_W * u
    local pw = max(1, 0.5 * u)
    clipRect(cx - half - pw, yb - 6.5 * u, pw, 6.5 * u, C.POLE)
    clipRect(cx + half, yb - 6.5 * u, pw, 6.5 * u, C.POLE)
    clipRect(cx - half - pw, yb - 6.5 * u, 2 * half + 2 * pw, max(2, 1.2 * u), C.WHITE)
    clipRect(cx - half * 0.5, yb - 6.5 * u, half, max(2, 1.2 * u), C.BLACK)
    if u > 8 and yb - 6.5 * u >= 0 then
      txt(cx, yb - 6.5 * u + 1.2 * u + 1, "NFSU", CENTER + SMLSIZE, C.PINK)
    end
  end
end

-- ── Rendering: road ───────────────────────────────────────────────────────────
local sCx, sY, sS, sCx2, sY2, sS2, sClip, sVis, rbHead = {}, {}, {}, {}, {}, {}, {}, {}, {}
local rNext = {}
for n = 0, DRAW_DIST do
  sCx[n], sY[n], sS[n], sCx2[n], sY2[n], sS2[n], sClip[n], sVis[n], rbHead[n] = 0, 0, 0, 0, 0, 0, 0, false, 0
end
local camPosF, camBaseI = 0, 0

local function renderRoad()
  local camBack = camHood and CAM_BACK_HOOD or CAM_BACK_CHASE
  local camH = camHood and CAM_H_HOOD or CAM_H_CHASE
  local camPos = (position - camBack) % N
  local base = floor(camPos)
  local frac = camPos - base
  camPosF, camBaseI = camPos, base
  local camYw = camH + roadYAt(position)
  local camX = playerX * ROAD_W
  local ox = HALF_W + shakeX
  local x = 0
  local dx = -(segCurve[base] * frac)
  local maxY = VIEW_H
  local roadWK = ROAD_W * WK
  local lvScale = FOG_LV / DRAW_DIST

  for n = 0, DRAW_DIST - 1 do
    local k = (base + n) % N
    local z1 = n - frac
    local x1 = x
    local x2 = x + dx
    sVis[n] = false
    sClip[n] = maxY
    if z1 > CAM_DEPTH then
      local s1 = CAM_DEPTH / z1
      local s2 = CAM_DEPTH / (z1 + 1)
      local yy1 = HORIZON_Y + s1 * (camYw - segY[k]) * YK
      local yy2 = HORIZON_Y + s2 * (camYw - segY[k + 1]) * YK
      local c1 = ox + s1 * (x1 - camX) * WK
      local c2 = ox + s2 * (x2 - camX) * WK
      sCx[n], sY[n], sS[n] = c1, yy1, s1
      sCx2[n], sY2[n], sS2[n] = c2, yy2, s2
      sVis[n] = true

      if yy2 < yy1 and yy2 < maxY then
        local yTop = floor(yy2)
        local yBot = floor(min(yy1, maxY))
        local h = yBot - yTop
        if h > 0 then
          local lv = floor(n * lvScale) + 1
          if lv > FOG_LV then lv = FOG_LV end
          local g = floor(k / 3) % 2
          local rum, road
          if g == 0 then
            rum, road = RUM_R[lv], ROAD_A[lv]
          else
            rum, road = RUM_W[lv], ROAD_B[lv]
          end
          if k == 0 then road = RUM_W[lv] end
          if lv <= 4 then
            clipRect(0, yTop, W, h, (g == 0) and GRASS_A[lv] or GRASS_B[lv])
          end
          local w1 = s1 * roadWK
          local w2 = s2 * roadWK
          local lane = (g == 0 and lv <= 3 and w1 > 14) and LANE[lv] or nil
          local span = yy1 - yy2
          if h <= 4 then
            local ww = (w1 + w2) * 0.5
            local cc = (c1 + c2) * 0.5
            clipRect(cc - ww * 1.12, yTop, ww * 2.24, h, rum)
            clipRect(cc - ww, yTop, ww * 2, h, road)
          else
            local y = yTop
            while y < yBot do
              local hh = yBot - y
              if hh > 4 then hh = 4 end
              local t = (y + hh * 0.5 - yy2) / span
              local cc = c2 + (c1 - c2) * t
              local ww = w2 + (w1 - w2) * t
              clipRect(cc - ww * 1.12, y, ww * 2.24, hh, rum)
              clipRect(cc - ww, y, ww * 2, hh, road)
              if lane then
                local lw = max(1, ww * 0.03)
                local lo = ww / 3
                clipRect(cc - lo - lw * 0.5, y, lw, hh, lane)
                clipRect(cc + lo - lw * 0.5, y, lw, hh, lane)
              end
              y = y + hh
            end
          end
          if yy1 < maxY then maxY = yy1 end
        end
      end
    end
    x = x2
    dx = dx + segCurve[k]
  end
end

local function renderTraffic()
  for n = 0, DRAW_DIST do rbHead[n] = 0 end
  local base = camBaseI
  for i = 1, N_RIVALS do
    local r = rivals[i]
    local k = floor(r.z)
    local n = (k - base) % N
    if n < DRAW_DIST - 1 and sVis[n] then
      rNext[i] = rbHead[n]
      rbHead[n] = i
    end
  end

  for n = DRAW_DIST - 2, 1, -1 do
    if sVis[n] then
      clipB = min(VIEW_H, floor(sClip[n]))
      local l = spr[(base + n) % N]
      if l then
        for i = 1, #l do
          drawSprite(l[i], sCx[n], sY[n], sS[n])
        end
      end
      local ri = rbHead[n]
      while ri ~= 0 do
        local r = rivals[ri]
        local t = r.z - floor(r.z)
        local sc = sS[n] + (sS2[n] - sS[n]) * t
        local cx = sCx[n] + (sCx2[n] - sCx[n]) * t + sc * (r.x * ROAD_W) * WK
        local by = sY[n] + (sY2[n] - sY[n]) * t
        drawCar(cx, by, sc * WK * CAR_W, r.pal, 0, r.brk, false)
        ri = rNext[ri]
      end
    end
  end
  clipB = VIEW_H
end

local function playerCarY()
  local camBack = CAM_BACK_CHASE
  return HORIZON_Y + (CAM_DEPTH / camBack) * CAM_H_CHASE * YK
end

local function renderPlayer()
  if camHood then
    clipRect(HALF_W - 150, VIEW_H - 20, 300, 20, PAL_PLAYER.dark)
    clipRect(HALF_W - 120, VIEW_H - 26, 240, 6, PAL_PLAYER.body)
    clipRect(HALF_W - 150, VIEW_H - 20, 300, 2, PAL_PLAYER.glow)
    return
  end
  local sc = CAM_DEPTH / CAM_BACK_CHASE
  local w = sc * WK * CAR_W
  local by = floor(playerCarY()) - 4
  if bounceT > 0 then by = by + ((bounceT % 3) - 1) * 2 end
  drawCar(HALF_W + shakeX * 0.5, by, w, PAL_PLAYER, lean, braking, nitroOn)
end

local STK_C, STK_S = {}, {}
for i = 1, 10 do
  local a = (i <= 5) and (-0.55 + (i - 1) * 0.28) or (math.pi + 0.55 - (i - 6) * 0.28)
  STK_C[i], STK_S[i] = math.cos(a), math.sin(a) + 0.35
end

local function renderSpeedLines()
  local cx, cy = HALF_W, HORIZON_Y + 24
  local col = nitroOn and C.CYAN or C.STREAK
  for i = 1, 10 do
    local ph = ((gameTick * (5 + i % 3) + i * 29) % 50) / 50
    local r0 = 110 + ph * 260
    local r1 = r0 + 24 + ph * 70
    drawLine3D(cx + STK_C[i] * r0, cy + STK_S[i] * r0, cx + STK_C[i] * r1, cy + STK_S[i] * r1, col)
  end
end

-- ── HUD ───────────────────────────────────────────────────────────────────────
local function renderMinimap(x0, y0)
  hudRect(x0, y0, MM_SZ, MM_SZ, C.MM_BG)
  setCol(C.MM_TRACK)
  for i = 0, MM_SAMPLES - 1 do
    lcd.drawLine(x0 + mmPts[i * 2 + 1], y0 + mmPts[i * 2 + 2],
                 x0 + mmPts[i * 2 + 3], y0 + mmPts[i * 2 + 4], SOLID_STYLE, CUSTOM_COLOR)
  end
  for i = 1, N_RIVALS do
    local k = floor(rivals[i].z) % N
    hudRect(x0 + mmFx[k] - 1, y0 + mmFy[k] - 1, 3, 3, rivals[i].pal.body)
  end
  local pk = floor(position) % N
  hudRect(x0 + mmFx[pk] - 2, y0 + mmFy[pk] - 2, 5, 5, C.WHITE)
  hudRect(x0 + mmFx[pk] - 1, y0 + mmFy[pk] - 1, 3, 3, C.CYAN)
end

local function renderHUD()
  hudRect(0, HUD_Y, W, HUD_H, C.HUD_BG)
  hudRect(0, HUD_Y, W, 1, C.HUD_LINE)

  local kmh = floor(speed / MAX_SPEED * 260 + 0.5)
  txt(4, HUD_Y + 2, string.format("%d", kmh), MIDSIZE, C.WHITE)
  txt(56, HUD_Y + 8, "KM/H", SMLSIZE, C.GRAY)

  local spn = clamp(speed / (MAX_SPEED * NITRO_MULT), 0, 1)
  local gear = min(6, floor(spn * 6) + 1)
  local rpm
  if speed < 0.01 then
    rpm = 0.12 + 0.2 * thr
  else
    rpm = 0.30 + 0.70 * clamp(spn * 6 - (gear - 1), 0, 1)
  end
  txt(100, HUD_Y + 2, string.format("G%d", gear), MIDSIZE, C.YELL)

  hudRect(4, HUD_Y + 27, 130, 7, C.BAR_BG)
  local fill = floor(130 * rpm)
  hudRect(4, HUD_Y + 27, min(fill, 78), 7, C.GREEN)
  if fill > 78 then hudRect(4 + 78, HUD_Y + 27, min(fill, 104) - 78, 7, C.YELL) end
  if fill > 104 then hudRect(4 + 104, HUD_Y + 27, fill - 104, 7, C.RED) end

  hudRect(4, HUD_Y + 38, 130, 5, C.BAR_BG)
  hudRect(4, HUD_Y + 38, floor(130 * min(1, kmh / 325)), 5, nitroOn and C.CYAN or C.WHITE)

  local curLap = 0
  if state == ST_RACE then curLap = getTime() - lapStart
  elseif state == ST_FINISH then curLap = lastLap or 0 end
  txt(150, HUD_Y + 2, string.format("LAP %d/%d", min(lapsDone + 1, N_LAPS), N_LAPS), SMLSIZE, C.WHITE)
  local rkCol = (rank == 1) and C.YELL or C.WHITE
  txt(252, HUD_Y + 0, string.format("POS %d/%d", (state == ST_FINISH) and finRank or rank, N_RIVALS + 1), MIDSIZE, rkCol)
  txt(150, HUD_Y + 18, "T " .. fmtTime(curLap), SMLSIZE, C.WHITE)
  txt(250, HUD_Y + 18, "B " .. fmtTime(bestLap), SMLSIZE, C.GREEN)
  if ghost then txt(150, HUD_Y + 30, "GHOST", SMLSIZE, C.PINK) end
  txt(250, HUD_Y + 30, camHood and "CAM HOOD" or "CAM CHASE", SMLSIZE, C.GRAY)

  txt(150, HUD_Y + 42, "N2O", SMLSIZE, C.CYAN)
  hudRect(180, HUD_Y + 44, 156, 9, C.BAR_BG)
  local nf = floor(156 * nitro / 100)
  local ncol = C.CYAN
  if nitro >= 99.5 and (gameTick % 10) < 5 then ncol = C.WHITE end
  if nitroLock then ncol = C.BLUE end
  hudRect(180, HUD_Y + 44, nf, 9, ncol)

  renderMinimap(W - MM_SZ - 4, HUD_Y + 2)
end

local function renderOverlays()
  if (nitroOn or speed > MAX_SPEED * 0.92) then renderSpeedLines() end
  lastCol = -1

  if state == ST_COUNT then
    local t = getTime() - cdStart
    local s = (t < 80) and "3" or ((t < 160) and "2" or "1")
    txt(HALF_W, 36, s, CENTER + DBLSIZE, C.YELL)
  elseif bannerT > 0 then
    txt(HALF_W, 36, bannerTxt, CENTER + DBLSIZE, bannerCol)
  end
  if nitroOn and (gameTick % 6) < 4 then
    txt(HALF_W, 76, "NITRO!", CENTER + MIDSIZE, C.CYAN)
  end
  if smallT > 0 then
    txt(HALF_W, 100, smallTxt, CENTER + SMLSIZE, C.CYAN)
  end

  txt(W - 4, 2, string.format("%d FPS", fpsVal), RIGHT + SMLSIZE, C.WHITE)
end

local function renderFinish()
  local px, py, pw, ph = HALF_W - 120, 22, 240, 150
  clipRect(px, py, pw, ph, C.HUD_BG)
  setCol(C.PINK)
  lcd.drawRectangle(px, py, pw, ph, CUSTOM_COLOR)
  txt(HALF_W, py + 8, "RACE FINISH", CENTER + DBLSIZE, C.YELL)
  txt(HALF_W, py + 44, string.format("POSITION %d/%d", finRank, N_RIVALS + 1), CENTER + MIDSIZE,
      (finRank == 1) and C.GREEN or C.WHITE)
  txt(HALF_W, py + 72, "TIME " .. fmtTime(totalTime), CENTER + SMLSIZE, C.WHITE)
  txt(HALF_W, py + 88, "BEST LAP " .. fmtTime(bestLap), CENTER + SMLSIZE, C.GREEN)
  if newRecord then
    txt(HALF_W, py + 104, "NEW BEST TIME!", CENTER + SMLSIZE, C.CYAN)
  elseif bestTotal then
    txt(HALF_W, py + 104, "RECORD " .. fmtTime(bestTotal), CENTER + SMLSIZE, C.GRAY)
  end
  txt(HALF_W, py + 126, "FLIP SF TO RESTART", CENTER + SMLSIZE, C.WHITE)
end

local function renderSplash()
  lastCol = -1
  hudRect(0, 0, W, H, C.BLACK)
  txt(HALF_W, floor(H * 0.22), "NFSU", CENTER + DBLSIZE, C.PINK)
  txt(HALF_W, floor(H * 0.42), "NEED FOR STICK", CENTER + MIDSIZE, C.CYAN)
  txt(HALF_W, floor(H * 0.56), "Neon street race - 3 laps - 5 rivals", CENTER + SMLSIZE, C.GRAY)
  if (splashT % 36) < 22 then
    txt(HALF_W, floor(H * 0.72), "MOVE STICK TO ENTER", CENTER + SMLSIZE, C.YELL)
  end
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

  if state == ST_SPLASH then
    splashT = splashT + 1
    if steer ~= 0 or thr > 0 or brk > 0 or restartReq or splashT > 150 then
      resetRace()
    else
      renderSplash()
      return 0
    end
  end

  if state == ST_FINISH and restartReq then
    resetRace()
  end
  updateSimulation()

  lastCol = -1
  clipB = VIEW_H
  renderSky()
  renderRoad()
  renderTraffic()
  renderPlayer()
  renderOverlays()
  renderHUD()
  if state == ST_FINISH then renderFinish() end

  return 0
end

return { init = init, run = run }
