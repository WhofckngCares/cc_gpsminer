--[[
  minerupdate.lua  -  installs and updates gpsminer, minerhub and
                      chunkkeeper from a GitHub repository

  The repository holds the programs and a file "manifest.lua" like this:
      return {
        version = 2,
        files = { "gpsminer.lua", "minerhub.lua", "chunkkeeper.lua", "fuelcourier.lua", "minerupdate.lua" },
      }
  Every version is a release (git tag) named "v" .. version, e.g. "v2".
  The files are downloaded from that tag, so all files of one version always
  belong together.

  SETUP (once on every computer and turtle)
    wget https://raw.githubusercontent.com/WhofckngCares/cc_gpsminer/main/minerupdate.lua
    minerupdate setup                        (WhofckngCares/cc_gpsminer, branch "main";
                                              or: minerupdate setup USER/REPO BRANCH)
    minerupdate install gpsminer             on the mining turtles
    minerupdate install minerhub             on the hub computer
    minerupdate install chunkkeeper          on the command computer
    minerupdate install fuelcourier          on the fuel courier turtle

  COMMANDS
    minerupdate              show the installed and the newest version
    minerupdate update       update all programs on this computer now
    minerupdate install X    install program X (gpsminer, minerhub, chunkkeeper)
    minerupdate rollback     go back to the version before the last update
    minerupdate blocked      list the blocked versions
    minerupdate unblock N    allow version N again

  ROLLING BACK (a new version has a bug)
    On minerhub: [vN] -> [Roll back all to vM] (press twice). The hub goes
    back to the version before, blocks the bad one and brings every hub,
    turtle, the keeper and the courier back to that version. A blocked
    version is never installed again; the next higher version is. Fix the
    bug and release it with a higher number.
    After an update, a program that crashes twice within CRASH_WINDOW goes
    back to its previous version by itself and blocks the new one (the hub
    shows it).

  AUTOMATIC UPDATES
    minerhub looks for a new version every hour. When it finds one, it
    downloads all files once and shows [Update vN] in its header. After you
    press it (twice), the hub updates itself, restarts, and then hands the
    new files to the turtles and the chunkkeeper over the modem. Every turtle
    first drives home, then updates and continues its job. So only the hub
    talks to GitHub: a few requests per hour, far below GitHub's limit.

  Other programs use this file as a library:  loadfile(path)("lib")
]]

local args = { ... }
local M = {}

local DIR             = "/.minerupdate"
local VERSION_FILE    = DIR .. "/version"
local CONFIG_FILE     = "/minerupdate.cfg"
local UPDATE_PROTOCOL = "gpsminer_update"
local SELF            = "minerupdate.lua"
local HUB_TIMEOUT     = 5   -- seconds to wait for an answer of minerhub
local DEFAULT_REPO    = "WhofckngCares/cc_gpsminer" -- used by "minerupdate setup" without a repository
local PROGRAMS        = { gpsminer = true, minerhub = true, chunkkeeper = true, fuelcourier = true }
local BLOCK_FILE      = DIR .. "/blocked"
local CRASH_FILE      = DIR .. "/crashes"
local NOTE_FILE       = DIR .. "/rolledback"
local CRASH_WINDOW    = 2 * 3600 -- seconds after an update in which crashes count
local CRASHES_TO_ROLL = 2        -- this many crashes in that time: roll back

------------------------------------------------------------------ files
function M.read(path)
  if not fs.exists(path) or fs.isDir(path) then return nil end
  local f = fs.open(path, "r")
  if not f then return nil end
  local s = f.readAll()
  f.close()
  return s
end

-- Writes a file. A full disk ("Out of space") is not an error that stops
-- the program: returns false and why, and removes the half-written file.
function M.write(path, s)
  local dir = path:match("^(.*)/[^/]*$")
  if dir and dir ~= "" and not fs.isDir(dir) then fs.makeDir(dir) end
  local f = fs.open(path, "w")
  if not f then return false, "cannot open " .. path end
  local ok, err = pcall(function()
    f.write(s)
    f.close()
  end)
  if not ok then
    pcall(f.close)
    pcall(fs.delete, path)
    return false, tostring(err):find("space") and "the disk is full" or tostring(err)
  end
  return true
end

-- Frees disk space: the copy of an older version kept by earlier versions
-- of this program, and files left over from an update that did not finish.
function M.cleanup()
  if fs.exists(DIR .. "/cache_prev") then fs.delete(DIR .. "/cache_prev") end
  for _, name in ipairs(fs.list("/")) do
    if name:match("%.lua%.new$") then fs.delete("/" .. name) end
  end
end

-- "512 KB free" style text, and whether `bytes` more fit (with room to spare).
local function kb(n) return math.floor(n / 1024 + 0.5) .. " KB" end
function M.fits(bytes)
  local free = fs.getFreeSpace("/")
  if free == "unlimited" or type(free) ~= "number" then return true end
  return free >= bytes + 16 * 1024, free
end

function M.installedVersion()
  return tonumber(M.read(VERSION_FILE) or "") or 0
end

function M.config()
  local s = M.read(CONFIG_FILE)
  local cfg = s and textutils.unserialize(s)
  if type(cfg) == "table" and type(cfg.repo) == "string" then return cfg end
  return nil
end

------------------------------------------------------------------ blocked versions
function M.blocked()
  local t = textutils.unserialize(M.read(BLOCK_FILE) or "") or {}
  local set = {}
  for _, v in ipairs(type(t) == "table" and t or {}) do
    if type(v) == "number" then set[v] = true end
  end
  return set
end

function M.blockedList()
  local list = {}
  for v in pairs(M.blocked()) do list[#list + 1] = v end
  table.sort(list)
  return list
end

function M.isBlocked(v) return v ~= nil and M.blocked()[v] == true end

-- Adds versions (a number or a list) to the blocked ones. Returns true if
-- anything was new.
function M.block(versions)
  if type(versions) == "number" then versions = { versions } end
  local set, changed = M.blocked(), false
  for _, v in ipairs(type(versions) == "table" and versions or {}) do
    if type(v) == "number" and v % 1 == 0 and not set[v] then set[v], changed = true, true end
  end
  if changed then
    local list = {}
    for v in pairs(set) do list[#list + 1] = v end
    table.sort(list)
    M.write(BLOCK_FILE, textutils.serialize(list))
  end
  return changed
end

function M.unblock(v)
  local list = {}
  for _, b in ipairs(M.blockedList()) do if b ~= v then list[#list + 1] = b end end
  M.write(BLOCK_FILE, textutils.serialize(list))
end

------------------------------------------------------------------ checks
-- The manifest is a plain table, read without running any code in it.
function M.parseManifest(s)
  if type(s) ~= "string" then return nil, "empty manifest" end
  s = s:gsub("^%s*return%s+", "")
  local fn = load("return " .. s, "=manifest", "t", {})
  if not fn then return nil, "manifest.lua is not a valid table" end
  local ok, m = pcall(fn)
  if not ok or type(m) ~= "table" then return nil, "manifest.lua is not a valid table" end
  if type(m.version) ~= "number" or m.version < 1 or m.version % 1 ~= 0 then
    return nil, "manifest.lua needs version = <whole number>"
  end
  if type(m.files) ~= "table" or #m.files == 0 then return nil, "manifest.lua needs a files list" end
  for _, name in ipairs(m.files) do
    if type(name) ~= "string" or not name:match("^[%w_%-]+%.lua$") then
      return nil, "bad file name in manifest.lua: " .. tostring(name)
    end
  end
  -- notes = { "what is new", ... } (shown on minerhub; optional)
  local notes = {}
  if type(m.notes) == "table" then
    for _, line in ipairs(m.notes) do
      if type(line) == "string" and #notes < 30 then notes[#notes + 1] = line:sub(1, 200) end
    end
  end
  m.notes = #notes > 0 and notes or nil
  return m
end

-- A downloaded program must at least compile (it is not run here).
function M.checkProgram(name, content)
  if type(content) ~= "string" or #content < 20 then return false, name .. " is empty" end
  if content:sub(1, 15):lower():find("<!doctype") or content:sub(1, 6):lower() == "<html>" then
    return false, name .. " is a web page, not a program"
  end
  local fn, err = load(content, "=" .. name, "t", {})
  if not fn then return false, name .. " has an error: " .. tostring(err) end
  return true
end

------------------------------------------------------------------ download
function M.httpGet(url)
  if not http then return nil, "the HTTP API is switched off on this server" end
  local h, err, failed = http.get(url)
  if not h then
    local code = failed and failed.getResponseCode and failed.getResponseCode()
    if failed then failed.close() end
    if code == 404 then return nil, "not found (404): " .. url end
    if code == 429 then return nil, "GitHub says: too many requests (429), try again later" end
    return nil, tostring(err or "download failed") .. (code and (" (" .. code .. ")") or "")
  end
  local code = h.getResponseCode and h.getResponseCode() or 200
  local s = h.readAll()
  h.close()
  if code ~= 200 then return nil, ("HTTP %d: %s"):format(code, url) end
  return s
end

function M.url(cfg, ref, file)
  local folder = cfg.folder or ""
  if folder ~= "" and not folder:match("/$") then folder = folder .. "/" end
  return ("https://raw.githubusercontent.com/%s/%s/%s%s"):format(cfg.repo, ref, folder, file)
end

------------------------------------------------------------------ shared junk list
-- junklist.txt in the repository (on the branch, not a release: changes
-- count right away, no new version needed). One item per line, "# ..." is
-- a comment, "granite" means "minecraft:granite".
local JUNK_FILE = DIR .. "/junklist"

function M.parseJunkList(text)
  if type(text) ~= "string" then return nil, "empty" end
  if text:sub(1, 15):lower():find("<!doctype") or text:sub(1, 6):lower() == "<html>" then return nil, "a web page, not a list" end
  local list, seen = {}, {}
  for line in (text .. "\n"):gmatch("([^\r\n]*)\r?\n") do
    line = line:gsub("#.*$", ""):gsub("^%s+", ""):gsub("%s+$", ""):lower()
    if line ~= "" then
      if not line:find(":") then line = "minecraft:" .. line end
      if not line:match("^[%w_%-%.]+:[%w_%-%./]+$") then return nil, "bad item name in junklist.txt: " .. line end
      if not seen[line] then seen[line] = true list[#list + 1] = line end
    end
  end
  if #list > 500 then return nil, "junklist.txt has more than 500 items" end
  return list
end

-- A short fingerprint of a list (to see whether a turtle has the newest).
function M.listRev(list)
  local h = 5381
  for _, name in ipairs(list) do
    for i = 1, #name do h = (h * 33 + name:byte(i)) % 4294967296 end
    h = (h * 33 + 10) % 4294967296
  end
  return ("%d:%x"):format(#list, h)
end

-- Downloads junklist.txt. Returns the list, or nil and why ("none" if the
-- repository has no such file).
function M.fetchJunkList()
  local cfg = M.config()
  if not cfg then return nil, "no repository set" end
  local s, err = M.httpGet(M.url(cfg, cfg.branch or "main", "junklist.txt"))
  if not s then
    if tostring(err):find("404") then return nil, "none" end
    return nil, err
  end
  return M.parseJunkList(s)
end

-- The shared list kept on this computer: { rev, list, at } or nil.
function M.sharedJunk()
  local t = textutils.unserialize(M.read(JUNK_FILE) or "")
  if type(t) == "table" and type(t.list) == "table" and type(t.rev) == "string" then return t end
  return nil
end

function M.saveSharedJunk(list, at)
  local t = { rev = M.listRev(list), list = list, at = at or os.epoch("utc") }
  M.write(JUNK_FILE, textutils.serialize(t))
  return t
end

-- Asks minerhub for a file of a version (it keeps a copy of all files).
function M.askHub(hub, file, version)
  if not hub or not rednet then return nil, "no hub" end
  for _ = 1, 3 do
    rednet.send(hub, { type = "get", file = file, version = version }, UPDATE_PROTOCOL)
    local timer = os.startTimer(HUB_TIMEOUT)
    while true do
      local event, p1, p2, p3 = os.pullEvent()
      if event == "timer" and p1 == timer then break end
      if event == "rednet_message" and p1 == hub and p3 == UPDATE_PROTOCOL and type(p2) == "table"
          and p2.type == "file" and p2.file == file and (version == nil or p2.version == version) then
        if type(p2.content) == "string" then return p2.content, p2.version end
        return nil, p2.err or "the hub does not have " .. file
      end
    end
  end
  return nil, "the hub did not answer"
end

-- The newest manifest: from the hub (if given), else from GitHub.
function M.fetchManifest(hub)
  local s, err = nil, nil
  if hub then s, err = M.askHub(hub, "manifest", nil) end
  if not s then
    local cfg = M.config()
    if not cfg then
      return nil, (hub and (tostring(err) .. "; ") or "") .. "no repository set: run 'minerupdate setup USER/REPO'"
    end
    s, err = M.httpGet(M.url(cfg, cfg.branch or "main", "manifest.lua"))
  end
  if not s then return nil, err end
  return M.parseManifest(s)
end

-- The manifest of exactly `version`: from the hub if it has that version,
-- else from the release on GitHub.
function M.fetchManifestOf(version, hub)
  if hub then
    local s = M.askHub(hub, "manifest", nil)
    local m = s and M.parseManifest(s)
    if m and m.version == version then return m end
  end
  local cfg = M.config()
  if not cfg then return nil, "the hub does not have version " .. version .. " and no repository is set" end
  local s, err = M.httpGet(M.url(cfg, "v" .. version, "manifest.lua"))
  if not s then return nil, err end
  local m, problem = M.parseManifest(s)
  if not m then return nil, problem end
  m.version = version -- an old release may carry a wrong number
  return m
end

-- Downloads the files of version m.version. Returns name -> content.
function M.collect(m, names, hub)
  local cfg = M.config()
  local contents = {}
  for _, name in ipairs(names) do
    local s, err = nil, nil
    if hub then s, err = M.askHub(hub, name, m.version) end
    if not s and cfg then s, err = M.httpGet(M.url(cfg, "v" .. m.version, name)) end
    if not s then
      if err and err:find("404") then err = err .. " - is there a release with the tag v" .. m.version .. "?" end
      return nil, err or ("could not get " .. name)
    end
    local ok, problem = M.checkProgram(name, s)
    if not ok then return nil, problem end
    contents[name] = s
  end
  return contents
end

------------------------------------------------------------------ cache (minerhub)
-- Keeps the files of a version (minerhub hands them out). Only one version
-- is kept: a computer has 1 MB by default. A rollback downloads the older
-- version from its release on GitHub again. Returns false and why if the
-- disk is too full.
function M.saveCache(m, contents)
  local dir = DIR .. "/cache"
  M.cleanup()
  if fs.exists(dir) then fs.delete(dir) end
  local size = 0
  for _, s in pairs(contents) do size = size + #s end
  local fits, free = M.fits(size)
  if not fits then
    return false, ("not enough disk space for the files of version %d: %s free, %s needed"):format(m.version, kb(free), kb(size))
  end
  for name, s in pairs(contents) do
    local ok, err = M.write(dir .. "/" .. name, s)
    if not ok then fs.delete(dir) return false, err end
  end
  -- the manifest last: a cache without it does not count
  local ok, err = M.write(dir .. "/manifest.lua", textutils.serialize({ version = m.version, files = m.files, notes = m.notes }))
  if not ok then fs.delete(dir) return false, err end
  return true
end

function M.cachedManifest()
  return M.parseManifest(M.read(DIR .. "/cache/manifest.lua"))
end

function M.cached(name)
  return M.read(DIR .. "/cache/" .. name)
end

-- The version kept from before the last download: no longer kept (disk
-- space); always nil, the backup and GitHub are used instead.
function M.previousManifest()
  return nil
end

-- Makes `version` the cached one (the hub hands these files out): from the
-- kept older files, else downloaded from GitHub.
function M.cacheVersion(version)
  local cur = M.cachedManifest()
  if cur and cur.version == version then return true end
  local prev = M.previousManifest()
  if prev and prev.version == version then
    if fs.exists(DIR .. "/cache") then fs.delete(DIR .. "/cache") end
    fs.move(DIR .. "/cache_prev", DIR .. "/cache")
    return true
  end
  local m, err = M.fetchManifestOf(version)
  if not m then return false, err end
  local contents
  contents, err = M.collect(m, m.files)
  if not contents then return false, err end
  return M.saveCache(m, contents)
end

-- The version to go back to: the kept older files, else the backup of the
-- last install.
function M.previousVersion()
  local prev = M.previousManifest()
  if prev and prev.version < M.installedVersion() then return prev.version end
  local index = textutils.unserialize(M.read(DIR .. "/backup/index") or "")
  if type(index) == "table" and type(index.version) == "number" and index.version > 0
      and index.version < M.installedVersion() then
    return index.version
  end
  return nil
end

------------------------------------------------------------------ install
-- Which files of the manifest belong on this computer: the ones it has
-- (path from `paths`, else /<name>), this updater, and `extra`.
function M.targets(m, paths, extra)
  local list = {}
  for _, name in ipairs(m.files) do
    local path = (paths and paths[name]) or ("/" .. name)
    if fs.exists(path) or name == SELF or (extra and extra[name]) then
      list[#list + 1] = { name = name, path = path }
    end
  end
  return list
end

-- Writes all new files at once (old ones go to the backup). The old files
-- are moved into the backup, not copied: only the new files need room.
function M.install(version, contents, targets)
  for _, t in ipairs(targets) do
    if not contents[t.name] then return false, "missing " .. t.name end
  end
  M.cleanup()
  local backup = DIR .. "/backup"
  if fs.exists(backup) then fs.delete(backup) end
  local need = 0
  for _, t in ipairs(targets) do need = need + #contents[t.name] end
  local fits, free = M.fits(need)
  if not fits then
    return false, ("not enough disk space: %s free, %s needed (delete files you do not need)"):format(kb(free), kb(need))
  end
  local function giveUp(err)
    for _, t in ipairs(targets) do if fs.exists(t.path .. ".new") then fs.delete(t.path .. ".new") end end
    return false, err
  end
  -- 1. all new files next to the old ones (a full disk stops here, nothing changed)
  for _, t in ipairs(targets) do
    local ok, err = M.write(t.path .. ".new", contents[t.name])
    if not ok then return giveUp("cannot write " .. t.path .. ": " .. tostring(err)) end
  end
  -- 2. the old files into the backup (moving needs no room)
  local index = {}
  for _, t in ipairs(targets) do
    if fs.exists(t.path) then
      fs.makeDir(backup)
      fs.move(t.path, backup .. "/" .. t.name)
      index[#index + 1] = { name = t.name, path = t.path }
    end
  end
  local okIndex, errIndex = M.write(backup .. "/index", textutils.serialize({ version = M.installedVersion(), files = index }))
  if not okIndex then
    -- put the old files back
    for _, e in ipairs(index) do
      if not fs.exists(e.path) then fs.move(backup .. "/" .. e.name, e.path) end
    end
    return giveUp(errIndex)
  end
  -- 3. the new files in place
  for _, t in ipairs(targets) do
    if fs.exists(t.path) then fs.delete(t.path) end
    fs.move(t.path .. ".new", t.path)
  end
  M.write(VERSION_FILE, tostring(version))
  M.write(CRASH_FILE, textutils.serialize({ version = version, at = os.epoch("utc"), crashes = {} }))
  local note = M.rollbackNote()
  if note and version > note.from then fs.delete(NOTE_FILE) end -- a newer version: the old crash is history
  return true
end

-- Everything in one call: newest manifest, download, install.
-- opts: hub (id), version (wanted at least), paths, extra
-- opts.exact: install exactly opts.version, also an older one (rollback).
function M.update(opts)
  opts = opts or {}
  local m, err
  if opts.exact and opts.version then
    m, err = M.fetchManifestOf(opts.version, opts.hub)
  else
    m, err = M.fetchManifest(opts.hub)
  end
  if not m then return false, err end
  if opts.exact then
    if m.version == M.installedVersion() and not opts.extra then return true, m.version, "already this version" end
  else
    if opts.version and m.version < opts.version then return false, "version " .. opts.version .. " is not available yet" end
    if M.isBlocked(m.version) and not opts.extra then
      return false, "version " .. m.version .. " is blocked (minerupdate unblock " .. m.version .. ")"
    end
    if m.version <= M.installedVersion() and not opts.extra then return true, m.version, "already up to date" end
  end
  local targets = M.targets(m, opts.paths, opts.extra)
  local names = {}
  for _, t in ipairs(targets) do names[#names + 1] = t.name end
  local contents
  contents, err = M.collect(m, names, opts.hub)
  if not contents then return false, err end
  local ok
  ok, err = M.install(m.version, contents, targets)
  if not ok then return false, err end
  return true, m.version
end

function M.rollback()
  local index = textutils.unserialize(M.read(DIR .. "/backup/index") or "")
  if type(index) ~= "table" or type(index.files) ~= "table" then return false, "no backup found" end
  for _, f in ipairs(index.files) do
    local saved = DIR .. "/backup/" .. f.name
    if fs.exists(saved) then
      if fs.exists(f.path) then fs.delete(f.path) end
      fs.move(saved, f.path) -- moving needs no room
    end
  end
  M.write(VERSION_FILE, tostring(index.version or 0))
  fs.delete(DIR .. "/backup") -- used up: a second rollback would undo it
  return true, index.version or 0
end

-- Call when the program stopped with an error. Shortly after an update the
-- program is started once more ("retry"); a second crash brings back the
-- version before and blocks the new one ("rolledback"). Otherwise nil.
function M.afterCrash(program, err)
  local info = textutils.unserialize(M.read(CRASH_FILE) or "")
  local now = os.epoch("utc")
  if type(info) ~= "table" or info.version ~= M.installedVersion() then return nil end
  if now - (info.at or 0) > CRASH_WINDOW * 1000 then return nil end
  if not fs.exists(DIR .. "/backup/index") then return nil end
  info.crashes = info.crashes or {}
  info.crashes[#info.crashes + 1] = now
  M.write(CRASH_FILE, textutils.serialize(info))
  if #info.crashes < CRASHES_TO_ROLL then return "retry" end
  local bad = M.installedVersion()
  local ok, back = M.rollback()
  if not ok then return nil end
  M.block(bad)
  M.write(NOTE_FILE, textutils.serialize({ from = bad, to = back, err = tostring(err):sub(1, 120), at = now, program = program }))
  return "rolledback", back
end

-- The last automatic rollback on this computer (for the hub), or nil.
function M.rollbackNote()
  local t = textutils.unserialize(M.read(NOTE_FILE) or "")
  if type(t) == "table" and type(t.from) == "number" then return t end
  return nil
end

-- After an update the computer restarts. If no startup file starts
-- `program`, a one-time startup file does it.
function M.restartOnce(program, arg)
  local function mentions(path)
    local s = M.read(path)
    return s ~= nil and s:find(program, 1, true) ~= nil
  end
  if mentions("/startup.lua") or mentions("/startup") then return true end
  if fs.exists("/startup.lua") or (fs.exists("/startup") and not fs.isDir("/startup")) then
    return false -- a startup file exists that we must not change
  end
  if fs.isDir("/startup") then
    for _, name in ipairs(fs.list("/startup")) do
      if mentions("/startup/" .. name) and name ~= "minerupdate_once.lua" then return true end
    end
  end
  M.write("/startup/minerupdate_once.lua", ("fs.delete(%q)\nshell.run(%q%s)\n")
    :format("/startup/minerupdate_once.lua", program, arg and (", " .. ("%q"):format(arg)) or ""))
  return true
end

if args[1] == "lib" then return M end

------------------------------------------------------------------ command line
local function say(text, colour)
  if term.isColour() and colour then term.setTextColour(colour) end
  print(text)
  term.setTextColour(colours.white)
end

local command = args[1] or "status"
if command == "setup" then
  local repo, branch, folder = args[2] or DEFAULT_REPO, args[3] or "main", args[4] or ""
  if not repo or not repo:match("^[%w_%.%-]+/[%w_%.%-]+$") then
    say("Usage: minerupdate setup USER/REPO [BRANCH] [FOLDER]", colours.red)
    return
  end
  M.write(CONFIG_FILE, textutils.serialize({ repo = repo, branch = branch, folder = folder }))
  say(("Repository set: %s (branch %s)"):format(repo, branch), colours.lime)
  local m, err = M.fetchManifest()
  if m then say(("Newest version there: %d"):format(m.version)) else say("Could not read manifest.lua: " .. tostring(err), colours.red) end

elseif command == "status" then
  local cfg = M.config()
  print("Installed version: " .. M.installedVersion())
  if not cfg then say("No repository set. Run: minerupdate setup USER/REPO", colours.yellow) return end
  print(("Repository: %s (branch %s)"):format(cfg.repo, cfg.branch or "main"))
  local m, err = M.fetchManifest()
  if not m then say("Could not read manifest.lua: " .. tostring(err), colours.red) return end
  print("Newest version: " .. m.version)
  if m.version > M.installedVersion() then say("Run 'minerupdate update' to update.", colours.yellow) end

elseif command == "update" or command == "install" then
  local extra
  if command == "install" then
    local name = args[2] and args[2]:gsub("%.lua$", "")
    if not name or not PROGRAMS[name] then
      say("Usage: minerupdate install gpsminer|minerhub|chunkkeeper|fuelcourier", colours.red)
      return
    end
    extra = { [name .. ".lua"] = true }
  end
  print("Downloading ...")
  local ok, version, note = M.update({ extra = extra })
  if not ok then say("Update failed: " .. tostring(version), colours.red) return end
  say(note and ("Version " .. version .. " - " .. note) or ("Installed version " .. version .. "."), colours.lime)
  if command == "install" then
    print(("Start it with: %s"):format(args[2]:gsub("%.lua$", "")))
  end

elseif command == "rollback" then
  local bad = M.installedVersion()
  local ok, v = M.rollback()
  if ok then
    M.block(bad)
    say("Back to version " .. v .. ". Version " .. bad .. " is blocked here (minerupdate unblock " .. bad .. ").", colours.lime)
  else
    say(v, colours.red)
  end

elseif command == "blocked" then
  local list = M.blockedList()
  print(#list == 0 and "No version is blocked." or ("Blocked: " .. table.concat(list, ", ")))

elseif command == "unblock" then
  local v = tonumber(args[2] or "")
  if not v then say("Usage: minerupdate unblock N", colours.red) return end
  M.unblock(v)
  say("Version " .. v .. " is allowed again.", colours.lime)

else
  say("Unknown command. Commands: setup, update, install, rollback, blocked, unblock", colours.red)
end
