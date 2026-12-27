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
    Estimates: once a chunk is finished, the turtles and the hub estimate
    the rest of the area from it (neighbouring chunks are usually about as
    high): the time left (cards, area list, area page), the fuel still
    needed compared with the fuel the turtles carry and the fuel chests hold,
    and how long the chests last. [Heights] on an area's map shows how high
    each chunk is (~ = estimated). The turtles take that much fuel along.
    A turtle that makes no progress for STUCK_MINUTES turns red and rings.
    [Find] (a turtle's settings, finished cards) shows where a turtle is
    from where you stand (GPS): distance, directions, a small radar map and,
    once you walk a few steps, which way to turn.

  UPDATES
    With minerupdate installed and set up (see minerupdate.lua), the hub
    checks GitHub every UPDATE_CHECK_MINUTES. A new version shows up as
    [Update vN]: press it twice and the hub updates itself, restarts, and
    then updates the other hubs, the turtles and the chunkkeeper over the
    modem.
    If a new version has a bug: [vN] -> [Roll back all to vM] (press twice).
    The hub goes back to the version before, blocks the bad one and brings
    all hubs, turtles, the keeper and the courier back to that version. A
    blocked version is never installed again; release the fix with a higher
    number. A program that crashes twice soon after an update rolls itself
    back; the hub shows that on the update page.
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
local STUCK_MINUTES = 10          -- a working turtle without progress this long: alarm
local ALARM_REPEAT_MINUTES = 15   -- ring again while a turtle needs help (0 = only once)
local FUEL_WARN_HOURS = 1         -- warn when the fuel chests of an area last less than this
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
local seenNotes = 0 -- the version whose "what's new" the player has seen (saved)
local webInfo = {}  -- the web page (minerhub_web.txt): url, ok (epoch of the last good send), error

-- The notes of the installed version, if it has some the player has not seen.
local function unseenNotes()
  local m = U and U.cachedManifest()
  if m and m.version == VERSION and m.notes and seenNotes < VERSION then return m.notes end
  return nil
end
local lastFuelWarn, lastAlarm = {}, nil -- areas whose fuel chests run low; when the alarm last rang
local otherHubs = {} -- id -> { version, label, seen }: other minerhubs (they update each other)
-- Cards of finished turtles removed with [x]: id -> time. A finished turtle
-- that still announces itself (or another hub) does not bring the card back.
local removed = {}
local forgotten = {} -- area id -> when it was forgotten ([Forget area]); not taken back from gossip
local addForgotten   -- set below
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
  -- stopped while saving: the new file is complete (written before the swap)
  if not fs.exists(DATA_FILE) and fs.exists(DATA_FILE .. ".new") then fs.move(DATA_FILE .. ".new", DATA_FILE) end
  if not fs.exists(DATA_FILE) then return end
  local f = fs.open(DATA_FILE, "r")
  local data = textutils.unserialize(f.readAll())
  f.close()
  if type(data) == "table" and type(data.areas) == "table" then areas = data.areas end
  if type(data) == "table" and type(data.seenNotes) == "number" then seenNotes = data.seenNotes end
  if type(data) == "table" and type(data.forgotten) == "table" then
    for aid, at in pairs(data.forgotten) do
      if type(aid) == "string" and type(at) == "number" then forgotten[aid] = at end
    end
  end
  if type(data) == "table" and type(data.removed) == "table" then
    local cutoff = os.epoch("utc") - 30 * 86400000
    for id, t in pairs(data.removed) do
      if type(t) == "number" and t > cutoff then removed[id] = t end
    end
  end
  -- the cards (finished turtles show where they stand, others where they
  -- were last heard of)
  if type(data) == "table" and type(data.parked) == "table" then
    for id, p in pairs(data.parked) do
      if type(p) == "table" and type(p.msg) == "table" and p.msg.label then
        turtles[id] = { msg = p.msg, seen = p.seen or 0, wasOffline = true }
      end
    end
  end
end

local function isParked(entry)
  return entry.msg.phase == "done" or entry.msg.phase == "left"
end

-- A turtle of an area this hub has no card for (it finished or went quiet
-- while the hub was off, and its chunk is not loaded): a card at its home,
-- where finished turtles park. Replaced as soon as the turtle reports.
local function cardsFromHomes()
  local added = false
  for aid, a in pairs(areas) do
    for id, h in pairs(type(a.homes) == "table" and a.homes or {}) do
      if type(id) == "number" and not turtles[id] and not removed[id] and type(h) == "table" and h.x then
        turtles[id] = { seen = 0, wasOffline = true, msg = {
          label = type(h.label) == "string" and h.label or ("Turtle #" .. id),
          status = "Not heard from by this hub - probably at its home", placeholder = true,
          x = h.x, y = h.y, z = h.z, facing = h.facing, areaId = aid, areaName = a.name,
          home = { x = h.x, y = h.y, z = h.z, facing = h.facing }, -- a copy: saved twice otherwise
          version = VERSION, proto = PROTO } }
        added = true
      end
    end
  end
  if added then dirty = true end
end

-- A deep copy in which no table appears twice (textutils.serialize stops
-- with "Cannot serialize table with repeated entries" otherwise).
local function plainCopy(v, path)
  if type(v) ~= "table" then return v end
  path = path or {}
  if path[v] then return nil end -- a loop: left out
  path[v] = true
  local out = {}
  for k, x in pairs(v) do
    if type(k) ~= "table" then out[k] = plainCopy(x, path) end
  end
  path[v] = nil
  return out
end

local function saveData()
  -- all cards: finished ones and the last message of the others (an
  -- offline turtle's card still shows where it was after a restart)
  local parked = {}
  for id, entry in pairs(turtles) do
    parked[id] = { msg = entry.msg, seen = entry.seen }
  end
  -- compact: no indenting, about half the size on the 1 MB disk
  local ok, text = pcall(textutils.serialize, plainCopy({ areas = areas, parked = parked, removed = removed, seenNotes = seenNotes, forgotten = forgotten }), { compact = true })
  if not ok then return end -- keep the old file rather than losing it
  -- write a new file, then swap: a full disk or a crash never empties it
  local f = fs.open(DATA_FILE .. ".new", "w")
  if not f then return end
  local written = pcall(function()
    f.write(text)
    f.close()
  end)
  if not written then
    pcall(f.close)
    pcall(fs.delete, DATA_FILE .. ".new")
    return
  end
  if fs.exists(DATA_FILE) then fs.delete(DATA_FILE) end
  fs.move(DATA_FILE .. ".new", DATA_FILE)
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
-- Estimates the work left in an area from its finished chunks: each
-- finished chunk carries st = { f = fuel, t = seconds of work, top = highest
-- dug block, e = empty layers dug above it, cols = columns }. Neighbouring
-- chunks are mostly about as high, so the height of an open chunk is taken
-- from the finished chunks near it (the nearer, the more it counts); fuel
-- and time per column and layer from all of them. Returns nil until a chunk
-- with statistics is finished, else { fuel, secs, rel (uncertainty, 0.1 =
-- +-10%), samples, chunks = { key -> { fuel, secs, top } }, avgFuel, avgSecs }.
local function estimateArea(a)
  if type(a) ~= "table" or type(a.chunks) ~= "table" or type(a.floor) ~= "number" then return nil end
  local function colsOf(key)
    local kx, kz = key:match("^(-?%d+),(-?%d+)$")
    if not kx then return 0 end
    local part = chunkPart(a, tonumber(kx), tonumber(kz))
    local x1, x2, z1, z2 = part:match("^(-?%d+):(-?%d+):(-?%d+):(-?%d+)$")
    if not x1 then return 0 end
    return (tonumber(x2) - tonumber(x1) + 1) * (tonumber(z2) - tonumber(z1) + 1)
  end
  local samples, sumF, sumT, sumU, sumE = {}, 0, 0, 0, 0
  for key, rec in pairs(a.chunks) do
    local st = rec.s == "done" and type(rec.st) == "table" and rec.st
    if st and type(st.f) == "number" and type(st.t) == "number" and type(st.top) == "number" and (st.cols or 0) > 0 then
      local cx, cz = key:match("^(-?%d+),(-?%d+)$")
      local units = st.cols * math.max(1, st.top - a.floor + 1 + (st.e or 6))
      samples[#samples + 1] = { cx = tonumber(cx), cz = tonumber(cz), top = st.top }
      sumF, sumT, sumU, sumE = sumF + st.f, sumT + st.t, sumU + units, sumE + (st.e or 6)
    end
  end
  if #samples == 0 or sumU <= 0 then return nil end
  local rateF, rateT, empty = sumF / sumU, sumT / sumU, sumE / #samples
  local out = { fuel = 0, secs = 0, samples = #samples, chunks = {}, open = 0,
    rel = math.max(0.1, math.min(0.6, 0.6 / math.sqrt(#samples))) }
  local totalU = 0
  for key, rec in pairs(a.chunks) do
    if rec.s ~= "done" then
      local cx, cz = key:match("^(-?%d+),(-?%d+)$")
      cx, cz = tonumber(cx), tonumber(cz)
      local wsum, tsum = 0, 0
      for _, smp in ipairs(samples) do
        local d2 = (smp.cx - cx) ^ 2 + (smp.cz - cz) ^ 2
        local w = 1 / math.max(d2, 0.5) ^ 1.5
        wsum, tsum = wsum + w, tsum + w * smp.top
      end
      local top = tsum / wsum
      local layers = top - a.floor + 1 + empty
      if rec.stage == "sweep" or rec.stage == "torch" then
        layers = 2 -- only the floor and the torches are left
      elseif type(rec.y) == "number" then
        -- dug up to the pass below rec.y; a chunk higher than expected
        -- still has at least its empty layers to go
        layers = math.max(layers - (rec.y - 1 - a.floor), empty / 2 + 2)
      end
      local units = colsOf(key) * layers
      totalU = totalU + units
      local c = { fuel = units * rateF, secs = units * rateT, top = math.floor(top + 0.5) }
      out.chunks[key] = c
      out.fuel, out.secs, out.open = out.fuel + c.fuel, out.secs + c.secs, out.open + 1
    end
  end
  out.avgFuel, out.avgSecs = sumF / #samples, sumT / #samples
  return out
end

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

-- Where to look for a turtle: its position, or for a silent turtle whose
-- area is finished its home (finished turtles park there). Returns x, y, z,
-- atHome (a guess) or nil.
local function whereIs(entry, now, offline)
  local msg = entry.msg
  if offline and not (msg.phase == "done" or msg.phase == "left") and type(msg.home) == "table" and msg.home.x then
    local a = msg.areaId and areas[msg.areaId]
    if msg.placeholder then return msg.home.x, msg.home.y, msg.home.z, true end
    if a then
      local total, done = countChunks(a)
      if total > 0 and done == total then return msg.home.x, msg.home.y, msg.home.z, true end
    end
  end
  if msg.x then return msg.x, msg.y, msg.z, false end
  return nil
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

local function bar(x, y, w, fraction, suffix)
  local percent = math.floor(fraction * 100 + 0.5)
  local label = (" %d%%"):format(percent) .. (suffix or "")
  local barWidth = w - #label
  local filled = math.floor(barWidth * fraction + 0.5)
  text(x, y, (" "):rep(filled), colours.white, c(colours.green, colours.lightGrey))
  text(x + filled, y, (" "):rep(barWidth - filled), colours.white, c(colours.grey, colours.grey))
  text(x + barWidth, y, label)
end

local areaSummary -- set below (needs the fuel chests)

-- How full the storage chests of a turtle are, in percent of their slots
-- (nil if not known yet). The turtle notes it whenever it unloads.
local function storagePercent(msg)
  local st = type(msg.storage) == "table" and msg.storage
  if not st or not st.size or st.size <= 0 then return nil end
  return math.floor(100 * st.used / st.size + 0.5)
end

local function storageColour(msg, pct)
  if tostring(msg.status):find("^Storage chests full") or (pct and pct >= 90) then return c(colours.red, colours.white) end
  if pct and pct >= 75 then return c(colours.orange, colours.white) end
  return colours.white
end

-- Like "3h10", or a range "2h40-3h40" while the estimate is rough.
local function etaText(secs, rel)
  if not secs then return "?" end
  if rel and rel >= 0.2 then return hm(secs * (1 - rel)) .. "-" .. hm(secs * (1 + rel)) end
  return hm(secs)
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
    if offline then
      -- where it was last heard of, with [Find]
      if msg.x then
        line(row, (small and "Last %d %d %d" or "Last seen at %d %d %d"):format(msg.x, msg.y, msg.z), c(colours.lightBlue, colours.white))
        button(x + w - 6, y + row, "[Find]", "find" .. id, c(colours.cyan, colours.grey), function() openFind(id) end)
      end
      return
    end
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
    bx = button(bx, y + row, "[Deliver]", "deliver" .. id, c(colours.green, colours.grey), function() sendAction(id, "deliver") end)
    if msg.x and bx + 6 <= x + w then
      button(bx, y + row, "[Find]", "find" .. id, c(colours.cyan, colours.grey), function() openFind(id) end)
    end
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
  if msg.x and not offline then
    button(x + w - 6, y + 4, "[Find]", "find" .. id, c(colours.cyan, colours.grey), function() openFind(id) end)
  end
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
  if (msg.alert or entry.stuck) and not offline then titleBg = c(colours.red, colours.grey) end
  local title = " " .. msg.label
  if (msg.version or 0) ~= VERSION then title = title .. " v" .. tostring(msg.version or 0) end
  line(0, title, colours.white, titleBg)
  local xKey = "x" .. id
  local confirming = confirm[xKey] and os.epoch("utc") < confirm[xKey]
  button(x + w - (confirming and 13 or 3), y, "[x]", xKey, titleBg, twice(xKey, function()
    -- finished or offline: it stays away (also not brought back from its home)
    if isParked(entry) or isOffline(entry, os.epoch("utc")) then removed[id] = os.epoch("utc") end
    turtles[id] = nil
    dirty = true
  end))

  if msg.placeholder then
    -- a card made from the turtle's home (no message from it yet)
    for row = 1, 7 do line(row, "") end
    text(x, y + 1, marquee("NOT HEARD FROM - " .. msg.status, w), c(colours.red, colours.white))
    line(2, "Area " .. tostring(msg.areaName or "?"))
    line(4, "Wakes up when you come near", c(colours.lightGrey, colours.lightGrey))
    line(5, "(its chunk is not loaded)", c(colours.lightGrey, colours.lightGrey))
    line(7, ("At home? %d %d %d"):format(msg.x, msg.y, msg.z), c(colours.lightBlue, colours.white))
    button(x + w - 6, y + 7, "[Find]", "find" .. id, c(colours.cyan, colours.grey), function() openFind(id) end)
    return
  end

  local statusText = msg.status
  if msg.finishing then statusText = statusText .. " (finishing chunk)" end
  if offline then statusText = ("OFFLINE %s (%s)"):format(duration(ago * 1000), msg.status) end
  if msg.proto ~= PROTO and not offline then statusText = "OTHER VERSION - update it: " .. msg.status end
  if entry.stuck and not offline then statusText = ("NO PROGRESS %s: %s"):format(hm((now - entry.progressAt) / 1000), msg.status) end
  text(x, y + 1, marquee(statusText, w), entry.stuck and not offline and c(colours.red, colours.white)
    or (msg.proto ~= PROTO and not offline) and c(colours.yellow, colours.white) or statusColour(msg, offline))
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
  line(3, spread("Layer " .. (msg.layer or 0), ("Mined %s %s/h"):format(short(msg.mined or 0), short((msg.mined or 0) / hours)), w))
  local fuelLow = type(msg.fuel) == "number" and msg.fuel < 500
  local left = fuelLeft(msg)
  if left and left < 1800 then fuelLow = true end
  line(4, spread(fuelText(msg), ("T%d Inv %d"):format(msg.torches or 0, msg.slots or 0), w),
    fuelLow and c(colours.red, colours.white) or colours.white)
  local pct = storagePercent(msg)
  line(5, spread("Time " .. duration(elapsed), pct and ("Chests %d%%"):format(pct) or "", w), storageColour(msg, pct))
  local sum = msg.areaId and areaSummary(msg.areaId, now)
  bar(x, y + 6, w, (msg.chunks or 0) > 0 and (msg.chunksDone or 0) / msg.chunks or 0,
    sum and sum.eta and (" ~" .. hm(sum.eta)) or nil)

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
  local wx, wy, wz, atHome = whereIs(entry, now, offline)
  if offline and wx then
    -- where it was last heard of (an unloaded chunk: it sleeps there); a
    -- turtle of a finished area is probably at its home
    line(7, (atHome and "At home? %d %d %d" or "Last seen at %d %d %d"):format(wx, wy, wz), c(colours.lightBlue, colours.white))
    button(x + w - 6, y + 7, "[Find]", "find" .. id, c(colours.cyan, colours.grey), function() openFind(id) end)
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
  if (msg.alert or entry.stuck) and not offline then titleBg = c(colours.red, colours.grey) end
  local title = " " .. msg.label
  if (msg.version or 0) ~= VERSION then title = title .. " v" .. tostring(msg.version or 0) end
  local sum = msg.areaId and not isParked(entry) and areaSummary(msg.areaId, now)
  local right = msg.chunks and ("%d/%d%s "):format(msg.chunksDone or 0, msg.chunks, sum and sum.eta and (" ~" .. hm(sum.eta)) or "") or ""
  line(0, spread(title, right .. "   ", w), colours.white, titleBg)
  local xKey = "x" .. id
  local confirming = confirm[xKey] and os.epoch("utc") < confirm[xKey]
  button(x + w - (confirming and 13 or 3), y, "[x]", xKey, titleBg, twice(xKey, function()
    -- finished or offline: it stays away (also not brought back from its home)
    if isParked(entry) or isOffline(entry, os.epoch("utc")) then removed[id] = os.epoch("utc") end
    turtles[id] = nil
    dirty = true
  end))
  if msg.placeholder then
    text(x, y + 1, marquee("NOT HEARD FROM - " .. msg.status, w), c(colours.red, colours.white))
    line(2, "Area " .. tostring(msg.areaName or "?"), c(colours.lightGrey, colours.lightGrey))
    line(3, ("Home %d %d %d"):format(msg.x, msg.y, msg.z), c(colours.lightBlue, colours.white))
    button(x + w - 6, y + 3, "[Find]", "find" .. id, c(colours.cyan, colours.grey), function() openFind(id) end)
    return
  end
  local statusText = msg.status
  if offline then statusText = ("OFFLINE %s"):format(duration(ago * 1000)) end
  if msg.proto ~= PROTO and not offline then statusText = "OTHER VERSION: " .. msg.status end
  if entry.stuck and not offline then statusText = ("NO PROGRESS %s: %s"):format(hm((now - entry.progressAt) / 1000), msg.status) end
  text(x, y + 1, marquee(statusText, w), entry.stuck and not offline and c(colours.red, colours.white)
    or (msg.proto ~= PROTO and not offline) and c(colours.yellow, colours.white) or statusColour(msg, offline))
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
  local pct = storagePercent(msg)
  line(2, spread(fuelText(msg), pct and ("Ch %d%%"):format(pct) or ("Inv %d"):format(msg.slots or 0), w),
    fuelLow and c(colours.red, colours.white) or (pct and pct >= 90) and c(colours.red, colours.white) or colours.white)
  local wx, wy, wz, atHome = whereIs(entry, now, offline)
  if offline and wx then
    line(3, ((atHome and "Home " or "Last ") .. "%d %d %d"):format(wx, wy, wz), c(colours.lightBlue, colours.white))
    button(x + w - 6, y + 3, "[Find]", "find" .. id, c(colours.cyan, colours.grey), function() openFind(id) end)
    return
  end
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
  elseif unseenNotes() then
    button(bx, 1, ("[v%d new]"):format(VERSION), "update", c(colours.green, colours.grey), function() view = { name = "update" } end)
  else
    button(bx, 1, ("[v%d]"):format(VERSION), "update", c(colours.grey, colours.grey), function() view = { name = "update" } end)
  end
  local info = ("%d/%d online"):format(online, #ids)
  if next(lastFuelWarn) then info = "FUEL LOW  " .. info end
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
  elseif unseenNotes() then
    bx = button(bx, 1, ("[v%d: what's new]"):format(VERSION), "update", c(colours.green, colours.grey), function() view = { name = "update" } end)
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
  for aid in pairs(lastFuelWarn) do
    if areas[aid] then parts[#parts + 1] = { "Fuel low: " .. areas[aid].name, colours.white, c(colours.red, colours.grey) } end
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

-- Fuel per item, to show the fuel needed as items.
local FUEL_VALUES = { ["minecraft:coal"] = 80, ["minecraft:charcoal"] = 80, ["minecraft:coal_block"] = 800,
  ["minecraft:lava_bucket"] = 1000, ["minecraft:blaze_rod"] = 120, ["minecraft:dried_kelp_block"] = 200 }

-- Estimate and fuel of one area (cached for a few seconds): eta (seconds
-- until done with the turtles working now), rel, fuel (still needed),
-- carried (by its turtles), chests (in their fuel chests), rate (fuel per
-- hour), chestHours, fuelName, workers, est.
local summaryCache = {}
areaSummary = function(aid, now)
  local cached = summaryCache[aid]
  if cached and now - cached.at < 5000 then return cached.sum end
  local a = areas[aid]
  local sum = { carried = 0, chests = 0, rate = 0, workers = 0 }
  local est = a and estimateArea(a)
  sum.est = est
  local all = fuelChests(now)
  local seen, names = {}, {}
  for _, e in pairs(turtles) do
    local msg = e.msg
    if msg.areaId == aid and msg.role ~= "courier" and not isParked(e) and not isOffline(e, now) then
      sum.workers = sum.workers + 1
      sum.carried = sum.carried + (fuelTotal(msg) or 0)
      sum.rate = sum.rate + (msg.fuelRate or 0)
      if msg.fuelName then names[msg.fuelName] = (names[msg.fuelName] or 0) + 1 end
      for _, ch in ipairs(type(msg.fuelChests) == "table" and msg.fuelChests or {}) do
        local key = tostring(ch.x) .. "," .. tostring(ch.y) .. "," .. tostring(ch.z)
        if all[key] and not seen[key] then seen[key] = true sum.chests = sum.chests + (all[key].fuel or 0) end
      end
    end
  end
  local best = 0
  for name, n in pairs(names) do if n > best then sum.fuelName, best = name, n end end
  if est then
    sum.fuel, sum.rel = est.fuel, est.rel
    if sum.workers > 0 then sum.eta = est.secs / sum.workers end
  end
  if sum.rate > 0 then sum.chestHours = sum.chests / sum.rate end
  summaryCache[aid] = { at = now, sum = sum }
  return sum
end

-- "25k (~210 blaze rods)"
local function fuelAmount(fuel, name, small)
  local text = short(fuel)
  local value = name and FUEL_VALUES[name]
  if value then
    local item = name:gsub("^minecraft:", ""):gsub("_", " ")
    if small then return text .. (" ~%d %s"):format(math.ceil(fuel / value), item) end
    text = text .. (" (~%d %ss)"):format(math.ceil(fuel / value), item)
  end
  return text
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
  -- why it went home, and how much fuel it takes along
  local trips = {}
  local words = { fuel = "fuel", full = "full", update = "update", called = "called" }
  for _, k in ipairs({ "fuel", "full", "update", "called" }) do
    local n = type(msg.tripsBy) == "table" and msg.tripsBy[k]
    if n and n > 0 then trips[#trips + 1] = words[k] .. " " .. n end
  end
  text(x0, 8, fit((compact and "Trips: %s" or "Trips home: %s"):format(#trips > 0 and table.concat(trips, ", ") or "none")
    .. (msg.fuelTarget and ((compact and ", takes %s" or "; takes %s along") ):format(short(msg.fuelTarget)) or ""), w - x0),
    c(colours.lightGrey, colours.lightGrey))
  -- the fuel chests at its home, shared ones counted once
  local all = fuelChests(now)
  local share, y = 0, 10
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
  y = y + 1
  -- how full they are, and recount them (chests added or removed)
  local pct, st = storagePercent(msg), msg.storage
  text(2, y, fit(pct and (compact and "%d%% (%d/%d)" or "%d%% full (%d of %d slots)"):format(pct, st.used, st.size)
    or (compact and "Fill ?" or "Fill: not known yet"), compact and w - 12 or 27), storageColour(msg, pct))
  button(compact and w - 9 or 30, y, compact and "[Recheck]" or "[Recheck chests]", "recheck", c(colours.cyan, colours.grey), function()
    sendAction(id, "recheck")
  end)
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
    local sum = areaSummary(aid, now)
    local left = (done < total and sum.eta) and (compact and (" ~" .. hm(sum.eta)) or (", ~" .. etaText(sum.eta, sum.rel) .. " left")) or ""
    if compact then
      if y + 2 > h then break end
      text(1, y, fit(a.name, w - 8))
      text(1, y + 1, fit(("%d/%d chunks, %d trt%s"):format(done, total, workers, left), w), c(colours.lightGrey, colours.lightGrey))
      text(1, y + 2, fit(("x %d..%d z %d..%d"):format(a.x1, a.x2, a.z1, a.z2), w), c(colours.lightGrey, colours.lightGrey))
      y = y + 4
    else
      text(2, y, fit(("%s  %d/%d chunks, %d turtle(s)%s"):format(a.name, done, total, workers, left), w - 9))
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
  local sum = areaSummary(view.id, now)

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
  if view.heights and nx * 4 <= w - 2 then cell = 4 end -- room for "~123"
  local maxRows = h - (compact and 10 or 8)
  local loading = ""
  if keeperInfo and keeperOnline(now) then
    loading = " Loaded: only what turtles need."
    for _, id in ipairs(keeperInfo.whole or {}) do
      if id == view.id then loading = " Loaded: whole area." end
    end
  end
  if compact then loading = loading:gsub(" Loaded: only what turtles need%.", " Loaded: needed"):gsub(" Loaded: whole area%.", " Loaded: all") end
  local legend = cell == 1 and "" or (compact and "##done ..free" or "## done  .. free.")
  if view.heights then legend = compact and "layers, ~=guess" or "Layers per chunk (~ = estimated)." end
  text(2, 2, fit((compact and "N up " or "North is up. ") .. legend .. loading, w - 2), c(colours.lightGrey, colours.lightGrey))
  for row = 0, math.min(nz, maxRows) - 1 do
    for col = 0, nx - 1 do
      if 2 + col * cell + cell - 1 <= w then
        local key = (cx1 + col) .. "," .. (cz1 + row)
        local rec = a.chunks[key]
        local s, fg, bg = (".."):rep(2):sub(1, cell), colours.white, c(colours.grey, colours.grey)
        if rec and rec.s == "done" then
          s, bg = ("##"):rep(2):sub(1, cell), c(colours.green, colours.lightGrey)
          if view.heights and type(rec.st) == "table" and rec.st.top then s = fit(tostring(rec.st.top - a.floor + 1), cell) end
        elseif view.heights and rec and sum.est and sum.est.chunks[key] then
          -- estimated height (layers above the floor)
          local layers = sum.est.chunks[key].top - a.floor + 1
          s, fg = fit((cell >= 3 and "~" or "") .. tostring(layers), cell), c(colours.lightGrey, colours.lightGrey)
          if rec.s == "claimed" then bg = c(colours.orange, colours.grey) end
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

  -- the estimate: time and fuel left
  local grey, red = c(colours.lightGrey, colours.lightGrey), c(colours.red, colours.white)
  if done < total then
    if not sum.est then
      text(2, y, fit(compact and "Estimate after the 1st chunk" or "Time and fuel left: shown when the first chunk is finished.", w - 2), grey)
      y = y + 1
    else
      local who = sum.workers == 1 and "1 turtle" or (sum.workers .. " turtles")
      text(2, y, fit(sum.eta and (compact and "Left ~%s, %s" or "Left: ~%s with %s"):format(etaText(sum.eta, sum.rel), who)
        or "Left: no turtle working", w - 2))
      y = y + 1
      local have = sum.carried + sum.chests
      text(2, y, fit((compact and "Need %s" or "Fuel still needed: %s"):format(fuelAmount(sum.fuel, sum.fuelName, compact)), w - 2),
        have < sum.fuel and red or colours.white)
      y = y + 1
      text(2, y, fit(compact and ("Have %s (with chests)"):format(short(have))
        or ("Have: %s (turtles %s, fuel chests %s)"):format(short(have), short(sum.carried), short(sum.chests)), w - 2),
        have < sum.fuel and red or grey)
      y = y + 1
    end
    if sum.chestHours then
      text(2, y, fit((compact and "Chests last ~%s" or "Fuel chests last ~%s at the current use"):format(hm(sum.chestHours * 3600)), w - 2),
        sum.chestHours < FUEL_WARN_HOURS and red or grey)
      y = y + 1
    end
    y = y + (compact and 0 or 1)
  end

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
    { view.heights and "[Map]" or "[Heights]", "heights", c(colours.cyan, colours.grey), function()
      view.heights = not view.heights
    end },
  }) + gap
  if y <= h then
    button(compact and 1 or 2, y, "[Forget area]", "forget", c(colours.grey, colours.grey), twice("forget", function()
      -- gone for good: other hubs and joining turtles are told, and the area
      -- is not taken back when a turtle or hub sends it again
      areas[view.id] = nil
      forgotten[view.id] = os.epoch("utc")
      dirty = true
      rednet.broadcast({ type = "forgotten", ids = forgotten }, AREA_PROTOCOL)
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
  local shared = U and U.sharedJunk()
  local note = ("Junk dropping is %s (change it under [More])."):format(msg.junk and "ON" or "OFF")
  if shared then
    note = (compact and "Junk %s, +%d from GitHub" or "Junk dropping %s. Plus %d items from junklist.txt (GitHub).")
      :format(msg.junk and "ON" or "OFF", #shared.list)
  end
  text(2, 2, fit(note, w - 2), c(colours.lightGrey, colours.lightGrey))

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
  if m and m.version > VERSION and not U.isBlocked(m.version) then return m end
  return nil
end

-- Everyone on a newer or a blocked version gets this version again.
local function rollbackMessage()
  return { type = "rollback", to = VERSION, block = U.blockedList() }
end

-- Goes back to the version before (files kept from the last download, else
-- from GitHub), blocks the current one and restarts. After the restart the
-- hub brings everything else back too (offerUpdate). Runs in updateLoop.
local function rollbackHub()
  local target = U.previousVersion()
  if not target then error("no earlier version known", 0) end
  local bad = VERSION
  local ok, err = U.cacheVersion(target)
  if not ok then error(err, 0) end
  local m = U.cachedManifest()
  if not m or m.version ~= target then error("could not get version " .. target, 0) end
  local contents = {}
  for _, name in ipairs(m.files) do contents[name] = U.cached(name) end
  local done, problem = U.install(m.version, contents, U.targets(m, { ["minerhub.lua"] = "/" .. shell.getRunningProgram() }))
  if not done then error(problem, 0) end
  U.block(bad)
  U.restartOnce("minerhub")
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
  if U.isBlocked(m.version) then return end -- a version rolled back: never again
  local cached = U.cachedManifest()
  if m.version >= VERSION and not (cached and cached.version == m.version) then
    local contents, problem = U.collect(m, m.files)
    if not contents then error(problem, 0) end
    local saved, why = U.saveCache(m, contents)
    if not saved then error(why, 0) end -- shown on the update page
  end
end

-- The shared junk list (junklist.txt on GitHub): fetched with every update
-- check, handed to all turtles and other hubs. Turtles add their own items.
local junkInfo = { lastOffer = 0 } -- state ("ok", "none", or an error), checked
local function checkJunkList()
  local list, err = U.fetchJunkList()
  junkInfo.checked = os.epoch("utc")
  if list then
    local own = U.sharedJunk()
    if not own or own.rev ~= U.listRev(list) then
      U.saveSharedJunk(list)
      junkInfo.lastOffer = 0 -- hand it out right away
    end
    junkInfo.state = "ok"
  else
    junkInfo.state = err
  end
end

local function offerJunk(now)
  if not U or now - junkInfo.lastOffer < 30000 then return end
  local shared = U.sharedJunk()
  if not shared then return end
  local needed = false
  for _, e in pairs(turtles) do
    local msg = e.msg
    if msg.takesJunkList and not isOffline(e, now) and msg.junkRev ~= shared.rev then needed = true end
  end
  for _, hub in pairs(otherHubs) do
    if (now - hub.seen) < 3 * ROLLOUT_EVERY * 1000 and hub.junkRev ~= shared.rev and (hub.junkAt or 0) < shared.at then needed = true end
  end
  if needed then
    rednet.broadcast({ type = "junklist", rev = shared.rev, list = shared.list, at = shared.at }, UPDATE_PROTOCOL)
    junkInfo.lastOffer = now
  end
end

-- Offers the hub's version to older turtles and the keeper (they fetch the
-- files from the hub).
local function offerUpdate(now)
  if not U or now - updateInfo.lastOffer < ROLLOUT_EVERY * 1000 then return end
  local m = U.cachedManifest()
  if not m or m.version ~= VERSION or VERSION == 0 then return end
  local needed, back = false, false
  local function check(v)
    v = v or 0
    if v < VERSION then needed = true end
    if v > VERSION or U.isBlocked(v) then back = true end
  end
  for _, e in pairs(turtles) do
    -- also finished turtles that still announce themselves (heard lately)
    local listening = isParked(e) and (now - e.seen) < 60000 or (not isParked(e) and not isOffline(e, now))
    if listening then check(e.msg.version) end
  end
  if keeperInfo and keeperOnline(now) then check(keeperInfo.version) end
  for _, hub in pairs(otherHubs) do
    if (now - hub.seen) / 1000 < 3 * ROLLOUT_EVERY then check(hub.version) end
  end
  if needed then rednet.broadcast({ type = "update", version = VERSION }, UPDATE_PROTOCOL) end
  if back and #U.blockedList() > 0 then rednet.broadcast(rollbackMessage(), UPDATE_PROTOCOL) end
  if needed or back then updateInfo.lastOffer = now end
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
  local shared = U and U.sharedJunk()
  rednet.broadcast({ type = "hub", version = VERSION, label = os.getComputerLabel() or ("Hub #" .. os.getComputerID()),
    blocked = U and U.blockedList() or nil, junkRev = shared and shared.rev, junkAt = shared and shared.at,
    forgotten = next(forgotten) and forgotten or nil }, UPDATE_PROTOCOL)
  updateInfo.helloCount = (updateInfo.helloCount or 0) + 1
  local cards = cardsMessage()
  if updateInfo.helloCount % 2 == 1 and (next(cards.parked) or next(cards.removed)) then
    rednet.broadcast(cards, UPDATE_PROTOCOL)
  end
end

local function onUpdateMessage(sender, msg)
  if msg.type == "hub" and type(msg.forgotten) == "table" then addForgotten(msg.forgotten) end
  if msg.type == "hub" and type(msg.version) == "number" then
    local known = otherHubs[sender]
    local now = os.epoch("utc")
    otherHubs[sender] = { version = msg.version, label = tostring(msg.label or ("Hub #" .. sender)), seen = now,
      junkRev = msg.junkRev, junkAt = msg.junkAt }
    -- versions another hub rolled back are blocked here too
    if U and type(msg.blocked) == "table" and U.block(msg.blocked) then os.queueEvent("minerhub_redraw") end
    -- a hub that just started or was away (a pocket computer): tell it our
    -- version and our finished cards
    if not known or now - known.seen > 3 * ROLLOUT_EVERY * 1000 then
      updateInfo.lastHello = 0
      rednet.send(sender, cardsMessage(), UPDATE_PROTOCOL)
    end
    return
  end
  if msg.type == "cards" then onCards(msg) return end
  if msg.type == "junklist" and U and type(msg.list) == "table" and type(msg.at) == "number" then
    -- another hub has a newer shared junk list
    local own = U.sharedJunk()
    local list = U.parseJunkList(table.concat(msg.list, "\n"))
    if list and (not own or msg.at > own.at) and (not own or own.rev ~= U.listRev(list)) then
      U.saveSharedJunk(list, msg.at)
      os.queueEvent("minerhub_redraw")
    end
    return
  end
  if msg.type == "rollback" and U and type(msg.to) == "number" then
    U.block(msg.block)
    if (VERSION > msg.to or U.isBlocked(VERSION)) and not updateInfo.busy and not U.isBlocked(msg.to) then
      local failedAt = updateInfo.failed[msg.to]
      if not failedAt or os.epoch("utc") - failedAt > 600000 then os.queueEvent("minerhub_hubupdate", sender, msg.to, true) end
    end
    return
  end
  if msg.type == "update" and type(msg.version) == "number" and msg.version > VERSION and U and not updateInfo.busy
      and not U.isBlocked(msg.version) then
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
  local prev = U.previousVersion()
  if prev then
    list[#list + 1] = { ("[Roll back all to v%d]"):format(prev), "rollback", c(colours.red, colours.grey),
      twice("rollback", function() os.queueEvent("minerhub_rollback") end) }
  end
  y = flow(2, y, w, list)
  if m then
    y = wrapText(2, y, "Hub first (restarts), then other hubs, the turtles and the keeper.", w, c(colours.lightGrey, colours.lightGrey), h)
  end
  local blocked = U.blockedList()
  if #blocked > 0 then
    y = wrapText(2, y, "Blocked (never installed again): v" .. table.concat(blocked, ", v"), w, c(colours.orange, colours.white), h)
  end
  -- the shared junk list
  local shared = U.sharedJunk()
  local jtext
  if junkInfo.state == "none" then
    jtext = "Junk list: no junklist.txt in the repository (each turtle has its own)."
  elseif shared then
    jtext = ("Junk list: %d items from junklist.txt%s."):format(#shared.list,
      (junkInfo.state and junkInfo.state ~= "ok") and (" (last check failed: " .. tostring(junkInfo.state) .. ")") or "")
  elseif junkInfo.state then
    jtext = "Junk list: " .. tostring(junkInfo.state)
  end
  if jtext then y = wrapText(2, y, jtext, w, c(colours.lightGrey, colours.lightGrey), h) end
  -- the web page
  if webInfo.url then
    local wtext
    if webInfo.error then
      wtext = "Web page: sending failed: " .. webInfo.error
    elseif webInfo.ok then
      wtext = ("Web page: sent %s ago"):format(duration(os.epoch("utc") - webInfo.ok))
    else
      wtext = "Web page: sending soon"
    end
    y = wrapText(2, y, wtext, w, webInfo.error and c(colours.orange, colours.white) or c(colours.lightGrey, colours.lightGrey), h)
  end
  -- what's new: in the version that can be installed, else in this one
  local current = U.cachedManifest()
  local notesOf = (m and m.notes and m) or (current and current.version == VERSION and current.notes and current) or nil
  if notesOf and y < h then
    y = y + 1
    text(2, y, fit(("What's new in version %d:"):format(notesOf.version), w - 2), notesOf == m and c(colours.lime, colours.white) or colours.white)
    y = y + 1
    for _, note in ipairs(notesOf.notes) do
      if y > h then break end
      text(2, y, "-", c(colours.lightGrey, colours.lightGrey))
      y = wrapText(4, y, note, w, c(colours.lightGrey, colours.lightGrey), h)
    end
  end
  if notesOf == current and seenNotes < VERSION then
    seenNotes = VERSION -- seen now
    dirty = true
  end
  -- machines that went back by themselves after crashes
  local notes = {}
  for _, id in ipairs(sortedTurtles()) do
    local r = turtles[id].msg.rolledBack
    if type(r) == "table" and r.from then notes[#notes + 1] = ("%s: v%d crashed (%s), back to v%d"):format(turtles[id].msg.label, r.from, tostring(r.err), r.to or 0) end
  end
  if keeperInfo and type(keeperInfo.rolledBack) == "table" and keeperInfo.rolledBack.from then
    local r = keeperInfo.rolledBack
    notes[#notes + 1] = ("Keeper: v%d crashed (%s), back to v%d"):format(r.from, tostring(r.err), r.to or 0)
  end
  local own = U.rollbackNote()
  if own then notes[#notes + 1] = ("This hub: v%d crashed (%s), back to v%d"):format(own.from, tostring(own.err), own.to or 0) end
  for _, note in ipairs(notes) do y = wrapText(2, y, note, w, c(colours.red, colours.white), h) end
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
  local tx, ty, tz, atHome = whereIs(entry, now, isOffline(entry, now))
  if not tx then
    text(x0, 3, "Position unknown.", c(colours.yellow, colours.white))
    return
  end
  text(x0, 3, fit((atHome and "Home   %d %d %d" or "Turtle %d %d %d"):format(tx, ty, tz), w - 9))
  local age = math.floor((now - entry.seen) / 1000)
  local ageText = msg.placeholder and "not heard" or (age < 60 and (age .. "s ago") or (duration(now - entry.seen) .. " ago"))
  text(w - #ageText, 3, " " .. ageText, isOffline(entry, now) and c(colours.red, colours.white) or c(colours.lightGrey, colours.lightGrey))
  local me = finder.pos
  if not me or not finder.at or now - finder.at > 10000 then
    text(x0, 4, fit(finder.err or "Locating you (GPS) ...", w - x0), c(colours.yellow, colours.white))
    wrapText(x0, 6, "Needs GPS hosts in range and a modem on this computer.", w, c(colours.lightGrey, colours.lightGrey), h)
    if not me then return end
  else
    text(x0, 4, fit(("You    %d %d %d"):format(me.x, me.y, me.z), w - x0))
  end
  local dx, dy, dz = tx - me.x, ty - me.y, tz - me.z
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
    mark(tx, tz, "T", c(colours.lime, colours.white))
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
  -- a turtle still mines in a forgotten area: it is not gone after all
  if msg.areaId and forgotten[msg.areaId] and not finishedMsg and msg.phase ~= "idle" and msg.role ~= "courier" then
    forgotten[msg.areaId] = nil
    dirty = true
    rednet.send(id, { type = "areaRequest" }, AREA_PROTOCOL) -- send me the area again
  end
  if msg.alert and not entry.alarmed then ring("alarm") end
  entry.alarmed = msg.alert or false
  if (msg.phase == "done" or msg.phase == "left") and old and old.phase ~= msg.phase then ring("chime") end
  -- the turtle keeps its chunk loaded until a hub has its "Finished" card
  if finishedMsg and msg.finishedAt then
    rednet.send(id, { type = "finishedSeen", at = msg.finishedAt }, UPDATE_PROTOCOL)
    dirty = true
  end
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

-- Areas forgotten on another hub (or here): removed, and remembered.
addForgotten = function(list)
  local changed = false
  for aid, at in pairs(type(list) == "table" and list or {}) do
    if type(aid) == "string" and type(at) == "number" and not forgotten[aid] then
      forgotten[aid], changed = at, true
      if areas[aid] then areas[aid] = nil end
    end
  end
  if changed then
    dirty = true
    if view.id and not areas[view.id] and (view.name == "area" or view.name == "edit") then view = { name = "areas" } end
    os.queueEvent("minerhub_redraw")
  end
end

local function onArea(sender, msg)
  if msg.type == "areaRequest" then
    for _, a in pairs(areas) do
      local total, done = countChunks(a)
      if done < total then rednet.send(sender, { type = "area", area = a, proto = PROTO }, AREA_PROTOCOL) end
    end
    -- joining turtles leave out the areas forgotten here
    if next(forgotten) then rednet.send(sender, { type = "forgotten", ids = forgotten }, AREA_PROTOCOL) end
  elseif msg.type == "forgotten" then
    addForgotten(msg.ids)
  elseif msg.type == "area" and msg.proto == PROTO and type(msg.area) == "table" and forgotten[msg.area.id] then
    return -- forgotten with [Forget area]
  elseif msg.type == "area" and msg.proto == PROTO and type(msg.area) == "table" and msg.area.id and type(msg.area.chunks) == "table" then
    local a = areas[msg.area.id]
    if a then
      if mergeArea(a, msg.area) then dirty = true cardsFromHomes() end
      -- a turtle that missed an edit (it was off) gets the new outline
      if (msg.area.gv or 0) < (a.gv or 0) then rednet.send(sender, { type = "area", area = a, proto = PROTO }, AREA_PROTOCOL) end
    else
      areas[msg.area.id] = msg.area
      dirty = true
      cardsFromHomes()
    end
  end
end

-- Is the turtle supposed to make progress right now? (Not paused, not
-- waiting for others, not finished, not the courier.)
local function shouldWork(msg)
  if msg.role == "courier" or msg.phase == "idle" or msg.phase == "done" or msg.phase == "left" then return false end
  if (msg.hold or "run") ~= "run" then return false end
  local s = tostring(msg.status)
  return not (s:find("^Waiting") or s:find("^Paused") or s:find("^Updat") or s:find("^Going back to version"))
end

local function checkOffline()
  local now = os.epoch("utc")
  local needsHelp = false
  for _, entry in pairs(turtles) do
    local offline = isOffline(entry, now)
    if offline and not entry.wasOffline then
      if not entry.msg.placeholder then ring("alarm") end
      dirty = true -- keep its last position
    end
    entry.wasOffline = offline
    -- no progress: not moved, nothing mined, same status
    local msg = entry.msg
    local sig = table.concat({ tostring(msg.mined), tostring(msg.x), tostring(msg.y), tostring(msg.z), tostring(msg.status) }, ",")
    if sig ~= entry.progressSig or not shouldWork(msg) or offline then
      entry.progressSig, entry.progressAt = sig, now
      entry.stuck = false
    elseif not entry.stuck and now - entry.progressAt > STUCK_MINUTES * 60000 then
      entry.stuck = true
      ring("alarm")
    end
    if not isParked(entry) and (offline or entry.stuck or (msg.alert and not offline)) then needsHelp = true end
  end
  -- fuel chests of an area running low
  for aid in pairs(areas) do
    local total, done = countChunks(areas[aid])
    local sum = done < total and areaSummary(aid, now)
    if sum and sum.chestHours and sum.chestHours < FUEL_WARN_HOURS and sum.chests < (sum.fuel or math.huge) then
      needsHelp = true
      if not lastFuelWarn[aid] then lastFuelWarn[aid] = now ring("alarm") end
    else
      lastFuelWarn[aid] = nil
    end
  end
  -- ring again while something still needs the player
  if needsHelp and ALARM_REPEAT_MINUTES > 0 then
    lastAlarm = lastAlarm or now
    if now - lastAlarm > ALARM_REPEAT_MINUTES * 60000 then lastAlarm = now ring("alarm") end
  else
    lastAlarm = nil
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
cardsFromHomes()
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
      offerJunk(os.epoch("utc"))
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
    local fromHub, hubVersion, exact, rollback
    while true do
      local event, id, version, ex = os.pullEvent()
      if (event == "timer" and id == timer) or event == "minerhub_check" then break end
      if event == "minerhub_hubupdate" then fromHub, hubVersion, exact = id, version, ex break end
      if event == "minerhub_rollback" then rollback = true break end
    end
    if rollback then
      updateInfo.busy = true
      os.queueEvent("minerhub_redraw")
      local ok, err = pcall(rollbackHub)
      updateInfo.busy = false
      if ok then os.reboot() end
      updateInfo.error = "rollback failed: " .. tostring(err)
      os.queueEvent("minerhub_redraw")
      wait = UPDATE_CHECK_MINUTES * 60
    elseif fromHub then
      -- everything from the other hub: its files (also kept for our own
      -- turtles), then install and restart
      updateInfo.busy = true
      os.queueEvent("minerhub_redraw")
      local ok, err = pcall(function()
        local m, problem
        if exact then m, problem = U.fetchManifestOf(hubVersion, fromHub) else m, problem = U.fetchManifest(fromHub) end
        if not m then error(problem, 0) end
        if exact then
          if m.version ~= hubVersion then error("the other hub has no files of version " .. hubVersion, 0) end
        elseif m.version < hubVersion or m.version <= VERSION then error("the other hub has no newer files", 0) end
        local contents
        contents, problem = U.collect(m, m.files, fromHub)
        if not contents then error(problem, 0) end
        local saved, why = U.saveCache(m, contents)
        if not saved then error(why, 0) end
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
    pcall(checkJunkList)
    updateInfo.busy = false
    updateInfo.checked, updateInfo.error = os.epoch("utc"), (not ok) and tostring(err) or nil
    os.queueEvent("minerhub_redraw")
    if ok and AUTO_UPDATE and cachedNewer() then os.queueEvent("minerhub_autoupdate") end
    wait = UPDATE_CHECK_MINUTES * 60
    end
  end
end

------------------------------------------------------------------ web page
-- /minerhub_web.txt (kept across updates): the address of the receiver
-- (the web app, see web/) on the first line, the key on the second. Every
-- WEB_EVERY seconds the hub sends a snapshot of everything as JSON.
local WEB_FILE, WEB_EVERY = "/minerhub_web.txt", 120

local function webConfig()
  if not fs.exists(WEB_FILE) then return nil end
  local f = fs.open(WEB_FILE, "r")
  local lines = {}
  for line in (f.readAll() .. "\n"):gmatch("([^\r\n]*)\r?\n") do
    line = line:gsub("^%s+", ""):gsub("%s+$", "")
    if line ~= "" and not line:find("^#") then lines[#lines + 1] = line end
  end
  f.close()
  if not lines[1] or not lines[1]:find("^https?://") then return nil end
  return lines[1], lines[2] or ""
end

-- Numbers JSON can carry (no NaN / infinity), rounded.
local function num(n, digits)
  if type(n) ~= "number" or n ~= n or n == math.huge or n == -math.huge then return nil end
  local m = 10 ^ (digits or 0)
  return math.floor(n * m + 0.5) / m
end

local function webSnapshot()
  local now = os.epoch("utc")
  local out = { v = 1, at = now, hub = { id = os.getComputerID(), label = os.getComputerLabel() or ("Hub #" .. os.getComputerID()), version = VERSION },
    areas = {}, turtles = {} }
  for _, aid in ipairs(sortedAreas()) do
    local a = areas[aid]
    local total, done = countChunks(a)
    local sum = areaSummary(aid, now)
    local est = sum.est
    local chunks = {}
    for key, rec in pairs(a.chunks) do
      local cx, cz = key:match("^(-?%d+),(-?%d+)$")
      if cx then
        local ch = { cx = tonumber(cx), cz = tonumber(cz), s = rec.s }
        if type(rec.st) == "table" and rec.st.top then ch.layers = rec.st.top - a.floor + 1 end
        if est and est.chunks[key] then ch.est = est.chunks[key].top - a.floor + 1 end
        if rec.s == "claimed" and turtles[rec.o] then ch.by = turtles[rec.o].msg.label end
        chunks[#chunks + 1] = ch
      end
    end
    out.areas[#out.areas + 1] = { id = aid, name = a.name, x1 = a.x1, x2 = a.x2, z1 = a.z1, z2 = a.z2, floor = a.floor,
      total = total, done = done, workers = sum.workers, eta = num(sum.eta), rel = num(sum.rel, 2),
      fuelNeed = num(sum.fuel), fuelHave = num(sum.carried + sum.chests), chestFuel = num(sum.chests),
      chestHours = num(sum.chestHours, 1), fuelName = sum.fuelName, chunks = chunks }
  end
  for _, id in ipairs(sortedTurtles()) do
    local e = turtles[id]
    local msg = e.msg
    local offline = isOffline(e, now)
    local wx, wy, wz, atHome = whereIs(e, now, offline)
    out.turtles[#out.turtles + 1] = { id = id, label = tostring(msg.label), role = msg.role == "courier" and "courier" or "miner",
      status = tostring(msg.status or ""), phase = msg.phase, alert = msg.alert and true or false, stuck = e.stuck and true or false,
      offline = offline, finished = isParked(e), placeholder = msg.placeholder and true or false,
      ago = num((now - (e.seen or 0)) / 1000), fuel = num(fuelTotal(msg)), fuelLeft = num(fuelLeft(msg)), fuelRate = num(msg.fuelRate),
      mined = num(msg.mined), area = msg.areaName, x = wx, y = wy, z = wz, atHome = atHome or false,
      storage = storagePercent(msg), version = msg.version, delivered = num(msg.delivered), trips = num(msg.trips) }
  end
  if keeperInfo then
    out.keeper = { online = keeperOnline(now), loaded = keeperInfo.loaded, max = keeperInfo.max, version = keeperInfo.version }
  end
  return out
end

-- Sending must never disturb the hub: every step is protected, the request
-- has a time limit, and when the web app is down the hub only notes the
-- error (update page) and tries again WEB_EVERY seconds later.
local WEB_TIMEOUT = 20

local function webSend(url, key)
  local okSnap, snap = pcall(webSnapshot)
  if not okSnap then return false, "cannot collect the data: " .. tostring(snap) end
  local okJson, body = pcall(textutils.serializeJSON, snap)
  if not okJson then return false, "cannot make the JSON: " .. tostring(body) end
  local headers = { ["Content-Type"] = "application/json", ["X-Miner-Key"] = key }
  local okReq, started, err = pcall(http.request, { url = url, body = body, headers = headers, method = "POST", timeout = WEB_TIMEOUT })
  if not okReq then return false, tostring(started) end
  if started == false then return false, tostring(err) end
  local timer = os.startTimer(WEB_TIMEOUT + 5)
  while true do
    local ev, a, b, c = os.pullEvent()
    if ev == "http_success" and a == url then
      pcall(b.close)
      return true
    elseif ev == "http_failure" and a == url then
      local code = c and c.getResponseCode and c.getResponseCode()
      if c then pcall(c.close) end
      if code == 403 then return false, "the web app refused the key (403)" end
      return false, code and ("the web app answered " .. code) or tostring(b or "no answer")
    elseif ev == "timer" and a == timer then
      return false, "no answer from the web app"
    end
  end
end

local function webLoop()
  sleep(10) -- first the turtles report
  while true do
    local okCfg, url, key = pcall(webConfig)
    if not okCfg then url = nil end
    webInfo.url = url
    if url and http then
      local okSend, sent, err = pcall(webSend, url, key)
      if okSend and sent then
        webInfo.ok, webInfo.error = os.epoch("utc"), nil
      else
        webInfo.error = okSend and err or tostring(sent)
      end
    elseif url then
      webInfo.error = "HTTP is switched off on this server"
    end
    sleep(WEB_EVERY)
  end
end

local ok, err = pcall(parallel.waitForAny, mainLoop, updateLoop, gpsLoop, webLoop)
if not ok and err ~= "Terminated" and U then
  -- shortly after an update: start once more, after a second crash go back
  local action = U.afterCrash("minerhub", err)
  if action then
    print(action == "retry" and "minerhub crashed after an update - restarting once ..." or "minerhub crashed again - going back to the version before ...")
    print(tostring(err))
    U.restartOnce("minerhub")
    sleep(3)
    os.reboot()
  end
end
if not ok then error(err, 0) end
