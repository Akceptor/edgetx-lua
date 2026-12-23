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

-- Forward declarations: chunk generator and combat reference each other's
-- spawners across section boundaries.
local spawnEnemies, spawnBoss, spawnGatePair
local rushT = 0
local rushCd = 0
local stall = false
-- Natural spawners can be silenced by the harness for unit-count scenarios.
local natHordes = true
local natBosses = true
local natGates = true
local rewardSpawned = false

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
  if #crowd == 0 then
    if godMode then
      crowd[1] = { x = crowdX, ph = 0 }
    else
      dead = true
    end
  end
end

local function updateCrowd()
  if not stall then
    crowdZ = crowdZ + RUN_SPEED * (rushT > 0 and 1.8 or 1)
  end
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

local function drawCrowdAt(i)
  local u = crowd[i]
  local row = math.floor((i - 1) / CROWD_COLS)
  drawUnit(u.x, crowdZ + row * 0.6, C_PLAYER_BODY, C_PLAYER_DARK, u.ph)
end

-- ── Chunks & gates ────────────────────────────────────────────────────────────
local CHUNK_LEN = 20
local BOSS_EVERY = 300
local BOSS_RAMP = 1.5
local chunkPool = {}
local activeChunks = {}
local gates = {}
local nextBossZ = BOSS_EVERY
local bossCount = 0
local lastChunkZ = 0

local C_GATE_GOOD = lcd.RGB(40, 210, 90)
local C_GATE_GOOD_DK = lcd.RGB(20, 120, 50)
local C_GATE_BAD = lcd.RGB(220, 60, 60)
local C_GATE_BAD_DK = lcd.RGB(130, 25, 25)
local C_GATE_POST = lcd.RGB(42, 157, 74)

spawnGatePair = function(z, leftN, rightN)
  gates[#gates + 1] = {
    z = z, gx = -TRACK_HALF / 2, n = leftN,
    spanLo = -TRACK_HALF, spanHi = 0,
  }
  gates[#gates + 1] = {
    z = z, gx = TRACK_HALF / 2, n = rightN,
    spanLo = 0, spanHi = TRACK_HALF,
  }
end

local function spawnGatePairNatural(z, diff)
  local hi = 5 + math.floor(diff * 3)
  local lo = 2 + math.floor(diff * 2)
  local n = math.random(3, hi)
  local m = math.random(1, lo)
  if math.random() < 0.5 then
    spawnGatePair(z, n, -m)
  else
    spawnGatePair(z, -m, n)
  end
end

local function genChunks()
  local diff = 1 + dist / 1000
  while lastChunkZ < crowdZ + DRAW_DIST + CHUNK_LEN do
    local z = lastChunkZ
    lastChunkZ = z + CHUNK_LEN
    local chunk = chunkPool[#chunkPool] or {}
    chunkPool[#chunkPool] = nil
    chunk.z = z
    if z >= nextBossZ then
      chunk.type = "boss"
      bossCount = bossCount + 1
      nextBossZ = nextBossZ + BOSS_EVERY * BOSS_RAMP
    else
      local r = math.random()
      chunk.type = r < 0.5 and "gate" or (r < 0.8 and "horde" or "breather")
    end
    activeChunks[#activeChunks + 1] = chunk
    if chunk.type == "gate" then
      if natGates then spawnGatePairNatural(z + CHUNK_LEN * 0.5, diff) end
    elseif chunk.type == "horde" then
      -- no hordes in the opening burst (z < 40): a 14-unit horde at the
      -- start would kill the 10-unit crowd before any gate can help
      if natHordes and z >= 40 then
        spawnEnemies(math.floor(8 + diff * 6), z + 10)
      end
    elseif chunk.type == "boss" then
      if natBosses then spawnBoss(z + 10) end
    end
  end
  -- recycle chunks behind the camera
  for i = #activeChunks, 1, -1 do
    if activeChunks[i].z + CHUNK_LEN < crowdZ - CAM_DIST then
      chunkPool[#chunkPool + 1] = activeChunks[i]
      table.remove(activeChunks, i)
    end
  end
end

-- Half-open spans [-TRACK_HALF, 0) and [0, TRACK_HALF]: a center at 0 resolves
-- exactly the right gate, never both.
local function resolveGates()
  for i = #gates, 1, -1 do
    local g = gates[i]
    if g.z <= crowdZ then
      if g.spanLo <= crowdX and crowdX < g.spanHi then
        if g.n > 0 then
          addUnits(g.n)
        else
          removeUnits(-g.n)
        end
      end
      table.remove(gates, i)
    end
  end
end

local function drawGate(g)
  local cz = g.z - (crowdZ - CAM_DIST)
  if cz < 0.5 or cz > DRAW_DIST then return end
  local good = g.n > 0
  local col = good and C_GATE_GOOD or C_GATE_BAD
  local dark = good and C_GATE_GOOD_DK or C_GATE_BAD_DK
  local s = projScale(cz)
  local xL = projX(g.gx - 1.6, cz)
  local xR = projX(g.gx + 1.6, cz)
  local y = projY(0, cz)
  local hgt = 3.2 * s * 0.09 * 10
  local postW = math.max(2, 0.24 * s * 0.09 * 10)
  clipRect(xL - postW / 2, y - hgt, postW, hgt, C_GATE_POST)
  clipRect(xR - postW / 2, y - hgt, postW, hgt, C_GATE_POST)
  clipRect(xL, y - hgt, xR - xL, hgt * 0.55, col)
  clipRect(xL, y - hgt, xR - xL, hgt * 0.08, dark)
  -- EdgeTX text sizes are flags, not pixel sizes
  local style = (hgt > 24 and (_G.DBLSIZE or 32) or (_G.MIDSIZE or 16))
    + (_G.CENTER or 0) + CUSTOM_COLOR
  lcd.drawText((xL + xR) / 2, y - hgt * 0.5,
    (good and "+" or "") .. g.n, style)
end



-- ── Enemies, combat, boss ─────────────────────────────────────────────────────
local ENEMY_MAX = 60
local BULLET_MAX = 40
local FIRE_RANGE = 25
local FIRE_RATE = 6
local RUSH_T = 120
local RUSH_CD = 420
local STALL_DIST = 3
local ENEMY_SPEED = 0.06
local BOSS_BASE_HP = 40

local enemies = {}
local bullets = {}
local fireTick = 0
local bossAtkT = 0
local boss = { active = false, hp = 0, z = 0 }

local C_ENEMY_BODY = lcd.RGB(192, 80, 80)
local C_ENEMY_DARK = lcd.RGB(112, 32, 32)
local C_BULLET = lcd.RGB(255, 224, 96)
local C_BOSS_BODY = lcd.RGB(150, 40, 40)
local C_BOSS_DARK = lcd.RGB(90, 20, 20)

spawnEnemies = function(n, z)
  for _ = 1, n do
    if #enemies >= ENEMY_MAX then break end
    enemies[#enemies + 1] = {
      x = (math.random() * 2 - 1) * (TRACK_HALF - 0.5),
      z = z + (math.random() * 2 - 1),
      ph = math.random() * 6.28,
    }
  end
end

spawnBoss = function(z, hp)
  boss.active = true
  boss.hp = hp or math.floor(BOSS_BASE_HP * (1 + dist / 1000))
  boss.z = z
end

local function killEnemy(i)
  enemies[i] = enemies[#enemies]
  enemies[#enemies] = nil
end

local function updateCombat()
  if rushT > 0 then rushT = rushT - 1 end
  if rushCd > 0 then rushCd = rushCd - 1 end

  -- enemies advance toward the crowd
  for i = #enemies, 1, -1 do
    local e = enemies[i]
    e.z = e.z - ENEMY_SPEED
    e.ph = e.ph + 0.3
    if e.z < crowdZ - 3 then killEnemy(i) end
  end

  -- boss: stall the crowd when close; clamp so it can never drift behind
  -- the crowd and become untargetable (soft-lock)
  if boss.active then
    if boss.z - crowdZ < STALL_DIST then
      stall = true
      boss.z = math.max(boss.z - 0.02, crowdZ + 1.0)
    else
      stall = false
    end
  end

  -- auto-fire on a tick
  fireTick = fireTick + 1
  local rate = rushT > 0 and 3 or FIRE_RATE
  if fireTick >= rate then
    fireTick = 0
    -- contact melee: lose 1 unit per contacting enemy, kill 1
    local contact = 0
    for i = 1, #enemies do
      if enemies[i].z - crowdZ <= 1.5 then contact = contact + 1 end
    end
    if contact > 0 then removeUnits(contact) end

    local targetZ, targetX, isBoss = nil, nil, false
    if boss.active and boss.z - crowdZ <= FIRE_RANGE then
      targetZ, targetX, isBoss = boss.z, 0, true
    else
      for i = 1, #enemies do
        local e = enemies[i]
        local dz = e.z - crowdZ
        if dz > 0 and dz <= FIRE_RANGE and (targetZ == nil or e.z < targetZ) then
          targetZ, targetX = e.z, e.x
        end
      end
    end
    -- boss attacks on a cadence while stalled (per-tick damage would make
    -- the fight unwinnable: fire kills 1/6 ticks, contact would outpace it)
    if stall then
      bossAtkT = bossAtkT + 1
      if bossAtkT >= 30 then
        bossAtkT = 0
        removeUnits(2)
      end
    end
    if targetZ and #bullets < BULLET_MAX then
      local src = #crowd > 0 and crowd[math.random(#crowd)] or { x = crowdX }
      bullets[#bullets + 1] = { x = src.x, z = crowdZ + 1, boss = isBoss }
    end
  end

  -- bullets travel and hit
  for i = #bullets, 1, -1 do
    local b = bullets[i]
    b.z = b.z + 1.2
    local hit = false
    if b.boss then
      if boss.active and b.z >= boss.z then
        boss.hp = boss.hp - 1
        hit = true
      end
    else
      for j = 1, #enemies do
        if enemies[j].z <= b.z then
          killEnemy(j)
          hit = true
          break
        end
      end
    end
    if hit or b.z > crowdZ + FIRE_RANGE + 5 then
      bullets[i] = bullets[#bullets]
      bullets[#bullets] = nil
    end
  end

  -- boss dead → reward gate, resume
  if boss.active and boss.hp <= 0 then
    boss.active = false
    stall = false
    spawnGatePair(boss.z + 2, 8, -3)
    rewardSpawned = true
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

local function drawEnemyAt(i)
  local e = enemies[i]
  drawUnit(e.x, e.z, C_ENEMY_BODY, C_ENEMY_DARK, e.ph)
end

local function drawBulletAt(i)
  local b = bullets[i]
  local cz = b.z - (crowdZ - CAM_DIST)
  if cz > 0.5 then
    local s = projScale(cz) * 0.05
    clipRect(projX(b.x, cz), projY(0.8, cz), math.max(1, s), math.max(1, s), C_BULLET)
  end
end

local function drawBossAt()
  local cz = boss.z - (crowdZ - CAM_DIST)
  if cz > 0.5 then
    local sz = projScale(cz) * 0.3
    local p = projX(0, cz)
    local y = projY(0, cz)
    clipRect(p - sz * 1.2, y - sz * 5, sz * 2.4, sz * 3.4, C_BOSS_BODY)
    clipRect(p - sz * 0.9, y - sz * 6.4, sz * 1.8, sz * 1.4, C_BOSS_DARK)
    clipRect(p - sz * 1.1, y - sz * 1.6, sz * 0.8, sz * 1.6, C_BOSS_DARK)
    clipRect(p + sz * 0.3, y - sz * 1.6, sz * 0.8, sz * 1.6, C_BOSS_DARK)
    -- HP bar
    local bw = sz * 3
    clipRect(p - bw / 2, y - sz * 7.4, bw, math.max(2, sz * 0.3), C_BOSS_DARK)
    clipRect(p - bw / 2, y - sz * 7.4, bw * boss.hp / (BOSS_BASE_HP * 2), math.max(2, sz * 0.3), C_GATE_BAD)
  end
end

-- Single reused draw list, z-sorted far → near (plan: painter's algorithm).
local drawList = {}
local drawCount = 0

local function addDraw(z, kind, idx)
  local e = drawList[drawCount + 1]
  if not e then e = {} end
  e.z = z
  e.kind = kind
  e.idx = idx
  drawList[drawCount + 1] = e
  drawCount = drawCount + 1
end

local function drawZCmp(a, b) return a.z > b.z end

local function renderEntities()
  drawCount = 0
  for i = 1, #gates do addDraw(gates[i].z, 1, i) end
  for i = 1, #enemies do addDraw(enemies[i].z, 2, i) end
  if boss.active then addDraw(boss.z, 3, 0) end
  for i = 1, #bullets do addDraw(bullets[i].z, 4, i) end
  for i = 1, #crowd do
    addDraw(crowdZ + math.floor((i - 1) / CROWD_COLS) * 0.6, 5, i)
  end
  for i = drawCount + 1, #drawList do drawList[i] = nil end
  table.sort(drawList, drawZCmp)
  for k = 1, drawCount do
    local e = drawList[k]
    if e.kind == 1 then
      drawGate(gates[e.idx])
    elseif e.kind == 2 then
      drawEnemyAt(e.idx)
    elseif e.kind == 3 then
      drawBossAt()
    elseif e.kind == 4 then
      drawBulletAt(e.idx)
    else
      drawCrowdAt(e.idx)
    end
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
  renderEntities()
end

local best = 0

local function renderHUD()
  hudRect(0, HUD_Y, W, HUD_H, C_HUD_BG)
  hudRect(0, HUD_Y, W, 2, C_HUD_LN)
  local style = (_G.SMLSIZE or 0) + CUSTOM_COLOR
  lcd.drawText(12, HUD_Y + 20, string.format("UNITS %d", #crowd), style)
  lcd.drawText(12, HUD_Y + 40, string.format("DIST %dm", math.floor(dist)), style)
  lcd.drawText(W - 12, HUD_Y + 20, string.format("BEST %dm", math.floor(best)),
    style + (_G.RIGHT or 0))
  -- rush cooldown bar
  local bw = 140
  local bx = HALF_W - bw / 2
  hudRect(bx, HUD_Y + 34, bw, 10, C_HUD_LN)
  local frac = rushCd > 0 and (RUSH_CD - rushCd) / RUSH_CD or 1
  hudRect(bx, HUD_Y + 34, bw * frac, 10, rushT > 0 and C_CYAN or C_GATE_GOOD)
end

local function renderGameOver()
  local style = (_G.CENTER or 0) + CUSTOM_COLOR
  lcd.drawText(HALF_W, math.floor(VIEW_H * 0.33), "RUN OVER",
    (_G.DBLSIZE or 0) + style)
  lcd.drawText(HALF_W, math.floor(VIEW_H * 0.50),
    string.format("DIST %dm  BEST %dm", math.floor(dist), math.floor(best)),
    (_G.MIDSIZE or 0) + style)
  lcd.drawText(HALF_W, math.floor(VIEW_H * 0.60), "FLIP SF TO RESTART",
    (_G.SMLSIZE or 0) + style)
end

-- ── Main loop ─────────────────────────────────────────────────────────────────
local function resetGame()
  dead = false
  splashT = 0
  countdownT = 0
  crowdZ = 0
  dist = 0
  crowdX = 0
  for i = #crowd, 1, -1 do crowd[i] = nil end
  addUnits(CROWD_START)
  for i = #activeChunks, 1, -1 do
    chunkPool[#chunkPool + 1] = activeChunks[i]
    activeChunks[i] = nil
  end
  for i = #gates, 1, -1 do gates[i] = nil end
  nextBossZ = BOSS_EVERY
  bossCount = 0
  lastChunkZ = 0
  for i = #enemies, 1, -1 do enemies[i] = nil end
  for i = #bullets, 1, -1 do bullets[i] = nil end
  fireTick = 0
  rushT = 0
  rushCd = 0
  stall = false
  bossAtkT = 0
  boss.active = false
  boss.hp = 0
  rewardSpawned = false
end

local function init()
  inSplash = true
  resetGame()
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
    if dist > best then best = dist end
    if rushPressed then resetGame() end
    renderPlay()
    renderGameOver()
  else
    if rushPressed and rushCd == 0 then
      rushT = RUSH_T
      rushCd = RUSH_CD
    end
    updateCrowd()
    genChunks()
    resolveGates()
    updateCombat()
    renderPlay()
  end

  renderHUD()
  return 0
end

-- Test hook for the host smoke harness; invisible to the radio.
local _dbg = {
  state = function()
    return {
      crowdX = crowdX, count = #crowd, dead = dead, dist = dist, crowdZ = crowdZ,
      enemyCount = #enemies, bulletCount = #bullets,
      bossActive = boss.active, bossHp = boss.hp, stall = stall,
      rushActive = rushT > 0, rushCd = rushCd,
      rewardSpawned = rewardSpawned,
      enemyZs = (function()
        local t = {}
        for i = 1, #enemies do t[i] = enemies[i].z end
        return t
      end)(),
    }
  end,
  add = addUnits,
  remove = removeUnits,
  spawnEnemy = function(n, dz) spawnEnemies(n, crowdZ + dz) end,
  spawnBoss = function(hp) spawnBoss(crowdZ + 15, hp) end,
  setNat = function(hordes, bosses, gatez) natHordes = hordes; natBosses = bosses; natGates = gatez end,
  seed = function(s) math.randomseed(s) end,
  placeGate = function(leftN, rightN) spawnGatePair(crowdZ + 8, leftN, rightN) end,
  info = function()
    return {
      active = #activeChunks, pool = #chunkPool,
      bossCount = bossCount, nextBossZ = nextBossZ,
    }
  end,
  gateList = function()
    local t = {}
    for _, g in ipairs(gates) do
      t[#t + 1] = { z = g.z, gx = g.gx, n = g.n }
    end
    return t
  end,
}

return { init = init, run = run, _dbg = _dbg }