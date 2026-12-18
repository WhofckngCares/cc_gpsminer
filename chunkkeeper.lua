--[[
  chunkkeeper.lua  -  keeps the chunks of gpsminer turtles loaded
                      (runs on a COMMAND COMPUTER)

  Every gpsminer turtle tells this program which chunks it needs:
    * the chunks of its home, its storage chests and its fuel chests,
    * the chunk it is digging in,
    * before every trip: all chunks on its way (it waits until they are
      loaded, so it never drives into an unloaded chunk).
  The program loads them with "/forceload add" and removes the forceload
  with "/forceload remove" when no turtle has needed the chunk for
  RELEASE_AFTER seconds. It only ever removes forceloads that it added
  itself - chunks you forceloaded by hand stay untouched.

  To keep the chat and the server log quiet it uses as few commands as
  possible: neighbouring chunks are loaded and released together with one
  command per rectangle. The turtles also ask for their whole area at once
  (LOAD_WHOLE_AREA in gpsminer); then a job needs only a handful of
  commands. Whole areas are loaded only while all loaded chunks together
  stay within MAX_LOADED (smaller areas first); for the other areas only
  the chunks the turtles really need are loaded. To hide the remaining messages from the chat, an operator
  can run:  /gamerule commandBlockOutput false

  SETUP
    1. Place a command computer (only in creative mode / by an operator:
       /give @p computercraft:computer_command). It must be in the same
       dimension as the turtles.
    2. Attach a wireless or ender modem (ender modem recommended).
    3. Run "chunkkeeper". It also forceloads its own chunk, so it keeps
       running when nobody is near - also after a server restart. It adds
       itself to the startup (/startup/chunkkeeper.lua). If you have your
       own startup.lua, add  shell.run("chunkkeeper")  to it instead.
    4. Optional: add chunks that must always stay loaded (e.g. the GPS
       computers or the minerhub) to ALWAYS_LOADED below.

  COMMANDS
    chunkkeeper           run
    chunkkeeper release   remove all forceloads this program added, then stop
]]

------------------------------------------------------------------ settings
local MAX_LOADED     = 64       -- soft limit for all chunks loaded by this program together.
                                -- Chunks a turtle really needs (its home, the chunk it digs,
                                -- its way between them) are always loaded. Whole areas are
                                -- only loaded as long as everything stays within this limit.
local RELEASE_AFTER  = 60       -- seconds a chunk stays loaded after the last turtle needed it
local TURTLE_TIMEOUT = 20 * 60  -- forget a turtle's chunks if it has not been heard for this long
local ALWAYS_LOADED  = {
  -- block coordinates {x, z} of chunks that should always be loaded, e.g.
  -- { 120, -40 },  -- GPS computers
}
local LOAD_PROTOCOL  = "gpsminer_load"
local DATA_FILE      = "/chunkkeeper.dat"
local UPDATE_PROTOCOL = "gpsminer_update" -- update offers of minerhub (minerupdate)
local AUTOSTART      = true -- start chunkkeeper again after a restart (/startup/chunkkeeper.lua)
local UPDATER        = "/minerupdate.lua"
local VERSION        = 0 -- installed release, set by minerupdate
do
  local f = fs.exists("/.minerupdate/version") and fs.open("/.minerupdate/version", "r")
  if f then VERSION = tonumber(f.readAll()) or 0 f.close() end
end
local updateOffer, updateFailed = nil, {} -- { version, hub, exact } offered by minerhub

if not commands then
  error("chunkkeeper has to run on a command computer.", 0)
end
local modem = peripheral.find("modem", function(_, m) return m.isWireless() end)
if not modem then error("Attach a wireless or ender modem.", 0) end
rednet.open(peripheral.getName(modem))

------------------------------------------------------------------ state
-- owned:   chunks this program forceloaded (only these are ever removed)
-- turtles: id -> { label, chunks = { key = true }, seen = epoch ms }
local data = { owned = {}, turtles = {}, included = {} }
local lastNeeded = {} -- chunk key -> epoch ms when a turtle last needed it
-- Chunks that were forceloaded by someone else (read once at startup with
-- "/forceload query"): they are never added to or removed by this program.
local foreign = {}
local logLines = {}

local function now() return os.epoch("utc") end

local function save()
  local f = fs.open(DATA_FILE, "w")
  f.write(textutils.serialize(data))
  f.close()
end

local function load()
  if not fs.exists(DATA_FILE) then return end
  local f = fs.open(DATA_FILE, "r")
  local d = textutils.unserialize(f.readAll())
  f.close()
  if type(d) == "table" then
    data.owned, data.turtles, data.included = d.owned or {}, d.turtles or {}, d.included or {}
  end
end

local function log(text)
  logLines[#logLines + 1] = text
  while #logLines > 50 do table.remove(logLines, 1) end
end

local function chunkCoords(key)
  local cx, cz = key:match("^(-?%d+),(-?%d+)$")
  return tonumber(cx), tonumber(cz)
end

-- Runs /forceload for a rectangle of chunks (chunk coordinates).
local function forceloadRect(action, cx1, cz1, cx2, cz2)
  local cmd = ("forceload %s %d %d %d %d"):format(action, cx1 * 16, cz1 * 16, cx2 * 16, cz2 * 16)
  if cx1 == cx2 and cz1 == cz2 then cmd = ("forceload %s %d %d"):format(action, cx1 * 16, cz1 * 16) end
  local ok, output = commands.exec(cmd)
  return ok, output
end

local function describeRect(r)
  if r[1] == r[3] and r[2] == r[4] then return ("chunk %d,%d"):format(r[1], r[2]) end
  return ("%d chunks %d,%d..%d,%d"):format((r[3] - r[1] + 1) * (r[4] - r[2] + 1), r[1], r[2], r[3], r[4])
end

-- Splits a set of chunk keys into rectangles (each at most 256 chunks, the
-- limit of /forceload), so that one command covers many chunks.
local function rectangles(set)
  local left, list = {}, {}
  for key in pairs(set) do left[key] = true end
  local function has(cx, cz) return left[cx .. "," .. cz] end
  while next(left) do
    -- start at the smallest z, then the smallest x
    local sx, sz
    for key in pairs(left) do
      local cx, cz = chunkCoords(key)
      if not sz or cz < sz or (cz == sz and cx < sx) then sx, sz = cx, cz end
    end
    local ex = sx
    while has(ex + 1, sz) and (ex + 2 - sx) <= 256 do ex = ex + 1 end
    local ez = sz
    while (ex - sx + 1) * (ez - sz + 2) <= 256 do
      local full = true
      for cx = sx, ex do if not has(cx, ez + 1) then full = false break end end
      if not full then break end
      ez = ez + 1
    end
    for cx = sx, ex do for cz = sz, ez do left[cx .. "," .. cz] = nil end end
    list[#list + 1] = { sx, sz, ex, ez }
  end
  return list
end

------------------------------------------------------------------ loading
local function readForeign()
  local ok, output = commands.exec("forceload query")
  if not ok or type(output) ~= "table" then return end
  for _, line in ipairs(output) do
    for cx, cz in tostring(line):gmatch("%[(%-?%d+), (%-?%d+)%]") do
      local key = cx .. "," .. cz
      if not data.owned[key] then foreign[key] = true end
    end
  end
  local n = 0
  for _ in pairs(foreign) do n = n + 1 end
  if n > 0 then log(n .. " chunk(s) were already forceloaded - left alone") end
end

local myKey
local function ownChunk()
  local x, _, z = commands.getBlockPosition()
  return math.floor(x / 16) .. "," .. math.floor(z / 16)
end

-- Makes the forceloads match what the turtles need.
local function apply()
  local t = now()
  local wanted = {}
  for id, turtle in pairs(data.turtles) do
    if t - turtle.seen > TURTLE_TIMEOUT * 1000 then
      log(("Turtle %s not heard for %d min, releasing its chunks"):format(turtle.label or id, TURTLE_TIMEOUT / 60))
      data.turtles[id] = nil
    else
      for key in pairs(turtle.chunks) do wanted[key] = true end
    end
  end
  for _, xz in ipairs(ALWAYS_LOADED) do
    wanted[math.floor(xz[1] / 16) .. "," .. math.floor(xz[2] / 16)] = true
  end
  if myKey then wanted[myKey] = true end

  -- whole areas, as long as the limit allows: areas that are already loaded
  -- keep their place, then the smallest first
  local count = 0
  for _ in pairs(wanted) do count = count + 1 end
  local areas = {}
  for _, turtle in pairs(data.turtles) do
    local a = turtle.area
    if a and not areas[a.id] then
      local keys = {}
      for cx = math.floor(a.x1 / 16), math.floor(a.x2 / 16) do
        for cz = math.floor(a.z1 / 16), math.floor(a.z2 / 16) do keys[#keys + 1] = cx .. "," .. cz end
      end
      areas[a.id] = { id = a.id, keys = keys }
    end
  end
  local list = {}
  for _, a in pairs(areas) do list[#list + 1] = a end
  table.sort(list, function(a, b)
    local ia, ib = data.included[a.id] and 0 or 1, data.included[b.id] and 0 or 1
    if ia ~= ib then return ia < ib end
    if #a.keys ~= #b.keys then return #a.keys < #b.keys end
    return a.id < b.id
  end)
  local included = {}
  for _, a in ipairs(list) do
    local extra = 0
    for _, key in ipairs(a.keys) do if not wanted[key] then extra = extra + 1 end end
    if count + extra <= MAX_LOADED then
      for _, key in ipairs(a.keys) do wanted[key] = true end
      count = count + extra
      included[a.id] = true
      if not data.included[a.id] then log(("Area %s: whole area loaded (%d chunks)"):format(a.id, #a.keys)) end
    elseif data.included[a.id] then
      log(("Area %s: too many chunks, only what the turtles need"):format(a.id))
    end
  end
  data.included = included

  local changed = false
  local toAdd, toRemove = {}, {}
  for key in pairs(wanted) do
    lastNeeded[key] = t
    if not data.owned[key] and not foreign[key] then toAdd[key] = true end
  end
  for key in pairs(data.owned) do
    if not wanted[key] and t - (lastNeeded[key] or 0) > RELEASE_AFTER * 1000 then toRemove[key] = true end
  end
  for _, r in ipairs(rectangles(toAdd)) do
    local ok, output = forceloadRect("add", r[1], r[2], r[3], r[4])
    -- "add" also fails if all chunks were already loaded: they are ours now
    for cx = r[1], r[3] do for cz = r[2], r[4] do data.owned[cx .. "," .. cz] = true end end
    log("Loaded " .. describeRect(r))
    if not ok and output and output[1] and not tostring(output[1]):find("No chunks") then
      log("  " .. tostring(output[1]))
    end
    changed = true
  end
  for _, r in ipairs(rectangles(toRemove)) do
    forceloadRect("remove", r[1], r[2], r[3], r[4])
    for cx = r[1], r[3] do for cz = r[2], r[4] do data.owned[cx .. "," .. cz] = nil end end
    log("Released " .. describeRect(r))
    changed = true
  end
  if changed then save() end
end

------------------------------------------------------------------ screen
local function count(t)
  local n = 0
  for _ in pairs(t) do n = n + 1 end
  return n
end

local function draw()
  local w, h = term.getSize()
  term.setBackgroundColour(colours.black)
  term.clear()
  term.setCursorPos(1, 1)
  if term.isColour() then term.setBackgroundColour(colours.blue) end
  term.write((" Chunk keeper  %d of max %d chunks, %d whole area(s)"):format(count(data.owned), MAX_LOADED, count(data.included)) .. (" "):rep(w))
  term.setBackgroundColour(colours.black)
  local y = 3
  local t = now()
  for id, turtle in pairs(data.turtles) do
    if y > h - 6 then break end
    local keys = {}
    for key in pairs(turtle.chunks) do keys[#keys + 1] = key end
    table.sort(keys)
    term.setCursorPos(1, y)
    term.write(("%s: %d chunk(s), %ds ago"):format(turtle.label or ("#" .. id), #keys, math.floor((t - turtle.seen) / 1000)))
    term.setCursorPos(3, y + 1)
    term.write(table.concat(keys, "  "):sub(1, w - 3))
    y = y + 2
  end
  if count(data.turtles) == 0 then
    term.setCursorPos(1, y)
    term.write("No turtles yet.")
  end
  for i = 1, 4 do
    local line = logLines[#logLines - 4 + i]
    if line then
      term.setCursorPos(1, h - 4 + i)
      if term.isColour() then term.setTextColour(colours.lightGrey) end
      term.write(line:sub(1, w))
      term.setTextColour(colours.white)
    end
  end
end

------------------------------------------------------------------ main
load()

if ({ ... })[1] == "release" then
  for _, r in ipairs(rectangles(data.owned)) do
    forceloadRect("remove", r[1], r[2], r[3], r[4])
    print(("Released chunks %d,%d..%d,%d"):format(r[1], r[2], r[3], r[4]))
  end
  data.owned, data.turtles = {}, {}
  save()
  return
end

-- Starts this program after every restart: writes /startup/minerhub.lua, unless a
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

if AUTOSTART then ensureStartup("chunkkeeper") end
myKey = ownChunk()
readForeign()
-- after a restart, wait RELEASE_AFTER before releasing anything: the turtles
-- send their lists again within 30 seconds
for key in pairs(data.owned) do lastNeeded[key] = now() end
log("Keeping my own chunk " .. myKey .. " loaded")

-- commands.exec waits for its result, and events that arrive meanwhile are
-- lost for the waiting coroutine. So messages are collected by their own
-- coroutine, and a separate one wakes the worker every 10 seconds.
local inbox = {}


-- The minerupdate library (nil if not installed).
local function updater()
  if not fs.exists(UPDATER) then return nil end
  local ok, U = pcall(function() return loadfile(UPDATER)("lib") end)
  if ok and type(U) == "table" and U.block then return U end
  return nil
end

local function listen()
  while true do
    local _, sender, msg, protocol = os.pullEvent("rednet_message")
    if protocol == LOAD_PROTOCOL and type(msg) == "table" and msg.type == "need" then
      inbox[#inbox + 1] = { sender = sender, msg = msg }
      os.queueEvent("chunkkeeper_work")
    elseif protocol == UPDATE_PROTOCOL and type(msg) == "table" and msg.type == "update"
        and type(msg.version) == "number" and msg.version > VERSION and fs.exists(UPDATER)
        and not (updateFailed[msg.version] and now() - updateFailed[msg.version] < 600000) then
      local U = updater()
      if U and not U.isBlocked(msg.version) then
        updateOffer = { version = msg.version, hub = sender }
        os.queueEvent("chunkkeeper_work")
      end
    elseif protocol == UPDATE_PROTOCOL and type(msg) == "table" and msg.type == "rollback" and type(msg.to) == "number" then
      -- minerhub rolled a version back: block it, go back to msg.to
      local U = updater()
      if U then
        U.block(msg.block)
        if (VERSION > msg.to or U.isBlocked(VERSION)) and not U.isBlocked(msg.to)
            and not (updateFailed[msg.to] and now() - updateFailed[msg.to] < 600000) then
          updateOffer = { version = msg.to, hub = sender, exact = true }
          os.queueEvent("chunkkeeper_work")
        end
      end
    end
  end
end

local function ticker()
  while true do
    sleep(10)
    os.queueEvent("chunkkeeper_tick")
  end
end

local function worker()
  local lastTick = 0
  while true do
    while #inbox > 0 do
      local item = table.remove(inbox, 1)
      local set = {}
      for _, key in ipairs(item.msg.chunks or {}) do
        if type(key) == "string" and key:match("^%-?%d+,%-?%d+$") then set[key] = true end
      end
      local area = item.msg.area
      if type(area) == "table" and type(area.id) == "string"
          and tonumber(area.x1) and tonumber(area.z1) and tonumber(area.x2) and tonumber(area.z2) then
        area = { id = area.id, x1 = math.min(area.x1, area.x2), x2 = math.max(area.x1, area.x2),
                 z1 = math.min(area.z1, area.z2), z2 = math.max(area.z1, area.z2) }
      else
        area = nil
      end
      data.turtles[item.sender] = { label = item.msg.label, chunks = set, area = area, seen = now() }
      apply()
      save() -- after a restart the keeper must know what every turtle needs
      rednet.send(item.sender, { type = "loaded", seq = item.msg.seq }, LOAD_PROTOCOL)
    end
    if now() - lastTick >= 10000 then
      lastTick = now()
      apply()
      -- status for minerhub
      local perTurtle, whole = {}, {}
      for id, turtle in pairs(data.turtles) do
        perTurtle[#perTurtle + 1] = { id = id, label = turtle.label, chunks = count(turtle.chunks) }
      end
      for id in pairs(data.included) do whole[#whole + 1] = id end
      local recent = {}
      for i = math.max(1, #logLines - 3), #logLines do recent[#recent + 1] = logLines[i] end
      local U = updater()
      rednet.broadcast({ type = "keeper", loaded = count(data.owned), max = MAX_LOADED, version = VERSION,
        rolledBack = U and U.rollbackNote() or nil,
        turtles = count(data.turtles), perTurtle = perTurtle, whole = whole, log = recent }, LOAD_PROTOCOL)
    end
    if updateOffer and #inbox == 0 then
      -- update and restart: the forceloads stay, the saved data is read again
      local offer = updateOffer
      updateOffer = nil
      log("Updating to version " .. offer.version .. " ...")
      draw()
      local ok, err = pcall(function()
        local U = loadfile(UPDATER)("lib")
        local done, why = U.update({ hub = offer.hub, version = offer.version, exact = offer.exact,
          paths = { ["chunkkeeper.lua"] = "/" .. shell.getRunningProgram() } })
        if not done then error(why, 0) end
        U.restartOnce("chunkkeeper")
      end)
      if ok then
        save()
        log("Updated, restarting")
        os.reboot()
      end
      updateFailed[offer.version] = now()
      log("Update failed: " .. tostring(err))
    end
    draw()
    if #inbox == 0 then os.pullEvent() end -- woken by chunkkeeper_work / chunkkeeper_tick
  end
end

local ok, err = pcall(parallel.waitForAny, listen, ticker, worker)
if not ok and err ~= "Terminated" then
  -- shortly after an update: start once more, after a second crash go back
  local U = updater()
  local action = U and U.afterCrash("chunkkeeper", err)
  if action then
    print(tostring(err))
    print(action == "retry" and "Crashed after an update - restarting once ..." or "Crashed again - going back to the version before ...")
    U.restartOnce("chunkkeeper")
    sleep(3)
    os.reboot()
  end
end
if not ok then error(err, 0) end
