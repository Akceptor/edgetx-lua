-- STICK MASTERS — endless crowd runner for EdgeTX (480x320 color LCD)
-- Structure mirrors TOOLS/Doom3D.lua: 3D camera projection + painter's algorithm.
--
-- Controls:
--   Left stick X (ch1) : steer crowd sideways
--   SF switch          : rush burst (speed + fire-rate, cooldown)
--   SD switch          : god mode (crowd never drops below 1)
--   Simulator Enter    : acts as SF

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

-- ── Colors ────────────────────────────────────────────────────────────────────
local C_BLACK  = lcd.RGB(0, 0, 0)
local C_WHITE  = lcd.RGB(255, 255, 255)
local C_HUD_BG = lcd.RGB(16, 16, 20)
local C_HUD_LN = lcd.RGB(70, 70, 82)
local C_GREEN  = lcd.RGB(40, 210, 90)
local C_RED    = lcd.RGB(220, 40, 40)
local C_CYAN   = lcd.RGB(50, 220, 255)

-- ── World constants ───────────────────────────────────────────────────────────
local FOV_X = W * 0.5
local FOV_Y = VIEW_H * 0.95
local CAM_H = 2.2
local CAM_DIST = 6.0
local TRACK_HALF = 4.0
local DRAW_DIST = 60.0
local STRIP_LEN = 1.4
local STRIP_COUNT = math.floor((DRAW_DIST + CAM_DIST) / STRIP_LEN)
local FOG_BUCKETS = 16

-- Day sky (ad-matching): 5 bands, top → horizon.
local SKY_BANDS = {
  lcd.RGB(26, 58, 92),
  lcd.RGB(42, 90, 134),
  lcd.RGB(74, 134, 180),
  lcd.RGB(122, 180, 216),
  lcd.RGB(168, 212, 238),
}
local C_SEA = lcd.RGB(29, 111, 168)
local C_DECK_A = lcd.RGB(138, 143, 150)
local C_DECK_B = lcd.RGB(125, 130, 138)
local C_RAIL = lcd.RGB(90, 95, 102)

-- Fog shade tables: deck/rail colors lerp toward horizon sky by z bucket.
local HORIZON_COL = SKY_BANDS[#SKY_BANDS]
local function lerpCol(a, b, k)
  local ar, ag, ab = (a >> 16) & 255, (a >> 8) & 255, a & 255
  local br, bg, bb = (b >> 16) & 255, (b >> 8) & 255, b & 255
  return lcd.RGB(
    math.floor(ar + (br - ar) * k),
    math.floor(ag + (bg - ag) * k),
    math.floor(ab + (bb - ab) * k))
end
local DECK_SHADES, RAIL_SHADES = {}, {}
for i = 1, FOG_BUCKETS do
  local k = (i - 1) / (FOG_BUCKETS - 1)
  DECK_SHADES[i] = { lerpCol(C_DECK_A, HORIZON_COL, k), lerpCol(C_DECK_B, HORIZON_COL, k) }
  RAIL_SHADES[i] = lerpCol(C_RAIL, HORIZON_COL, k)
end

local function projScale(cz) return FOV_X / cz end
local function projX(wx, cz) return HALF_W + (wx / cz) * FOV_X end
local function projY(wy, cz) return HORIZON_Y - ((wy - CAM_H) / cz) * FOV_Y end

-- ── Draw helpers (same as Doom3D) ─────────────────────────────────────────────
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
  local cx1 = math.floor(x1 + t0 * dx)
  local cy1 = math.floor(y1 + t0 * dy)
  local cx2 = math.floor(x1 + t1 * dx)
  local cy2 = math.floor(y1 + t1 * dy)
  setCol(col)
  lcd.drawLine(cx1, cy1, cx2, cy2, SOLID_STYLE, CUSTOM_COLOR)
end

-- ── Input plumbing (same as Doom3D) ───────────────────────────────────────────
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

-- ── State ─────────────────────────────────────────────────────────────────────
local inSplash = true
local dead = false
local splashT = 0
local countdownT = 0
local stickRot = 0
local rushPressed = false
local godMode = false
local sfPrev = false

-- ── Crowd ─────────────────────────────────────────────────────────────────────
local crowdZ = 0
local dist = 0
local crowdX = 0
local CROWD_MAX = 120
local CROWD_START = 10
local CROWD_COLS = 6
local RUN_SPEED = 0.12
local crowd = {}

local C_PLAYER_BODY = lcd.RGB(74, 144, 216)
local C_PLAYER_DARK = lcd.RGB(42, 90, 144)

local function slotX(i)
  local x = crowdX + ((i % CROWD_COLS) - (CROWD_COLS - 1) / 2) * 0.9
  return clamp(x, -TRACK_HALF + 0.3, TRACK_HALF - 0.3)
end

local function addUnits(n)
  for _ = 1, n do
    if #crowd >= CROWD_MAX then break end
    crowd[#crowd + 1] = { x = slotX(#crowd), ph = math.random() * 6.28 }
  end
end

local function removeUnits(n)
  for _ = 1, n do
    if #crowd == 0 then break end
    crowd[#crowd] = nil
  end
  if #crowd == 0 and not godMode then dead = true end
end

local function updateCrowd()
  crowdZ = crowdZ + RUN_SPEED
  dist = crowdZ
  local target = clamp(stickRot * (TRACK_HALF - 1), -(TRACK_HALF - 1), TRACK_HALF - 1)
  crowdX = crowdX + (target - crowdX) * 0.1
  for i = 1, #crowd do
    local u = crowd[i]
    u.ph = u.ph + 0.25
    u.x = u.x + (slotX(i) - u.x) * 0.1
  end
end

local function drawUnit(wx, wz, col, dark, ph)
  local cz = wz - (crowdZ - CAM_DIST)
  if cz < 0.5 then return end
  local sz = projScale(cz) * 0.09
  local p = projX(wx, cz)
  local y = projY(0, cz)
  local bob = math.sin(ph) * sz * 0.4
  clipRect(p - sz * 0.9, y - sz * 4.2 + bob, sz * 1.8, sz * 2.6, col)
  clipRect(p - sz * 0.7, y - sz * 5.4 + bob, sz * 1.4, sz * 1.2, dark)
  clipRect(p - sz * 0.8, y - sz * 1.6 + bob, sz * 0.6, sz * 1.6, dark)
  clipRect(p + sz * 0.2, y - sz * 1.6 - bob, sz * 0.6, sz * 1.6, dark)
end

local function renderCrowd()
  -- far rows first (painter's order)
  for i = #crowd, 1, -1 do
    local u = crowd[i]
    local row = math.floor((i - 1) / CROWD_COLS)
    drawUnit(u.x, crowdZ + row * 0.6, C_PLAYER_BODY, C_PLAYER_DARK, u.ph)
  end
end

-- ── Input ─────────────────────────────────────────────────────────────────────
local function readInput(event)
  local lsx = safeGet("ch1")
  local sf  = safeGet("sf")
  local sd  = safeGet("sd")

  stickRot = normStick(lsx)
  godMode = (sd > 512)

  local sfNow = sf > 512
  rushPressed = (sfNow and not sfPrev)
  sfPrev = sfNow

  if event then
    local evtEnter = rawget(_G, "EVT_VIRTUAL_ENTER")
    if evtEnter and event == evtEnter then rushPressed = true end
  end
end

-- ── Render ────────────────────────────────────────────────────────────────────
local function renderSplash()
  clipRect(0, 0, W, VIEW_H, C_BLACK)
  lcd.drawText(HALF_W, math.floor(H * 0.28), "STICK MASTERS",
    (_G.DBLSIZE or 0) + (_G.CENTER or 0) + CUSTOM_COLOR)
  lcd.drawText(HALF_W, math.floor(H * 0.48), "Endless Crowd Runner",
    (_G.SMLSIZE or 0) + (_G.CENTER or 0) + CUSTOM_COLOR)
  lcd.drawText(HALF_W, math.floor(H * 0.66), "MOVE STICK TO ENTER",
    (_G.SMLSIZE or 0) + (_G.CENTER or 0) + CUSTOM_COLOR)
end

local function renderCountdown()
  clipRect(0, 0, W, VIEW_H, C_BLACK)
  local n = 3 - math.floor(countdownT / 60)
  local txt = n >= 1 and tostring(n) or "GO"
  lcd.drawText(HALF_W, math.floor(VIEW_H * 0.4), txt,
    (_G.DBLSIZE or 0) + (_G.CENTER or 0) + CUSTOM_COLOR)
end

local function renderSkyAndTrack()
  -- sky bands
  local bh = HORIZON_Y / #SKY_BANDS
  for i, col in ipairs(SKY_BANDS) do
    clipRect(0, (i - 1) * bh, W, bh + 1, col)
  end
  -- sea below horizon
  clipRect(0, HORIZON_Y, W, VIEW_H - HORIZON_Y, C_SEA)

  -- deck strips far → near (painter's order); strips fully below screen skipped
  for i = STRIP_COUNT, 1, -1 do
    local czFar = i * STRIP_LEN + 0.5
    local czNear = (i - 1) * STRIP_LEN + 0.5
    local yFar = projY(0, czFar)
    local yNear = projY(0, czNear)
    if yFar < VIEW_H then
      local xL = projX(-TRACK_HALF - 0.4, czNear)
      local xR = projX(TRACK_HALF + 0.4, czNear)
      local bucket = math.floor((i / STRIP_COUNT) * (FOG_BUCKETS - 1)) + 1
      local shades = DECK_SHADES[bucket]
      clipRect(xL, yFar, xR - xL, yNear - yFar + 1, shades[(i % 2) + 1])
      -- rails
      local rw = math.max(2, (xR - xL) * 0.02)
      clipRect(xL, yFar, rw, yNear - yFar + 1, RAIL_SHADES[bucket])
      clipRect(xR - rw, yFar, rw, yNear - yFar + 1, RAIL_SHADES[bucket])
    end
  end
end

local function renderPlay()
  renderSkyAndTrack()
  renderCrowd()
end

local function renderHUD()
  hudRect(0, HUD_Y, W, HUD_H, C_HUD_BG)
  hudRect(0, HUD_Y, W, 2, C_HUD_LN)
  lcd.drawText(12, HUD_Y + 20, "UNITS 0", (_G.SMLSIZE or 0) + CUSTOM_COLOR)
  lcd.drawText(12, HUD_Y + 40, "DIST 0m", (_G.SMLSIZE or 0) + CUSTOM_COLOR)
end

-- ── Main loop ─────────────────────────────────────────────────────────────────
local function init()
  inSplash = true
  dead = false
  splashT = 0
  countdownT = 0
  crowdZ = 0
  dist = 0
  crowdX = 0
  for i = #crowd, 1, -1 do crowd[i] = nil end
  addUnits(CROWD_START)
end

local function run(event)
  readInput(event)

  if inSplash then
    splashT = splashT + 1
    if math.abs(stickRot) > 0 or rushPressed or splashT > 150 then
      inSplash = false
    else
      renderSplash()
      return 0
    end
  end

  if countdownT < 180 then
    countdownT = countdownT + 1
    renderCountdown()
    return 0
  end

  if dead then
    -- Task 7: game over overlay + SF restart
  else
    updateCrowd()
    renderPlay()
  end

  renderHUD()
  return 0
end

-- Test hook for the host smoke harness; invisible to the radio.
local _dbg = {
  state = function()
    return { crowdX = crowdX, count = #crowd, dead = dead, dist = dist, crowdZ = crowdZ }
  end,
  add = addUnits,
  remove = removeUnits,
}

return { init = init, run = run, _dbg = _dbg }