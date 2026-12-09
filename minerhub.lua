--[[
  minerhub.lua  -  control centre for gpsminer turtles

  Shows all gpsminer turtles and their areas on a monitor, with a map of
  every area, and lets you control them.

  SETUP
    * A computer with a wireless or ender modem. A monitor next to it is
      recommended (an advanced monitor gives colours and touch buttons).
    * Optional: a speaker next to the computer. It rings when a turtle needs
      help or goes offline, and chimes when a turtle has finished.
    * Run "minerhub". To start it automatically, create a file named
      "startup.lua" containing:   shell.run("minerhub")
    * The hub remembers the areas, so new turtles can join an area even when
      no other turtle is nearby.

  CONTROLS
    Touch the buttons (advanced monitor), or use the computer's keyboard:
      arrow keys = move between buttons, Enter = press, Backspace = back.
    [Pause] [Home] [Go on]  control one turtle (or all of an area on its map)
    [More]       settings of a turtle: junk, chests, finish chunk, leave area,
                 and its junk list (which items are thrown away)
    [Join area]  shown for a turtle that waits in the gpsminer setup menu
    [Areas]      list of areas, with a map of each area
    [Keeper]     the chunkkeeper (command computer): loaded chunks, limit,
                 which areas are loaded whole, chunks per turtle
    [Edit area]  (on an area's map) make the area bigger or rename it
    [vN]/[Update vN]  program version; updates from GitHub (minerupdate)
    [x]          removes a card (press twice; a running turtle's card comes
                 back with its next message). Cards of finished turtles stay,
                 also after a restart of the hub, and show where they stand.
    Buttons that change a lot have to be pressed twice.

  UPDATES
    With minerupdate installed and set up (see minerupdate.lua), the hub
    checks GitHub every UPDATE_CHECK_MINUTES. A new version shows up as
    [Update vN]: press it twice and the hub updates itself, restarts, and
    then updates the turtles and the chunkkeeper over the modem.
]]

local PROTOCOL      = "gpsminer"
local CMD_PROTOCOL  = "gpsminer_cmd"
local AREA_PROTOCOL = "gpsminer_area"
local LOAD_PROTOCOL = "gpsminer_load"
local DATA_FILE     = "/minerhub.dat"
local OFFLINE_AFTER = 30  -- seconds without a message until a turtle counts as offline
local TEXT_SCALE    = 0.5
local CARD_WIDTH    = 25
local CARD_HEIGHT   = 8
local MAX_CHESTS    = 32
local UPDATE_CHECK_MINUTES = 60   -- how often to look for a new version on GitHub
local AUTO_UPDATE   = false       -- true: install a new version without pressing [Update]
local ROLLOUT_EVERY = 30          -- seconds between update offers to old turtles
local UPDATE_PROTOCOL = "gpsminer_update"
local UPDATER       = "/minerupdate.lua"
local PROTO         = 2           -- message format, the same as in gpsminer
local VERSION       = 0           -- installed release, set by minerupdate
do
  local f = fs.exists("/.minerupdate/version") and fs.open("/.minerupdate/version", "r")
  if f then VERSION = tonumber(f.readAll()) or 0 f.close() end
end
local U -- the minerupdate library, if installed
if fs.exists(UPDATER) then
  local loader = loadfile(UPDATER)
  local ok, lib = pcall(loader or error, "lib")
  if ok and type(lib) == "table" then U = lib end
end

local modem = peripheral.find("modem", function(_, m) return m.isWireless() end)
if not modem then error("No wireless or ender modem attached.", 0) end
rednet.open(peripheral.getName(modem))

local monitor = peripheral.find("monitor")
local speaker = peripheral.find("speaker")
local screen = monitor or term.current()
if monitor then monitor.setTextScale(TEXT_SCALE) end
local useColour = screen.isColour()

local function c(colour, grey)
  if useColour then return colour end
  return grey or colours.white
end

local turtles = {} -- id -> { msg, seen, request, action, alarmed, wasOffline }
local updateInfo = { lastOffer = 0 } -- newest, checked, error, busy
local areas   = {} -- area id -> area (same format as in gpsminer)
local dirty   = false
local keeperInfo -- last message of the chunkkeeper program
local view    = { name = "main" } -- main / turtle / areas / area / join
local buttons, focusKey = {}, nil
local confirm = {} -- button key -> time until a second press counts

------------------------------------------------------------------ storage
local function loadData()
  if not fs.exists(DATA_FILE) then return end
  local f = fs.open(DATA_FILE, "r")
  local data = textutils.unserialize(f.readAll())
  f.close()
  if type(data) == "table" and type(data.areas) == "table" then areas = data.areas end
  -- finished turtles (their cards show where they stand)
  if type(data) == "table" and type(data.parked) == "table" then
    for id, p in pairs(data.parked) do
      if type(p) == "table" and type(p.msg) == "table" and p.msg.label then
        turtles[id] = { msg = p.msg, seen = p.seen or 0 }
      end
    end
  end
end

local function isParked(entry)
  return entry.msg.phase == "done" or entry.msg.phase == "left"
end

local function saveData()
  local parked = {}
  for id, entry in pairs(turtles) do
    if isParked(entry) then parked[id] = { msg = entry.msg, seen = entry.seen } end
  end
  local f = fs.open(DATA_FILE, "w")
  f.write(textutils.serialize({ areas = areas, parked = parked }))
  f.close()
  dirty = false
end

------------------------------------------------------------------ areas (same rules as gpsminer)
local function newerChunk(a, b)
  if not a then return true end
  local ag, bg = a.g or 0, b.g or 0 -- area version of the last reset (area made bigger)
  if ag ~= bg then return bg > ag end
  if a.s == "done" then return false end
  if b.s == "done" then return true end
  local av, bv = a.v or 0, b.v or 0
  if av ~= bv then return bv > av end
  if a.s == "claimed" and b.s == "claimed" then
    if (a.t or 0) ~= (b.t or 0) then return (b.t or 0) < (a.t or 0) end
    return (b.o or 0) < (a.o or 0)
  end
  return b.s == "claimed" and a.s ~= "claimed"
end

-- A newer outline (area edited, gv higher) is taken over with its new chunks.
local function adoptGeometry(mine, other)
  if (other.gv or 0) <= (mine.gv or 0) then return false end
  if type(other.x1) ~= "number" or type(other.x2) ~= "number" or type(other.z1) ~= "number" or type(other.z2) ~= "number" then return false end
  mine.gv, mine.name = other.gv, other.name or mine.name
  mine.x1, mine.z1, mine.x2, mine.z2 = other.x1, other.z1, other.x2, other.z2
  for key, rec in pairs(other.chunks or {}) do
    if not mine.chunks[key] then
      local copy = {}
      for k, v in pairs(rec) do copy[k] = v end
      mine.chunks[key] = copy
    end
  end
  return true
end

local function mergeArea(mine, other)
  local changed = adoptGeometry(mine, other)
  for key, rec in pairs(other.chunks or {}) do
    if mine.chunks[key] and newerChunk(mine.chunks[key], rec) then
      local copy = {}
      for k, v in pairs(rec) do copy[k] = v end
      mine.chunks[key] = copy
      changed = true
    end
  end
  mine.homes = mine.homes or {}
  for id, h in pairs(other.homes or {}) do
    if not mine.homes[id] then
      mine.homes[id] = h
      changed = true
    end
  end
  return changed
end

local function countChunks(a)
  local total, done = 0, 0
  for _, rec in pairs(a.chunks) do
    total = total + 1
    if rec.s == "done" then done = done + 1 end
  end
  return total, done
end

------------------------------------------------------------------ formatting
local function thousands(n)
  local s = tostring(math.floor(n))
  local formatted = s:reverse():gsub("(%d%d%d)", "%1,"):reverse()
  return (formatted:gsub("^,", ""))
end

local function short(n)
  if type(n) ~= "number" then return tostring(n) end
  if n >= 1e6 then return ("%.1fM"):format(n / 1e6) end
  if n >= 1e4 then return ("%.1fk"):format(n / 1e3) end
  return thousands(n)
end

local function duration(ms)
  local s = math.floor(ms / 1000)
  local d, h, m = math.floor(s / 86400), math.floor(s / 3600) % 24, math.floor(s / 60) % 60
  if d > 0 then return ("%dd %02d:%02d"):format(d, h, m) end
  return ("%d:%02d:%02d"):format(h, m, s % 60)
end

local function spread(left, right, width)
  local gap = width - #left - #right
  if gap < 1 then return (left .. " " .. right):sub(1, width) end
  return left .. (" "):rep(gap) .. right
end

local function fit(text, width)
  if #text > width then return text:sub(1, width) end
  return text .. (" "):rep(width - #text)
end

------------------------------------------------------------------ helpers
local function ring(kind)
  if not speaker then return end
  if kind == "alarm" then speaker.playNote("bell", 3, 18) else speaker.playNote("chime", 3, 12) end
end

local function isOffline(entry, now)
  return (now - entry.seen) / 1000 > OFFLINE_AFTER and entry.msg.phase ~= "done" and entry.msg.phase ~= "left"
end

local function sortedTurtles()
  local list = {}
  for id in pairs(turtles) do list[#list + 1] = id end
  table.sort(list, function(a, b)
    local la, lb = turtles[a].msg.label, turtles[b].msg.label
    if la == lb then return a < b end
    return la < lb
  end)
  return list
end

local function sortedAreas()
  local list = {}
  for id in pairs(areas) do list[#list + 1] = id end
  table.sort(list, function(a, b) return areas[a].name < areas[b].name end)
  return list
end

local function sendHold(id, hold)
  local entry = turtles[id]
  if not entry or entry.msg.phase == "idle" or entry.msg.phase == "done" then return end
  entry.request = hold
  rednet.send(id, { hold = hold }, CMD_PROTOCOL)
end

local function sendAction(id, action, extra)
  local entry = turtles[id]
  if not entry then return end
  local msg = { action = action, id = tostring(os.epoch("utc")) .. "-" .. math.random(1000, 9999) }
  for k, v in pairs(extra or {}) do msg[k] = v end
  entry.action = msg
  rednet.send(id, msg, CMD_PROTOCOL)
end

-- Gives back all chunks of turtles that are offline (e.g. broken turtles),
-- so other turtles can continue them.
local function releaseOffline(area)
  local now, n = os.epoch("utc"), 0
  for key, rec in pairs(area.chunks) do
    if rec.s == "claimed" then
      local entry = turtles[rec.o]
      if not entry or isOffline(entry, now) then
        area.chunks[key] = { s = "free", v = (rec.v or 0) + 1, y = rec.y, stage = rec.stage, g = rec.g }
        n = n + 1
      end
    end
  end
  if n > 0 then
    rednet.broadcast({ type = "area", area = area, proto = PROTO }, AREA_PROTOCOL)
    dirty = true
  end
  return n
end

------------------------------------------------------------------ drawing helpers
local win

local function text(x, y, s, fg, bg)
  win.setCursorPos(x, y)
  win.setTextColour(fg or colours.white)
  win.setBackgroundColour(bg or colours.black)
  win.write(s)
end

-- A button. `key` identifies it (keyboard focus, double press).
local function button(x, y, label, key, bg, run)
  local focused = key == focusKey
  if confirm[key] and os.epoch("utc") < confirm[key] then label = "[Sure? Again]" end
  text(x, y, label, focused and colours.black or colours.white, focused and colours.white or bg)
  buttons[#buttons + 1] = { key = key, x1 = x, x2 = x + #label - 1, y = y, run = run }
  return x + #label + 1
end

-- Runs `run` only on the second press within 5 seconds.
local function twice(key, run)
  return function()
    if confirm[key] and os.epoch("utc") < confirm[key] then
      confirm[key] = nil
      run()
    else
      confirm[key] = os.epoch("utc") + 5000
    end
  end
end

local function statusColour(msg, offline)
  if offline then return c(colours.grey, colours.grey) end
  if msg.alert then return c(colours.red, colours.white) end
  if msg.phase == "done" or msg.phase == "left" then return c(colours.lightBlue, colours.white) end
  if msg.phase == "idle" then return c(colours.lightGrey, colours.lightGrey) end
  if msg.hold ~= "run" then return c(colours.yellow, colours.white) end
  local s = msg.status:lower()
  if s:find("home") or s:find("unload") or s:find("back to work") or s:find("resum") or s:find("waiting") then
    return c(colours.orange, colours.lightGrey)
  end
  return c(colours.lime, colours.white)
end

local function bar(x, y, w, fraction)
  local percent = math.floor(fraction * 100 + 0.5)
  local label = (" %d%%"):format(percent)
  local barWidth = w - #label
  local filled = math.floor(barWidth * fraction + 0.5)
  text(x, y, (" "):rep(filled), colours.white, c(colours.green, colours.lightGrey))
  text(x + filled, y, (" "):rep(barWidth - filled), colours.white, c(colours.grey, colours.grey))
  text(x + barWidth, y, label)
end

-- The keeper counts as online if it reported within the last minute.
local function keeperOnline(now)
  return keeperInfo ~= nil and (now - keeperInfo.seen) / 1000 < 60
end

local function header(w, title, back)
  text(1, 1, fit(" " .. title, w), colours.white, c(colours.blue, colours.grey))
  if back then button(w - 5, 1, "[Back]", "back", c(colours.blue, colours.grey), function() view = { name = "main" } end) end
end

------------------------------------------------------------------ main view
local function drawCard(x, y, w, id, now)
  local entry = turtles[id]
  local msg = entry.msg
  local ago = (now - entry.seen) / 1000
  local offline = isOffline(entry, now)
  local function line(row, s, fg, bg) text(x, y + row, fit(s, w), fg, bg) end

  local titleBg = c(colours.blue, colours.grey)
  if msg.alert and not offline then titleBg = c(colours.red, colours.grey) end
  local title = " " .. msg.label
  if (msg.version or 0) ~= VERSION then title = title .. " v" .. tostring(msg.version or 0) end
  line(0, title, colours.white, titleBg)
  local xKey = "x" .. id
  local confirming = confirm[xKey] and os.epoch("utc") < confirm[xKey]
  button(x + w - (confirming and 13 or 3), y, "[x]", xKey, titleBg, twice(xKey, function()
    turtles[id] = nil
    dirty = true
  end))

  local statusText = msg.status
  if msg.finishing then statusText = statusText .. " (finishing chunk)" end
  if offline then statusText = ("OFFLINE %s (%s)"):format(duration(ago * 1000), msg.status) end
  if msg.proto ~= PROTO and not offline then statusText = "OTHER VERSION - update it: " .. msg.status end
  line(1, statusText, (msg.proto ~= PROTO and not offline) and c(colours.yellow, colours.white) or statusColour(msg, offline))
  for row = 2, 7 do line(row, "") end

  if msg.phase == "idle" then
    line(2, "Waiting in the setup menu", c(colours.lightGrey, colours.lightGrey))
    line(4, "Fuel " .. short(msg.fuel))
    if not offline then
      button(x, y + 7, "[Join area]", "join" .. id, c(colours.green, colours.grey),
        function() view = { name = "join", id = id } end)
    end
    return
  end

  local elapsed = msg.elapsed or 0
  if not offline and msg.phase ~= "done" then elapsed = elapsed + ago * 1000 end
  local hours = math.max((msg.elapsed or 0) / 3600000, 1 / 60)
  line(2, spread("Area " .. (msg.areaName or "?"), ("%d/%d"):format(msg.chunksDone or 0, msg.chunks or 0), w))
  line(3, spread("Layer " .. (msg.layer or 0), "Mined " .. short(msg.mined or 0), w))
  local fuelLow = type(msg.fuel) == "number" and msg.fuel < 500
  line(4, spread("Fuel " .. short(msg.fuel), ("Torch %d Inv %d"):format(msg.torches or 0, msg.slots or 0), w),
    fuelLow and c(colours.red, colours.white) or colours.white)
  line(5, spread("Time " .. duration(elapsed), short((msg.mined or 0) / hours) .. "/h", w))
  bar(x, y + 6, w, (msg.chunks or 0) > 0 and (msg.chunksDone or 0) / msg.chunks or 0)

  if msg.phase == "done" or msg.phase == "left" then
    -- finished: show where the turtle stands
    local where = "Position unknown"
    if msg.x then
      local dirs = { [0] = "N", "E", "S", "W" }
      where = ("At %d %d %d"):format(msg.x, msg.y, msg.z)
      if msg.facing then where = where .. " facing " .. dirs[msg.facing] end
    end
    line(7, where, c(colours.lightBlue, colours.white))
    return
  end
  if (entry.request and entry.request ~= msg.hold) or entry.action then
    line(7, "Sending command ...", c(colours.yellow, colours.lightGrey))
    return
  end
  local bx = x
  local hold = msg.hold or "run"
  if hold ~= "run" then bx = button(bx, y + 7, "[Go on]", "run" .. id, c(colours.green, colours.grey), function() sendHold(id, "run") end) end
  if hold == "run" then bx = button(bx, y + 7, "[Pause]", "pause" .. id, c(colours.orange, colours.grey), function() sendHold(id, "pause") end) end
  if hold ~= "home" then bx = button(bx, y + 7, "[Home]", "home" .. id, c(colours.purple, colours.grey), function() sendHold(id, "home") end) end
  button(bx, y + 7, "[More]", "more" .. id, c(colours.grey, colours.grey), function()
    view = { name = "turtle", id = id, junk = msg.junk == true, chests = msg.chests or 1 }
  end)
end

local function drawMain(w, h, now)
  local ids = sortedTurtles()
  local online = 0
  for _, id in ipairs(ids) do
    if not isOffline(turtles[id], now) and turtles[id].msg.phase ~= "done" then online = online + 1 end
  end
  -- header: title, buttons, then keeper and turtle counts on the right
  text(1, 1, fit(" Miner Hub", w), colours.white, c(colours.grey, colours.grey))
  local bx = button(12, 1, "[Areas]", "areas", c(colours.blue, colours.grey), function() view = { name = "areas" } end)
  bx = button(bx, 1, "[Keeper]", "keeper", c(colours.blue, colours.grey), function() view = { name = "keeper" } end)
  local newer = U and U.cachedManifest()
  if newer and newer.version > VERSION then
    bx = button(bx, 1, ("[Update v%d]"):format(newer.version), "update", c(colours.green, colours.grey), function() view = { name = "update" } end)
  else
    bx = button(bx, 1, ("[v%d]"):format(VERSION), "update", c(colours.grey, colours.grey), function() view = { name = "update" } end)
  end
  local parts = {}
  if keeperInfo then
    if keeperOnline(now) then
      parts[#parts + 1] = { ("Keeper %d/%d"):format(keeperInfo.loaded or 0, keeperInfo.max or 0), colours.white, c(colours.grey, colours.grey) }
    else
      parts[#parts + 1] = { "Keeper OFFLINE", colours.white, c(colours.red, colours.grey) }
    end
  end
  parts[#parts + 1] = { ("%d/%d online"):format(online, #ids), colours.white, c(colours.grey, colours.grey) }
  local x = w + 1
  for i = #parts, 1, -1 do
    local p = parts[i]
    local label = " " .. p[1] .. " "
    if x - #label <= bx then break end
    x = x - #label
    text(x, 1, label, p[2], p[3])
  end

  if #ids == 0 then
    text(2, 3, "Waiting for turtles ...")
    text(2, 5, "Start 'gpsminer' on a turtle with a modem.", c(colours.lightGrey, colours.lightGrey))
  end
  local columns = math.max(1, math.floor((w + 1) / (CARD_WIDTH + 1)))
  local cardWidth = math.floor((w + 1) / columns) - 1
  for i, id in ipairs(ids) do
    local col, row = (i - 1) % columns, math.floor((i - 1) / columns)
    local x, y = 1 + col * (cardWidth + 1), 3 + row * (CARD_HEIGHT + 1)
    if y + CARD_HEIGHT - 1 > h then
      text(1, h, ("+%d more (bigger monitor needed)"):format(#ids - i + 1), c(colours.yellow, colours.white))
      break
    end
    drawCard(x, y, cardWidth, id, now)
  end
end

------------------------------------------------------------------ turtle view
local function drawTurtle(w, h, now)
  local id = view.id
  local entry = turtles[id]
  if not entry then view = { name = "main" } return drawMain(w, h, now) end
  local msg = entry.msg
  header(w, msg.label .. " - settings", true)
  local y = 3
  text(2, y, ("Area %s, chunk %s"):format(msg.areaName or "-", msg.chunk or "-"))
  y = y + 1
  if msg.x then text(2, y, ("At %d %d %d"):format(msg.x, msg.y, msg.z)) y = y + 1 end
  if msg.home then text(2, y, ("Home %d %d %d"):format(msg.home.x, msg.home.y, msg.home.z)) y = y + 1 end
  y = y + 1

  text(2, y, fit("Throw away junk", 17))
  button(19, y, view.junk and "[ ON  ]" or "[ OFF ]", "junk", view.junk and c(colours.green, colours.lightGrey) or c(colours.grey, colours.grey),
    function() view.junk = not view.junk end)
  y = y + 1
  text(2, y, fit("Storage chests", 17))
  local bx = button(19, y, "[-]", "chests-", c(colours.grey, colours.grey), function() view.chests = math.max(1, view.chests - 1) end)
  text(bx, y, ("%2d"):format(view.chests), view.chests ~= msg.chests and c(colours.yellow, colours.white) or colours.white)
  button(bx + 3, y, "[+]", "chests+", c(colours.grey, colours.grey), function() view.chests = math.min(MAX_CHESTS, view.chests + 1) end)
  y = y + 2

  local changed = view.junk ~= (msg.junk == true) or view.chests ~= msg.chests
  if changed then
    button(2, y, "[Apply changes]", "apply", c(colours.green, colours.grey), function()
      sendAction(id, "set", { values = { junk = view.junk, chests = view.chests } })
    end)
  else
    text(2, y, "(no changes)", c(colours.grey, colours.grey))
  end
  y = y + 2
  button(2, y, "[Junk list]", "junklist", c(colours.brown, colours.grey), function()
    local list = {}
    for i, name in ipairs(msg.junkList or {}) do list[i] = name end
    view = { name = "junk", id = id, list = list, page = 1 }
  end)
  y = y + 2
  button(2, y, "[Mark chunk finished]", "finish", c(colours.orange, colours.grey), twice("finish", function()
    sendAction(id, "finish")
  end))
  y = y + 2
  button(2, y, "[Leave area]", "leave", c(colours.red, colours.grey), twice("leave", function()
    sendAction(id, "leave")
  end))
  y = y + 2

  if entry.action then
    text(2, y, "Sending command ...", c(colours.yellow, colours.white))
  elseif msg.reply then
    text(2, y, fit("Turtle: " .. msg.reply, w - 2))
  end
end

------------------------------------------------------------------ area views
local function drawAreas(w, h, now)
  header(w, "Areas", true)
  local list = sortedAreas()
  if #list == 0 then text(2, 3, "No areas yet. Create one with gpsminer on a turtle.") end
  local y = 3
  for _, aid in ipairs(list) do
    if y + 1 > h then break end
    local a = areas[aid]
    local total, done = countChunks(a)
    local workers = 0
    for _, e in pairs(turtles) do
      if e.msg.areaId == aid and not isOffline(e, now) then workers = workers + 1 end
    end
    text(2, y, fit(("%s  %d/%d chunks, %d turtle(s)"):format(a.name, done, total, workers), w - 9))
    button(w - 6, y, "[Map]", "map" .. aid, c(colours.blue, colours.grey), function() view = { name = "area", id = aid } end)
    text(2, y + 1, fit(("x %d..%d  z %d..%d  from y %d"):format(a.x1, a.x2, a.z1, a.z2, a.floor), w - 2),
      c(colours.lightGrey, colours.lightGrey))
    y = y + 3
  end
end

local PALETTE = { colours.orange, colours.magenta, colours.lightBlue, colours.yellow, colours.pink,
  colours.cyan, colours.purple, colours.brown, colours.red, colours.blue }

local function drawArea(w, h, now)
  local a = areas[view.id]
  if not a then view = { name = "areas" } return drawAreas(w, h, now) end
  local total, done = countChunks(a)
  header(w, ("%s  %d/%d chunks done"):format(a.name, done, total), true)

  -- one letter per turtle that owns a chunk here
  local owners, letters = {}, {}
  for _, rec in pairs(a.chunks) do
    if rec.s == "claimed" and not letters[rec.o] then owners[#owners + 1] = rec.o; letters[rec.o] = true end
  end
  table.sort(owners)
  for i, o in ipairs(owners) do letters[o] = string.char(64 + ((i - 1) % 26) + 1) end

  local cx1, cx2 = math.floor(a.x1 / 16), math.floor(a.x2 / 16)
  local cz1, cz2 = math.floor(a.z1 / 16), math.floor(a.z2 / 16)
  local nx, nz = cx2 - cx1 + 1, cz2 - cz1 + 1
  local cell = (nx * 3 <= w - 2) and 3 or ((nx * 2 <= w - 2) and 2 or 1)
  local maxRows = h - 8
  local loading = ""
  if keeperInfo and keeperOnline(now) then
    loading = " Loaded: only what turtles need."
    for _, id in ipairs(keeperInfo.whole or {}) do
      if id == view.id then loading = " Loaded: whole area." end
    end
  end
  text(2, 2, fit("North is up. " .. (cell == 1 and "" or "## done  .. free.") .. loading, w - 2), c(colours.lightGrey, colours.lightGrey))
  for row = 0, math.min(nz, maxRows) - 1 do
    for col = 0, nx - 1 do
      if 2 + col * cell + cell - 1 <= w then
        local rec = a.chunks[(cx1 + col) .. "," .. (cz1 + row)]
        local s, fg, bg = (".."):rep(2):sub(1, cell), colours.white, c(colours.grey, colours.grey)
        if rec and rec.s == "done" then
          s, bg = ("##"):rep(2):sub(1, cell), c(colours.green, colours.lightGrey)
        elseif rec and rec.s == "claimed" then
          local entry = turtles[rec.o]
          local index = 0
          for i, o in ipairs(owners) do if o == rec.o then index = i end end
          s = fit(letters[rec.o], cell)
          bg = c(PALETTE[(index - 1) % #PALETTE + 1], colours.white)
          fg = colours.black
          if entry and isOffline(entry, now) then bg = c(colours.red, colours.grey) end
        end
        text(2 + col * cell, 3 + row, s, fg, bg)
      end
    end
  end
  if nz > maxRows then text(2, 3 + maxRows, "(map cut off - bigger monitor needed)", c(colours.yellow, colours.white)) end

  -- legend
  local y = 4 + math.min(nz, maxRows)
  local lx = 2
  for _, o in ipairs(owners) do
    local entry = turtles[o]
    local label = letters[o] .. "=" .. (entry and entry.msg.label or ("#" .. o))
    if entry and isOffline(entry, now) then label = label .. "(offline)" end
    if lx + #label > w then y = y + 1; lx = 2 end
    text(lx, y, label)
    lx = lx + #label + 2
  end
  y = y + 2

  local members = {}
  for id, e in pairs(turtles) do if e.msg.areaId == view.id then members[#members + 1] = id end end
  local bx = 2
  bx = button(bx, y, "[Pause all]", "pauseall", c(colours.orange, colours.grey), function()
    for _, id in ipairs(members) do sendHold(id, "pause") end
  end)
  bx = button(bx, y, "[Home all]", "homeall", c(colours.purple, colours.grey), function()
    for _, id in ipairs(members) do sendHold(id, "home") end
  end)
  button(bx, y, "[Go on all]", "runall", c(colours.green, colours.grey), function()
    for _, id in ipairs(members) do sendHold(id, "run") end
  end)
  y = y + 2
  bx = button(2, y, "[Free chunks of offline turtles]", "release", c(colours.red, colours.grey), twice("release", function()
    releaseOffline(a)
  end))
  button(bx, y, "[Edit area]", "edit", c(colours.blue, colours.grey), function()
    view = { name = "edit", id = view.id, grow = { n = 0, e = 0, s = 0, w = 0 }, newName = a.name }
  end)
  if y + 2 <= h then
    button(2, y + 2, "[Forget area]", "forget", c(colours.grey, colours.grey), twice("forget", function()
      areas[view.id] = nil
      dirty = true
      view = { name = "areas" }
    end))
  end
end

-- The junk list of one turtle: remove items, add items the turtle carries,
-- or copy the list to all turtles of the same area.
local function shortName(name) return (name:gsub("^minecraft:", "")) end

local function drawJunk(w, h, now)
  local entry = turtles[view.id]
  if not entry then view = { name = "main" } return drawMain(w, h, now) end
  local msg, list, id = entry.msg, view.list, view.id
  header(w, "Junk list: " .. msg.label, true)
  local function send()
    sendAction(id, "set", { values = { junkList = list } })
  end
  local function has(name)
    for _, n in ipairs(list) do if n == name then return true end end
    return false
  end
  text(2, 2, ("Junk dropping is %s (change it under [More])."):format(msg.junk and "ON" or "OFF"),
    c(colours.lightGrey, colours.lightGrey))

  -- the list, in columns, with a remove button per item
  local colWidth = 26
  local columns = math.max(1, math.floor((w - 1) / colWidth))
  local rows = math.max(1, h - 12)
  local perPage = rows * columns
  local pages = math.max(1, math.ceil(#list / perPage))
  view.page = math.min(view.page, pages)
  for i = 1, perPage do
    local index = (view.page - 1) * perPage + i
    local name = list[index]
    if not name then break end
    local col, row = math.floor((i - 1) / rows), (i - 1) % rows
    local x, y = 2 + col * colWidth, 4 + row
    button(x, y, "[x]", "jx" .. name, c(colours.red, colours.grey), function()
      table.remove(list, index)
      send()
    end)
    text(x + 4, y, fit(shortName(name), colWidth - 6))
  end
  local y = 5 + rows
  if pages > 1 then
    button(2, y - 1, ("[Next page %d/%d]"):format(view.page, pages), "jpage", c(colours.grey, colours.grey),
      function() view.page = view.page % pages + 1 end)
  end

  -- items the turtle carries that are not on the list
  text(2, y, "Add an item the turtle carries:")
  y = y + 1
  local x = 2
  for _, name in ipairs(msg.items or {}) do
    if not has(name) then
      local label = "[+ " .. shortName(name) .. "]"
      if x + #label > w then x, y = 2, y + 1 end
      if y > h - 3 then break end
      x = button(x, y, label, "j+" .. name, c(colours.green, colours.grey), function()
        list[#list + 1] = name
        send()
      end)
    end
  end
  button(2, h - 1, "[Copy this list to all turtles of the area]", "jcopy", c(colours.blue, colours.grey), twice("jcopy", function()
    for otherId, other in pairs(turtles) do
      if other.msg.areaId and other.msg.areaId == msg.areaId then
        sendAction(otherId, "set", { values = { junkList = list } })
      end
    end
  end))
  if entry.action then
    text(2, h, "Sending to the turtle ...", c(colours.yellow, colours.white))
  elseif msg.reply then
    text(2, h, fit("Turtle: " .. msg.reply, w - 2))
  end
end

local function drawKeeper(w, h, now)
  header(w, "Chunk keeper", true)
  local k = keeperInfo
  if not k then
    text(2, 3, "No chunk keeper found.")
    text(2, 5, "Run 'chunkkeeper' on a command computer with a", c(colours.lightGrey, colours.lightGrey))
    text(2, 6, "wireless/ender modem to keep the areas loaded.", c(colours.lightGrey, colours.lightGrey))
    return
  end
  local ago = math.floor((now - k.seen) / 1000)
  if keeperOnline(now) then
    text(2, 3, ("Online (last message %ds ago)"):format(ago), c(colours.lime, colours.white))
  else
    text(2, 3, ("OFFLINE - no message for %s"):format(duration(now - k.seen)), c(colours.red, colours.white))
    text(2, 4, "Turtles wait at chunk borders until it is back.", c(colours.lightGrey, colours.lightGrey))
  end
  local loaded, max = k.loaded or 0, k.max or 0
  text(2, 5, ("Loaded chunks: %d of %d (soft limit)"):format(loaded, max))
  bar(2, 6, w - 2, max > 0 and math.min(1, loaded / max) or 0)

  -- areas loaded whole
  local y = 8
  local names = {}
  for _, id in ipairs(k.whole or {}) do names[#names + 1] = areas[id] and areas[id].name or id end
  table.sort(names)
  text(2, y, fit("Whole areas: " .. (#names > 0 and table.concat(names, ", ") or "none"), w - 2))
  y = y + 1
  local others = {}
  for id, a in pairs(areas) do
    local whole = false
    for _, wid in ipairs(k.whole or {}) do if wid == id then whole = true end end
    local total, done = countChunks(a)
    if not whole and done < total then others[#others + 1] = a.name end
  end
  table.sort(others)
  if #others > 0 then
    text(2, y, fit("Only needed chunks: " .. table.concat(others, ", "), w - 2), c(colours.lightGrey, colours.lightGrey))
    y = y + 1
  end

  -- chunks per turtle
  y = y + 1
  text(2, y, "Chunks the turtles need:")
  y = y + 1
  local list = k.perTurtle or {}
  table.sort(list, function(a, b) return tostring(a.label) < tostring(b.label) end)
  for _, t in ipairs(list) do
    if y > h - 6 then break end
    text(4, y, fit(("%s: %d"):format(t.label or ("#" .. tostring(t.id)), t.chunks or 0), w - 4))
    y = y + 1
  end
  if #list == 0 then text(4, y, "(no turtles)", c(colours.lightGrey, colours.lightGrey)) y = y + 1 end

  -- recent log
  y = math.max(y + 1, h - 4)
  for _, line in ipairs(k.log or {}) do
    if y > h then break end
    text(2, y, fit(line, w - 2), c(colours.lightGrey, colours.lightGrey))
    y = y + 1
  end
end

local function drawJoin(w, h, now)
  local entry = turtles[view.id]
  if not entry then view = { name = "main" } return drawMain(w, h, now) end
  header(w, "Join area: " .. entry.msg.label, true)
  text(2, 3, "Which area should the turtle join?")
  text(2, 4, "It must stand at the edge of that area,", c(colours.lightGrey, colours.lightGrey))
  text(2, 5, "facing into it, with a chest behind it.", c(colours.lightGrey, colours.lightGrey))
  local y = 7
  for _, aid in ipairs(sortedAreas()) do
    local a = areas[aid]
    local total, done = countChunks(a)
    if done < total and y <= h then
      button(2, y, ("[%s  %d/%d]"):format(a.name, done, total), "joinarea" .. aid, c(colours.green, colours.grey), function()
        sendAction(view.id, "join", { area = a, proto = PROTO })
        view = { name = "main" }
      end)
      y = y + 2
    end
  end
  if y == 7 then text(2, y, "No unfinished area known yet.") end
  if entry.msg.reply then text(2, h, fit("Turtle: " .. entry.msg.reply, w - 2)) end
end


------------------------------------------------------------------ edit an area
-- An area can be made bigger on every side without homes, and renamed. The
-- outline gets a new version (gv): the turtles take it over. Chunks at the
-- old edge that grow are dug again (from the floor up), so the new strip is
-- mined too.
local DX = { [0] = 0, 1, 0, -1 }
local DZ = { [0] = -1, 0, 1, 0 }
local SIDES = { { "n", "North" }, { "e", "East" }, { "s", "South" }, { "w", "West" } }
local MAX_NAME = 20

local function inFootprint(o, x, z)
  return x >= o.x1 and x <= o.x2 and z >= o.z1 and z <= o.z2
end

-- the home column and the chest cells around a home (as in gpsminer)
local function homeCells(h)
  local back, left, right = (h.facing + 2) % 4, (h.facing + 3) % 4, (h.facing + 1) % 4
  return { { x = h.x, z = h.z }, { x = h.x + DX[back], z = h.z + DZ[back] },
    { x = h.x + DX[left], z = h.z + DZ[left] }, { x = h.x + DX[right], z = h.z + DZ[right] } }
end

local function grownOutline(a, grow)
  return { x1 = a.x1 - grow.w, x2 = a.x2 + grow.e, z1 = a.z1 - grow.n, z2 = a.z2 + grow.s }
end

local function chunkPart(o, cx, cz)
  return math.max(o.x1, cx * 16) .. ":" .. math.min(o.x2, cx * 16 + 15) .. ":"
    .. math.max(o.z1, cz * 16) .. ":" .. math.min(o.z2, cz * 16 + 15)
end

-- Returns the problems (texts), the new outline, new chunk keys and the
-- chunks that are dug again.
local function planEdit(aid, grow)
  local a = areas[aid]
  local o = grownOutline(a, grow)
  local problems, new, again = {}, {}, {}
  for hid, h in pairs(a.homes or {}) do
    for _, cell in ipairs(homeCells(h)) do
      if inFootprint(o, cell.x, cell.z) then
        local entry = turtles[tonumber(hid) or hid]
        problems[#problems + 1] = ("covers the home of %s (%d %d)"):format(entry and entry.msg.label or ("#" .. tostring(hid)), h.x, h.z)
        break
      end
    end
  end
  for oid, other in pairs(areas) do
    if oid ~= aid and other.x1 <= o.x2 and other.x2 >= o.x1 and other.z1 <= o.z2 and other.z2 >= o.z1 then
      problems[#problems + 1] = "overlaps the area " .. other.name
    end
  end
  for cx = math.floor(o.x1 / 16), math.floor(o.x2 / 16) do
    for cz = math.floor(o.z1 / 16), math.floor(o.z2 / 16) do
      local key = cx .. "," .. cz
      local rec = a.chunks[key]
      if not rec then
        new[#new + 1] = key
      elseif chunkPart(a, cx, cz) ~= chunkPart(o, cx, cz) then
        if rec.s == "claimed" then
          local entry = turtles[rec.o]
          problems[#problems + 1] = ("chunk %s is being dug by %s - wait or pause it"):format(key, entry and entry.msg.label or ("#" .. tostring(rec.o)))
        else
          again[#again + 1] = key
        end
      end
    end
  end
  return problems, o, new, again
end

local function applyEdit(aid, grow, name)
  local problems, o, new, again = planEdit(aid, grow)
  if #problems > 0 then return false end
  local a = areas[aid]
  local gv = (a.gv or 0) + 1
  a.gv, a.name = gv, name
  a.x1, a.x2, a.z1, a.z2 = o.x1, o.x2, o.z1, o.z2
  for _, key in ipairs(new) do a.chunks[key] = { s = "free", v = 0, g = gv } end
  for _, key in ipairs(again) do a.chunks[key] = { s = "free", v = (a.chunks[key].v or 0) + 1, g = gv } end
  rednet.broadcast({ type = "area", area = a, proto = PROTO }, AREA_PROTOCOL)
  dirty = true
  return true
end

local function drawEdit(w, h, now)
  local a = areas[view.id]
  if not a then view = { name = "areas" } return end
  local grow = view.grow
  header(w, "Edit area: " .. a.name, true)
  local total = countChunks(a)
  text(2, 3, fit(("Now: x %d..%d  z %d..%d  (%d x %d blocks, %d chunks)"):format(a.x1, a.x2, a.z1, a.z2,
    a.x2 - a.x1 + 1, a.z2 - a.z1 + 1, total), w - 2))
  text(2, 4, "Name: " .. view.newName .. "_", c(colours.yellow, colours.white))
  text(2, 5, "(type the name on the hub computer's keyboard)", c(colours.lightGrey, colours.lightGrey))
  text(2, 7, "Make bigger (blocks) on the side:")
  local y = 8
  for _, side in ipairs(SIDES) do
    local k, label = side[1], side[2]
    text(2, y, fit(label, 7))
    -- a side with a home (or its chests) cannot grow
    local test = { n = grow.n, e = grow.e, s = grow.s, w = grow.w }
    test[k] = test[k] + 1
    local blocked = false
    for _, p in ipairs((planEdit(view.id, test))) do
      if p:find("^covers the home") then blocked = true end
    end
    local bx = button(10, y, "[-16]", "e-16" .. k, c(colours.grey, colours.grey), function() grow[k] = math.max(0, grow[k] - 16) end)
    bx = button(bx, y, "[-1]", "e-1" .. k, c(colours.grey, colours.grey), function() grow[k] = math.max(0, grow[k] - 1) end)
    text(bx, y, ("%4d"):format(grow[k]), grow[k] > 0 and c(colours.yellow, colours.white) or colours.white)
    bx = bx + 5
    if blocked and grow[k] == 0 then
      text(bx, y, "home side", c(colours.lightGrey, colours.lightGrey))
    else
      bx = button(bx, y, "[+1]", "e+1" .. k, c(colours.grey, colours.grey), function() grow[k] = grow[k] + 1 end)
      button(bx, y, "[+16]", "e+16" .. k, c(colours.grey, colours.grey), function() grow[k] = grow[k] + 16 end)
    end
    y = y + 1
  end
  y = y + 1
  local problems, o, new, again = planEdit(view.id, grow)
  local nameChanged = view.newName ~= a.name and view.newName ~= ""
  local grown = #new > 0 or #again > 0 or o.x1 ~= a.x1 or o.x2 ~= a.x2 or o.z1 ~= a.z1 or o.z2 ~= a.z2
  if grown then
    text(2, y, fit(("New: x %d..%d  z %d..%d  (%d x %d blocks)"):format(o.x1, o.x2, o.z1, o.z2, o.x2 - o.x1 + 1, o.z2 - o.z1 + 1), w - 2))
    text(2, y + 1, fit(("%d new chunk(s), %d edge chunk(s) to dig again"):format(#new, #again), w - 2),
      c(colours.lightGrey, colours.lightGrey))
  end
  y = y + 3
  for _, p in ipairs(problems) do
    if y > h - 3 then break end
    text(2, y, fit("Not possible: " .. p, w - 2), c(colours.red, colours.white))
    y = y + 1
  end
  if (grown or nameChanged) and #problems == 0 then
    button(2, h - 2, "[Apply changes]", "applyedit", c(colours.green, colours.grey), twice("applyedit", function()
      if applyEdit(view.id, grow, view.newName ~= "" and view.newName or a.name) then
        view = { name = "area", id = view.id }
      end
    end))
  end
  text(2, h, fit("Finished turtles: start gpsminer again, choose Join.", w - 2), c(colours.lightGrey, colours.lightGrey))
end

------------------------------------------------------------------ updates
local function cachedNewer()
  local m = U and U.cachedManifest()
  if m and m.version > VERSION then return m end
  return nil
end

-- Installs the downloaded version on the hub itself and restarts. After the
-- restart the hub offers it to the turtles and the keeper.
local function installHubUpdate()
  local m = cachedNewer()
  if not m then return end
  local contents = {}
  for _, name in ipairs(m.files) do contents[name] = U.cached(name) end
  local ok, err = U.install(m.version, contents, U.targets(m, { ["minerhub.lua"] = "/" .. shell.getRunningProgram() }))
  if not ok then updateInfo.error = err return end
  U.restartOnce("minerhub")
  os.reboot()
end

-- Looks for a new version on GitHub and downloads all its files once.
local function checkForUpdate()
  local m, err = U.fetchManifest()
  if not m then error(err, 0) end
  updateInfo.newest = m.version
  local cached = U.cachedManifest()
  if m.version >= VERSION and not (cached and cached.version == m.version) then
    local contents, problem = U.collect(m, m.files)
    if not contents then error(problem, 0) end
    U.saveCache(m, contents)
  end
end

-- Offers the hub's version to older turtles and the keeper (they fetch the
-- files from the hub).
local function offerUpdate(now)
  if not U or now - updateInfo.lastOffer < ROLLOUT_EVERY * 1000 then return end
  local m = U.cachedManifest()
  if not m or m.version ~= VERSION or VERSION == 0 then return end
  local needed = false
  for _, e in pairs(turtles) do
    if not isOffline(e, now) and not isParked(e) and (e.msg.version or 0) < VERSION then needed = true end
  end
  if keeperInfo and keeperOnline(now) and (keeperInfo.version or 0) < VERSION then needed = true end
  if needed then
    rednet.broadcast({ type = "update", version = VERSION }, UPDATE_PROTOCOL)
    updateInfo.lastOffer = now
  end
end

local function onUpdateMessage(sender, msg)
  if msg.type ~= "get" or not U then return end
  local m = U.cachedManifest()
  local reply = { type = "file", file = msg.file, version = m and m.version }
  if not m or m.version ~= VERSION then
    reply.err = "the hub has no files of its own version"
  elseif msg.file == "manifest" then
    reply.content = textutils.serialize({ version = m.version, files = m.files })
  elseif msg.version == m.version then
    reply.content = U.cached(msg.file)
    if not reply.content then reply.err = "the hub does not have " .. tostring(msg.file) end
  else
    reply.err = "the hub has version " .. m.version
  end
  rednet.send(sender, reply, UPDATE_PROTOCOL)
end

local function drawUpdate(w, h, now)
  header(w, "Program updates", true)
  text(2, 3, ("Installed on the hub: version %d"):format(VERSION))
  if not U then
    text(2, 5, "minerupdate is not installed on this computer.", c(colours.yellow, colours.white))
    text(2, 6, "See minerupdate.lua: wget it, then 'minerupdate setup USER/REPO'.", c(colours.lightGrey, colours.lightGrey))
    return
  end
  local cfg = U.config()
  text(2, 4, fit(cfg and ("GitHub: %s (branch %s)"):format(cfg.repo, cfg.branch or "main") or "No repository set: run 'minerupdate setup USER/REPO'", w - 2),
    cfg and colours.white or c(colours.yellow, colours.white))
  local checked = updateInfo.busy and "checking now ..." or (updateInfo.checked and ("checked " .. duration(now - updateInfo.checked) .. " ago") or "not checked yet")
  text(2, 5, fit(("Newest: %s  (%s)"):format(updateInfo.newest and ("version " .. updateInfo.newest) or "?", checked), w - 2))
  if updateInfo.error then text(2, 6, fit("Problem: " .. updateInfo.error, w - 2), c(colours.red, colours.white)) end
  local y = 8
  local bx = button(2, y, "[Check now]", "checknow", c(colours.blue, colours.grey), function() os.queueEvent("minerhub_check") end)
  local m = cachedNewer()
  if m then
    button(bx, y, ("[Install version %d]"):format(m.version), "install", c(colours.green, colours.grey), twice("install", installHubUpdate))
    text(2, y + 1, "Hub first (restarts), then the turtles and the keeper.", c(colours.lightGrey, colours.lightGrey))
  end
  y = y + 3
  text(2, y, "Versions:")
  y = y + 1
  local x = 2
  local list = {}
  for _, id in ipairs(sortedTurtles()) do
    local e = turtles[id]
    local note = e.msg.update and (" " .. e.msg.update) or ""
    list[#list + 1] = { ("%s v%d%s"):format(e.msg.label, e.msg.version or 0, note), (e.msg.version or 0) == VERSION }
  end
  if keeperInfo then list[#list + 1] = { ("Keeper v%d"):format(keeperInfo.version or 0), (keeperInfo.version or 0) == VERSION } end
  for _, item in ipairs(list) do
    local label = item[1]
    if x + #label > w then x, y = 2, y + 1 end
    if y > h then break end
    text(x, y, label, item[2] and colours.white or c(colours.yellow, colours.white))
    x = x + #label + 3
  end
end

------------------------------------------------------------------ draw
local function draw()
  local w, h = screen.getSize()
  win = window.create(screen, 1, 1, w, h, false)
  win.setBackgroundColour(colours.black)
  win.clear()
  buttons = {}
  local now = os.epoch("utc")
  if view.name == "turtle" then drawTurtle(w, h, now)
  elseif view.name == "areas" then drawAreas(w, h, now)
  elseif view.name == "area" then drawArea(w, h, now)
  elseif view.name == "join" then drawJoin(w, h, now)
  elseif view.name == "junk" then drawJunk(w, h, now)
  elseif view.name == "keeper" then drawKeeper(w, h, now)
  elseif view.name == "edit" then drawEdit(w, h, now)
  elseif view.name == "update" then drawUpdate(w, h, now)
  else drawMain(w, h, now) end
  win.setVisible(true)
end

local function drawHelp()
  if not monitor then return end
  term.setBackgroundColour(colours.black)
  term.setTextColour(colours.white)
  term.clear()
  term.setCursorPos(1, 1)
  print("Miner Hub - showing on the monitor")
  print()
  print("Keyboard:")
  print("  arrow keys  move between buttons")
  print("  Enter       press the button")
  print("  Backspace   back")
  print()
  for _, b in ipairs(buttons) do
    if b.key == focusKey then print("Button: " .. b.key) end
  end
end

local function redraw()
  draw()
  drawHelp()
end

------------------------------------------------------------------ input
local function press(b)
  focusKey = b.key
  b.run()
end

local function click(x, y)
  for _, b in ipairs(buttons) do
    if y == b.y and x >= b.x1 and x <= b.x2 then
      press(b)
      return
    end
  end
end

local function key(k)
  if k == keys.backspace and view.name == "edit" then
    view.newName = view.newName:sub(1, -2)
    return
  end
  if k == keys.space and view.name == "edit" then return end -- typed into the name
  if k == keys.backspace then
    view = { name = "main" }
    focusKey = nil
    return
  end
  if #buttons == 0 then return end
  local index
  for i, b in ipairs(buttons) do if b.key == focusKey then index = i end end
  if k == keys.down or k == keys.right then
    focusKey = buttons[index and (index % #buttons) + 1 or 1].key
  elseif k == keys.up or k == keys.left then
    focusKey = buttons[index and ((index - 2) % #buttons) + 1 or #buttons].key
  elseif (k == keys.enter or k == keys.space) and index then
    press(buttons[index])
  end
end

------------------------------------------------------------------ messages
local function onStatus(id, msg)
  local entry = turtles[id] or {}
  local old = entry.msg
  entry.msg, entry.seen = msg, os.epoch("utc")
  turtles[id] = entry
  if msg.alert and not entry.alarmed then ring("alarm") end
  entry.alarmed = msg.alert or false
  if (msg.phase == "done" or msg.phase == "left") and old and old.phase ~= msg.phase then ring("chime") end
  -- finished cards are saved (and stay after a restart); also their last update
  if isParked(entry) or (old ~= nil and isParked({ msg = old })) then dirty = true end

  if entry.request then
    if entry.request == (msg.hold or "run") or msg.phase == "done" then
      entry.request = nil
    else
      rednet.send(id, { hold = entry.request }, CMD_PROTOCOL)
    end
  end
  if entry.action then
    if msg.replyId == entry.action.id then
      entry.action = nil
      if view.name == "turtle" and view.id == id then
        view.junk, view.chests = msg.junk == true, msg.chests or 1
      end
    else
      rednet.send(id, entry.action, CMD_PROTOCOL)
    end
  end
end

local function onArea(sender, msg)
  if msg.type == "areaRequest" then
    for _, a in pairs(areas) do
      local total, done = countChunks(a)
      if done < total then rednet.send(sender, { type = "area", area = a, proto = PROTO }, AREA_PROTOCOL) end
    end
  elseif msg.type == "area" and msg.proto == PROTO and type(msg.area) == "table" and msg.area.id and type(msg.area.chunks) == "table" then
    local a = areas[msg.area.id]
    if a then
      if mergeArea(a, msg.area) then dirty = true end
      -- a turtle that missed an edit (it was off) gets the new outline
      if (msg.area.gv or 0) < (a.gv or 0) then rednet.send(sender, { type = "area", area = a, proto = PROTO }, AREA_PROTOCOL) end
    else
      areas[msg.area.id] = msg.area
      dirty = true
    end
  end
end

local function checkOffline()
  local now = os.epoch("utc")
  for _, entry in pairs(turtles) do
    local offline = isOffline(entry, now)
    if offline and not entry.wasOffline then ring("alarm") end
    entry.wasOffline = offline
  end
end

------------------------------------------------------------------ main loop
loadData()
math.randomseed(os.epoch("utc"))
rednet.broadcast({ type = "areaRequest" }, AREA_PROTOCOL) -- learn areas from running turtles (they answer with their PROTO)
redraw()

local function mainLoop()
  local timer = os.startTimer(1)
  while true do
    local event, a, b, d = os.pullEvent()
    if event == "rednet_message" and d == PROTOCOL and type(b) == "table" and b.label then
      onStatus(a, b)
      redraw()
    elseif event == "rednet_message" and d == AREA_PROTOCOL and type(b) == "table" then
      onArea(a, b)
    elseif event == "rednet_message" and d == UPDATE_PROTOCOL and type(b) == "table" then
      onUpdateMessage(a, b)
    elseif event == "rednet_message" and d == LOAD_PROTOCOL and type(b) == "table" and b.type == "keeper" then
      keeperInfo = b
      keeperInfo.seen = os.epoch("utc")
      if view.name == "keeper" then redraw() end
    elseif event == "timer" and a == timer then
      checkOffline()
      offerUpdate(os.epoch("utc"))
      if dirty then saveData() end
      redraw()
      timer = os.startTimer(1)
    elseif event == "minerhub_redraw" then
      redraw()
    elseif event == "minerhub_autoupdate" then
      installHubUpdate()
    elseif event == "monitor_touch" or (event == "mouse_click" and not monitor) then
      click(b, d)
      redraw()
    elseif event == "char" and view.name == "edit" then
      if #view.newName < MAX_NAME then view.newName = view.newName .. a end
      redraw()
    elseif event == "key" then
      key(a)
      redraw()
    elseif event == "monitor_resize" or event == "term_resize" then
      redraw()
    end
  end
end

-- Looks for new versions on GitHub (minerupdate). Runs beside the main
-- loop, so downloads do not hold up the hub.
local function updateLoop()
  if not U then
    while true do os.pullEvent("minerhub_never") end
  end
  local wait = 10
  while true do
    local timer = os.startTimer(wait)
    while true do
      local event, id = os.pullEvent()
      if (event == "timer" and id == timer) or event == "minerhub_check" then break end
    end
    updateInfo.busy = true
    os.queueEvent("minerhub_redraw")
    local ok, err = pcall(checkForUpdate)
    updateInfo.busy = false
    updateInfo.checked, updateInfo.error = os.epoch("utc"), (not ok) and tostring(err) or nil
    os.queueEvent("minerhub_redraw")
    if ok and AUTO_UPDATE and cachedNewer() then os.queueEvent("minerhub_autoupdate") end
    wait = UPDATE_CHECK_MINUTES * 60
  end
end

parallel.waitForAny(mainLoop, updateLoop)
