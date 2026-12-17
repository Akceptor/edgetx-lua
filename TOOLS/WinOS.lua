-- TNS|WinOS|TNE
-- Windows-like OS Simulation for EdgeTX Color Touch Radios (TOOLS script)
-- Features: Desktop icons ("My Radio" file manager in top-left), Start Menu,
-- Taskbar with Clock & Window switcher, Wallpaper chooser (themes + images),
-- Built-in Notepad (with touch keyboard), Calculator, System Info, and Tools Runner.

local W = LCD_W or 480
local H = LCD_H or 272
local TASKBAR_H = 28
local DESK_H = H - TASKBAR_H
local TITLE_H = 22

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

---------------------------------------------------------------------
-- CONFIG & STATE
---------------------------------------------------------------------
local CFG_PATH = "/SCRIPTS/TOOLS/winos.cfg"
local TOOLS_DIR = "/SCRIPTS/TOOLS"

local exitOS = false
local startOpen = false
local gamesOpen = false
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

local windows = {} -- ordered back-to-front; windows[#windows] is active
local dragState = nil -- { win, offX, offY }
local activeChild = nil -- { name, mod } when running external tool
local statusMessage = nil
local statusUntil = 0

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

local function drawButton(x, y, w, h, label, pressed, textCol, flags)
  drawBevelBox(x, y, w, h, not pressed, C_FACE)
  local off = pressed and 1 or 0
  drawText(x + math.floor(w / 2) + off, y + math.floor(h / 2) - 6 + off, label, textCol or C_UI_TEXT, (flags or SMLSIZE) + CENTER)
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

local function writeAll(path, content)
  local ok, f = pcall(io.open, path, "w")
  if not ok or not f then return false end
  pcall(io.write, f, content)
  pcall(io.close, f)
  return true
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
  local cfgStr = string.format(
    "%s\n%s\n%s\n%d,%d,%d\n",
    wallpaper.mode,
    wallpaper.value,
    uiTheme,
    clockCfg.use24h and 1 or 0,
    clockCfg.showSec and 1 or 0,
    clockCfg.hourOffset or 0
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
  local data = readAll(CFG_PATH, 512)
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
      return
    end
  end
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
  return win
end

local function closeWindow(win)
  for i, w in ipairs(windows) do
    if w == win then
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
  local maxTitleCh = math.max(6, math.floor((w - 52) / 6))
  drawText(x + 7, y + 4, string.sub(win.title, 1, maxTitleCh), C_WHITE, SMLSIZE)

  -- Minimize [_] and Close [X] buttons
  local btnW, btnH = 18, 16
  local closeX = x + w - 5 - btnW
  local minX = closeX - btnW - 2
  local btnY = y + 4

  drawButton(minX, btnY, btnW, btnH, "_", false, C_BLACK)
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
local showMessageBox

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
  local win = openWindow({
    id = "msgbox",
    title = title or "Message",
    w = 280,
    h = 116,
    x = math.floor((W - 280) / 2),
    y = math.floor((DESK_H - 116) / 2),
    state = { msg = tostring(msg or "") },
    draw = function(w, cx, cy, cw, ch)
      drawRectFill(cx, cy, cw, ch, C_FACE)
      -- Split into max 3 lines
      local text = w.state.msg
      local lines = {}
      for line in string.gmatch(text .. "\n", "([^\n]*)\n") do
        lines[#lines + 1] = string.sub(line, 1, 38)
      end
      for i = 1, math.min(#lines, 3) do
        drawText(cx + 8, cy + 8 + (i - 1) * 16, lines[i], C_BLACK, SMLSIZE)
      end
      local bx = cx + math.floor((cw - 70) / 2)
      local by = cy + ch - 28
      drawButton(bx, by, 70, 22, "OK", false, C_BLACK)
      w.state.okRect = { x = bx, y = by, w = 70, h = 22 }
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
  local win = openWindow({
    id = "myradio",
    title = "My Radio - File Manager",
    w = math.min(390, W - 16),
    h = math.min(220, DESK_H - 12),
    x = 42,
    y = 12,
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
      drawButton(cx, cy + 2, upW, 20, "Up", false, C_BLACK)
      st.rects.up = { x = cx, y = cy + 2, w = upW, h = 20 }

      local pathX = cx + upW + 4
      local pathW = cw - upW - 4
      drawBevelBox(pathX, cy + 2, pathW, 20, false, C_WHITE)
      drawText(pathX + 4, cy + 5, string.sub(st.path, 1, 44), C_BLACK, SMLSIZE)

      -- File list area
      local listY = cy + 25
      local bottomH = 26
      local listH = ch - 25 - bottomH - 2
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
          drawText(cx + 6, ry + 2, prefix .. string.sub(item.name, 1, 28), labelCol, SMLSIZE)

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
      local ay = cy + ch - 23
      local selItem = st.selected and st.entries[st.selected] or nil
      if selItem and not selItem.isDir then
        local ext = getExt(selItem.name)
        local bx = cx
        if ext == "lua" then
          drawButton(bx, ay, 66, 22, "Run", false, C_GREEN)
          st.rects.actRun = { x = bx, y = ay, w = 66, h = 22 }
        elseif isImageExt(ext) then
          drawButton(bx, ay, 118, 22, "Set Wallpaper", false, C_NAVY)
          st.rects.actWall = { x = bx, y = ay, w = 118, h = 22 }
        else
          drawText(cx + 4, ay + 4, selItem.name, C_DARK, SMLSIZE)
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

      if r.actWall and hitRect(tx, ty, r.actWall.x, r.actWall.y, r.actWall.w, r.actWall.h) then
        local item = st.entries[st.selected]
        if item then
          applyWallpaper("image", item.path)
          setStatus("Wallpaper updated")
        end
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
  local win = openWindow({
    id = "tools",
    title = "Tools Runner (/SCRIPTS/TOOLS)",
    w = math.min(340, W - 20),
    h = math.min(204, DESK_H - 14),
    x = 70,
    y = 18,
    state = { scripts = {}, selected = nil, scroll = 0, rects = {} },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      st.rects = { rows = {} }

      local listH = ch - 28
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
          drawText(cx + 6, ry + 2, string.sub(name, 1, 34), isSel and C_WHITE or C_BLACK, SMLSIZE)
          st.rects.rows[#st.rects.rows + 1] = { idx = idx, x = cx + 2, y = ry, w = listW - 4, h = rowH }
        end
      end

      local sx = cx + listW + 2
      local bh = math.floor(listH / 2) - 1
      drawButton(sx, cy + 2, scrollW, bh, "^", false, C_BLACK)
      drawButton(sx, cy + 2 + bh + 2, scrollW, bh, "v", false, C_BLACK)
      st.rects.up = { x = sx, y = cy + 2, w = scrollW, h = bh }
      st.rects.dn = { x = sx, y = cy + 2 + bh + 2, w = scrollW, h = bh }

      local ay = cy + ch - 23
      drawButton(cx, ay, 92, 22, "Run Script", false, C_GREEN)
      drawButton(cx + 96, ay, 74, 22, "Refresh", false, C_BLACK)
      st.rects.runBtn = { x = cx, y = ay, w = 92, h = 22 }
      st.rects.refBtn = { x = cx + 96, y = ay, w = 74, h = 22 }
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
  local win = openWindow({
    id = "wallpaper",
    title = "Display Properties - Wallpaper",
    w = math.min(320, W - 24),
    h = math.min(198, DESK_H - 16),
    x = 88,
    y = 20,
    state = { items = {}, scroll = 0, rects = {} },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      st.rects = { rows = {} }

      drawText(cx + 4, cy + 3, "Tap a wallpaper to apply:", C_BLACK, SMLSIZE)

      local listY = cy + 20
      local listH = ch - 46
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
        drawText(cx + 6, ry + 2, string.sub(it.label, 1, 32), isCur and C_WHITE or C_BLACK, SMLSIZE)
        st.rects.rows[#st.rects.rows + 1] = { idx = idx, x = cx + 2, y = ry, w = listW - 4, h = rowH }
      end

      local sx = cx + listW + 2
      local bh = math.floor(listH / 2) - 1
      drawButton(sx, listY, scrollW, bh, "^", false, C_BLACK)
      drawButton(sx, listY + bh + 2, scrollW, bh, "v", false, C_BLACK)
      st.rects.up = { x = sx, y = listY, w = scrollW, h = bh }
      st.rects.dn = { x = sx, y = listY + bh + 2, w = scrollW, h = bh }

      local ay = cy + ch - 23
      drawButton(cx, ay, 80, 22, "Refresh", false, C_BLACK)
      st.rects.refBtn = { x = cx, y = ay, w = 80, h = 22 }
      drawText(cx + 88, ay + 4, "Also via My Radio -> Img", C_DARK, SMLSIZE)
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
  openWindow({
    id = "themecolor",
    title = "Theme Color",
    w = 240,
    h = 148,
    x = math.floor((W - 240) / 2),
    y = math.floor((DESK_H - 148) / 2),
    state = { rects = {} },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      st.rects = {}
      drawRectFill(cx, cy, cw, ch, C_FACE)
      drawText(cx + 6, cy + 4, "Select UI Theme:", C_UI_TEXT, SMLSIZE)
      for i, th in ipairs(UI_THEMES) do
        local ry = cy + 22 + (i - 1) * 23
        local active = (uiTheme == th.name)
        drawButton(cx + 6, ry, cw - 12, 21, (active and "* " or "") .. th.name, active, active and C_NAVY or C_UI_TEXT)
        st.rects[#st.rects + 1] = { x = cx + 6, y = ry, w = cw - 12, h = 21, name = th.name }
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
  openWindow({
    id = "clockset",
    title = "Clock Settings",
    w = 260,
    h = 158,
    x = math.floor((W - 260) / 2),
    y = math.floor((DESK_H - 158) / 2),
    state = { rects = {} },
    draw = function(w, cx, cy, cw, ch)
      local st = w.state
      st.rects = {}
      drawRectFill(cx, cy, cw, ch, C_FACE)

      local fmtLbl = clockCfg.use24h and "Format: 24-Hour" or "Format: 12-Hour (AM/PM)"
      drawButton(cx + 8, cy + 6, cw - 16, 22, fmtLbl, false, C_UI_TEXT)
      st.rects.fmt = { x = cx + 8, y = cy + 6, w = cw - 16, h = 22 }

      local secLbl = clockCfg.showSec and "Seconds: ON (HH:MM:SS)" or "Seconds: OFF (HH:MM)"
      drawButton(cx + 8, cy + 32, cw - 16, 22, secLbl, false, C_UI_TEXT)
      st.rects.sec = { x = cx + 8, y = cy + 32, w = cw - 16, h = 22 }

      drawText(cx + 8, cy + 62, "Hour Offset:", C_UI_TEXT, SMLSIZE)
      drawButton(cx + 106, cy + 58, 34, 22, "-", false, C_UI_TEXT)
      local offTxt = string.format("%+dh", clockCfg.hourOffset or 0)
      drawText(cx + 162, cy + 62, offTxt, C_UI_TEXT, SMLSIZE + CENTER)
      drawButton(cx + 184, cy + 58, 34, 22, "+", false, C_UI_TEXT)
      st.rects.minus = { x = cx + 106, y = cy + 58, w = 34, h = 22 }
      st.rects.plus = { x = cx + 184, y = cy + 58, w = 34, h = 22 }

      local dtLbl = clockShowDate and "Taskbar: Showing Date" or "Taskbar: Showing Time"
      drawButton(cx + 8, cy + 84, cw - 16, 22, dtLbl, false, C_UI_TEXT)
      st.rects.dt = { x = cx + 8, y = cy + 84, w = cw - 16, h = 22 }

      drawButton(cx + math.floor((cw - 70) / 2), cy + ch - 24, 70, 22, "OK", false, C_UI_TEXT)
      st.rects.ok = { x = cx + math.floor((cw - 70) / 2), y = cy + ch - 24, w = 70, h = 22 }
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
local function openContextMenu(target, px, py)
  startOpen = false
  gamesOpen = false
  local items
  if target == "clock" then
    items = {
      { label = "Clock Settings",    action = function() openClockSettingsApp() end },
      { label = "Toggle Date/Time",  action = function() clockShowDate = not clockShowDate end },
    }
  else
    items = {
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
  openWindow({
    id = "about",
    title = "About Radio (WinOS)",
    w = 290,
    h = 156,
    x = 95,
    y = 32,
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

      drawText(cx + 8, cy + 8, "WinOS for EdgeTX", C_NAVY, MIDSIZE + BOLD)
      drawText(cx + 8, cy + 34, "Firmware: " .. string.sub(ver, 1, 30), C_BLACK, SMLSIZE)
      drawText(cx + 8, cy + 52, string.format("Display : %dx%d", W, H), C_BLACK, SMLSIZE)
      drawText(cx + 8, cy + 70, string.format("Date    : %04d-%02d-%02d %02d:%02d", dt.year, dt.mon, dt.day, dt.hour, dt.min), C_BLACK, SMLSIZE)
      drawText(cx + 8, cy + 88, "TX Batt : " .. batStr, C_BLACK, SMLSIZE)

      local bx = cx + math.floor((cw - 70) / 2)
      local by = cy + ch - 26
      drawButton(bx, by, 70, 22, "OK", false, C_BLACK)
      w.state.okRect = { x = bx, y = by, w = 70, h = 22 }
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

local DESKTOP_ICONS = {
  { id = "myradio",  label = "My Radio", x = 10, y = 8,   action = function() openMyRadio("/") end },
  { id = "tools",    label = "Tools",    x = 10, y = 66,  action = function() openToolsRunner() end },
  { id = "calendar", label = "Calendar", x = 10, y = 124, action = function() openCalendarApp() end },
  { id = "doom",     label = "Doom",     x = 10, y = 182, action = function() openDoomApp() end },
  { id = "doom3d",   label = "Doom3D",   x = 80, y = 8,   action = function() openDoom3DApp() end },
}

local function drawIconGraphic(id, x, y)
  local ix = x + 14
  local iy = y + 2
  if id == "myradio" then
    -- Radio / Computer monitor + antenna
    drawRectFill(ix + 20, iy, 2, 7, C_LIGHT)
    drawBevelBox(ix, iy + 6, 28, 20, true, C_FACE)
    drawRectFill(ix + 4, iy + 9, 20, 12, C_BLUE)
    drawRectFill(ix + 7, iy + 26, 14, 4, C_SHADOW)
  elseif id == "tools" then
    drawRectFill(ix + 3, iy + 6, 22, 18, C_YELLOW)
    drawRectOutline(ix + 3, iy + 6, 22, 18, C_BLACK)
    drawRectFill(ix + 3, iy + 3, 10, 4, C_YELLOW)
    drawRectOutline(ix + 3, iy + 3, 10, 4, C_BLACK)
  elseif id == "calendar" then
    drawRectFill(ix + 3, iy + 3, 22, 24, C_WHITE)
    drawRectOutline(ix + 3, iy + 3, 22, 24, C_BLACK)
    drawRectFill(ix + 3, iy + 3, 22, 6, C_RED)
    drawHLine(ix + 6, iy + 13, 16, C_SHADOW)
    drawHLine(ix + 6, iy + 18, 16, C_SHADOW)
    drawHLine(ix + 6, iy + 23, 10, C_SHADOW)
  elseif id == "doom" or id == "doom3d" then
    local bg = (id == "doom3d") and C_RED or C_DARK
    drawBevelBox(ix + 2, iy + 3, 24, 24, true, bg)
    drawRectFill(ix + 7, iy + 9, 5, 4, C_YELLOW)
    drawRectFill(ix + 16, iy + 9, 5, 4, C_YELLOW)
    drawRectFill(ix + 8, iy + 18, 12, 3, C_WHITE)
  end
end

local function drawDesktopIcons()
  for _, ic in ipairs(DESKTOP_ICONS) do
    drawIconGraphic(ic.id, ic.x, ic.y)
    -- Label with dark shadow for readability on any wallpaper
    drawText(ic.x + 29, ic.y + 35, ic.label, C_BLACK, SMLSIZE + CENTER)
    drawText(ic.x + 28, ic.y + 34, ic.label, C_WHITE, SMLSIZE + CENTER)
  end
end

---------------------------------------------------------------------
-- TASKBAR & START MENU
---------------------------------------------------------------------
local GAMES_ITEMS = {
  { label = "Doom",    action = function() openDoomApp() end },
  { label = "Doom 3D", action = function() openDoom3DApp() end },
}

local START_ITEMS = {
  { label = "My Radio",     action = function() openMyRadio("/") end },
  { label = "Tools Runner", action = function() openToolsRunner() end },
  { label = "Calendar",     action = function() openCalendarApp() end },
  { label = "Games      >", submenu = "games" },
  { label = "Wallpaper",    action = function() openWallpaperApp() end },
  { label = "About Radio",  action = function() openAboutApp() end },
  { label = "Shut Down",    action = function() exitOS = true end },
}

local startMenuRects = {}
local gamesMenuRects = {}
local taskbarWinRects = {}
local startBtnRect = { x = 3, y = DESK_H + 3, w = 66, h = TASKBAR_H - 6 }
local clockRect = { x = W - 62, y = DESK_H + 3, w = 59, h = TASKBAR_H - 6 }

local function drawStartMenu()
  if not startOpen then return end
  local menuW = 148
  local itemH = 22
  local menuH = #START_ITEMS * itemH + 8
  local mx = 2
  local my = DESK_H - menuH

  drawBevelBox(mx, my, menuW, menuH, true, C_FACE)
  -- Vertical Windows-style sidebar
  drawRectFill(mx + 3, my + 3, 18, menuH - 6, C_NAVY)

  startMenuRects = { box = { x = mx, y = my, w = menuW, h = menuH }, items = {} }
  local gamesY = my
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
    end
    local col = (item.submenu == "games" and gamesOpen) and C_WHITE or C_BLACK
    drawText(ix + 6, iy + 4, item.label, col, SMLSIZE)
    startMenuRects.items[i] = { x = ix, y = iy, w = iw, h = itemH, action = item.action, submenu = item.submenu }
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
      drawText(gx + 8, iy + 4, gi.label, C_BLACK, SMLSIZE)
      gamesMenuRects.items[i] = { x = gx + 3, y = iy, w = gW - 6, h = itemH, action = gi.action }
    end
  else
    gamesMenuRects = {}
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
      local isTop = (i == #windows and not win.minimized)
      drawBevelBox(bx, startBtnRect.y, bw, startBtnRect.h, not isTop, isTop and C_LIGHT or C_FACE)
      local maxCh = math.max(3, math.floor((bw - 8) / 6))
      drawText(bx + 4, startBtnRect.y + 4, string.sub(win.title, 1, maxCh), C_BLACK, SMLSIZE)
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
    if holdState and (math.abs(tx - holdState.x) > 12 or math.abs(ty - holdState.y) > 12) then
      holdState = nil
    end
    if dragState then
      local win = dragState.win
      win.x = clamp(tx - dragState.offX, 2, W - win.w - 2)
      win.y = clamp(ty - dragState.offY, 2, DESK_H - TITLE_H - 2)
    end
    return
  end

  if event == EVT_TOUCH_BREAK then
    dragState = nil
    holdState = nil
    return
  end

  if event == EVT_TOUCH_FIRST then
    holdState = nil
    -- Check top-most visible window title bar for drag start
    for i = #windows, 1, -1 do
      local win = windows[i]
      if not win.minimized and hitRect(tx, ty, win.x, win.y, win.w, win.h) then
        bringToFront(win)
        if hitRect(tx, ty, win.x + 3, win.y + 3, win.w - 42, TITLE_H) then
          dragState = { win = win, offX = tx - win.x, offY = ty - win.y }
        end
        return
      end
    end
    -- Start long-press timer for clock or desktop
    if not startOpen and not contextMenu then
      if hitRect(tx, ty, clockRect.x, clockRect.y, clockRect.w, clockRect.h) then
        holdState = { x = tx, y = ty, startTick = getTime(), target = "clock", fired = false }
      elseif ty < DESK_H then
        holdState = { x = tx, y = ty, startTick = getTime(), target = "desktop", fired = false }
      end
    end
    return
  end

  if event ~= EVT_TOUCH_TAP then return end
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
          gi.action()
          return
        end
      end
    end
    for _, item in ipairs(startMenuRects.items or {}) do
      if hitRect(tx, ty, item.x, item.y, item.w, item.h) then
        if item.submenu == "games" then
          gamesOpen = not gamesOpen
          return
        end
        startOpen = false
        gamesOpen = false
        item.action()
        return
      end
    end
    if hitRect(tx, ty, startBtnRect.x, startBtnRect.y, startBtnRect.w, startBtnRect.h) then
      startOpen = false
      gamesOpen = false
      return
    end
    startOpen = false
    gamesOpen = false
    if startMenuRects.box and hitRect(tx, ty, startMenuRects.box.x, startMenuRects.box.y, startMenuRects.box.w, startMenuRects.box.h) then
      return
    end
  end

  -- 2. Taskbar
  if ty >= DESK_H then
    if hitRect(tx, ty, startBtnRect.x, startBtnRect.y, startBtnRect.w, startBtnRect.h) then
      startOpen = not startOpen
      if not startOpen then gamesOpen = false end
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
      local btnW, btnH = 18, 16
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

  -- 4. Desktop Icons
  for _, ic in ipairs(DESKTOP_ICONS) do
    if hitRect(tx, ty, ic.x, ic.y, 56, 50) then
      ic.action()
      return
    end
  end
end

---------------------------------------------------------------------
-- LIFECYCLE
---------------------------------------------------------------------
local function init()
  loadConfig()
end

local function run(event, touchState)
  local touch = touchState
  if not touch and lcd and lcd.getTouchState then
    touch = lcd.getTouchState()
  end

  -- Running external TOOLS script
  if activeChild then
    -- Top-right [OS] return pill tap check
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

    -- Draw tiny [OS] return button overlay
    drawBevelBox(W - 30, 2, 28, 16, true, C_FACE)
    drawText(W - 16, 3, "OS", C_NAVY, SMLSIZE + CENTER)
    return 0
  end

  -- Physical EXIT key handling
  if event == EVT_EXIT_BREAK or (EVT_VIRTUAL_EXIT and event == EVT_VIRTUAL_EXIT) then
    if contextMenu then
      contextMenu = nil
    elseif startOpen then
      startOpen = false
      gamesOpen = false
    elseif #windows > 0 then
      closeWindow(windows[#windows])
    else
      return 1
    end
  end

  -- Long-press timer check (~500 ms = 50 ticks)
  if holdState and not holdState.fired and (getTime() - holdState.startTick) >= 50 then
    holdState.fired = true
    openContextMenu(holdState.target, holdState.x, holdState.y)
  end

  -- Forward scroll wheel / Enter to active window
  if event and event ~= 0 and #windows > 0 then
    local topWin = windows[#windows]
    if not topWin.minimized and topWin.onEvent then
      topWin.onEvent(topWin, event)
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
  for i, win in ipairs(windows) do
    if not win.minimized then
      drawWindowFrame(win, i == #windows)
    end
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
