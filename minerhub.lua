--[[
  minerhub.lua  -  control centre for gpsminer turtles

  Shows all gpsminer turtles and their areas on a monitor, with a map of
  every area, and lets you control them.

  SETUP
    * A computer with a wireless or ender modem. A monitor next to it is
      recommended (an advanced monitor gives colours and touch buttons).
    * Optional: a speaker next to the computer. It rings when a turtle needs
      help or goes offline, and chimes when a turtle has finished.
    * Run "minerhub". It adds itself to the startup (/startup/minerhub.lua),
      so it starts again after a restart (AUTOSTART). If you have your own
      startup.lua, add  shell.run("minerhub")  to it instead.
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

  SEVERAL HUBS, POCKET COMPUTER
    Any number of hubs can run at the same time; each shows everything.
    On a small screen (an advanced pocket computer with a wireless or ender
    modem upgrade) the hub uses a compact layout: scroll the turtle list
    with the mouse wheel, [down v]/[^ up] or Page Up/Down. If two hubs make
    the same area bigger at the same moment, both changes are kept.
    Fuel: the cards show fuel (with the fuel items it carries) and about
    how much work time it lasts; [More] -> [Fuel] shows the fuel use per hour
    and the fuel chests (a chest that several turtles share counts once).
    [Find] (a turtle's settings, finished cards) shows where a turtle is
    from where you stand (GPS): distance, directions, a small radar map and,
    once you walk a few steps, which way to turn.

  UPDATES
    With minerupdate installed and set up (see minerupdate.lua), the hub
    checks GitHub every UPDATE_CHECK_MINUTES. A new version shows up as
    [Update vN]: press it twice and the hub updates itself, restarts, and
    then updates the other hubs, the turtles and the chunkkeeper over the
    modem.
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
local AUTOSTART     = true        -- start minerhub again after a restart (/startup/minerhub.lua)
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
local updateInfo = { lastOffer = 0, lastHello = 0, failed = {} } -- newest, checked, error, busy
local otherHubs = {} -- id -> { version, label, seen }: other minerhubs (they update each other)
-- Cards of finished turtles removed with [x]: id -> time. A finished turtle
-- that still announces itself (or another hub) does not bring the card back.
local removed = {}
-- Find page: where this computer is (GPS), and which way the player walks
-- (a pocket computer cannot know where the player looks, only where he goes)
local finder = {} -- pos {x,y,z}, at, err, anchor {x,z}, heading (deg, 0 = north), headingAt
local view -- declared here so openFind can set it (assigned below)
local function openFind(id)
  view = { name = "find", id = id }
  os.queueEvent("minerhub_find") -- wakes the GPS loop
end
local areas   = {} -- area id -> area (same format as in gpsminer)
local dirty   = false
local keeperInfo -- last message of the chunkkeeper program
view    = { name = "main" } -- main / turtle / areas / area / join
local buttons, focusKey = {}, nil
local confirm = {} -- button key -> time until a second press counts
-- Small screens (pocket computer: 26 wide) get a compact layout.
local COMPACT_BELOW = 40
local compact = false
local mainScroll = 0 -- first turtle shown in the compact list

------------------------------------------------------------------ storage
local function loadData()
  if not fs.exists(DATA_FILE) then return end
  local f = fs.open(DATA_FILE, "r")
  local data = textutils.unserialize(f.readAll())
  f.close()
  if type(data) == "table" and type(data.areas) == "table" then areas = data.areas end
  if type(data) == "table" and type(data.removed) == "table" then
    local cutoff = os.epoch("utc") - 30 * 86400000
    for id, t in pairs(data.removed) do
      if type(t) == "number" and t > cutoff then removed[id] = t end
    end
  end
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
  f.write(textutils.serialize({ areas = areas, parked = parked, removed = removed }))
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

local DX = { [0] = 0, 1, 0, -1 }
local DZ = { [0] = -1, 0, 1, 0 }

local function inFootprint(o, x, z)
  return x >= o.x1 and x <= o.x2 and z >= o.z1 and z <= o.z2
end

-- the home column and the chest cells around a home (as in gpsminer)
local function homeCells(h)
  local back, left, right = (h.facing + 2) % 4, (h.facing + 3) % 4, (h.facing + 1) % 4
  return { { x = h.x, z = h.z }, { x = h.x + DX[back], z = h.z + DZ[back] },
    { x = h.x + DX[left], z = h.z + DZ[left] }, { x = h.x + DX[right], z = h.z + DZ[right] } }
end

-- The part of chunk cx,cz inside outline o, as text ("" if none).
local function chunkPart(o, cx, cz)
  local x1, x2 = math.max(o.x1, cx * 16), math.min(o.x2, cx * 16 + 15)
  local z1, z2 = math.max(o.z1, cz * 16), math.min(o.z2, cz * 16 + 15)
  if x1 > x2 or z1 > z2 then return "" end
  return x1 .. ":" .. x2 .. ":" .. z1 .. ":" .. z2
end

-- A newer outline (area edited, gv higher) is taken over with its new chunks.
-- Edited at the same time by two hubs (neither outline contains the other):
-- the box around both, so no chunk ever leaves the area. Chunks whose part
-- changed are dug again. Same rules as in gpsminer.
local function adoptGeometry(mine, other)
  if (other.gv or 0) <= (mine.gv or 0) then return false end
  if type(other.x1) ~= "number" or type(other.x2) ~= "number" or type(other.z1) ~= "number" or type(other.z2) ~= "number" then return false end
  local target, gv
  if other.x1 <= mine.x1 and other.x2 >= mine.x2 and other.z1 <= mine.z1 and other.z2 >= mine.z2 then
    target, gv = other, other.gv
  else
    target = { x1 = math.min(mine.x1, other.x1), x2 = math.max(mine.x2, other.x2),
      z1 = math.min(mine.z1, other.z1), z2 = math.max(mine.z2, other.z2) }
    gv = math.max(mine.gv or 0, other.gv) + 1
  end
  for _, h in pairs(mine.homes or {}) do
    for _, cell in ipairs(homeCells(h)) do
      if inFootprint(target, cell.x, cell.z) then return false end
    end
  end
  local old = { x1 = mine.x1, x2 = mine.x2, z1 = mine.z1, z2 = mine.z2 }
  mine.gv, mine.name = gv, other.name or mine.name
  mine.x1, mine.z1, mine.x2, mine.z2 = target.x1, target.z1, target.x2, target.z2
  for cx = math.floor(target.x1 / 16), math.floor(target.x2 / 16) do
    for cz = math.floor(target.z1 / 16), math.floor(target.z2 / 16) do
      local key = cx .. "," .. cz
      local rec, theirs = mine.chunks[key], other.chunks and other.chunks[key]
      local basis = old
      if not rec and theirs then
        rec, basis = {}, other
        for k, v in pairs(theirs) do rec[k] = v end
        mine.chunks[key] = rec
      end
      if not rec then
        mine.chunks[key] = { s = "free", v = 0, g = gv }
      elseif chunkPart(target, cx, cz) ~= chunkPart(basis, cx, cz) then
        mine.chunks[key] = { s = "free", v = (rec.v or 0) + 1, g = gv }
      end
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

-- Short time: 45m, 2h40, 12h, 3d
local function hm(seconds)
  local m = math.floor(seconds / 60)
  if m < 60 then return m .. "m" end
  local h = math.floor(m / 60)
  if h < 10 then return ("%dh%02d"):format(h, m % 60) end
  if h < 100 then return h .. "h" end
  return math.floor(h / 24) .. "d"
end

-- Fuel in the turtle and as items in it (fuel slot, mined fuel).
local function fuelTotal(msg)
  if type(msg.fuel) ~= "number" then return nil end
  return msg.fuel + (msg.fuelItems or 0)
end

-- Seconds of work left with that fuel (nil while the use is not measured).
local function fuelLeft(msg)
  local total = fuelTotal(msg)
  if not total or not msg.fuelRate or msg.fuelRate <= 0 then return nil end
  return total / msg.fuelRate * 3600
end

local function fuelText(msg)
  local total = fuelTotal(msg)
  if not total then return "Fuel " .. tostring(msg.fuel) end
  local left = fuelLeft(msg)
  return "Fuel " .. short(total) .. (left and (" ~" .. hm(left)) or "")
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

-- Text that does not fit scrolls: it stands still for 2 seconds, then moves
-- 4 characters per second and starts again. Text that fits stays as it is.
local SCROLL_STEP = 0.25
local scrolling = false -- something scrolls on the screen (faster redraws)
local function marquee(text, width)
  if #text <= width then return fit(text, width) end
  scrolling = true
  local loop = text .. "   "
  local pause = 8 -- steps of SCROLL_STEP
  local phase = math.floor(os.clock() / SCROLL_STEP) % (#loop + pause)
  local offset = math.max(0, phase - pause)
  return (loop .. loop):sub(offset + 1, offset + width)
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

-- Buttons in a row that wraps at the screen edge. Returns the next free row.
local function flow(x0, y, w, list)
  local x = x0
  for _, b in ipairs(list) do
    local label = (confirm[b[2]] and os.epoch("utc") < confirm[b[2]]) and "[Sure? Again]" or b[1]
    if x > x0 and x + #label - 1 > w then x, y = x0, y + 1 end
    x = button(x, y, b[1], b[2], b[3], b[4])
  end
  return y + 1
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
-- The card of a fuel courier (fuelcourier.lua): full (8 rows) or small (4).
local function drawCourierCard(x, y, w, id, now, small)
  local entry = turtles[id]
  local msg = entry.msg
  local offline = isOffline(entry, now)
  local function line(row, s, fg, bg) text(x, y + row, fit(s, w), fg, bg) end
  local titleBg = c(colours.cyan, colours.grey)
  if msg.alert and not offline then titleBg = c(colours.red, colours.grey) end
  local title = " " .. msg.label .. (msg.label:lower():find("courier") and "" or " (courier)")
  if (msg.version or 0) ~= VERSION then title = title .. " v" .. tostring(msg.version or 0) end
  line(0, title, colours.white, titleBg)
  local xKey = "x" .. id
  local confirming = confirm[xKey] and os.epoch("utc") < confirm[xKey]
  button(x + w - (confirming and 13 or 3), y, "[x]", xKey, titleBg, twice(xKey, function()
    turtles[id] = nil
    dirty = true
  end))
  local statusText = offline and ("OFFLINE %s (%s)"):format(duration(now - entry.seen), msg.status) or msg.status
  text(x, y + 1, marquee(statusText, w), statusColour(msg, offline))
  local cargoName = msg.cargoName and msg.cargoName:gsub("^minecraft:", ""):gsub("_", " ") or "fuel"
  local stops = type(msg.plan) == "table" and msg.plan or {}
  local nextText = #stops > 0 and ("Next: %d %d %d%s"):format(stops[1].x, stops[1].y, stops[1].z,
    #stops > 1 and (" +" .. (#stops - 1)) or "") or "No delivery planned"
  local function buttonsAt(row)
    if offline then return end
    if entry.request and entry.request ~= msg.hold or entry.action then
      line(row, "Sending command ...", c(colours.yellow, colours.lightGrey))
      return
    end
    local bx = x
    if (msg.hold or "run") ~= "run" then
      bx = button(bx, y + row, "[Go on]", "run" .. id, c(colours.green, colours.grey), function() sendHold(id, "run") end)
    else
      bx = button(bx, y + row, "[Pause]", "pause" .. id, c(colours.orange, colours.grey), function() sendHold(id, "pause") end)
    end
    if msg.hold ~= "home" and not small then
      bx = button(bx, y + row, "[Home]", "home" .. id, c(colours.purple, colours.grey), function() sendHold(id, "home") end)
    end
    button(bx, y + row, "[Deliver]", "deliver" .. id, c(colours.green, colours.grey), function() sendAction(id, "deliver") end)
  end
  if small then
    line(2, ("Cargo %d  Trips %d"):format(msg.cargo or 0, msg.trips or 0))
    line(3, "")
    buttonsAt(3)
    return
  end
  line(2, (msg.cargo or 0) > 0 and ("Cargo %d %s"):format(msg.cargo, cargoName) or "Cargo empty")
  line(3, spread("Fuel " .. short(msg.fuel), ("Trips %d"):format(msg.trips or 0), w))
  line(4, ("Delivered %s fuel"):format(short(msg.delivered or 0)))
  line(5, nextText, #stops > 0 and c(colours.lime, colours.white) or c(colours.lightGrey, colours.lightGrey))
  text(x, y + 6, marquee(msg.reply and ("> " .. msg.reply) or "", w), c(colours.lightGrey, colours.lightGrey))
  line(7, "")
  buttonsAt(7)
end

local function drawCard(x, y, w, id, now)
  if turtles[id].msg.role == "courier" then return drawCourierCard(x, y, w, id, now, false) end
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
    if isParked(entry) then removed[id] = os.epoch("utc") end
    turtles[id] = nil
    dirty = true
  end))

  local statusText = msg.status
  if msg.finishing then statusText = statusText .. " (finishing chunk)" end
  if offline then statusText = ("OFFLINE %s (%s)"):format(duration(ago * 1000), msg.status) end
  if msg.proto ~= PROTO and not offline then statusText = "OTHER VERSION - update it: " .. msg.status end
  text(x, y + 1, marquee(statusText, w), (msg.proto ~= PROTO and not offline) and c(colours.yellow, colours.white) or statusColour(msg, offline))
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
  local left = fuelLeft(msg)
  if left and left < 1800 then fuelLow = true end
  line(4, spread(fuelText(msg), ("T%d Inv %d"):format(msg.torches or 0, msg.slots or 0), w),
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
    if msg.x then button(x + w - 6, y + 7, "[Find]", "find" .. id, c(colours.cyan, colours.grey), function() openFind(id) end) end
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

-- Compact card (4 rows) for small screens.
local CARD_HEIGHT_SMALL = 4
local function drawCardSmall(x, y, w, id, now)
  if turtles[id].msg.role == "courier" then return drawCourierCard(x, y, w, id, now, true) end
  local entry = turtles[id]
  local msg = entry.msg
  local ago = (now - entry.seen) / 1000
  local offline = isOffline(entry, now)
  local function line(row, s, fg, bg) text(x, y + row, fit(s, w), fg, bg) end
  local titleBg = c(colours.blue, colours.grey)
  if msg.alert and not offline then titleBg = c(colours.red, colours.grey) end
  local title = " " .. msg.label
  if (msg.version or 0) ~= VERSION then title = title .. " v" .. tostring(msg.version or 0) end
  local right = msg.chunks and ("%d/%d "):format(msg.chunksDone or 0, msg.chunks) or ""
  line(0, spread(title, right .. "   ", w), colours.white, titleBg)
  local xKey = "x" .. id
  local confirming = confirm[xKey] and os.epoch("utc") < confirm[xKey]
  button(x + w - (confirming and 13 or 3), y, "[x]", xKey, titleBg, twice(xKey, function()
    if isParked(entry) then removed[id] = os.epoch("utc") end
    turtles[id] = nil
    dirty = true
  end))
  local statusText = msg.status
  if offline then statusText = ("OFFLINE %s"):format(duration(ago * 1000)) end
  if msg.proto ~= PROTO and not offline then statusText = "OTHER VERSION: " .. msg.status end
  text(x, y + 1, marquee(statusText, w), (msg.proto ~= PROTO and not offline) and c(colours.yellow, colours.white) or statusColour(msg, offline))
  line(2, "")
  line(3, "")
  if msg.phase == "idle" then
    line(2, "No job  Fuel " .. short(msg.fuel), c(colours.lightGrey, colours.lightGrey))
    if not offline then
      button(x, y + 3, "[Join area]", "join" .. id, c(colours.green, colours.grey), function() view = { name = "join", id = id } end)
    end
    return
  end
  if msg.phase == "done" or msg.phase == "left" then
    line(2, "Area " .. (msg.areaName or "?"))
    if msg.x then button(x + w - 6, y + 2, "[Find]", "find" .. id, c(colours.cyan, colours.grey), function() openFind(id) end) end
    local where = "Position unknown"
    if msg.x then
      local dirs = { [0] = "N", "E", "S", "W" }
      where = ("At %d %d %d %s"):format(msg.x, msg.y, msg.z, msg.facing and dirs[msg.facing] or "")
    end
    line(3, where, c(colours.lightBlue, colours.white))
    return
  end
  local fuelLow = type(msg.fuel) == "number" and msg.fuel < 500
  local left = fuelLeft(msg)
  if left and left < 1800 then fuelLow = true end
  line(2, spread(fuelText(msg), ("Inv %d"):format(msg.slots or 0), w),
    fuelLow and c(colours.red, colours.white) or colours.white)
  if (entry.request and entry.request ~= msg.hold) or entry.action then
    line(3, "Sending command ...", c(colours.yellow, colours.lightGrey))
    return
  end
  local hold = msg.hold or "run"
  local list = {}
  if hold ~= "run" then list[#list + 1] = { "[Go on]", "run" .. id, c(colours.green, colours.grey), function() sendHold(id, "run") end } end
  if hold == "run" then list[#list + 1] = { "[Pause]", "pause" .. id, c(colours.orange, colours.grey), function() sendHold(id, "pause") end } end
  if hold ~= "home" then list[#list + 1] = { "[Home]", "home" .. id, c(colours.purple, colours.grey), function() sendHold(id, "home") end } end
  list[#list + 1] = { "[More]", "more" .. id, c(colours.grey, colours.grey), function()
    view = { name = "turtle", id = id, junk = msg.junk == true, chests = msg.chests or 1 }
  end }
  local bx = x
  for _, b in ipairs(list) do bx = button(bx, y + 3, b[1], b[2], b[3], b[4]) end
end

local function drawMainSmall(w, h, now, ids, online)
  text(1, 1, fit(" Hub", w), colours.white, c(colours.grey, colours.grey))
  local bx = button(6, 1, "[Areas]", "areas", c(colours.blue, colours.grey), function() view = { name = "areas" } end)
  bx = button(bx, 1, "[Kp]", "keeper", c(colours.blue, colours.grey), function() view = { name = "keeper" } end)
  local newer = U and U.cachedManifest()
  if newer and newer.version > VERSION then
    button(bx, 1, ("[Upd v%d]"):format(newer.version), "update", c(colours.green, colours.grey), function() view = { name = "update" } end)
  else
    button(bx, 1, ("[v%d]"):format(VERSION), "update", c(colours.grey, colours.grey), function() view = { name = "update" } end)
  end
  local info = ("%d/%d online"):format(online, #ids)
  if keeperInfo then
    info = info .. (keeperOnline(now) and ("  Keeper %d/%d"):format(keeperInfo.loaded or 0, keeperInfo.max or 0) or "  Keeper OFFLINE")
  end
  text(1, 2, fit(info, w), (keeperInfo and not keeperOnline(now)) and c(colours.red, colours.white) or c(colours.lightGrey, colours.lightGrey))
  if #ids == 0 then
    text(1, 4, "Waiting for turtles ...")
    text(1, 6, fit("Start 'gpsminer' on a", w), c(colours.lightGrey, colours.lightGrey))
    text(1, 7, fit("turtle with a modem.", w), c(colours.lightGrey, colours.lightGrey))
    return
  end
  local fits = math.max(1, math.floor((h - 3) / (CARD_HEIGHT_SMALL + 1)))
  mainScroll = math.max(0, math.min(mainScroll, #ids - fits))
  for i = 1, fits do
    local id = ids[mainScroll + i]
    if not id then break end
    drawCardSmall(1, 3 + (i - 1) * (CARD_HEIGHT_SMALL + 1), w, id, now)
  end
  if #ids > fits then
    local last = math.min(#ids, mainScroll + fits)
    local x = 1
    if mainScroll > 0 then x = button(x, h, "[^ up]", "scrollup", c(colours.grey, colours.grey), function() mainScroll = math.max(0, mainScroll - fits) end) end
    text(x, h, ("%d-%d of %d"):format(mainScroll + 1, last, #ids), c(colours.lightGrey, colours.lightGrey))
    if last < #ids then
      local label = "[down v]"
      button(w - #label + 1, h, label, "scrolldown", c(colours.grey, colours.grey), function() mainScroll = mainScroll + fits end)
    end
  end
end

local function drawMain(w, h, now)
  local ids = sortedTurtles()
  local online = 0
  for _, id in ipairs(ids) do
    if not isOffline(turtles[id], now) and turtles[id].msg.phase ~= "done" then online = online + 1 end
  end
  if compact then return drawMainSmall(w, h, now, ids, online) end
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
-- The fuel chests the turtles reported, by position (several turtles can
-- share one): the newest content, who uses it and their fuel use together.
local function fuelChests(now)
  local chests = {}
  for id, e in pairs(turtles) do
    for _, ch in ipairs(type(e.msg.fuelChests) == "table" and e.msg.fuelChests or {}) do
      if type(ch.x) == "number" and type(ch.fuel) == "number" then
        local key = ch.x .. "," .. ch.y .. "," .. ch.z
        local info = chests[key]
        if not info then
          info = { x = ch.x, y = ch.y, z = ch.z, users = {}, rate = 0 }
          chests[key] = info
        end
        if not info.at or (ch.at or 0) > info.at then info.fuel, info.at = ch.fuel, ch.at or 0 end
        if not isParked(e) and not isOffline(e, now) then
          info.users[#info.users + 1] = id
          info.rate = info.rate + (e.msg.fuelRate or 0)
        end
      end
    end
  end
  return chests
end

local function drawFuel(w, h, now)
  local entry = turtles[view.id]
  if not entry then view = { name = "main" } return end
  local msg = entry.msg
  header(w, msg.label .. " - fuel", true)
  local x0 = compact and 1 or 2
  local col = compact and 15 or 18
  local function row(y, label, value, fg)
    text(x0, y, label)
    text(col, y, fit(value, w - col + 1), fg)
  end
  local total = fuelTotal(msg)
  row(3, "In the turtle", thousands(msg.fuel or 0))
  row(4, "As items", thousands(msg.fuelItems or 0), c(colours.lightGrey, colours.lightGrey))
  row(5, "Together", total and thousands(total) or "?")
  if msg.fuelRate then
    row(6, compact and "Use per hour" or "Use per hour", short(math.floor(msg.fuelRate + 0.5)) .. (compact and "" or " (while working)"))
  else
    row(6, "Use per hour", "measuring ...", c(colours.lightGrey, colours.lightGrey))
  end
  local left = fuelLeft(msg)
  row(7, "Lasts", left and ("~" .. hm(left) .. " of work") or "-", left and left < 1800 and c(colours.red, colours.white) or colours.white)
  -- the fuel chests at its home, shared ones counted once
  local all = fuelChests(now)
  local share, y = 0, 9
  text(x0, y, compact and "Fuel chests (last visit):" or "Fuel chests (seen at its last visit home):")
  y = y + 1
  local mine = type(msg.fuelChests) == "table" and msg.fuelChests or {}
  if #mine == 0 then
    text(x0, y, "none seen yet", c(colours.lightGrey, colours.lightGrey))
  end
  for _, ch in ipairs(mine) do
    local info = all[ch.x .. "," .. ch.y .. "," .. ch.z]
    if info and y + 1 <= h - 2 then
      local users = math.max(1, #info.users)
      local lasts = info.rate > 0 and ("~" .. hm(info.fuel / info.rate * 3600)) or "-"
      if msg.fuelRate and info.rate > 0 then share = share + info.fuel * msg.fuelRate / info.rate
      elseif info.rate == 0 then share = share + info.fuel / users end
      text(x0, y, fit(("%d %d %d: %s fuel"):format(info.x, info.y, info.z, info.fuel > 0 and short(info.fuel) or "empty"), w - x0),
        info.fuel == 0 and c(colours.red, colours.white) or colours.white)
      local coming = false
      for _, e in pairs(turtles) do
        if e.msg.role == "courier" and type(e.msg.plan) == "table" then
          for _, stop in ipairs(e.msg.plan) do
            if stop.x == info.x and stop.y == info.y and stop.z == info.z then coming = true end
          end
        end
      end
      text(x0 + 1, y + 1, fit(coming and "the courier is on its way" or (compact and "%d turtle%s %s, %s ago" or "%d turtle%s, %s, seen %s ago"):format(users, users > 1 and "s" or "", lasts, hm((now - info.at) / 1000)), w - x0 - 1),
        coming and c(colours.lime, colours.white) or c(colours.lightGrey, colours.lightGrey))
      y = y + 2
    end
  end
  if total and msg.fuelRate and #mine > 0 then
    local with = (total + share) / msg.fuelRate * 3600
    text(x0, h, fit(((compact and "With chests: ~%s" or "With its share of the chests: ~%s")):format(hm(with)), w - x0), c(colours.lime, colours.white))
  end
end

local function drawTurtle(w, h, now)
  local id = view.id
  local entry = turtles[id]
  if not entry then view = { name = "main" } return drawMain(w, h, now) end
  local msg = entry.msg
  header(w, msg.label .. " - settings", true)
  local y = 3
  text(2, y, fit((compact and "%s, chunk %s" or "Area %s, chunk %s"):format(msg.areaName or "-", msg.chunk or "-"), w - 2))
  y = y + 1
  if msg.x then
    text(2, y, ("At %d %d %d"):format(msg.x, msg.y, msg.z))
    button(compact and w - 6 or 30, y, "[Find]", "find", c(colours.cyan, colours.grey), function() openFind(id) end)
    y = y + 1
  end
  if msg.home then text(2, y, ("Home %d %d %d"):format(msg.home.x, msg.home.y, msg.home.z)) y = y + 1 end
  if fuelTotal(msg) then
    text(2, y, fit(fuelText(msg) .. (msg.fuelRate and (", " .. short(math.floor(msg.fuelRate + 0.5)) .. "/h") or ""), w - 2))
    y = y + 1
  end
  y = y + 1

  local col = compact and 15 or 19
  text(2, y, fit(compact and "Drop junk" or "Throw away junk", col - 2))
  button(col, y, view.junk and "[ ON  ]" or "[ OFF ]", "junk", view.junk and c(colours.green, colours.lightGrey) or c(colours.grey, colours.grey),
    function() view.junk = not view.junk end)
  y = y + 1
  text(2, y, fit(compact and "Chests" or "Storage chests", col - 2))
  local bx = button(col, y, "[-]", "chests-", c(colours.grey, colours.grey), function() view.chests = math.max(1, view.chests - 1) end)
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
  local bx2 = button(2, y, "[Junk list]", "junklist", c(colours.brown, colours.grey), function()
    local list = {}
    for i, name in ipairs(msg.junkList or {}) do list[i] = name end
    view = { name = "junk", id = id, list = list, page = 1 }
  end)
  button(bx2, y, "[Fuel]", "fuel", c(colours.brown, colours.grey), function() view = { name = "fuel", id = id } end)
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
    text(2, y, marquee("Turtle: " .. msg.reply, w - 2))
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
    button(w - 6, y, "[Map]", "map" .. aid, c(colours.blue, colours.grey), function() view = { name = "area", id = aid } end)
    if compact then
      if y + 2 > h then break end
      text(1, y, fit(a.name, w - 8))
      text(1, y + 1, fit(("%d/%d chunks, %d turtle(s)"):format(done, total, workers), w), c(colours.lightGrey, colours.lightGrey))
      text(1, y + 2, fit(("x %d..%d z %d..%d"):format(a.x1, a.x2, a.z1, a.z2), w), c(colours.lightGrey, colours.lightGrey))
      y = y + 4
    else
      text(2, y, fit(("%s  %d/%d chunks, %d turtle(s)"):format(a.name, done, total, workers), w - 9))
      text(2, y + 1, fit(("x %d..%d  z %d..%d  from y %d"):format(a.x1, a.x2, a.z1, a.z2, a.floor), w - 2),
        c(colours.lightGrey, colours.lightGrey))
      y = y + 3
    end
  end
end

local PALETTE = { colours.orange, colours.magenta, colours.lightBlue, colours.yellow, colours.pink,
  colours.cyan, colours.purple, colours.brown, colours.red, colours.blue }

local function drawArea(w, h, now)
  local a = areas[view.id]
  if not a then view = { name = "areas" } return drawAreas(w, h, now) end
  local total, done = countChunks(a)
  header(w, (compact and "%s %d/%d" or "%s  %d/%d chunks done"):format(fit(a.name, compact and 12 or 40), done, total), true)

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
  local maxRows = h - (compact and 10 or 8)
  local loading = ""
  if keeperInfo and keeperOnline(now) then
    loading = " Loaded: only what turtles need."
    for _, id in ipairs(keeperInfo.whole or {}) do
      if id == view.id then loading = " Loaded: whole area." end
    end
  end
  if compact then loading = loading:gsub(" Loaded: only what turtles need%.", " Loaded: needed"):gsub(" Loaded: whole area%.", " Loaded: all") end
  text(2, 2, fit((compact and "N up " or "North is up. ") .. (cell == 1 and "" or (compact and "##done ..free" or "## done  .. free.")) .. loading, w - 2), c(colours.lightGrey, colours.lightGrey))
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
  if nz > maxRows then text(2, 3 + maxRows, fit("(map cut off - bigger screen needed)", w - 2), c(colours.yellow, colours.white)) end

  -- legend
  local y = 4 + math.min(nz, maxRows) - (compact and 1 or 0)
  local lx = 2
  for _, o in ipairs(owners) do
    local entry = turtles[o]
    local label = letters[o] .. "=" .. (entry and entry.msg.label or ("#" .. o))
    if entry and isOffline(entry, now) then label = label .. "(offline)" end
    if lx + #label > w then y = y + 1; lx = 2 end
    text(lx, y, label)
    lx = lx + #label + 2
  end
  y = y + (compact and 1 or 2)

  local members = {}
  for id, e in pairs(turtles) do if e.msg.areaId == view.id then members[#members + 1] = id end end
  local gap = compact and 0 or 1
  y = flow(compact and 1 or 2, y, w, {
    { "[Pause all]", "pauseall", c(colours.orange, colours.grey), function()
      for _, id in ipairs(members) do sendHold(id, "pause") end
    end },
    { "[Home all]", "homeall", c(colours.purple, colours.grey), function()
      for _, id in ipairs(members) do sendHold(id, "home") end
    end },
    { "[Go on all]", "runall", c(colours.green, colours.grey), function()
      for _, id in ipairs(members) do sendHold(id, "run") end
    end },
  }) + gap
  y = flow(compact and 1 or 2, y, w, {
    { compact and "[Free offline chunks]" or "[Free chunks of offline turtles]", "release", c(colours.red, colours.grey), twice("release", function()
      releaseOffline(a)
    end) },
    { "[Edit area]", "edit", c(colours.blue, colours.grey), function()
      view = { name = "edit", id = view.id, grow = { n = 0, e = 0, s = 0, w = 0 }, newName = a.name, side = 1 }
    end },
  }) + gap
  if y <= h then
    button(compact and 1 or 2, y, "[Forget area]", "forget", c(colours.grey, colours.grey), twice("forget", function()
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
  text(2, 2, fit(("Junk dropping is %s (change it under [More])."):format(msg.junk and "ON" or "OFF"), w - 2),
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
  text(2, y, compact and "Add a carried item:" or "Add an item the turtle carries:")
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
  button(2, h - 1, compact and "[Copy to whole area]" or "[Copy this list to all turtles of the area]", "jcopy", c(colours.blue, colours.grey), twice("jcopy", function()
    for otherId, other in pairs(turtles) do
      if other.msg.areaId and other.msg.areaId == msg.areaId then
        sendAction(otherId, "set", { values = { junkList = list } })
      end
    end
  end))
  if entry.action then
    text(2, h, "Sending to the turtle ...", c(colours.yellow, colours.white))
  elseif msg.reply then
    text(2, h, marquee("Turtle: " .. msg.reply, w - 2))
  end
end

local function drawKeeper(w, h, now)
  header(w, "Chunk keeper", true)
  local k = keeperInfo
  if not k then
    text(2, 3, "No chunk keeper found.")
    text(2, 5, fit("Run 'chunkkeeper' on a command computer with a", w - 2), c(colours.lightGrey, colours.lightGrey))
    text(2, 6, fit("wireless/ender modem to keep the areas loaded.", w - 2), c(colours.lightGrey, colours.lightGrey))
    return
  end
  local ago = math.floor((now - k.seen) / 1000)
  if keeperOnline(now) then
    text(2, 3, fit(("Online (last message %ds ago)"):format(ago), w - 2), c(colours.lime, colours.white))
  else
    text(2, 3, fit(("OFFLINE - no message for %s"):format(duration(now - k.seen)), w - 2), c(colours.red, colours.white))
    text(2, 4, fit("Turtles wait at chunk borders until it is back.", w - 2), c(colours.lightGrey, colours.lightGrey))
  end
  local loaded, max = k.loaded or 0, k.max or 0
  text(2, 5, fit(("Loaded chunks: %d of %d (soft limit)"):format(loaded, max), w - 2))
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
  if compact then
    text(1, 3, "Which area to join?")
    text(1, 4, "Turtle at its edge, facing", c(colours.lightGrey, colours.lightGrey))
    text(1, 5, "in, chest behind it.", c(colours.lightGrey, colours.lightGrey))
  else
    text(2, 3, "Which area should the turtle join?")
    text(2, 4, "It must stand at the edge of that area,", c(colours.lightGrey, colours.lightGrey))
    text(2, 5, "facing into it, with a chest behind it.", c(colours.lightGrey, colours.lightGrey))
  end
  local y = 7
  for _, aid in ipairs(sortedAreas()) do
    local a = areas[aid]
    local total, done = countChunks(a)
    if done < total and y <= h then
      button(compact and 1 or 2, y, fit(("[%s  %d/%d]"):format(a.name, done, total), w - 1), "joinarea" .. aid, c(colours.green, colours.grey), function()
        sendAction(view.id, "join", { area = a, proto = PROTO })
        view = { name = "main" }
      end)
      y = y + 2
    end
  end
  if y == 7 then text(2, y, "No unfinished area known yet.") end
  if entry.msg.reply then text(2, h, marquee("Turtle: " .. entry.msg.reply, w - 2)) end
end


------------------------------------------------------------------ edit an area
-- An area can be made bigger on every side without homes, and renamed. The
-- outline gets a new version (gv): the turtles take it over. Chunks at the
-- old edge that grow are dug again (from the floor up), so the new strip is
-- mined too.
local SIDES = { { "n", "North" }, { "e", "East" }, { "s", "South" }, { "w", "West" } }
local MAX_NAME = 20

local function grownOutline(a, grow)
  return { x1 = a.x1 - grow.w, x2 = a.x2 + grow.e, z1 = a.z1 - grow.n, z2 = a.z2 + grow.s }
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
  -- unique per hub: two hubs editing at the same time never get the same gv
  local gv = (math.floor((a.gv or 0) / 65536) + 1) * 65536 + os.getComputerID() % 65536
  a.gv, a.name = gv, name
  a.x1, a.x2, a.z1, a.z2 = o.x1, o.x2, o.z1, o.z2
  for _, key in ipairs(new) do a.chunks[key] = { s = "free", v = 0, g = gv } end
  for _, key in ipairs(again) do a.chunks[key] = { s = "free", v = (a.chunks[key].v or 0) + 1, g = gv } end
  rednet.broadcast({ type = "area", area = a, proto = PROTO }, AREA_PROTOCOL)
  dirty = true
  return true
end

-- Writes a text over several rows (word wrap). Returns the next free row.
local function wrapText(x, y, s, w, fg, lastRow)
  local width = w - x + 1
  local line = ""
  for word in s:gmatch("%S+") do
    if line ~= "" and #line + 1 + #word > width then
      if y > lastRow then return y end
      text(x, y, fit(line, width), fg)
      y, line = y + 1, word
    else
      line = line == "" and word or (line .. " " .. word)
    end
  end
  if line ~= "" and y <= lastRow then text(x, y, fit(line, width), fg) y = y + 1 end
  return y
end

-- One "make bigger" row for side k: [-16][-1] n [+1][+16], or "home side".
local function growRow(x, y, k, grow)
  local test = { n = grow.n, e = grow.e, s = grow.s, w = grow.w }
  test[k] = test[k] + 1
  local blocked = false
  for _, p in ipairs((planEdit(view.id, test))) do
    if p:find("^covers the home") then blocked = true end
  end
  local bx = button(x, y, "[-16]", "e-16" .. k, c(colours.grey, colours.grey), function() grow[k] = math.max(0, grow[k] - 16) end)
  bx = button(bx, y, "[-1]", "e-1" .. k, c(colours.grey, colours.grey), function() grow[k] = math.max(0, grow[k] - 1) end)
  text(bx, y, ("%4d"):format(grow[k]), grow[k] > 0 and c(colours.yellow, colours.white) or colours.white)
  bx = bx + 5
  if blocked and grow[k] == 0 then
    text(bx, y, "home side", c(colours.lightGrey, colours.lightGrey))
  else
    bx = button(bx, y, "[+1]", "e+1" .. k, c(colours.grey, colours.grey), function() grow[k] = grow[k] + 1 end)
    button(bx, y, "[+16]", "e+16" .. k, c(colours.grey, colours.grey), function() grow[k] = grow[k] + 16 end)
  end
end

local function drawEdit(w, h, now)
  local a = areas[view.id]
  if not a then view = { name = "areas" } return end
  local grow = view.grow
  view.side = view.side or 1
  local x0 = compact and 1 or 2
  header(w, (compact and "Edit: " or "Edit area: ") .. a.name, true)
  local total = countChunks(a)
  local y
  if compact then
    text(1, 3, fit(("Now x %d..%d z %d..%d"):format(a.x1, a.x2, a.z1, a.z2), w))
    text(1, 4, fit(("%d x %d blocks, %d chunks"):format(a.x2 - a.x1 + 1, a.z2 - a.z1 + 1, total), w), c(colours.lightGrey, colours.lightGrey))
    text(1, 5, fit("Name: " .. view.newName .. "_", w), c(colours.yellow, colours.white))
    text(1, 6, "(type it on the keyboard)", c(colours.lightGrey, colours.lightGrey))
    -- one side at a time
    local side = SIDES[view.side]
    local bx = button(1, 8, "[<]", "eprev", c(colours.grey, colours.grey), function() view.side = (view.side - 2) % 4 + 1 end)
    text(bx, 8, ("%-5s bigger by"):format(side[2]))
    button(w - 2, 8, "[>]", "enext", c(colours.grey, colours.grey), function() view.side = view.side % 4 + 1 end)
    growRow(1, 9, side[1], grow)
    text(1, 10, fit(("N+%d E+%d S+%d W+%d"):format(grow.n, grow.e, grow.s, grow.w), w), c(colours.lightGrey, colours.lightGrey))
    y = 12
  else
    text(2, 3, fit(("Now: x %d..%d  z %d..%d  (%d x %d blocks, %d chunks)"):format(a.x1, a.x2, a.z1, a.z2,
      a.x2 - a.x1 + 1, a.z2 - a.z1 + 1, total), w - 2))
    text(2, 4, "Name: " .. view.newName .. "_", c(colours.yellow, colours.white))
    text(2, 5, "(type the name on the hub computer's keyboard)", c(colours.lightGrey, colours.lightGrey))
    text(2, 7, "Make bigger (blocks) on the side:")
    y = 8
    for _, side in ipairs(SIDES) do
      text(2, y, fit(side[2], 7))
      growRow(10, y, side[1], grow)
      y = y + 1
    end
    y = y + 1
  end
  local problems, o, new, again = planEdit(view.id, grow)
  local nameChanged = view.newName ~= a.name and view.newName ~= ""
  local grown = #new > 0 or #again > 0 or o.x1 ~= a.x1 or o.x2 ~= a.x2 or o.z1 ~= a.z1 or o.z2 ~= a.z2
  if grown then
    if compact then
      text(1, y, fit(("New x %d..%d z %d..%d"):format(o.x1, o.x2, o.z1, o.z2), w))
      text(1, y + 1, fit(("%d new, %d edge dug again"):format(#new, #again), w), c(colours.lightGrey, colours.lightGrey))
    else
      text(2, y, fit(("New: x %d..%d  z %d..%d  (%d x %d blocks)"):format(o.x1, o.x2, o.z1, o.z2, o.x2 - o.x1 + 1, o.z2 - o.z1 + 1), w - 2))
      text(2, y + 1, fit(("%d new chunk(s), %d edge chunk(s) to dig again"):format(#new, #again), w - 2),
        c(colours.lightGrey, colours.lightGrey))
    end
  end
  y = y + (compact and 2 or 3)
  for _, p in ipairs(problems) do
    y = wrapText(x0, y, "Not possible: " .. p, w, c(colours.red, colours.white), h - 3)
  end
  if (grown or nameChanged) and #problems == 0 then
    button(x0, h - 2, "[Apply changes]", "applyedit", c(colours.green, colours.grey), twice("applyedit", function()
      if applyEdit(view.id, grow, view.newName ~= "" and view.newName or a.name) then
        view = { name = "area", id = view.id }
      end
    end))
  end
  text(x0, h, fit(compact and "Finished turtles: rejoin" or "Finished turtles: start gpsminer again, choose Join.", w - x0),
    c(colours.lightGrey, colours.lightGrey))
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
    -- also finished turtles that still announce themselves (heard lately)
    local listening = isParked(e) and (now - e.seen) < 60000 or (not isParked(e) and not isOffline(e, now))
    if listening and (e.msg.version or 0) < VERSION then needed = true end
  end
  if keeperInfo and keeperOnline(now) and (keeperInfo.version or 0) < VERSION then needed = true end
  for _, hub in pairs(otherHubs) do
    if (now - hub.seen) / 1000 < 3 * ROLLOUT_EVERY and hub.version < VERSION then needed = true end
  end
  if needed then
    rednet.broadcast({ type = "update", version = VERSION }, UPDATE_PROTOCOL)
    updateInfo.lastOffer = now
  end
end

-- The finished cards this hub knows (and the removed ones), for other hubs:
-- a hub that was off when a turtle finished (a pocket computer) gets them.
local function cardsMessage()
  local parked = {}
  for id, entry in pairs(turtles) do
    if isParked(entry) then parked[id] = { msg = entry.msg, seen = entry.seen } end
  end
  return { type = "cards", parked = parked, removed = removed }
end

local function onCards(msg)
  local changed = false
  for id, t in pairs(type(msg.removed) == "table" and msg.removed or {}) do
    if type(t) == "number" and t > (removed[id] or 0) then
      removed[id] = t
      changed = true
      local e = turtles[id]
      if e and isParked(e) and (e.msg.finishedAt or 0) <= t then turtles[id] = nil end
    end
  end
  for id, p in pairs(type(msg.parked) == "table" and msg.parked or {}) do
    if type(p) == "table" and type(p.msg) == "table" and p.msg.label and type(p.seen) == "number"
        and not (removed[id] and (p.msg.finishedAt or 0) <= removed[id]) then
      local e = turtles[id]
      if not e or e.seen < p.seen then
        turtles[id] = { msg = p.msg, seen = p.seen }
        changed = true
      end
    end
  end
  if changed then dirty = true os.queueEvent("minerhub_redraw") end
end

-- Tells the other hubs which version this hub has; every other time also
-- its finished cards.
local function helloHubs(now)
  if now - updateInfo.lastHello < ROLLOUT_EVERY * 1000 then return end
  updateInfo.lastHello = now
  rednet.broadcast({ type = "hub", version = VERSION, label = os.getComputerLabel() or ("Hub #" .. os.getComputerID()) }, UPDATE_PROTOCOL)
  updateInfo.helloCount = (updateInfo.helloCount or 0) + 1
  local cards = cardsMessage()
  if updateInfo.helloCount % 2 == 1 and (next(cards.parked) or next(cards.removed)) then
    rednet.broadcast(cards, UPDATE_PROTOCOL)
  end
end

local function onUpdateMessage(sender, msg)
  if msg.type == "hub" and type(msg.version) == "number" then
    local known = otherHubs[sender]
    local now = os.epoch("utc")
    otherHubs[sender] = { version = msg.version, label = tostring(msg.label or ("Hub #" .. sender)), seen = now }
    -- a hub that just started or was away (a pocket computer): tell it our
    -- version and our finished cards
    if not known or now - known.seen > 3 * ROLLOUT_EVERY * 1000 then
      updateInfo.lastHello = 0
      rednet.send(sender, cardsMessage(), UPDATE_PROTOCOL)
    end
    return
  end
  if msg.type == "cards" then onCards(msg) return end
  if msg.type == "update" and type(msg.version) == "number" and msg.version > VERSION and U and not updateInfo.busy then
    -- another hub has a newer version: take it from that hub
    local failedAt = updateInfo.failed[msg.version]
    if not failedAt or os.epoch("utc") - failedAt > 600000 then os.queueEvent("minerhub_hubupdate", sender, msg.version) end
    return
  end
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
  header(w, compact and "Updates" or "Program updates", true)
  text(2, 3, fit((compact and "This hub: version %d" or "Installed on the hub: version %d"):format(VERSION), w - 2))
  if not U then
    local y = wrapText(2, 5, "minerupdate is not installed on this computer.", w, c(colours.yellow, colours.white), h)
    wrapText(2, y, "See minerupdate.lua: wget it, then 'minerupdate setup USER/REPO'.", w, c(colours.lightGrey, colours.lightGrey), h)
    return
  end
  local cfg = U.config()
  text(2, 4, fit(cfg and ("GitHub: %s (branch %s)"):format(cfg.repo, cfg.branch or "main") or "No repository set: run 'minerupdate setup USER/REPO'", w - 2),
    cfg and colours.white or c(colours.yellow, colours.white))
  local checked = updateInfo.busy and "checking now ..." or (updateInfo.checked and ("checked " .. duration(now - updateInfo.checked) .. " ago") or "not checked yet")
  text(2, 5, fit(("Newest: %s  (%s)"):format(updateInfo.newest and ("version " .. updateInfo.newest) or "?", checked), w - 2))
  local y = 6
  if updateInfo.error then y = wrapText(2, 6, "Problem: " .. updateInfo.error, w, c(colours.red, colours.white), 9) end
  y = math.max(y + 1, 8)
  local list = { { "[Check now]", "checknow", c(colours.blue, colours.grey), function() os.queueEvent("minerhub_check") end } }
  local m = cachedNewer()
  if m then
    list[#list + 1] = { ("[Install version %d]"):format(m.version), "install", c(colours.green, colours.grey), twice("install", installHubUpdate) }
  end
  y = flow(2, y, w, list)
  if m then
    y = wrapText(2, y, "Hub first (restarts), then other hubs, the turtles and the keeper.", w, c(colours.lightGrey, colours.lightGrey), h)
  end
  y = y + 1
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
  for _, hub in pairs(otherHubs) do
    if (now - hub.seen) / 1000 < 3 * ROLLOUT_EVERY then
      list[#list + 1] = { ("%s v%d"):format(hub.label, hub.version), hub.version == VERSION }
    end
  end
  for _, item in ipairs(list) do
    local label = item[1]
    if x + #label > w then x, y = 2, y + 1 end
    if y > h then break end
    text(x, y, label, item[2] and colours.white or c(colours.yellow, colours.white))
    x = x + #label + 3
  end
end


------------------------------------------------------------------ find a turtle
local atan2 = math.atan2 or math.atan
local DIR_WORDS = { "N", "NE", "E", "SE", "S", "SW", "W", "NW" }

-- "17 W, 24 N" for a horizontal offset (east = +x, south = +z)
local function compassText(dx, dz)
  local parts = {}
  if dz ~= 0 then parts[#parts + 1] = ("%d %s"):format(math.abs(dz), dz < 0 and "N" or "S") end
  if dx ~= 0 then parts[#parts + 1] = ("%d %s"):format(math.abs(dx), dx > 0 and "E" or "W") end
  return table.concat(parts, ", ")
end

local function drawFind(w, h, now)
  local entry = turtles[view.id]
  if not entry then view = { name = "main" } return end
  local msg = entry.msg
  header(w, "Find " .. msg.label, true)
  local x0 = compact and 1 or 2
  if not msg.x then
    text(x0, 3, "Position unknown.", c(colours.yellow, colours.white))
    return
  end
  text(x0, 3, fit(("Turtle %d %d %d"):format(msg.x, msg.y, msg.z), w - 9))
  local age = math.floor((now - entry.seen) / 1000)
  local ageText = age < 60 and (age .. "s ago") or (duration(now - entry.seen) .. " ago")
  text(w - #ageText, 3, " " .. ageText, isOffline(entry, now) and c(colours.red, colours.white) or c(colours.lightGrey, colours.lightGrey))
  local me = finder.pos
  if not me or not finder.at or now - finder.at > 10000 then
    text(x0, 4, fit(finder.err or "Locating you (GPS) ...", w - x0), c(colours.yellow, colours.white))
    wrapText(x0, 6, "Needs GPS hosts in range and a modem on this computer.", w, c(colours.lightGrey, colours.lightGrey), h)
    if not me then return end
  else
    text(x0, 4, fit(("You    %d %d %d"):format(me.x, me.y, me.z), w - x0))
  end
  local dx, dy, dz = msg.x - me.x, msg.y - me.y, msg.z - me.z
  local dist = math.floor(math.sqrt(dx * dx + dz * dz) + 0.5)
  local near = dist <= 2
  if near then
    text(x0, 5, "It is right here!", c(colours.lime, colours.white))
  else
    text(x0, 5, fit(("%d blocks: %s"):format(dist, compassText(dx, dz)), w - x0), colours.white)
  end
  local vertical = dy == 0 and "Same height" or ("%d blocks %s"):format(math.abs(dy), dy < 0 and "down" or "up")
  text(x0, 6, vertical, math.abs(dy) > 3 and c(colours.orange, colours.white) or colours.white)

  -- radar: north is up, you are @ in the middle
  local ry0, ry1 = 8, h - 3
  local rw, rh = w - 2 * x0 + 1, ry1 - ry0 + 1
  if rh >= 3 then
    local hx, hz = math.floor((rw - 1) / 2), math.floor((rh - 1) / 2)
    local mx, mz = x0 + hx, ry0 + hz
    local scale = 1
    for _, s in ipairs({ 1, 2, 4, 8, 16, 32, 64, 128, 256 }) do
      scale = s
      if math.abs(dx) / s <= hx and math.abs(dz) / (s * 1.5) <= hz then break end
    end
    local area = msg.areaId and areas[msg.areaId]
    for row = 0, rh - 1 do
      local line, fgs = {}, {}
      local wz = me.z + (row - hz) * scale * 1.5
      for col = 0, rw - 1 do
        local wx = me.x + (col - hx) * scale
        if area and wx >= area.x1 - scale / 2 and wx <= area.x2 + scale / 2 and wz >= area.z1 - scale * 0.75 and wz <= area.z2 + scale * 0.75 then
          line[#line + 1] = ":"
        else
          line[#line + 1] = "."
        end
      end
      text(x0, ry0 + row, table.concat(line), c(colours.grey, colours.lightGrey))
    end
    local function mark(wx, wz, ch, colour)
      local col = math.floor((wx - me.x) / scale + 0.5)
      local row = math.floor((wz - me.z) / (scale * 1.5) + 0.5)
      local edge = nil
      if col > hx then col, edge = hx, ">" elseif col < -hx then col, edge = -hx, "<" end
      if row > hz then row, edge = hz, "v" elseif row < -hz then row, edge = -hz, "^" end
      text(mx + col, mz + row, edge or ch, colour)
    end
    if msg.home then mark(msg.home.x, msg.home.z, "H", c(colours.cyan, colours.white)) end
    mark(msg.x, msg.z, "T", c(colours.lime, colours.white))
    text(mx, mz, "@", c(colours.yellow, colours.white))
    text(x0, 7, fit("@ you  T turtle  H home", w - x0), c(colours.lightGrey, colours.lightGrey))
    text(x0, ry1 + 1, fit(((compact and "N up, " or "North is up, ") .. "1 char = %d block%s"):format(scale, scale > 1 and "s" or ""), w - x0),
      c(colours.lightGrey, colours.lightGrey))
  end

  -- which way to turn, from the direction the player walks
  local hint, colour
  if near then
    hint, colour = vertical, c(colours.lime, colours.white)
  elseif finder.heading and now - (finder.headingAt or 0) < 15000 then
    local bearing = math.deg(atan2(dx, -dz)) % 360
    local rel = (bearing - finder.heading + 540) % 360 - 180
    local a = math.abs(rel)
    local side = rel > 0 and "right" or "left"
    if a <= 22.5 then hint = "^ Straight ahead ^"
    elseif a <= 67.5 then hint = (rel > 0 and "/ " or "\\ ") .. "Ahead, a bit " .. side
    elseif a <= 112.5 then hint = rel > 0 and "Turn right  >" or "<  Turn left"
    elseif a <= 157.5 then hint = "Behind you, " .. side
    else hint = "v Turn around v" end
    colour = c(colours.lime, colours.white)
  else
    local bearing = math.deg(atan2(dx, -dz)) % 360
    hint = ("Go %s. Walk a few steps"):format(DIR_WORDS[math.floor((bearing + 22.5) / 45) % 8 + 1])
    colour = c(colours.lightGrey, colours.lightGrey)
  end
  text(x0, h, fit(hint, w - x0), colour)
end

-- GPS for the find page (beside the main loop: gps.locate waits for answers)
local function gpsLoop()
  while true do
    if view.name == "find" then
      local x, y, z
      if gps then x, y, z = gps.locate(2) end
      local now = os.epoch("utc")
      if x then
        finder.pos, finder.at, finder.err = { x = math.floor(x), y = math.floor(y), z = math.floor(z) }, now, nil
        local a = finder.anchor
        if not a or (now - (finder.anchorAt or 0)) > 30000 then
          finder.anchor, finder.anchorAt = { x = x, z = z }, now
        else
          local mx, mz = x - a.x, z - a.z
          if mx * mx + mz * mz >= 4 then -- walked 2 blocks: that is the way the player goes
            finder.heading, finder.headingAt = math.deg(atan2(mx, -mz)) % 360, now
            finder.anchor, finder.anchorAt = { x = x, z = z }, now
          end
        end
      else
        finder.err = "No GPS signal here"
      end
      os.queueEvent("minerhub_redraw")
      sleep(1)
    else
      os.pullEvent("minerhub_find")
    end
  end
end

------------------------------------------------------------------ draw
local function draw()
  scrolling = false
  local w, h = screen.getSize()
  compact = w < COMPACT_BELOW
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
  elseif view.name == "find" then drawFind(w, h, now)
  elseif view.name == "fuel" then drawFuel(w, h, now)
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
  if view.name == "main" and (k == keys.pageDown or k == keys.pageUp) then
    mainScroll = math.max(0, mainScroll + (k == keys.pageDown and 3 or -3))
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
-- true if a finished card changed in a way worth saving
local function parkedChanged(a, b)
  if not a or not b then return true end
  return a.phase ~= b.phase or a.status ~= b.status or a.x ~= b.x or a.y ~= b.y or a.z ~= b.z or a.facing ~= b.facing
end

local function onStatus(id, msg)
  local finishedMsg = msg.phase == "done" or msg.phase == "left"
  if finishedMsg and removed[id] and (msg.finishedAt or 0) <= removed[id] then return end -- removed with [x]
  local entry = turtles[id] or {}
  local old = entry.msg
  entry.msg, entry.seen = msg, os.epoch("utc")
  turtles[id] = entry
  if msg.alert and not entry.alarmed then ring("alarm") end
  entry.alarmed = msg.alert or false
  if (msg.phase == "done" or msg.phase == "left") and old and old.phase ~= msg.phase then ring("chime") end
  -- finished cards are saved (and stay after a restart); also their last update
  if (isParked(entry) or (old ~= nil and isParked({ msg = old }))) and parkedChanged(old, msg) then dirty = true end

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
-- Starts this program after every restart: writes /startup/<name>.lua, unless a
-- startup file already starts it. A startup.lua of the player is left alone
-- (CraftOS then ignores the /startup folder): a note says what to add.
local function ensureStartup(name)
  local function mentions(path)
    if not fs.exists(path) or fs.isDir(path) then return false end
    local f = fs.open(path, "r")
    local s = f.readAll()
    f.close()
    return s:find(name, 1, true) ~= nil
  end
  if mentions("/startup.lua") or mentions("/startup") then return end
  if fs.exists("/startup.lua") or (fs.exists("/startup") and not fs.isDir("/startup")) then
    print(("Note: add  shell.run(%q)  to your startup.lua,"):format(name))
    print(("so %s starts again after a restart."):format(name))
    sleep(3)
    return
  end
  local path = "/startup/" .. name .. ".lua"
  if mentions(path) then return end
  if not fs.isDir("/startup") then fs.makeDir("/startup") end
  local f = fs.open(path, "w")
  f.write(("shell.run(%q)\n"):format("/" .. shell.getRunningProgram()))
  f.close()
  print(("%s now starts by itself after a restart (%s)."):format(name, path))
end

if AUTOSTART then ensureStartup("minerhub") end
loadData()
math.randomseed(os.epoch("utc"))
rednet.broadcast({ type = "areaRequest" }, AREA_PROTOCOL) -- learn areas from running turtles (they answer with their PROTO)
redraw()

local function mainLoop()
  local timer = os.startTimer(1)
  local scrollTimer
  while true do
    -- scrolling text: redraw often, but only while something scrolls
    if scrolling and not scrollTimer then scrollTimer = os.startTimer(SCROLL_STEP) end
    local event, a, b, d = os.pullEvent()
    if event == "timer" and a == scrollTimer then
      scrollTimer = nil
      redraw()
    elseif event == "rednet_message" and d == PROTOCOL and type(b) == "table" and b.label then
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
      helloHubs(os.epoch("utc"))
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
    elseif event == "mouse_scroll" and view.name == "main" then
      mainScroll = math.max(0, mainScroll + a)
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
    local fromHub, hubVersion
    while true do
      local event, id, version = os.pullEvent()
      if (event == "timer" and id == timer) or event == "minerhub_check" then break end
      if event == "minerhub_hubupdate" then fromHub, hubVersion = id, version break end
    end
    if fromHub then
      -- everything from the other hub: its files (also kept for our own
      -- turtles), then install and restart
      updateInfo.busy = true
      os.queueEvent("minerhub_redraw")
      local ok, err = pcall(function()
        local m, problem = U.fetchManifest(fromHub)
        if not m then error(problem, 0) end
        if m.version < hubVersion or m.version <= VERSION then error("the other hub has no newer files", 0) end
        local contents
        contents, problem = U.collect(m, m.files, fromHub)
        if not contents then error(problem, 0) end
        U.saveCache(m, contents)
        local done
        done, problem = U.install(m.version, contents, U.targets(m, { ["minerhub.lua"] = "/" .. shell.getRunningProgram() }))
        if not done then error(problem, 0) end
        U.restartOnce("minerhub")
      end)
      updateInfo.busy = false
      if ok then os.reboot() end
      updateInfo.failed[hubVersion] = os.epoch("utc")
      updateInfo.error = "update from another hub failed: " .. tostring(err)
      os.queueEvent("minerhub_redraw")
      wait = UPDATE_CHECK_MINUTES * 60
    else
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
end

parallel.waitForAny(mainLoop, updateLoop, gpsLoop)
