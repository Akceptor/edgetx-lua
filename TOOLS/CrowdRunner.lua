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

local function renderPlay()
  -- placeholder band until Task 3 adds sky/track
  clipRect(0, 0, W, VIEW_H, C_BLACK)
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
    renderPlay()
  end

  renderHUD()
  return 0
end

return { init = init, run = run }