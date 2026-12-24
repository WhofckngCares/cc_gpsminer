--[[
  gpsminer.lua  -  removes whole mountains with CC: Tweaked mining turtles,
                   using GPS. Several turtles can work on the same area.

  WHAT YOU NEED
    * A mining turtle with a wireless modem (or ender modem): craft the
      mining turtle together with the modem.
    * A working GPS network (4 GPS host computers) that reaches the area.
    * A chest directly BEHIND the turtle for the mined blocks. More chests
      can be stacked on top of it.
    * Optional: chests to the LEFT and RIGHT of the turtle with fuel
      (coal, charcoal, lava buckets, dried kelp blocks, ...) and torches.

  HOW TO START
    1. Put the turtle just OUTSIDE the area you want to remove, at the
       height of the lowest layer you want to dig (or higher), facing INTO
       the area. Put the chest behind it.
    2. Put some fuel into the turtle and run:   gpsminer
    3. Answer the questions. To create an area you need the X and Z
       coordinates of two opposite corners (press F3 in Minecraft).
    More turtles: set them up the same way at their own spot along the edge
    of the area, run gpsminer and choose "Join". Or press [Join area] in the
    minerhub program.

  CHUNK LOADING (optional)
    Run "chunkkeeper" on a command computer with a modem. The turtles tell
    it which chunks they need (home, chests, the chunk they dig in, and
    every chunk on their way before they drive), and it keeps exactly those
    chunks loaded with /forceload - so the turtles keep working when nobody
    is near.

  WHILE IT WORKS
    The turtle's screen shows its progress and a map of the area's chunks.
    When you press a key or click on its screen, the turtle stays where it
    is until you have not touched it for UI_HOLD_SECONDS ([C] = go on now).
    Click the buttons at the bottom (advanced turtle) or press the keys:
      P = pause   C = continue   H = go home and wait
      F twice = this chunk is done   L twice = leave the area (go home, stop)
    After a server restart or when its chunk was unloaded, the turtle
    continues on its own.

  UPDATES
    With minerupdate installed (see minerupdate.lua), minerhub offers new
    versions to the turtle. It finishes its current move, drives home,
    unloads, updates, restarts and continues its job.

  COMMANDS
    gpsminer           start (setup questions, or continue a saved job)
    gpsminer resume    continue the saved job without asking
    gpsminer reset     forget the saved job

  HOW IT WORKS
    * The area is split along the real Minecraft chunks. Every turtle takes
      the free chunk closest to its home, marks it as its own and tells the
      other turtles (they share the list over the modem).
    * A chunk is dug in passes from the bottom up. One pass digs 3 layers:
      the turtle moves through the middle one and digs above and below.
      After EMPTY_LAYERS_TO_STOP empty layers the chunk is done.
    * Then it sweeps the floor of the chunk for fallen sand/gravel, places
      torches on the floor (if it has torches) and takes the next chunk.
    * When finished (or stuck) the turtle keeps telling minerhub where it is,
      until a key is pressed on it, so a hub that was off still shows it.
    * Mined leaf litter, sticks, saplings and dead bushes are burnt as extra
      fuel (BURN_BONUS_FUEL); the fuel in the fuel slot stays untouched.
    * The area can be made bigger in minerhub ([Edit area]); the turtles
      take the new outline over and also dig the new part.
    * Water and lava sources inside the area are removed, liquids in the
      walls are sealed with cobblestone (or other filler blocks).
    * The turtle never digs outside the area. It drives through the area
      at 1 or 2 blocks above the lowest layer and waits for, or dodges,
      other turtles.
]]

local args = { ... }
-- All functions of the program live in this table. (Lua allows only 200
-- local variables per file, so they are not separate locals.)
local F = {}

------------------------------------------------------------------ settings
local EMPTY_LAYERS_TO_STOP = 6     -- a chunk is done after this many empty layers
local MAX_SWEEP_LAPS       = 10    -- give up sweeping a floor after this many laps
local FUEL_SLOT            = 16    -- bottom-right slot
local LAST_STORAGE_SLOT    = 15    -- last slot that holds mined blocks
local FUEL_RESERVE         = 20    -- spare fuel on top of the estimated way home
local ROUTE_MARGIN         = 40    -- detours on the way home (fuel estimate)
local MIN_WORK_FUEL        = 300   -- fuel wanted for digging after a trip home
local REFUEL_TARGET        = 8000  -- at home, carry this much fuel (in the turtle + fuel slot)
                                   -- until the first chunk is finished; then the turtle
                                   -- takes what it expects to need for the rest of the area
local FUEL_BUFFER          = 1.25  -- ... times this
local FUEL_FAIR_SHARE      = true  -- from a fuel chest shared with other turtles take at
                                   -- most an equal part of it (beyond what is needed now)
local UI_HOLD_SECONDS      = 60    -- the turtle stays in place while someone uses its screen:
                                   -- after any key or click, until this long after the last one
local MAX_STORAGE_CHESTS   = 32
local SEAL_WALLS           = true  -- fill liquids in the walls of the chunk
local SEAL_ALL_LAYERS      = true  -- 3-layer mode: also check the walls on the layers above
local EDGE_CHECK           = "look" -- how: "look" = only step up/down if liquid flowed into
                                    -- the dug block, "step" = always step up and down (old)
local FLOW_WAIT            = 1.6   -- seconds liquid needs to flow in (lava 1.5 s, water 0.25 s)
                                   -- and below the turtle (a bit slower at the chunk edges)
local LOAD_WHOLE_AREA      = true  -- chunkkeeper: ask to keep the whole area loaded (very few
                                   -- /forceload commands). The keeper only does that while all
                                   -- loaded chunks together stay below its MAX_LOADED limit;
                                   -- otherwise only the home, the chunk being dug and one fixed
                                   -- way between them are loaded.
local TORCH_MAX_DISTANCE   = 12    -- max distance from any floor block to a torch.
                                   -- 12 is enough for Minecraft 1.18+; use 6 for older versions
local TORCH_STOCK          = 64    -- torches the turtle takes along
local STATUS_INTERVAL      = 5     -- seconds between status messages
local SYNC_INTERVAL        = 15    -- seconds between area updates to other turtles
local CLAIM_WAIT           = 3     -- seconds to wait for objections after taking a chunk
local KEEPER_PATIENCE      = 600   -- seconds to wait for a silent chunk keeper before going on without it
local ANNOUNCE_WHEN_DONE   = true  -- after finishing (or getting stuck) keep telling minerhub where
                                   -- the turtle is, until a key is pressed on the turtle
local DONE_LOADED_SECONDS  = 120   -- when done: keep the home chunk loaded until minerhub has
                                   -- confirmed the "Finished" card, at most this long
local BURN_BONUS_FUEL      = true  -- burn mined leaf litter, sticks, saplings, dead bushes as extra
                                   -- fuel instead of carrying them home (never the fuel slot)
local CHUNK                = 16

-- VERSION is the release installed by minerupdate (0 = installed by hand).
-- PROTO changes only when the messages between turtles and minerhub change;
-- turtles with a different PROTO do not share areas with each other.
local VERSION = 0
do
  local f = fs.exists("/.minerupdate/version") and fs.open("/.minerupdate/version", "r")
  if f then VERSION = tonumber(f.readAll()) or 0 f.close() end
end
local PROTO   = 2
local UPDATER = "/minerupdate.lua"
local FINISHED_FILE = "/.gpsminer_finished" -- last status of a finished turtle (kept over an update)
local UPDATE_PROTOCOL = "gpsminer_update" -- update requests from minerhub (never changes)

local PROTOCOL      = "gpsminer"       -- status messages (minerhub)
local CMD_PROTOCOL  = "gpsminer_cmd"   -- commands from minerhub
local AREA_PROTOCOL = "gpsminer_area"  -- area list shared by turtles and minerhub
local LOAD_PROTOCOL = "gpsminer_load"  -- chunk loading by the chunkkeeper program
local STATE_FILE    = "/.gpsminer_state"
local STARTUP_FILE  = "/startup/gpsminer_resume.lua"

-- Fuel per item (measured when an item is burnt; these are the usual values).
local FUEL_VALUES = {
  ["minecraft:coal"] = 80, ["minecraft:charcoal"] = 80, ["minecraft:coal_block"] = 800,
  ["minecraft:lava_bucket"] = 1000, ["minecraft:blaze_rod"] = 120, ["minecraft:dried_kelp_block"] = 200,
}
local FUEL_NAMES = {
  ["minecraft:coal"]             = true,
  ["minecraft:charcoal"]         = true,
  ["minecraft:coal_block"]       = true,
  ["minecraft:lava_bucket"]      = true,
  ["minecraft:blaze_rod"]        = true,
  ["minecraft:dried_kelp_block"] = true,
}
local TORCH_NAMES = { ["minecraft:torch"] = true }
-- Mined items that are burnt as a bonus (BURN_BONUS_FUEL). Saplings too.
local BONUS_FUEL = { ["minecraft:leaf_litter"] = true, ["minecraft:stick"] = true, ["minecraft:dead_bush"] = true }
local LIQUIDS = { ["minecraft:water"] = true, ["minecraft:lava"] = true }
local S_clearedAt = 0 -- when the blocks above/below were dug (os.clock)
-- Blocks that are placed to stop liquids
local FILLER = {
  ["minecraft:cobblestone"] = true, ["minecraft:cobbled_deepslate"] = true,
  ["minecraft:stone"] = true, ["minecraft:dirt"] = true, ["minecraft:andesite"] = true,
  ["minecraft:diorite"] = true, ["minecraft:granite"] = true, ["minecraft:tuff"] = true,
  ["minecraft:calcite"] = true, ["minecraft:deepslate"] = true, ["minecraft:netherrack"] = true,
}
-- Items that are thrown away when "junk" is switched on. This is only the
-- starting list: change it on the turtle's screen ([J]unk) or in minerhub.
-- The changed list is kept in JUNK_FILE and used for new jobs, too.
-- With junklist.txt in the GitHub repository (minerhub hands it out), that
-- list counts for every turtle and the turtle's own list only adds items.
local DEFAULT_JUNK = {
  "minecraft:cobblestone", "minecraft:cobbled_deepslate", "minecraft:stone", "minecraft:dirt",
  "minecraft:gravel", "minecraft:andesite", "minecraft:diorite", "minecraft:granite",
  "minecraft:tuff", "minecraft:calcite", "minecraft:deepslate", "minecraft:netherrack",
  "minecraft:snowball", "minecraft:leaf_litter",
}
local JUNK_FILE = "/gpsminer_junk.txt"
local SHARED_JUNK_FILE = "/.minerupdate/junklist" -- from minerhub (junklist.txt on GitHub)

if not turtle then error("gpsminer has to run on a turtle.", 0) end

local ID = os.getComputerID()
local command = args[1] or "start"
if command == "help" or command == "-h" or command == "--help" then
  print("gpsminer          start / continue")
  print("gpsminer resume   continue the saved job")
  print("gpsminer reset    forget the saved job")
  print("Read the top of gpsminer.lua for details.")
  return
end
if command ~= "start" and command ~= "resume" and command ~= "reset" and command ~= "finished" then
  error("Unknown command. Try: gpsminer help", 0)
end

------------------------------------------------------------------ state
-- World coordinates. Facing: 0 = north (-z), 1 = east (+x), 2 = south (+z), 3 = west (-x)
local NORTH, EAST, SOUTH, WEST = 0, 1, 2, 3
local DIR_NAMES = { [0] = "north", "east", "south", "west" }
local DX = { [0] = 0, 1, 0, -1 }
local DZ = { [0] = -1, 0, 1, 0 }

local S   -- saved state of the job (nil while no job exists)
-- chunks this turtle needs loaded (see chunkkeeper.lua)
local keeper = { need = {}, seq = 0, ack = 0, id = nil, seen = -1000, sent = -1000, probe = -1000 }
local pos -- shortcut for S.pos

local status = { text = "Starting", alert = false }
local asking = false        -- true while the turtle waits for an answer on its screen
local uiHoldUntil = 0       -- os.clock() until which the turtle stays in place (player at the screen)
local uiEditing = false     -- the junk list editor is open
local lastReply, lastReplyId -- answer to the last command from minerhub (also without a job)
local joinRequest           -- area sent by minerhub while the turtle waits in the menu
local modem
local broadcastArea, sendStatus -- defined in the network section

function F.setStatus(text, alert)
  status.text, status.alert = text, alert or false
end

-- While the work screen is shown, printed lines go into its log.
local workScreen = false
local logLines = {}
local realPrint = print
local function print(...)
  local parts = {}
  for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
  local text = table.concat(parts, " ")
  if workScreen then
    -- long lines are wrapped (the log shows the last rows on the work screen)
    for line in (text .. "\n"):gmatch("([^\n]*)\n") do
      local width = term.getSize()
      if #line > width and F.wrap then
        for _, part in ipairs(F.wrap(line, width)) do logLines[#logLines + 1] = part end
      else
        logLines[#logLines + 1] = line
      end
    end
    while #logLines > 20 do table.remove(logLines, 1) end
    os.queueEvent("gpsminer_redraw")
  else
    realPrint(text)
  end
end

function F.save()
  local tmp = STATE_FILE .. ".new"
  local f = fs.open(tmp, "w")
  f.write(textutils.serialize(S))
  f.close()
  if fs.exists(STATE_FILE) then fs.delete(STATE_FILE) end
  fs.move(tmp, STATE_FILE)
end

function F.loadState()
  for _, path in ipairs({ STATE_FILE, STATE_FILE .. ".new" }) do
    if fs.exists(path) then
      local f = fs.open(path, "r")
      local data = textutils.unserialize(f.readAll())
      f.close()
      if type(data) == "table" and data.pos and data.area then return data end
    end
  end
  return nil
end

function F.removeStartup()
  if fs.exists(STARTUP_FILE) then fs.delete(STARTUP_FILE) end
end

function F.clearState()
  if fs.exists(STATE_FILE) then fs.delete(STATE_FILE) end
  if fs.exists(STATE_FILE .. ".new") then fs.delete(STATE_FILE .. ".new") end
  F.removeStartup()
end

function F.installStartup()
  if fs.exists("/startup") and not fs.isDir("/startup") then
    print("Note: /startup is a file. Add 'gpsminer resume' to it")
    print("to continue automatically after a restart.")
    return
  end
  if fs.exists("/startup.lua") then
    -- CraftOS ignores the /startup folder when a startup.lua exists
    local f = fs.open("/startup.lua", "r")
    local text = f and f.readAll() or ""
    if f then f.close() end
    if not text:find("gpsminer", 1, true) then
      print("Note: this turtle has a startup.lua, so the job will NOT")
      print("continue by itself after a restart. Add to startup.lua:")
      print('  if fs.exists("/startup/gpsminer_resume.lua") then shell.run("/startup/gpsminer_resume.lua") end')
    end
  end
  if not fs.isDir("/startup") then fs.makeDir("/startup") end
  local f = fs.open(STARTUP_FILE, "w")
  f.write(("if fs.exists(%q) or fs.exists(%q) then\n  sleep(3)\n  shell.run(%q, \"resume\")\nend\n")
    :format(STATE_FILE, STATE_FILE .. ".new", "/" .. shell.getRunningProgram()))
  f.close()
end

------------------------------------------------------------------ area & chunks
local rects = {}    -- chunk key -> rectangle of the area inside that chunk
local BAND, EMPTY_PASSES_TO_STOP

function F.inFootprint(a, x, z)
  return x >= a.x1 and x <= a.x2 and z >= a.z1 and z <= a.z2
end

-- The turtle may dig a block only inside the area.
function F.inArea(x, y, z)
  return F.inFootprint(S.area, x, z) and y >= S.area.floor
end

function F.chunkKey(x, z)
  return math.floor(x / CHUNK) .. "," .. math.floor(z / CHUNK)
end

function F.newArea(name, x1, z1, x2, z2, floor, single, torches)
  local a = {
    id = ID .. "-" .. os.epoch("utc"), name = name,
    x1 = math.min(x1, x2), x2 = math.max(x1, x2),
    z1 = math.min(z1, z2), z2 = math.max(z1, z2),
    floor = floor, single = single, torches = torches,
    chunks = {}, homes = {},
  }
  for cx = math.floor(a.x1 / CHUNK), math.floor(a.x2 / CHUNK) do
    for cz = math.floor(a.z1 / CHUNK), math.floor(a.z2 / CHUNK) do
      a.chunks[cx .. "," .. cz] = { s = "free", v = 0 }
    end
  end
  return a
end

function F.countChunks(a)
  local total, done = 0, 0
  for _, rec in pairs(a.chunks) do
    total = total + 1
    if rec.s == "done" then done = done + 1 end
  end
  return total, done
end

function F.setupArea()
  local a = S.area
  rects = {}
  for key in pairs(a.chunks) do
    local cx, cz = key:match("^(-?%d+),(-?%d+)$")
    cx, cz = tonumber(cx), tonumber(cz)
    rects[key] = {
      key = key, cx = cx, cz = cz,
      x1 = math.max(a.x1, cx * CHUNK), x2 = math.min(a.x2, cx * CHUNK + CHUNK - 1),
      z1 = math.max(a.z1, cz * CHUNK), z2 = math.min(a.z2, cz * CHUNK + CHUNK - 1),
    }
  end
  BAND = a.single and 1 or 3
  EMPTY_PASSES_TO_STOP = math.ceil(EMPTY_LAYERS_TO_STOP / BAND)
end

function F.center(r)
  return math.floor((r.x1 + r.x2) / 2), math.floor((r.z1 + r.z2) / 2)
end

-- The block in front of a home (inside the area).
function F.entryOf(h)
  return h.x + DX[h.facing], h.z + DZ[h.facing]
end

function F.isEntryCell(x, z)
  for _, h in pairs(S.area.homes) do
    local ex, ez = F.entryOf(h)
    if ex == x and ez == z then return true end
  end
  return false
end

-- Decides which of two versions of a chunk record wins. Every turtle (and
-- minerhub) uses the same rules, so all copies end up the same.
function F.newerChunk(a, b)
  if not a then return true end
  -- g: the area version that last reset this chunk (when the area was made
  -- bigger, chunks at the old edge are dug again). A newer reset always wins.
  local ag, bg = a.g or 0, b.g or 0
  if ag ~= bg then return bg > ag end
  if a.s == "done" then return false end
  if b.s == "done" then return true end
  local av, bv = a.v or 0, b.v or 0
  if av ~= bv then return bv > av end
  if a.s == "claimed" and b.s == "claimed" then
    if (a.t or 0) ~= (b.t or 0) then return (b.t or 0) < (a.t or 0) end -- the earlier claim wins
    return (b.o or 0) < (a.o or 0)
  end
  return b.s == "claimed" and a.s ~= "claimed"
end

-- The cells that must never become part of the area: the home column, the
-- storage chests behind it and the fuel/torch chests left and right of it.
function F.homeCells(h)
  local back = (h.facing + 2) % 4
  local left, right = (h.facing + 3) % 4, (h.facing + 1) % 4
  return { { x = h.x, z = h.z }, { x = h.x + DX[back], z = h.z + DZ[back] },
    { x = h.x + DX[left], z = h.z + DZ[left] }, { x = h.x + DX[right], z = h.z + DZ[right] } }
end

-- The part of chunk `key` inside outline o (as text, "" if none).
function F.chunkPart(o, key)
  local cx, cz = key:match("^(-?%d+),(-?%d+)$")
  cx, cz = tonumber(cx), tonumber(cz)
  local x1, x2 = math.max(o.x1, cx * CHUNK), math.min(o.x2, cx * CHUNK + CHUNK - 1)
  local z1, z2 = math.max(o.z1, cz * CHUNK), math.min(o.z2, cz * CHUNK + CHUNK - 1)
  if x1 > x2 or z1 > z2 then return "" end
  return x1 .. ":" .. x2 .. ":" .. z1 .. ":" .. z2
end

-- Estimates the work left in an area from its finished chunks: each
-- finished chunk carries st = { f = fuel, t = seconds of work, top = highest
-- dug block, e = empty layers dug above it, cols = columns }. Neighbouring
-- chunks are mostly about as high, so the height of an open chunk is taken
-- from the finished chunks near it (the nearer, the more it counts); fuel
-- and time per column and layer from all of them. Returns nil until a chunk
-- with statistics is finished, else { fuel, secs, rel (uncertainty, 0.1 =
-- +-10%), samples, chunks = { key -> { fuel, secs, top } }, avgFuel, avgSecs }.
function F.estimateArea(a)
  if type(a) ~= "table" or type(a.chunks) ~= "table" or type(a.floor) ~= "number" then return nil end
  local function colsOf(key)
    local part = F.chunkPart(a, key)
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

-- An area edited in minerhub (bigger, or a new name) has a higher gv. The
-- newer outline is taken over, with the new chunks. If two hubs edited it at
-- the same time (neither outline contains the other), both edits count: the
-- area becomes the box around both, so no chunk ever leaves the area.
-- Chunks whose part of the area changed are dug again. Returns true if
-- anything was taken over.
function F.adoptGeometry(ours, other)
  if (other.gv or 0) <= (ours.gv or 0) then return false end
  if type(other.x1) ~= "number" or type(other.z1) ~= "number" or type(other.x2) ~= "number" or type(other.z2) ~= "number" then return false end
  local target, gv
  if other.x1 <= ours.x1 and other.x2 >= ours.x2 and other.z1 <= ours.z1 and other.z2 >= ours.z2 then
    target, gv = other, other.gv
  else
    target = { x1 = math.min(ours.x1, other.x1), x2 = math.max(ours.x2, other.x2),
      z1 = math.min(ours.z1, other.z1), z2 = math.max(ours.z2, other.z2) }
    gv = math.max(ours.gv or 0, other.gv) + 1
  end
  -- never take an outline that would cover a home or its chests
  for _, h in pairs(ours.homes or {}) do
    for _, cell in ipairs(F.homeCells(h)) do
      if F.inFootprint(target, cell.x, cell.z) then
        if S and ours == S.area and F.badEdit ~= gv then
          F.badEdit = gv
          print("The edited area would cover a home or its chests - not taken over!")
          F.setStatus("Area edit covers a home - edit it again", true)
        end
        return false
      end
    end
  end
  local old = { x1 = ours.x1, x2 = ours.x2, z1 = ours.z1, z2 = ours.z2 }
  ours.gv, ours.name = gv, other.name or ours.name
  ours.x1, ours.z1, ours.x2, ours.z2 = target.x1, target.z1, target.x2, target.z2
  for cx = math.floor(target.x1 / CHUNK), math.floor(target.x2 / CHUNK) do
    for cz = math.floor(target.z1 / CHUNK), math.floor(target.z2 / CHUNK) do
      local key = cx .. "," .. cz
      local mine, theirs = ours.chunks[key], other.chunks and other.chunks[key]
      local basis = old
      if not mine and theirs then
        mine, basis = {}, other
        for k, v in pairs(theirs) do mine[k] = v end
        ours.chunks[key] = mine
      end
      if not mine then
        ours.chunks[key] = { s = "free", v = 0, g = gv }
      elseif F.chunkPart(target, key) ~= F.chunkPart(basis, key) then
        ours.chunks[key] = { s = "free", v = (mine.v or 0) + 1, g = gv }
      end
    end
  end
  if S and ours == S.area then
    F.setupArea()
    print(("The area was changed in minerhub: %s, x %d..%d, z %d..%d"):format(ours.name, ours.x1, ours.x2, ours.z1, ours.z2))
  end
  return true
end

-- Merges another copy of the same area into ours. Returns true if anything changed.
function F.mergeArea(ours, other)
  local changed = F.adoptGeometry(ours, other)
  for key, rec in pairs(other.chunks or {}) do
    if ours.chunks[key] and F.newerChunk(ours.chunks[key], rec) then
      local copy = {}
      for k, v in pairs(rec) do copy[k] = v end
      ours.chunks[key] = copy
      changed = true
    end
  end
  for id, h in pairs(other.homes or {}) do
    if not ours.homes[id] then
      ours.homes[id] = h
      changed = true
    end
  end
  return changed
end

------------------------------------------------------------------ basic movement
function F.turn(right)
  local to = (S.facing + (right and 1 or 3)) % 4
  S.pending = { kind = "turn", from = S.facing, to = to }
  F.save()
  if right then turtle.turnRight() else turtle.turnLeft() end
  S.facing = to
  S.pending = nil
  F.save()
end

function F.face(dir)
  local diff = (dir - S.facing) % 4
  if diff == 1 then
    F.turn(true)
  elseif diff == 2 then
    F.turn(true)
    F.turn(true)
  elseif diff == 3 then
    F.turn(false)
  end
end

local DIRS = {
  forward = { move = turtle.forward, dig = turtle.dig,     detect = turtle.detect,     inspect = turtle.inspect,     attack = turtle.attack,     place = turtle.place },
  up      = { move = turtle.up,      dig = turtle.digUp,   detect = turtle.detectUp,   inspect = turtle.inspectUp,   attack = turtle.attackUp,   place = turtle.placeUp },
  down    = { move = turtle.down,    dig = turtle.digDown, detect = turtle.detectDown, inspect = turtle.inspectDown, attack = turtle.attackDown, place = turtle.placeDown },
}

function F.targetOf(dir)
  if dir == "forward" then return pos.x + DX[S.facing], pos.y, pos.z + DZ[S.facing] end
  if dir == "up" then return pos.x, pos.y + 1, pos.z end
  return pos.x, pos.y - 1, pos.z
end

function F.updatePos(dir, facing)
  if dir == "forward" then
    pos.x = pos.x + DX[facing]
    pos.z = pos.z + DZ[facing]
  elseif dir == "up" then
    pos.y = pos.y + 1
  else
    pos.y = pos.y - 1
  end
end

function F.isLiquid(block) return LIQUIDS[block.name] == true end
function F.isTurtle(block) return block.name:find("computercraft:turtle") ~= nil end

-- Source blocks have level 0, flowing liquid has a level of 1..15.
function F.isSource(block)
  return not (block.state and block.state.level and block.state.level > 0)
end

-- Digs whatever is in the given direction (also falling sand/gravel), but
-- only inside the area and never another turtle.
-- Returns ok, error, liquidBlock.
function F.clear(dir)
  local d = DIRS[dir]
  for _ = 1, 64 do
    local found, block = d.inspect()
    if not found then return true end
    if F.isLiquid(block) then return true, nil, block end
    if F.isTurtle(block) then return false, "turtle" end
    if not F.inArea(F.targetOf(dir)) then return false, "outside the area" end
    local ok, err = d.dig()
    if not ok then
      if not d.detect() then return true end
      return false, err -- e.g. bedrock / protected block
    end
    S.dug = S.dug + 1
    S.mined = S.mined + 1
    local cs = S.cs
    if cs and cs.key == S.chunk then
      local tx, ty, tz = F.targetOf(dir)
      local r = rects[S.chunk]
      if r and tx >= r.x1 and tx <= r.x2 and tz >= r.z1 and tz <= r.z2 and (not cs.top or ty > cs.top) then cs.top = ty end
    end
    sleep(0.05) -- give sand/gravel time to fall down
  end
  return false, "Endless falling blocks"
end

-- Moves one block. opt.noDig: never dig. opt.patience: how often to wait
-- for another turtle before giving up with the error "turtle" (default:
-- wait forever). The state is saved before and after the move, so after a
-- restart the fuel level tells whether the move happened.
-- Someone uses the turtle's screen: stay in place (a moving turtle would
-- close the screen as soon as it is too far away).
function F.uiWait()
  if os.clock() >= uiHoldUntil and not uiEditing then return end
  local oldText, oldAlert = status.text, status.alert
  while os.clock() < uiHoldUntil or uiEditing do
    local left = math.max(0, math.ceil(uiHoldUntil - os.clock()))
    F.setStatus(uiEditing and "Waiting: someone is at the turtle"
      or ("Waiting: someone is at the turtle (%ds)"):format(left))
    os.queueEvent("gpsminer_redraw")
    sleep(1)
  end
  F.setStatus(oldText, oldAlert)
  os.queueEvent("gpsminer_redraw")
end

function F.move(dir, opt)
  F.uiWait()
  opt = opt or {}
  local d = DIRS[dir]
  local turtleWaits, otherTries = 0, 0
  local oldStatus
  while true do
    local ok, err = true, nil
    if not opt.noDig then ok, err = F.clear(dir) end
    if ok then
      S.pending = { kind = "move", dir = dir, fuel = turtle.getFuelLevel() }
      F.save()
      local moved, merr = d.move()
      if moved then F.updatePos(dir, S.facing) end
      S.pending = nil
      F.save()
      if moved then
        if oldStatus then F.setStatus(oldStatus) end
        return true
      end
      err = tostring(merr)
      if err:find("fuel") or err:find("Too high") or err:find("Too low") then return false, err end
      local found, block = d.inspect()
      if found and F.isTurtle(block) then err = "turtle" end
    end
    if err == "turtle" then
      turtleWaits = turtleWaits + 1
      if opt.patience and turtleWaits > opt.patience then return false, "turtle" end
      if turtleWaits == 40 then
        oldStatus = status.text
        F.setStatus("Blocked by another turtle", true)
      end
      sleep(0.5 + math.random())
    elseif ok then
      -- a mob, or a block the turtle must not dig
      otherTries = otherTries + 1
      if otherTries > (opt.noDig and 10 or 40) then return false, err or "Way is blocked" end
      d.attack()
      sleep(0.5)
    else
      return false, err
    end
  end
end

function F.mustMove(dir, opt)
  local ok, err = F.move(dir, opt)
  if not ok then
    error(("Cannot move %s at %d,%d,%d: %s"):format(dir, pos.x, pos.y, pos.z, tostring(err)), 0)
  end
end

-- True if there is a chest (or any other inventory) in front of the turtle.
function F.inventoryInFront()
  if peripheral.hasType then
    local ok, res = pcall(peripheral.hasType, "front", "inventory")
    if ok and res then return true end
  end
  local ok, block = turtle.inspect()
  if not ok then return false end
  local name = block.name
  for _, word in ipairs({ "chest", "barrel", "shulker_box", "crate", "drawer" }) do
    if name:find(word) then return true end
  end
  return false
end

------------------------------------------------------------------ fuel & inventory
function F.unlimitedFuel() return turtle.getFuelLevel() == "unlimited" end

function F.fuelLimit()
  local limit = turtle.getFuelLimit and turtle.getFuelLimit() or math.huge
  if limit == "unlimited" then return math.huge end
  return limit
end

function F.slotHasFuel(slot)
  local detail = turtle.getItemDetail(slot)
  if not detail then return false end
  if FUEL_NAMES[detail.name] then return true end
  local prev = turtle.getSelectedSlot()
  turtle.select(slot)
  local ok = turtle.refuel(0)
  turtle.select(prev)
  return ok
end

-- Fuel per item of `name` (measured, else the usual value, else nil).
function F.fuelValue(name)
  return (S and S.fuelValues and S.fuelValues[name]) or FUEL_VALUES[name]
end

-- Something that does not belong into the fuel slot? Real fuel (coal,
-- charcoal, lava, ...) and an empty bucket do; mined blocks do not, also
-- not burnable ones like planks or logs (they would block the real fuel).
function F.wrongInFuelSlot()
  local item = turtle.getItemDetail(FUEL_SLOT)
  if not item or item.name == "minecraft:bucket" then return false end
  if S and S.fuelName and item.name == S.fuelName then return false end
  if FUEL_NAMES[item.name] then return false end
  return true
end

-- Picked-up items go into the next free slot, which can be the empty fuel
-- slot. Moves such an item to a free storage slot. Returns false if that
-- is not possible (the inventory is full).
function F.cleanFuelSlot()
  local item = turtle.getItemDetail(FUEL_SLOT)
  if item and S and FUEL_NAMES[item.name] and item.name ~= S.fuelName then
    S.fuelName = item.name -- real fuel of another kind: use it
    return true
  end
  if not F.wrongInFuelSlot() then return true end
  local slot = F.freeSlot(true)
  if not slot then return false end
  turtle.select(FUEL_SLOT)
  turtle.transferTo(slot)
  turtle.select(1)
  return turtle.getItemCount(FUEL_SLOT) == 0
end

function F.rememberFuel()
  local detail = turtle.getItemDetail(FUEL_SLOT)
  if detail and detail.name ~= "minecraft:bucket" and F.slotHasFuel(FUEL_SLOT) then
    S.fuelName = detail.name
  end
end

function F.refuelFromSlot(target)
  if F.unlimitedFuel() then return true end
  target = math.min(target, F.fuelLimit())
  F.cleanFuelSlot()
  if F.wrongInFuelSlot() then return turtle.getFuelLevel() >= target end
  turtle.select(FUEL_SLOT)
  while turtle.getFuelLevel() < target and turtle.getItemCount(FUEL_SLOT) > 0 do
    local item = turtle.getItemDetail(FUEL_SLOT)
    local before = turtle.getFuelLevel()
    if not turtle.refuel(1) then break end
    local gained = turtle.getFuelLevel() - before
    if item and gained > 0 and turtle.getFuelLevel() < F.fuelLimit() and S then
      S.fuelValues = S.fuelValues or {}
      S.fuelValues[item.name] = gained
    end
  end
  turtle.select(1)
  return turtle.getFuelLevel() >= target
end

-- Burns mined leaf litter, sticks, saplings and dead bushes as extra fuel
-- (BURN_BONUS_FUEL). The fuel slot is never touched, so the real fuel stays.
function F.isBonusFuel(name)
  return BONUS_FUEL[name] or name:find("_sapling$") ~= nil
end

function F.burnBonusFuel()
  if not BURN_BONUS_FUEL or F.unlimitedFuel() then return false end
  local burnt = false
  for slot = 1, LAST_STORAGE_SLOT do
    local item = turtle.getItemDetail(slot)
    if item and F.isBonusFuel(item.name) then
      turtle.select(slot)
      -- these items give 5 fuel each; burn one by one only near the limit
      if F.fuelLimit() - turtle.getFuelLevel() >= item.count * 5 then
        if turtle.refuel() then burnt = true end
      else
        while turtle.getItemCount(slot) > 0 and F.fuelLimit() - turtle.getFuelLevel() >= 5 do
          if not turtle.refuel(1) then break end
          burnt = true
        end
      end
    end
  end
  turtle.select(1)
  return burnt
end

-- Mined items of the same kind as the fuel in use go into the fuel slot.
function F.absorbMinedFuel()
  if not S.fuelName then return false end
  local moved = false
  for slot = 1, LAST_STORAGE_SLOT do
    if turtle.getItemSpace(FUEL_SLOT) == 0 then break end
    local item = turtle.getItemDetail(slot)
    if item and item.name == S.fuelName then
      local fuelItem = turtle.getItemDetail(FUEL_SLOT)
      if fuelItem and fuelItem.name ~= S.fuelName then break end
      turtle.select(slot)
      if turtle.transferTo(FUEL_SLOT) then moved = true end
    end
  end
  turtle.select(1)
  return moved
end

function F.countItems(names)
  local n = 0
  for slot = 1, LAST_STORAGE_SLOT do
    local item = turtle.getItemDetail(slot)
    if item and names[item.name] then n = n + item.count end
  end
  return n
end

function F.findSlot(names)
  for slot = 1, LAST_STORAGE_SLOT do
    local item = turtle.getItemDetail(slot)
    if item and names[item.name] then return slot end
  end
  return nil
end

function F.inventoryFull()
  if not F.cleanFuelSlot() then return true end
  -- keep 3 slots free: one step can dig three different blocks (in front,
  -- above, below), and what does not fit would end up in the fuel slot
  local free = 0
  for slot = 1, LAST_STORAGE_SLOT do
    if turtle.getItemCount(slot) == 0 then free = free + 1 end
  end
  return free < 3
end

function F.usedSlots()
  local n = 0
  for slot = 1, LAST_STORAGE_SLOT do
    if turtle.getItemCount(slot) > 0 then n = n + 1 end
  end
  return n
end

-- Slots that stay in the turtle when it unloads: torches and one stack of filler.
function F.keptSlots()
  local keep = {}
  local filler = F.findSlot(FILLER)
  if filler then keep[filler] = true end
  for slot = 1, LAST_STORAGE_SLOT do
    local item = turtle.getItemDetail(slot)
    if item and TORCH_NAMES[item.name] then keep[slot] = true end
  end
  return keep
end

-- The shared junk list { rev, list, at } or nil (kept across updates).
local sharedJunk, sharedJunkRead = nil, false
function F.sharedJunk()
  if not sharedJunkRead then
    sharedJunkRead = true
    local f = fs.exists(SHARED_JUNK_FILE) and fs.open(SHARED_JUNK_FILE, "r")
    local t = f and textutils.unserialize(f.readAll())
    if f then f.close() end
    if type(t) == "table" and type(t.list) == "table" and type(t.rev) == "string" then sharedJunk = t end
  end
  return sharedJunk
end

-- minerhub sends the shared junk list (junklist.txt on GitHub).
function F.onJunkList(msg)
  if type(msg.list) ~= "table" or type(msg.rev) ~= "string" then return end
  local old = F.sharedJunk()
  if old and old.rev == msg.rev then return end
  local list = {}
  for _, name in ipairs(msg.list) do
    if type(name) == "string" and name:match("^[%w_%-%.]+:[%w_%-%./]+$") then list[#list + 1] = name end
  end
  sharedJunk = { rev = msg.rev, list = list, at = msg.at }
  if not fs.exists("/.minerupdate") then fs.makeDir("/.minerupdate") end
  local f = fs.open(SHARED_JUNK_FILE, "w")
  f.write(textutils.serialize(sharedJunk))
  f.close()
  if not old then
    -- the first shared list: the turtle's own list keeps only what the
    -- player added to the built-in list (the rest comes from GitHub now)
    local own = S and S.junkList or F.loadJunkList()
    local builtIn, inShared, extra = {}, {}, {}
    for _, name in ipairs(DEFAULT_JUNK) do builtIn[name] = true end
    for _, name in ipairs(list) do inShared[name] = true end
    for _, name in ipairs(own) do
      if not builtIn[name] and not inShared[name] then extra[#extra + 1] = name end
    end
    if S then S.junkList = extra F.save() end
    local jf = fs.open(JUNK_FILE, "w")
    jf.write(textutils.serialize(extra))
    jf.close()
  end
  print(("Junk list from minerhub: %d items."):format(#list))
  if S then sendStatus() end
end

function F.loadJunkList()
  if fs.exists(JUNK_FILE) then
    local f = fs.open(JUNK_FILE, "r")
    local list = textutils.unserialize(f.readAll())
    f.close()
    if type(list) == "table" then return list end
  end
  local list = {}
  if F.sharedJunk() then return list end -- the shared list has the rest
  for i, name in ipairs(DEFAULT_JUNK) do list[i] = name end
  return list
end

function F.saveJunkList()
  local f = fs.open(JUNK_FILE, "w")
  f.write(textutils.serialize(S.junkList))
  f.close()
end

function F.isJunk(name)
  for _, junk in ipairs(S.junkList or DEFAULT_JUNK) do
    if junk == name then return true end
  end
  local shared = F.sharedJunk()
  for _, junk in ipairs(shared and shared.list or {}) do
    if junk == name then return true end
  end
  return false
end

-- Names of the items the turtle carries (slots 1-15).
function F.carriedItems()
  local names, seen = {}, {}
  for slot = 1, LAST_STORAGE_SLOT do
    local item = turtle.getItemDetail(slot)
    if item and not seen[item.name] then
      seen[item.name] = true
      names[#names + 1] = item.name
    end
  end
  return names
end

function F.dropJunk()
  local keep = F.keptSlots()
  for slot = 1, LAST_STORAGE_SLOT do
    if not keep[slot] then
      local item = turtle.getItemDetail(slot)
      if item and F.isJunk(item.name) then
        turtle.select(slot)
        turtle.dropDown()
      end
    end
  end
  turtle.select(1)
end

function F.freeSlot(fromTop)
  local a, b, step = 1, LAST_STORAGE_SLOT, 1
  if fromTop then a, b, step = LAST_STORAGE_SLOT, 1, -1 end
  for slot = a, b, step do
    if turtle.getItemCount(slot) == 0 then return slot end
  end
  return nil
end

-- Moves the content of the fuel slot (e.g. an empty bucket) into a free slot.
function F.moveFuelSlotToStorage()
  local slot = F.freeSlot(true)
  if not slot then return false end
  turtle.select(FUEL_SLOT)
  turtle.transferTo(slot)
  turtle.select(1)
  return turtle.getItemCount(FUEL_SLOT) == 0
end

------------------------------------------------------------------ liquids
local warnedFiller = false

-- Replaces a liquid with a filler block. With `keep` the block stays,
-- otherwise it is dug out again, which leaves air.
function F.fillLiquid(dir, keep)
  local slot = F.findSlot(FILLER)
  if not slot then
    if not warnedFiller then
      print("No filler blocks (cobblestone, ...) to stop liquids!")
      warnedFiller = true
    end
    return false
  end
  turtle.select(slot)
  local placed = DIRS[dir].place()
  turtle.select(1)
  if placed and not keep then DIRS[dir].dig() end
  if placed then S.dug = S.dug + 1 end -- a pass that met liquid is not empty
  return placed
end

-- Seals liquids next to the chunk: outside the area, or in a chunk that is
-- not finished yet.
-- Sides of the chunk next to the turtle where liquid could come in: outside
-- the area, or a chunk that is not finished. The side it faces comes first.
function F.wallSides(c)
  local sides, open = {}, {}
  if pos.z == c.z1 then sides[#sides + 1] = NORTH end
  if pos.x == c.x2 then sides[#sides + 1] = EAST end
  if pos.z == c.z2 then sides[#sides + 1] = SOUTH end
  if pos.x == c.x1 then sides[#sides + 1] = WEST end
  for i, dir in ipairs(sides) do
    if dir == S.facing then
      table.remove(sides, i)
      table.insert(sides, 1, dir)
      break
    end
  end
  for _, dir in ipairs(sides) do
    local nx, nz = pos.x + DX[dir], pos.z + DZ[dir]
    local rec = F.inFootprint(S.area, nx, nz) and S.area.chunks[F.chunkKey(nx, nz)]
    if not (rec and rec.s == "done") and not F.isHomeColumn(nx, nz) then open[#open + 1] = dir end
  end
  return open
end

-- The shaft above a turtle's home (it climbs there to its chests): liquid
-- in it is never sealed, or the turtle would wall itself off.
function F.isHomeColumn(x, z)
  if S.home and S.home.x == x and S.home.z == z then return true end
  for _, h in pairs(S.area.homes or {}) do
    if h.x == x and h.z == z then return true end
  end
  return false
end

-- Seals liquid in the walls next to the turtle, on the turtle's layer.
function F.sealWalls(c, sides)
  for _, dir in ipairs(sides or F.wallSides(c)) do
    F.face(dir)
    local found, block = turtle.inspect()
    if found and F.isLiquid(block) then F.fillLiquid("forward", true) end
  end
end

-- True if the turtle can step up/down into the block (air or flowing liquid,
-- not the filler that holds back a liquid source).
function F.freeToStep(dir)
  local found, block = DIRS[dir].inspect()
  return not found or (F.isLiquid(block) and not F.isSource(block))
end

-- 3-layer mode: the turtle only sees the walls of its own layer. A liquid in
-- the wall of the block above or below flows into it once it is dug out, so
-- ("look") the turtle checks whether liquid came into those blocks and only
-- then steps there to seal the wall. "step": always step up and down.
function F.liquidCameIn(dir)
  local found, block = DIRS[dir].inspect()
  return found and F.isLiquid(block) and not F.isSource(block)
end

function F.sealWallsAllLayers(c)
  local sides = F.wallSides(c)
  F.sealWalls(c, sides)
  if #sides == 0 then return end
  if EDGE_CHECK ~= "step" then
    -- lava needs 1.5 s to flow into the new hole: wait for the rest of it
    local left = FLOW_WAIT - (os.clock() - (S_clearedAt or 0))
    if left > 0 then sleep(left) end
    for _, dir in ipairs({ "up", "down" }) do
      local back = dir == "up" and "down" or "up"
      if (dir == "up" or pos.y - 1 >= S.area.floor) and F.liquidCameIn(dir) then
        S.edgeSteps = (S.edgeSteps or 0) + 1
        F.mine(dir)
        F.sealWalls(c, F.wallSides(c))
        F.mine(back)
      end
    end
    return
  end
  if F.freeToStep("up") then
    F.mine("up")
    F.sealWalls(c, F.wallSides(c))
    F.mine("down")
  end
  if pos.y - 1 >= S.area.floor and F.freeToStep("down") then
    F.mine("down")
    F.sealWalls(c, F.wallSides(c))
    F.mine("up")
  end
end

------------------------------------------------------------------ travelling
-- Route through the area on the chunk grid: finished chunks are cheap,
-- chunks of other turtles are avoided, untouched chunks are dug through.
function F.chunkCost(key)
  local rec = S.area.chunks[key]
  if rec.s == "done" then return 1 end
  if rec.s == "claimed" then return rec.o == ID and 1 or 6 end
  return 3
end

function F.route(fromKey, toKey)
  local dist, prev, done = { [fromKey] = 0 }, {}, {}
  while true do
    local best, bestD
    for k, d in pairs(dist) do
      if not done[k] and (not bestD or d < bestD or (d == bestD and k < best)) then best, bestD = k, d end
    end
    if not best then return { toKey } end
    if best == toKey then break end
    done[best] = true
    local r = rects[best]
    for _, n in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }) do
      local nk = (r.cx + n[1]) .. "," .. (r.cz + n[2])
      if rects[nk] and not done[nk] then
        local nd = bestD + F.chunkCost(nk)
        if not dist[nk] or nd < dist[nk] then
          dist[nk], prev[nk] = nd, best
        end
      end
    end
  end
  local path = { toKey }
  while path[1] ~= fromKey do table.insert(path, 1, prev[path[1]]) end
  return path
end

-- One step while travelling: waits a little for other turtles and then
-- steps up or down to get past them.
function F.travelStep(dir)
  for _ = 1, 30 do
    local ok, err = F.move(dir, { patience = 3 + math.random(5) })
    if ok then return end
    if err ~= "turtle" then
      error(("Cannot move %s at %d,%d,%d: %s"):format(dir, pos.x, pos.y, pos.z, tostring(err)), 0)
    end
    if dir == "forward" and F.inFootprint(S.area, pos.x, pos.z) then
      local up = pos.y <= S.area.floor + 1 or math.random() < 0.6 -- torches stand on the floor
      F.move(up and "up" or "down", { patience = 3 })
    end
  end
  error("Blocked by other turtles for too long", 0)
end

function F.walkTravel(x, z)
  if pos.x ~= x then F.face(pos.x < x and EAST or WEST) end
  while pos.x ~= x do F.travelStep("forward") end
  if pos.z ~= z then F.face(pos.z < z and SOUTH or NORTH) end
  while pos.z ~= z do F.travelStep("forward") end
end

function F.verticalTravel(y)
  while pos.y < y do F.travelStep("up") end
  while pos.y > y do F.travelStep("down") end
end

function F.atHomeColumn()
  return pos.x == S.home.x and pos.z == S.home.z
end

-- From the home (or the chest column above it) into the area.
function F.getIntoArea()
  if F.inFootprint(S.area, pos.x, pos.z) then return end
  if not F.atHomeColumn() then
    error(("The turtle is outside the area and not at its home (%d,%d,%d)."):format(pos.x, pos.y, pos.z), 0)
  end
  while pos.y > S.home.y + 1 do F.mustMove("down", { noDig = true }) end
  while pos.y < S.home.y do F.mustMove("up", { noDig = true }) end
  -- enter one block above the home, so a torch on the floor in front stays
  if pos.y == S.home.y and not F.move("up", { noDig = true }) then
    F.face(S.home.facing)
    F.travelStep("forward")
    return
  end
  F.face(S.home.facing)
  F.travelStep("forward")
end

-- Travels through the area. Going home it uses the lane 2 blocks above the
-- floor, otherwise 1 block above, so turtles meet less often head-on.
function F.travelTo(tx, ty, tz, toHome)
  -- first make sure every chunk on the way is loaded (chunkkeeper)
  local sx, sz = pos.x, pos.z
  if not F.inFootprint(S.area, sx, sz) then sx, sz = F.entryOf(S.home) end
  local fromKey, toKey = F.chunkKey(sx, sz), F.chunkKey(tx, tz)
  local path
  if S.chunk and S.loadRoute then
    -- trips between home and the work chunk always use the same way
    local entryKey = F.chunkKey(F.entryOf(S.home))
    if fromKey == entryKey and toKey == S.chunk then
      path = S.loadRoute
    elseif fromKey == S.chunk and toKey == entryKey then
      path = {}
      for i = #S.loadRoute, 1, -1 do path[#path + 1] = S.loadRoute[i] end
    end
  end
  path = path or ((fromKey ~= toKey) and F.route(fromKey, toKey) or { toKey })
  F.requestChunks(path)

  F.getIntoArea()
  F.verticalTravel(S.area.floor + (toHome and 2 or 1))
  if F.chunkKey(pos.x, pos.z) ~= toKey then
    for _, key in ipairs(path) do
      F.walkTravel(F.center(rects[key]))
    end
  end
  F.walkTravel(tx, tz)
  F.verticalTravel(ty)
  F.requestChunks() -- arrived: only home and work chunk are needed now
end

------------------------------------------------------------------ chunk loading
-- Chunks of the home: the home block, the storage chests behind it, the
-- fuel chests left and right, and the block in front of it.
function F.homeChunks(set)
  local h = S.home
  set[F.chunkKey(h.x, h.z)] = true
  for _, dir in ipairs({ (h.facing + 1) % 4, (h.facing + 2) % 4, (h.facing + 3) % 4 }) do
    set[F.chunkKey(h.x + DX[dir], h.z + DZ[dir])] = true
  end
  set[F.chunkKey(F.entryOf(h))] = true
end

function F.sendNeed()
  if not modem then return end
  local list = {}
  for key in pairs(keeper.need) do list[#list + 1] = key end
  -- the whole area is only a wish: the keeper loads it if its limit allows
  local area
  if LOAD_WHOLE_AREA and S and S.area and next(keeper.need) then
    local a = S.area
    area = { id = a.id, x1 = a.x1, z1 = a.z1, x2 = a.x2, z2 = a.z2 }
  end
  pcall(rednet.broadcast, { type = "need", seq = keeper.seq, chunks = list, area = area,
    label = os.getComputerLabel() or ("Turtle " .. ID) }, LOAD_PROTOCOL)
  keeper.sent = os.clock()
end

-- Tells the chunk keeper which chunks this turtle needs: home, current
-- position, work chunk and the given extra chunks (e.g. a route). If a
-- keeper is running, waits until it has loaded them.
function F.requestChunks(extra)
  if not S or not modem then return end
  local set = {}
  F.homeChunks(set)
  if S.chunk and S.loadRoute then
    -- the fixed way between home and the chunk being dug (all trips use it,
    -- so the list only changes when the turtle takes the next chunk)
    for _, key in ipairs(S.loadRoute) do set[key] = true end
  end
  set[F.chunkKey(pos.x, pos.z)] = true
  if S.chunk then set[S.chunk] = true end
  for _, key in ipairs(extra or {}) do set[key] = true end
  local same = true
  for key in pairs(set) do if not keeper.need[key] then same = false end end
  for key in pairs(keeper.need) do if not set[key] then same = false end end
  if same then return end
  keeper.need = set
  keeper.seq = keeper.seq + 1
  F.sendNeed()
  -- no keeper known yet: give one a moment to answer (checked every 5 minutes)
  if not keeper.id and os.clock() - keeper.probe > 300 then
    keeper.probe = os.clock()
    local deadline = os.clock() + 2
    while not keeper.id and os.clock() < deadline do sleep(0.2) end
  end
  -- once a keeper has answered, wait for it: driving on could take the turtle
  -- into an unloaded chunk, where it would stop
  if keeper.id then
    local start, lastSend, warned = os.clock(), os.clock(), false
    local oldText, oldAlert = status.text, status.alert
    while keeper.ack < keeper.seq do
      local waited = os.clock() - start
      if waited > KEEPER_PATIENCE then
        print("The chunk keeper does not answer, going on without it.")
        keeper.id, S.keeperId = nil, nil
        break
      end
      if waited > 5 and not warned then
        print("Waiting for the chunk keeper ...")
        F.setStatus("Waiting for the chunk keeper", true)
        warned = true
      end
      if os.clock() - lastSend >= 10 then
        F.sendNeed()
        lastSend = os.clock()
      end
      sleep(0.5)
    end
    if warned then F.setStatus(oldText, oldAlert) end
  end
end

-- The 8 chunks around the one at x, z.
function F.neighbourChunks(x, z)
  local list = {}
  for dx = -1, 1 do
    for dz = -1, 1 do
      if dx ~= 0 or dz ~= 0 then list[#list + 1] = F.chunkKey(x + dx * CHUNK, z + dz * CHUNK) end
    end
  end
  return list
end

-- The turtle stops: it does not need any chunk any more.
function F.releaseChunks()
  keeper.need = {}
  keeper.seq = keeper.seq + 1
  F.sendNeed()
end

function F.goHome()
  local ex, ez = F.entryOf(S.home)
  if not F.atHomeColumn() then
    -- leave the area one block above the home (the space above the home is
    -- free), so a torch on the floor in front of the home stays
    F.travelTo(ex, S.home.y + 1, ez, true)
    F.face((S.home.facing + 2) % 4)
    if not F.move("forward", { noDig = true }) then
      F.mustMove("down")
      F.mustMove("forward", { noDig = true })
    end
  end
  while pos.y > S.home.y do F.mustMove("down", { noDig = true }) end
end

-- Rough number of moves from the home to a target (for the fuel estimate).
-- Blocks to walk on the planned way home (through the chunks on the route,
-- which can be much longer than the straight line). Cached per chunk.
F.routeCache = {}
function F.routeBlocks(t)
  local from = F.chunkKey(t.x, t.z)
  local ex, ez = F.entryOf(S.home)
  local to = F.chunkKey(ex, ez)
  if not rects[from] or not rects[to] then return 0 end
  local c = F.routeCache[from]
  if not c or os.clock() - c.at > 60 then
    local ok, path = pcall(F.route, from, to)
    c = { chunks = ok and #path or 1, at = os.clock() }
    F.routeCache[from] = c
  end
  -- across a chunk up to 1.5 chunk widths (in at one side, out at another)
  return math.floor(c.chunks * CHUNK * 1.5)
end

function F.distFromHome(t)
  local ex, ez = F.entryOf(S.home)
  local lane = S.area.floor + 2
  local straight = math.abs(t.x - ex) + math.abs(t.z - ez) + ROUTE_MARGIN
  return math.max(straight, F.routeBlocks(t))
    + math.abs(t.y - lane) + math.abs(lane - S.home.y) + 2
end

function F.storageClimb() return 2 * (S.storageLevels - 1) end

function F.needsFuel()
  if F.unlimitedFuel() then return false end
  local need = math.min(F.distFromHome(pos) + F.storageClimb() + FUEL_RESERVE, F.fuelLimit())
  if turtle.getFuelLevel() >= need then return false end
  if F.refuelFromSlot(need) then return false end
  F.absorbMinedFuel()
  return not F.refuelFromSlot(need)
end

-- Fuel for a trip from here to t and from there back home.
function F.tripFuel(t)
  return math.abs(pos.x - t.x) + math.abs(pos.z - t.z) + math.abs(pos.y - t.y) + ROUTE_MARGIN
    + F.distFromHome(t) + F.storageClimb() + FUEL_RESERVE
end

------------------------------------------------------------------ chest handling
-- All functions in this section expect the turtle to be at its home.
function F.backDir() return (S.home.facing + 2) % 4 end

-- Counts the storage chests stacked behind the home by moving up the column
-- above the home. That column is outside the area, so the turtle only digs
-- there when `dig` is set (the player agreed). Returns the number of chests
-- and the name of a block that stopped the count (or nil).
function F.countStorageChests(dig)
  F.face(F.backDir())
  local count, blocker = 0, nil
  while count < MAX_STORAGE_CHESTS do
    sleep(0.1) -- give the peripheral of the new chest time to attach
    if not F.inventoryInFront() then break end
    count = count + 1
    if S then F.noteChestFill(count) end
    if count >= MAX_STORAGE_CHESTS then break end
    if not F.move("up", { noDig = true }) then
      local found, block = turtle.inspectUp()
      if not found or F.isTurtle(block) then break end
      if dig and not block.name:find("chest") and not block.name:find("barrel") and not block.name:find("shulker") then
        if not (turtle.digUp() and F.move("up", { noDig = true })) then blocker = block.name break end
      else
        blocker = block.name
        break
      end
    end
  end
  while pos.y > S.home.y do F.mustMove("down", { noDig = true }) end
  return math.max(count, 1), blocker
end

-- Notes how full the storage chest in front is (S.storeFill[level] =
-- { used, size } in slots; shown on minerhub).
function F.noteChestFill(level)
  local chest = peripheral.wrap("front")
  if not (chest and chest.list and chest.size) then return end
  local okSize, size = pcall(chest.size)
  local okList, items = pcall(chest.list)
  if not (okSize and okList and type(size) == "number" and type(items) == "table") then return end
  local used = 0
  for _ in pairs(items) do used = used + 1 end
  S.storeFill = S.storeFill or {}
  S.storeFill[level] = { used = used, size = size }
end

-- Merges partial stacks of the same item in the chest in front, so slots
-- become free. (Items dropped in are added to existing stacks anyway; partial
-- stacks come from items taken out or put in by hand.) Returns the number
-- of slots freed.
function F.compactChest()
  local chest = peripheral.wrap("front")
  if not (chest and chest.list and chest.pushItems) then return 0 end
  local ok, items = pcall(chest.list)
  if not ok or type(items) ~= "table" then return 0 end
  local name = peripheral.getName(chest)
  -- partial stacks per kind of item (name + nbt)
  local groups = {}
  for slot, item in pairs(items) do
    local key = item.name .. "|" .. tostring(item.nbt)
    groups[key] = groups[key] or {}
    table.insert(groups[key], slot)
  end
  local freed = 0
  for _, slots in pairs(groups) do
    if #slots > 1 then
      table.sort(slots)
      local okD, detail = pcall(chest.getItemDetail, slots[1])
      local max = okD and type(detail) == "table" and detail.maxCount or 64
      local partial = {}
      for _, slot in ipairs(slots) do
        if items[slot].count < max then partial[#partial + 1] = slot end
      end
      -- fill the first partial stacks from the last ones
      local first, last = 1, #partial
      while first < last do
        local to, from = partial[first], partial[last]
        local room = max - items[to].count
        if room <= 0 then
          first = first + 1
        else
          local okP, moved = pcall(chest.pushItems, name, from, room, to)
          moved = okP and moved or 0
          if moved <= 0 then break end
          items[to].count = items[to].count + moved
          items[from].count = items[from].count - moved
          if items[from].count <= 0 then
            freed = freed + 1
            last = last - 1
          end
        end
      end
    end
  end
  return freed
end

-- Drops into the chest in front; when it is full, compacts the chest first
-- and tries again. Notes how full the chest is.
function F.dropInto(keep, level)
  local done = F.dropAllHere(keep)
  if not done then
    local freed = F.compactChest()
    if freed > 0 then
      print(("Compacted storage chest %d: %d slot(s) free."):format(level, freed))
      done = F.dropAllHere(keep)
    end
  end
  F.noteChestFill(level)
  return done
end

-- Counts the storage chests again (minerhub [Recheck chests]): climbs the
-- whole column, notes how full each chest is. Chests can be added or
-- removed by the player at any time.
function F.recheckStorage()
  S.recheckStorage = nil
  F.setStatus("Checking the storage chests")
  local need = 2 * MAX_STORAGE_CHESTS
  if not F.unlimitedFuel() and turtle.getFuelLevel() < need then
    F.refuelFromSlot(need)
    if turtle.getFuelLevel() < need then F.fuelFromSideChests(need) end
  end
  F.face(F.backDir())
  local count = 0
  S.storeFill = {}
  while count < MAX_STORAGE_CHESTS do
    sleep(0.1) -- give the peripheral of a new chest time to attach
    if not F.inventoryInFront() then break end
    count = count + 1
    F.noteChestFill(count)
    if count >= MAX_STORAGE_CHESTS or not F.move("up", { noDig = true }) then break end
  end
  while pos.y > S.home.y do F.mustMove("down", { noDig = true }) end
  S.storageLevels = math.max(count, 1)
  F.save()
  local used, size = F.storageFill()
  print(("Storage: %d chest(s)%s."):format(count, size > 0 and (", " .. math.floor(100 * used / size + 0.5) .. "% full") or ""))
  sendStatus()
end

-- Slots used / slots in all known storage chests (0, 0 if unknown).
function F.storageFill()
  local used, size = 0, 0
  for level, f in pairs(S.storeFill or {}) do
    if level <= S.storageLevels then used, size = used + f.used, size + f.size end
  end
  return used, size
end

-- Drops everything (but `keep`) into the chest in front. Every slot is
-- tried, also after one did not fit: a full chest still takes items that
-- top up a stack of the same kind in it (27 seeds + 37 more), so stacks are
-- filled before a new one is started in the chest above. Returns true if
-- nothing is left.
function F.dropAllHere(keep)
  local all = true
  for slot = 1, LAST_STORAGE_SLOT do
    if not keep[slot] and turtle.getItemCount(slot) > 0 then
      turtle.select(slot)
      turtle.drop()
      if turtle.getItemCount(slot) > 0 then all = false end
    end
  end
  if F.wrongInFuelSlot() or (turtle.getItemCount(FUEL_SLOT) > 0 and not F.slotHasFuel(FUEL_SLOT)) then
    turtle.select(FUEL_SLOT)
    turtle.drop()
    if turtle.getItemCount(FUEL_SLOT) > 0 then all = false end
  end
  turtle.select(1)
  return all
end

-- Unloads into the storage chests, bottom one first. Keeps torches and one
-- stack of filler unless `everything` is set.
-- Enough fuel to climb to the top storage chest and back? Takes fuel from
-- the fuel slot, mined fuel or the fuel chests if needed.
function F.fuelForClimb()
  if F.unlimitedFuel() then return true end
  local need = F.storageClimb() + 4 -- one level more: to look for a chest put there later
  if turtle.getFuelLevel() >= need then return true end
  if F.refuelFromSlot(need) then return true end
  F.absorbMinedFuel()
  if F.refuelFromSlot(need) then return true end
  F.burnBonusFuel()
  if turtle.getFuelLevel() >= need then return true end
  F.fuelFromSideChests(need)
  return turtle.getFuelLevel() >= need
end

function F.unload(everything)
  F.burnBonusFuel()
  local keep = everything and {} or F.keptSlots()
  local warned, attempt, noFuel = false, 0, false
  if S.recheckStorage then F.recheckStorage() end
  while true do
    attempt = attempt + 1
    F.face(F.backDir())
    local done = F.inventoryInFront() and F.dropInto(keep, 1)
    local climb = attempt == 1 or attempt % 6 == 0
    if climb and not done then
      noFuel = not F.fuelForClimb()
      if noFuel then climb = false end
    end
    F.face(F.backDir())
    -- up through the known chests, and one level more: a chest the player
    -- put on top later is found and used from now on
    while climb and not done and pos.y < S.home.y + math.min(S.storageLevels, MAX_STORAGE_CHESTS - 1) do
      if not F.move("up", { noDig = true }) then break end
      if not F.inventoryInFront() then break end
      local level = pos.y - S.home.y + 1
      if level > S.storageLevels then
        S.storageLevels = level
        F.save()
        print(("Found another storage chest (%d now)."):format(level))
      end
      done = F.dropInto(keep, level)
    end
    while pos.y > S.home.y do F.mustMove("down", { noDig = true }) end
    if done then
      if warned then print("Unloaded, thanks!") end
      return
    end
    if noFuel then
      -- the upper chests are not full: the turtle cannot get up there
      if warned ~= "fuel" then
        print("The bottom chest is full and there is no fuel to reach the chests above. Please put fuel into the turtle or the fuel chest...")
        F.setStatus("No fuel to reach the upper chests!", true)
        warned = "fuel"
      end
    elseif warned ~= "full" then
      print("All storage chests are full (or missing)! Please make room...")
      F.setStatus("Storage chests full!", true)
      warned = "full"
    end
    sendStatus()
    for _ = 1, 10 do
      sleep(1)
      if S.recheckStorage then F.recheckStorage() attempt = 0 break end
    end
  end
end

-- Moves a wanted stack in the chest in front to its first slot and sucks it
-- into `target`. Needs the inventory API of CC: Tweaked.
function F.takeFromChest(isWanted, target, count)
  local chest = peripheral.wrap("front")
  if not (chest and chest.list and chest.pushItems) then return false end
  local ok, items = pcall(chest.list)
  if not ok or not items then return false end
  local from
  for slot, item in pairs(items) do
    if isWanted(item.name) then from = slot break end
  end
  if not from then return false end
  local parked
  if from ~= 1 then
    if items[1] then
      parked = F.freeSlot(false)
      if not parked or parked == target then return false end
      turtle.select(parked)
      if not turtle.suck() then turtle.select(1) return false end
    end
    pcall(chest.pushItems, peripheral.getName(chest), from, nil, 1)
  end
  turtle.select(target)
  -- only as many as fit into the target slot: the rest would spill into the
  -- next slots, after slot 15 into the fuel slot
  local space = math.min(turtle.getItemSpace(target), count or 64)
  local got = space > 0 and turtle.suck(space)
  if parked then
    turtle.select(parked)
    turtle.drop()
  end
  turtle.select(1)
  return got
end

------------------------------------------------------------------ fuel statistics
-- Fuel used per hour of work: only intervals in which the turtle used fuel
-- count (waiting at home or paused does not). Recent work counts most
-- (about the last half hour). Kept in S.fuelUse { used, active }.
local fuelSample, workSample = {}, nil
function F.trackFuel()
  if not S or F.unlimitedFuel() then return end
  local now, level = os.epoch("utc") / 1000, turtle.getFuelLevel()
  -- time spent on chunks (for the estimates): not paused, not while off
  if workSample and S.chunk and not S.hold then
    local dt = now - workSample
    if dt > 0 and dt < 60 then S.workSecs = (S.workSecs or 0) + dt end
  end
  workSample = now
  if fuelSample.level and fuelSample.at then
    local used, dt = fuelSample.level - level, now - fuelSample.at
    if used > 0 then S.fuelSpent = (S.fuelSpent or 0) + used end
    if used > 0 and dt > 0 and dt < 120 then
      local u = S.fuelUse or { used = 0, active = 0 }
      local keep = math.exp(-dt / 1800)
      u.used, u.active = u.used * keep + used, u.active * keep + dt
      S.fuelUse = u
    end
  end
  fuelSample.level, fuelSample.at = level, now
end

-- Fuel per hour of work, or nil while there is too little to go by.
function F.fuelRate()
  local u = S and S.fuelUse
  if not u or u.active < 120 then return nil end
  return u.used / u.active * 3600
end

-- Fuel carried as items: the fuel slot and mined fuel of the same kind.
function F.carriedFuel()
  local total = 0
  for slot = 1, FUEL_SLOT do
    local item = turtle.getItemDetail(slot)
    if item and (slot == FUEL_SLOT or item.name == (S and S.fuelName)) and FUEL_NAMES[item.name] then
      total = total + item.count * (F.fuelValue(item.name) or 0)
    end
  end
  return total
end

-- Looks into the fuel chests left and right of the home (at home only) and
-- remembers how much fuel is in them, with their position: minerhub adds up
-- chests that several turtles share.
function F.scanFuelChests()
  if not S or F.unlimitedFuel() then return end
  local list = {}
  for _, side in ipairs(F.sideDirs()) do
    F.face(side)
    local chest = F.inventoryInFront() and peripheral.wrap("front")
    if chest and chest.list then
      local ok, items = pcall(chest.list)
      if ok and type(items) == "table" then
        local fuel = 0
        for _, item in pairs(items) do
          if FUEL_NAMES[item.name] then fuel = fuel + item.count * (F.fuelValue(item.name) or 0) end
        end
        list[#list + 1] = { x = S.home.x + DX[side], y = S.home.y, z = S.home.z + DZ[side], fuel = fuel, at = os.epoch("utc") }
      end
    end
  end
  S.fuelChests = list
end

function F.sideDirs()
  return { (S.home.facing + 3) % 4, (S.home.facing + 1) % 4 } -- left, right
end

-- Fuel from the fuel chests left and right of the home.
function F.fuelFromSideChests(need)
  for _, side in ipairs(F.sideDirs()) do
    F.face(side)
    if F.inventoryInFront() then
      for _ = 1, 200 do
        if F.wrongInFuelSlot() or (turtle.getItemCount(FUEL_SLOT) > 0 and not F.slotHasFuel(FUEL_SLOT)) then
          if not F.moveFuelSlotToStorage() then break end
        end
        if turtle.getItemCount(FUEL_SLOT) == 0 then
          if not F.takeFromChest(function(name) return FUEL_NAMES[name] end, FUEL_SLOT) then
            -- a chest the turtle can look into has no fuel: done. Only a
            -- container it cannot look into is tried blindly.
            local chest = peripheral.wrap("front")
            if chest and chest.list then break end
            turtle.select(FUEL_SLOT)
            local got = turtle.suck()
            turtle.select(1)
            if not got then break end
          end
          if not F.slotHasFuel(FUEL_SLOT) then
            local item = turtle.getItemDetail(FUEL_SLOT)
            if not (item and TORCH_NAMES[item.name]) then
              print("A fuel chest contains something that is not fuel or torches!")
            end
            F.moveFuelSlotToStorage()
            break
          end
          F.rememberFuel()
        end
        if turtle.getFuelLevel() >= need then break end
        F.refuelFromSlot(need)
      end
    end
  end
end

-- How many turtles share the fuel chest on `side` of the home (this one
-- included). Only turtles that still work or will take a chunk count.
function F.chestSharers(side)
  local x, z = S.home.x + DX[side], S.home.z + DZ[side]
  local free, owners = false, {}
  for _, rec in pairs(S.area.chunks) do
    if rec.s == "free" then free = true end
    if rec.s == "claimed" and rec.o then owners[rec.o] = true end
  end
  local n = 0
  for id, h in pairs(S.area.homes or {}) do
    if h.y == S.home.y and type(h.facing) == "number" and (id == ID or free or owners[id]) then
      local l, r = (h.facing + 3) % 4, (h.facing + 1) % 4
      if (h.x + DX[l] == x and h.z + DZ[l] == z) or (h.x + DX[r] == x and h.z + DZ[r] == z) then n = n + 1 end
    end
  end
  return math.max(1, n)
end

-- The fuel to carry (in the turtle + fuel slot) when leaving home. Once a
-- chunk with statistics is finished: this turtle's part of the fuel the
-- rest of the area needs (estimate) plus FUEL_BUFFER, else REFUEL_TARGET.
function F.fuelTarget()
  local est = F.estimateArea(S.area)
  local target = REFUEL_TARGET
  if est then
    local owners, n = {}, 0
    for _, rec in pairs(S.area.chunks) do
      if rec.s == "claimed" and rec.o and not owners[rec.o] then owners[rec.o], n = true, n + 1 end
    end
    if not owners[ID] then n = n + 1 end
    local mine = S.chunk and est.chunks[S.chunk] and est.chunks[S.chunk].fuel or 0
    target = math.max(mine, est.fuel / n) * FUEL_BUFFER + MIN_WORK_FUEL
  end
  target = math.floor(math.min(target, F.fuelLimit()))
  S.fuelTarget = target
  return target
end

-- At home: takes fuel from the fuel chests until the turtle carries
-- `target` (fuel level + the fuel slot). The fuel slot is filled; when it is
-- full, some of it is burnt to make room. From a shared chest the turtle
-- takes at most an equal part (FUEL_FAIR_SHARE).
function F.topUpFuel(target)
  local function slotFuel()
    local item = turtle.getItemDetail(FUEL_SLOT)
    if not item or not FUEL_NAMES[item.name] then return 0 end
    return item.count * (F.fuelValue(item.name) or 0)
  end
  if turtle.getFuelLevel() + slotFuel() >= target then return end
  F.setStatus("Taking fuel along")
  for _, side in ipairs(F.sideDirs()) do
    F.face(side)
    local chest = F.inventoryInFront() and peripheral.wrap("front")
    if chest and chest.list then
      local allowance = math.huge
      if FUEL_FAIR_SHARE then
        local sharers = F.chestSharers(side)
        if sharers > 1 then
          local inChest = 0
          local ok, items = pcall(chest.list)
          for _, it in pairs(ok and items or {}) do
            if FUEL_NAMES[it.name] then inChest = inChest + it.count * (F.fuelValue(it.name) or 0) end
          end
          allowance = inChest / sharers
        end
      end
      local taken, burntForKind = 0, false
      for _ = 1, 100 do
        local level = turtle.getFuelLevel()
        if level + slotFuel() >= target or taken >= allowance then break end
        local item = turtle.getItemDetail(FUEL_SLOT)
        if item and (F.wrongInFuelSlot() or not FUEL_NAMES[item.name]) then
          if not F.moveFuelSlotToStorage() then break end -- e.g. an empty bucket
          item = nil
        end
        local value = item and F.fuelValue(item.name) or 120
        local space = item and turtle.getItemSpace(FUEL_SLOT) or 64
        if space == 0 then
          -- the slot is full: burn some of it (the fuel stays with the turtle)
          local n = math.min(item.count, math.floor((F.fuelLimit() - level) / value))
          if n <= 0 then break end
          turtle.select(FUEL_SLOT)
          turtle.refuel(n)
          turtle.select(1)
        else
          local wanted = math.ceil((target - level - slotFuel()) / value)
          if allowance < math.huge then wanted = math.min(wanted, math.ceil((allowance - taken) / value)) end
          local before = turtle.getItemCount(FUEL_SLOT)
          local name = item and item.name
          F.takeFromChest(function(n) if name then return n == name end return FUEL_NAMES[n] == true end,
            FUEL_SLOT, math.min(space, math.max(1, wanted)))
          local got = turtle.getItemCount(FUEL_SLOT) - before
          if got <= 0 then
            -- the chest has another kind of fuel: burn the slot empty first
            if not item or burntForKind or item.count * value > F.fuelLimit() - level then break end
            burntForKind = true
            turtle.select(FUEL_SLOT)
            turtle.refuel()
            turtle.select(1)
          else
            F.rememberFuel()
            local now = turtle.getItemDetail(FUEL_SLOT)
            taken = taken + got * ((now and F.fuelValue(now.name)) or value)
          end
        end
      end
    end
  end
end

function F.ensureFuel(need)
  if F.unlimitedFuel() then return end
  need = math.min(need, F.fuelLimit())
  local warned = false
  while true do
    F.refuelFromSlot(need)
    if turtle.getFuelLevel() < need then F.fuelFromSideChests(need) end
    if turtle.getFuelLevel() < need then
      F.face(F.backDir())
      if F.takeFromChest(function(name) return FUEL_NAMES[name] end, FUEL_SLOT) then F.refuelFromSlot(need) end
    end
    F.rememberFuel()
    if turtle.getFuelLevel() >= need then
      if warned then print("Got fuel, thanks!") end
      return
    end
    if not warned then
      print(("Not enough fuel (%d of %d)."):format(turtle.getFuelLevel(), need))
      print("Put fuel into a fuel chest or into slot " .. FUEL_SLOT .. ".")
      F.setStatus("Waiting for fuel!", true)
      warned = true
    end
    sleep(5)
  end
end

-- Takes torches from the side chests.
function F.restockTorches()
  if not S.area.torches then return end
  local isTorch = function(name) return TORCH_NAMES[name] end
  for _, side in ipairs(F.sideDirs()) do
    F.face(side)
    for _ = 1, 4 do
      if F.countItems(TORCH_NAMES) >= TORCH_STOCK then return end
      local slot = F.findSlot(TORCH_NAMES)
      if slot and turtle.getItemSpace(slot) == 0 then slot = nil end
      slot = slot or F.freeSlot(true)
      if not (slot and F.inventoryInFront() and F.takeFromChest(isTorch, slot)) then break end
    end
  end
end

function F.service(target)
  F.setStatus("Unloading / refuelling")
  F.absorbMinedFuel()
  F.unload()
  F.ensureFuel(2 * F.distFromHome(target) + F.storageClimb() + MIN_WORK_FUEL)
  -- while at home anyway, take fuel along for the work ahead (fewer trips)
  if not F.unlimitedFuel() then F.topUpFuel(F.fuelTarget()) end
  F.restockTorches()
  F.scanFuelChests()
  F.face(F.backDir())
  if F.inventoryInFront() then F.dropAllHere(F.keptSlots()) end -- empty buckets
end

-- Before a longer trip: go home first if fuel or space would run out.
-- Counts a trip home by its reason (shown on minerhub). Junk is thrown
-- away first (in the area), so it does not end up in the storage chests.
function F.countTrip(reason)
  S.tripsBy = S.tripsBy or {}
  S.tripsBy[reason] = (S.tripsBy[reason] or 0) + 1
  if S.junk and F.inArea(pos.x, pos.y, pos.z) then F.dropJunk() end
end

function F.prepareTrip(t)
  local need = F.tripFuel(t)
  local fuelOk = F.unlimitedFuel() or turtle.getFuelLevel() >= need or F.refuelFromSlot(need)
  if fuelOk and not F.inventoryFull() then return end
  F.countTrip(fuelOk and "full" or "fuel")
  F.setStatus("Going home first")
  F.goHome()
  F.service(t)
end

------------------------------------------------------------------ maintenance
local MINING_PHASES = { band = true, cleanup = true, sweep = true, torch = true }

-- Checks whether another turtle has taken over our chunk.
function F.checkClaim()
  if S.chunk and MINING_PHASES[S.phase] then
    local rec = S.area.chunks[S.chunk]
    if not rec or rec.s ~= "claimed" or rec.o ~= ID then S.lostClaim = true end
  end
end

function F.stopWork()
  return S.finishChunk or S.lostClaim or S.leave
end

------------------------------------------------------------------ updates (minerupdate)
F.updateState = { failed = {} } -- want/hub: version minerhub offers; text: shown in minerhub

-- Versions rolled back on minerhub (or here after crashes) are never taken.
function F.blockedVersions()
  local f = fs.exists("/.minerupdate/blocked") and fs.open("/.minerupdate/blocked", "r")
  local t = f and textutils.unserialize(f.readAll())
  if f then f.close() end
  local set = {}
  for _, v in ipairs(type(t) == "table" and t or {}) do set[v] = true end
  return set
end

-- The last automatic rollback here (shown on minerhub), or nil.
function F.rollbackNote()
  local f = fs.exists("/.minerupdate/rolledback") and fs.open("/.minerupdate/rolledback", "r")
  local t = f and textutils.unserialize(f.readAll())
  if f then f.close() end
  return type(t) == "table" and t or nil
end

-- minerhub rolled a version back: block it and go back to msg.to (at the
-- next safe moment, like an update).
function F.onRollback(sender, msg)
  if type(msg.to) ~= "number" or not fs.exists(UPDATER) then return end
  local ok, U = pcall(function() return loadfile(UPDATER)("lib") end)
  if not ok or type(U) ~= "table" or not U.block then return end
  U.block(msg.block)
  local st = F.updateState
  if (VERSION > msg.to or U.isBlocked(VERSION)) and not U.isBlocked(msg.to) and not st.busy and st.want ~= msg.to then
    if st.failed[msg.to] and os.clock() - st.failed[msg.to] < 600 then return end
    st.want, st.hub, st.exact = msg.to, sender, true
  end
end

-- minerhub offers a new version: it is installed at the next safe moment.
function F.onUpdateRequest(sender, version)
  local st = F.updateState
  if type(version) ~= "number" or version <= VERSION or st.busy or st.want == version then return end
  if F.blockedVersions()[version] then return end
  if st.failed[version] and os.clock() - st.failed[version] < 600 then return end
  if not fs.exists(UPDATER) then
    if st.text ~= "minerupdate missing" then print("Version " .. version .. " is available, but minerupdate is not installed.") end
    st.text = "minerupdate missing"
    return
  end
  st.want, st.hub = version, sender
end

-- Downloads (from minerhub, else GitHub) and installs; restarts on success.
-- Returns false if it failed.
function F.installUpdate(restartArg)
  local st = F.updateState
  local version, hub, exact = st.want, st.hub, st.exact
  st.want, st.busy, st.exact = nil, true, nil
  st.text = (exact and "going back to v" or "updating to v") .. version
  F.setStatus((exact and "Going back to version " or "Updating to version ") .. version)
  print(("Updating to version %d ..."):format(version))
  sendStatus()
  local ok, err = pcall(function()
    local loader, problem = loadfile(UPDATER)
    if not loader then error(problem, 0) end
    local U = loader("lib")
    local done, why = U.update({ hub = hub, version = version, exact = exact,
      paths = { ["gpsminer.lua"] = "/" .. shell.getRunningProgram() } })
    if not done then error(why, 0) end
    if restartArg then U.restartOnce("gpsminer", restartArg)
    elseif not S then U.restartOnce("gpsminer") end -- with a job, the resume startup file restarts it
  end)
  st.busy = false
  if ok then
    print("Updated. Restarting ...")
    F.setStatus("Updated, restarting")
    st.text = "restarting"
    sendStatus()
    sleep(1)
    os.reboot()
  end
  st.failed[version] = os.clock()
  st.text = "update failed: " .. tostring(err)
  print("Update failed: " .. tostring(err))
  return false
end

-- With a job: home first (unload), update, and the job continues after the
-- restart. If the update fails, the turtle goes back to work.
function F.updateAtHome()
  if not F.updateState.want then return end
  local saved = { x = pos.x, y = pos.y, z = pos.z, facing = S.facing }
  local before = status.text
  F.countTrip("update")
  print("A new version is available - going home to update.")
  F.setStatus("Going home to update")
  F.goHome()
  F.unload()
  F.installUpdate()
  F.service(saved)
  F.setStatus("Going back to work")
  F.travelTo(saved.x, saved.y, saved.z, false)
  F.face(saved.facing)
  F.setStatus(before)
end

-- Pause / go home, requested by minerhub or the keys on the turtle.
function F.checkHold()
  if F.updateState.want then F.updateAtHome() end
  if not S.hold then return end
  local before = status.text
  if S.hold == "pause" then
    print("Paused.")
    F.setStatus("Paused")
    while S.hold == "pause" do
      if F.updateState.want then F.updateAtHome() F.setStatus("Paused") end
      sleep(1)
    end
  end
  if S.hold == "home" then
    print("Going home.")
    F.countTrip("called")
    F.setStatus("Called home")
    local saved = { x = pos.x, y = pos.y, z = pos.z, facing = S.facing }
    F.goHome()
    F.unload()
    F.setStatus("Waiting at home")
    while S.hold do
      if F.updateState.want then F.installUpdate() F.setStatus("Waiting at home") end
      sleep(1)
    end
    F.service(saved)
    F.setStatus("Going back to work")
    F.travelTo(saved.x, saved.y, saved.z, false)
    F.face(saved.facing)
  end
  print("Continuing.")
  F.setStatus(before)
end

function F.maintenance()
  F.checkHold()
  F.checkClaim()
  local lowFuel = F.needsFuel()
  local full = F.inventoryFull()
  if full then
    F.absorbMinedFuel()
    F.burnBonusFuel()
    if S.junk then F.dropJunk() end
    full = F.inventoryFull()
  end
  if not lowFuel and not full then return end
  local saved = { x = pos.x, y = pos.y, z = pos.z, facing = S.facing }
  local reason = lowFuel and "Fuel low" or "Inventory full"
  print(reason .. ", going home.")
  local oldStatus = status.text
  F.setStatus("Going home: " .. reason:lower())
  S.trips = S.trips + 1
  F.countTrip(lowFuel and "fuel" or "full")
  F.goHome()
  F.service(saved)
  F.setStatus("Going back to work")
  F.travelTo(saved.x, saved.y, saved.z, false)
  F.face(saved.facing)
  F.setStatus(oldStatus)
end

------------------------------------------------------------------ mining
function F.mine(dir)
  F.maintenance()
  F.mustMove(dir)
end

-- Walks inside the own chunk (digging, with maintenance).
function F.walkWork(x, z)
  if pos.x ~= x then F.face(pos.x < x and EAST or WEST) end
  while pos.x ~= x do F.mine("forward") end
  if pos.z ~= z then F.face(pos.z < z and SOUTH or NORTH) end
  while pos.z ~= z do F.mine("forward") end
end

function F.climbTo(y)
  while pos.y < y do
    F.maintenance()
    local ok, err = F.move("up")
    if not ok then
      print("Cannot go further up: " .. tostring(err))
      return false
    end
  end
  while pos.y > y do F.mine("down") end
  return true
end

function F.workPosition(c, mode)
  if mode == "band" then
    local _, _, up = F.clear("up")
    if up and F.isSource(up) and F.fillLiquid("up", true) then
      S.liquidAbove = true -- removed by an extra pass through that layer
    end
    if pos.y > S.area.floor then
      local _, _, down = F.clear("down")
      if down and F.isSource(down) then F.fillLiquid("down", false) end
    end
    S_clearedAt = os.clock() -- after both digs: liquid starts to flow in now
  elseif mode == "sweep" then
    F.clear("up")
  end
  if SEAL_WALLS and (mode ~= "sweep" or S.lap == 1) then
    if mode == "band" and SEAL_ALL_LAYERS then F.sealWallsAllLayers(c) else F.sealWalls(c) end
  end
end

-- Digs one layer of chunk c in a snake pattern, starting in a corner.
-- Returns false if the work was interrupted.
-- S.column remembers the column, so after a restart the turtle continues
-- there instead of starting the layer again (see F.columnStart).
function F.mineLayer(c, mode)
  F.workPosition(c, mode)
  local sideways = (S.corner.x == c.x1) and EAST or WEST
  for column = S.column or 1, c.x2 - c.x1 + 1 do
    S.column = column
    local targetZ  = (pos.z == c.z1) and c.z2 or c.z1
    local alongDir = (targetZ > pos.z) and SOUTH or NORTH
    while pos.z ~= targetZ do
      if F.stopWork() then return false end
      F.face(alongDir)
      F.mine("forward")
      F.workPosition(c, mode)
    end
    if column < c.x2 - c.x1 + 1 then
      if F.stopWork() then return false end
      F.face(sideways)
      F.mine("forward")
      F.workPosition(c, mode)
    end
  end
  S.column = nil
  return true
end

-- Where column k of the current layer starts (the layer starts at S.corner,
-- and the columns go back and forth).
function F.columnStart(c, k)
  local dir = (S.corner.x == c.x1) and 1 or -1
  local otherZ = (S.corner.z == c.z1) and c.z2 or c.z1
  return S.corner.x + dir * (k - 1), (k % 2 == 1) and S.corner.z or otherZ
end

function F.chunkRecord() return S.area.chunks[S.chunk] end

-- Tells the other turtles how far this chunk is done (pass and stage), so
-- another turtle can continue there if this one gives the chunk back.
function F.setProgress(y, stage)
  local rec = F.chunkRecord()
  if rec and rec.o == ID then
    if y then rec.y = y end
    if stage then rec.stage = stage end
    rec.v = (rec.v or 0) + 1
    F.save()
    broadcastArea()
  end
end

function F.firstLayer()
  return S.area.floor + (BAND == 3 and 1 or 0)
end

function F.beginPass(phase, y, topDone)
  S.phase, S.layer, S.column = phase, y, nil
  S.corner = { x = pos.x, z = pos.z }
  S.dug, S.liquidAbove = 0, false
  F.save()
  if phase == "band" then F.setProgress(y) end
  if F.climbTo(y) then return true end
  if pos.y > topDone then
    S.layer = pos.y
    F.save()
    return true
  end
  return false
end

function F.beginSweep()
  S.phase, S.layer, S.lap, S.column = "sweep", S.area.floor, 1, nil
  S.corner = { x = pos.x, z = pos.z }
  S.dug = 0
  F.save()
  F.setProgress(nil, "sweep")
  while pos.y > S.area.floor do F.mine("down") end
end

function F.afterPass()
  if S.emptyPasses >= EMPTY_PASSES_TO_STOP then
    F.beginSweep()
    return
  end
  local middle, topDone
  if S.phase == "cleanup" then
    middle, topDone = S.layer - 1, S.layer
  else
    middle, topDone = S.layer, S.layer + (BAND == 3 and 1 or 0)
  end
  if not F.beginPass("band", middle + BAND, topDone) then F.beginSweep() end
end

-- Torch positions in a chunk: every floor block is at most
-- TORCH_MAX_DISTANCE blocks (walking distance) away from a torch.
function F.torchSpots(c)
  local a = math.max(1, math.floor(TORCH_MAX_DISTANCE / 3))
  local b = TORCH_MAX_DISTANCE - a
  local w, d = c.x2 - c.x1 + 1, c.z2 - c.z1 + 1
  local nx, nz = math.ceil(w / (2 * a)), math.ceil(d / (2 * b))
  local spots = {}
  for i = 0, nx - 1 do
    local x = c.x1 + math.floor((i + 0.5) * w / nx)
    local first, last, step = 0, nz - 1, 1
    if i % 2 == 1 then first, last, step = last, first, -1 end
    for j = first, last, step do
      local z = c.z1 + math.floor((j + 0.5) * d / nz)
      if F.isEntryCell(x, z) then -- keep the way to a home free
        if z < c.z2 then z = z + 1 else z = z - 1 end
      end
      spots[#spots + 1] = { x = x, z = z }
    end
  end
  return spots
end

function F.placeTorches(c)
  if F.countItems(TORCH_NAMES) == 0 then
    print("No torches, skipping.")
    return true
  end
  F.climbTo(S.area.floor + 1)
  for _, spot in ipairs(F.torchSpots(c)) do
    if F.stopWork() then return false end
    F.walkWork(spot.x, spot.z)
    local found = turtle.inspectDown()
    local slot = F.findSlot(TORCH_NAMES)
    if not slot then break end
    if not found then
      turtle.select(slot)
      turtle.placeDown()
      turtle.select(1)
    end
  end
  return true
end

------------------------------------------------------------------ choosing chunks
function F.chooseFree()
  local ex, ez = F.entryOf(S.home)
  local best, bestScore
  for key, rec in pairs(S.area.chunks) do
    if rec.s == "free" then
      local cx, cz = F.center(rects[key])
      local score = math.abs(cx - ex) + math.abs(cz - ez)
      if not best or score < bestScore or (score == bestScore and key < best) then
        best, bestScore = key, score
      end
    end
  end
  return best
end

-- Takes the nearest free chunk and waits whether another turtle took it
-- first. Returns the chunk key, or nil if no free chunk is left.
function F.claimChunk()
  -- a chunk that is still marked as ours (the turtle restarted while it
  -- waited for objections): continue with it, nobody else may take it
  for key, rec in pairs(S.area.chunks) do
    if rec.s == "claimed" and rec.o == ID and rects[key] then return key end
  end
  while true do
    local key = F.chooseFree()
    if not key then return nil end
    local rec = S.area.chunks[key]
    S.area.chunks[key] = { s = "claimed", o = ID, t = os.epoch("utc"), v = (rec.v or 0) + 1, y = rec.y, stage = rec.stage, g = rec.g }
    F.save()
    broadcastArea()
    sleep(CLAIM_WAIT)
    local now = S.area.chunks[key]
    if now.s == "claimed" and now.o == ID then
      -- statistics for the estimates: only a chunk dug from the start counts
      S.cs = { key = key, f = S.fuelSpent or 0, t = S.workSecs or 0, full = rec.y == nil and rec.stage == nil }
      return key
    end
    print("Another turtle was faster, trying the next chunk.")
  end
end

function F.markDone()
  local rec = F.chunkRecord()
  if rec then
    rec.s, rec.v = "done", (rec.v or 0) + 1
    local cs, r = S.cs, rects[S.chunk]
    if cs and cs.key == S.chunk and cs.full and cs.top and r then
      rec.st = { f = (S.fuelSpent or 0) - cs.f, t = math.floor((S.workSecs or 0) - cs.t),
        top = cs.top, e = EMPTY_LAYERS_TO_STOP, cols = (r.x2 - r.x1 + 1) * (r.z2 - r.z1 + 1) }
    end
  end
  S.cs = nil
  print("Chunk done.")
  S.chunk, S.phase = nil, "pick"
  F.save()
  broadcastArea()
end

-- Gives the chunk back (e.g. when leaving the area); another turtle
-- continues at the pass where this one stopped.
function F.releaseChunk()
  local rec = S.chunk and F.chunkRecord()
  if rec and rec.s == "claimed" and rec.o == ID then
    local y = rec.y
    if S.phase == "band" then y = S.layer end
    if S.phase == "cleanup" then y = S.layer - 1 end
    S.area.chunks[S.chunk] = { s = "free", v = (rec.v or 0) + 1, y = y, stage = rec.stage, g = rec.g }
    broadcastArea()
  end
  S.chunk = nil
  F.save()
end

------------------------------------------------------------------ the job
function F.finishChunkNow(c)
  S.finishChunk = nil
  if S.phase == "band" or S.phase == "cleanup" then
    print("Chunk marked as finished.")
    while pos.y > S.area.floor do F.mine("down") end
    local x = (math.abs(pos.x - c.x1) <= math.abs(pos.x - c.x2)) and c.x1 or c.x2
    local z = (math.abs(pos.z - c.z1) <= math.abs(pos.z - c.z2)) and c.z1 or c.z2
    F.walkWork(x, z)
    F.beginSweep()
  elseif S.phase == "sweep" or S.phase == "torch" then
    F.markDone()
  else
    F.save()
  end
end

function F.runPhases()
  while S.phase ~= "done" and S.phase ~= "left" do
    local c = S.chunk and rects[S.chunk]

    if S.leave then
      print("Leaving the area.")
      F.setStatus("Leaving the area")
      F.releaseChunk()
      F.goHome()
      F.unload(true)
      S.phase, S.leave = "left", nil
      F.save()

    elseif S.lostClaim then
      print("Another turtle took this chunk.")
      S.lostClaim, S.chunk, S.phase = nil, nil, "pick"
      F.save()

    elseif S.finishChunk then
      F.finishChunkNow(c)

    elseif S.phase == "pick" then
      F.setStatus("Choosing a chunk")
      local key = F.claimChunk()
      if key then
        local r = rects[key]
        local stage = S.area.chunks[key].stage
        S.chunk = key
        S.loadRoute = F.route(F.chunkKey(F.entryOf(S.home)), key)
        -- start in the corner closest to the turtle
        local x = (math.abs(pos.x - r.x1) <= math.abs(pos.x - r.x2)) and r.x1 or r.x2
        local z = (math.abs(pos.z - r.z1) <= math.abs(pos.z - r.z2)) and r.z1 or r.z2
        S.phase, S.layer = "band", S.area.chunks[key].y or F.firstLayer()
        if stage == "sweep" then
          -- another turtle already dug this chunk up to the top
          S.phase, S.layer, S.lap = "sweep", S.area.floor, 1
        elseif stage == "torch" then
          S.phase, S.layer = "torch", S.area.floor + 1
          x, z = F.center(r)
        end
        S.corner = { x = x, z = z }
        S.emptyPasses, S.dug, S.liquidAbove, S.column = 0, 0, false, nil
        F.save()
        print(("Chunk %s (x %d..%d, z %d..%d)"):format(key, r.x1, r.x2, r.z1, r.z2))
        local target = { x = x, y = S.layer, z = z }
        F.prepareTrip(target)
        F.setStatus("Going to chunk " .. key)
        F.travelTo(x, S.layer, z, false)
      else
        local total, done = F.countChunks(S.area)
        if done == total then
          print("All chunks are done.")
          S.phase = "done"
          F.save()
        else
          -- other turtles still work; wait in case a chunk is given back
          if not (F.atHomeColumn() and pos.y == S.home.y) then
            print("No free chunk left, waiting at home.")
            F.goHome()
            F.unload()
          end
          F.setStatus(("Waiting: %d chunk(s) still being dug by others"):format(total - done))
          for _ = 1, 20 do
            if F.updateState.want or S.hold then break end
            sleep(1)
          end
          F.checkHold()
        end
      end

    elseif S.phase == "band" then
      F.setStatus("Mining")
      if BAND == 3 then
        print(("Digging layers %d-%d ..."):format(S.layer - 1, S.layer + 1))
      else
        print(("Digging layer %d ..."):format(S.layer))
      end
      if F.mineLayer(c, BAND == 3 and "band" or "single") then
        if S.dug > 0 then
          S.emptyPasses = 0
        else
          S.emptyPasses = S.emptyPasses + 1
          print(("Nothing found (%d/%d)."):format(S.emptyPasses, EMPTY_PASSES_TO_STOP))
        end
        F.save()
        if S.liquidAbove then
          print("Removing liquids above ...")
          if not F.beginPass("cleanup", S.layer + 1, S.layer) then F.afterPass() end
        else
          F.afterPass()
        end
      end

    elseif S.phase == "cleanup" then
      F.setStatus("Removing liquids")
      if F.mineLayer(c, "single") then F.afterPass() end

    elseif S.phase == "sweep" then
      F.setStatus(("Sweeping the floor (lap %d)"):format(S.lap))
      print(("Sweeping the floor, lap %d ..."):format(S.lap))
      if F.mineLayer(c, "sweep") then
        if S.dug == 0 or S.lap >= MAX_SWEEP_LAPS then
          if S.area.torches then
            S.phase = "torch"
            F.save()
            F.setProgress(nil, "torch")
          else
            F.markDone()
          end
        else
          S.lap, S.column = S.lap + 1, nil
          S.corner = { x = pos.x, z = pos.z }
          S.dug = 0
          F.save()
        end
      end

    elseif S.phase == "torch" then
      F.setStatus("Placing torches")
      if F.placeTorches(c) then F.markDone() end

    else
      error("Unknown phase in saved state: " .. tostring(S.phase), 0)
    end
  end
end

------------------------------------------------------------------ screens
-- All screens work with the mouse (advanced turtle) and with the keyboard:
-- every button shows the key that presses it.
local W, H = term.getSize()

function F.cl(colourValue, grey)
  if term.isColour() then return colourValue end
  return grey or colours.white
end

function F.fit(text, width)
  text = tostring(text)
  if #text > width then return text:sub(1, width) end
  return text .. (" "):rep(width - #text)
end

function F.put(x, y, text, fg, bg)
  term.setCursorPos(x, y)
  term.setTextColour(fg or colours.white)
  term.setBackgroundColour(bg or colours.black)
  term.write(text)
end

function F.wrap(text, width)
  local lines = {}
  for para in (text .. "\n"):gmatch("([^\n]*)\n") do
    local line = ""
    for word in para:gmatch("%S+") do
      if line ~= "" and #line + #word + 1 > width then
        lines[#lines + 1] = line
        line = word
      else
        line = (line == "") and word or (line .. " " .. word)
      end
    end
    lines[#lines + 1] = line
  end
  return lines
end

function F.titleBar(title)
  term.setCursorBlink(false)
  term.setBackgroundColour(colours.black)
  term.clear()
  F.put(1, 1, F.fit(" " .. title, W), colours.white, F.cl(colours.blue, colours.grey))
end

function F.say(text, c)
  if not workScreen and term.isColour() then term.setTextColour(c or colours.white) end
  print(text)
  if not workScreen then term.setTextColour(colours.white) end
end

-- Shows a text and one button per answer. answers: { { key, label, value }, ... }
-- opt.alert: tell minerhub that someone is needed at the turtle.
-- opt.allowJoin: a [Join area] from minerhub also ends the question ("join").
function F.choose(title, text, answers, opt)
  opt = opt or {}
  asking = true
  local old, oldAlert = status.text, status.alert
  if opt.alert then F.setStatus("Needs attention at the turtle!", true) end
  F.titleBar(title)
  local lines = F.wrap(text or "", W - 2)
  local room = H - 2 - #answers
  for i = 1, math.min(#lines, room) do
    F.put(2, 1 + i, lines[i], i == 1 and colours.white or F.cl(colours.lightGrey, colours.lightGrey))
  end
  local rows = {}
  for i, a in ipairs(answers) do
    local y = H - #answers + i
    F.put(1, y, F.fit(("[%s] %s"):format(a[1]:upper(), a[2]), W), colours.white,
      (i % 2 == 1) and F.cl(colours.grey, colours.grey) or F.cl(colours.lightGrey, colours.lightGrey))
    rows[y] = a
  end
  local result
  repeat
    local event, p1, _, p3 = os.pullEvent()
    if event == "mouse_click" and rows[p3] then
      result = rows[p3][3]
    elseif event == "char" then
      for _, a in ipairs(answers) do
        if p1:lower() == a[1]:lower() then result = a[3] end
      end
    elseif event == "gpsminer_join" and opt.allowJoin then
      result = "join"
    end
  until result ~= nil
  asking = false
  if opt.alert then F.setStatus(old, oldAlert) end
  return result
end

function F.ask(question, answers, quiet)
  return F.choose("gpsminer", question, answers, { alert = not quiet })
end

function F.askYesNo(question, default, quiet)
  local answers = { { "y", "Yes", true }, { "n", "No", false } }
  if default == false then answers = { { "n", "No", false }, { "y", "Yes", true } } end
  return F.choose("gpsminer", question, answers, { alert = not quiet })
end

-- A form with up to 9 fields. fields: { { label =, value =, kind = "number"|"text"|"bool" } }
-- validate(fields) returns ok, problem. info(fields) returns a hint line.
-- Returns true for OK, false for Cancel.
function F.form(title, fields, validate, info)
  asking = true
  local message
  while true do
    F.titleBar(title)
    for i, f in ipairs(fields) do
      local y = 1 + i
      F.put(1, y, F.fit(("%d %s"):format(i, f.label), 21), colours.white)
      if f.kind == "bool" then
        F.put(22, y, f.value and " Yes " or " No  ", colours.black,
          f.value and F.cl(colours.lime, colours.white) or F.cl(colours.lightGrey, colours.lightGrey))
      else
        F.put(22, y, F.fit(" " .. tostring(f.value), W - 22), colours.black, colours.white)
      end
    end
    local hint = message or (info and info(fields)) or ""
    F.put(1, H - 1, F.fit(hint, W), message and F.cl(colours.red, colours.white) or F.cl(colours.lightBlue, colours.white))
    F.put(1, H, "[O] OK", colours.white, F.cl(colours.green, colours.grey))
    F.put(8, H, "[X] Cancel", colours.white, F.cl(colours.red, colours.grey))
    F.put(20, H, F.fit("1-9/click: change", W - 19), F.cl(colours.lightGrey, colours.lightGrey))
    message = nil

    local action
    local event, p1, p2, p3 = os.pullEvent()
    if event == "mouse_click" then
      if p3 == H and p2 <= 6 then action = "ok"
      elseif p3 == H and p2 >= 8 and p2 <= 17 then action = "cancel"
      elseif fields[p3 - 1] then action = p3 - 1 end
    elseif event == "char" then
      local ch = p1:lower()
      if ch == "o" then action = "ok"
      elseif ch == "x" then action = "cancel"
      elseif tonumber(ch) and fields[tonumber(ch)] then action = tonumber(ch) end
    end

    if action == "ok" then
      local ok, problem = validate(fields)
      if ok then
        asking = false
        return true
      end
      message = problem
    elseif action == "cancel" then
      asking = false
      return false
    elseif action then
      local f = fields[action]
      if f.kind == "bool" then
        f.value = not f.value
      else
        F.put(1, H - 1, F.fit("New " .. f.label .. " (Enter = keep):", W), F.cl(colours.yellow, colours.white))
        F.put(1, H, (" "):rep(W))
        term.setCursorPos(1, H)
        term.setTextColour(colours.white)
        local input = read()
        if input ~= "" then
          if f.kind == "number" then
            local n = tonumber(input)
            if n and n % 1 == 0 then f.value = n else message = "Please type a whole number." end
          else
            f.value = input
          end
        end
      end
    end
  end
end

------------------------------------------------------------------ GPS
function F.locate()
  if not modem then return nil end
  local x, y, z = gps.locate(3)
  if not x then return nil end
  return math.floor(x + 0.5), math.floor(y + 0.5), math.floor(z + 0.5)
end

function F.directionOf(dx, dz)
  for dir = 0, 3 do
    if DX[dir] == dx and DZ[dir] == dz then return dir end
  end
  return nil
end

-- Finds out which way the turtle is facing: moves one block (only into free
-- space) and compares the GPS positions. Returns nil if it cannot move.
function F.gpsFacing(x, z)
  local function measure()
    local x2, _, z2 = F.locate()
    turtle.back()
    if not x2 then return nil end
    return F.directionOf(x2 - x, z2 - z)
  end
  -- the same backwards: e.g. at home facing the storage chests
  local function measureBack()
    local x2, _, z2 = F.locate()
    turtle.forward()
    if not x2 then return nil end
    local moved = F.directionOf(x2 - x, z2 - z)
    return moved and (moved + 2) % 4
  end
  if turtle.forward() then return measure() end
  if turtle.back() then return measureBack() end
  if turtle.up() then
    local dir
    if turtle.forward() then dir = measure()
    elseif turtle.back() then dir = measureBack() end
    turtle.down()
    return dir
  end
  return nil
end

local FACING_ANSWERS = {
  { "n", "North", NORTH }, { "e", "East", EAST }, { "s", "South", SOUTH }, { "w", "West", WEST },
}

function F.askFacing(quiet)
  return F.ask("Which way does the turtle face?\nStand behind the turtle, look the same way and press F3. The line 'Facing:' shows the direction.",
    FACING_ANSWERS, quiet)
end

-- Burns a little fuel from any slot so the turtle can do test moves.
function F.minimalFuel()
  if F.unlimitedFuel() or turtle.getFuelLevel() >= 10 then return true end
  for slot = 1, 16 do
    turtle.select(slot)
    if turtle.refuel(0) then turtle.refuel(1) end
    if turtle.getFuelLevel() >= 10 then break end
  end
  turtle.select(1)
  return turtle.getFuelLevel() >= 10
end

------------------------------------------------------------------ network
local torchCount, carriedNames = 0, {}

function F.statusMessage()
  local msg = {
    label  = os.getComputerLabel() or ("Turtle " .. ID),
    id     = ID,
    status = status.text,
    alert  = status.alert,
    fuel   = turtle.getFuelLevel(),
    slots  = F.usedSlots(),
    reply  = lastReply,
    replyId = lastReplyId,
    phase  = "idle",
    hold   = "run",
    version = VERSION,
    proto  = PROTO,
    finishedAt = F.finishedAt,
    fuelRate = S and F.fuelRate() or nil,
    fuelItems = S and F.carriedFuel() or nil,
    fuelChests = S and S.fuelChests or nil,
    update = F.updateState and F.updateState.text or nil,
    rolledBack = F.rollbackNote(),
    junkRev = F.sharedJunk() and F.sharedJunk().rev or nil, takesJunkList = true,
  }
  if pos and S then msg.facing = S.facing end
  if S then
    local total, done = F.countChunks(S.area)
    msg.phase     = S.phase
    msg.hold      = S.hold or "run"
    msg.areaId    = S.area.id
    msg.areaName  = S.area.name
    msg.chunk     = S.chunk
    msg.chunks    = total
    msg.chunksDone = done
    msg.x, msg.y, msg.z = pos.x, pos.y, pos.z
    msg.layer     = pos.y - S.area.floor
    msg.mined     = S.mined
    msg.trips     = S.trips
    msg.tripsBy   = S.tripsBy
    msg.fuelTarget = S.fuelTarget
    msg.fuelName  = S.fuelName
    local used, size = F.storageFill()
    if size > 0 then msg.storage = { used = used, size = size, chests = S.storageLevels } end
    msg.elapsed   = os.epoch("utc") - S.startTime
    msg.torches   = torchCount
    msg.junkList  = S.junkList
    msg.items     = carriedNames
    msg.junk      = S.junk
    msg.chests    = S.storageLevels
    msg.finishing = S.finishChunk or false
    msg.home      = S.home
  end
  return msg
end

sendStatus = function()
  if not modem then return end
  if F.finishedMsg then
    -- finished, restarted after an update: the saved last status
    local msg = F.finishedMsg
    msg.version, msg.proto, msg.update, msg.rolledBack = VERSION, PROTO, F.updateState.text, F.rollbackNote()
    msg.junkRev, msg.takesJunkList = F.sharedJunk() and F.sharedJunk().rev or nil, true
    pcall(rednet.broadcast, msg, PROTOCOL)
    return
  end
  pcall(rednet.broadcast, F.statusMessage(), PROTOCOL)
end

broadcastArea = function()
  if modem and S and S.area then pcall(rednet.broadcast, { type = "area", area = S.area, proto = PROTO }, AREA_PROTOCOL) end
end

function F.reporter()
  local lastSync = 0
  while true do
    torchCount = F.countItems(TORCH_NAMES)
    carriedNames = F.carriedItems()
    F.trackFuel()
    sendStatus()
    if S and os.clock() - lastSync >= SYNC_INTERVAL then
      broadcastArea()
      lastSync = os.clock()
    end
    if next(keeper.need) and os.clock() - keeper.sent >= 30 then F.sendNeed() end
    -- in the setup menu: update when nobody used the turtle for a while
    if not S and F.updateState.want and os.clock() - (F.lastInput or -1000) > UI_HOLD_SECONDS then
      F.installUpdate()
    end
    local timer = os.startTimer(STATUS_INTERVAL)
    repeat
      local _, id = os.pullEventRaw("timer")
    until id == timer
  end
end

function F.reply(text, id)
  lastReply, lastReplyId = text, id
  if S then
    S.replyId = id
    F.save()
  end
  print("Hub: " .. text)
end

function F.handleCommand(msg)
  if msg.hold ~= nil then
    if S and S.phase ~= "done" and S.phase ~= "left" then
      local hold = msg.hold
      if hold == "run" then hold = nil end
      if (hold == nil or hold == "pause" or hold == "home") and S.hold ~= hold then
        S.hold = hold
        F.save()
      end
    end
  elseif msg.action and msg.id and msg.id ~= lastReplyId and not (S and msg.id == S.replyId) then
    if msg.action == "join" then
      if S then
        F.reply("This turtle already works on an area.", msg.id)
      elseif msg.proto ~= PROTO then
        F.reply("Different program version - update the turtle or minerhub first.", msg.id)
      elseif type(msg.area) == "table" then
        joinRequest = msg.area
        os.queueEvent("gpsminer_join")
        F.reply("Joining " .. tostring(msg.area.name) .. " ...", msg.id)
      end
    elseif not S then
      F.reply("This turtle has no job.", msg.id)
    elseif msg.action == "finish" then
      if S.chunk and MINING_PHASES[S.phase] then
        S.finishChunk = true
        F.reply("The chunk will be finished: floor, torches, then the next one.", msg.id)
      else
        F.reply("The turtle is not working on a chunk right now.", msg.id)
      end
    elseif msg.action == "leave" then
      S.leave, S.hold = true, nil
      F.reply("The turtle leaves the area and goes home.", msg.id)
    elseif msg.action == "recheck" then
      S.recheckStorage = true
      F.save()
      F.reply("Recounts the storage chests when it unloads next (now, if it waits for room).", msg.id)
    elseif msg.action == "set" and type(msg.values) == "table" then
      local v, done = msg.values, {}
      if v.junk ~= nil then
        S.junk = v.junk == true
        done[#done + 1] = "junk " .. (S.junk and "on" or "off")
      end
      if type(v.junkList) == "table" then
        local list = {}
        for _, name in ipairs(v.junkList) do
          if type(name) == "string" and name ~= "" then list[#list + 1] = name end
        end
        S.junkList = list
        F.saveJunkList()
        done[#done + 1] = ("junk list (%d items)"):format(#list)
      end
      local n = tonumber(v.chests)
      if n and n >= 1 and n <= MAX_STORAGE_CHESTS and n % 1 == 0 then
        S.storageLevels = n
        done[#done + 1] = n .. " chest(s)"
      end
      F.reply(#done > 0 and ("Changed: " .. table.concat(done, ", ")) or "Nothing changed.", msg.id)
    else
      F.reply("Unknown command.", msg.id)
    end
  end
  sendStatus()
end

local keyTime = {} -- F and L have to be pressed twice
function F.twice(ch, text)
  if keyTime[ch] and os.clock() - keyTime[ch] < 5 then
    keyTime[ch] = nil
    return true
  end
  keyTime[ch] = os.clock()
  print(text)
  return false
end

function F.handleKey(ch)
  ch = ch:lower()
  if ch == "p" then
    S.hold = (S.hold == "pause") and nil or "pause"
    print(S.hold and "Pausing ..." or "Continuing ...")
  elseif ch == "h" then
    S.hold, uiHoldUntil = "home", 0
    print("Going home ...")
  elseif ch == "c" then
    S.hold, uiHoldUntil = nil, 0
    print("Continuing ...")
  elseif ch == "f" then
    if not F.twice("f", "Press F again within 5 s: this chunk is done.") then return end
    if S.chunk and MINING_PHASES[S.phase] then
      S.finishChunk, uiHoldUntil = true, 0
      print("The chunk will be finished.")
    end
  elseif ch == "j" then
    os.queueEvent("gpsminer_junkedit")
    return
  elseif ch == "l" then
    if not F.twice("l", "Press L again within 5 s to leave the area.") then return end
    S.leave, S.hold, uiHoldUntil = true, nil, 0
    print("Leaving the area ...")
  else
    return
  end
  F.save()
  sendStatus()
end

------------------------------------------------------------------ work screen
local workButtons = {}

function F.shortNumber(n)
  if type(n) ~= "number" then return tostring(n) end
  if n >= 1e6 then return ("%.1fM"):format(n / 1e6) end
  if n >= 1e4 then return ("%.1fk"):format(n / 1e3) end
  return tostring(math.floor(n))
end

function F.drawMap(y1, rows)
  local a = S.area
  local cx1, cx2 = math.floor(a.x1 / CHUNK), math.floor(a.x2 / CHUNK)
  local cz1, cz2 = math.floor(a.z1 / CHUNK), math.floor(a.z2 / CHUNK)
  local hereX, hereZ = math.floor(pos.x / CHUNK), math.floor(pos.z / CHUNK)
  local cols = math.floor((W - 12) / 2)
  local startX, startZ = cx1, cz1
  if cx2 - cx1 + 1 > cols then startX = math.max(cx1, math.min(hereX - math.floor(cols / 2), cx2 - cols + 1)) end
  if cz2 - cz1 + 1 > rows then startZ = math.max(cz1, math.min(hereZ - math.floor(rows / 2), cz2 - rows + 1)) end
  for r = 0, rows - 1 do
    local cz = startZ + r
    if cz > cz2 then break end
    for col = 0, cols - 1 do
      local cx = startX + col
      if cx > cx2 then break end
      local rec = a.chunks[cx .. "," .. cz]
      local text, fg, bg = "..", colours.white, F.cl(colours.grey, colours.grey)
      if rec and rec.s == "done" then
        text, bg = "##", F.cl(colours.green, colours.lightGrey)
      elseif rec and rec.s == "claimed" and rec.o == ID then
        text, fg, bg = "@@", colours.black, F.cl(colours.yellow, colours.white)
      elseif rec and rec.s == "claimed" then
        text, fg, bg = "oo", colours.black, F.cl(colours.orange, colours.lightGrey)
      end
      if cx == hereX and cz == hereZ then text = "<>" end
      F.put(1 + col * 2, y1 + r, text, fg, bg)
    end
  end
  -- legend on the right
  local lx = W - 10
  F.put(lx, y1, "## done", F.cl(colours.green, colours.white))
  F.put(lx, y1 + 1, "@@ mine", F.cl(colours.yellow, colours.white))
  F.put(lx, y1 + 2, "oo others", F.cl(colours.orange, colours.white))
  F.put(lx, y1 + 3, ".. free", F.cl(colours.lightGrey, colours.lightGrey))
  F.put(lx, y1 + 4, "<> here", colours.white)
end

-- The status line (row 2). Text that does not fit scrolls: 2 s still, then
-- 4 characters per second (F.screenLoop redraws it often then).
function F.statusLine()
  local fg = F.cl(colours.lime, colours.white)
  if status.alert then fg = F.cl(colours.red, colours.white) elseif S and S.hold then fg = F.cl(colours.yellow, colours.white) end
  local s = status.text
  if #s > W then
    local loop = s .. "   "
    local phase = math.floor(os.clock() / 0.25) % (#loop + 8)
    local offset = math.max(0, phase - 8)
    s = (loop .. loop):sub(offset + 1, offset + W)
  end
  F.put(1, 2, F.fit(s, W), fg)
end

function F.drawWork()
  if not S then return end
  F.titleBar("gpsminer - " .. (os.getComputerLabel() or ("turtle " .. ID)))
  F.statusLine()
  local total, done = F.countChunks(S.area)
  F.put(1, 3, F.fit(("Area %s: %d/%d chunks done"):format(S.area.name, done, total), W))
  F.put(1, 4, F.fit(("Layer %d  Fuel %s  Torches %d"):format(pos.y - S.area.floor, F.shortNumber(turtle.getFuelLevel()), torchCount), W))
  local mins = math.floor((os.epoch("utc") - S.startTime) / 60000)
  F.put(1, 5, F.fit(("Mined %s  Inv %d/15  Trips %d  %d:%02dh"):format(F.shortNumber(S.mined), F.usedSlots(), S.trips,
    math.floor(mins / 60), mins % 60), W))
  F.drawMap(6, 5)
  for i = 1, 2 do
    local line = logLines[#logLines - 2 + i]
    if line then F.put(1, 10 + i, F.fit(line, W), F.cl(colours.lightGrey, colours.lightGrey)) end
  end
  -- buttons
  workButtons = {}
  local x = 1
  local function button(label, ch, bg)
    if keyTime[ch] and os.clock() - keyTime[ch] < 5 then label = "[" .. ch:upper() .. "] Sure?" end
    F.put(x, H, label, colours.white, bg)
    workButtons[#workButtons + 1] = { x1 = x, x2 = x + #label - 1, ch = ch }
    x = x + #label + 1
  end
  if S.phase == "done" or S.phase == "left" then return end
  if S.hold or os.clock() < uiHoldUntil then
    button("[C]Go on", "c", F.cl(colours.green, colours.grey))
  else
    button("[P]ause", "p", F.cl(colours.orange, colours.grey))
  end
  if S.hold ~= "home" then button("[H]ome", "h", F.cl(colours.purple, colours.grey)) end
  button("[F]Done", "f", F.cl(colours.cyan, colours.grey))
  button("[L]eave", "l", F.cl(colours.red, colours.grey))
  button("[J]unk", "j", F.cl(colours.brown, colours.grey))
end

-- The junk list editor. The turtle keeps working while it is open.
function F.shortName(name) return (name:gsub("^minecraft:", "")) end

function F.junkEditor()
  local page = 1
  local PER_PAGE = 4
  while true do
    local list = S.junkList
    local pages = math.max(1, math.ceil(#list / PER_PAGE))
    page = math.min(page, pages)
    local answers = {}
    for i = 1, PER_PAGE do
      local name = list[(page - 1) * PER_PAGE + i]
      if name then answers[#answers + 1] = { tostring(i), "Remove " .. F.shortName(name), { "remove", name } } end
    end
    answers[#answers + 1] = { "a", "Add an item the turtle carries", { "add" } }
    answers[#answers + 1] = { "t", "Type an item name", { "type" } }
    if pages > 1 then answers[#answers + 1] = { "n", ("Next page (%d/%d)"):format(page, pages), { "next" } } end
    answers[#answers + 1] = { "j", S.junk and "Switch junk dropping OFF" or "Switch junk dropping ON", { "toggle" } }
    answers[#answers + 1] = { "b", "Back", { "back" } }
    local shared = F.sharedJunk()
    local choice = F.choose("Junk list", ("Junk dropping is %s. These items get thrown away%s.")
      :format(S.junk and "ON" or "OFF", shared and (", and %d from junklist.txt (GitHub)"):format(#shared.list) or ""), answers)
    local what = choice[1]
    if what == "back" then return end
    if what == "next" then page = page % pages + 1 end
    if what == "toggle" then S.junk = not S.junk end
    if what == "remove" then
      for i, name in ipairs(list) do
        if name == choice[2] then table.remove(list, i) break end
      end
    end
    if what == "add" then
      local items = {}
      for _, name in ipairs(F.carriedItems()) do
        if not F.isJunk(name) and #items < 8 then items[#items + 1] = { tostring(#items + 1), F.shortName(name), name } end
      end
      items[#items + 1] = { "b", "Back", false }
      local name = F.choose("Junk list - add", "Which item should be thrown away?", items)
      if name then list[#list + 1] = name end
    end
    if what == "type" then
      asking = true
      F.titleBar("Junk list - type a name")
      F.put(2, 3, "Item name, e.g. minecraft:granite")
      F.put(2, 4, "or just granite. Empty = cancel.")
      term.setCursorPos(2, 6)
      term.setTextColour(colours.white)
      local input = read()
      asking = false
      if input ~= "" then
        if not input:find(":") then input = "minecraft:" .. input end
        if not F.isJunk(input) then list[#list + 1] = input end
      end
    end
    F.save()
    F.saveJunkList()
    sendStatus()
  end
end

function F.screenLoop()
  while true do
    if workScreen and not asking then pcall(F.drawWork) end
    local timer = os.startTimer(2)
    -- a status text that does not fit scrolls: its line is redrawn often
    local fast = #status.text > W and os.startTimer(0.25)
    local edit = false
    repeat
      local event, id = os.pullEventRaw()
      edit = event == "gpsminer_junkedit"
      if event == "timer" and id == fast then
        if workScreen and not asking and S then pcall(F.statusLine) end
        fast = #status.text > W and os.startTimer(0.25)
      end
    until (event == "timer" and id == timer) or event == "gpsminer_redraw" or edit
    if edit and S and workScreen and not asking then
      uiEditing = true -- the turtle stays in place while the editor is open
      local ok, err = pcall(F.junkEditor)
      uiEditing = false
      uiHoldUntil = os.clock() + UI_HOLD_SECONDS
      asking = false
      if not ok then print("Junk list error: " .. tostring(err)) end
    end
  end
end

function F.listener()
  while true do
    local event, p1, p2, p3 = os.pullEventRaw()
    if event == "rednet_message" and p3 == CMD_PROTOCOL and type(p2) == "table" then
      F.handleCommand(p2)
    elseif event == "rednet_message" and p3 == LOAD_PROTOCOL and type(p2) == "table" then
      if p2.type == "loaded" or p2.type == "keeper" then
        keeper.id, keeper.seen = p1, os.clock()
        if S then S.keeperId = p1 end -- remembered across restarts
        if p2.type == "loaded" and type(p2.seq) == "number" and p2.seq > keeper.ack then keeper.ack = p2.seq end
      end
    elseif event == "rednet_message" and p3 == UPDATE_PROTOCOL and type(p2) == "table" and p2.type == "update" then
      F.onUpdateRequest(p1, p2.version)
    elseif event == "rednet_message" and p3 == UPDATE_PROTOCOL and type(p2) == "table" and p2.type == "rollback" then
      F.onRollback(p1, p2)
    elseif event == "rednet_message" and p3 == UPDATE_PROTOCOL and type(p2) == "table" and p2.type == "junklist" then
      F.onJunkList(p2)
    elseif event == "rednet_message" and p3 == UPDATE_PROTOCOL and type(p2) == "table" and p2.type == "finishedSeen" then
      if F.finishedAt and p2.at == F.finishedAt then F.finishSeen = true end -- minerhub has the card
    elseif event == "rednet_message" and p3 == AREA_PROTOCOL and type(p2) == "table" then
      if p2.type == "areaRequest" and S then
        rednet.send(p1, { type = "area", area = S.area, proto = PROTO }, AREA_PROTOCOL)
      elseif p2.type == "area" and p2.proto == PROTO and S and type(p2.area) == "table" and p2.area.id == S.area.id then
        if F.mergeArea(S.area, p2.area) then
          F.save()
          F.checkClaim()
        end
      end
    end
    local input = event == "char" or event == "key" or event == "mouse_click" or event == "mouse_drag"
      or event == "mouse_scroll" or event == "paste"
    if input then F.lastInput = os.clock() end
    if S and S.phase ~= "done" and S.phase ~= "left" and input then
      -- someone is at the turtle: stay in place for a while
      if os.clock() >= uiHoldUntil then os.queueEvent("gpsminer_redraw") end
      uiHoldUntil = os.clock() + UI_HOLD_SECONDS
    end
    if event == "char" and S and not asking and S.phase ~= "done" and S.phase ~= "left" then
      F.handleKey(p1)
      os.queueEvent("gpsminer_redraw")
    elseif event == "mouse_click" and workScreen and S and not asking and p3 == H then
      for _, b in ipairs(workButtons) do
        if p2 >= b.x1 and p2 <= b.x2 then F.handleKey(b.ch) end
      end
      os.queueEvent("gpsminer_redraw")
    end
  end
end

-- Asks all turtles and minerhub for their areas. Returns a list.
-- Unfinished areas only, and none that was forgotten on minerhub ([Forget
-- area]; other turtles may still know such an area).
function F.discoverAreas(seconds, all)
  local found, list, forgotten = {}, {}, {}
  if not modem then return list end
  rednet.broadcast({ type = "areaRequest" }, AREA_PROTOCOL)
  local timer = os.startTimer(seconds)
  while true do
    local event, p1, p2, p3 = os.pullEvent()
    if event == "timer" and p1 == timer then break end
    if event == "rednet_message" and p3 == AREA_PROTOCOL and type(p2) == "table"
        and p2.type == "area" and p2.proto == PROTO and type(p2.area) == "table" and p2.area.id then
      local a = p2.area
      if found[a.id] then
        F.mergeArea(found[a.id], a)
      else
        found[a.id] = a
        list[#list + 1] = a
      end
    elseif event == "rednet_message" and p3 == AREA_PROTOCOL and type(p2) == "table"
        and p2.type == "forgotten" and type(p2.ids) == "table" then
      for aid in pairs(p2.ids) do forgotten[aid] = true end
    end
  end
  if all then return list end -- a restarted turtle catching up on its own area
  local open = {}
  for _, a in ipairs(list) do
    local total, done = F.countChunks(a)
    if not forgotten[a.id] and done < total then open[#open + 1] = a end
  end
  return open
end

------------------------------------------------------------------ setup
-- Checks that the turtle stands just outside the area, facing into it.
function F.checkHome(a, home)
  local ex, ez = home.x + DX[home.facing], home.z + DZ[home.facing]
  if F.inFootprint(a, home.x, home.z) then
    return false, "The turtle stands INSIDE the area. Put it just outside, facing into the area."
  end
  if not F.inFootprint(a, ex, ez) then
    return false, ("The turtle does not face the area (it faces %s). Turn it so the block in front of it is part of the area.")
      :format(DIR_NAMES[home.facing])
  end
  if home.y < a.floor then
    return false, "The turtle stands lower than the lowest layer of the area."
  end
  return true
end

function F.describeArea(a)
  local total, done = F.countChunks(a)
  return ("%s: x %d..%d, z %d..%d, from y %d (%d x %d blocks, %d chunks, %d done)")
    :format(a.name, a.x1, a.x2, a.z1, a.z2, a.floor, a.x2 - a.x1 + 1, a.z2 - a.z1 + 1, total, done)
end

function F.showMessage(title, text)
  F.choose(title, text, { { "o", "OK", true } })
end

-- Finds the turtle's position and facing with GPS (asks if that fails).
function F.calibrate()
  F.titleBar("gpsminer - setup")
  term.setCursorPos(1, 3)
  F.say("Finding the turtle's position with GPS ...")
  local x, y, z = F.locate()
  if not x then
    if not F.askYesNo("GPS did not answer.\nCheck that the GPS computers are running and in range, and that the turtle has a wireless or ender modem.\nType the turtle's position by hand?", false, true) then
      error("No GPS.", 0)
    end
    local fields = {
      { label = "X of the turtle", value = 0, kind = "number" },
      { label = "Y of the turtle", value = 64, kind = "number" },
      { label = "Z of the turtle", value = 0, kind = "number" },
    }
    if not F.form("Turtle position (F3)", fields, function() return true end,
        function() return "Look at the turtle, press F3: 'Targeted Block'" end) then
      error("Setup cancelled.", 0)
    end
    x, y, z = fields[1].value, fields[2].value, fields[3].value
  end
  local facing
  if F.minimalFuel() then
    F.say("Finding the direction (the turtle moves one block) ...")
    facing = F.gpsFacing(x, z)
  else
    F.say("The turtle has no fuel, so it cannot test which way it faces.", colours.orange)
  end
  if not facing then facing = F.askFacing(true) end
  local x2, y2, z2 = F.locate() -- in case the test move could not be undone
  if x2 then x, y, z = x2, y2, z2 end
  return { x = x, y = y, z = z, facing = facing }
end

function F.chestBehind()
  turtle.turnRight()
  turtle.turnRight()
  local ok = F.inventoryInFront()
  turtle.turnRight()
  turtle.turnRight()
  return ok
end

-- The form for an area of a number of chunks, starting at the block in front
-- of the turtle. Returns area, junk or nil when cancelled.
function F.createAreaByChunks(home)
  local f = home.facing
  local fx, fz = home.x + DX[f], home.z + DZ[f]
  local fields = {
    { label = "Chunks forward", value = 3, kind = "number" },
    { label = "Chunks to the side", value = 3, kind = "number" },
    { label = "Right? (No = left)", value = true, kind = "bool" },
    { label = "Blocks per chunk", value = 16, kind = "number" },
    { label = "Lowest layer (Y)", value = home.y, kind = "number" },
    { label = "Name", value = "Area " .. (ID % 100), kind = "text" },
    { label = "3 layers per pass", value = true, kind = "bool" },
    { label = "Place torches", value = true, kind = "bool" },
    { label = "Throw away junk", value = false, kind = "bool" },
  }
  local function build()
    local v = {}
    for i, field in ipairs(fields) do v[i] = field.value end
    local side = v[3] and (f + 1) % 4 or (f + 3) % 4
    local long, wide = v[1] * v[4] - 1, v[2] * v[4] - 1
    local x2 = fx + DX[f] * long + DX[side] * wide
    local z2 = fz + DZ[f] * long + DZ[side] * wide
    return F.newArea(v[6], fx, fz, x2, z2, v[5], not v[7], v[8])
  end
  local function valid()
    for i = 1, 4 do
      if fields[i].kind == "number" and fields[i].value < 1 then return false, fields[i].label .. " must be at least 1." end
    end
    return F.checkHome(build(), home)
  end
  local ok = F.form("New area - number of chunks", fields, valid,
    function()
      if not valid() then return "" end
      local a = build()
      return ("%d x %d blocks, %d pieces (MC chunks)"):format(a.x2 - a.x1 + 1, a.z2 - a.z1 + 1, F.countChunks(a))
    end)
  if not ok then return nil end
  return build(), fields[9].value
end

-- The form for a new area. Returns area, junk or nil when cancelled.
function F.createArea(home)
  local how = F.choose("gpsminer - new area", "How do you want to set the size of the area?", {
    { "c", "Number of chunks from the turtle", "chunks" },
    { "k", "Coordinates of two opposite corners", "corners" },
    { "b", "Back", "back" },
  }, { allowJoin = true })
  if how == "back" or how == "join" then return nil end
  if how == "chunks" then return F.createAreaByChunks(home) end
  local fx, fz = home.x + DX[home.facing], home.z + DZ[home.facing]
  local right = (home.facing + 1) % 4
  local fields = {
    { label = "Corner 1 X", value = fx, kind = "number" },
    { label = "Corner 1 Z", value = fz, kind = "number" },
    { label = "Corner 2 X", value = fx + DX[home.facing] * 47 + DX[right] * 47, kind = "number" },
    { label = "Corner 2 Z", value = fz + DZ[home.facing] * 47 + DZ[right] * 47, kind = "number" },
    { label = "Lowest layer (Y)", value = home.y, kind = "number" },
    { label = "Name", value = "Area " .. (ID % 100), kind = "text" },
    { label = "3 layers per pass", value = true, kind = "bool" },
    { label = "Place torches", value = true, kind = "bool" },
    { label = "Throw away junk", value = false, kind = "bool" },
  }
  local function build()
    local v = {}
    for i, f in ipairs(fields) do v[i] = f.value end
    return F.newArea(v[6], v[1], v[2], v[3], v[4], v[5], not v[7], v[8])
  end
  local ok = F.form("New area - two opposite corners", fields,
    function() return F.checkHome(build(), home) end,
    function()
      local a = build()
      local total = F.countChunks(a)
      return ("%d x %d blocks, %d pieces (MC chunks)"):format(a.x2 - a.x1 + 1, a.z2 - a.z1 + 1, total)
    end)
  if not ok then return nil end
  return build(), fields[9].value
end

-- Creates the job state for an area and gets ready at the home.
function F.startJob(area, home, junk)
  S = {
    area = area, home = home,
    pos = { x = home.x, y = home.y, z = home.z }, facing = home.facing,
    phase = "pick", layer = 0, corner = { x = 0, z = 0 },
    emptyPasses = 0, lap = 0, dug = 0, liquidAbove = false,
    mined = 0, trips = 0, storageLevels = 1, junk = junk,
    startTime = os.epoch("utc"),
  }
  S.junkList = F.loadJunkList()
  pos = S.pos
  area.homes = area.homes or {}
  area.homes[ID] = { x = home.x, y = home.y, z = home.z, facing = home.facing, label = os.getComputerLabel() }
  F.setupArea()
  F.save()
  F.installStartup()
  broadcastArea()
  F.say("Getting ready ...")
  F.rememberFuel()
  F.ensureFuel(MIN_WORK_FUEL)
  local blocker
  S.storageLevels, blocker = F.countStorageChests(false)
  if blocker then
    local dig = F.choose("gpsminer - storage chests",
      ("Found %d storage chest(s). The turtle could not go higher to look for more: there is %s above it (%d blocks above the home).\nThe space directly above the turtle must be free.")
        :format(S.storageLevels, blocker:gsub("^minecraft:", ""), S.storageLevels),
      { { "d", "Dig the blocks above the turtle (only that column)", true },
        { "k", ("Keep %d chest(s)"):format(S.storageLevels), false } })
    if dig then S.storageLevels = F.countStorageChests(true) end
  end
  F.say(("Found %d storage chest(s)."):format(S.storageLevels))
  F.requestChunks()
  F.service(home)
end

-- The setup screens. Returns when a job has been started.
function F.setup()
  F.titleBar("gpsminer - setup")
  if not modem then
    F.showMessage("gpsminer - problem", "This turtle has no wireless modem.\nCraft the turtle together with a wireless or ender modem, then run gpsminer again.")
    error("No modem.", 0)
  end
  if not F.chestBehind() then
    F.showMessage("gpsminer - problem", "There is no chest behind the turtle.\nPut the turtle just outside the area, facing into it, with a chest directly behind it. Then run gpsminer again.")
    error("No chest.", 0)
  end
  local home = F.calibrate()
  F.setStatus("Waiting for setup")

  while true do
    F.titleBar("gpsminer - setup")
    term.setCursorPos(1, 3)
    F.say("Looking for areas of other turtles ...")
    local areas = F.discoverAreas(2)
    local answers = { { "n", "Create a new area", "new" } }
    for i, a in ipairs(areas) do
      if i <= 5 then
        local total, done = F.countChunks(a)
        answers[#answers + 1] = { tostring(i), ("Join %s (%d/%d done)"):format(a.name, done, total), a }
      end
    end
    answers[#answers + 1] = { "r", "Search again", "again" }
    answers[#answers + 1] = { "q", "Quit", "quit" }
    local text = ("Turtle at %d %d %d, facing %s.\nWhat do you want to do?"):format(home.x, home.y, home.z, DIR_NAMES[home.facing])
    if #areas == 0 then text = text .. "\n(No areas found nearby.)" end

    local choice = joinRequest and "join" or F.choose("gpsminer - setup", text, answers, { allowJoin = true })
    local fromHub = false
    if choice == "join" then
      choice, joinRequest, fromHub = joinRequest, nil, true
    end

    if choice == "quit" then error("Setup cancelled.", 0) end
    if choice == "new" then
      local area, junk = F.createArea(home)
      if area then
        F.startJob(area, home, junk)
        return
      end
    elseif type(choice) == "table" then
      local ok, problem = F.checkHome(choice, home)
      if not ok then
        if not fromHub then F.showMessage("gpsminer - problem", problem) end
        F.say(problem)
      else
        local junk = false
        if not fromHub then junk = F.askYesNo("Throw away junk blocks (cobblestone, dirt, ...)?", false, true) end
        F.startJob(choice, home, junk)
        return
      end
    end
  end
end

------------------------------------------------------------------ resume
-- Finds out whether the last move/turn before the stop happened, using GPS
-- if possible.
function F.resolvePending()
  local p = S.pending
  local gx, gy, gz = F.locate()
  if p and p.kind == "move" then
    if gx then
      pos.x, pos.y, pos.z = gx, gy, gz
    else
      local fuel = turtle.getFuelLevel()
      if fuel == "unlimited" or p.fuel == "unlimited" then
        if F.ask("The turtle stopped while moving " .. p.dir .. ". Did it move?",
            { { "y", "yes", true }, { "n", "no", false } }) then
          F.updatePos(p.dir, S.facing)
        end
      elseif fuel == p.fuel - 1 then
        F.updatePos(p.dir, S.facing)
      end
    end
  elseif gx then
    if gx ~= pos.x or gy ~= pos.y or gz ~= pos.z then
      print(("GPS position differs from the saved one, using GPS (%d,%d,%d)."):format(gx, gy, gz))
      pos.x, pos.y, pos.z = gx, gy, gz
    end
  end
  if p and p.kind == "turn" then
    -- try to measure the facing; dig only if both possible blocks are in the area
    local facing
    if gx then
      facing = F.gpsFacing(gx, gz)
      if not facing then
        local a1 = F.inArea(pos.x + DX[p.from], pos.y, pos.z + DZ[p.from])
        local a2 = F.inArea(pos.x + DX[p.to], pos.y, pos.z + DZ[p.to])
        if a1 and a2 and turtle.dig() and turtle.forward() then
          local x2, _, z2 = F.locate()
          turtle.back()
          if x2 then facing = F.directionOf(x2 - gx, z2 - gz) end
        end
      end
    end
    S.facing = facing or F.askFacing()
    local x2, y2, z2 = F.locate()
    if x2 then pos.x, pos.y, pos.z = x2, y2, z2 end
  end
  S.pending = nil
  F.save()
end

function F.resumeJob()
  F.say("Continuing the saved job in " .. S.area.name .. " ...", colours.lime)
  F.setStatus("Resuming")
  -- if the turtle stopped while moving or turning, its position may be off by
  -- one block, and it may move a block to test its facing: then also load
  -- the chunks around it
  -- a keeper this job used before is waited for, even if it is down right now
  if S.keeperId then keeper.id, keeper.seen = S.keeperId, os.clock() end
  F.requestChunks(S.pending and F.neighbourChunks(pos.x, pos.z) or nil)
  F.resolvePending()
  print(("Position: %d %d %d, facing %s"):format(pos.x, pos.y, pos.z, DIR_NAMES[S.facing]))
  F.requestChunks()
  -- catch up with the other turtles
  broadcastArea()
  for _, a in ipairs(F.discoverAreas(2, true)) do
    if a.id == S.area.id then F.mergeArea(S.area, a) end
  end
  F.checkClaim()
  if S.hold then
    F.goHome()
    F.unload()
    F.setStatus("Waiting at home")
    while S.hold do
      if F.updateState.want then F.installUpdate() F.setStatus("Waiting at home") end
      sleep(1)
    end
  end
  if S.lostClaim or S.leave or S.finishChunk then return end
  local target
  if S.phase == "band" or S.phase == "cleanup" or S.phase == "sweep" then
    target = { x = S.corner.x, y = S.layer, z = S.corner.z }
    local c = S.chunk and rects[S.chunk]
    if c and S.column and S.column > 1 then
      -- continue with the column where the turtle stopped
      target.x, target.z = F.columnStart(c, S.column)
    end
  elseif S.phase == "torch" and S.chunk and rects[S.chunk] then
    local cx, cz = F.center(rects[S.chunk])
    target = { x = cx, y = S.area.floor + 1, z = cz }
  end
  if target then
    F.setStatus("Going back to work")
    if not F.inFootprint(S.area, pos.x, pos.z) and not F.atHomeColumn() then
      error("The turtle is outside the area. Put it back at its home and run gpsminer resume.", 0)
    end
    F.prepareTrip(target)
    F.travelTo(target.x, target.y, target.z, false)
  end
end

------------------------------------------------------------------ main
-- Shortly after an update a crash restarts the turtle once (it continues
-- its job); a second crash brings back the version before (minerupdate).
-- Returns false if nothing was done.
function F.crashAfterUpdate(err)
  if not fs.exists(UPDATER) then return false end
  local ok, U = pcall(function() return loadfile(UPDATER)("lib") end)
  if not ok or type(U) ~= "table" or not U.afterCrash then return false end
  local action, back = U.afterCrash("gpsminer", err)
  if not action then return false end
  F.say("Error: " .. err, colours.red)
  if action == "retry" then
    F.setStatus("Crashed after an update - restarting", true)
    print("Crashed soon after an update - restarting once ...")
  else
    F.setStatus(("Crashed again - back to version %d"):format(back or 0), true)
    print(("Crashed again - going back to version %d ..."):format(back or 0))
  end
  sendStatus()
  sleep(2)
  sendStatus()
  os.reboot()
  return true
end

function F.finish(ok, err)
  if not S then
    workScreen = false
    term.setBackgroundColour(colours.black)
    term.clear()
    term.setCursorPos(1, 1)
    if not ok then F.say(tostring(err), colours.red) end
    return
  end
  if ok then
    F.setStatus(S.phase == "left" and "Left the area" or "Finished")
  else
    err = tostring(err)
    if err ~= "Terminated" and F.crashAfterUpdate(err) then return end
    F.say("Error: " .. err, colours.red)
    F.setStatus(err == "Terminated" and "Stopped by user" or ("Error: " .. err), true)
    F.removeStartup() -- no automatic restart; "gpsminer resume" continues
    print("Trying to go home ...")
  end
  sendStatus()
  local homeOk, homeErr = pcall(F.goHome)
  if homeOk then
    pcall(F.unload, ok)
    pcall(F.face, S.home.facing)
    if ok then
      local total, done = F.countChunks(S.area)
      F.clearState()
      if S.phase == "left" then
        F.say("The turtle left the area.", colours.lime)
      elseif done == total then
        F.say("The area is finished!", colours.lime)
      else
        F.say("No free chunk left - the other turtles finish the rest.", colours.lime)
      end
    else
      print("Stopped at home. Run 'gpsminer resume' to continue.")
    end
  else
    F.say("Could not go home: " .. tostring(homeErr), colours.red)
    print(("Position: %d %d %d"):format(pos.x, pos.y, pos.z))
    F.setStatus("Stuck: " .. tostring(homeErr), true)
  end
  F.finishedAt = os.epoch("utc")
  -- the last message: minerhub keeps it on the card (with the position).
  -- The chunk stays loaded until a hub has confirmed it; then the chunk
  -- keeper may unload everything (the turtle sleeps until a player comes).
  local until_ = os.clock() + DONE_LOADED_SECONDS
  F.finishSeen = nil
  repeat
    sendStatus()
    for _ = 1, 5 do
      if F.finishSeen then break end
      sleep(1)
    end
  until F.finishSeen or os.clock() > until_
  if homeOk then F.releaseChunks() end
  -- back to the normal terminal, with the last messages
  workScreen = false
  term.setBackgroundColour(colours.black)
  term.setTextColour(colours.white)
  term.clear()
  term.setCursorPos(1, 1)
  for i = math.max(1, #logLines - H + 4), #logLines do realPrint(logLines[i]) end
  if ANNOUNCE_WHEN_DONE and modem then
    -- the status messages go on (F.reporter), so a hub that was off or out of
    -- range (a pocket computer) still learns where this turtle is. An update
    -- offered by minerhub is installed; afterwards "gpsminer finished" goes on
    -- announcing the saved last status.
    local f = fs.open(FINISHED_FILE, "w")
    if f then f.write(textutils.serialize(F.statusMessage())) f.close() end
    if term.isColour() then term.setTextColour(colours.yellow) end
    realPrint("Minerhub still sees this turtle.")
    realPrint("Press any key to end the program.")
    term.setTextColour(colours.white)
    F.waitFinished()
  end
end

-- Waits for a key; installs an update minerhub offers meanwhile.
function F.waitFinished()
  local timer = os.startTimer(1)
  while true do
    local event, p1 = os.pullEvent()
    if event == "key" then
      if fs.exists(FINISHED_FILE) then fs.delete(FINISHED_FILE) end
      return
    elseif event == "timer" and p1 == timer then
      if F.updateState.want then F.installUpdate("finished") end
      timer = os.startTimer(1)
    end
  end
end

-- "gpsminer finished": after an update of a finished turtle. Announces the
-- saved last status until a key is pressed.
function F.finishedMode()
  local f = fs.exists(FINISHED_FILE) and fs.open(FINISHED_FILE, "r")
  local msg = f and textutils.unserialize(f.readAll())
  if f then f.close() end
  if type(msg) ~= "table" or not msg.label then return false end
  F.finishedMsg = msg
  workScreen = false
  term.clear()
  term.setCursorPos(1, 1)
  realPrint(("Finished: %s (version %d)."):format(tostring(msg.status), VERSION))
  realPrint("Minerhub still sees this turtle.")
  realPrint("Press any key to end the program.")
  local function announce()
    while true do
      sendStatus()
      sleep(STATUS_INTERVAL)
    end
  end
  local function updates()
    while true do
      local _, sender, m, protocol = os.pullEvent("rednet_message")
      if protocol == UPDATE_PROTOCOL and type(m) == "table" and m.type == "update" then F.onUpdateRequest(sender, m.version) end
      if protocol == UPDATE_PROTOCOL and type(m) == "table" and m.type == "rollback" then F.onRollback(sender, m) end
      if protocol == UPDATE_PROTOCOL and type(m) == "table" and m.type == "junklist" then F.onJunkList(m) end
    end
  end
  parallel.waitForAny(announce, updates, F.waitFinished)
  return true
end

function F.job()
  if command == "reset" then
    F.clearState()
    print("Saved job removed.")
    return
  end
  local saved = F.loadState()
  local resuming = false
  if command == "resume" then
    if not saved then error("There is no saved job to continue.", 0) end
    resuming = true
  elseif saved then
    resuming = F.ask(("There is a saved job in %s."):format(saved.area.name),
      { { "c", "continue it", true }, { "f", "forget it and set up a new job", false } })
    if not resuming then F.clearState() end
  end

  local ok, err = pcall(function()
    if resuming then
      S = saved
      pos = S.pos
      F.setupArea()
      S.junkList = S.junkList or F.loadJunkList()
      F.installStartup()
      F.resumeJob()
    else
      F.setup()
    end
    workScreen = true
    os.queueEvent("gpsminer_redraw")
    F.runPhases()
  end)
  F.finish(ok, err)
end

modem = peripheral.find("modem", function(_, m) return m.isWireless() end)
if modem then rednet.open(peripheral.getName(modem)) end
math.randomseed(os.epoch("utc") + ID)

if command == "finished" then
  if F.finishedMode() then return end
  command = "start"
elseif fs.exists(FINISHED_FILE) then
  fs.delete(FINISHED_FILE) -- a new start: no longer the finished turtle
end
if command == "reset" then
  F.job()
else
  parallel.waitForAny(F.job, F.reporter, F.listener, F.screenLoop)
end
