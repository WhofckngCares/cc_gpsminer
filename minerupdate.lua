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

------------------------------------------------------------------ files
function M.read(path)
  if not fs.exists(path) or fs.isDir(path) then return nil end
  local f = fs.open(path, "r")
  if not f then return nil end
  local s = f.readAll()
  f.close()
  return s
end

function M.write(path, s)
  local dir = path:match("^(.*)/[^/]*$")
  if dir and dir ~= "" and not fs.isDir(dir) then fs.makeDir(dir) end
  local f = fs.open(path, "w")
  if not f then return false end
  f.write(s)
  f.close()
  return true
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
function M.saveCache(m, contents)
  local dir = DIR .. "/cache"
  if fs.exists(dir) then fs.delete(dir) end
  for name, s in pairs(contents) do M.write(dir .. "/" .. name, s) end
  M.write(dir .. "/manifest.lua", textutils.serialize({ version = m.version, files = m.files }))
end

function M.cachedManifest()
  return M.parseManifest(M.read(DIR .. "/cache/manifest.lua"))
end

function M.cached(name)
  return M.read(DIR .. "/cache/" .. name)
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

-- Writes all new files at once (old ones go to the backup).
function M.install(version, contents, targets)
  for _, t in ipairs(targets) do
    if not contents[t.name] then return false, "missing " .. t.name end
  end
  local backup = DIR .. "/backup"
  if fs.exists(backup) then fs.delete(backup) end
  local index = {}
  for _, t in ipairs(targets) do
    local old = M.read(t.path)
    if old then
      M.write(backup .. "/" .. t.name, old)
      index[#index + 1] = { name = t.name, path = t.path }
    end
    if not M.write(t.path .. ".new", contents[t.name]) then return false, "cannot write " .. t.path end
  end
  M.write(backup .. "/index", textutils.serialize({ version = M.installedVersion(), files = index }))
  for _, t in ipairs(targets) do
    if fs.exists(t.path) then fs.delete(t.path) end
    fs.move(t.path .. ".new", t.path)
  end
  M.write(VERSION_FILE, tostring(version))
  return true
end

-- Everything in one call: newest manifest, download, install.
-- opts: hub (id), version (wanted at least), paths, extra
function M.update(opts)
  opts = opts or {}
  local m, err = M.fetchManifest(opts.hub)
  if not m then return false, err end
  if opts.version and m.version < opts.version then return false, "version " .. opts.version .. " is not available yet" end
  if m.version <= M.installedVersion() and not opts.extra then return true, m.version, "already up to date" end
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
    local s = M.read(DIR .. "/backup/" .. f.name)
    if s then
      if fs.exists(f.path) then fs.delete(f.path) end
      M.write(f.path, s)
    end
  end
  M.write(VERSION_FILE, tostring(index.version or 0))
  return true, index.version or 0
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
  local ok, v = M.rollback()
  if ok then say("Back to version " .. v .. ".", colours.lime) else say(v, colours.red) end

else
  say("Unknown command. Commands: setup, update, install, rollback", colours.red)
end
