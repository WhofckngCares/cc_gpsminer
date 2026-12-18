--[[
  fuelcourier.lua  -  a turtle that brings fuel from a central storage to the
                      fuel chests of the mining turtles (gpsminer)

  WHY
    A miner can only carry one slot of fuel. Fetching it from far away would
    burn much of it on the way. The courier carries 15 slots at once (with
    blaze rods 15 x 64 x 120 = 115,200 fuel) and flies high above everything,
    so a trip of hundreds of blocks costs only about 1-2% of its load.

  SETUP
    * An advanced or normal turtle with a wireless (or ender) modem. GPS hosts
      must reach the depot, the route and the homes of the miners.
    * The depot: the turtle stands there, the central fuel chest directly
      BEHIND it (fill it with blaze rods or any other fuel). The space above
      the turtle must be free up to the cruise height.
    * Above every fuel chest of the miners (left and right of their homes) the
      space must be free up to the cruise height: the courier comes down that
      column and drops the fuel in from above. It never digs.
    * Start it with: fuelcourier   (it asks for the cruise height once and
      starts by itself after a restart)

  HOW IT DECIDES
    The miners report what is in their fuel chests (on every visit home) and
    how much fuel they use per hour of work. The courier listens to that, adds
    up chests that several turtles share, and delivers when a chest would last
    less than REFILL_HOURS of work (or holds less than LOW_FUEL while the use
    is still unknown). It fills chests up to FILL_HOURS of work. It takes as
    many chests as possible on one trip, the nearest one first.

  MINERHUB
    The courier has its own card: trip, cargo, next deliveries, and buttons
    [Pause]/[Go on], [Home] and [Deliver] (a trip now, to every chest that is
    not full for FILL_HOURS). It is updated by minerupdate like the miners.

  COMMANDS
    fuelcourier          start (or continue)
    fuelcourier reset    forget the depot and the settings
]]

------------------------------------------------------------------ settings
local REFILL_HOURS    = 2     -- deliver when a fuel chest lasts less than this (hours of work)
local FILL_HOURS      = 8     -- fill a chest up to this many hours of work
local LOW_FUEL        = 3000  -- deliver below this while the fuel use is not known yet
local MIN_DELIVERY    = 32    -- items: smaller deliveries are not worth a trip
local CHECK_EVERY     = 60    -- seconds between looks at the fuel chests (at the depot)
local OWN_RESERVE     = 400   -- fuel the courier keeps on top of a trip
local CLIMB_OVER      = 24    -- how far above the cruise height it climbs around obstacles
local BLOCKED_RETRY   = 3600  -- seconds before a chest with a blocked column is tried again
local STATUS_INTERVAL = 5
local CHUNK           = 16
local KEEPER_PATIENCE = 600

local PROTOCOL        = "gpsminer"        -- status messages (miners and minerhub)
local CMD_PROTOCOL    = "gpsminer_cmd"    -- commands from minerhub
local LOAD_PROTOCOL   = "gpsminer_load"   -- chunkkeeper
local UPDATE_PROTOCOL = "gpsminer_update" -- updates (minerupdate)
local UPDATER         = "/minerupdate.lua"
local STATE_FILE      = "/.fuelcourier_state"
local PROTO           = 2
local VERSION = 0
do
  local f = fs.exists("/.minerupdate/version") and fs.open("/.minerupdate/version", "r")
  if f then VERSION = tonumber(f.readAll()) or 0 f.close() end
end

local FUEL_VALUES = {
  ["minecraft:coal"] = 80, ["minecraft:charcoal"] = 80, ["minecraft:coal_block"] = 800,
  ["minecraft:lava_bucket"] = 1000, ["minecraft:blaze_rod"] = 120, ["minecraft:dried_kelp_block"] = 200,
}

local DX = { [0] = 0, 1, 0, -1 }
local DZ = { [0] = -1, 0, 1, 0 }
local DIR_NAMES = { [0] = "north", "east", "south", "west" }

local args = { ... }
local ID = os.getComputerID()
local F = {}
local S           -- saved: depot {x,y,z,facing}, cruise, trips, delivered, known, blocked
local pos         -- {x, y, z}, facing in S? no: kept here
local facing
local modem
local status = { text = "Starting", alert = false }
local miners = {} -- id -> { msg, seen }: status messages of the miners
local plan = {}   -- the stops of the current or next trip (for minerhub)
local hold = nil  -- nil, "pause", "home"
local forceTrip = false
local lastReply, lastReplyId
local keeper = { id = nil, seq = 0, ack = 0, need = {}, sent = 0 }
local updateState = { failed = {} }

------------------------------------------------------------------ basics
local function now() return os.epoch("utc") end

function F.save()
  local f = fs.open(STATE_FILE, "w")
  f.write(textutils.serialize(S))
  f.close()
end

function F.load()
  if not fs.exists(STATE_FILE) then return nil end
  local f = fs.open(STATE_FILE, "r")
  local data = textutils.unserialize(f.readAll())
  f.close()
  if type(data) == "table" and type(data.depot) == "table" then return data end
  return nil
end

function F.setStatus(text, alert)
  status.text, status.alert = text, alert or false
  print(text)
end

function F.chunkKey(x, z) return math.floor(x / CHUNK) .. "," .. math.floor(z / CHUNK) end
function F.chestKey(c) return c.x .. "," .. c.y .. "," .. c.z end

function F.locate()
  for _ = 1, 3 do
    local x, y, z = gps.locate(2)
    if x then return math.floor(x + 0.5), math.floor(y + 0.5), math.floor(z + 0.5) end
  end
  return nil
end

------------------------------------------------------------------ chunk keeper
function F.sendNeed()
  if not modem then return end
  local list = {}
  for key in pairs(keeper.need) do list[#list + 1] = key end
  pcall(rednet.broadcast, { type = "need", seq = keeper.seq, chunks = list,
    label = os.getComputerLabel() or ("Courier " .. ID) }, LOAD_PROTOCOL)
  keeper.sent = os.clock()
end

-- The chunks the courier needs now: the depot, where it is, and the chunks
-- along the next `ahead` blocks in direction d (nil: none).
function F.requestChunks(d, ahead)
  local set = {}
  set[F.chunkKey(S.depot.x, S.depot.z)] = true
  set[F.chunkKey(pos.x, pos.z)] = true
  if d then
    for i = 1, ahead or 0 do set[F.chunkKey(pos.x + DX[d] * i, pos.z + DZ[d] * i)] = true end
  end
  local same = true
  for key in pairs(set) do if not keeper.need[key] then same = false end end
  for key in pairs(keeper.need) do if not set[key] then same = false end end
  if same then return end
  keeper.need = set
  keeper.seq = keeper.seq + 1
  F.sendNeed()
  if keeper.id then
    local start, lastSend = os.clock(), os.clock()
    while keeper.ack < keeper.seq do
      if os.clock() - start > KEEPER_PATIENCE then keeper.id = nil break end
      if os.clock() - lastSend > 10 then F.sendNeed() lastSend = os.clock() end
      sleep(0.3)
    end
  end
end

------------------------------------------------------------------ moving (never digs)
local function tryMove(move, attack)
  for _ = 1, 20 do
    if move() then return true end
    if attack and attack() then sleep(0.2) else return false end -- a mob in the way
  end
  return false
end

function F.turnTo(d)
  while facing ~= d do
    if (d - facing) % 4 == 1 then turtle.turnRight() facing = (facing + 1) % 4
    else turtle.turnLeft() facing = (facing + 3) % 4 end
  end
end

function F.up()
  if not tryMove(turtle.up, turtle.attackUp) then return false end
  pos.y = pos.y + 1
  return true
end

function F.down()
  if not tryMove(turtle.down, turtle.attackDown) then return false end
  pos.y = pos.y - 1
  return true
end

-- One block forward; waits a while if the next chunk is not loaded yet.
function F.forward()
  for attempt = 1, 30 do
    if tryMove(turtle.forward, turtle.attack) then
      pos.x, pos.z = pos.x + DX[facing], pos.z + DZ[facing]
      return true
    end
    if turtle.detect() then return false end -- a block: the caller climbs over it
    sleep(1) -- nothing there: probably an unloaded chunk
    if attempt % 5 == 0 then F.sendNeed() end
  end
  return false
end

-- Finds the facing by moving (forward or backward) and asking GPS.
-- Returns the facing, or nil and why not.
function F.findFacing()
  local x, _, z = F.locate()
  if not x then return nil, "no GPS signal" end
  local function measure(sign)
    local x2, _, z2 = F.locate()
    if not x2 then return nil, "no GPS signal after the test move" end
    local dx, dz = (x2 - x) * sign, (z2 - z) * sign
    for d = 0, 3 do if DX[d] == dx and DZ[d] == dz then return d end end
    return nil, "GPS gave a strange position (are the GPS hosts' coordinates right?)"
  end
  local okF, whyF = turtle.forward()
  if okF then
    local d, why = measure(1)
    turtle.back()
    return d, why
  end
  local okB, whyB = turtle.back()
  if okB then
    local d, why = measure(-1)
    turtle.forward()
    return d, why
  end
  return nil, ("cannot move forward (%s) or back (%s)"):format(tostring(whyF), tostring(whyB))
end

-- Fuel to start with: the fuel items in the inventory only count once they
-- are burnt. Burns up to START_FUEL (the rest stays cargo).
local START_FUEL = 1000
function F.startFuel()
  if turtle.getFuelLevel() == "unlimited" or turtle.getFuelLevel() >= 200 then return end
  F.refuelTo(START_FUEL)
  if turtle.getFuelLevel() < 20 then
    error("The courier has no fuel. Put fuel (e.g. blaze rods) into it and start it again.", 0)
  end
  print(("Burnt fuel from the inventory: fuel level %d."):format(turtle.getFuelLevel()))
end

-- Flies at cruise height (or higher, around obstacles) to column x, z.
function F.flyTo(x, z)
  while pos.y < S.cruise do
    if not F.up() then return false, ("blocked above %d %d %d"):format(pos.x, pos.y, pos.z) end
  end
  for _, axis in ipairs({ "x", "z" }) do
    local target = axis == "x" and x or z
    while pos[axis] ~= target do
      local d
      if axis == "x" then d = target > pos.x and 1 or 3 else d = target > pos.z and 2 or 0 end
      F.turnTo(d)
      F.requestChunks(d, 3 * CHUNK)
      if not F.forward() then
        -- something in the way: go higher (never dig)
        if pos.y >= S.cruise + CLIMB_OVER or not F.up() then
          return false, ("no way past %d %d %d"):format(pos.x + DX[d], pos.y, pos.z + DZ[d])
        end
      elseif pos.y > S.cruise and not turtle.detectDown() then
        F.down() -- back down to the cruise height when there is room
      end
    end
  end
  return true
end

-- Down the column to just above y (the chest). Returns false at a block.
function F.descendTo(y)
  F.requestChunks()
  while pos.y > y + 1 do
    if not F.down() then return false end
  end
  return true
end

function F.ascend()
  while pos.y < S.cruise do
    if not F.up() then return false end
  end
  return true
end

------------------------------------------------------------------ inventory
function F.cargo()
  local count, name, fuel = 0, nil, 0
  for slot = 1, 16 do
    local item = turtle.getItemDetail(slot)
    if item and FUEL_VALUES[item.name] then
      count, name = count + item.count, name or item.name
      fuel = fuel + item.count * FUEL_VALUES[item.name]
    end
  end
  return count, name, fuel
end

-- Burns cargo until the fuel level reaches target.
function F.refuelTo(target)
  if turtle.getFuelLevel() == "unlimited" then return true end
  target = math.min(target, turtle.getFuelLimit())
  for slot = 16, 1, -1 do
    if turtle.getFuelLevel() >= target then break end
    local item = turtle.getItemDetail(slot)
    if item and FUEL_VALUES[item.name] then
      turtle.select(slot)
      local per = FUEL_VALUES[item.name]
      local n = math.min(item.count, math.ceil((target - turtle.getFuelLevel()) / per))
      turtle.refuel(n)
    end
  end
  turtle.select(1)
  return turtle.getFuelLevel() >= target
end

-- What fuel the depot chest has: count and item name (the most common).
function F.depotStock()
  local chest = peripheral.wrap("front")
  if not (chest and chest.list) then return 0, nil end
  local ok, items = pcall(chest.list)
  if not ok or type(items) ~= "table" then return 0, nil end
  local counts = {}
  for _, item in pairs(items) do
    if FUEL_VALUES[item.name] then counts[item.name] = (counts[item.name] or 0) + item.count end
  end
  local best, n = nil, 0
  for name, c in pairs(counts) do if c > n then best, n = name, c end end
  return n, best
end

-- Takes up to `want` items of `name` from the depot chest (in front).
function F.loadCargo(name, want)
  local chest = peripheral.wrap("front")
  if not (chest and chest.list and chest.pushItems) then return 0 end
  local got = 0
  for _ = 1, 40 do
    local have = F.cargo()
    if have >= want then break end
    local ok, items = pcall(chest.list)
    if not ok or type(items) ~= "table" then break end
    local from
    for slot, item in pairs(items) do
      if item.name == name then from = slot break end
    end
    if not from then break end
    local function freeSlot(except)
      for s = 1, 16 do
        if s ~= except and turtle.getItemCount(s) == 0 then return s end
      end
      return nil
    end
    -- the wanted stack into chest slot 1 (suck takes slot 1 first); something
    -- else in slot 1 is parked in the turtle meanwhile and put back
    local parked
    if from ~= 1 then
      if items[1] then
        parked = freeSlot()
        if not parked then break end
        turtle.select(parked)
        if not turtle.suck() then break end
      end
      pcall(chest.pushItems, peripheral.getName(chest), from, nil, 1)
    end
    local slot
    for s = 1, 16 do
      local item = turtle.getItemDetail(s)
      if s ~= parked and (not item or (item.name == name and turtle.getItemSpace(s) > 0)) then slot = s break end
    end
    local n = 0
    if slot then
      turtle.select(slot)
      n = math.min(want - have, turtle.getItemSpace(slot))
      if n > 0 and turtle.suck(n) then got = got + n else n = 0 end
    end
    if parked then
      turtle.select(parked)
      turtle.drop()
    end
    if n == 0 then break end
  end
  turtle.select(1)
  return got
end

-- Puts back cargo of other kinds than `keep` (and anything that is not fuel).
function F.unloadOther(keep)
  for slot = 1, 16 do
    local item = turtle.getItemDetail(slot)
    if item and item.name ~= keep then
      turtle.select(slot)
      turtle.drop()
    end
  end
  turtle.select(1)
end

------------------------------------------------------------------ what to deliver
-- The fuel chests the miners reported (shared ones once), with the newest
-- content (theirs or ours after a delivery), the working turtles using
-- them and their fuel use per hour together.
function F.fuelChests()
  local chests, t = {}, now()
  for id, m in pairs(miners) do
    local msg = m.msg
    local working = msg.phase ~= "done" and msg.phase ~= "left" and msg.phase ~= "idle" and (t - m.seen) < 120000
    for _, ch in ipairs(type(msg.fuelChests) == "table" and msg.fuelChests or {}) do
      if type(ch.x) == "number" and type(ch.y) == "number" and type(ch.z) == "number" and type(ch.fuel) == "number" then
        local key = F.chestKey(ch)
        local info = chests[key]
        if not info then
          info = { x = ch.x, y = ch.y, z = ch.z, users = {}, rate = 0, fuel = ch.fuel, at = ch.at or 0 }
          chests[key] = info
        elseif (ch.at or 0) > info.at then
          info.fuel, info.at = ch.fuel, ch.at or 0
        end
        if working then
          info.users[#info.users + 1] = msg.label or ("#" .. id)
          info.rate = info.rate + (msg.fuelRate or 0)
        end
      end
    end
  end
  -- what we found there ourselves (newer than the miners' last look)
  for key, k in pairs(S.known or {}) do
    local info = chests[key]
    if info and k.at > info.at then info.fuel, info.at = k.fuel, k.at end
  end
  return chests
end

-- The chests to fill now, most urgent first, with the fuel each one wants.
function F.needs(force)
  local list, t = {}, now()
  for key, info in pairs(F.fuelChests()) do
    local blockedAt = S.blocked and S.blocked[key]
    if #info.users > 0 and not (blockedAt and t - blockedAt < BLOCKED_RETRY * 1000) then
      local hours = info.rate > 0 and info.fuel / info.rate or nil
      local wantFuel
      if hours then
        if hours < REFILL_HOURS or (force and hours < FILL_HOURS) then wantFuel = info.rate * FILL_HOURS - info.fuel end
      elseif info.fuel < LOW_FUEL or force then
        wantFuel = LOW_FUEL * 2 - info.fuel
      end
      if wantFuel and wantFuel > 0 then
        info.key, info.wantFuel, info.hours = key, wantFuel, hours or 0
        list[#list + 1] = info
      end
    end
  end
  table.sort(list, function(a, b) return a.hours < b.hours end)
  return list
end

local function dist(a, b) return math.abs(a.x - b.x) + math.abs(a.z - b.z) end

-- Picks the stops for one trip (as much as the cargo allows) and puts them in
-- a short order (always the nearest next). Returns stops, items, fuel needed.
function F.planTrip(name, stock, force)
  local value = FUEL_VALUES[name] or 120
  local capacity = 15 * 64
  local stops, items = {}, 0
  for _, info in ipairs(F.needs(force)) do
    local n = math.max(MIN_DELIVERY, math.ceil(info.wantFuel / value))
    n = math.min(n, capacity - items, stock - items)
    if n >= MIN_DELIVERY or (n > 0 and info.fuel == 0) then
      stops[#stops + 1] = { x = info.x, y = info.y, z = info.z, key = info.key, items = n, users = info.users }
      items = items + n
    end
    if items >= capacity or items >= stock then break end
  end
  if #stops == 0 then return nil end
  -- nearest next
  local ordered, here, left = {}, S.depot, stops
  while #left > 0 do
    local best, bestD
    for i, s in ipairs(left) do
      local d = dist(here, s)
      if not bestD or d < bestD then best, bestD = i, d end
    end
    local s = table.remove(left, best)
    ordered[#ordered + 1] = s
    here = s
  end
  -- fuel for the whole trip: up, along, down and up at every stop, back, down
  local need, at = 0, { x = S.depot.x, z = S.depot.z }
  need = need + (S.cruise - S.depot.y) * 2
  for _, s in ipairs(ordered) do
    need = need + dist(at, s) + (S.cruise - s.y) * 2
    at = s
  end
  need = need + dist(at, S.depot)
  need = math.floor(need * 1.2) + OWN_RESERVE
  return ordered, items, need
end

------------------------------------------------------------------ a trip
function F.atDepot()
  return pos.x == S.depot.x and pos.y == S.depot.y and pos.z == S.depot.z
end

function F.faceDepotChest() F.turnTo((S.depot.facing + 2) % 4) end

function F.goDepot()
  if F.atDepot() then return true end
  F.setStatus("Flying back to the depot")
  local ok, err = F.flyTo(S.depot.x, S.depot.z)
  if not ok then return false, err end
  if not F.descendTo(S.depot.y - 1) then return false, "the depot column is blocked" end
  return F.atDepot()
end

-- Drops up to `n` items into the chest below; returns how many went in and
-- the fuel now in the chest.
function F.deliver(stop)
  local chest = peripheral.wrap("bottom")
  if not chest then return 0, nil end
  local given = 0
  for slot = 1, 16 do
    if given >= stop.items then break end
    local item = turtle.getItemDetail(slot)
    if item and FUEL_VALUES[item.name] then
      turtle.select(slot)
      local before = item.count
      if not turtle.dropDown(math.min(before, stop.items - given)) then break end
      given = given + before - turtle.getItemCount(slot)
    end
  end
  turtle.select(1)
  local fuel = 0
  local ok, items = pcall(chest.list)
  if ok and type(items) == "table" then
    for _, item in pairs(items) do
      if FUEL_VALUES[item.name] then fuel = fuel + item.count * FUEL_VALUES[item.name] end
    end
  end
  return given, fuel
end

function F.trip(force)
  F.faceDepotChest()
  local stock, name = F.depotStock()
  local have, haveName = F.cargo()
  if haveName and haveName ~= name and stock > 0 then
    F.unloadOther(name) -- a different fuel than the depot has now
    have = 0
  end
  name = name or haveName
  if not name then
    if not S.warnedEmpty then
      F.setStatus("The depot chest has no fuel!", true)
      S.warnedEmpty = true
    end
    return false
  end
  S.warnedEmpty = nil
  local stops, items, need = F.planTrip(name, stock + have, force)
  if not stops then return false end
  plan = stops
  F.setStatus(("Loading %d %s for %d chest(s)"):format(items, name:gsub("^minecraft:", ""), #stops))
  local ownItems = math.max(0, math.ceil((need - turtle.getFuelLevel()) / FUEL_VALUES[name]))
  F.loadCargo(name, items + ownItems)
  if not F.refuelTo(need) then
    F.setStatus("Not enough fuel at the depot for this trip", true)
    plan = {}
    return false
  end
  local cargo = F.cargo()
  if cargo < items then
    -- less than planned: deliver what there is, the most urgent first
    local left = cargo
    for _, s in ipairs(stops) do
      s.items = math.min(s.items, left)
      left = left - s.items
    end
  end
  S.trips = (S.trips or 0) + 1
  F.save()
  for i, stop in ipairs(stops) do
    if F.cargo() == 0 then break end -- nothing left to give
    if stop.items > 0 and not hold then
      F.setStatus(("Flying to %d %d %d (%d/%d)"):format(stop.x, stop.y, stop.z, i, #stops))
      local ok, err = F.flyTo(stop.x, stop.z)
      if not ok then
        F.setStatus("Trip stopped: " .. err, true)
        break
      end
      if F.descendTo(stop.y) and peripheral.hasType("bottom", "inventory") then
        local given, fuel = F.deliver(stop)
        S.known = S.known or {}
        S.known[stop.key] = { fuel = fuel or 0, at = now() }
        S.delivered = (S.delivered or 0) + given * (FUEL_VALUES[name] or 0)
        print(("Delivered %d to %d %d %d (now %d fuel there)"):format(given, stop.x, stop.y, stop.z, fuel or 0))
      else
        S.blocked = S.blocked or {}
        S.blocked[stop.key] = now()
        F.setStatus(("The column above the fuel chest at %d %d %d is blocked at y %d"):format(stop.x, stop.y, stop.z, pos.y - 1), true)
      end
      stop.done = true
      F.save()
      if not F.ascend() then
        F.setStatus(("Cannot climb up at %d %d %d"):format(pos.x, pos.y, pos.z), true)
        break
      end
    end
  end
  plan = {}
  local ok, err = F.goDepot()
  if not ok then
    F.setStatus("Cannot get back to the depot: " .. tostring(err), true)
    return false
  end
  F.faceDepotChest()
  F.setStatus("Back at the depot")
  return true
end

------------------------------------------------------------------ updates

-- The minerupdate library (nil if not installed).
local function updater()
  if not fs.exists(UPDATER) then return nil end
  local ok, U = pcall(function() return loadfile(UPDATER)("lib") end)
  if ok and type(U) == "table" and U.block then return U end
  return nil
end

function F.installUpdate()
  local version, hub, exact = updateState.want, updateState.hub, updateState.exact
  updateState.want, updateState.exact = nil, nil
  updateState.text = (exact and "going back to v" or "updating to v") .. version
  F.setStatus((exact and "Going back to version " or "Updating to version ") .. version)
  local ok, err = pcall(function()
    local loader, problem = loadfile(UPDATER)
    if not loader then error(problem, 0) end
    local U = loader("lib")
    local done, why = U.update({ hub = hub, version = version, exact = exact,
      paths = { ["fuelcourier.lua"] = "/" .. shell.getRunningProgram() } })
    if not done then error(why, 0) end
    U.restartOnce("fuelcourier")
  end)
  if ok then
    F.setStatus("Updated, restarting")
    sleep(1)
    os.reboot()
  end
  updateState.failed[version] = os.clock()
  updateState.text = "update failed: " .. tostring(err)
  F.setStatus("Update failed: " .. tostring(err), true)
end

------------------------------------------------------------------ status and messages
function F.statusMessage()
  local count, name, fuel = F.cargo()
  local stops = {}
  for _, s in ipairs(plan) do
    if not s.done then stops[#stops + 1] = { x = s.x, y = s.y, z = s.z, items = s.items } end
  end
  return {
    label = os.getComputerLabel() or ("Courier " .. ID),
    role = "courier",
    status = status.text, alert = status.alert or nil,
    phase = "courier",
    hold = hold or "run",
    fuel = turtle.getFuelLevel(),
    x = pos and pos.x, y = pos and pos.y, z = pos and pos.z, facing = facing,
    home = S and S.depot,
    cargo = count, cargoName = name, cargoFuel = fuel,
    plan = stops,
    trips = S and S.trips or 0, delivered = S and S.delivered or 0,
    version = VERSION, proto = PROTO,
    update = updateState.text,
    rolledBack = (function() local U = updater() return U and U.rollbackNote() or nil end)(),
    reply = lastReply, replyId = lastReplyId,
  }
end

function F.sendStatus()
  if modem then pcall(rednet.broadcast, F.statusMessage(), PROTOCOL) end
end

function F.reply(text, id) lastReply, lastReplyId = text, id F.sendStatus() end

function F.listener()
  while true do
    local _, sender, msg, protocol = os.pullEvent("rednet_message")
    if type(msg) == "table" then
      if protocol == PROTOCOL and msg.label and msg.role ~= "courier" then
        miners[sender] = { msg = msg, seen = now() }
      elseif protocol == LOAD_PROTOCOL and msg.type == "loaded" then
        keeper.id = sender
        if type(msg.seq) == "number" and msg.seq > keeper.ack then keeper.ack = msg.seq end
      elseif protocol == CMD_PROTOCOL then
        if msg.hold ~= nil then
          local h = msg.hold
          if h == "run" then h = nil end
          if h == nil or h == "pause" or h == "home" then hold = h end
          os.queueEvent("fuelcourier_wake")
        elseif msg.action and msg.id and msg.id ~= lastReplyId then
          if msg.action == "deliver" then
            forceTrip = true
            os.queueEvent("fuelcourier_wake")
            F.reply("Delivering to every chest that is not full ...", msg.id)
          else
            F.reply("The courier does not know this command.", msg.id)
          end
        end
      elseif protocol == UPDATE_PROTOCOL and msg.type == "update" and type(msg.version) == "number"
          and msg.version > VERSION and fs.exists(UPDATER) then
        local failedAt = updateState.failed[msg.version]
        local U = updater()
        if not (failedAt and os.clock() - failedAt < 600) and U and not U.isBlocked(msg.version) then
          updateState.want, updateState.hub = msg.version, sender
          os.queueEvent("fuelcourier_wake")
        end
      elseif protocol == UPDATE_PROTOCOL and msg.type == "rollback" and type(msg.to) == "number" then
        local U = updater()
        if U then
          U.block(msg.block)
          local failedAt = updateState.failed[msg.to]
          if (VERSION > msg.to or U.isBlocked(VERSION)) and not U.isBlocked(msg.to)
              and not (failedAt and os.clock() - failedAt < 600) and updateState.want ~= msg.to then
            updateState.want, updateState.hub, updateState.exact = msg.to, sender, true
            os.queueEvent("fuelcourier_wake")
          end
        end
      end
    end
  end
end

function F.reporter()
  while true do
    F.sendStatus()
    if next(keeper.need) and os.clock() - keeper.sent >= 30 then F.sendNeed() end
    sleep(STATUS_INTERVAL)
  end
end

-- Sleeps up to `seconds`, wakes early for commands and update offers.
function F.wait(seconds)
  local timer = os.startTimer(seconds)
  while true do
    local event, p1 = os.pullEvent()
    if event == "fuelcourier_wake" or (event == "timer" and p1 == timer) then return end
  end
end

------------------------------------------------------------------ setup and main loop
function F.installStartup()
  if fs.exists("/startup.lua") then
    -- a startup file of the player: not changed (CraftOS ignores /startup then)
    local f = fs.open("/startup.lua", "r")
    local text = f and f.readAll() or ""
    if f then f.close() end
    if not text:find("fuelcourier", 1, true) then
      print('Note: add  shell.run("fuelcourier")  to your startup.lua,')
      print("so the courier starts again after a restart.")
    end
    return
  end
  if not fs.isDir("/startup") then fs.makeDir("/startup") end
  local f = fs.open("/startup/fuelcourier.lua", "w")
  f.write('shell.run("' .. shell.getRunningProgram() .. '")\n')
  f.close()
end

function F.setup()
  term.clear()
  term.setCursorPos(1, 1)
  print("Fuel courier setup")
  print("")
  print("The turtle stands at its depot, the central")
  print("fuel chest directly behind it, and the space")
  print("above it free.")
  print("")
  local x, y, z = F.locate()
  if not x then error("No GPS signal. GPS hosts are needed.", 0) end
  pos = { x = x, y = y, z = z }
  print("Finding the direction (moves one block) ...")
  local why
  facing, why = F.findFacing()
  if not facing and turtle.up() then
    -- go up one and try there
    facing, why = F.findFacing()
    turtle.down()
  end
  if not facing then error("Cannot find the direction: " .. tostring(why), 0) end
  F.turnTo((facing + 2) % 4)
  if not peripheral.hasType("front", "inventory") then
    F.turnTo((facing + 2) % 4)
    error("There is no chest behind the turtle.", 0)
  end
  local depotFacing = (facing + 2) % 4
  F.turnTo(depotFacing)
  local cruise
  repeat
    write(("Cruise height (y, above everything; default %d): "):format(math.max(200, y + 40)))
    local answer = read()
    cruise = answer == "" and math.max(200, y + 40) or tonumber(answer)
    if not cruise or cruise <= y + 3 then print("Please a number higher than the depot.") cruise = nil end
  until cruise
  S = { depot = { x = x, y = y, z = z, facing = depotFacing }, cruise = math.floor(cruise), trips = 0, delivered = 0, known = {}, blocked = {} }
  F.save()
  F.installStartup()
  print(("Depot %d %d %d, facing %s, cruise height %d."):format(x, y, z, DIR_NAMES[depotFacing], S.cruise))
end

-- After a restart: where are we, which way do we face; back to the depot.
function F.resume()
  local x, y, z = F.locate()
  if not x then error("No GPS signal. GPS hosts are needed.", 0) end
  pos = { x = x, y = y, z = z }
  F.setStatus(("Continuing: depot %d %d %d"):format(S.depot.x, S.depot.y, S.depot.z))
  local why
  if F.atDepot() then
    facing, why = F.findFacing()
    if not facing and turtle.up() then
      facing, why = F.findFacing()
      turtle.down()
    end
  else
    -- somewhere on a trip: up to the cruise height, there the direction
    F.ascend()
    facing, why = F.findFacing()
    if not facing and F.up() then facing, why = F.findFacing() end
  end
  if not facing then error("Cannot find the direction of the turtle: " .. tostring(why), 0) end
  local ok, err = F.goDepot()
  if not ok then error("Cannot get back to the depot: " .. tostring(err), 0) end
  F.faceDepotChest()
end

function F.main()
  F.startFuel()
  if S then F.resume() else F.setup() end
  local lastCheck = -1e9
  while true do
    if hold == "pause" then
      F.setStatus("Paused")
      while hold == "pause" do F.wait(5) end
    end
    if updateState.want and F.atDepot() then F.installUpdate() end
    if not F.atDepot() then
      local ok, err = F.goDepot()
      if not ok then F.setStatus("Cannot get back to the depot: " .. tostring(err), true) F.wait(60) end
    end
    if hold == "home" then
      F.setStatus("Waiting at the depot")
      F.wait(5)
    elseif forceTrip or os.clock() - lastCheck >= CHECK_EVERY then
      lastCheck = os.clock()
      local force = forceTrip
      forceTrip = false
      F.faceDepotChest()
      if not F.trip(force) then
        if not status.alert then
          local count = #F.needs(false)
          F.setStatus(count == 0 and "Waiting: all fuel chests are fine" or ("Waiting: %d chest(s) need fuel"):format(count))
        end
      end
    else
      F.wait(5)
    end
  end
end

------------------------------------------------------------------ start
local command = args[1] or "start"
if command == "reset" then
  if fs.exists(STATE_FILE) then fs.delete(STATE_FILE) end
  if fs.exists("/startup/fuelcourier.lua") then fs.delete("/startup/fuelcourier.lua") end
  print("The depot and the settings are forgotten.")
  return
end
if command ~= "start" then error("Unknown command. Try: fuelcourier, fuelcourier reset", 0) end

modem = peripheral.find("modem", function(_, m) return m.isWireless() end)
if not modem then error("The courier needs a wireless or ender modem.", 0) end
rednet.open(peripheral.getName(modem))
S = F.load()
local ok, err
parallel.waitForAny(function()
  ok, err = pcall(F.main)
end, F.listener, F.reporter)
if not ok then
  if tostring(err) ~= "Terminated" then
    -- shortly after an update: start once more, after a second crash go back
    local U = updater()
    local action = U and U.afterCrash("fuelcourier", err)
    if action then
      F.setStatus(action == "retry" and "Crashed after an update - restarting" or "Crashed again - going back a version", true)
      F.sendStatus()
      print(tostring(err))
      U.restartOnce("fuelcourier")
      sleep(3)
      os.reboot()
    end
  end
  F.setStatus("Stopped: " .. tostring(err), true)
  F.sendStatus()
  error(err, 0)
end
