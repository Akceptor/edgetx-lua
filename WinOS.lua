-- TNS|WinOS|TNE
-- Windows-like OS Simulation for EdgeTX Color Touch Radios (TOOLS script)
-- Features: Desktop icons ("My Radio" file manager in top-left), Start Menu,
-- Taskbar with Clock & Window switcher, Wallpaper chooser (themes + images),
-- Built-in Notepad (with touch keyboard), Calculator, System Info, and Tools Runner.

local W = LCD_W or 480
local H = LCD_H or 272
local TASKBAR_H = math.min(34, math.max(22, math.floor(H * 0.10)))
local DESK_H = H - TASKBAR_H
local TITLE_H = math.min(26, math.max(18, math.floor(H * 0.08)))
local BTN_H = math.min(26, math.max(20, math.floor(H * 0.085)))

---------------------------------------------------------------------
-- COLORS (Classic Windows 95/98 Palette)
---------------------------------------------------------------------
local C_BLACK       = lcd.RGB(0, 0, 0)
local C_WHITE       = lcd.RGB(255, 255, 255)
local C_TEAL        = lcd.RGB(0, 128, 128)
local C_NAVY        = lcd.RGB(0, 0, 128)
local C_BLUE        = lcd.RGB(16, 132, 208)
local C_SKY         = lcd.RGB(58, 110, 165)
local C_FACE        = lcd.RGB(192, 192, 192)
local C_LIGHT       = lcd.RGB(223, 223, 223)
local C_SHADOW      = lcd.RGB(128, 128, 128)
local C_DARK        = lcd.RGB(64, 64, 64)
local C_RED         = lcd.RGB(200, 30, 30)
local C_GREEN       = lcd.RGB(0, 150, 60)
local C_YELLOW      = lcd.RGB(245, 210, 50)
local C_CYAN        = lcd.RGB(0, 180, 220)
local C_DARK_BG     = lcd.RGB(20, 28, 38)
local C_GRID        = lcd.RGB(38, 52, 70)
local C_UI_TEXT     = C_BLACK

local CALC = {}   -- calculator app internals
local NP = {}     -- notepad app internals
local SND = {}    -- wav scan / playback
local GLYPH = {}  -- transport-control glyphs
-- System Properties app; a field like CALC/NP/SND/GLYPH/links above, to spare
-- the main chunk's 200-locals-per-function budget
local SYS = {}

---------------------------------------------------------------------
-- CONFIG & STATE
---------------------------------------------------------------------
local CFG_PATH = "/SCRIPTS/TOOLS/winos.cfg"
local TOOLS_DIR = "/SCRIPTS/TOOLS"

local exitOS = false
local startOpen = false
local gamesOpen = false
local systemOpen = false
local clockShowDate = false

local uiTheme = "Win98 Grey"
local clockCfg = {
  use24h = true,
  showSec = false,
  hourOffset = 0,
}

local contextMenu = nil -- { x, y, w, h, items = { { label, action } } }
local holdState = nil   -- { x, y, startTick, target, fired }

local wallpaper = {
  mode = "theme", -- "theme" or "image"
  value = "Classic Teal",
  bmp = nil,
  errorMsg = nil,
}

local windows = {} -- ordered back-to-front; also taskbar order
local focusedWin = nil -- Page>/< focus, independent of taskbar order
local dragState = nil -- { win, offX, offY }
local iconDrag = nil -- { icon, offX, offY } while a desktop icon is being moved
-- EdgeTX reports EVT_TOUCH_TAP only for a gesture it classifies as a tap; a
-- press it does not classify arrives as FIRST..BREAK with no TAP, and the whole
-- desktop keys off that one event, so the input is dropped in silence. Queue the
-- release instead and cancel the queue if a real TAP shows up, which keeps a
-- gesture that does produce a TAP from firing twice.
-- The queue fires at the top of run(), before that same call dispatches its own
-- event, so PENDING_TAP_TICKS must stay above the firmware's BREAK->TAP latency
-- or one gesture fires twice: measured 3-6 ticks with TOOLS/EventProbe.lua.
-- press outlives BREAK on purpose: it is the only thing that can tell a TAP
-- still in flight for the gesture we just answered from a genuinely new one
local press = nil     -- { x, y, moved, tapped } for the gesture in progress
local pendingTap = nil -- { x, y, due } queued release-as-tap
local PENDING_TAP_TICKS = 10
local DESKTOP_ICONS -- desktop icons; positions persisted in config
-- members: icon ids, or "@"..folderName for a nested folder member
local DESKTOP_FOLDERS = {} -- { { name, x, y, members = { <icon id> | "@"..folderName } } }; persisted in config line 6
local RECYCLE_NAME = "Recycle"
-- link helpers live in one table: the main chunk measured 168/200 locals
-- (luac -p enforces the cap), so they are fields, not top-level locals
local links = {}

-- Page>/< focus-switch events; raw codes measured with TOOLS/EventProbe.lua
-- on this radio (Page> = 516, Page< = 515). nil = disabled.
local FOCUS_NEXT_EVT = 516
local FOCUS_PREV_EVT = 515
local TELEM_MIN_EVT = 524 -- Telem key: minimize focused window
local activeChild = nil -- { name, mod } when running external tool
local statusMessage = nil
local statusUntil = 0
local deletedBuiltinIds = {} -- persisted in config line 8; survives restart
local EVT_NAMES = {
  "EVT_VIRTUAL_NEXT", "EVT_VIRTUAL_PREV", "EVT_VIRTUAL_UP", "EVT_VIRTUAL_DOWN",
  "EVT_VIRTUAL_LEFT", "EVT_VIRTUAL_RIGHT", "EVT_VIRTUAL_INC", "EVT_VIRTUAL_DEC",
  "EVT_VIRTUAL_ENTER", "EVT_VIRTUAL_EXIT", "EVT_VIRTUAL_LONG", "EVT_VIRTUAL_RESET",
  "EVT_VIRTUAL_FILE", "EVT_EXIT_BREAK", "EVT_EXIT_LONG", "EVT_KEY_BREAK",
  "EVT_KEY_LONG", "EVT_KEY_MODE", "EVT_TOUCH_FIRST", "EVT_TOUCH_TAP",
  "EVT_TOUCH_SLIDE", "EVT_TOUCH_BREAK",
}
local EVT_NAME_BY_CODE = {}
for _, ename in ipairs(EVT_NAMES) do
  local v = _G[ename]
  if type(v) == "number" and not EVT_NAME_BY_CODE[v] then
    EVT_NAME_BY_CODE[v] = ename
  end
end

local lastKeyEvent = nil -- { code, name } of last input event, for the Keys app

---------------------------------------------------------------------
-- HELPERS
---------------------------------------------------------------------
local function clamp(v, lo, hi)
  if v < lo then return lo end
  if v > hi then return hi end
  return v
end

local function hitRect(px, py, x, y, w, h)
  return px >= x and px <= x + w and py >= y and py <= y + h
end

local TITLE_BTN = math.max(12, math.min(20, TITLE_H - 4))

-- Desktop icon cell: glyph art keeps its fixed pixel size, the cell only reserves space
local ICON_CELL_W = 58
local ICON_CELL_H = 52

-- Standard OK-button width inside a client area of width cw
local function okBtnW(cw)
  return math.max(54, math.min(90, math.floor(cw * 0.26)))
end

local function setStatus(msg, ticks)
  statusMessage = msg
  statusUntil = getTime() + (ticks or 200)
end

local function drawRectFill(x, y, w, h, col)
  lcd.setColor(CUSTOM_COLOR, col)
  lcd.drawFilledRectangle(x, y, w, h, CUSTOM_COLOR)
end

local function drawRectOutline(x, y, w, h, col)
  lcd.setColor(CUSTOM_COLOR, col)
  lcd.drawRectangle(x, y, w, h, CUSTOM_COLOR)
end

local function drawHLine(x, y, w, col)
  lcd.setColor(CUSTOM_COLOR, col)
  lcd.drawLine(x, y, x + w - 1, y, SOLID, CUSTOM_COLOR)
end

local function drawVLine(x, y, h, col)
  lcd.setColor(CUSTOM_COLOR, col)
  lcd.drawLine(x, y, x, y + h - 1, SOLID, CUSTOM_COLOR)
end

local function drawText(x, y, txt, col, flags)
  lcd.setColor(CUSTOM_COLOR, col or C_BLACK)
  lcd.drawText(x, y, txt, CUSTOM_COLOR + (flags or SMLSIZE))
end

-- Measured pixel size of a text run; 6px/char, 10px tall when lcd.sizeText is absent
local function textSize(txt, flags)
  local f = flags or SMLSIZE
  if lcd.sizeText then
    local tw, th = lcd.sizeText(txt, f)
    if type(tw) == "number" and type(th) == "number" and tw > 0 and th > 0 then
      return tw, th
    end
  end
  return #txt * 6, 10
end

-- Shorten txt with a trailing "..." until it fits maxW pixels
local function fitText(txt, maxW, flags)
  if type(txt) ~= "string" then return txt end
  if maxW < 1 then return "" end
  if textSize(txt, flags) <= maxW then return txt end
  local ellW = textSize("...", flags)
  local n = math.floor((maxW - ellW) / textSize("m", flags))
  if n < 1 then return string.sub(txt, 1, 1) end
  return string.sub(txt, 1, n) .. "..."
end

-- Classic Windows 3D beveled box
local function drawBevelBox(x, y, w, h, raised, fillCol)
  if fillCol then
    drawRectFill(x, y, w, h, fillCol)
  end
  local tl = raised and C_WHITE or C_SHADOW
  local br = raised and C_DARK or C_WHITE
  local tl2 = raised and C_LIGHT or C_BLACK
  local br2 = raised and C_SHADOW or C_LIGHT

  drawHLine(x, y, w, tl)
  drawVLine(x, y, h, tl)
  drawHLine(x, y + h - 1, w, br)
  drawVLine(x + w - 1, y, h, br)

  if w > 3 and h > 3 then
    drawHLine(x + 1, y + 1, w - 2, tl2)
    drawVLine(x + 1, y + 1, h - 2, tl2)
    drawHLine(x + 1, y + h - 2, w - 2, br2)
    drawVLine(x + w - 2, y + 1, h - 2, br2)
  end
end

-- Global nudge for all button labels; negative = up
local BTN_TEXT_DY = 0

local function drawButton(x, y, w, h, label, pressed, textCol, flags, dy)
  drawBevelBox(x, y, w, h, not pressed, C_FACE)
  local off = pressed and 1 or 0
  local fl = flags or SMLSIZE
  local _, fh = textSize(label, fl)
  drawText(x + math.floor(w / 2) + off, y + math.floor(h / 2) - math.floor(fh / 2) + off + (dy or 0) + BTN_TEXT_DY, label, textCol or C_UI_TEXT, fl + CENTER)
end

local function splitPath(path)
  if not path or path == "" or path == "/" then return "/", "" end
  local clean = path
  if string.sub(clean, -1) == "/" then
    clean = string.sub(clean, 1, -2)
  end
  local lastSlash = nil
  for i = #clean, 1, -1 do
    if string.sub(clean, i, i) == "/" then
      lastSlash = i
      break
    end
  end
  if not lastSlash then return "/", clean end
  local parent = string.sub(clean, 1, lastSlash - 1)
  if parent == "" then parent = "/" end
  local name = string.sub(clean, lastSlash + 1)
  return parent, name
end

local function joinPath(base, name)
  if base == "/" then return "/" .. name end
  if string.sub(base, -1) == "/" then return base .. name end
  return base .. "/" .. name
end

local function getExt(name)
  local ext = string.match(name or "", "%.([^%.]+)$")
  return ext and string.lower(ext) or ""
end

local function isImageExt(ext)
  return ext == "jpg" or ext == "jpeg" or ext == "png" or ext == "bmp"
end

local function isTextExt(ext)
  return ext == "txt" or ext == "log" or ext == "cfg" or ext == "csv" or ext == "md" or ext == "ini" or ext == "lua"
end

local function safeDir(path)
  local items = {}
  local ok, iter = pcall(dir, path)
  if not ok or not iter then return items end
  for fname in iter do
    if fname ~= "." and fname ~= ".." and string.sub(fname, 1, 1) ~= "." then
      items[#items + 1] = fname
    end
  end
  table.sort(items, function(a, b) return string.lower(a) < string.lower(b) end)
  return items
end

local function isDirEntry(fullPath)
  local ok, st = pcall(fstat, fullPath)
  if ok and st and st.attrib then
    return math.floor(st.attrib / 16) % 2 == 1
  end
  -- Fallback: check if dir() succeeds on it
  local ok2, it = pcall(dir, fullPath)
  return ok2 and it ~= nil
end

local function getFileSize(fullPath)
  local ok, st = pcall(fstat, fullPath)
  if ok and st and st.size then
    return st.size
  end
  return nil
end

function SND.playFile(path)
  local ok = pcall(playFile, path)
  if not ok then setStatus("playFile failed", 150) end
  return ok
end

---------------------------------------------------------------------
-- WALLPAPER MANAGEMENT
---------------------------------------------------------------------
local BUILTIN_THEMES = {
  "Classic Teal",
  "Bliss Blue",
  "Midnight Grid",
  "Sunset",
  "Matrix",
}

-- EdgeTX's io takes the handle as the first arg (io.read(f, n) / io.write(f, s)),
-- unlike desktop Lua where those are format-only and the handle is f:read/f:write
local function writeAll(path, content)
  local ok, f = pcall(io.open, path, "w")
  if not ok or not f then return false end
  local okW = pcall(io.write, f, content)
  pcall(io.close, f)
  return okW
end

local function readAll(path, maxBytes)
  local ok, f = pcall(io.open, path, "r")
  if not ok or not f then return nil end
  local chunks = {}
  local total = 0
  local limit = maxBytes or 2048
  while total < limit do
    local okR, chunk = pcall(io.read, f, math.min(512, limit - total))
    if not okR or not chunk or chunk == "" then break end
    chunks[#chunks + 1] = chunk
    total = total + #chunk
  end
  pcall(io.close, f)
  return table.concat(chunks)
end

local UI_THEMES = {
  { name = "Win98 Grey", face = lcd.RGB(192,192,192), light = lcd.RGB(223,223,223), shadow = lcd.RGB(128,128,128), dark = lcd.RGB(64,64,64),  navy = lcd.RGB(0,0,128),    text = lcd.RGB(0,0,0) },
  { name = "XP Blue",    face = lcd.RGB(236,233,216), light = lcd.RGB(255,255,255), shadow = lcd.RGB(160,160,150), dark = lcd.RGB(80,80,75),  navy = lcd.RGB(0,84,227),   text = lcd.RGB(0,0,0) },
  { name = "Olive",      face = lcd.RGB(212,216,200), light = lcd.RGB(238,240,230), shadow = lcd.RGB(138,144,122), dark = lcd.RGB(72,78,60),  navy = lcd.RGB(79,109,69),  text = lcd.RGB(0,0,0) },
  { name = "Dark Mode",  face = lcd.RGB(56,62,72),    light = lcd.RGB(82,90,104),   shadow = lcd.RGB(34,38,44),    dark = lcd.RGB(18,20,24),  navy = lcd.RGB(35,95,155),  text = lcd.RGB(240,240,240) },
}

local function saveConfig()
  local pos = {}
  for _, ic in ipairs(DESKTOP_ICONS or {}) do
    pos[#pos + 1] = ic.id .. "=" .. ic.x .. "," .. ic.y
  end
  local fold = {}
  for _, f in ipairs(DESKTOP_FOLDERS or {}) do
    fold[#fold + 1] = f.name .. "|" .. f.x .. "," .. f.y .. "|" .. table.concat(f.members or {}, ",")
      .. (f.recycle and "|r" or "")
  end
  local cfgStr = string.format(
    "%s\n%s\n%s\n%d,%d,%d\n%s\n%s\n%s\n%s\n",
    wallpaper.mode,
    wallpaper.value,
    uiTheme,
    clockCfg.use24h and 1 or 0,
    clockCfg.showSec and 1 or 0,
    clockCfg.hourOffset or 0,
    table.concat(pos, ";"),
    table.concat(fold, ";"),
    links.serialize(),
    table.concat(deletedBuiltinIds, ",")
  )
  writeAll(CFG_PATH, cfgStr)
end

local function applyUiTheme(name, skipSave)
  for _, th in ipairs(UI_THEMES) do
    if th.name == name then
      uiTheme = th.name
      C_FACE = th.face
      C_LIGHT = th.light
      C_SHADOW = th.shadow
      C_DARK = th.dark
      C_NAVY = th.navy
      C_UI_TEXT = th.text
      if not skipSave then saveConfig() end
      return
    end
  end
end

local function applyWallpaper(mode, value, skipSave)
  wallpaper.mode = mode or "theme"
  wallpaper.value = value or "Classic Teal"
  wallpaper.bmp = nil
  wallpaper.errorMsg = nil

  if wallpaper.mode == "image" then
    local openFn = (Bitmap and Bitmap.open) or (bitmap and bitmap.open)
    if openFn then
      local ok, bmp = pcall(openFn, wallpaper.value)
      if ok and bmp then
        wallpaper.bmp = bmp
      else
        wallpaper.mode = "theme"
        wallpaper.value = "Classic Teal"
        wallpaper.errorMsg = "Failed to load image"
      end
    else
      wallpaper.mode = "theme"
      wallpaper.value = "Classic Teal"
      wallpaper.errorMsg = "Bitmap API unavailable"
    end
  end

  if not skipSave then
    saveConfig()
  end
end

local function loadConfig()
  local data = readAll(CFG_PATH, 2048)
  if data and data ~= "" then
    local lines = {}
    for ln in string.gmatch(data .. "\n", "([^\r\n]*)\r?\n") do
      lines[#lines + 1] = ln
    end
    if lines[1] and lines[2] and lines[2] ~= "" then
      applyWallpaper(lines[1], lines[2], true)
    end
    if lines[3] and lines[3] ~= "" then
      applyUiTheme(lines[3], true)
    end
    if lines[4] and lines[4] ~= "" then
      local u24, sec, off = string.match(lines[4], "^(%d+),(%d+),([%-]?%d+)$")
      if u24 then
        clockCfg.use24h = (tonumber(u24) == 1)
        clockCfg.showSec = (tonumber(sec) == 1)
        clockCfg.hourOffset = clamp(tonumber(off) or 0, -12, 12)
      end
    end
    -- restore links before the line-5 loop so saved positions apply to them
    if lines[7] then links.restore(lines[7]) end
    -- restore deleted builtins (line 8) and filter them from the hardcoded list
    deletedBuiltinIds = {}
    if lines[8] and lines[8] ~= "" then
      for id in string.gmatch(lines[8], "([^,]+)") do
        deletedBuiltinIds[#deletedBuiltinIds + 1] = id
      end
      local del = {}
      for _, did in ipairs(deletedBuiltinIds) do del[did] = true end
      local filtered = {}
      for _, ic in ipairs(DESKTOP_ICONS or {}) do
        if not del[ic.id] then filtered[#filtered + 1] = ic end
      end
      DESKTOP_ICONS = filtered
    end
    if lines[5] and lines[5] ~= "" then
      for e in string.gmatch(lines[5], "([^;]+)") do
        local id, x, y = string.match(e, "^([%w_]+)=(-?%d+),(-?%d+)$")
        if id then
          for _, ic in ipairs(DESKTOP_ICONS or {}) do
            if ic.id == id then
              ic.x = clamp(tonumber(x), 2, W - ICON_CELL_W)
              ic.y = clamp(tonumber(y), 2, DESK_H - ICON_CELL_H)
            end
          end
        end
      end
    end
    DESKTOP_FOLDERS = {}
    if lines[6] and lines[6] ~= "" then
      for entry in string.gmatch(lines[6], "([^;]+)") do
        local raw, posStr, memStr, rflag = string.match(entry, "^([^|]*)|([^|]*)|([^|]*)|?([rR]?)$")
        if raw then
          local name = (string.gsub(raw, "[;|=]", ""))
          name = string.gsub(name, "^%s+", "")
          name = string.gsub(name, "%s+$", "")
          if #name > 16 then name = string.sub(name, 1, 16) end
          if name ~= "" then
            local fx, fy = string.match(posStr, "^(-?%d+),(-?%d+)$")
            local f = {
              name = name,
              x = fx and clamp(tonumber(fx), 2, W - ICON_CELL_W) or 2,
              y = fy and clamp(tonumber(fy), 2, DESK_H - ICON_CELL_H) or 2,
              members = {},
            }
            for id in string.gmatch(memStr, "([^,]+)") do
              f.members[#f.members + 1] = id
            end
            if rflag and rflag ~= "" then f.recycle = true end
            DESKTOP_FOLDERS[#DESKTOP_FOLDERS + 1] = f
          end
        end
      end
    end
    -- member icons live in their folder, not on the desktop: without this a
    -- restart would resurrect every moved icon while it is still a member
    for _, f in ipairs(DESKTOP_FOLDERS) do
      for _, id in ipairs(f.members) do
        for _, ic in ipairs(DESKTOP_ICONS or {}) do
          if ic.id == id then ic.onDesktop = false end
        end
      end
    end
  end
end

local function scanImageWallpapers()
  local found = {}
  local dirs = { "/WALLPAPERS", "/IMAGES", "/BITMAPS" }
  for _, d in ipairs(dirs) do
    local files = safeDir(d)
    for _, fname in ipairs(files) do
      if isImageExt(getExt(fname)) then
        found[#found + 1] = joinPath(d, fname)
      end
    end
  end
  return found
end

local function drawWallpaper()
  if wallpaper.mode == "image" and wallpaper.bmp then
    drawRectFill(0, 0, W, DESK_H, C_BLACK)
    pcall(lcd.drawBitmap, wallpaper.bmp, 0, 0)
    return
  end

  local t = wallpaper.value
  if t == "Bliss Blue" then
    local skyH = math.floor(DESK_H * 0.62)
    drawRectFill(0, 0, W, skyH, lcd.RGB(65, 145, 225))
    drawRectFill(0, 0, W, math.floor(skyH * 0.45), lcd.RGB(45, 115, 205))
    drawRectFill(0, skyH, W, DESK_H - skyH, lcd.RGB(65, 155, 55))
    drawRectFill(0, skyH + 14, W, DESK_H - skyH - 14, lcd.RGB(48, 130, 42))
  elseif t == "Midnight Grid" then
    drawRectFill(0, 0, W, DESK_H, C_DARK_BG)
    for gx = 0, W, 24 do
      drawVLine(gx, 0, DESK_H, C_GRID)
    end
    for gy = 0, DESK_H, 24 do
      drawHLine(0, gy, W, C_GRID)
    end
  elseif t == "Sunset" then
    local bands = {
      lcd.RGB(45, 25, 75),
      lcd.RGB(115, 45, 95),
      lcd.RGB(190, 75, 75),
      lcd.RGB(235, 135, 55),
      lcd.RGB(245, 190, 80),
    }
    local bh = math.ceil(DESK_H / #bands)
    for i, col in ipairs(bands) do
      drawRectFill(0, (i - 1) * bh, W, bh, col)
    end
  elseif t == "Matrix" then
    drawRectFill(0, 0, W, DESK_H, lcd.RGB(6, 20, 10))
    for gx = 16, W, 32 do
      drawVLine(gx, 0, DESK_H, lcd.RGB(12, 48, 20))
    end
  else
    -- Classic Teal
    drawRectFill(0, 0, W, DESK_H, C_TEAL)
  end
end

---------------------------------------------------------------------
-- WINDOW MANAGER
---------------------------------------------------------------------
local function bringToFront(win)
  for i, w in ipairs(windows) do
    if w == win then
      table.remove(windows, i)
      windows[#windows + 1] = win
      focusedWin = win
      return
    end
  end
end

local function activeWin()
  if focusedWin then
    for _, w in ipairs(windows) do
      if w == focusedWin then
        if w.minimized then
          focusedWin = nil
        else
          return w
        end
      end
    end
    focusedWin = nil
  end
  return windows[#windows]
end

local function cycleFocus(dir)
  local list = {}
  for _, w in ipairs(windows) do
    if not w.minimized then list[#list + 1] = w end
  end
  if #list < 2 then return end
  local cur = activeWin()
  local idx = 1
  for i, w in ipairs(list) do
    if w == cur then idx = i end
  end
  focusedWin = list[((idx - 1 + dir) % #list) + 1]
end

local function findWindow(id)
  for _, w in ipairs(windows) do
    if w.id == id then return w end
  end
  return nil
end

local function openWindow(spec)
  local existing = findWindow(spec.id)
  if existing then
    existing.minimized = false
    bringToFront(existing)
    return existing
  end
  -- Stagger default position slightly
  local offset = (#windows % 5) * 14
  local win = {
    id = spec.id,
    title = spec.title,
    x = clamp(spec.x or (56 + offset), 4, W - (spec.w or 300) - 4),
    y = clamp(spec.y or (16 + offset), 4, DESK_H - (spec.h or 180) - 4),
    w = math.min(spec.w or 320, W - 8),
    h = math.min(spec.h or 190, DESK_H - 8),
    minimized = false,
    draw = spec.draw,
    onTouch = spec.onTouch,
    onEvent = spec.onEvent,
    state = spec.state or {},
  }
  windows[#windows + 1] = win
  focusedWin = win
  return win
end

local function closeWindow(win)
  for i, w in ipairs(windows) do
    if w == win then
      if focusedWin == win then focusedWin = nil end
      table.remove(windows, i)
      return
    end
  end
end

local function drawWindowFrame(win, isActive)
  local x, y, w, h = win.x, win.y, win.w, win.h
  drawBevelBox(x, y, w, h, true, C_FACE)

  -- Title bar
  local titleCol = isActive and C_NAVY or C_SHADOW
  drawRectFill(x + 3, y + 3, w - 6, TITLE_H - 2, titleCol)

  if win.isFolder then
    -- Container look: folder glyph + name, sunken white content box
    local gx, gy = x + 7, y + 6
    if win.state and win.state.folder and win.state.folder.recycle then
      drawRectFill(gx, gy, 10, 2, C_LIGHT)
      drawRectOutline(gx, gy, 10, 2, C_BLACK)
      drawRectFill(gx + 1, gy + 2, 8, 7, C_FACE)
      drawRectOutline(gx + 1, gy + 2, 8, 7, C_BLACK)
      drawRectFill(gx + 3, gy + 3, 1, 5, C_DARK)
      drawRectFill(gx + 6, gy + 3, 1, 5, C_DARK)
    else
      drawRectFill(gx, gy, 7, 3, C_YELLOW)
      drawRectOutline(gx, gy, 7, 3, C_BLACK)
      drawRectFill(gx, gy + 3, 14, 8, C_YELLOW)
      drawRectOutline(gx, gy + 3, 14, 8, C_BLACK)
    end
    local btnW, btnH = TITLE_BTN, TITLE_BTN
    local closeX = x + w - 5 - btnW
    local minX = closeX - btnW - 2
    drawText(x + 25, y + 4, fitText(win.title, minX - (x + 25) - 4, SMLSIZE), C_WHITE, SMLSIZE)
    -- "_" sits at glyph-cell bottom, so it lands on the lower bevel; raise it
    drawButton(minX, y + 4, btnW, btnH, "_", false, C_BLACK, nil, -2)
    drawButton(closeX, y + 4, btnW, btnH, "X", false, C_BLACK)
    local cx, cy, cw, ch = x + 4, y + TITLE_H + 3, w - 8, h - TITLE_H - 7
    drawBevelBox(cx, cy, cw, ch, false, C_WHITE)
    if win.draw then
      win.draw(win, cx, cy, cw, ch, isActive)
    end
    return
  end

  drawText(x + 7, y + 4, fitText(win.title, w - 52, SMLSIZE), C_WHITE, SMLSIZE)

  -- Minimize [_] and Close [X] buttons
  local btnW, btnH = TITLE_BTN, TITLE_BTN
  local closeX = x + w - 5 - btnW
  local minX = closeX - btnW - 2
  local btnY = y + 4

  -- "_" sits at glyph-cell bottom, so it lands on the lower bevel; raise it
  drawButton(minX, btnY, btnW, btnH, "_", false, C_BLACK, nil, -2)
  drawButton(closeX, btnY, btnW, btnH, "X", false, C_BLACK)

  -- Client area
  local cx, cy, cw, ch = x + 4, y + TITLE_H + 3, w - 8, h - TITLE_H - 7
  if win.draw then
    win.draw(win, cx, cy, cw, ch, isActive)
  end
end

---------------------------------------------------------------------
-- FORWARD DECLARATIONS FOR APPS
---------------------------------------------------------------------
local openMyRadio
local openToolsRunner
local openWallpaperApp
local openAboutApp
local openKeysApp
local openNotepad
local openSoundsApp
local showMessageBox
local openNewFolderDialog
local openRenameLinkDialog
local openIconPickerDialog

---------------------------------------------------------------------
-- CHILD TOOL RUNNER
---------------------------------------------------------------------
local function launchToolScript(fullPath, displayName)
  collectgarbage("collect")
  local ok, chunk, err = pcall(loadScript, fullPath)
  if not ok or not chunk then
    showMessageBox("Script Error", tostring(chunk or err or "Load failed"))
    return
  end

  local ok2, mod = pcall(chunk)
  if not ok2 then
    showMessageBox("Script Error", tostring(mod))
    return
  end

  if type(mod) == "function" then
    mod = { run = mod }
  elseif type(mod) ~= "table" or type(mod.run) ~= "function" then
    showMessageBox("Script Error", "Not a runnable TOOLS script:\n" .. tostring(displayName))
    return
  end

  if type(mod.init) == "function" then
    local okInit, initErr = pcall(mod.init)
    if not okInit then
      showMessageBox("Init Error", tostring(initErr))
      return
    end
  end

  activeChild = { name = displayName, mod = mod }
  startOpen = false
  gamesOpen = false
  systemOpen = false
end

local function launchFirstAvailable(paths, displayName)
  for _, p in ipairs(paths) do
    local ok, st = pcall(fstat, p)
    if ok and st then
      launchToolScript(p, displayName)
      return
    end
  end
  launchToolScript(paths[1], displayName)
end

---------------------------------------------------------------------
-- APP: MESSAGE BOX
---------------------------------------------------------------------
showMessageBox = function(title, msg)
  local mw = math.min(math.floor(W * 0.58), W - 16)
  local mh = math.min(math.floor(DESK_H * 0.47), DESK_H - 16)
  local win = openWindow({
    id = "msgbox",
    title = title or "Message",
    w = mw,
    h = mh,
    x = math.floor((W - mw) / 2),
    y = math.floor((DESK_H - mh) / 2),
    state = { msg = tostring(msg or "") },
    draw = function(w, cx, cy, cw, ch)
      drawRectFill(cx, cy, cw, ch, C_FACE)
      -- Split into max 3 lines
      local text = w.state.msg
      local lines = {}
      for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
        lines[#lines + 1] = fitText(line, cw - 16, SMLSIZE)
      end
      for i = 1, math.min(#lines, 3) do
        drawText(cx + 8, cy + 8 + (i - 1) * 16, lines[i], C_BLACK, SMLSIZE)
      end
      local ow = okBtnW(cw)
      local bx = cx + math.floor((cw - ow) / 2)
      local by = cy + ch - BTN_H - 6
      drawButton(bx, by, ow, BTN_H, "OK", false, C_BLACK)
      w.state.okRect = { x = bx, y = by, w = ow, h = BTN_H }
    end,
    onTouch = function(w, event, tx, ty)
      if event == EVT_TOUCH_TAP and w.state.okRect then
        local r = w.state.okRect
        if hitRect(tx, ty, r.x, r.y, r.w, r.h) then
          closeWindow(w)
        end
      end
    end,
  })
  win.state.msg = tostring(msg or "")
end

---------------------------------------------------------------------
-- APP: MY RADIO (FILE MANAGER)
---------------------------------------------------------------------
local function refreshFileList(st)
  local entries = {}
  local raw = safeDir(st.path)
  local dirs, files = {}, {}
  for _, name in ipairs(raw) do
    local fp = joinPath(st.path, name)
    if isDirEntry(fp) then
      dirs[#dirs + 1] = { name = name, path = fp, isDir = true }
    else
      files[#files + 1] = { name = name, path = fp, isDir = false, size = getFileSize(fp) }
    end
  end
  for _, d in ipairs(dirs) do entries[#entries + 1] = d end
  for _, f in ipairs(files) do entries[#entries + 1] = f end
  st.entries = entries
  st.scroll = 0
  st.selected = nil
end

openMyRadio = function(initialPath)
  local fw = math.min(math.floor(W * 0.82), W - 16)
  local fh = math.min(math.floor(DESK_H * 0.90), DESK_H - 12)
  local win = openWindow({
    id = "myradio",
    title = "My Radio - File Manager",
    w = fw,
    h = fh,
    x = math.floor(W * 0.0875),
    y = math.floor(DESK_H * 0.049),
    state = {
      path = initialPath or "/",
      entries = {},
      scroll = 0,
      selected = nil,
      rects = {},
    },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      st.rects = {}

      -- Toolbar: [Up] + Path bar
      local upW = 36
      local barH = BTN_H
      drawButton(cx, cy + 2, upW, barH, "Up", false, C_BLACK)
      st.rects.up = { x = cx, y = cy + 2, w = upW, h = barH }

      local pathX = cx + upW + 4
      local pathW = cw - upW - 4
      drawBevelBox(pathX, cy + 2, pathW, barH, false, C_WHITE)
      drawText(pathX + 4, cy + 5, fitText(st.path, pathW - 8, SMLSIZE), C_BLACK, SMLSIZE)

      -- File list area
      local listY = cy + barH + 5
      local ay = cy + ch - BTN_H - 1
      local listH = ay - 2 - listY
      local scrollW = 22
      local listW = cw - scrollW - 2

      drawBevelBox(cx, listY, listW, listH, false, C_WHITE)

      local rowH = 18
      local visibleRows = math.max(1, math.floor((listH - 4) / rowH))
      st.visibleRows = visibleRows
      local maxScroll = math.max(0, #st.entries - visibleRows)
      st.scroll = clamp(st.scroll, 0, maxScroll)

      st.rects.rows = {}
      if #st.entries == 0 then
        drawText(cx + 8, listY + 8, "(empty directory)", C_SHADOW, SMLSIZE)
      else
        for i = 1, visibleRows do
          local idx = st.scroll + i
          local item = st.entries[idx]
          if not item then break end
          local ry = listY + 2 + (i - 1) * rowH
          local isSel = (st.selected == idx)
          if isSel then
            drawRectFill(cx + 2, ry, listW - 4, rowH, C_NAVY)
          end
          local prefix = item.isDir and "[DIR] " or "      "
          local labelCol = isSel and C_WHITE or (item.isDir and C_BLUE or C_BLACK)
          drawText(cx + 6, ry + 2, fitText(prefix .. item.name, listW - 44, SMLSIZE), labelCol, SMLSIZE)

          if not item.isDir and item.size then
            local szStr = item.size >= 1024 and string.format("%dK", math.floor(item.size / 1024)) or (tostring(item.size) .. "B")
            drawText(cx + listW - 8, ry + 2, szStr, isSel and C_WHITE or C_SHADOW, SMLSIZE + RIGHT)
          end

          st.rects.rows[#st.rects.rows + 1] = { idx = idx, x = cx + 2, y = ry, w = listW - 4, h = rowH }
        end
      end

      -- Scroll buttons
      local sx = cx + listW + 2
      local btnH = math.floor(listH / 2) - 1
      drawButton(sx, listY, scrollW, btnH, "^", false, C_BLACK)
      drawButton(sx, listY + btnH + 2, scrollW, btnH, "v", false, C_BLACK)
      st.rects.scrollUp = { x = sx, y = listY, w = scrollW, h = btnH }
      st.rects.scrollDn = { x = sx, y = listY + btnH + 2, w = scrollW, h = btnH }

      -- Bottom action bar
      local selItem = st.selected and st.entries[st.selected] or nil
      if selItem and not selItem.isDir then
        local ext = getExt(selItem.name)
        local bx = cx
        if ext == "lua" then
          local rw = math.max(56, math.min(90, math.floor(cw * 0.18)))
          drawButton(bx, ay, rw, BTN_H, "Run", false, C_GREEN)
          st.rects.actRun = { x = bx, y = ay, w = rw, h = BTN_H }
          local lw = math.max(92, math.min(140, math.floor(cw * 0.32)))
          drawButton(bx + rw + 4, ay, lw, BTN_H, "Create link", false, C_NAVY)
          st.rects.actLink = { x = bx + rw + 4, y = ay, w = lw, h = BTN_H }
        elseif isImageExt(ext) then
          local wdw = math.max(96, math.min(160, math.floor(cw * 0.31)))
          drawButton(bx, ay, wdw, BTN_H, "Set Wallpaper", false, C_NAVY)
          st.rects.actWall = { x = bx, y = ay, w = wdw, h = BTN_H }
        elseif isTextExt(ext) then
          local ow = math.max(56, math.min(90, math.floor(cw * 0.18)))
          drawButton(bx, ay, ow, BTN_H, "Open", false, C_NAVY)
          st.rects.actEdit = { x = bx, y = ay, w = ow, h = BTN_H }
        elseif ext == "wav" then
          local pw = math.max(56, math.min(90, math.floor(cw * 0.18)))
          drawButton(bx, ay, pw, BTN_H, "Play", false, C_GREEN)
          st.rects.actPlay = { x = bx, y = ay, w = pw, h = BTN_H }
        else
          drawText(cx + 4, ay + 4, fitText(selItem.name, cw - 8, SMLSIZE), C_DARK, SMLSIZE)
        end
      else
        drawText(cx + 4, ay + 4, string.format("%d items", #st.entries), C_DARK, SMLSIZE)
      end
    end,
    onTouch = function(w, event, tx, ty)
      if event ~= EVT_TOUCH_TAP then return end
      local st = w.state
      local r = st.rects

      if r.up and hitRect(tx, ty, r.up.x, r.up.y, r.up.w, r.up.h) then
        if st.path ~= "/" then
          local parent = splitPath(st.path)
          st.path = parent
          refreshFileList(st)
        end
        return
      end

      if r.scrollUp and hitRect(tx, ty, r.scrollUp.x, r.scrollUp.y, r.scrollUp.w, r.scrollUp.h) then
        st.scroll = math.max(0, st.scroll - 3)
        return
      end

      if r.scrollDn and hitRect(tx, ty, r.scrollDn.x, r.scrollDn.y, r.scrollDn.w, r.scrollDn.h) then
        st.scroll = st.scroll + 3
        return
      end

      if r.actRun and hitRect(tx, ty, r.actRun.x, r.actRun.y, r.actRun.w, r.actRun.h) then
        local item = st.entries[st.selected]
        if item then launchToolScript(item.path, item.name) end
        return
      end

      if r.actLink and hitRect(tx, ty, r.actLink.x, r.actLink.y, r.actLink.w, r.actLink.h) then
        local item = st.entries[st.selected]
        if item then links.create(item) end
        return
      end

      if r.actWall and hitRect(tx, ty, r.actWall.x, r.actWall.y, r.actWall.w, r.actWall.h) then
        local item = st.entries[st.selected]
        if item then
          applyWallpaper("image", item.path)
          setStatus("Wallpaper updated")
        end
        return
      end

      if r.actEdit and hitRect(tx, ty, r.actEdit.x, r.actEdit.y, r.actEdit.w, r.actEdit.h) then
        local item = st.entries[st.selected]
        if item then openNotepad(item.path) end
        return
      end

      if r.actPlay and hitRect(tx, ty, r.actPlay.x, r.actPlay.y, r.actPlay.w, r.actPlay.h) then
        local item = st.entries[st.selected]
        if item then SND.playFile(item.path) end
        return
      end

      if r.rows then
        for _, rr in ipairs(r.rows) do
          if hitRect(tx, ty, rr.x, rr.y, rr.w, rr.h) then
            local item = st.entries[rr.idx]
            if item then
              if item.isDir then
                st.path = item.path
                refreshFileList(st)
              else
                st.selected = rr.idx
              end
            end
            return
          end
        end
      end
    end,
    onEvent = function(w, event)
      local st = w.state
      local n = #st.entries
      if n == 0 then return end
      local vis = st.visibleRows or 6
      if EVT_VIRTUAL_NEXT and event == EVT_VIRTUAL_NEXT then
        st.selected = st.selected and math.min(n, st.selected + 1) or 1
        if st.selected > st.scroll + vis then
          st.scroll = st.selected - vis
        end
      elseif EVT_VIRTUAL_PREV and event == EVT_VIRTUAL_PREV then
        st.selected = st.selected and math.max(1, st.selected - 1) or 1
        if st.selected - 1 < st.scroll then
          st.scroll = math.max(0, st.selected - 1)
        end
      elseif EVT_VIRTUAL_ENTER and event == EVT_VIRTUAL_ENTER and st.selected then
        local item = st.entries[st.selected]
        if item then
          if item.isDir then
            st.path = item.path
            refreshFileList(st)
          elseif getExt(item.name) == "lua" then
            launchToolScript(item.path, item.name)
          elseif isImageExt(getExt(item.name)) then
            applyWallpaper("image", item.path)
            setStatus("Wallpaper updated")
          elseif isTextExt(getExt(item.name)) then
            openNotepad(item.path)
          elseif getExt(item.name) == "wav" then
            SND.playFile(item.path)
          end
        end
      end
    end,
  })
  if #win.state.entries == 0 then
    refreshFileList(win.state)
  end
end

---------------------------------------------------------------------
-- APP: SOUNDS (WAV player, WMP98-style)
---------------------------------------------------------------------
function SND.scan()
  local found = {}
  local function addDir(d, recurseDirs)
    for _, name in ipairs(safeDir(d)) do
      local fp = joinPath(d, name)
      if isDirEntry(fp) then
        if recurseDirs then addDir(fp, false) end
      elseif getExt(name) == "wav" then
        found[#found + 1] = { path = fp, name = name, size = getFileSize(fp) }
      end
    end
  end
  addDir("/", false)
  addDir("/SOUNDS", true)
  table.sort(found, function(a, b) return string.lower(a.name) < string.lower(b.name) end)
  if #found > 200 then
    local trimmed = {}
    for i = 1, 200 do trimmed[i] = found[i] end
    found = trimmed
  end
  return found
end

function SND.le32(s, i)
  local a, b, c, d = string.byte(s, i, i + 3)
  if not a then return nil end
  return a + b * 256 + c * 65536 + d * 16777216
end

-- Duration comes from the data chunk: dataSize / byteRate. The firmware's
-- binary-read behaviour is unverified, so every step is pcall-guarded and a
-- failure just means "--:--" in the UI. No f:seek() here: io.read of the
-- skipped chunk is the only skip primitive we can rely on.
function SND.duration(path)
  local f
  local ok = pcall(function() f = io.open(path, "rb") end)
  if not ok or not f then
    ok = pcall(function() f = io.open(path, "r") end)
  end
  if not ok or not f then return nil end
  local dur
  pcall(function()
    local riff = io.read(f, 12)
    if not riff or #riff < 12 then return end
    if string.sub(riff, 1, 4) ~= "RIFF" or string.sub(riff, 9, 12) ~= "WAVE" then return end
    local byteRate, dataSize
    while true do
      local ch = io.read(f, 8)
      if not ch or #ch < 8 then return end
      local cid = string.sub(ch, 1, 4)
      local csz = SND.le32(ch, 5)
      if not csz or csz > 65536 then return end
      if cid == "fmt " then
        if csz < 16 or csz > 256 then return end
        local fmt = io.read(f, csz)
        if not fmt or #fmt < 16 then return end
        local tag = string.byte(fmt, 1) + string.byte(fmt, 2) * 256
        if tag ~= 1 then return end
        byteRate = SND.le32(fmt, 9)
      elseif cid == "data" then
        dataSize = csz
        break
      else
        io.read(f, csz)
      end
    end
    if byteRate and byteRate > 0 and dataSize then
      dur = dataSize / byteRate
    end
  end)
  pcall(function() io.close(f) end)
  return dur
end

function SND.fmtSec(s)
  if not s then return "--:--" end
  s = math.floor(s + 0.5)
  return string.format("%02d:%02d", math.floor(s / 60), s % 60)
end

-- dir +1 = points right (left-aligned rows), dir -1 = points left
function GLYPH.tri(x, y, w, h, col, dir)
  local mid = (h - 1) / 2
  for r = 0, h - 1 do
    local ww = math.max(1, math.floor(w * (1 - math.abs(r - mid) / (mid + 0.5))))
    if dir > 0 then
      drawRectFill(x, y + r, ww, 1, col)
    else
      drawRectFill(x + w - ww, y + r, ww, 1, col)
    end
  end
end

function GLYPH.pause(x, y, h, col)
  drawRectFill(x, y, 3, h, col)
  drawRectFill(x + 5, y, 3, h, col)
end

function GLYPH.stop(x, y, h, col)
  drawRectFill(x, y, h, h, col)
end

-- Input is blocked while the firmware plays: it has no stop API and no
-- playback-state query, so the only honest control is a time-based guard.
function SND.expire(st)
  if st.playing and getTime() >= st.playing.untilTick then
    st.playing = nil
  end
end

function SND.play(st, item)
  SND.expire(st)
  if st.playing then
    setStatus("Already playing", 100)
    return
  end
  if not item then return end
  local dur = SND.duration(item.path)
  local startTick = getTime()
  local ok = pcall(playFile, item.path, st.vol)
  if not ok then
    setStatus("playFile failed", 150)
    return
  end
  st.playing = {
    path = item.path,
    name = item.name,
    dur = dur,
    startTick = startTick,
    untilTick = startTick + (dur and (math.floor(dur * 100) + 200) or 3000),
  }
end

openSoundsApp = function()
  local fw = math.min(math.floor(W * 0.82), W - 16)
  local fh = math.min(math.floor(DESK_H * 0.90), DESK_H - 12)
  local win = openWindow({
    id = "sounds",
    title = "M.Player",
    w = fw,
    h = fh,
    x = math.floor(W * 0.0875),
    y = math.floor(DESK_H * 0.049),
    state = {
      entries = {},
      scroll = 0,
      selected = nil,
      rects = {},
      vol = 3,
      playing = nil,
    },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      SND.expire(st)
      st.rects = {}

      -- Toolbar
      drawButton(cx, cy + 2, 56, BTN_H, "Scan", false, C_BLACK)
      st.rects.scan = { x = cx, y = cy + 2, w = 56, h = BTN_H }
      drawText(cx + 62, cy + 6, string.format("%d WAV files", #st.entries), C_DARK, SMLSIZE)

      local panelH = 44
      local vizH = 34
      local listY = cy + BTN_H + 5
      local panelY = cy + ch - panelH
      local vizY = panelY - 2 - vizH
      local listH = vizY - 2 - listY

      -- File list
      local scrollW = 22
      local listW = cw - scrollW - 2
      drawBevelBox(cx, listY, listW, listH, false, C_WHITE)
      local rowH = 16
      local visibleRows = math.max(1, math.floor((listH - 4) / rowH))
      st.visibleRows = visibleRows
      local maxScroll = math.max(0, #st.entries - visibleRows)
      st.scroll = clamp(st.scroll, 0, maxScroll)
      st.rects.scrollUp = { x = cx + listW + 2, y = listY, w = scrollW, h = math.floor(listH / 2) - 1 }
      st.rects.scrollDn = { x = cx + listW + 2, y = listY + math.floor(listH / 2) + 1, w = scrollW, h = math.floor(listH / 2) - 1 }
      drawButton(st.rects.scrollUp.x, st.rects.scrollUp.y, scrollW, st.rects.scrollUp.h, "^", false, C_BLACK)
      drawButton(st.rects.scrollDn.x, st.rects.scrollDn.y, scrollW, st.rects.scrollDn.h, "v", false, C_BLACK)

      st.rects.rows = {}
      if #st.entries == 0 then
        drawText(cx + 8, listY + 8, "(no WAV files on SD card)", C_SHADOW, SMLSIZE)
      else
        for i = 1, visibleRows do
          local idx = st.scroll + i
          local item = st.entries[idx]
          if not item then break end
          local ry = listY + 2 + (i - 1) * rowH
          local isSel = (st.selected == idx)
          local isPlay = st.playing and st.playing.path == item.path
          if isSel or isPlay then
            drawRectFill(cx + 2, ry, listW - 4, rowH, C_NAVY)
          end
          local col = (isSel or isPlay) and C_WHITE or C_BLACK
          drawText(cx + 6, ry + 2, fitText(item.name, listW - 44, SMLSIZE), col, SMLSIZE)
          if item.size then
            local szStr = item.size >= 1024 and string.format("%dK", math.floor(item.size / 1024)) or (tostring(item.size) .. "B")
            drawText(cx + listW - 8, ry + 2, szStr, (isSel or isPlay) and C_WHITE or C_SHADOW, SMLSIZE + RIGHT)
          end
          st.rects.rows[#st.rects.rows + 1] = { idx = idx, x = cx + 2, y = ry, w = listW - 4, h = rowH }
        end
      end

      -- Visualization: waving Windows logo idle, spectrum bars while playing
      drawRectFill(cx, vizY, cw, vizH, C_BLACK)
      local t = getTime()
      if st.playing then
        local n = 14
        local slotW = math.floor(cw / n)
        local maxH = vizH - 6
        for i = 1, n do
          local v = (0.5 + 0.5 * math.sin(t * 0.11 + i * 1.7)) * (0.5 + 0.5 * math.sin(t * 0.043 + i * 0.6))
          local bh = math.max(2, math.floor(maxH * v))
          local frac = bh / maxH
          local col = frac > 0.66 and C_RED or (frac > 0.33 and C_YELLOW or C_GREEN)
          drawRectFill(cx + (i - 1) * slotW + 2, vizY + vizH - 2 - bh, slotW - 4, bh, col)
        end
      else
        local tile, gap = 12, 2
        local total = tile * 2 + gap
        local ox = cx + math.floor((cw - total) / 2)
        local oy = vizY + math.floor((vizH - total) / 2)
        local tiles = {
          { C_RED, 0, 0 }, { C_GREEN, tile + gap, 0 },
          { C_BLUE, 0, tile + gap }, { C_YELLOW, tile + gap, tile + gap },
        }
        for _, tl in ipairs(tiles) do
          for r = 0, tile - 1 do
            local off = math.floor(math.sin((r + t * 0.15) * 0.35) * 2)
            drawRectFill(ox + tl[2] + off, oy + tl[3] + r, tile, 1, tl[1])
          end
        end
      end

      -- Control panel
      local sel = st.selected and st.entries[st.selected] or nil
      local title = st.playing and st.playing.name or (sel and sel.name or "(nothing selected)")
      local elapsed = st.playing and math.floor((getTime() - st.playing.startTick) / 100) or 0
      drawText(cx + 4, panelY + 2, fitText(title, cw - 96, SMLSIZE), C_BLACK, SMLSIZE)
      drawText(cx + cw - 4, panelY + 2,
        SND.fmtSec(elapsed) .. "/" .. SND.fmtSec(st.playing and st.playing.dur),
        C_DARK, SMLSIZE + RIGHT)

      local pbY = panelY + 15
      drawBevelBox(cx + 4, pbY, cw - 8, 6, false, C_LIGHT)
      if st.playing and st.playing.dur then
        local frac = clamp((getTime() - st.playing.startTick) / 100 / st.playing.dur, 0, 1)
        drawRectFill(cx + 5, pbY + 1, math.floor((cw - 10) * frac), 4, C_GREEN)
      end

      local trY = panelY + 25
      local trH = 17
      local bw = 24
      local gx = cx + 4
      -- [<<] disabled: firmware has no stop/seek/pause API
      drawBevelBox(gx, trY, bw, trH, false, C_FACE)
      GLYPH.tri(gx + 6, trY + 4, 8, 9, C_SHADOW, -1)
      drawRectFill(gx + 15, trY + 4, 2, 9, C_SHADOW)
      gx = gx + bw + 2
      -- [>] play selection
      drawButton(gx, trY, bw, trH, "", false, C_BLACK)
      GLYPH.tri(gx + 8, trY + 4, 9, 9, C_GREEN, 1)
      st.rects.play = { x = gx, y = trY, w = bw, h = trH }
      gx = gx + bw + 2
      -- [||] disabled
      drawBevelBox(gx, trY, bw, trH, false, C_FACE)
      GLYPH.pause(gx + 7, trY + 4, 9, C_SHADOW)
      gx = gx + bw + 2
      -- [] disabled
      drawBevelBox(gx, trY, bw, trH, false, C_FACE)
      GLYPH.stop(gx + 7, trY + 4, 9, C_SHADOW)

      local vsW = 64
      local vsX = cx + cw - vsW - 6
      drawRectFill(vsX - 12, trY + 5, 4, 7, C_BLACK)
      GLYPH.tri(vsX - 8, trY + 3, 8, 11, C_BLACK, 1)
      drawRectFill(vsX, trY + 7, vsW, 2, C_SHADOW)
      local kx = vsX + math.floor((st.vol - 1) / 4 * (vsW - 6))
      drawBevelBox(kx, trY + 2, 6, 12, true, C_FACE)
      st.rects.vol = { x = vsX - 12, y = trY, w = vsW + 12, h = trH, vx = vsX, vw = vsW }
    end,
    onTouch = function(w, event, tx, ty)
      local st = w.state
      local r = st.rects
      if event == EVT_TOUCH_SLIDE or event == EVT_TOUCH_TAP then
        if r.vol and hitRect(tx, ty, r.vol.x, r.vol.y, r.vol.w, r.vol.h) then
          st.vol = clamp(1 + math.floor((tx - r.vol.vx) / (r.vol.vw - 6) * 4 + 0.5), 1, 5)
          return
        end
      end
      if event ~= EVT_TOUCH_TAP then return end
      if r.scan and hitRect(tx, ty, r.scan.x, r.scan.y, r.scan.w, r.scan.h) then
        st.entries = SND.scan()
        st.selected = nil
        st.scroll = 0
        return
      end
      if r.scrollUp and hitRect(tx, ty, r.scrollUp.x, r.scrollUp.y, r.scrollUp.w, r.scrollUp.h) then
        st.scroll = clamp(st.scroll - 1, 0, math.max(0, #st.entries - 1))
        return
      end
      if r.scrollDn and hitRect(tx, ty, r.scrollDn.x, r.scrollDn.y, r.scrollDn.w, r.scrollDn.h) then
        st.scroll = st.scroll + 1
        return
      end
      if r.play and hitRect(tx, ty, r.play.x, r.play.y, r.play.w, r.play.h) then
        SND.play(st, st.selected and st.entries[st.selected] or nil)
        return
      end
      if r.rows then
        for _, row in ipairs(r.rows) do
          if hitRect(tx, ty, row.x, row.y, row.w, row.h) then
            st.selected = row.idx
            SND.play(st, st.entries[row.idx])
            return
          end
        end
      end
    end,
    -- Wheel events reach windows through onEvent, not onTouch
    onEvent = function(w, event)
      local st = w.state
      local n = #st.entries
      if n == 0 then return end
      local vis = st.visibleRows or 4
      if EVT_VIRTUAL_NEXT and event == EVT_VIRTUAL_NEXT then
        st.selected = st.selected and math.min(n, st.selected + 1) or 1
        if st.selected > st.scroll + vis then
          st.scroll = st.selected - vis
        end
      elseif EVT_VIRTUAL_PREV and event == EVT_VIRTUAL_PREV then
        st.selected = st.selected and math.max(1, st.selected - 1) or 1
        if st.selected - 1 < st.scroll then
          st.scroll = math.max(0, st.selected - 1)
        end
      end
    end,
  })
  if #win.state.entries == 0 then
    win.state.entries = SND.scan()
  end
  return win
end

---------------------------------------------------------------------
-- APP: NOTEPAD (text editor with touch keyboard)
---------------------------------------------------------------------
NP.keys = {
  "1234567890",
  "qwertyuiop",
  "asdfghjkl",
  "zxcvbnm,.-",
}

-- The capitals each key shifts to. All Latin here, so this could be string.upper,
-- but spelling it out keeps the two rows visibly in step.
NP.keysShift = {
  "1234567890",
  "QWERTYUIOP",
  "ASDFGHJKL",
  "ZXCVBNM,.-",
}

function NP.clampCur(st)
  st.cur = clamp(st.cur, 1, #st.text + 1)
end

-- 1-based offset where each line starts; last entry may point past the text
function NP.lineStarts(text)
  local starts = { 1 }
  for i = 1, #text do
    if string.sub(text, i, i) == "\n" then starts[#starts + 1] = i + 1 end
  end
  return starts
end

-- Line number and column of absolute cursor offset cur
function NP.cursorPos(text, cur, starts)
  local line = 1
  for i = 2, #starts do
    if starts[i] <= cur then line = i else break end
  end
  return line, cur - starts[line] + 1
end

function NP.insert(st, s)
  NP.clampCur(st)
  st.text = string.sub(st.text, 1, st.cur - 1) .. s .. string.sub(st.text, st.cur)
  st.cur = st.cur + #s
end

function NP.bspace(st)
  NP.clampCur(st)
  if st.cur > 1 then
    st.text = string.sub(st.text, 1, st.cur - 2) .. string.sub(st.text, st.cur)
    st.cur = st.cur - 1
  end
end

-- Move cursor up/down one line, keeping the column where possible
function NP.moveLine(st, delta)
  local starts = NP.lineStarts(st.text)
  local line, col = NP.cursorPos(st.text, st.cur, starts)
  line = clamp(line + delta, 1, #starts)
  local len = (line < #starts) and (starts[line + 1] - 1 - starts[line]) or (#st.text - starts[line] + 1)
  st.cur = starts[line] + clamp(col, 1, len) - 1
  NP.clampCur(st)
end

NP.dir = "/SCRIPTS/TOOLS/NOTES"

function NP.dirReady()
  if isDirEntry(NP.dir) then return true end
  if not mkdir then return false end
  local ok = pcall(mkdir, NP.dir)
  return ok and isDirEntry(NP.dir)
end

function NP.defaultName()
  local dt = getDateTime and getDateTime() or nil
  if not dt then return "note.txt" end
  -- seconds keep two notes opened in the same minute from overwriting each other
  return string.format("note_%04d-%02d-%02d_%02d%02d%02d.txt",
    dt.year or 0, dt.mon or 0, dt.day or 0, dt.hour or 0, dt.min or 0, dt.sec or 0)
end

-- Shared touch keyboard: char rows plus a caller-supplied special row
function NP.drawKeys(cx, ky, cw, kh, st, specs, maxKeyH)
  st.rects.keys = st.rects.keys or {}
  local keyH = math.floor(kh / (#NP.keys + 1))
  if maxKeyH and keyH > maxKeyH then keyH = maxKeyH end
  -- the key shows what it will insert, so a caps press is legible at a glance
  local kw = math.floor(cw / 10)
  for r = 1, #NP.keys do
    local chars = st.caps and NP.keysShift[r] or NP.keys[r]
    -- real keyboards stagger rows; center each so short rows sit evenly
    local rowX = cx + math.floor((cw - #chars * kw) / 2)
    for c = 1, #chars do
      local chx = rowX + (c - 1) * kw
      local y = ky + (r - 1) * keyH
      local ch = string.sub(chars, c, c)
      drawButton(chx, y, kw - 1, keyH - 1, ch, false, C_BLACK)
      st.rects.keys[#st.rects.keys + 1] = { ch = ch, x = chx, y = y, w = kw - 1, h = keyH - 1 }
    end
  end
  local sy = ky + #NP.keys * keyH
  local sw = math.floor(cw / #specs)
  for i, sd in ipairs(specs) do
    local sxx = cx + (i - 1) * sw
    drawButton(sxx, sy, sw - 1, keyH - 1, sd.label, false, C_BLACK)
    st.rects.keys[#st.rects.keys + 1] = { fn = sd.fn, x = sxx, y = sy, w = sw - 1, h = keyH - 1 }
  end
end

function NP.tapKeys(st, tx, ty)
  for _, k in ipairs(st.rects.keys or {}) do
    if hitRect(tx, ty, k.x, k.y, k.w, k.h) then
      if k.ch then
        NP.insert(st, k.ch)
      elseif k.fn then
        k.fn()
      end
      return true
    end
  end
  return false
end

function NP.specs(st, extra)
  local specs = {
    { label = "Caps", fn = function() st.caps = not st.caps end },
    { label = "Space", fn = function() NP.insert(st, " ") end },
    { label = "Bksp",  fn = function() NP.bspace(st) end },
  }
  for _, sd in ipairs(extra) do specs[#specs + 1] = sd end
  return specs
end

openNotepad = function(path)
  local content
  local savePath = path
  local dir
  local isNew = (path == nil)
  if path then
    content = readAll(path, 8192)
    if not content then
      showMessageBox("Notepad", "Cannot read:\n" .. tostring(path))
      return
    end
    dir = splitPath(path)
  else
    content = ""
    dir = NP.dir
    savePath = joinPath(NP.dir, NP.defaultName())
  end
  local _, fname = splitPath(savePath)
  return openWindow({
    id = "notepad:" .. savePath,
    title = "Notepad - " .. fname,
    w = W - 8,
    h = DESK_H - 8,
    x = 4,
    y = 4,
    state = { path = savePath, dir = dir, isNew = isNew, text = content, cur = #content + 1, scroll = 0, caps = false, maxScroll = 0, rects = { keys = {} } },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      st.rects = { keys = {} }

      -- Text area
      local textH = math.floor(ch * 0.52)
      drawBevelBox(cx, cy, cw, textH, false, C_WHITE)
      local charW, lineH = textSize("Mg", SMLSIZE)
      local rowH = math.max(6, lineH + 2)
      local rows = math.max(1, math.floor((textH - 4) / rowH))
      -- one char of slack for the "|" cursor appended to the cursor's own row
      local maxChars = math.max(1, math.floor((cw - 30 - charW) / charW))

      local lines = {}
      for ln in string.gmatch(st.text .. "\n", "([^\n]*)\n") do
        lines[#lines + 1] = ln
      end
      st.maxScroll = math.max(0, #lines - rows)
      NP.clampCur(st)
      st.curLine, st.curCol = NP.cursorPos(st.text, st.cur, NP.lineStarts(st.text))
      st.scroll = clamp(st.scroll, 0, st.maxScroll)
      -- keep cursor row visible
      if st.curLine <= st.scroll then st.scroll = st.curLine - 1 end
      if st.curLine > st.scroll + rows - 1 then st.scroll = st.curLine - rows + 1 end

      for i = 1, rows do
        local ln = lines[st.scroll + i]
        if not ln then break end
        local isCur = (st.scroll + i == st.curLine)
        -- keep the caret's column inside the visible window
        local colOff = isCur and math.max(0, st.curCol - maxChars) or 0
        local txt
        if isCur then
          -- draw the line in two slices with the caret between them, so it sits at
          -- the insert point instead of after the last visible char
          local head = (st.curCol - 1 >= colOff + 1) and string.sub(ln, colOff + 1, st.curCol - 1) or ""
          local tail = string.sub(ln, st.curCol, colOff + maxChars - 1)
          txt = head .. "|" .. tail
        else
          txt = string.sub(ln, colOff + 1, colOff + maxChars)
        end
        drawText(cx + 4, cy + 2 + (i - 1) * rowH, txt, C_BLACK, SMLSIZE)
      end

      -- Scroll buttons
      local sx = cx + cw - 16
      drawButton(sx, cy + 2, 14, 14, "^", false, C_BLACK)
      drawButton(sx, cy + 18, 14, 14, "v", false, C_BLACK)
      st.rects.up = { x = sx, y = cy + 2, w = 14, h = 14 }
      st.rects.dn = { x = sx, y = cy + 18, w = 14, h = 14 }

      -- Touch keyboard
      local kbY = cy + textH + 4
      local specs = NP.specs(st, {
        { label = "Enter", fn = function() NP.insert(st, "\n") end },
        { label = "Save",  fn = function()
            if st.isNew and not NP.dirReady() then
              showMessageBox("Notepad", "Cannot create:\n" .. NP.dir)
              return
            end
            if not writeAll(st.path, st.text) then
              showMessageBox("Notepad", "Save failed")
              return
            end
            local _, nm = splitPath(st.path)
            st.isNew = false
            w.title = "Notepad - " .. nm
            setStatus("Saved: " .. nm)
          end },
      })
      NP.drawKeys(cx, kbY, cw, ch - textH - 4, st, specs)
    end,
    onTouch = function(w, event, tx, ty)
      local st = w.state
      if event ~= EVT_TOUCH_TAP then return end
      if st.rects.up and hitRect(tx, ty, st.rects.up.x, st.rects.up.y, st.rects.up.w, st.rects.up.h) then
        NP.moveLine(st, -1)
        return
      end
      if st.rects.dn and hitRect(tx, ty, st.rects.dn.x, st.rects.dn.y, st.rects.dn.w, st.rects.dn.h) then
        NP.moveLine(st, 1)
        return
      end
      NP.tapKeys(st, tx, ty)
    end,
    -- the same wheel that steps through lists walks the cursor one char at a time
    onEvent = function(w, event)
      local st = w.state
      if EVT_VIRTUAL_NEXT and event == EVT_VIRTUAL_NEXT then
        st.cur = clamp(st.cur + 1, 1, #st.text + 1)
      elseif EVT_VIRTUAL_PREV and event == EVT_VIRTUAL_PREV then
        st.cur = clamp(st.cur - 1, 1, #st.text + 1)
      end
    end,
  })
end

---------------------------------------------------------------------
-- APP: CALCULATOR
---------------------------------------------------------------------
-- Keypad rows; a row with a single label is drawn as one full-width key
CALC.rows = {
  { "C", "CE", "Bksp", "+/-" },
  { "7", "8", "9", "/" },
  { "4", "5", "6", "*" },
  { "1", "2", "3", "-" },
  { "%", "0", ".", "+" },
  { "=" },
}

function CALC.clear(st)
  st.display = "0"
  st.acc = nil
  st.pendingOp = nil
  st.repeatOp = nil
  st.repeatOperand = nil
  st.fresh = true
  st.err = nil
end

function CALC.showNum(st, n)
  st.display = string.format("%.10g", n)
end

function CALC.compute(a, op, b)
  if op == "+" then return a + b end
  if op == "-" then return a - b end
  if op == "*" then return a * b end
  if b == 0 then return nil, "Div by zero" end
  return a / b
end

-- A failed operation latches until the next key press clears it
function CALC.fail(st, msg)
  st.err = msg
  st.acc = nil
  st.pendingOp = nil
  st.repeatOp = nil
  st.repeatOperand = nil
  st.display = msg
  st.fresh = true
end

function CALC.digit(st, d)
  if st.err then CALC.clear(st) end
  if st.fresh then
    st.display = d
    st.fresh = false
  elseif #st.display < 14 then
    st.display = (st.display == "0") and d or (st.display .. d)
  end
end

function CALC.dot(st)
  if st.err then CALC.clear(st) end
  if st.fresh then
    st.display = "0."
    st.fresh = false
  elseif not string.find(st.display, ".", 1, true) then
    st.display = st.display .. "."
  end
end

function CALC.bspace(st)
  if st.err or st.fresh then return end
  local d = string.sub(st.display, 1, -2)
  if d == "" or d == "-" then d = "0" end
  st.display = d
end

function CALC.negate(st)
  if st.err then return end
  if st.display == "0" then return end
  if string.sub(st.display, 1, 1) == "-" then
    st.display = string.sub(st.display, 2)
  else
    st.display = "-" .. st.display
  end
end

-- Windows behaviour: + and - take the percent of the accumulator, * and / of the entry
function CALC.percent(st)
  if st.err then return end
  local v = tonumber(st.display)
  if not v then return end
  if st.acc and (st.pendingOp == "+" or st.pendingOp == "-") then
    v = st.acc * v / 100
  else
    v = v / 100
  end
  CALC.showNum(st, v)
end

function CALC.operator(st, op)
  if st.err then return end
  local b = tonumber(st.display) or 0
  if st.pendingOp and not st.fresh then
    local r, err = CALC.compute(st.acc, st.pendingOp, b)
    if not r then
      CALC.fail(st, err)
      return
    end
    st.acc = r
    CALC.showNum(st, r)
  else
    st.acc = b
  end
  st.pendingOp = op
  st.repeatOp = nil
  st.repeatOperand = nil
  st.fresh = true
end

function CALC.equals(st)
  if st.err then return end
  local op, b
  if st.pendingOp then
    op = st.pendingOp
    b = tonumber(st.display)
  elseif st.repeatOp then
    -- a second "=" repeats the last operation
    op = st.repeatOp
    b = st.repeatOperand
  else
    return
  end
  if not b then return end
  local r, err = CALC.compute(st.acc, op, b)
  if not r then
    CALC.fail(st, err)
    return
  end
  st.repeatOp = op
  st.repeatOperand = b
  st.pendingOp = nil
  st.acc = r
  CALC.showNum(st, r)
  st.fresh = true
end

function CALC.key(st, k)
  if k == "C" then
    CALC.clear(st)
  elseif k == "CE" then
    st.display = "0"
    st.fresh = true
  elseif k == "Bksp" then
    CALC.bspace(st)
  elseif k == "+/-" then
    CALC.negate(st)
  elseif k == "%" then
    CALC.percent(st)
  elseif k == "=" then
    CALC.equals(st)
  elseif k == "." then
    CALC.dot(st)
  elseif k == "+" or k == "-" or k == "*" or k == "/" then
    CALC.operator(st, k)
  else
    CALC.digit(st, k)
  end
end

local openCalcApp = function()
  openWindow({
    id = "calc",
    title = "Calculator",
    w = W - 8,
    h = DESK_H - 8,
    x = 4,
    y = 4,
    state = { display = "0", acc = nil, pendingOp = nil, repeatOp = nil, repeatOperand = nil, fresh = true, err = nil, rects = { keys = {} } },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      st.rects = { keys = {} }

      -- MIDSIZE runs ~20px, so the fixed offset below clipped the value against
      -- the lower bevel; measure it instead. textSize returns a flat 10 for
      -- every flag set when lcd.sizeText is absent, hence the floor.
      local _, valH = textSize("0", MIDSIZE)
      if valH < 12 then valH = 20 end
      local dispH = math.max(28, math.floor(ch * 0.25))
      drawBevelBox(cx, cy, cw, dispH, false, C_WHITE)
      if st.pendingOp and st.acc and dispH >= valH + 16 then
        drawText(cx + cw - 6, cy + 3, string.format("%.10g", st.acc) .. " " .. st.pendingOp, C_DARK, SMLSIZE + RIGHT)
      end
      drawText(cx + cw - 6, cy + dispH - valH - 4, st.display, C_BLACK, MIDSIZE + RIGHT)

      local ky = cy + dispH + 4
      local keyH = math.max(12, math.floor((ch - dispH - 4) / #CALC.rows))
      local keyW = math.floor(cw / 4)
      for r = 1, #CALC.rows do
        local row = CALC.rows[r]
        for c = 1, #row do
          local label = row[c]
          local kx = cx + (c - 1) * keyW
          local kw = (#row == 1) and (cw - 2) or (keyW - 1)
          local yy = ky + (r - 1) * keyH
          drawButton(kx, yy, kw, keyH - 1, label, false, C_BLACK)
          st.rects.keys[#st.rects.keys + 1] = { key = label, x = kx, y = yy, w = kw, h = keyH - 1 }
        end
      end
    end,
    onTouch = function(w, event, tx, ty)
      if event ~= EVT_TOUCH_TAP then return end
      for _, k in ipairs(w.state.rects.keys or {}) do
        if hitRect(tx, ty, k.x, k.y, k.w, k.h) then
          CALC.key(w.state, k.key)
          return
        end
      end
    end,
  })
end

---------------------------------------------------------------------
-- APP: TOOLS RUNNER
---------------------------------------------------------------------
local function scanToolsScripts(st)
  local list = {}
  for _, fname in ipairs(safeDir(TOOLS_DIR)) do
    if getExt(fname) == "lua" and string.lower(fname) ~= "winos.lua" then
      list[#list + 1] = fname
    end
  end
  st.scripts = list
  st.selected = #list > 0 and 1 or nil
  st.scroll = 0
end

openToolsRunner = function()
  local tw = math.min(math.floor(W * 0.72), W - 20)
  local th = math.min(math.floor(DESK_H * 0.84), DESK_H - 14)
  local win = openWindow({
    id = "tools",
    title = "Tools Runner (/SCRIPTS/TOOLS)",
    w = tw,
    h = th,
    x = math.floor(W * 0.146),
    y = math.floor(DESK_H * 0.074),
    state = { scripts = {}, selected = nil, scroll = 0, rects = {} },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      st.rects = { rows = {} }

      local listH = ch - BTN_H - 5
      local scrollW = 22
      local listW = cw - scrollW - 2
      drawBevelBox(cx, cy + 2, listW, listH, false, C_WHITE)

      local rowH = 18
      local vis = math.max(1, math.floor((listH - 4) / rowH))
      st.visibleRows = vis
      st.scroll = clamp(st.scroll, 0, math.max(0, #st.scripts - vis))

      if #st.scripts == 0 then
        drawText(cx + 8, cy + 10, "No .lua scripts found in /SCRIPTS/TOOLS", C_SHADOW, SMLSIZE)
      else
        for i = 1, vis do
          local idx = st.scroll + i
          local name = st.scripts[idx]
          if not name then break end
          local ry = cy + 4 + (i - 1) * rowH
          local isSel = (st.selected == idx)
          if isSel then drawRectFill(cx + 2, ry, listW - 4, rowH, C_NAVY) end
          drawText(cx + 6, ry + 2, fitText(name, listW - 12, SMLSIZE), isSel and C_WHITE or C_BLACK, SMLSIZE)
          st.rects.rows[#st.rects.rows + 1] = { idx = idx, x = cx + 2, y = ry, w = listW - 4, h = rowH }
        end
      end

      local sx = cx + listW + 2
      local bh = math.floor(listH / 2) - 1
      drawButton(sx, cy + 2, scrollW, bh, "^", false, C_BLACK)
      drawButton(sx, cy + 2 + bh + 2, scrollW, bh, "v", false, C_BLACK)
      st.rects.up = { x = sx, y = cy + 2, w = scrollW, h = bh }
      st.rects.dn = { x = sx, y = cy + 2 + bh + 2, w = scrollW, h = bh }

      local ay = cy + ch - BTN_H - 1
      local runW = math.max(70, math.min(120, math.floor(cw * 0.28)))
      local refW = math.max(56, math.min(100, math.floor(cw * 0.22)))
      local refX = cx + runW + 4
      drawButton(cx, ay, runW, BTN_H, "Run Script", false, C_GREEN)
      drawButton(refX, ay, refW, BTN_H, "Refresh", false, C_BLACK)
      st.rects.runBtn = { x = cx, y = ay, w = runW, h = BTN_H }
      st.rects.refBtn = { x = refX, y = ay, w = refW, h = BTN_H }
    end,
    onTouch = function(w, event, tx, ty)
      if event ~= EVT_TOUCH_TAP then return end
      local st = w.state
      local r = st.rects
      if r.up and hitRect(tx, ty, r.up.x, r.up.y, r.up.w, r.up.h) then
        st.scroll = math.max(0, st.scroll - 2)
      elseif r.dn and hitRect(tx, ty, r.dn.x, r.dn.y, r.dn.w, r.dn.h) then
        st.scroll = st.scroll + 2
      elseif r.refBtn and hitRect(tx, ty, r.refBtn.x, r.refBtn.y, r.refBtn.w, r.refBtn.h) then
        scanToolsScripts(st)
      elseif r.runBtn and hitRect(tx, ty, r.runBtn.x, r.runBtn.y, r.runBtn.w, r.runBtn.h) then
        local name = st.selected and st.scripts[st.selected]
        if name then launchToolScript(joinPath(TOOLS_DIR, name), name) end
      else
        for _, rr in ipairs(r.rows) do
          if hitRect(tx, ty, rr.x, rr.y, rr.w, rr.h) then
            st.selected = rr.idx
            return
          end
        end
      end
    end,
    onEvent = function(w, event)
      local st = w.state
      local n = #st.scripts
      if n == 0 then return end
      local vis = st.visibleRows or 6
      if EVT_VIRTUAL_NEXT and event == EVT_VIRTUAL_NEXT then
        st.selected = st.selected and math.min(n, st.selected + 1) or 1
        if st.selected > st.scroll + vis then
          st.scroll = st.selected - vis
        end
      elseif EVT_VIRTUAL_PREV and event == EVT_VIRTUAL_PREV then
        st.selected = st.selected and math.max(1, st.selected - 1) or 1
        if st.selected - 1 < st.scroll then
          st.scroll = math.max(0, st.selected - 1)
        end
      elseif EVT_VIRTUAL_ENTER and event == EVT_VIRTUAL_ENTER and st.selected then
        local name = st.scripts[st.selected]
        if name then launchToolScript(joinPath(TOOLS_DIR, name), name) end
      end
    end,
  })
  if #win.state.scripts == 0 then
    scanToolsScripts(win.state)
  end
end

---------------------------------------------------------------------
-- APP: WALLPAPER / DISPLAY PROPERTIES
---------------------------------------------------------------------
local function buildWallpaperItems(st)
  local items = {}
  for _, name in ipairs(BUILTIN_THEMES) do
    items[#items + 1] = { label = "[Theme] " .. name, mode = "theme", value = name }
  end
  for _, path in ipairs(scanImageWallpapers()) do
    local _, fname = splitPath(path)
    items[#items + 1] = { label = "[Img] " .. fname, mode = "image", value = path }
  end
  st.items = items
end

openWallpaperApp = function()
  local pw = math.min(math.floor(W * 0.68), W - 24)
  local ph = math.min(math.floor(DESK_H * 0.81), DESK_H - 16)
  local win = openWindow({
    id = "wallpaper",
    title = "Display Properties - Wallpaper",
    w = pw,
    h = ph,
    x = math.floor(W * 0.183),
    y = math.floor(DESK_H * 0.082),
    state = { items = {}, scroll = 0, rects = {} },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      st.rects = { rows = {} }

      drawText(cx + 4, cy + 3, "Tap a wallpaper to apply:", C_BLACK, SMLSIZE)

      local listY = cy + 20
      local listH = ch - BTN_H - 23
      local scrollW = 22
      local listW = cw - scrollW - 2
      drawBevelBox(cx, listY, listW, listH, false, C_WHITE)

      local rowH = 18
      local vis = math.max(1, math.floor((listH - 4) / rowH))
      st.visibleRows = vis
      st.scroll = clamp(st.scroll, 0, math.max(0, #st.items - vis))

      for i = 1, vis do
        local idx = st.scroll + i
        local it = st.items[idx]
        if not it then break end
        local ry = listY + 2 + (i - 1) * rowH
        local isCur = (wallpaper.mode == it.mode and wallpaper.value == it.value)
        if isCur then drawRectFill(cx + 2, ry, listW - 4, rowH, C_NAVY) end
        drawText(cx + 6, ry + 2, fitText(it.label, listW - 12, SMLSIZE), isCur and C_WHITE or C_BLACK, SMLSIZE)
        st.rects.rows[#st.rects.rows + 1] = { idx = idx, x = cx + 2, y = ry, w = listW - 4, h = rowH }
      end

      local sx = cx + listW + 2
      local bh = math.floor(listH / 2) - 1
      drawButton(sx, listY, scrollW, bh, "^", false, C_BLACK)
      drawButton(sx, listY + bh + 2, scrollW, bh, "v", false, C_BLACK)
      st.rects.up = { x = sx, y = listY, w = scrollW, h = bh }
      st.rects.dn = { x = sx, y = listY + bh + 2, w = scrollW, h = bh }

      local ay = cy + ch - BTN_H - 1
      local refW = math.max(56, math.min(110, math.floor(cw * 0.26)))
      drawButton(cx, ay, refW, BTN_H, "Refresh", false, C_BLACK)
      st.rects.refBtn = { x = cx, y = ay, w = refW, h = BTN_H }
      drawText(cx + refW + 8, ay + 4, "Also via My Radio -> Img", C_DARK, SMLSIZE)
    end,
    onTouch = function(w, event, tx, ty)
      if event ~= EVT_TOUCH_TAP then return end
      local st = w.state
      local r = st.rects
      if r.up and hitRect(tx, ty, r.up.x, r.up.y, r.up.w, r.up.h) then
        st.scroll = math.max(0, st.scroll - 2)
      elseif r.dn and hitRect(tx, ty, r.dn.x, r.dn.y, r.dn.w, r.dn.h) then
        st.scroll = st.scroll + 2
      elseif r.refBtn and hitRect(tx, ty, r.refBtn.x, r.refBtn.y, r.refBtn.w, r.refBtn.h) then
        buildWallpaperItems(st)
      else
        for _, rr in ipairs(r.rows) do
          if hitRect(tx, ty, rr.x, rr.y, rr.w, rr.h) then
            local it = st.items[rr.idx]
            if it then
              applyWallpaper(it.mode, it.value)
              if wallpaper.errorMsg then
                showMessageBox("Wallpaper", wallpaper.errorMsg)
              end
            end
            return
          end
        end
      end
    end,
    onEvent = function(w, event)
      local st = w.state
      local vis = st.visibleRows or 6
      local maxScroll = math.max(0, #st.items - vis)
      if EVT_VIRTUAL_NEXT and event == EVT_VIRTUAL_NEXT then
        st.scroll = math.min(maxScroll, st.scroll + 1)
      elseif EVT_VIRTUAL_PREV and event == EVT_VIRTUAL_PREV then
        st.scroll = math.max(0, st.scroll - 1)
      end
    end,
  })
  buildWallpaperItems(win.state)
end

---------------------------------------------------------------------
-- APP: THEME COLOR & CLOCK SETTINGS
---------------------------------------------------------------------
local function openThemeColorApp()
  local tw = math.min(math.floor(W * 0.52), W - 16)
  local th = math.min(math.floor(DESK_H * 0.61), DESK_H - 16)
  openWindow({
    id = "themecolor",
    title = "Theme Color",
    w = tw,
    h = th,
    x = math.floor((W - tw) / 2),
    y = math.floor((DESK_H - th) / 2),
    state = { rects = {} },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      st.rects = {}
      drawRectFill(cx, cy, cw, ch, C_FACE)
      drawText(cx + 6, cy + 4, "Select UI Theme:", C_UI_TEXT, SMLSIZE)
      local pitch = math.max(12, math.min(23, math.floor((ch - 26) / #UI_THEMES)))
      local rowH = pitch - 2
      for i, thm in ipairs(UI_THEMES) do
        local ry = cy + 22 + (i - 1) * pitch
        local active = (uiTheme == thm.name)
        drawButton(cx + 6, ry, cw - 12, rowH, (active and "* " or "") .. thm.name, active, active and C_NAVY or C_UI_TEXT)
        st.rects[#st.rects + 1] = { x = cx + 6, y = ry, w = cw - 12, h = rowH, name = thm.name }
      end
    end,
    onTouch = function(w, event, tx, ty)
      if event ~= EVT_TOUCH_TAP then return end
      for _, rr in ipairs(w.state.rects) do
        if hitRect(tx, ty, rr.x, rr.y, rr.w, rr.h) then
          applyUiTheme(rr.name)
          setStatus("Theme: " .. rr.name)
          return
        end
      end
    end,
  })
end

local function openClockSettingsApp()
  local kw = math.min(math.floor(W * 0.56), W - 16)
  local kh = math.min(math.floor(DESK_H * 0.65), DESK_H - 16)
  openWindow({
    id = "clockset",
    title = "Clock Settings",
    w = kw,
    h = kh,
    x = math.floor((W - kw) / 2),
    y = math.floor((DESK_H - kh) / 2),
    state = { rects = {} },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      st.rects = {}
      drawRectFill(cx, cy, cw, ch, C_FACE)

      local pitch = math.max(BTN_H + 2, math.min(26, math.floor((ch - BTN_H - 8) / 4)))
      local y0 = cy + 6

      local fmtLbl = clockCfg.use24h and "Format: 24-Hour" or "Format: 12-Hour (AM/PM)"
      drawButton(cx + 8, y0, cw - 16, BTN_H, fmtLbl, false, C_UI_TEXT)
      st.rects.fmt = { x = cx + 8, y = y0, w = cw - 16, h = BTN_H }

      local secLbl = clockCfg.showSec and "Seconds: ON (HH:MM:SS)" or "Seconds: OFF (HH:MM)"
      drawButton(cx + 8, y0 + pitch, cw - 16, BTN_H, secLbl, false, C_UI_TEXT)
      st.rects.sec = { x = cx + 8, y = y0 + pitch, w = cw - 16, h = BTN_H }

      local stepW = math.max(24, math.min(40, math.floor(cw * 0.135)))
      local minusX = cx + math.floor(cw * 0.42)
      local plusX = cx + math.floor(cw * 0.73)
      local rowY = y0 + pitch * 2
      drawText(cx + 8, rowY + 4, "Hour Offset:", C_UI_TEXT, SMLSIZE)
      drawButton(minusX, rowY, stepW, BTN_H, "-", false, C_UI_TEXT)
      local offTxt = string.format("%+dh", clockCfg.hourOffset or 0)
      drawText(cx + math.floor(cw * 0.64), rowY + 4, offTxt, C_UI_TEXT, SMLSIZE + CENTER)
      drawButton(plusX, rowY, stepW, BTN_H, "+", false, C_UI_TEXT)
      st.rects.minus = { x = minusX, y = rowY, w = stepW, h = BTN_H }
      st.rects.plus = { x = plusX, y = rowY, w = stepW, h = BTN_H }

      local dtLbl = clockShowDate and "Taskbar: Showing Date" or "Taskbar: Showing Time"
      drawButton(cx + 8, y0 + pitch * 3, cw - 16, BTN_H, dtLbl, false, C_UI_TEXT)
      st.rects.dt = { x = cx + 8, y = y0 + pitch * 3, w = cw - 16, h = BTN_H }

      local ow = okBtnW(cw)
      local obx = cx + math.floor((cw - ow) / 2)
      local oby = cy + ch - BTN_H - 2
      drawButton(obx, oby, ow, BTN_H, "OK", false, C_UI_TEXT)
      st.rects.ok = { x = obx, y = oby, w = ow, h = BTN_H }
    end,
    onTouch = function(w, event, tx, ty)
      if event ~= EVT_TOUCH_TAP then return end
      local r = w.state.rects
      if r.fmt and hitRect(tx, ty, r.fmt.x, r.fmt.y, r.fmt.w, r.fmt.h) then
        clockCfg.use24h = not clockCfg.use24h
        saveConfig()
      elseif r.sec and hitRect(tx, ty, r.sec.x, r.sec.y, r.sec.w, r.sec.h) then
        clockCfg.showSec = not clockCfg.showSec
        saveConfig()
      elseif r.minus and hitRect(tx, ty, r.minus.x, r.minus.y, r.minus.w, r.minus.h) then
        clockCfg.hourOffset = clamp((clockCfg.hourOffset or 0) - 1, -12, 12)
        saveConfig()
      elseif r.plus and hitRect(tx, ty, r.plus.x, r.plus.y, r.plus.w, r.plus.h) then
        clockCfg.hourOffset = clamp((clockCfg.hourOffset or 0) + 1, -12, 12)
        saveConfig()
      elseif r.dt and hitRect(tx, ty, r.dt.x, r.dt.y, r.dt.w, r.dt.h) then
        clockShowDate = not clockShowDate
      elseif r.ok and hitRect(tx, ty, r.ok.x, r.ok.y, r.ok.w, r.ok.h) then
        closeWindow(w)
      end
    end,
  })
end

---------------------------------------------------------------------
-- CONTEXT MENU (LONG PRESS)
---------------------------------------------------------------------
local recycleBin -- forward decl: defined below with folder helpers
local function openContextMenu(target, px, py)
  startOpen = false
  gamesOpen = false
  systemOpen = false
  local items
  if target == "recycle" then
    local rec = recycleBin.find()
    local count = rec and #(rec.members or {}) or 0
    items = {
      { label = "Clear all (" .. count .. ")", action = function()
          if count == 0 then setStatus("Recycle already empty"); return end
          local refs = {}
          for _, ref in ipairs(rec.members or {}) do refs[#refs + 1] = ref end
          for _, ref in ipairs(refs) do
            local found = false
            for _, ic in ipairs(DESKTOP_ICONS or {}) do
              if ic.id == ref then recycleBin.purge(ic); found = true; break end
            end
            if not found then
              for _, fd in ipairs(DESKTOP_FOLDERS or {}) do
                if ("@" .. fd.name) == ref then recycleBin.purge(fd); found = true; break end
              end
            end
          end
          saveConfig()
          setStatus("Recycle cleared")
        end },
    }
  elseif target == "clock" then
    items = {
      { label = clockCfg.use24h and "> 24-Hour" or "  24-Hour",
        action = function() clockCfg.use24h = true;  saveConfig(); setStatus("Clock: 24-hour format") end },
      { label = clockCfg.use24h and "  12-Hour" or "> 12-Hour",
        action = function() clockCfg.use24h = false; saveConfig(); setStatus("Clock: 12-hour format") end },
      { label = "Clock Settings...", action = function() openClockSettingsApp() end },
      { label = "Toggle Date/Time",  action = function() clockShowDate = not clockShowDate end },
    }
  else
    items = {
      { label = "New Folder",        action = function() openNewFolderDialog() end },
      { label = "Change Wallpaper",  action = function() openWallpaperApp() end },
      { label = "Theme Color",       action = function() openThemeColorApp() end },
      { label = "Refresh",           action = function() setStatus("Refreshed") end },
      { label = "Properties",        action = function() openAboutApp() end },
    }
  end
  local mw = 132
  local itemH = 22
  local mh = #items * itemH + 6
  local mx = clamp(px, 2, W - mw - 2)
  local my = clamp(py - (target == "clock" and mh or 0), 2, DESK_H - mh - 2)
  contextMenu = { x = mx, y = my, w = mw, h = mh, itemH = itemH, items = items }
end

local function drawContextMenu()
  if not contextMenu then return end
  local cm = contextMenu
  drawBevelBox(cm.x, cm.y, cm.w, cm.h, true, C_FACE)
  for i, it in ipairs(cm.items) do
    local iy = cm.y + 3 + (i - 1) * cm.itemH
    drawText(cm.x + 8, iy + 4, it.label, C_UI_TEXT, SMLSIZE)
  end
end

---------------------------------------------------------------------
-- APP: ABOUT RADIO / SYSTEM INFO
---------------------------------------------------------------------
openAboutApp = function()
  local aw = math.min(math.floor(W * 0.62), W - 16)
  local ah = math.min(math.floor(DESK_H * 0.64), DESK_H - 16)
  openWindow({
    id = "about",
    title = "About Radio (WinOS)",
    w = aw,
    h = ah,
    x = math.floor(W * 0.198),
    y = math.floor(DESK_H * 0.131),
    state = {},
    draw = function(w, cx, cy, cw, ch)
      drawRectFill(cx + 2, cy + 2, cw - 4, ch - 4, C_FACE)
      local ver = "EdgeTX"
      if getVersion then
        local ok, v, rad = pcall(getVersion)
        if ok and v then ver = tostring(v) .. (rad and (" (" .. tostring(rad) .. ")") or "") end
      end
      local dt = getDateTime and getDateTime() or { year = 2026, mon = 1, day = 1, hour = 0, min = 0 }
      local batStr = "N/A"
      if getValue then
        local okB, bv = pcall(getValue, "tx-voltage")
        if okB and type(bv) == "number" and bv > 0 then
          batStr = string.format("%.2f V", bv)
        end
      end

      local pitch = math.max(12, math.min(18, math.floor((ch - 32) / 6)))
      local ty = cy + 6
      drawText(cx + 8, ty, "WinOS for EdgeTX", C_NAVY, SMLSIZE + BOLD)
      drawText(cx + 8, ty + pitch, "vibecoded by Akceptor", C_SHADOW, SMLSIZE)
      drawText(cx + 8, ty + pitch * 2, fitText("Firmware: " .. ver, cw - 16, SMLSIZE), C_BLACK, SMLSIZE)
      drawText(cx + 8, ty + pitch * 3, string.format("Display : %dx%d", W, H), C_BLACK, SMLSIZE)
      drawText(cx + 8, ty + pitch * 4, string.format("Date    : %04d-%02d-%02d %02d:%02d", dt.year, dt.mon, dt.day, dt.hour, dt.min), C_BLACK, SMLSIZE)
      drawText(cx + 8, ty + pitch * 5, "TX Batt : " .. batStr, C_BLACK, SMLSIZE)

      local ow = okBtnW(cw)
      local bx = cx + math.floor((cw - ow) / 2)
      local by = cy + ch - BTN_H - 4
      drawButton(bx, by, ow, BTN_H, "OK", false, C_BLACK)
      w.state.okRect = { x = bx, y = by, w = ow, h = BTN_H }
    end,
    onTouch = function(w, event, tx, ty)
      if event == EVT_TOUCH_TAP and w.state.okRect then
        local r = w.state.okRect
        if hitRect(tx, ty, r.x, r.y, r.w, r.h) then closeWindow(w) end
      end
    end,
  })
end

---------------------------------------------------------------------
-- APP: KEYS (last input event display)
---------------------------------------------------------------------
openKeysApp = function()
  local kw = math.min(math.floor(W * 0.50), W - 16)
  -- lower bound keeps the event name, raw-code line and OK button from stacking
  local kh = math.max(TITLE_H + 81, math.min(math.floor(DESK_H * 0.41), DESK_H - 16))
  openWindow({
    id = "keys",
    title = "Keys",
    w = kw,
    h = kh,
    x = math.floor((W - kw) / 2),
    y = math.floor((DESK_H - kh) / 2),
    state = {},
    draw = function(w, cx, cy, cw, ch)
      drawRectFill(cx + 2, cy + 2, cw - 4, ch - 4, C_FACE)
      if not lastKeyEvent then
        drawText(cx + 6, cy + 18, "Press any key...", C_DARK, SMLSIZE)
      else
        local name = lastKeyEvent.name or ("event #" .. tostring(lastKeyEvent.code))
        drawText(cx + 6, cy + 14, fitText(name, cw - 12, SMLSIZE + BOLD), C_NAVY, SMLSIZE + BOLD)
        drawText(cx + 6, cy + 36, "raw code: " .. tostring(lastKeyEvent.code), C_BLACK, SMLSIZE)
      end
      local ow = okBtnW(cw)
      local bx = cx + math.floor((cw - ow) / 2)
      local by = cy + ch - BTN_H - 4
      drawButton(bx, by, ow, BTN_H, "OK", false, C_BLACK)
      w.state.okRect = { x = bx, y = by, w = ow, h = BTN_H }
    end,
    onTouch = function(w, event, tx, ty)
      if event == EVT_TOUCH_TAP and w.state.okRect then
        local r = w.state.okRect
        if hitRect(tx, ty, r.x, r.y, r.w, r.h) then closeWindow(w) end
      end
    end,
  })
end

---------------------------------------------------------------------
-- DESKTOP ICONS
---------------------------------------------------------------------
local function openCalendarApp()
  launchFirstAvailable({ "/SCRIPTS/TOOLS/Calendar.lua", "/SCRIPTS/Calendar.lua" }, "Calendar.lua")
end

local function openDoomApp()
  launchFirstAvailable({ "/SCRIPTS/TOOLS/Doom.lua" }, "Doom.lua")
end

local function openDoom3DApp()
  launchFirstAvailable({ "/SCRIPTS/TOOLS/Doom3D.lua" }, "Doom3D.lua")
end

local ICON_X0 = clamp(math.floor(W * 0.021), 2, math.max(2, W - ICON_CELL_W))
local ICON_Y0 = clamp(math.floor(DESK_H * 0.033), 2, math.max(2, DESK_H - ICON_CELL_H))
local ICON_COL_GAP = math.floor(W * 0.146)
local ICON_ROW_GAP = math.floor(DESK_H * 0.238)

local function iconX(col)
  return clamp(ICON_X0 + col * ICON_COL_GAP, 2, math.max(2, W - ICON_CELL_W))
end

local function iconY(row)
  return clamp(ICON_Y0 + row * ICON_ROW_GAP, 2, math.max(2, DESK_H - ICON_CELL_H))
end

DESKTOP_ICONS = {
  { id = "myradio",  label = "My Radio", x = iconX(0), y = iconY(0), action = function() openMyRadio("/") end },
  { id = "tools",    label = "Scripts",  x = iconX(0), y = iconY(1), action = function() openToolsRunner() end },
  { id = "calendar", label = "Calendar", x = iconX(0), y = iconY(2), action = function() openCalendarApp() end },
  { id = "doom",     label = "Doom",     x = iconX(0), y = iconY(3), action = function() openDoomApp() end },
  { id = "doom3d",   label = "Doom3D",   x = iconX(1), y = iconY(0), action = function() openDoom3DApp() end },
  -- appended last: config line 5 stores positions in this order
  { id = "notepad",  label = "Notepad",  x = iconX(2), y = iconY(0), action = function() openNotepad() end },
  { id = "sounds",   label = "M.Player", x = iconX(2), y = iconY(1), action = function() openSoundsApp() end },
  { id = "calc",     label = "Calc",     x = iconX(2), y = iconY(2), action = function() openCalcApp() end },
}

---------------------------------------------------------------------
-- DESKTOP FOLDERS
---------------------------------------------------------------------
local function sanitizeFolderName(s)
  -- "@" is reserved for the "@"..folderName member-ref encoding
  s = string.gsub(tostring(s or ""), "[;|=@]", "")
  s = string.gsub(s, "^%s+", "")
  s = string.gsub(s, "%s+$", "")
  if #s > 16 then s = string.sub(s, 1, 16) end
  return s
end

local function uniqueFolderName(base, exclude)
  local taken = {}
  for _, f in ipairs(DESKTOP_FOLDERS) do
    if f ~= exclude then taken[string.lower(f.name)] = true end
  end
  if #base > 16 then base = string.sub(base, 1, 16) end
  if not taken[string.lower(base)] then return base end
  -- the suffix must fit inside the 16-char cap loadConfig enforces, or a
  -- restart truncates two distinct names to the same 16 chars and the
  -- folder:/folderdel: window ids collide
  local n = 2
  while true do
    local suffix = " (" .. n .. ")"
    local keep = math.min(#base, 16 - #suffix)
    if keep >= 1 then
      local cand = string.sub(base, 1, keep) .. suffix
      if not taken[string.lower(cand)] then return cand end
    end
    n = n + 1
  end
end

-- noFallback: return nil instead of the overlapping fallback coordinate
-- (callers that must not stack items on a full desktop pass true)
local function findFreeSlot(noFallback)
  local function occupied(x, y)
    for _, ic in ipairs(DESKTOP_ICONS) do
      if ic.onDesktop ~= false and math.abs(ic.x - x) < ICON_CELL_W and math.abs(ic.y - y) < ICON_CELL_H then
        return true
      end
    end
    for _, f in ipairs(DESKTOP_FOLDERS) do
      if math.abs(f.x - x) < ICON_CELL_W and math.abs(f.y - y) < ICON_CELL_H then
        return true
      end
    end
    return false
  end
  local maxCol = math.floor((W - ICON_X0 - ICON_CELL_W) / ICON_COL_GAP)
  local maxRow = math.floor((DESK_H - ICON_Y0 - ICON_CELL_H) / ICON_ROW_GAP)
  for c = 0, maxCol do
    for r = 0, maxRow do
      local x, y = iconX(c), iconY(r)
      if not occupied(x, y) then return x, y end
    end
  end
  if noFallback then return nil end
  local n = #DESKTOP_FOLDERS * 6
  return 2 + n % 40, 2 + n % 40
end

-- rename = existing folder to rename, nil = create a new one
-- parentFolder = create the new folder as a member of this folder instead of
-- on the desktop (long-press empty space inside a folder window)
openNewFolderDialog = function(rename, parentFolder)
  local w = math.min(math.floor(W * 0.66), W - 16)
  local h = math.min(math.floor(DESK_H * 0.9), DESK_H - 16)
  local initText = rename and rename.name or "Folder"
  local win = openWindow({
    id = rename and "renamefolder" or "newfolder",
    title = rename and "Rename Folder" or (parentFolder and "New Folder in " .. parentFolder.name or "New Folder"),
    w = w,
    h = h,
    x = math.floor((W - w) / 2),
    y = math.floor((DESK_H - h) / 2),
    -- mimics notepad keyboard state so NP.insert/NP.bspace work untouched;
    -- cur sits past the last char so typing appends
    state = { text = initText, cur = #initText + 1, caps = false, rects = { keys = {} } },
    draw = function(win, cx, cy, cw, ch)
      local st = win.state
      st.rects = { keys = {} }
      local fieldH = 24
      local labelW = textSize("Name", SMLSIZE) + 8
      local _, textH = textSize("Name", SMLSIZE)
      local ty = cy + 1 + math.floor((fieldH - textH) / 2)
      drawText(cx + 4, ty, "Name", C_BLACK, SMLSIZE)
      drawBevelBox(cx + 4 + labelW, cy + 1, cw - 8 - labelW, fieldH, false, C_WHITE)
      drawText(cx + 8 + labelW, ty, st.text .. "|", C_BLACK, SMLSIZE)
      local kbY = cy + 1 + fieldH + 8
      local specs = NP.specs(st, {
        { label = "OK", fn = function()
            local name = sanitizeFolderName(st.text)
            if name == "" then name = "Folder" end
            if rename then
              local oldName = rename.name
              rename.name = uniqueFolderName(name, rename)
              if oldName ~= rename.name then
                local oldRef = "@" .. oldName
                local newRef = "@" .. rename.name
                for _, fd in ipairs(DESKTOP_FOLDERS) do
                  for i, id in ipairs(fd.members or {}) do
                    if id == oldRef then fd.members[i] = newRef end
                  end
                end
              end
              for _, wr in ipairs(windows) do
                if wr.isFolder and wr.state and wr.state.folder == rename then wr.title = rename.name end
              end
            else
              name = uniqueFolderName(name)
              local fx, fy = findFreeSlot()
              local f = { name = name, x = fx, y = fy, members = {} }
              DESKTOP_FOLDERS[#DESKTOP_FOLDERS + 1] = f
              if parentFolder then
                parentFolder.members[#parentFolder.members + 1] = "@" .. name
              end
            end
            saveConfig()
            closeWindow(win)
          end },
        { label = "Cancel", fn = function() closeWindow(win) end },
      })
      NP.drawKeys(cx, kbY, cw, ch - (kbY - cy), st, specs)
    end,
    onTouch = function(win, event, tx, ty)
      if event ~= EVT_TOUCH_TAP then return end
      NP.tapKeys(win.state, tx, ty)
    end,
  })
  return win
end

local drawIconGraphic -- forward decl: openFolderWindow below draws member glyphs

local function memberById(id)
  for _, ic in ipairs(DESKTOP_ICONS) do
    if ic.id == id then return ic end
  end
  return nil
end

local function folderByName(name)
  for _, f in ipairs(DESKTOP_FOLDERS) do
    if f.name == name then return f end
  end
  return nil
end

-- a member id is an icon id, or "@"..folderName for a nested folder member
local function resolveMember(id)
  if string.sub(id, 1, 1) == "@" then
    return folderByName(string.sub(id, 2))
  end
  return memberById(id)
end

-- Desktop shortcut ("link") helpers, fields on the one `links` table:
-- make(), serialize(), restore()
local BUILTIN_ACTIONS = {
  notepad = function() openNotepad() end,
  calc = function() openCalcApp() end,
  sounds = function() openSoundsApp() end,
  calendar = function() openCalendarApp() end,
  myradio = function() openMyRadio("/") end,
  tools = function() openToolsRunner() end,
  doom = function() openDoomApp() end,
  doom3d = function() openDoom3DApp() end,
  keys = function() openKeysApp() end,
  led = function() launchFirstAvailable({ "/SCRIPTS/TOOLS/LED Helper.lua" }, "LED Helper.lua") end,
}

links.make = function(id, label, x, y, target)
  return {
    id = id, label = label, x = x, y = y,
    isLink = true, target = target, iconId = nil,
    action = function()
      local act = BUILTIN_ACTIONS[target]
      if act then act() else launchToolScript(target, label) end
    end,
  }
end

links.serialize = function()
  local list = {}
  for _, ic in ipairs(DESKTOP_ICONS or {}) do
    if ic.isLink and ic.target and not string.find(ic.target, "[;|=@\r\n]") then
      list[#list + 1] = ic.id .. "|" .. (ic.label or "") .. "|" .. ic.target .. "|" .. (ic.iconId or "")
    end
  end
  return table.concat(list, ";")
end

links.restore = function(line)
  if not line or line == "" then return end
  for entry in string.gmatch(line, "([^;]+)") do
    local id, label, target, iconId = string.match(entry, "^([%w_]+)|([^|]*)|([^|]*)|?(.*)$")
    if id and not memberById(id) and target ~= ""
       and (string.sub(target, 1, 1) == "/" or BUILTIN_ACTIONS[target])
       and not string.find(target, "[|=@%c]") then
      label = string.gsub(label or "", "[;|=@%c]", "")
      label = string.gsub(label, "^%s+", "")
      label = string.gsub(label, "%s+$", "")
      if #label > 20 then label = string.sub(label, 1, 20) end
      local lnk = links.make(id, label, 2, 2, target)
      if iconId and iconId ~= "" then lnk.iconId = iconId end
      -- placeholder position: the config line-5 loop overwrites it after restore
      DESKTOP_ICONS[#DESKTOP_ICONS + 1] = lnk
    end
  end
end

links.labelFor = function(name)
  local base = tostring(name or "")
  if string.lower(string.sub(base, -4)) == ".lua" then base = string.sub(base, 1, #base - 4) end
  base = string.gsub(base, "[;|=@%c]", "")
  base = string.gsub(base, "^%s+", "")
  base = string.gsub(base, "%s+$", "")
  base = string.gsub(base, "%s*>%s*$", "")
  if base == "" then base = "Shortcut" end
  if #base > 14 then base = string.sub(base, 1, 14) end
  local function taken(label)
    for _, ic in ipairs(DESKTOP_ICONS or {}) do
      if ic.isLink and ic.label == label then return true end
    end
    return false
  end
  if not taken(base) then return base end
  for n = 2, 99 do
    local cand = base .. " (" .. n .. ")"
    if #cand <= 20 and not taken(cand) then return cand end
  end
  return base .. " (99)"
end

links.create = function(item)
  local x, y = findFreeSlot(true)
  if not x then
    setStatus("Desktop full")
    return
  end
  local n = 1
  while memberById("link" .. n) do n = n + 1 end
  DESKTOP_ICONS[#DESKTOP_ICONS + 1] = links.make("link" .. n, links.labelFor(item.name), x, y, item.path)
  saveConfig()
  -- mirrors the serialize() guard: a target with cfg delimiters works in-session
  -- but is dropped on save, so say so at creation time instead of lying
  local savable = item.path and not string.find(item.path, "[;|=@\r\n]")
  setStatus(savable and "Link created" or "Link created (not saved)")
end

-- the folder that holds f as a member, or nil
local function parentFolderOf(f)
  local ref = "@" .. f.name
  for _, cand in ipairs(DESKTOP_FOLDERS) do
    for _, id in ipairs(cand.members or {}) do
      if id == ref then return cand end
    end
  end
  return nil
end

-- true if inner is nested inside outer at any depth (drop cycle guard)
local function folderIsInside(outer, inner)
  for _, id in ipairs(outer.members or {}) do
    if string.sub(id, 1, 1) == "@" then
      local f = folderByName(string.sub(id, 2))
      if f == inner then return true end
      if f and folderIsInside(f, inner) then return true end
    end
  end
  return false
end

local function slotOccupied(x, y, exclude)
  for _, ic in ipairs(DESKTOP_ICONS) do
    if ic ~= exclude and ic.onDesktop ~= false and math.abs(ic.x - x) < ICON_CELL_W and math.abs(ic.y - y) < ICON_CELL_H then
      return true
    end
  end
  for _, f in ipairs(DESKTOP_FOLDERS) do
    if f ~= exclude and math.abs(f.x - x) < ICON_CELL_W and math.abs(f.y - y) < ICON_CELL_H then
      return true
    end
  end
  return false
end

-- Recycle-bin operations, gathered in one table to stay under the 200-local
-- cap: find(), moveTo(), recover(), purge(), location()
recycleBin = {} -- populates the forward-declared local at line 2233
function recycleBin.find()
  for _, f in ipairs(DESKTOP_FOLDERS or {}) do
    if f.recycle then return f end
  end
  return nil
end
-- detach ref from every folder's members (stale "@"ref can never survive)
function recycleBin.detachFromAll(ref)
  for _, fd in ipairs(DESKTOP_FOLDERS or {}) do
    for i, id in ipairs(fd.members or {}) do
      if id == ref then table.remove(fd.members, i); break end
    end
  end
end
-- move an item (icon or folder) into the Recycle bin
function recycleBin.moveTo(item)
  local rec = recycleBin.find()
  if not rec then return false end
  local ref = item.id and item.id or ("@" .. item.name)
  -- an icon has no parentFolderOf (that is folder-only): find the folder
  -- whose members list it, if any
  local par
  if item.id then
    for _, fd in ipairs(DESKTOP_FOLDERS or {}) do
      for _, id in ipairs(fd.members or {}) do
        if id == item.id then par = fd; break end
      end
      if par then break end
    end
  else
    par = parentFolderOf(item)
  end
  if par then recycleBin.detachFromAll(ref) end
  if item.id then item.onDesktop = false end
  for _, id in ipairs(rec.members or {}) do
    if id == ref then return true end
  end
  rec.members[#rec.members + 1] = ref
  return true
end
-- put an item back on the desktop from the Recycle bin
function recycleBin.recover(item)
  local rec = recycleBin.find()
  if not rec then return false end
  local ref = item.id and item.id or ("@" .. item.name)
  for i, id in ipairs(rec.members or {}) do
    if id == ref then table.remove(rec.members, i); break end
  end
  if item.id then item.onDesktop = true end
  if slotOccupied(item.x, item.y, item) then item.x, item.y = findFreeSlot() end
  return true
end
-- permanently delete an item inside the Recycle bin.
function recycleBin.purge(item)
  local rec = recycleBin.find()
  if not rec then return false end
  local ref = item.id and item.id or ("@" .. item.name)
  for i, id in ipairs(rec.members or {}) do
    if id == ref then table.remove(rec.members, i); break end
  end
  if item.id then
    for i, ic in ipairs(DESKTOP_ICONS) do
      if ic == item then table.remove(DESKTOP_ICONS, i); break end
    end
    -- persist built-in deletions so they survive restart
    if not item.isLink then
      local found = false
      for _, did in ipairs(deletedBuiltinIds) do
        if did == item.id then found = true; break end
      end
      if not found then
        deletedBuiltinIds[#deletedBuiltinIds + 1] = item.id
      end
    end
  end
  if not item.id then
    for i, fd in ipairs(DESKTOP_FOLDERS or {}) do
      if fd == item then table.remove(DESKTOP_FOLDERS, i); break end
    end
  end
  return true
end
-- where an item lives: "desktop", "folder" (member of some folder), or
-- "recycle" (inside the Recycle bin). Drives the long-press menu contents.
function recycleBin.location(item)
  local rec = recycleBin.find()
  if rec then
    local ref = item.id and item.id or ("@" .. item.name)
    for _, id in ipairs(rec.members or {}) do
      if id == ref then return "recycle" end
    end
  end
  -- an icon lives in a folder only if some folder lists it; a folder only
  -- if some folder lists "@"..its name
  if item.id then
    for _, fd in ipairs(DESKTOP_FOLDERS or {}) do
      for _, id in ipairs(fd.members or {}) do
        if id == item.id then return "folder" end
      end
    end
  elseif parentFolderOf(item) then
    return "folder"
  end
  return "desktop"
end

local function openFolderWindow(folder)
  local w = math.min(W - 8, 4 * ICON_CELL_W + 24)
  local rows = math.max(2, math.ceil(#(folder.members or {}) / 4))
  local h = math.min(DESK_H - 8, TITLE_H + 7 + rows * ICON_CELL_H + 8)
  local win = openWindow({
    id = "folder:" .. folder.name,
    title = folder.name,
    w = w,
    h = h,
    state = { folder = folder, selected = nil, rects = {} },
    draw = function(win, cx, cy, cw, ch)
      local st = win.state
      st.rects = {}
      for i, id in ipairs(st.folder.members or {}) do
        local m = resolveMember(id)
        if m then
          local isFld = string.sub(id, 1, 1) == "@"
          local col = (i - 1) % 4
          local row = math.floor((i - 1) / 4)
          local ix = cx + 4 + col * ICON_CELL_W
          local iy = cy + 4 + row * ICON_CELL_H
          if not (iconDrag and (iconDrag.icon == m or iconDrag.folder == m)) then
            if st.selected == id then
              drawRectFill(ix, iy, ICON_CELL_W - 2, ICON_CELL_H - 2, C_NAVY)
            end
            drawIconGraphic(isFld and "folder" or (m.iconId or m.id), ix, iy)
            local lbl = fitText(isFld and m.name or m.label, ICON_CELL_W)
            drawText(ix + 29, iy + 35, lbl, C_BLACK, SMLSIZE + CENTER)
            drawText(ix + 28, iy + 34, lbl, st.selected == id and C_WHITE or C_BLACK, SMLSIZE + CENTER)
            st.rects[#st.rects + 1] = { id = id, x = ix, y = iy, w = ICON_CELL_W - 2, h = ICON_CELL_H - 2 }
          end
        end
      end
    end,
    onTouch = function(win, event, tx, ty)
      if event ~= EVT_TOUCH_TAP then return end
      local st = win.state
      for i = 1, #st.rects do
        local rr = st.rects[i]
        if hitRect(tx, ty, rr.x, rr.y, rr.w, rr.h) then
          if st.selected == rr.id then
            -- inside the Recycle bin items are inert: no launch, no open
            if not st.folder.recycle then
              local m = resolveMember(rr.id)
              if string.sub(rr.id, 1, 1) == "@" then
                if m then openFolderWindow(m) end
              elseif m and m.action then
                m.action()
              end
            end
          else
            st.selected = rr.id
          end
          return
        end
      end
    end,
  })
  win.isFolder = true
  return win
end

-- Rename a link (shortcut) label via touch keyboard dialog
openRenameLinkDialog = function(link)
  local w = math.min(math.floor(W * 0.66), W - 16)
  local h = math.min(math.floor(DESK_H * 0.9), DESK_H - 16)
  local initText = link.label or ""
  local win = openWindow({
    id = "relinkname",
    title = "Rename Shortcut",
    w = w, h = h,
    x = math.floor((W - w) / 2),
    y = math.floor((DESK_H - h) / 2),
    state = { text = initText, cur = #initText + 1, caps = false, rects = { keys = {} } },
    draw = function(win, cx, cy, cw, ch)
      local st = win.state
      st.rects = { keys = {} }
      local fieldH = 24
      local labelW = textSize("Name", SMLSIZE) + 8
      local _, textH = textSize("Name", SMLSIZE)
      local ty = cy + 1 + math.floor((fieldH - textH) / 2)
      drawText(cx + 4, ty, "Name", C_BLACK, SMLSIZE)
      drawBevelBox(cx + 4 + labelW, cy + 1, cw - 8 - labelW, fieldH, false, C_WHITE)
      drawText(cx + 8 + labelW, ty, st.text .. "|", C_BLACK, SMLSIZE)
      local kbY = cy + 1 + fieldH + 8
      local specs = NP.specs(st, {
        { label = "OK", fn = function()
            local name = string.gsub(st.text, "[;|=@%c]", "")
            name = string.gsub(name, "^%s+", "")
            name = string.gsub(name, "%s+$", "")
            if #name > 20 then name = string.sub(name, 1, 20) end
            if name ~= "" then
              link.label = name
              saveConfig()
            end
            closeWindow(win)
          end },
        { label = "Cancel", fn = function() closeWindow(win) end },
      })
      NP.drawKeys(cx, kbY, cw, ch - (kbY - cy), st, specs)
    end,
    onTouch = function(win, event, tx, ty)
      if event ~= EVT_TOUCH_TAP then return end
      NP.tapKeys(win.state, tx, ty)
    end,
  })
end

-- Icon picker: 4x4 grid container (folder-style), side scroll, roller-click accepts
openIconPickerDialog = function(link)
  local ICON_CHOICES = { "link", "notepad", "calc", "sounds", "calendar", "tools", "myradio", "doom", "doom3d", "folder", "star", "warning", "info", "clock", "disk", "music", "gamepad", "globe", "wrench", "heart", "carred", "cargreen", "airplane", "radiotower" }
  local scrollW = 18
  local cols = 4
  local visRows = 4
  local perPage = cols * visRows
  local w = math.min(W - 8, cols * ICON_CELL_W + scrollW + 24)
  local h = math.min(DESK_H - 8, TITLE_H + 7 + visRows * ICON_CELL_H + 8)
  local win = openWindow({
    id = "pickicon",
    title = "Pick Icon",
    w = w, h = h,
    x = math.floor((W - w) / 2),
    y = math.floor((DESK_H - h) / 2),
    state = { scroll = 0, selected = nil, rects = {} },
    draw = function(win, cx, cy, cw, ch)
      local st = win.state
      st.rects = {}
      local maxScroll = math.max(0, #ICON_CHOICES - perPage)
      st.scroll = clamp(st.scroll, 0, maxScroll)
      for i = st.scroll + 1, math.min(#ICON_CHOICES, st.scroll + perPage) do
        local vi = i - st.scroll
        local col = (vi - 1) % cols
        local row = math.floor((vi - 1) / cols)
        local ix = cx + 4 + col * ICON_CELL_W
        local iy = cy + 4 + row * ICON_CELL_H
        if st.selected == i then
          drawRectFill(ix, iy, ICON_CELL_W - 2, ICON_CELL_H - 2, C_NAVY)
        end
        drawIconGraphic(ICON_CHOICES[i], ix, iy)
        local lbl = fitText(ICON_CHOICES[i], ICON_CELL_W)
        drawText(ix + 29, iy + 35, lbl, C_BLACK, SMLSIZE + CENTER)
        drawText(ix + 28, iy + 34, lbl, st.selected == i and C_WHITE or C_BLACK, SMLSIZE + CENTER)
        st.rects[#st.rects + 1] = { x = ix, y = iy, w = ICON_CELL_W - 2, h = ICON_CELL_H - 2, icon = ICON_CHOICES[i], idx = i }
      end
      -- side scroll bar with thumb
      local sx = cx + cw - scrollW - 2
      local sy = cy + 4
      local sh = ch - 8
      drawBevelBox(sx, sy, scrollW, sh, false, C_SHADOW)
      local btnH = 16
      drawButton(sx, sy, scrollW, btnH, "^", false, C_BLACK)
      drawButton(sx, sy + sh - btnH, scrollW, btnH, "v", false, C_BLACK)
      -- thumb reflects position in list
      local trackY = sy + btnH + 2
      local trackH = sh - btnH * 2 - 4
      local totalPages = math.max(1, math.ceil(#ICON_CHOICES / perPage))
      local thumbH = math.max(8, math.floor(trackH / totalPages))
      local thumbY = trackY + math.floor((trackH - thumbH) * st.scroll / math.max(1, #ICON_CHOICES - perPage))
      drawRectFill(sx + 4, thumbY, scrollW - 8, thumbH, C_LIGHT)
      drawRectOutline(sx + 4, thumbY, scrollW - 8, thumbH, C_DARK)
      st.rects[#st.rects + 1] = { scrollUp = true, x = sx, y = sy, w = scrollW, h = btnH }
      st.rects[#st.rects + 1] = { scrollDn = true, x = sx, y = sy + sh - btnH, w = scrollW, h = btnH }
    end,
    onTouch = function(win, event, tx, ty)
      if event ~= EVT_TOUCH_TAP then return end
      local st = win.state
      for _, rr in ipairs(st.rects) do
        if hitRect(tx, ty, rr.x, rr.y, rr.w, rr.h) then
          if rr.scrollUp then
            st.scroll = math.max(0, st.scroll - perPage)
          elseif rr.scrollDn then
            st.scroll = st.scroll + perPage
          elseif rr.icon then
            st.selected = rr.idx
          end
          return
        end
      end
    end,
    onEvent = function(win, event)
      local st = win.state
      if EVT_VIRTUAL_NEXT and event == EVT_VIRTUAL_NEXT then
        st.selected = st.selected and math.min(#ICON_CHOICES, st.selected + 1) or 1
        if st.selected > st.scroll + perPage then st.scroll = st.selected - perPage end
      elseif EVT_VIRTUAL_PREV and event == EVT_VIRTUAL_PREV then
        st.selected = st.selected and math.max(1, st.selected - 1) or 1
        if st.selected - 1 < st.scroll then st.scroll = math.max(0, st.selected - 1) end
      elseif EVT_VIRTUAL_ENTER and event == EVT_VIRTUAL_ENTER and st.selected then
        link.iconId = ICON_CHOICES[st.selected]
        saveConfig()
        closeWindow(win)
      end
    end,
  })
  win.isFolder = true
end

-- item = DESKTOP_ICONS entry or DESKTOP_FOLDERS entry; loc = "desktop",
-- "folder" (a member of some folder), or "recycle" (inside the Recycle bin).
-- Build and show the long-press menu for one item.
local function openItemContextMenu(item, loc, px, py)
  startOpen = false
  gamesOpen = false
  systemOpen = false
  local items
  if loc == "recycle" then
    items = {
      { label = "Recover", action = function()
          recycleBin.recover(item)
          saveConfig()
          setStatus("Recovered " .. (item.label or item.name))
        end },
      { label = "Delete", action = function()
          recycleBin.purge(item)
          saveConfig()
          setStatus("Deleted " .. (item.label or item.name))
        end },
    }
  else
    items = {}
    if item.isLink then
      items[#items + 1] = { label = "Pick icon", action = function()
          openIconPickerDialog(item)
        end }
      items[#items + 1] = { label = "Rename", action = function()
          openRenameLinkDialog(item)
        end }
    end
    if item.id == "myradio" then
      -- My Radio is the "This PC" entry: Properties only, never Delete
      items[#items + 1] = { label = "Properties", action = function() SYS.open() end }
    else
      items[#items + 1] = { label = "Delete", action = function()
          recycleBin.moveTo(item)
          saveConfig()
          setStatus("Moved to Recycle")
        end }
    end
  end
  local mw = 132
  local itemH = 22
  local mh = #items * itemH + 6
  local mx = clamp(px, 2, W - mw - 2)
  local my = clamp(py, 2, DESK_H - mh - 2)
  contextMenu = { x = mx, y = my, w = mw, h = mh, itemH = itemH, items = items }
end

-- long-press menu for empty space inside a folder window
local function openFolderSpaceContextMenu(folder, px, py)
  startOpen = false
  gamesOpen = false
  systemOpen = false
  local items = {
    { label = "New Folder", action = function() openNewFolderDialog(nil, folder) end },
  }
  local mw = 132
  local itemH = 22
  local mh = #items * itemH + 6
  local mx = clamp(px, 2, W - mw - 2)
  local my = clamp(py, 2, DESK_H - mh - 2)
  contextMenu = { x = mx, y = my, w = mw, h = mh, itemH = itemH, items = items }
end

-- long-press menu for a start menu item: "Create shortcut"
local function openStartItemContextMenu(startItem, px, py)
  startOpen = false
  gamesOpen = false
  systemOpen = false
  local items = {
    { label = "Create shortcut", action = function()
        links.create({ name = startItem.label, path = startItem.icon })
      end },
  }
  local mw = 148
  local itemH = 22
  local mh = #items * itemH + 6
  local mx = clamp(px, 2, W - mw - 2)
  local my = clamp(py, 2, DESK_H - mh - 2)
  contextMenu = { x = mx, y = my, w = mw, h = mh, itemH = itemH, items = items }
end

-- one formatter so the rows and the GC toast agree
SYS.kb = function(v) return string.format("%.1f KB", v) end

-- nil-safe numeric probe: a missing API or a non-number both read as nil
SYS.num = function(fn, a)
  if type(fn) ~= "function" then return nil end
  local ok, v = pcall(fn, a)
  if ok and type(v) == "number" then return v end
  return nil
end

-- System Properties: the runtime view behind My Radio's long-press menu.
-- Every probe is pcall-guarded and a missing API reads "n/a", so the window
-- still opens on a firmware that lacks one of them.
SYS.open = function()
  local sw = math.min(math.floor(W * 0.80), W - 16)
  local sh = math.min(math.floor(DESK_H * 0.90), DESK_H - 16)
  openWindow({
    id = "sysprops",
    title = "System Properties",
    w = sw,
    h = sh,
    x = math.floor((W - sw) / 2),
    y = math.floor((DESK_H - sh) / 2),
    state = {},
    draw = function(w, cx, cy, cw, ch)
      drawRectFill(cx + 2, cy + 2, cw - 4, ch - 4, C_FACE)

      local rows = {}
      local function add(label, value) rows[#rows + 1] = { label, value } end
      local num = SYS.num

      local ver = "n/a"
      if getVersion then
        local ok, v, rad = pcall(getVersion)
        if ok and v then ver = tostring(v) .. (rad and (" / " .. tostring(rad)) or "") end
      end
      add("Firmware", ver)
      add("Lua", (_VERSION and tostring(_VERSION)) or "n/a")

      -- collectgarbage("count") is cheap enough to re-read every frame
      local used = num(collectgarbage, "count")
      if used and (not SYS.peak or used > SYS.peak) then SYS.peak = used end
      add("Heap used", used and SYS.kb(used) or "n/a")

      -- getAvailableMemory() answers in bytes, not KB, and is the figure the
      -- "the heap keeps growing" worry actually needs
      local freeB = num(getAvailableMemory)
      local freeKb = freeB and freeB / 1024
      add("Heap free", freeKb and SYS.kb(freeKb) or "n/a")
      -- used and free come from different counters, so the sum is a bound
      add("Heap total", (used and freeKb) and ("~" .. SYS.kb(used + freeKb)) or "n/a")
      add("Peak used", SYS.peak and SYS.kb(SYS.peak) or "n/a")
      add("Last GC", w.state.freed and (SYS.kb(w.state.freed) .. " freed") or "not run")

      add("Windows", #windows .. " open")

      local function plural(n, word)
        return n .. " " .. word .. (n == 1 and "" or "s")
      end

      local onDesk, deskFld = 0, 0
      for _, ic in ipairs(DESKTOP_ICONS or {}) do
        if ic.onDesktop ~= false then onDesk = onDesk + 1 end
      end
      for _, f in ipairs(DESKTOP_FOLDERS or {}) do
        if not parentFolderOf(f) then deskFld = deskFld + 1 end
      end
      add("Desktop", plural(onDesk, "icon") .. ", " .. plural(deskFld, "folder"))

      local rec = recycleBin.find()
      add("Recycle", plural(rec and #(rec.members or {}) or 0, "item"))

      if SYS.bootTick then
        local s = math.floor((getTime() - SYS.bootTick) / 1000)
        add("Session", string.format("%02d:%02d:%02d", math.floor(s / 3600), math.floor(s / 60) % 60, s % 60))
      else
        add("Session", "n/a")
      end

      local bat = "n/a"
      if getValue then
        local ok, bv = pcall(getValue, "tx-voltage")
        if ok and type(bv) == "number" and bv > 0 then bat = string.format("%.2f V", bv) end
      end
      add("Battery", bat)

      local listH = ch - BTN_H - 8
      local pitch = math.max(11, math.min(18, math.floor((listH - 4) / math.max(1, #rows))))
      local ty = cy + 4
      for i, r in ipairs(rows) do
        local yy = ty + (i - 1) * pitch
        drawText(cx + 8, yy, r[1], C_DARK, SMLSIZE)
        drawText(cx + 96, yy, fitText(r[2], cw - 104, SMLSIZE), C_BLACK, SMLSIZE)
      end

      -- a full GC is far too slow to run per frame, so it is a button, not a row
      local bw = okBtnW(cw)
      local bx = cx + math.floor((cw - bw) / 2)
      local by = cy + ch - BTN_H - 4
      drawButton(bx, by, bw, BTN_H, "Collect GC", false, C_BLACK)
      w.state.gcRect = { x = bx, y = by, w = bw, h = BTN_H }
    end,
    onTouch = function(w, event, tx, ty)
      if event ~= EVT_TOUCH_TAP then return end
      local num = SYS.num
      local r = w.state.gcRect
      if not (r and hitRect(tx, ty, r.x, r.y, r.w, r.h)) then return end
      local before = num(collectgarbage, "count")
      if not before then
        setStatus("collectgarbage unavailable", 150)
        return
      end
      pcall(collectgarbage, "collect")
      local after = num(collectgarbage, "count")
      if after then
        w.state.freed = math.max(0, before - after)
        setStatus("Heap " .. SYS.kb(after) .. " (" .. SYS.kb(w.state.freed) .. " freed)", 250)
      else
        setStatus("Garbage collected", 150)
      end
    end,
  })
end

drawIconGraphic = function(id, x, y)
  local ix = x + 14
  local iy = y + 2
  if id == "myradio" then
    -- Radio / Computer monitor + antenna
    drawRectFill(ix + 20, iy, 2, 7, C_LIGHT)
    drawBevelBox(ix, iy + 6, 28, 20, true, C_FACE)
    drawRectFill(ix + 4, iy + 9, 20, 12, C_BLUE)
    drawRectFill(ix + 7, iy + 26, 14, 4, C_SHADOW)
  elseif id == "tools" then
    -- Scripts: a code sheet with a run triangle (the Tools Runner launches scripts)
    drawRectFill(ix + 3, iy + 2, 20, 26, C_WHITE)
    drawRectOutline(ix + 3, iy + 2, 20, 26, C_BLACK)
    drawHLine(ix + 6, iy + 7, 14, C_DARK)
    drawHLine(ix + 6, iy + 11, 10, C_DARK)
    GLYPH.tri(ix + 6, iy + 16, 10, 8, C_GREEN, 1)
  elseif id == "calendar" then
    drawRectFill(ix + 3, iy + 3, 22, 24, C_WHITE)
    drawRectOutline(ix + 3, iy + 3, 22, 24, C_BLACK)
    drawRectFill(ix + 3, iy + 3, 22, 6, C_RED)
    drawHLine(ix + 6, iy + 13, 16, C_SHADOW)
    drawHLine(ix + 6, iy + 18, 16, C_SHADOW)
    drawHLine(ix + 6, iy + 23, 10, C_SHADOW)
  elseif id == "notepad" then
    drawRectFill(ix + 4, iy + 2, 20, 26, C_WHITE)
    drawRectOutline(ix + 4, iy + 2, 20, 26, C_BLACK)
    drawHLine(ix + 7, iy + 8, 14, C_BLUE)
    drawHLine(ix + 7, iy + 13, 14, C_BLUE)
    drawHLine(ix + 7, iy + 18, 10, C_BLUE)
    drawRectFill(ix + 21, iy + 18, 4, 10, C_YELLOW)
  elseif id == "doom" or id == "doom3d" then
    local bg = (id == "doom3d") and C_RED or C_DARK
    drawBevelBox(ix + 2, iy + 3, 24, 24, true, bg)
    drawRectFill(ix + 7, iy + 9, 5, 4, C_YELLOW)
    drawRectFill(ix + 16, iy + 9, 5, 4, C_YELLOW)
    drawRectFill(ix + 8, iy + 18, 12, 3, C_WHITE)
  elseif id == "sounds" then
    -- Speaker: stacked blocks forming a cone + sound waves
    drawRectFill(ix + 4, iy + 10, 5, 8, C_DARK)
    drawRectFill(ix + 9, iy + 6, 4, 16, C_DARK)
    drawRectFill(ix + 13, iy + 2, 4, 24, C_DARK)
    drawHLine(ix + 20, iy + 7, 5, C_SHADOW)
    drawHLine(ix + 22, iy + 12, 5, C_SHADOW)
    drawHLine(ix + 20, iy + 17, 5, C_SHADOW)
  elseif id == "calc" then
    -- Calculator: body, screen, key pad
    drawRectFill(ix + 3, iy + 2, 22, 26, C_FACE)
    drawRectOutline(ix + 3, iy + 2, 22, 26, C_BLACK)
    drawRectFill(ix + 6, iy + 5, 16, 6, C_GREEN)
    for kr = 0, 2 do
      for kc = 0, 2 do
        drawRectFill(ix + 6 + kc * 6, iy + 14 + kr * 4, 4, 3, C_DARK)
      end
    end
  elseif id == "folder" then
    -- Classic Win95 folder: back tab over body
    drawRectFill(ix + 2, iy + 4, 12, 6, C_YELLOW)
    drawRectOutline(ix + 2, iy + 4, 12, 6, C_BLACK)
    drawRectFill(ix + 2, iy + 9, 24, 15, C_YELLOW)
    drawRectOutline(ix + 2, iy + 9, 24, 15, C_BLACK)
  elseif id == "recycle" then
    -- Recycle bin: handle, lid over a slatted body
    drawRectFill(ix + 12, iy, 4, 2, C_SHADOW)
    drawRectOutline(ix + 12, iy, 4, 2, C_BLACK)
    drawRectFill(ix + 5, iy + 2, 18, 3, C_LIGHT)
    drawRectOutline(ix + 5, iy + 2, 18, 3, C_BLACK)
    drawRectFill(ix + 7, iy + 5, 14, 17, C_FACE)
    drawRectOutline(ix + 7, iy + 5, 14, 17, C_BLACK)
    drawRectFill(ix + 9, iy + 8, 2, 11, C_DARK)
    drawRectFill(ix + 13, iy + 8, 2, 11, C_DARK)
    drawRectFill(ix + 17, iy + 8, 2, 11, C_DARK)
  elseif string.sub(id, 1, 4) == "link" then
    -- Win-style shortcut: sheet + text lines + corner arrow badge
    drawRectFill(ix + 2, iy + 1, 18, 24, C_WHITE)
    drawRectOutline(ix + 2, iy + 1, 18, 24, C_BLACK)
    drawHLine(ix + 5, iy + 6, 12, C_SHADOW)
    drawHLine(ix + 5, iy + 10, 12, C_SHADOW)
    drawHLine(ix + 5, iy + 14, 8, C_SHADOW)
    drawRectFill(ix, iy + 17, 11, 11, C_BLUE)
    drawRectOutline(ix, iy + 17, 11, 11, C_BLACK)
    drawRectFill(ix + 3, iy + 24, 2, 2, C_WHITE)
    drawRectFill(ix + 5, iy + 22, 2, 2, C_WHITE)
    drawRectFill(ix + 7, iy + 20, 2, 2, C_WHITE)
    drawRectFill(ix + 6, iy + 18, 5, 2, C_WHITE)
    drawRectFill(ix + 9, iy + 18, 2, 5, C_WHITE)
  elseif id == "star" then
    -- five-point star
    drawRectFill(ix + 11, iy + 2, 6, 6, C_YELLOW)
    drawRectFill(ix + 7, iy + 8, 14, 6, C_YELLOW)
    drawRectFill(ix + 9, iy + 14, 4, 8, C_YELLOW)
    drawRectFill(ix + 15, iy + 14, 4, 8, C_YELLOW)
  elseif id == "warning" then
    -- triangle with exclamation
    drawRectFill(ix + 10, iy + 2, 8, 6, C_YELLOW)
    drawRectFill(ix + 6, iy + 8, 16, 6, C_YELLOW)
    drawRectFill(ix + 2, iy + 14, 24, 10, C_YELLOW)
    drawRectFill(ix + 12, iy + 6, 4, 10, C_BLACK)
    drawRectFill(ix + 12, iy + 18, 4, 4, C_BLACK)
  elseif id == "info" then
    -- circle with i
    drawRectFill(ix + 6, iy + 2, 16, 24, C_BLUE)
    drawRectFill(ix + 13, iy + 6, 4, 4, C_WHITE)
    drawRectFill(ix + 13, iy + 12, 4, 10, C_WHITE)
  elseif id == "clock" then
    -- clock face with hands
    drawRectFill(ix + 4, iy + 2, 20, 24, C_FACE)
    drawRectOutline(ix + 4, iy + 2, 20, 24, C_BLACK)
    drawRectFill(ix + 13, iy + 6, 2, 10, C_BLACK)
    drawRectFill(ix + 13, iy + 14, 6, 2, C_BLACK)
  elseif id == "disk" then
    -- floppy disk
    drawRectFill(ix + 3, iy + 2, 22, 24, C_DARK)
    drawRectOutline(ix + 3, iy + 2, 22, 24, C_BLACK)
    drawRectFill(ix + 8, iy + 2, 12, 8, C_LIGHT)
    drawRectFill(ix + 16, iy + 3, 3, 6, C_SHADOW)
    drawRectFill(ix + 7, iy + 14, 14, 10, C_FACE)
  elseif id == "music" then
    -- music note
    drawRectFill(ix + 14, iy + 2, 3, 18, C_BLACK)
    drawRectFill(ix + 17, iy + 2, 6, 3, C_BLACK)
    drawRectFill(ix + 8, iy + 16, 8, 8, C_BLACK)
  elseif id == "gamepad" then
    -- game controller
    drawRectFill(ix + 4, iy + 8, 20, 12, C_FACE)
    drawRectOutline(ix + 4, iy + 8, 20, 12, C_BLACK)
    drawRectFill(ix + 7, iy + 11, 6, 6, C_DARK)
    drawRectFill(ix + 16, iy + 11, 4, 3, C_GREEN)
    drawRectFill(ix + 16, iy + 15, 4, 3, C_RED)
  elseif id == "globe" then
    -- globe / internet
    drawRectFill(ix + 4, iy + 2, 20, 24, C_BLUE)
    drawRectOutline(ix + 4, iy + 2, 20, 24, C_BLACK)
    drawHLine(ix + 6, iy + 10, 16, C_LIGHT)
    drawHLine(ix + 6, iy + 18, 16, C_LIGHT)
    drawRectFill(ix + 13, iy + 2, 2, 24, C_LIGHT)
  elseif id == "wrench" then
    -- wrench / settings
    drawRectFill(ix + 6, iy + 4, 4, 18, C_DARK)
    drawRectFill(ix + 4, iy + 2, 8, 6, C_DARK)
    drawRectFill(ix + 14, iy + 16, 4, 8, C_DARK)
    drawRectFill(ix + 12, iy + 20, 8, 6, C_DARK)
  elseif id == "heart" then
    -- heart
    drawRectFill(ix + 5, iy + 4, 8, 8, C_RED)
    drawRectFill(ix + 15, iy + 4, 8, 8, C_RED)
    drawRectFill(ix + 5, iy + 10, 18, 6, C_RED)
    drawRectFill(ix + 7, iy + 14, 14, 6, C_RED)
    drawRectFill(ix + 9, iy + 18, 10, 4, C_RED)
    drawRectFill(ix + 11, iy + 20, 6, 4, C_RED)
  elseif id == "carred" then
    -- red car: body + wheels
    drawRectFill(ix + 3, iy + 10, 22, 8, C_RED)
    drawRectOutline(ix + 3, iy + 10, 22, 8, C_BLACK)
    drawRectFill(ix + 7, iy + 6, 14, 6, C_RED)
    drawRectOutline(ix + 7, iy + 6, 14, 6, C_BLACK)
    drawRectFill(ix + 5, iy + 18, 5, 4, C_DARK)
    drawRectFill(ix + 18, iy + 18, 5, 4, C_DARK)
  elseif id == "cargreen" then
    -- green car: body + wheels
    drawRectFill(ix + 3, iy + 10, 22, 8, C_GREEN)
    drawRectOutline(ix + 3, iy + 10, 22, 8, C_BLACK)
    drawRectFill(ix + 7, iy + 6, 14, 6, C_GREEN)
    drawRectOutline(ix + 7, iy + 6, 14, 6, C_BLACK)
    drawRectFill(ix + 5, iy + 18, 5, 4, C_DARK)
    drawRectFill(ix + 18, iy + 18, 5, 4, C_DARK)
  elseif id == "airplane" then
    -- airplane: fuselage + wings + tail
    drawRectFill(ix + 12, iy + 2, 4, 22, C_FACE)
    drawRectOutline(ix + 12, iy + 2, 4, 22, C_BLACK)
    drawRectFill(ix + 4, iy + 10, 20, 4, C_FACE)
    drawRectOutline(ix + 4, iy + 10, 20, 4, C_BLACK)
    drawRectFill(ix + 9, iy + 20, 10, 4, C_FACE)
    drawRectOutline(ix + 9, iy + 20, 10, 4, C_BLACK)
    drawRectFill(ix + 13, iy, 2, 4, C_RED)
  elseif id == "radiotower" then
    -- radio tower: mast + waves
    drawRectFill(ix + 13, iy + 2, 2, 22, C_DARK)
    drawRectFill(ix + 10, iy + 22, 8, 4, C_DARK)
    drawHLine(ix + 6, iy + 6, 4, C_SHADOW)
    drawHLine(ix + 18, iy + 6, 4, C_SHADOW)
    drawHLine(ix + 4, iy + 12, 6, C_SHADOW)
    drawHLine(ix + 18, iy + 12, 6, C_SHADOW)
  end
end

-- 14x14 icons for menus
local function drawMenuIcon(id, x, y)
  if id == "myradio" then
    drawRectFill(x + 1, y + 2, 12, 9, C_FACE)
    drawRectOutline(x + 1, y + 2, 12, 9, C_BLACK)
    drawRectFill(x + 3, y + 4, 8, 5, C_BLUE)
    drawRectFill(x + 5, y + 11, 4, 2, C_SHADOW)
  elseif id == "tools" then
    drawRectFill(x + 1, y + 3, 12, 9, C_YELLOW)
    drawRectOutline(x + 1, y + 3, 12, 9, C_BLACK)
    drawRectFill(x + 1, y + 1, 5, 3, C_YELLOW)
    drawRectOutline(x + 1, y + 1, 5, 3, C_BLACK)
  elseif id == "calendar" then
    drawRectFill(x + 1, y + 1, 12, 12, C_WHITE)
    drawRectOutline(x + 1, y + 1, 12, 12, C_BLACK)
    drawRectFill(x + 1, y + 1, 12, 4, C_RED)
  elseif id == "notepad" then
    drawRectFill(x + 2, y + 1, 10, 12, C_WHITE)
    drawRectOutline(x + 2, y + 1, 10, 12, C_BLACK)
    drawHLine(x + 4, y + 5, 6, C_BLUE)
    drawHLine(x + 4, y + 8, 6, C_BLUE)
  elseif id == "games" then
    drawRectFill(x + 1, y + 3, 12, 8, C_DARK)
    drawRectOutline(x + 1, y + 3, 12, 8, C_BLACK)
    drawRectFill(x + 3, y + 6, 2, 2, C_YELLOW)
    drawRectFill(x + 9, y + 6, 2, 2, C_YELLOW)
  elseif id == "wallpaper" then
    drawRectFill(x + 1, y + 1, 12, 12, C_SKY)
    drawRectOutline(x + 1, y + 1, 12, 12, C_BLACK)
    drawRectFill(x + 1, y + 8, 12, 5, C_GREEN)
  elseif id == "about" then
    drawRectFill(x + 2, y + 1, 10, 12, C_BLUE)
    drawText(x + 7, y + 3, "i", C_WHITE, SMLSIZE + CENTER)
  elseif id == "shutdown" then
    drawRectFill(x + 2, y + 2, 10, 10, C_RED)
    drawVLine(x + 7, y + 4, 4, C_WHITE)
  elseif id == "system" then
    drawRectFill(x + 6, y + 1, 2, 12, C_SHADOW)
    drawRectFill(x + 1, y + 6, 12, 2, C_SHADOW)
    drawRectFill(x + 4, y + 4, 6, 6, C_SHADOW)
    drawRectFill(x + 6, y + 6, 2, 2, C_FACE)
  elseif id == "keys" then
    drawRectFill(x + 0, y + 3, 14, 8, C_FACE)
    drawRectOutline(x + 0, y + 3, 14, 8, C_BLACK)
    drawRectFill(x + 2, y + 5, 2, 2, C_BLACK)
    drawRectFill(x + 6, y + 5, 2, 2, C_BLACK)
    drawRectFill(x + 10, y + 5, 2, 2, C_BLACK)
    drawRectFill(x + 4, y + 8, 6, 2, C_BLACK)
  elseif id == "led" then
    drawRectFill(x + 4, y + 2, 6, 6, C_YELLOW)
    drawRectOutline(x + 4, y + 2, 6, 6, C_BLACK)
    drawRectFill(x + 5, y + 8, 4, 3, C_SHADOW)
    drawRectFill(x + 1, y + 4, 2, 2, C_YELLOW)
    drawRectFill(x + 11, y + 4, 2, 2, C_YELLOW)
  elseif id == "doom" or id == "doom3d" then
    local bg = (id == "doom3d") and C_RED or C_DARK
    drawRectFill(x + 1, y + 2, 12, 10, bg)
    drawRectOutline(x + 1, y + 2, 12, 10, C_BLACK)
    drawRectFill(x + 3, y + 5, 2, 2, C_YELLOW)
    drawRectFill(x + 9, y + 5, 2, 2, C_YELLOW)
  elseif id == "sounds" then
    drawRectFill(x + 1, y + 5, 3, 5, C_DARK)
    drawRectFill(x + 4, y + 3, 3, 9, C_DARK)
    drawRectFill(x + 7, y + 1, 3, 13, C_DARK)
    drawHLine(x + 11, y + 4, 3, C_SHADOW)
    drawHLine(x + 12, y + 8, 3, C_SHADOW)
  elseif id == "calc" then
    drawRectFill(x + 2, y + 1, 10, 12, C_FACE)
    drawRectOutline(x + 2, y + 1, 10, 12, C_BLACK)
    drawRectFill(x + 4, y + 3, 6, 3, C_GREEN)
    drawRectFill(x + 4, y + 8, 2, 2, C_BLACK)
    drawRectFill(x + 8, y + 8, 2, 2, C_BLACK)
  end
end

local function drawDesktopIcons()
  for _, ic in ipairs(DESKTOP_ICONS) do
    if ic.onDesktop ~= false and not (iconDrag and iconDrag.icon == ic) then
      drawIconGraphic(ic.iconId or ic.id, ic.x, ic.y)
      -- Label with dark shadow for readability on any wallpaper
      local lbl = fitText(ic.label, ICON_CELL_W)
      drawText(ic.x + 29, ic.y + 35, lbl, C_BLACK, SMLSIZE + CENTER)
      drawText(ic.x + 28, ic.y + 34, lbl, C_WHITE, SMLSIZE + CENTER)
    end
  end
  for _, f in ipairs(DESKTOP_FOLDERS or {}) do
    -- a nested folder lives in its parent window, not on the desktop
    if not parentFolderOf(f) then
      if iconDrag and (iconDrag.icon or (iconDrag.folder and not iconDrag.fromFolder)) and iconDrag.lastX
         and hitRect(iconDrag.lastX, iconDrag.lastY, f.x, f.y, ICON_CELL_W - 2, ICON_CELL_H - 2) then
        drawRectFill(f.x, f.y, ICON_CELL_W - 2, ICON_CELL_H - 2, C_NAVY)
      end
      drawIconGraphic(f.recycle and "recycle" or "folder", f.x, f.y)
      local lbl = fitText(f.name, ICON_CELL_W)
      drawText(f.x + 29, f.y + 35, lbl, C_BLACK, SMLSIZE + CENTER)
      drawText(f.x + 28, f.y + 34, lbl, C_WHITE, SMLSIZE + CENTER)
    end
  end
end

---------------------------------------------------------------------
-- TASKBAR & START MENU
---------------------------------------------------------------------
local GAMES_ITEMS = {
  { label = "Doom",    icon = "doom",    action = function() openDoomApp() end },
  { label = "Doom 3D", icon = "doom3d", action = function() openDoom3DApp() end },
}

local SYSTEM_ITEMS = {
  { label = "Keys",       icon = "keys", action = function() openKeysApp() end },
  { label = "LED Helper", icon = "led",  action = function() launchFirstAvailable({ "/SCRIPTS/TOOLS/LED Helper.lua" }, "LED Helper.lua") end },
}

local START_ITEMS = {
  { label = "My Radio",     icon = "myradio",   action = function() openMyRadio("/") end },
  { label = "Scripts",      icon = "tools",     action = function() openToolsRunner() end },
  { label = "Calendar",     icon = "calendar",  action = function() openCalendarApp() end },
  { label = "Games      >", icon = "games",     submenu = "games" },
  { label = "Notepad",      icon = "notepad",   action = function() openNotepad() end },
  { label = "Calculator",   icon = "calc", action = function() openCalcApp() end },
  { label = "M.Player",     icon = "sounds",    action = function() openSoundsApp() end },
  { label = "System     >", icon = "system",    submenu = "system" },
  { label = "About Radio",  icon = "about",     action = function() openAboutApp() end },
  { label = "Shut Down",    icon = "shutdown",  action = function() exitOS = true end },
}

local startMenuRects = {}
local gamesMenuRects = {}
local systemMenuRects = {}
local taskbarWinRects = {}
local startBtnRect = { x = 3, y = DESK_H + 3, w = 66, h = TASKBAR_H - 6 }
local clockRect = { x = W - 62, y = DESK_H + 3, w = 59, h = TASKBAR_H - 6 }

local function drawStartMenu()
  if not startOpen then return end
  local menuW = 148
  -- 480x272 fits only 10 items at 22px; shrink the pitch as the menu grows
  local itemH = math.min(22, math.floor((DESK_H - 8) / #START_ITEMS))
  local menuH = #START_ITEMS * itemH + 8
  local mx = 2
  local my = DESK_H - menuH

  drawBevelBox(mx, my, menuW, menuH, true, C_FACE)
  -- Vertical Windows-style sidebar
  drawRectFill(mx + 3, my + 3, 18, menuH - 6, C_NAVY)

  startMenuRects = { box = { x = mx, y = my, w = menuW, h = menuH }, items = {} }
  local gamesY = my
  local systemY = my
  for i, item in ipairs(START_ITEMS) do
    local iy = my + 4 + (i - 1) * itemH
    local ix = mx + 23
    local iw = menuW - 27
    if i == #START_ITEMS then
      drawHLine(ix, iy, iw, C_SHADOW)
    end
    if item.submenu == "games" then
      gamesY = iy
      if gamesOpen then
        drawRectFill(ix, iy, iw, itemH, C_NAVY)
      end
    elseif item.submenu == "system" then
      systemY = iy
      if systemOpen then
        drawRectFill(ix, iy, iw, itemH, C_NAVY)
      end
    end
    local isHi = (item.submenu == "games" and gamesOpen) or (item.submenu == "system" and systemOpen)
    local col = isHi and C_WHITE or C_BLACK
    drawMenuIcon(item.icon, mx + 22, iy + 4)
    drawText(mx + 40, iy + 4, item.label, col, SMLSIZE)
    startMenuRects.items[i] = { x = ix, y = iy, w = iw, h = itemH, action = item.action, submenu = item.submenu, icon = item.icon, label = item.label }
  end

  if gamesOpen then
    local gW = 110
    local gH = #GAMES_ITEMS * itemH + 8
    local gx = mx + menuW - 2
    local gy = clamp(gamesY, 4, DESK_H - gH)
    drawBevelBox(gx, gy, gW, gH, true, C_FACE)
    gamesMenuRects = { box = { x = gx, y = gy, w = gW, h = gH }, items = {} }
    for i, gi in ipairs(GAMES_ITEMS) do
      local iy = gy + 4 + (i - 1) * itemH
      drawMenuIcon(gi.icon, gx + 4, iy + 4)
      drawText(gx + 22, iy + 4, gi.label, C_BLACK, SMLSIZE)
      gamesMenuRects.items[i] = { x = gx + 3, y = iy, w = gW - 6, h = itemH, action = gi.action, icon = gi.icon, label = gi.label }
    end
  else
    gamesMenuRects = {}
  end

  if systemOpen then
    local sW = 120
    local sH = #SYSTEM_ITEMS * itemH + 8
    local sx = mx + menuW - 2
    local sy = clamp(systemY, 4, DESK_H - sH)
    drawBevelBox(sx, sy, sW, sH, true, C_FACE)
    systemMenuRects = { box = { x = sx, y = sy, w = sW, h = sH }, items = {} }
    for i, si in ipairs(SYSTEM_ITEMS) do
      local iy = sy + 4 + (i - 1) * itemH
      drawMenuIcon(si.icon, sx + 4, iy + 4)
      drawText(sx + 22, iy + 4, si.label, C_BLACK, SMLSIZE)
      systemMenuRects.items[i] = { x = sx + 3, y = iy, w = sW - 6, h = itemH, action = si.action, icon = si.icon, label = si.label }
    end
  else
    systemMenuRects = {}
  end
end

local function drawTaskbar()
  local ty = DESK_H
  drawRectFill(0, ty, W, TASKBAR_H, C_FACE)
  drawHLine(0, ty, W, C_WHITE)

  -- Start button
  drawBevelBox(startBtnRect.x, startBtnRect.y, startBtnRect.w, startBtnRect.h, not startOpen, C_FACE)
  local off = startOpen and 1 or 0
  -- 4-square Windows flag icon
  local fx, fy = startBtnRect.x + 6 + off, startBtnRect.y + 6 + off
  drawRectFill(fx, fy, 4, 4, C_RED)
  drawRectFill(fx + 5, fy, 4, 4, C_GREEN)
  drawRectFill(fx, fy + 5, 4, 4, C_BLUE)
  drawRectFill(fx + 5, fy + 5, 4, 4, C_YELLOW)
  drawText(startBtnRect.x + 20 + off, startBtnRect.y + 4 + off, "Start", C_UI_TEXT, SMLSIZE)

  -- Clock tray
  local clkW = clockCfg.showSec and 76 or 60
  clockRect.x = W - clkW - 3
  clockRect.w = clkW
  drawBevelBox(clockRect.x, clockRect.y, clockRect.w, clockRect.h, false, C_FACE)
  local dt = getDateTime and getDateTime() or { hour = 12, min = 0, sec = 0, day = 1, mon = 1 }
  local clkTxt
  if clockShowDate then
    clkTxt = string.format("%02d/%02d", dt.day, dt.mon)
  else
    local hr = (dt.hour + (clockCfg.hourOffset or 0)) % 24
    local suf = ""
    if not clockCfg.use24h then
      suf = (hr >= 12) and "p" or "a"
      hr = hr % 12
      if hr == 0 then hr = 12 end
    end
    if clockCfg.showSec then
      clkTxt = string.format("%02d:%02d:%02d%s", hr, dt.min, dt.sec or 0, suf)
    else
      clkTxt = string.format("%02d:%02d%s", hr, dt.min, suf)
    end
  end
  drawText(clockRect.x + math.floor(clockRect.w / 2), clockRect.y + 4, clkTxt, C_UI_TEXT, SMLSIZE + CENTER)

  -- Window buttons on taskbar
  taskbarWinRects = {}
  local areaX = startBtnRect.x + startBtnRect.w + 4
  local areaW = clockRect.x - areaX - 4
  if #windows > 0 and areaW > 20 then
    local bw = math.min(92, math.floor((areaW - (#windows - 1) * 2) / #windows))
    for i, win in ipairs(windows) do
      local bx = areaX + (i - 1) * (bw + 2)
      local isAct = (win == activeWin())
      drawBevelBox(bx, startBtnRect.y, bw, startBtnRect.h, not isAct, isAct and C_LIGHT or C_FACE)
      drawText(bx + 4, startBtnRect.y + 4, fitText(win.title, bw - 8, SMLSIZE), C_BLACK, SMLSIZE)
      taskbarWinRects[#taskbarWinRects + 1] = { win = win, x = bx, y = startBtnRect.y, w = bw, h = startBtnRect.h }
    end
  end
end

---------------------------------------------------------------------
-- INPUT HANDLING
---------------------------------------------------------------------
local function handleDesktopTouch(event, t)
  if not t or not t.x or not t.y then return end
  local tx, ty = t.x, t.y

  -- Handle active window dragging & long-press cancel on slide
  if event == EVT_TOUCH_SLIDE then
    if press and (math.abs(tx - press.x) > 12 or math.abs(ty - press.y) > 12) then
      press.moved = true
      pendingTap = nil
    end
    if iconDrag then
      local obj = iconDrag.icon or iconDrag.folder
      if obj then
        obj.x = clamp(tx - iconDrag.offX, 2, W - ICON_CELL_W)
        obj.y = clamp(ty - iconDrag.offY, 2, DESK_H - ICON_CELL_H)
      end
      iconDrag.lastX, iconDrag.lastY = tx, ty
      if iconDrag.startX and (math.abs(tx - iconDrag.startX) > 12 or math.abs(ty - iconDrag.startY) > 12) then
        iconDrag.moved = true
      end
      return
    end
    -- a slide moves the hold from "still" to "dragging": the item follows the
    -- finger, and the still-hold menu never fires for a moved press
    if holdState and not holdState.moved then
      if math.abs(tx - holdState.x) > 12 or math.abs(ty - holdState.y) > 12 then
        holdState.moved = true
      end
    end
    if dragState then
      local win = dragState.win
      win.x = clamp(tx - dragState.offX, 2, W - win.w - 2)
      win.y = clamp(ty - dragState.offY, 2, DESK_H - TITLE_H - 2)
    elseif #windows > 0 then
      -- Slides with no drag target (gestures started inside a window's
      -- client area) belong to the focused window, e.g. the M.Player
      -- volume slider. Window apps guard non-TAP events themselves.
      local actWin = activeWin()
      if actWin and not actWin.minimized and actWin.onTouch then
        actWin.onTouch(actWin, event, tx, ty)
      end
    end
    return
  end

  if event == EVT_TOUCH_BREAK then
    -- A release that never produced a TAP and never moved is a tap we lost
    dragState = nil
    if iconDrag then
      local ic = iconDrag.icon
      local dragFld = nil
      if iconDrag.folder and not iconDrag.fromFolder then dragFld = iconDrag.folder end
      if iconDrag.fromFolder then
        -- member drag (icon or nested folder): extract when released outside
        -- its folder window, else snap back
        local mem = ic or iconDrag.folder
        local parent = iconDrag.parent or iconDrag.folder
        local fw = nil
        for _, wr in ipairs(windows) do
          if wr.isFolder and wr.state and wr.state.folder == parent then fw = wr; break end
        end
        local inside = false
        if fw and iconDrag.lastX and hitRect(iconDrag.lastX, iconDrag.lastY, fw.x, fw.y, fw.w, fw.h) then
          inside = true
        end
        if iconDrag.lastX and not inside then
          local ref = ic and ic.id or ("@" .. mem.name)
          for i, id in ipairs(parent.members or {}) do
            if id == ref then table.remove(parent.members, i); break end
          end
          if ic then
            ic.onDesktop = true
            if slotOccupied(ic.x, ic.y, ic) then ic.x, ic.y = findFreeSlot() end
          elseif slotOccupied(mem.x, mem.y, mem) then
            mem.x, mem.y = findFreeSlot()
          end
        else
          mem.x, mem.y = iconDrag.origX, iconDrag.origY
        end
      elseif (ic or dragFld) and iconDrag.lastX then
        -- an open folder window counts as a drop target, topmost first
        local f = nil
        for i = #windows, 1, -1 do
          local wr = windows[i]
          if wr.isFolder and not wr.minimized and wr.state and wr.state.folder
             and hitRect(iconDrag.lastX, iconDrag.lastY, wr.x, wr.y, wr.w, wr.h) then
            f = wr.state.folder
            break
          end
        end
        if not f then
          for _, fd in ipairs(DESKTOP_FOLDERS or {}) do
            if not parentFolderOf(fd) and hitRect(iconDrag.lastX, iconDrag.lastY, fd.x, fd.y, ICON_CELL_W - 2, ICON_CELL_H - 2) then
              f = fd
              break
            end
          end
        end
        -- the Recycle bin is desktop furniture: nesting it in a folder hides it
        if f and dragFld and dragFld.recycle then f = nil end
        -- My Radio is not deletable, so the bin refuses it as a drop target too
        if f and f.recycle and ic and ic.id == "myradio" then f = nil end
        -- cycle guard: a folder may not contain itself or one of its own members
        if f and not (dragFld and (f == dragFld or folderIsInside(dragFld, f))) then
          local ref = dragFld and ("@" .. dragFld.name) or ic.id
          local already = false
          for _, id in ipairs(f.members) do
            if id == ref then already = true; break end
          end
          if not already then
            if dragFld then
              -- detach from its current parent first if it was a member
              local par = parentFolderOf(dragFld)
              if par then
                for i, id in ipairs(par.members or {}) do
                  if id == ref then table.remove(par.members, i); break end
                end
              end
            else
              ic.onDesktop = false
            end
            f.members[#f.members + 1] = ref
          end
        end
      elseif dragFld and not iconDrag.moved then
        -- stationary release: context menu (Open / Delete) instead of bare delete
        openItemContextMenu(dragFld, recycleBin.location(dragFld), dragFld.x, dragFld.y)
      end
      iconDrag = nil
      saveConfig()
    end
    if press and not press.moved and not press.tapped and not (holdState and holdState.fired) then
      pendingTap = { x = press.x, y = press.y, due = getTime() + PENDING_TAP_TICKS }
    end
    -- press is deliberately NOT cleared here: a TAP still in flight belongs to
    -- this gesture, and clearing it would let that TAP fire a second time
    holdState = nil
    return
  end

  if event == EVT_TOUCH_FIRST then
    holdState = nil
    pendingTap = nil
    press = { x = tx, y = ty }
    -- Check top-most visible window title bar for drag start
    for i = #windows, 1, -1 do
      local win = windows[i]
      if not win.minimized and hitRect(tx, ty, win.x, win.y, win.w, win.h) then
        bringToFront(win)
        if hitRect(tx, ty, win.x + 3, win.y + 3, win.w - 42, TITLE_H) then
          dragState = { win = win, offX = tx - win.x, offY = ty - win.y }
        elseif win.isFolder and win.state then
          -- long-press a member icon inside the folder window to drag it out;
          -- empty space inside the folder is a long-press target too
          local hitMember
          for _, rr in ipairs(win.state.rects or {}) do
            if rr.id and hitRect(tx, ty, rr.x, rr.y, rr.w, rr.h) then
              local mic = resolveMember(rr.id)
              if mic then
                hitMember = { x = tx, y = ty, startTick = getTime(), target = "member", icon = mic,
                  isFld = string.sub(rr.id, 1, 1) == "@", folder = win.state.folder, fired = false }
              end
              break
            end
          end
          if hitMember then
            holdState = hitMember
          elseif win.state.folder and not win.state.folder.recycle then
            holdState = { x = tx, y = ty, startTick = getTime(), target = "folderspace",
              folder = win.state.folder, fired = false }
          end
        end
        return
      end
    end
    -- Start long-press timer for icon (move), clock or desktop
    if startOpen and not contextMenu then
      -- long-press on a start menu item → "Create shortcut" context menu
      local hitStartItem
      for _, item in ipairs(startMenuRects.items or {}) do
        if hitRect(tx, ty, item.x, item.y, item.w, item.h) then
          hitStartItem = item
          break
        end
      end
      if not hitStartItem and gamesOpen then
        for _, gi in ipairs(gamesMenuRects.items or {}) do
          if hitRect(tx, ty, gi.x, gi.y, gi.w, gi.h) then
            hitStartItem = gi
            break
          end
        end
      end
      if not hitStartItem and systemOpen then
        for _, si in ipairs(systemMenuRects.items or {}) do
          if hitRect(tx, ty, si.x, si.y, si.w, si.h) then
            hitStartItem = si
            break
          end
        end
      end
      if hitStartItem and not hitStartItem.submenu then
        holdState = { x = tx, y = ty, startTick = getTime(), target = "startitem",
          startItem = hitStartItem, fired = false }
      end
    elseif not startOpen and not contextMenu then
      local hitIcon
      for _, ic in ipairs(DESKTOP_ICONS or {}) do
        if ic.onDesktop ~= false and hitRect(tx, ty, ic.x, ic.y, ICON_CELL_W - 2, ICON_CELL_H - 2) then
          hitIcon = ic
          break
        end
      end
      local hitFolder
      if not hitIcon then
        for _, f in ipairs(DESKTOP_FOLDERS or {}) do
          -- nested folders are not on the desktop, so not touch targets there
          if not parentFolderOf(f) and hitRect(tx, ty, f.x, f.y, ICON_CELL_W - 2, ICON_CELL_H - 2) then
            hitFolder = f
            break
          end
        end
      end
      if hitIcon then
        holdState = { x = tx, y = ty, startTick = getTime(), target = "icon", icon = hitIcon, fired = false }
      elseif hitFolder then
        holdState = { x = tx, y = ty, startTick = getTime(), target = "folder", folder = hitFolder, fired = false }
      elseif hitRect(tx, ty, clockRect.x, clockRect.y, clockRect.w, clockRect.h) then
        holdState = { x = tx, y = ty, startTick = getTime(), target = "clock", fired = false }
      elseif ty < DESK_H then
        holdState = { x = tx, y = ty, startTick = getTime(), target = "desktop", fired = false }
      end
    end
    return
  end

  if event ~= EVT_TOUCH_TAP then
    return
  end
  -- A TAP for a gesture we already answered is a repeat, not a new tap: either
  -- the release we synthesized from its BREAK, or a second TAP from panel
  -- jitter. Only the gesture's own press identifies it, so a deliberate re-tap
  -- -- which always opens with a new FIRST -- is never swallowed.
  if press and press.tapped
     and math.abs(tx - press.x) <= 12 and math.abs(ty - press.y) <= 12 then
    press = nil
    pendingTap = nil
    return
  end
  -- a real TAP for this gesture cancels anything we queued from its release
  if press then press.tapped = true end
  pendingTap = nil
  dragState = nil
  if holdState and holdState.fired then
    holdState = nil
    return
  end
  holdState = nil

  -- 0. Context Menu (if open)
  if contextMenu then
    local cm = contextMenu
    if hitRect(tx, ty, cm.x, cm.y, cm.w, cm.h) then
      for i, it in ipairs(cm.items) do
        local iy = cm.y + 3 + (i - 1) * cm.itemH
        if hitRect(tx, ty, cm.x + 2, iy, cm.w - 4, cm.itemH) then
          contextMenu = nil
          it.action()
          return
        end
      end
    end
    contextMenu = nil
    return
  end

  -- 1. Start Menu (if open)
  if startOpen then
    if gamesOpen then
      for _, gi in ipairs(gamesMenuRects.items or {}) do
        if hitRect(tx, ty, gi.x, gi.y, gi.w, gi.h) then
          startOpen = false
          gamesOpen = false
          systemOpen = false
          gi.action()
          return
        end
      end
    end
    if systemOpen then
      for _, si in ipairs(systemMenuRects.items or {}) do
        if hitRect(tx, ty, si.x, si.y, si.w, si.h) then
          startOpen = false
          systemOpen = false
          si.action()
          return
        end
      end
    end
    for _, item in ipairs(startMenuRects.items or {}) do
      if hitRect(tx, ty, item.x, item.y, item.w, item.h) then
        if item.submenu == "games" then
          gamesOpen = not gamesOpen
          systemOpen = false
          return
        elseif item.submenu == "system" then
          systemOpen = not systemOpen
          gamesOpen = false
          return
        end
        startOpen = false
        gamesOpen = false
        systemOpen = false
        item.action()
        return
      end
    end
    if hitRect(tx, ty, startBtnRect.x, startBtnRect.y, startBtnRect.w, startBtnRect.h) then
      startOpen = false
      gamesOpen = false
      systemOpen = false
      return
    end
    startOpen = false
    gamesOpen = false
    systemOpen = false
    if startMenuRects.box and hitRect(tx, ty, startMenuRects.box.x, startMenuRects.box.y, startMenuRects.box.w, startMenuRects.box.h) then
      return
    end
  end

  -- 2. Taskbar
  if ty >= DESK_H then
    if hitRect(tx, ty, startBtnRect.x, startBtnRect.y, startBtnRect.w, startBtnRect.h) then
      startOpen = not startOpen
      if not startOpen then gamesOpen = false; systemOpen = false end
      return
    end
    if hitRect(tx, ty, clockRect.x, clockRect.y, clockRect.w, clockRect.h) then
      clockShowDate = not clockShowDate
      return
    end
    for _, wr in ipairs(taskbarWinRects) do
      if hitRect(tx, ty, wr.x, wr.y, wr.w, wr.h) then
        if wr.win == windows[#windows] and not wr.win.minimized then
          wr.win.minimized = true
        else
          wr.win.minimized = false
          bringToFront(wr.win)
        end
        return
      end
    end
    return
  end

  -- 3. Windows (top-to-bottom)
  for i = #windows, 1, -1 do
    local win = windows[i]
    if not win.minimized and hitRect(tx, ty, win.x, win.y, win.w, win.h) then
      bringToFront(win)
      local btnW, btnH = TITLE_BTN, TITLE_BTN
      local closeX = win.x + win.w - 5 - btnW
      local minX = closeX - btnW - 2
      local btnY = win.y + 4

      if hitRect(tx, ty, closeX, btnY, btnW, btnH) then
        closeWindow(win)
        return
      elseif hitRect(tx, ty, minX, btnY, btnW, btnH) then
        win.minimized = true
        return
      end

      local cx, cy = win.x + 4, win.y + TITLE_H + 3
      local cw, ch = win.w - 8, win.h - TITLE_H - 7
      if win.onTouch and hitRect(tx, ty, cx, cy, cw, ch) then
        win.onTouch(win, event, tx, ty)
      end
      return
    end
  end

  -- 4. Desktop Folders
  for _, f in ipairs(DESKTOP_FOLDERS or {}) do
    if hitRect(tx, ty, f.x, f.y, ICON_CELL_W - 2, ICON_CELL_H - 2) then
      openFolderWindow(f)
      return
    end
  end

  -- 5. Desktop Icons
  for _, ic in ipairs(DESKTOP_ICONS) do
    if ic.onDesktop ~= false and hitRect(tx, ty, ic.x, ic.y, ICON_CELL_W - 2, ICON_CELL_H - 2) then
      ic.action()
      return
    end
  end
end

---------------------------------------------------------------------
-- MISSING SCRIPT PRUNING
---------------------------------------------------------------------
local SCRIPT_REQ = {
  calendar = { "/SCRIPTS/TOOLS/Calendar.lua", "/SCRIPTS/Calendar.lua" },
  doom = { "/SCRIPTS/TOOLS/Doom.lua" },
  doom3d = { "/SCRIPTS/TOOLS/Doom3D.lua" },
  games = { "/SCRIPTS/TOOLS/Doom.lua", "/SCRIPTS/TOOLS/Doom3D.lua" },
  led = { "/SCRIPTS/TOOLS/LED Helper.lua" },
}

local function scriptAvailable(paths)
  for _, p in ipairs(paths) do
    local ok, st = pcall(fstat, p)
    if ok and st then return true end
  end
  return false
end

local function pruneMissing()
  local function keep(key)
    local paths = SCRIPT_REQ[key]
    return not paths or scriptAvailable(paths)
  end
  local icons = {}
  for _, ic in ipairs(DESKTOP_ICONS or {}) do
    if keep(ic.id) then icons[#icons + 1] = ic end
  end
  DESKTOP_ICONS = icons

  local validIds = {}
  for _, ic in ipairs(DESKTOP_ICONS) do validIds[ic.id] = true end
  for _, f in ipairs(DESKTOP_FOLDERS or {}) do
    local mem = {}
    for _, id in ipairs(f.members or {}) do
      -- keep icon ids and "@"..folderName refs to folders that still exist
      if validIds[id] or (string.sub(id, 1, 1) == "@" and folderByName(string.sub(id, 2))) then
        mem[#mem + 1] = id
      end
    end
    f.members = mem
  end

  local si = {}
  for _, it in ipairs(START_ITEMS) do
    if keep(it.icon) then si[#si + 1] = it end
  end
  START_ITEMS = si

  local gi = {}
  for _, it in ipairs(GAMES_ITEMS) do
    if keep(it.icon) then gi[#gi + 1] = it end
  end
  GAMES_ITEMS = gi

  local syi = {}
  for _, it in ipairs(SYSTEM_ITEMS) do
    if keep(it.icon) then syi[#syi + 1] = it end
  end
  SYSTEM_ITEMS = syi
end

---------------------------------------------------------------------
-- LIFECYCLE
---------------------------------------------------------------------
local function init()
  -- clear transient UI state so a fresh init starts clean
  contextMenu = nil
  holdState = nil
  press = nil
  startOpen = false
  windows = {}
  focusedWin = nil
  statusMessage = nil
  statusUntil = 0
  SYS.bootTick = getTime()
  SYS.peak = nil
  -- loadConfig first: pruneMissing's folder-member filter must see folders
  loadConfig()
  pruneMissing()
  -- the Recycle bin is part of the desktop, not a user folder: re-create it
  -- when an older config (or a factory reset) has none
  local hasRecycle = false
  for _, f in ipairs(DESKTOP_FOLDERS) do
    if f.recycle then hasRecycle = true; break end
  end
  if not hasRecycle then
    local fx, fy = findFreeSlot()
    DESKTOP_FOLDERS[#DESKTOP_FOLDERS + 1] = { name = "Recycle", x = fx, y = fy, members = {}, recycle = true }
    saveConfig()
  end
end

local function run(event, touchState)
  if type(event) == "number" and event ~= 0 then
    lastKeyEvent = { code = event, name = EVT_NAME_BY_CODE[event] }
  end

  local touch = touchState
  if not touch and lcd and lcd.getTouchState then
    touch = lcd.getTouchState()
  end

  -- Fire a release we queued because no EVT_TOUCH_TAP came for it
  if pendingTap and getTime() >= pendingTap.due then
    local p = pendingTap
    pendingTap = nil
    if activeChild then
      -- While a child script runs, a queued tap only owns the [X] pill
      if hitRect(p.x, p.y, W - 30, 2, 28, 16) then
        activeChild = nil
      end
    else
      handleDesktopTouch(EVT_TOUCH_TAP, { x = p.x, y = p.y })
    end
  end

  -- Running external TOOLS script
  if activeChild then
    -- The firmware only emits EVT_TOUCH_TAP for gestures it classifies as a
    -- tap; an unclassified press arrives as FIRST..BREAK with no TAP (same
    -- family as the desktop dead-touch fix). Track the gesture here so a
    -- release that never produced a TAP can still close the child via the
    -- pill once the queued tap is dispatched at the top of run().
    if event == EVT_TOUCH_FIRST and touch and touch.x and touch.y then
      press = { x = touch.x, y = touch.y }
    elseif event == EVT_TOUCH_SLIDE and press and touch then
      if math.abs(touch.x - press.x) > 12 or math.abs(touch.y - press.y) > 12 then
        press.moved = true
        pendingTap = nil
      end
    elseif event == EVT_TOUCH_TAP and press then
      press.tapped = true
    elseif event == EVT_TOUCH_BREAK then
      if press and not press.moved and not press.tapped then
        pendingTap = { x = press.x, y = press.y, due = getTime() + PENDING_TAP_TICKS }
      end
      press = nil
    end
    -- Top-right [X] return pill tap check
    if event == EVT_TOUCH_TAP and touch and touch.x and touch.y then
      if hitRect(touch.x, touch.y, W - 30, 2, 28, 16) then
        activeChild = nil
        return 0
      end
    end
    if event == EVT_EXIT_BREAK or (EVT_VIRTUAL_EXIT and event == EVT_VIRTUAL_EXIT) or (EVT_EXIT_LONG and event == EVT_EXIT_LONG) then
      activeChild = nil
      return 0
    end

    local ok, res = pcall(activeChild.mod.run, event, touchState)
    if not ok then
      local errName = activeChild.name
      activeChild = nil
      showMessageBox("Runtime Error (" .. errName .. ")", tostring(res))
      return 0
    elseif res ~= nil and res ~= 0 then
      activeChild = nil
      return 0
    end

    -- Draw tiny [X] return button overlay
    drawBevelBox(W - 30, 2, 28, 16, true, C_FACE)
    drawText(W - 16, 3, "X", C_NAVY, SMLSIZE + CENTER)
    return 0
  end

  -- Physical EXIT key handling
  if event == EVT_EXIT_BREAK or (EVT_VIRTUAL_EXIT and event == EVT_VIRTUAL_EXIT) then
    if contextMenu then
      contextMenu = nil
    elseif startOpen then
      startOpen = false
      gamesOpen = false
      systemOpen = false
    elseif #windows > 0 then
      closeWindow(activeWin())
    else
      return 1
    end
  end

  -- Long-press timer check (~500 ms = 50 ticks). A hold on an item becomes a
  -- drag only once the finger actually moves; a still hold opens its context
  -- menu instead (see handleDesktopTouch BREAK). When the press opens a menu
  -- or drag, holdState is cleared: the TAP that follows the hold is the menu
  -- interaction, not a leftover gesture to be swallowed.
  if holdState and not holdState.fired and (getTime() - holdState.startTick) >= 50 then
    local target = holdState.target
    local icon = holdState.icon
    local folder = holdState.folder
    local moved = holdState.moved
    local isFld = holdState.isFld
    local startItem = holdState.startItem
    local hx = holdState.x
    local hy = holdState.y
    holdState = nil
    -- the gesture is answered; a stale press.tapped would swallow the next
    -- TAP (the menu interaction) as a repeat of this one
    press = nil
    if target == "icon" then
      if moved then
        iconDrag = { icon = icon, offX = hx - icon.x, offY = hy - icon.y,
          startX = hx, startY = hy, moved = true }
      else
        openItemContextMenu(icon, recycleBin.location(icon), hx, hy)
      end
    elseif target == "member" then
      if moved then
        local mic = icon
        local mOffX = math.floor(ICON_CELL_W / 2)
        local mOffY = math.floor(ICON_CELL_H / 2)
        local drag = { fromFolder = true, parent = folder, offX = mOffX, offY = mOffY,
          startX = hx, startY = hy, moved = true, origX = mic.x, origY = mic.y }
        if isFld then
          drag.folder = mic
        else
          drag.icon = mic
        end
        iconDrag = drag
        mic.x = clamp(hx - mOffX, 2, W - ICON_CELL_W)
        mic.y = clamp(hy - mOffY, 2, DESK_H - ICON_CELL_H)
      else
        openItemContextMenu(icon, recycleBin.location(icon), hx, hy)
      end
    elseif target == "folder" then
      if moved then
        iconDrag = { folder = folder, offX = hx - folder.x, offY = hy - folder.y,
          startX = hx, startY = hy, moved = true }
      elseif folder.recycle then
        openContextMenu("recycle", hx, hy)
      else
        openItemContextMenu(folder, recycleBin.location(folder), hx, hy)
      end
    elseif target == "clock" then
      openContextMenu("clock", hx, hy)
    elseif target == "desktop" then
      openContextMenu("desktop", hx, hy)
    elseif target == "folderspace" then
      openFolderSpaceContextMenu(folder, hx, hy)
    elseif target == "startitem" then
      openStartItemContextMenu(startItem, hx, hy)
    end
  end

  -- Telem key minimizes the focused window
  if event == TELEM_MIN_EVT and #windows > 0 then
    local actWin = activeWin()
    if actWin and not actWin.minimized then
      actWin.minimized = true
      local nextWin
      for _, w in ipairs(windows) do
        if w ~= actWin and not w.minimized then
          nextWin = w
          break
        end
      end
      focusedWin = nextWin
    end
  end

  -- Page>/< cycles focus between open windows without touching taskbar order.
  -- Events set via FOCUS_NEXT_EVT/FOCUS_PREV_EVT below; nil = disabled.
  local pageKey = false
  if event and #windows > 1 and FOCUS_NEXT_EVT and (event == FOCUS_NEXT_EVT or event == FOCUS_PREV_EVT) then
    cycleFocus(event == FOCUS_NEXT_EVT and 1 or -1)
    pageKey = true
  end

  -- Forward remaining events to focused window
  if event and event ~= 0 and not pageKey and #windows > 0 then
    local actWin = activeWin()
    if actWin and not actWin.minimized and actWin.onEvent then
      actWin.onEvent(actWin, event)
    end
  end

  if event and event ~= 0 then
    handleDesktopTouch(event, touch)
  end

  if exitOS then
    return 1
  end

  -- Draw Desktop
  drawWallpaper()
  drawDesktopIcons()

  -- Draw Windows (back-to-front)
  for _, win in ipairs(windows) do
    if not win.minimized then
      drawWindowFrame(win, win == activeWin())
    end
  end

  -- Draw the icon being dragged above all windows (desktop or folder member)
  if iconDrag and iconDrag.icon then
    local dic = iconDrag.icon
    drawIconGraphic(dic.iconId or dic.id, dic.x, dic.y)
    local dlbl = fitText(dic.label, ICON_CELL_W)
    drawText(dic.x + 29, dic.y + 35, dlbl, C_BLACK, SMLSIZE + CENTER)
    drawText(dic.x + 28, dic.y + 34, dlbl, C_WHITE, SMLSIZE + CENTER)
  elseif iconDrag and iconDrag.fromFolder and iconDrag.folder then
    -- dragged nested folder: its desktop draw is suppressed, so ghost it here
    local dfd = iconDrag.folder
    drawIconGraphic("folder", dfd.x, dfd.y)
    local dlbl = fitText(dfd.name, ICON_CELL_W)
    drawText(dfd.x + 29, dfd.y + 35, dlbl, C_BLACK, SMLSIZE + CENTER)
    drawText(dfd.x + 28, dfd.y + 34, dlbl, C_WHITE, SMLSIZE + CENTER)
  end

  -- Draw Taskbar, Start Menu & Context Menu
  drawTaskbar()
  drawStartMenu()
  drawContextMenu()

  -- Optional status toast
  if statusMessage and getTime() < statusUntil then
    local tw = 160
    drawBevelBox(W - tw - 6, 6, tw, 20, true, C_YELLOW)
    drawText(W - math.floor(tw / 2) - 6, 9, statusMessage, C_BLACK, SMLSIZE + CENTER)
  end

  return 0
end

return { init = init, run = run }
