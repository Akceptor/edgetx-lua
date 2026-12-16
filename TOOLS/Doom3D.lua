-- TNS|Doom 3D|TNE
-- Doom-like 3D Perspective Arena Shooter for EdgeTX (480x320 / Color LCD)
-- Uses 3D camera-space projection + Painter's Algorithm (no raycaster)
--
-- Controls (same base mapping as Doom.lua, with proportional sticks):
--   Left stick X  (ch1) : Turn left / right
--   Right stick Y (ch2) : Forward / backward
--   Right stick X (ch4) : Strafe left / right
--   SF switch           : Fire (also Enter key in simulator)
--   SA / +/-            : Switch weapon (Shotgun / Plasma)
--   SD switch           : God mode (invincible + infinite ammo)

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

local FOV_X = W * 0.85
local FOV_Y = VIEW_H * 0.95
local Z_NEAR = 0.35
local Z_FAR = 26.0
local ARENA_R = 14.0

-- ── Colors ────────────────────────────────────────────────────────────────────
local C_BLACK     = lcd.RGB(0, 0, 0)
local C_WHITE     = lcd.RGB(255, 255, 255)
local C_GRAY      = lcd.RGB(130, 130, 140)
local C_DKGRAY    = lcd.RGB(55, 55, 65)
local C_RED       = lcd.RGB(220, 40, 40)
local C_DKRED     = lcd.RGB(80, 10, 10)
local C_ORANGE    = lcd.RGB(255, 130, 20)
local C_YELL      = lcd.RGB(255, 220, 60)
local C_GREEN     = lcd.RGB(40, 210, 90)
local C_CYAN      = lcd.RGB(50, 220, 255)
local C_BLUE      = lcd.RGB(30, 110, 220)
local C_PURPLE    = lcd.RGB(110, 30, 130)

local C_FLOOR     = lcd.RGB(26, 18, 20)
local C_FLOOR_GLW = lcd.RGB(58, 20, 16)
local C_GRID      = lcd.RGB(85, 38, 32)
local C_GRID_FAR  = lcd.RGB(50, 22, 22)

local C_MOON      = lcd.RGB(220, 70, 35)
local C_MOON_HI   = lcd.RGB(255, 165, 80)
local C_CITADEL   = lcd.RGB(24, 12, 22)
local C_CIT_WIN   = lcd.RGB(255, 110, 25)

local C_HUD_BG    = lcd.RGB(16, 16, 20)
local C_HUD_LINE  = lcd.RGB(70, 70, 82)
local C_RADAR_BG  = lcd.RGB(12, 18, 14)

local C_GUN_DARK  = lcd.RGB(38, 42, 50)
local C_GUN_MID   = lcd.RGB(72, 78, 92)
local C_GUN_HI    = lcd.RGB(125, 135, 152)
local C_GUN_GRIP  = lcd.RGB(85, 52, 28)

local C_IMP_BODY  = lcd.RGB(165, 68, 32)
local C_IMP_DARK  = lcd.RGB(105, 38, 18)
local C_IMP_HORN  = lcd.RGB(215, 185, 130)
local C_CACO_BODY = lcd.RGB(190, 32, 42)
local C_CACO_DARK = lcd.RGB(120, 16, 24)
local C_KNIGHT_A  = lcd.RGB(85, 92, 108)
local C_KNIGHT_B  = lcd.RGB(50, 54, 66)

local SKY_BANDS = {
  lcd.RGB(14, 6, 24),
  lcd.RGB(28, 10, 34),
  lcd.RGB(52, 14, 34),
  lcd.RGB(86, 22, 26),
  lcd.RGB(128, 36, 22),
}

local PILLAR_SHADES = {}
for i = 1, 16 do
  local t = 1 - (i - 1) / 15
  local k = 0.25 + 0.75 * t
  PILLAR_SHADES[i] = {
    main = lcd.RGB(math.floor(95 * k), math.floor(88 * k), math.floor(96 * k)),
    side = lcd.RGB(math.floor(55 * k), math.floor(50 * k), math.floor(58 * k)),
    hi   = lcd.RGB(math.floor(145 * k), math.floor(135 * k), math.floor(145 * k)),
    rune = lcd.RGB(math.floor(255 * k), math.floor(100 * k), math.floor(25 * k)),
  }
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
  -- If circle would bleed onto HUD, fall back to a rounded rect inside viewport
  if cy + r >= VIEW_H then
    clipRect(cx - r, cy - r, r * 2, r * 2, col)
    return
  end
  setCol(col)
  lcd.drawFilledCircle(math.floor(cx), math.floor(cy), math.floor(r), CUSTOM_COLOR)
end

-- ── World & Entities ──────────────────────────────────────────────────────────
local pillars = {}
local enemies = {}
local projectiles = {}
local particles = {}
local pickups = {}
local drawList = {}

-- Precomputed 360-degree Hell Citadel skyline (24 segments)
local SKYLINE = {
  18, 32, 14, 42, 22, 12, 36, 48, 20, 16, 30, 24,
  14, 38, 26, 12, 44, 28, 16, 34, 22, 46, 18, 26,
}

-- Player state
local px, pz = 0.0, 0.0
local pa = 0.0
local cosA, sinA = 1.0, 0.0
local walkPhase = 0.0
local camY = 0.58

local HEALTH_MAX = 100
local AMMO_MAX = 40
local health = HEALTH_MAX
local ammo = 32
local score = 0
local kills = 0
local wave = 1
local weapon = 1 -- 1 = Shotgun, 2 = Plasma Rifle
local fireCD = 0
local muzzleT = 0
local recoil = 0
local hitFlashT = 0
local healFlashT = 0
local hitMarkerT = 0
local waveBannerT = 90
local dead = false
local godMode = false
local inSplash = true
local splashT = 0
local gameTick = 0

-- FPS
local fpsCount = 0
local fpsLast = getTime()
local fpsVal = 0

-- Input state
local stickRot, stickFwd, stickStrafe = 0, 0, 0
local sfPrev = false
local swPrev = false
local firePressed = false
local switchPressed = false

local DEAD = 45
local ROT_SPEED = 0.065
local MOV_SPEED = 0.14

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
  if math.abs(v) <= DEAD then return 0 end
  local sign = (v > 0) and 1 or -1
  local mag = (math.abs(v) - DEAD) / (1024 - DEAD)
  if mag > 1 then mag = 1 end
  return sign * mag
end

local function updateAngleCache()
  cosA = math.cos(pa)
  sinA = math.sin(pa)
end

-- Transform world (wx, wz) to camera space (cx, cz)
-- Forward = (cosA, sinA), Right = (-sinA, cosA)
local function toCam(wx, wz)
  local dx = wx - px
  local dz = wz - pz
  local cz = dx * cosA + dz * sinA
  local cx = -dx * sinA + dz * cosA
  return cx, cz
end

local function projX(cx, cz)
  return HALF_W + (cx / cz) * FOV_X
end

local function projY(wy, cz)
  return HORIZON_Y - ((wy - camY) / cz) * FOV_Y
end

local function collidesWorld(x, z, rad)
  if x < -ARENA_R + rad or x > ARENA_R - rad or z < -ARENA_R + rad or z > ARENA_R - rad then
    return true
  end
  for i = 1, #pillars do
    local p = pillars[i]
    local pr = p.r + rad
    if math.abs(x - p.x) < pr and math.abs(z - p.z) < pr then
      return true
    end
  end
  return false
end

local function spawnParticles(wx, wy, wz, col, count, speed)
  for _ = 1, count do
    local a = math.random() * math.pi * 2
    local sp = (0.3 + math.random() * 0.7) * speed
    particles[#particles + 1] = {
      x = wx,
      y = wy,
      z = wz,
      vx = math.cos(a) * sp,
      vy = (0.2 + math.random() * 0.8) * speed,
      vz = math.sin(a) * sp,
      col = col,
      life = 12 + math.random(0, 10),
      maxLife = 22,
      size = 0.08 + math.random() * 0.08,
    }
  end
end

local function spawnWave(w)
  enemies = {}
  local count = 4 + w * 2
  if count > 14 then count = 14 end
  for i = 1, count do
    local ang = (i / count) * math.pi * 2 + (math.random() - 0.5) * 0.3
    local dist = 7.5 + math.random() * 5.0
    local ex = clamp(math.cos(ang) * dist, -ARENA_R + 1.2, ARENA_R - 1.2)
    local ez = clamp(math.sin(ang) * dist, -ARENA_R + 1.2, ARENA_R - 1.2)
    if collidesWorld(ex, ez, 0.6) then
      ex = ex * 0.65
      ez = ez * 0.65
    end
    local kind = "imp"
    local hp = 30 + (w - 1) * 5
    local wy = 0.0
    local spd = 0.032 + w * 0.003
    if w >= 2 and i % 4 == 0 then
      kind = "knight"
      hp = 70 + (w - 2) * 15
      spd = 0.024 + w * 0.002
    elseif i % 3 == 0 then
      kind = "caco"
      hp = 40 + (w - 1) * 6
      wy = 0.65
      spd = 0.036 + w * 0.003
    end
    enemies[#enemies + 1] = {
      x = ex,
      y = wy,
      z = ez,
      kind = kind,
      hp = hp,
      maxHp = hp,
      spd = spd,
      cool = math.random(25, 80),
      flash = 0,
      phase = math.random() * 6.28,
    }
  end
  waveBannerT = 90
end

local function initArena()
  pillars = {}
  -- Outer ring of 8 tech-obelisks
  for i = 0, 7 do
    local a = (i / 8) * math.pi * 2 + 0.2
    local d = 8.5
    pillars[#pillars + 1] = {
      x = math.cos(a) * d,
      z = math.sin(a) * d,
      r = 0.65,
      h = 2.4,
      runeCol = (i % 2 == 0) and C_ORANGE or C_CYAN,
    }
  end
  -- 4 inner cover pillars
  local inner = { { -3.8, -3.8 }, { 3.8, -3.8 }, { -3.8, 3.8 }, { 3.8, 3.8 } }
  for i = 1, #inner do
    pillars[#pillars + 1] = {
      x = inner[i][1],
      z = inner[i][2],
      r = 0.55,
      h = 1.9,
      runeCol = C_RED,
    }
  end
end

local function resetGame()
  px, pz = 0.0, 0.0
  pa = 0.0
  updateAngleCache()
  walkPhase = 0.0
  camY = 0.58
  health = HEALTH_MAX
  ammo = 32
  score = 0
  kills = 0
  wave = 1
  weapon = 1
  fireCD = 0
  muzzleT = 0
  recoil = 0
  hitFlashT = 0
  healFlashT = 0
  hitMarkerT = 0
  dead = false
  projectiles = {}
  particles = {}
  pickups = {
    { x = 0, z = 5.5, kind = "ammo", alive = true, timer = 0 },
    { x = 0, z = -5.5, kind = "health", alive = true, timer = 0 },
    { x = 5.5, z = 0, kind = "ammo", alive = true, timer = 0 },
    { x = -5.5, z = 0, kind = "health", alive = true, timer = 0 },
  }
  initArena()
  spawnWave(1)
end

local function init()
  resetGame()
end

-- ── Input ─────────────────────────────────────────────────────────────────────
local function readInput(event)
  local lsx = safeGet("ch1")
  local rsy = safeGet("ch2")
  local rsx = safeGet("ch4")
  local sf  = safeGet("sf")
  local sa  = safeGet("sa")
  local sd  = safeGet("sd")

  stickRot = normStick(lsx)
  stickFwd = normStick(rsy)
  stickStrafe = normStick(rsx)
  godMode = (sd > 512)

  local sfNow = sf > 512
  firePressed = (sfNow and not sfPrev)
  if weapon == 2 and sfNow then
    firePressed = true -- Plasma supports held-trigger autofire
  end
  sfPrev = sfNow

  local swNow = sa > 512
  switchPressed = (swNow ~= swPrev)
  swPrev = swNow

  if event then
    local evtEnter = rawget(_G, "EVT_VIRTUAL_ENTER")
    local evtNext  = rawget(_G, "EVT_VIRTUAL_NEXT")
    local evtPrev  = rawget(_G, "EVT_VIRTUAL_PREV")
    if evtEnter and event == evtEnter then firePressed = true end
    if (evtNext and event == evtNext) or (evtPrev and event == evtPrev) then
      switchPressed = true
    end
  end
end

-- ── Combat & Simulation ───────────────────────────────────────────────────────
local function fireWeapon()
  if fireCD > 0 then return end
  if not godMode and ammo <= 0 then
    -- Auto-switch / emergency dry-click reload trickle
    return
  end

  if weapon == 1 then
    -- Shotgun: 5-pellet spread hitscan + visible tracer bolts
    if not godMode then ammo = ammo - 1 end
    fireCD = 14
    muzzleT = 5
    recoil = 10
    local spreadAngles = { -0.09, -0.045, 0.0, 0.045, 0.09 }
    local hitAny = false
    for s = 1, #spreadAngles do
      local ang = pa + spreadAngles[s]
      local dx = math.cos(ang)
      local dz = math.sin(ang)
      local bestD = 18.0
      local hitEnemy = nil
      -- Check pillars first
      for i = 1, #pillars do
        local p = pillars[i]
        local vx, vz = p.x - px, p.z - pz
        local proj = vx * dx + vz * dz
        if proj > 0 and proj < bestD then
          local perp = math.abs(vx * (-dz) + vz * dx)
          if perp < p.r then
            bestD = proj
          end
        end
      end
      -- Check enemies
      for i = 1, #enemies do
        local e = enemies[i]
        local vx, vz = e.x - px, e.z - pz
        local proj = vx * dx + vz * dz
        if proj > 0.3 and proj < bestD then
          local perp = math.abs(vx * (-dz) + vz * dx)
          local hitR = (e.kind == "knight") and 0.65 or 0.52
          if perp < hitR then
            bestD = proj
            hitEnemy = e
          end
        end
      end
      if hitEnemy then
        hitEnemy.hp = hitEnemy.hp - 12
        hitEnemy.flash = 4
        hitAny = true
        spawnParticles(
          px + dx * bestD,
          hitEnemy.y + 0.65,
          pz + dz * bestD,
          C_RED, 3, 0.07
        )
      else
        spawnParticles(px + dx * bestD, 0.5, pz + dz * bestD, C_YELL, 2, 0.06)
      end
    end
    if hitAny then hitMarkerT = 6 end
  else
    -- Plasma Rifle: fast glowing cyan bolt
    if not godMode then ammo = ammo - 1 end
    fireCD = 6
    muzzleT = 3
    recoil = 5
    projectiles[#projectiles + 1] = {
      x = px + cosA * 0.5,
      y = 0.48,
      z = pz + sinA * 0.5,
      vx = cosA * 0.55,
      vy = 0.0,
      vz = sinA * 0.55,
      friendly = true,
      col = C_CYAN,
      core = C_WHITE,
      dmg = 22,
      life = 45,
    }
  end
end

local function updateSimulation()
  gameTick = gameTick + 1
  if fireCD > 0 then fireCD = fireCD - 1 end
  if muzzleT > 0 then muzzleT = muzzleT - 1 end
  if recoil > 0 then recoil = math.max(0, recoil - 1.5) end
  if hitFlashT > 0 then hitFlashT = hitFlashT - 1 end
  if healFlashT > 0 then healFlashT = healFlashT - 1 end
  if hitMarkerT > 0 then hitMarkerT = hitMarkerT - 1 end
  if waveBannerT > 0 then waveBannerT = waveBannerT - 1 end

  if switchPressed then
    weapon = (weapon == 1) and 2 or 1
  end

  -- Player rotation & movement
  if stickRot ~= 0 then
    pa = pa + stickRot * ROT_SPEED
    updateAngleCache()
  end

  local mvx = (cosA * stickFwd - sinA * stickStrafe) * MOV_SPEED
  local mvz = (sinA * stickFwd + cosA * stickStrafe) * MOV_SPEED
  if mvx ~= 0 or mvz ~= 0 then
    if not collidesWorld(px + mvx, pz, 0.45) then px = px + mvx end
    if not collidesWorld(px, pz + mvz, 0.45) then pz = pz + mvz end
    walkPhase = walkPhase + 0.28
    camY = 0.58 + math.sin(walkPhase) * 0.035
  else
    camY = 0.58
  end

  if firePressed then
    fireWeapon()
  end

  -- Slow ammo regeneration when completely empty so player is never soft-locked
  if ammo <= 0 and (gameTick % 20 == 0) then
    ammo = 4
  end

  -- Pickups
  for i = 1, #pickups do
    local pk = pickups[i]
    if pk.alive then
      local dx, dz = pk.x - px, pk.z - pz
      if dx * dx + dz * dz < 0.75 * 0.75 then
        if pk.kind == "health" and health < HEALTH_MAX then
          health = math.min(HEALTH_MAX, health + 25)
          healFlashT = 10
          pk.alive = false
          pk.timer = 220
        elseif pk.kind == "ammo" and ammo < AMMO_MAX then
          ammo = math.min(AMMO_MAX, ammo + 16)
          healFlashT = 6
          pk.alive = false
          pk.timer = 200
        end
      end
    else
      pk.timer = pk.timer - 1
      if pk.timer <= 0 then pk.alive = true end
    end
  end

  -- Enemies
  local i = #enemies
  while i >= 1 do
    local e = enemies[i]
    if e.hp <= 0 then
      local pcol = (e.kind == "caco") and C_CACO_BODY or C_ORANGE
      spawnParticles(e.x, e.y + 0.6, e.z, pcol, 10, 0.14)
      spawnParticles(e.x, e.y + 0.6, e.z, C_YELL, 5, 0.10)
      kills = kills + 1
      score = score + ((e.kind == "knight") and 250 or 100)
      table.remove(enemies, i)
    else
      if e.flash > 0 then e.flash = e.flash - 1 end
      e.phase = e.phase + 0.12
      local dx, dz = px - e.x, pz - e.z
      local d2 = dx * dx + dz * dz
      local d = math.sqrt(d2)
      if d > 2.2 then
        local nx = (dx / d) * e.spd
        local nz = (dz / d) * e.spd
        if not collidesWorld(e.x + nx, e.z, 0.45) then e.x = e.x + nx end
        if not collidesWorld(e.x, e.z + nz, 0.45) then e.z = e.z + nz end
      elseif not godMode and d < 1.1 and (gameTick % 20 == 0) then
        health = math.max(0, health - 8)
        hitFlashT = 10
      end

      -- Ranged attack
      e.cool = e.cool - 1
      if e.cool <= 0 and d < 16.0 and d > 1.5 then
        e.cool = (e.kind == "knight") and 55 or 75
        local spd = (e.kind == "caco") and 0.20 or 0.17
        local inv = 1 / d
        local pcol = (e.kind == "caco") and C_CYAN or C_ORANGE
        local pcore = (e.kind == "caco") and C_WHITE or C_YELL
        projectiles[#projectiles + 1] = {
          x = e.x,
          y = e.y + 0.65,
          z = e.z,
          vx = dx * inv * spd,
          vy = (0.45 - (e.y + 0.65)) * inv * spd,
          vz = dz * inv * spd,
          friendly = false,
          col = pcol,
          core = pcore,
          dmg = (e.kind == "knight") and 14 or 9,
          life = 95,
        }
      end
    end
    i = i - 1
  end

  if #enemies == 0 then
    wave = wave + 1
    ammo = math.min(AMMO_MAX, ammo + 12)
    spawnWave(wave)
  end

  -- Projectiles
  local j = #projectiles
  while j >= 1 do
    local pr = projectiles[j]
    pr.x = pr.x + pr.vx
    pr.y = pr.y + pr.vy
    pr.z = pr.z + pr.vz
    pr.life = pr.life - 1
    local removePr = (pr.life <= 0)

    if not removePr and collidesWorld(pr.x, pr.z, 0.18) then
      spawnParticles(pr.x, pr.y, pr.z, pr.col, 4, 0.08)
      removePr = true
    end

    if not removePr then
      if pr.friendly then
        for k = 1, #enemies do
          local e = enemies[k]
          local dx, dz = e.x - pr.x, e.z - pr.z
          local hr = (e.kind == "knight") and 0.68 or 0.55
          if dx * dx + dz * dz < hr * hr then
            e.hp = e.hp - pr.dmg
            e.flash = 4
            hitMarkerT = 6
            spawnParticles(pr.x, pr.y, pr.z, C_CYAN, 5, 0.10)
            removePr = true
            break
          end
        end
      else
        local dx, dz = px - pr.x, pz - pr.z
        if dx * dx + dz * dz < 0.48 * 0.48 then
          if not godMode then
            health = math.max(0, health - pr.dmg)
            hitFlashT = 12
          end
          removePr = true
        end
      end
    end

    if removePr then table.remove(projectiles, j) end
    j = j - 1
  end

  -- Particles
  local p = #particles
  while p >= 1 do
    local pt = particles[p]
    pt.x = pt.x + pt.vx
    pt.y = pt.y + pt.vy
    pt.z = pt.z + pt.vz
    pt.vy = pt.vy - 0.012
    if pt.y < 0.05 then pt.y = 0.05; pt.vy = -pt.vy * 0.3 end
    pt.life = pt.life - 1
    if pt.life <= 0 then table.remove(particles, p) end
    p = p - 1
  end

  if health <= 0 then
    dead = true
  end
end

-- ── 3D Rendering ──────────────────────────────────────────────────────────────
local function renderSkyAndFloor()
  local bandH = math.ceil(HORIZON_Y / #SKY_BANDS)
  for i = 1, #SKY_BANDS do
    clipRect(0, (i - 1) * bandH, W, bandH, SKY_BANDS[i])
  end

  -- Blood moon (wraps 360 deg with pa)
  local twoPi = math.pi * 2
  local moonRel = ((0.6 - pa + math.pi) % twoPi) - math.pi
  if math.abs(moonRel) < 1.0 then
    local mx = HALF_W + moonRel * (W * 0.7)
    local my = math.floor(HORIZON_Y * 0.36)
    drawCircleClip(mx, my, 18, C_MOON)
    drawCircleClip(mx - 4, my - 4, 11, C_MOON_HI)
  end

  -- Parallax Hell Citadel skyline
  local segN = #SKYLINE
  local segW = math.ceil(W / 10) + 2
  local span = twoPi / segN
  local baseIdx = math.floor((pa % twoPi) / span)
  local frac = ((pa % twoPi) / span) - baseIdx
  for s = -1, 11 do
    local idx = ((baseIdx + s) % segN) + 1
    local h = SKYLINE[idx]
    local sx = math.floor((s - frac) * (W / 10))
    clipRect(sx, HORIZON_Y - h, segW, h, C_CITADEL)
    if h >= 32 then
      clipRect(sx + 6, HORIZON_Y - h + 8, 4, 6, C_CIT_WIN)
    end
  end

  -- Floor + horizon glow
  clipRect(0, HORIZON_Y, W, VIEW_H - HORIZON_Y, C_FLOOR)
  clipRect(0, HORIZON_Y, W, 10, C_FLOOR_GLW)

  -- 3D perspective floor grid (no raycaster!)
  local STEP = 2.0
  local gx0 = math.floor(px / STEP) * STEP
  local gz0 = math.floor(pz / STEP) * STEP

  local function drawClippedWorldSeg(x1, z1, x2, z2, col)
    local cx1, cz1 = toCam(x1, z1)
    local cx2, cz2 = toCam(x2, z2)
    if cz1 < Z_NEAR and cz2 < Z_NEAR then return end
    if cz1 < Z_NEAR then
      local t = (Z_NEAR - cz1) / (cz2 - cz1)
      cx1 = cx1 + (cx2 - cx1) * t
      cz1 = Z_NEAR
    elseif cz2 < Z_NEAR then
      local t = (Z_NEAR - cz2) / (cz1 - cz2)
      cx2 = cx2 + (cx1 - cx2) * t
      cz2 = Z_NEAR
    end
    drawLine3D(projX(cx1, cz1), projY(0, cz1), projX(cx2, cz2), projY(0, cz2), col)
  end

  for g = -8, 8, 2 do
    local col = (math.abs(g) > 5) and C_GRID_FAR or C_GRID
    drawClippedWorldSeg(gx0 + g, gz0 - 10, gx0 + g, gz0 + 10, col)
    drawClippedWorldSeg(gx0 - 10, gz0 + g, gx0 + 10, gz0 + g, col)
  end
end

local function drawPillar(item)
  local cz = item.cz
  local sx = projX(item.cx, cz)
  local yTop = projY(item.p.h, cz)
  local yBot = projY(0, cz)
  local ph = yBot - yTop
  local pw = (item.p.r * 2 / cz) * FOV_X
  if pw < 2 or ph < 2 then return end

  local shadeIdx = clamp(math.floor((cz / Z_FAR) * 15) + 1, 1, 16)
  local sh = PILLAR_SHADES[shadeIdx]
  local x0 = sx - pw * 0.5
  local sideW = math.max(2, math.floor(pw * 0.24))

  clipRect(x0, yTop, pw, ph, sh.main)
  clipRect(x0 + pw - sideW, yTop, sideW, ph, sh.side)
  clipRect(x0, yTop, math.max(1, math.floor(pw * 0.12)), ph, sh.hi)
  -- Glowing rune band
  local runeY = yTop + math.floor(ph * 0.28)
  local runeH = math.max(2, math.floor(ph * 0.08))
  clipRect(x0 + 2, runeY, pw - 4, runeH, item.p.runeCol)
  -- Base trim
  clipRect(x0 - 2, yBot - math.max(2, math.floor(ph * 0.07)), pw + 4, math.max(2, math.floor(ph * 0.07)), sh.side)
end

local function drawEnemy(item)
  local e = item.e
  local cz = item.cz
  local sx = projX(item.cx, cz)
  local bob = (e.kind == "caco") and (math.sin(e.phase) * 0.10) or 0
  local baseY = e.y + bob
  local hScale = (e.kind == "knight") and 1.35 or ((e.kind == "caco") and 0.95 or 1.05)
  local yTop = projY(baseY + hScale, cz)
  local yBot = projY(baseY, cz)
  local sh = yBot - yTop
  if sh < 4 then return end
  local sw = sh * 0.85
  local hit = (e.flash > 0)

  if e.kind == "caco" then
    local r = math.floor(sw * 0.48)
    local cy = math.floor((yTop + yBot) * 0.5)
    local bodyCol = hit and C_WHITE or C_CACO_BODY
    local darkCol = hit and C_YELL or C_CACO_DARK
    drawCircleClip(sx, cy, r, darkCol)
    drawCircleClip(sx - math.floor(r * 0.1), cy - math.floor(r * 0.1), math.floor(r * 0.86), bodyCol)
    -- Horns
    clipRect(sx - r, cy - r - math.max(2, math.floor(r * 0.25)), math.max(2, math.floor(r * 0.3)), math.max(2, math.floor(r * 0.45)), C_IMP_HORN)
    clipRect(sx + r - math.max(2, math.floor(r * 0.3)), cy - r - math.max(2, math.floor(r * 0.25)), math.max(2, math.floor(r * 0.3)), math.max(2, math.floor(r * 0.45)), C_IMP_HORN)
    -- Cyclops eye
    drawCircleClip(sx, cy - math.floor(r * 0.18), math.max(2, math.floor(r * 0.28)), C_CYAN)
    drawCircleClip(sx, cy - math.floor(r * 0.18), math.max(1, math.floor(r * 0.12)), C_BLACK)
    -- Mouth & teeth
    local mw = math.floor(r * 0.9)
    local mh = math.max(2, math.floor(r * 0.28))
    clipRect(sx - mw * 0.5, cy + math.floor(r * 0.25), mw, mh, C_BLACK)
    clipRect(sx - mw * 0.4, cy + math.floor(r * 0.25), math.max(1, math.floor(mw * 0.15)), math.max(1, math.floor(mh * 0.5)), C_WHITE)
    clipRect(sx + mw * 0.2, cy + math.floor(r * 0.25), math.max(1, math.floor(mw * 0.15)), math.max(1, math.floor(mh * 0.5)), C_WHITE)
  else
    local bodyCol = hit and C_WHITE or ((e.kind == "knight") and C_KNIGHT_A or C_IMP_BODY)
    local darkCol = hit and C_YELL or ((e.kind == "knight") and C_KNIGHT_B or C_IMP_DARK)
    local eyeCol  = (e.kind == "knight") and C_RED or C_YELL
    local swing = math.floor(math.sin(e.phase) * sh * 0.08)

    local headW = sw * 0.36
    local headH = sh * 0.24
    local torsoW = sw * 0.52
    local torsoH = sh * 0.42
    local legW = sw * 0.18
    local legH = sh * 0.34

    -- Horns
    local hornH = math.max(2, math.floor(headH * 0.45))
    clipRect(sx - headW * 0.5, yTop - hornH + 2, math.max(2, headW * 0.22), hornH, C_IMP_HORN)
    clipRect(sx + headW * 0.5 - math.max(2, headW * 0.22), yTop - hornH + 2, math.max(2, headW * 0.22), hornH, C_IMP_HORN)
    -- Head & glowing eyes
    clipRect(sx - headW * 0.5, yTop, headW, headH, bodyCol)
    local eyeS = math.max(2, math.floor(headW * 0.2))
    clipRect(sx - headW * 0.28, yTop + headH * 0.35, eyeS, eyeS, eyeCol)
    clipRect(sx + headW * 0.12, yTop + headH * 0.35, eyeS, eyeS, eyeCol)
    -- Torso & armor/chest
    local ty = yTop + headH
    clipRect(sx - torsoW * 0.5, ty, torsoW, torsoH, bodyCol)
    clipRect(sx - torsoW * 0.3, ty + torsoH * 0.15, torsoW * 0.6, torsoH * 0.5, darkCol)
    -- Arms
    local armW = sw * 0.18
    clipRect(sx - torsoW * 0.5 - armW, ty + swing, armW, torsoH * 0.85, darkCol)
    clipRect(sx + torsoW * 0.5, ty - swing, armW, torsoH * 0.85, darkCol)
    -- Legs
    local ly = ty + torsoH
    clipRect(sx - torsoW * 0.42, ly, legW, legH, darkCol)
    clipRect(sx + torsoW * 0.42 - legW, ly, legW, legH, darkCol)
  end

  -- Mini HP bar above damaged enemies
  if e.hp < e.maxHp and sh > 14 then
    local bw = math.max(12, math.floor(sw * 0.7))
    local bx = sx - bw * 0.5
    local by = yTop - 7
    clipRect(bx, by, bw, 3, C_DKRED)
    clipRect(bx, by, math.floor(bw * (e.hp / e.maxHp)), 3, C_RED)
  end
end

local function drawProjectile(item)
  local pr = item.pr
  local sx = projX(item.cx, item.cz)
  local sy = projY(pr.y, item.cz)
  local r = math.max(2, math.floor((0.18 / item.cz) * FOV_Y))
  drawCircleClip(sx, sy, r, pr.col)
  drawCircleClip(sx, sy, math.max(1, math.floor(r * 0.5)), pr.core)
end

local function drawPickup(item)
  local pk = item.pk
  local sx = projX(item.cx, item.cz)
  local sy = projY(0.25 + math.sin(gameTick * 0.1) * 0.06, item.cz)
  local sz = math.max(4, math.floor((0.36 / item.cz) * FOV_Y))
  local x0, y0 = sx - sz * 0.5, sy - sz * 0.5
  if pk.kind == "health" then
    clipRect(x0, y0, sz, sz, C_WHITE)
    local t = math.max(2, math.floor(sz * 0.25))
    clipRect(sx - t * 0.5, y0 + 2, t, sz - 4, C_RED)
    clipRect(x0 + 2, sy - t * 0.5, sz - 4, t, C_RED)
  else
    clipRect(x0, y0, sz, sz, C_YELL)
    clipRect(x0 + 2, y0 + 2, sz - 4, sz - 4, C_ORANGE)
  end
end

local function drawParticle(item)
  local pt = item.pt
  local sx = projX(item.cx, item.cz)
  local sy = projY(pt.y, item.cz)
  local r = math.max(1, math.floor((pt.size / item.cz) * FOV_Y))
  clipRect(sx - r, sy - r, r * 2, r * 2, pt.col)
end

local function renderWorldEntities()
  drawList = {}
  local n = 0

  for i = 1, #pillars do
    local p = pillars[i]
    local cx, cz = toCam(p.x, p.z)
    if cz > Z_NEAR and cz < Z_FAR then
      n = n + 1
      drawList[n] = { kind = 1, cz = cz, cx = cx, p = p }
    end
  end
  for i = 1, #enemies do
    local e = enemies[i]
    local cx, cz = toCam(e.x, e.z)
    if cz > Z_NEAR and cz < Z_FAR then
      n = n + 1
      drawList[n] = { kind = 2, cz = cz, cx = cx, e = e }
    end
  end
  for i = 1, #projectiles do
    local pr = projectiles[i]
    local cx, cz = toCam(pr.x, pr.z)
    if cz > Z_NEAR and cz < Z_FAR then
      n = n + 1
      drawList[n] = { kind = 3, cz = cz, cx = cx, pr = pr }
    end
  end
  for i = 1, #pickups do
    local pk = pickups[i]
    if pk.alive then
      local cx, cz = toCam(pk.x, pk.z)
      if cz > Z_NEAR and cz < Z_FAR then
        n = n + 1
        drawList[n] = { kind = 4, cz = cz, cx = cx, pk = pk }
      end
    end
  end
  for i = 1, #particles do
    local pt = particles[i]
    local cx, cz = toCam(pt.x, pt.z)
    if cz > Z_NEAR and cz < Z_FAR then
      n = n + 1
      drawList[n] = { kind = 5, cz = cz, cx = cx, pt = pt }
    end
  end

  table.sort(drawList, function(a, b) return a.cz > b.cz end)

  for i = 1, n do
    local item = drawList[i]
    local k = item.kind
    if k == 1 then
      drawPillar(item)
    elseif k == 2 then
      drawEnemy(item)
    elseif k == 3 then
      drawProjectile(item)
    elseif k == 4 then
      drawPickup(item)
    else
      drawParticle(item)
    end
  end
end

local function renderCrosshairAndWeapon()
  -- Dynamic crosshair
  local cx, cy = HALF_W, HORIZON_Y
  local chCol = (hitMarkerT > 0) and C_RED or C_WHITE
  local gap = (weapon == 1) and 6 or 4
  clipRect(cx - gap - 6, cy, 6, 2, chCol)
  clipRect(cx + gap, cy, 6, 2, chCol)
  clipRect(cx, cy - gap - 6, 2, 6, chCol)
  clipRect(cx, cy + gap, 2, 6, chCol)

  -- Weapon bob + recoil
  local bobX = math.floor(math.sin(walkPhase * 0.5) * 6)
  local bobY = math.floor(math.abs(math.cos(walkPhase * 0.5)) * 4 + recoil)
  local gx = HALF_W - 26 + bobX
  local gy = VIEW_H - 46 + bobY

  -- Muzzle flash
  if muzzleT > 0 then
    local fx = gx + 26
    local fy = gy - 8
    local fCol = (weapon == 1) and C_YELL or C_CYAN
    local fCore = (weapon == 1) and C_ORANGE or C_WHITE
    drawCircleClip(fx, fy, 16, fCol)
    drawCircleClip(fx, fy, 9, fCore)
  end

  if weapon == 1 then
    -- Double-barrel Shotgun
    clipRect(gx + 10, gy - 12, 14, 24, C_GUN_MID)
    clipRect(gx + 28, gy - 12, 14, 24, C_GUN_MID)
    clipRect(gx + 12, gy - 12, 4, 24, C_GUN_HI)
    clipRect(gx + 30, gy - 12, 4, 24, C_GUN_HI)
    clipRect(gx + 6, gy + 10, 40, 26, C_GUN_DARK)
    clipRect(gx + 14, gy + 28, 24, 20, C_GUN_GRIP)
  else
    -- Plasma Rifle
    clipRect(gx + 14, gy - 14, 24, 28, C_GUN_DARK)
    clipRect(gx + 18, gy - 10, 16, 18, C_BLUE)
    clipRect(gx + 22, gy - 6, 8, 12, C_CYAN)
    clipRect(gx + 8, gy + 12, 36, 30, C_GUN_MID)
    clipRect(gx + 12, gy + 16, 28, 6, C_GUN_HI)
  end
end

local function renderHUD()
  hudRect(0, HUD_Y, W, HUD_H, C_HUD_BG)
  hudRect(0, HUD_Y, W, 2, C_HUD_LINE)

  -- Marine helmet/face on left
  local fx, fy = 28, HUD_Y + 28
  local faceCol = godMode and C_YELL or ((health > 60) and C_GREEN or ((health > 25) and C_YELL or C_RED))
  setCol(C_DKGRAY)
  lcd.drawFilledCircle(fx, fy, 18, CUSTOM_COLOR)
  setCol(faceCol)
  lcd.drawCircle(fx, fy, 18, CUSTOM_COLOR)
  hudRect(fx - 10, fy - 7, 20, 7, faceCol)
  hudRect(fx - 6, fy + 6, 12, 3, (hitFlashT > 0) and C_RED or C_WHITE)

  -- Health bar
  local bx = 58
  setCol(C_WHITE)
  lcd.drawText(bx, HUD_Y + 6, string.format("HP %d", health), SMLSIZE + CUSTOM_COLOR)
  hudRect(bx, HUD_Y + 22, 110, 10, C_DKRED)
  hudRect(bx, HUD_Y + 22, math.floor(110 * (health / HEALTH_MAX)), 10, godMode and C_YELL or C_RED)
  setCol(godMode and C_YELL or C_GRAY)
  lcd.drawText(bx, HUD_Y + 36, godMode and string.format("WAVE %d  GOD", wave) or string.format("WAVE %d", wave), SMLSIZE + CUSTOM_COLOR)

  -- Ammo & Weapon
  local ax = 185
  local wName = (weapon == 1) and "SHOTGUN" or "PLASMA"
  setCol(C_YELL)
  lcd.drawText(ax, HUD_Y + 6, string.format("%s: %d", wName, ammo), SMLSIZE + CUSTOM_COLOR)
  hudRect(ax, HUD_Y + 22, 110, 10, C_DKGRAY)
  hudRect(ax, HUD_Y + 22, math.floor(110 * math.min(1, ammo / AMMO_MAX)), 10, (weapon == 1) and C_ORANGE or C_CYAN)
  setCol(C_WHITE)
  lcd.drawText(ax, HUD_Y + 36, string.format("SCORE %d", score), SMLSIZE + CUSTOM_COLOR)

  -- Top-down Arena Minimap on right
  local mmSize = 48
  local mmX = W - mmSize - 6
  local mmY = HUD_Y + 4
  local mmCx = mmX + mmSize * 0.5
  local mmCy = mmY + mmSize * 0.5
  local scale = (mmSize * 0.5 - 3) / ARENA_R
  hudRect(mmX, mmY, mmSize, mmSize, C_RADAR_BG)
  setCol(C_HUD_LINE)
  lcd.drawRectangle(mmX, mmY, mmSize, mmSize, CUSTOM_COLOR)

  for i = 1, #pillars do
    local p = pillars[i]
    hudRect(mmCx + p.x * scale - 1, mmCy + p.z * scale - 1, 3, 3, C_GRAY)
  end
  for i = 1, #pickups do
    local pk = pickups[i]
    if pk.alive then
      local pcol = (pk.kind == "health") and C_GREEN or C_YELL
      hudRect(mmCx + pk.x * scale - 1, mmCy + pk.z * scale - 1, 2, 2, pcol)
    end
  end
  for i = 1, #projectiles do
    local pr = projectiles[i]
    if not pr.friendly then
      hudRect(mmCx + pr.x * scale, mmCy + pr.z * scale, 2, 2, pr.col)
    end
  end
  for i = 1, #enemies do
    local e = enemies[i]
    local sz = (e.kind == "knight") and 4 or 3
    hudRect(mmCx + e.x * scale - 1, mmCy + e.z * scale - 1, sz, sz, C_RED)
  end

  local pmx = math.floor(mmCx + px * scale)
  local pmy = math.floor(mmCy + pz * scale)
  setCol(C_WHITE)
  lcd.drawLine(pmx, pmy, math.floor(pmx + cosA * 6), math.floor(pmy + sinA * 6), SOLID_STYLE, CUSTOM_COLOR)
  hudRect(pmx - 1, pmy - 1, 3, 3, C_GREEN)
end

local function renderOverlays()
  -- Screen edge hit / heal flash (fast border strips instead of full-screen dither)
  if hitFlashT > 0 then
    clipRect(0, 0, W, 6, C_RED)
    clipRect(0, VIEW_H - 6, W, 6, C_RED)
    clipRect(0, 0, 6, VIEW_H, C_RED)
    clipRect(W - 6, 0, 6, VIEW_H, C_RED)
  elseif healFlashT > 0 then
    clipRect(0, 0, W, 4, C_GREEN)
    clipRect(0, VIEW_H - 4, W, 4, C_GREEN)
  end

  if waveBannerT > 0 then
    setCol(C_YELL)
    lcd.drawText(HALF_W, 24, string.format("WAVE %d", wave), CENTER + MIDSIZE + CUSTOM_COLOR)
  end

  setCol(C_WHITE)
  lcd.drawText(W - 4, 2, string.format("%d FPS", fpsVal), RIGHT + SMLSIZE + CUSTOM_COLOR)
end

local function renderSplash()
  lastCol = -1
  hudRect(0, 0, W, H, C_BLACK)
  setCol(C_RED)
  lcd.drawText(HALF_W, math.floor(H * 0.28), "HELLGATE 3D", CENTER + DBLSIZE + CUSTOM_COLOR)
  setCol(C_ORANGE)
  lcd.drawText(HALF_W, math.floor(H * 0.48), "True 3D Perspective Shooter", CENTER + SMLSIZE + CUSTOM_COLOR)
  if (splashT % 36) < 22 then
    setCol(C_YELL)
    lcd.drawText(HALF_W, math.floor(H * 0.66), "MOVE STICK TO ENTER", CENTER + SMLSIZE + CUSTOM_COLOR)
  end
end

local function renderGameOver()
  clipRect(HALF_W - 110, math.floor(VIEW_H * 0.28), 220, 84, C_BLACK)
  setCol(C_RED)
  lcd.drawRectangle(HALF_W - 110, math.floor(VIEW_H * 0.28), 220, 84, CUSTOM_COLOR)
  lcd.drawText(HALF_W, math.floor(VIEW_H * 0.33), "YOU DIED", CENTER + DBLSIZE + CUSTOM_COLOR)
  setCol(C_YELL)
  lcd.drawText(HALF_W, math.floor(VIEW_H * 0.50), string.format("WAVE %d  SCORE %d", wave, score), CENTER + SMLSIZE + CUSTOM_COLOR)
  setCol(C_WHITE)
  lcd.drawText(HALF_W, math.floor(VIEW_H * 0.60), "FLIP SF TO RESTART", CENTER + SMLSIZE + CUSTOM_COLOR)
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
    if math.abs(stickRot) > 0 or math.abs(stickFwd) > 0 or math.abs(stickStrafe) > 0 or firePressed or splashT > 150 then
      inSplash = false
    end
    renderSplash()
    return 0
  end

  if dead then
    if firePressed then
      resetGame()
    end
  else
    updateSimulation()
  end

  lastCol = -1
  renderSkyAndFloor()
  renderWorldEntities()
  renderCrosshairAndWeapon()
  renderHUD()
  renderOverlays()
  if dead then renderGameOver() end

  return 0
end

return { init = init, run = run }
