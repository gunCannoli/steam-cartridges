--- GOG, Ubisoft, Battle.net and EA (ADR-0111, store-library plan § 3.3, phase 7). EXPERIMENTAL: none of
--- these launchers is on the PC this was built on, so every format here comes from the references (Playnite's official
--- libraries, PlayniteAchievements) and fails closed; the § 4.9 lines let one tester's log confirm or refute each store.
--- One table per store (they share every helper below):
---   adapter.available()        { os, launcher, via, data }   cheap: one registry key or one file
---   adapter.installed()        { { key, title, root, launch = { exe, start_dir, launch_options } } }, skipped counts
---   adapter.match(entry, games) the game a shortcut runs, and how it matched
---   adapter.install_action(key) { uri } | { exe, args } | nil
-- Guardrail 23: these launchers exist only on Windows; paths are built with platform.join, and the registry keys below are
-- Windows keys (marked os-ok). Off Windows every store answers available os=false and reads nothing.

local logger = require("logger")
local json = require("json")

local M = {}

M.deps = {
  read = nil,       -- fun(path) -> string|nil ; nil = utils.read_file
  exists = nil,     -- fun(path) -> bool ; nil = fs.exists / io.open
  getenv = nil,     -- fun(name) -> string|nil ; nil = platform.getenv
  is_windows = nil, -- boolean ; nil = platform.is_windows()
  reg = nil,        -- the reg_read module
  uninstall = nil,  -- the uninstall_entries module
  sqlite = nil,     -- the sqlite_ro module
  now = nil,        -- fun() -> seconds ; nil = os.time
}

M.IDS = { "gog", "ubisoft", "battlenet", "ea" }
M.NAMES = { gog = "GOG", ubisoft = "Ubisoft Connect", battlenet = "Battle.net", ea = "EA app" }

local function platform() return require("platform") end
local function windows()
  if M.deps.is_windows ~= nil then return M.deps.is_windows end
  return platform().is_windows()
end
local function env(n) return (M.deps.getenv or platform().getenv)(n) end
local function join(...) return platform().join(...) end
local function read(p) return (M.deps.read or require("utils").read_file)(p) end
local function exists(p)
  if M.deps.exists then return M.deps.exists(p) end
  local f = io.open(p, "rb")
  if f then f:close() return true end
  local ok, d = pcall(function() return require("fs").is_directory(p) end)
  return ok and d == true
end
local function reg() return M.deps.reg or require("reg_read") end
local function uninstall() return M.deps.uninstall or require("uninstall_entries") end
local function sqlite() return M.deps.sqlite or require("sqlite_ro") end
-- Only text that looks like JSON reaches the C decoder (a C-function error can kill the backend host even under pcall; seen
-- live 2026-11-18 with pasted text, knowledgebase "backend host crashes").
local function decode(text)
  if not tostring(text or ""):find("^%s*[{%[]") then return nil end
  local ok, v = pcall(json.decode, tostring(text or ""))
  return ok and type(v) == "table" and v or nil
end
--- Windows spelling for a path Steam stores (Steam accepts "/" too; "\" keeps it like every other shortcut).
local function win(p) return (tostring(p or ""):gsub("/", "\\")) end
local function norm(p) return (win(p):gsub('"', ""):gsub("\\+$", ""):lower()) end
local function quote(p) return '"' .. win(p) .. '"' end
local function inside(exe, root)
  local e, r = norm(exe), norm(root)
  return r ~= "" and e:sub(1, #r + 1) == r .. "\\" -- os-ok
end
--- Explorer opening a URI: how a launcher's own link is started (the Xbox not-installed spec, § 4.3).
local function uri_spec(uri)
  local windir = env("SystemRoot") or env("windir")
  if not windir then return nil end
  return { exe = quote(join(windir, "explorer.exe")), start_dir = "", launch_options = uri }
end
local function exe_spec(exe, args, dir)
  if not exe or exe == "" then return nil end
  local d = dir and dir ~= "" and dir or (win(exe):match("^(.*)\\[^\\]+$") or "") -- os-ok
  return { exe = quote(exe), start_dir = d ~= "" and quote(d) or "", launch_options = args or "" }
end
local function off_windows() return { os = false, launcher = false, via = "none", data = false } end

local A = {}
M.adapters = A

-- ---------------------------------------------------------------- GOG (Galaxy)
A.gog = {}
local GOG_PATHS = [[HKLM\SOFTWARE\WOW6432Node\GOG.com\GalaxyClient\paths]] -- os-ok
function A.gog.available()
  if not windows() then return off_windows() end
  local root = (reg().query(GOG_PATHS)[""] or {}).client
  local db = env("ProgramData") and join(env("ProgramData"), "GOG.com", "Galaxy", "storage", "galaxy-2.0.db")
  return { os = true, launcher = root ~= nil and root ~= "", via = "registry", data = db ~= nil and exists(db) }
end
--- goggame-<id>.info (JSON, plan § 3.3) -> { title, exe, args, dir } of its primary play task, or nil (pure).
function A.gog.parse_info(text, root)
  local d = decode(text)
  if not d then return nil end
  for _, t in ipairs(type(d.playTasks) == "table" and d.playTasks or {}) do
    if type(t) == "table" and t.isPrimary == true and type(t.path) == "string" and (t.type == nil or t.type == "FileTask") then
      return { title = tostring(d.name or ""), clientId = d.clientId ~= nil and tostring(d.clientId) or nil, exe = join(root, t.path), args = tostring(t.arguments or ""),
        dir = type(t.workingDir) == "string" and t.workingDir ~= "" and join(root, t.workingDir) or root }
    end
  end
  return nil
end
function A.gog.installed()
  local out, skipped = {}, { ["parse-failed"] = 0, ["folder-missing"] = 0 }
  for _, e in ipairs(uninstall().entries()) do
    local id = tostring(e.key or ""):match("^(%d+)_is1$")
    local root = e.values.InstallLocation
    if id and root and root ~= "" then
      local info = exists(root) and read(join(root, "goggame-" .. id .. ".info")) or nil
      local g = info and A.gog.parse_info(info, root)
      if not exists(root) then skipped["folder-missing"] = skipped["folder-missing"] + 1
      elseif not g then skipped["parse-failed"] = skipped["parse-failed"] + 1
      else
        out[#out + 1] = { key = id, title = g.title ~= "" and g.title or (e.values.DisplayName or id), root = root, clientId = g.clientId, launch = exe_spec(g.exe, g.args, g.dir) }
      end
    end
  end
  return out, skipped
end
function A.gog.match(entry, games)
  for _, g in ipairs(games or {}) do
    if inside(entry.exe, g.root) then return g, "folder" end
    if tostring(entry.launch_options or ""):find("/gameId=" .. g.key, 1, true) then return g, "galaxy-link" end
  end
  return nil
end
function A.gog.install_action(key)
  if not tostring(key):match("^%d+$") then return nil end
  return { uri = "goggalaxy://openGameView/" .. key }
end
--- Diagnostics only (no shortcut comes from it yet): which of the tables PlayniteAchievements reads exist in Galaxy's DB.
function A.gog.db_tables()
  local p = env("ProgramData") and join(env("ProgramData"), "GOG.com", "Galaxy", "storage", "galaxy-2.0.db")
  if not p or not exists(p) then return nil end
  local rows = sqlite().rows(p, "select name from sqlite_master where type = 'table' and name in ('LibraryReleases', 'UserAchievements', 'InstalledBaseProducts', 'GamePieces')")
  if not rows then return nil end
  local names = {}
  for _, r in ipairs(rows) do names[#names + 1] = r.name end
  table.sort(names)
  return names
end

--- Galaxy's unlock time: "yyyy-MM-dd HH:mm:ss" (UTC) or epoch seconds -> epoch seconds, or nil (pure).
function A.gog.unlock_time(v)
  if type(v) == "number" then return v > 0 and math.floor(v) or nil end
  local s = tostring(v or "")
  if s:match("^%d+$") then local n = tonumber(s) return n and n > 0 and n or nil end
  local y, mo, d, h, mi, se = s:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)[ T](%d%d):(%d%d):(%d%d)")
  if not y then return nil end
  -- days from civil (UTC, no os.time: it reads the local zone)
  local yy, mm = tonumber(y), tonumber(mo)
  if mm <= 2 then yy = yy - 1 end
  local era = math.floor(yy / 400)
  local yoe = yy - era * 400
  local mp = (mm + 9) % 12
  local doy = math.floor((153 * mp + 2) / 5) + tonumber(d) - 1
  local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
  local days = era * 146097 + doe - 719468
  return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(se)
end

--- Phase 8 (EXPERIMENTAL): the player's unlocks for one GOG product from Galaxy's own database, no sign-in (PlayniteAchievements:
--- table UserAchievements, gameReleaseKey "gog_<productId>", only positive rows trusted). { [apikey] = unix time } or nil.
function A.gog.unlocks(product_id)
  if not tostring(product_id):match("^%d+$") then return nil end
  local p = env("ProgramData") and join(env("ProgramData"), "GOG.com", "Galaxy", "storage", "galaxy-2.0.db")
  if not p or not exists(p) then return nil end
  local rows = sqlite().rows(p, "select apikey, unlockTime, isUnlocked from UserAchievements where gameReleaseKey = ?1", { "gog_" .. product_id })
  if not rows then return nil end
  local out, n = {}, 0
  for _, r in ipairs(rows) do
    local t = (tonumber(r.isUnlocked) or 0) == 1 and A.gog.unlock_time(r.unlockTime) or nil
    if type(r.apikey) == "string" and r.apikey ~= "" and t then out[r.apikey] = t; n = n + 1 end
  end
  logger:info(string.format("[store:gog] unlocks read ok=true rows=%d unlocked=%d format=sqlite", #rows, n))
  return out
end

-- ---------------------------------------------------------------- Ubisoft Connect
A.ubisoft = {}
local UBI_LAUNCHER = [[HKLM\SOFTWARE\WOW6432Node\Ubisoft\Launcher]] -- os-ok
function A.ubisoft.available()
  if not windows() then return off_windows() end
  local dir = (reg().query(UBI_LAUNCHER)[""] or {}).InstallDir
  return { os = true, launcher = dir ~= nil and dir ~= "", via = "registry", data = false }
end
function A.ubisoft.installed()
  local out, skipped = {}, { ["folder-missing"] = 0 }
  local titles = {}
  for _, e in ipairs(uninstall().entries()) do
    local id = tostring(e.key or ""):match("^Uplay Install (%d+)$")
    if id then titles[id] = e.values.DisplayName end
  end
  for rel, values in pairs(reg().query(UBI_LAUNCHER)) do
    local id = rel:match("^installs\\(%d+)$") -- os-ok
    local dir = id and values.InstallDir
    if dir and dir ~= "" then
      if not exists(dir) then skipped["folder-missing"] = skipped["folder-missing"] + 1
      else
        out[#out + 1] = { key = id, title = titles[id] or (win(dir):gsub("\\+$", ""):match("([^\\]+)$")) or id, root = dir, -- os-ok
          launch = uri_spec("uplay://launch/" .. id .. "/0") }
      end
    end
  end
  table.sort(out, function(a, b) return a.key < b.key end)
  return out, skipped
end
function A.ubisoft.match(entry, games)
  local opts = tostring(entry.launch_options or "") .. " " .. tostring(entry.exe or "")
  for _, g in ipairs(games or {}) do
    if opts:find("uplay://launch/" .. g.key .. "/", 1, true) then return g, "launch-link" end
    if inside(entry.exe, g.root) then return g, "folder" end
  end
  return nil
end
function A.ubisoft.install_action(key)
  if not tostring(key):match("^%d+$") then return nil end
  return { uri = "uplay://install/" .. key }
end

-- ---------------------------------------------------------------- Battle.net
A.battlenet = {}
--- Uninstaller uid prefix -> the product code `battlenet://<code>` takes (Playnite's BattleNet library, plan § 3.3). A uid
--- not here launches through the Battle.net app.
A.battlenet.CODES = { wow = "WoW", s2 = "S2", diablo3 = "D3", d3 = "D3", prometheus = "Pro", pro = "Pro", hs = "WTCG",
  heroes = "Hero", fenris = "Fen", fen = "Fen", osi = "OSI", w3 = "W3", viper = "VIPR", odin = "ODIN", lazarus = "LAZR",
  zeus = "ZEUS", rtro = "RTRO", wlby = "WLBY", fore = "FORE" }
function A.battlenet.code_of(uid)
  local u = tostring(uid or ""):lower()
  local best, len = nil, 0
  for prefix, code in pairs(A.battlenet.CODES) do
    if u:sub(1, #prefix) == prefix and #prefix > len then best, len = code, #prefix end
  end
  return best
end
local function bnet_app()
  for _, e in ipairs(uninstall().entries()) do
    if e.key == "Battle.net" and e.values.InstallLocation and e.values.InstallLocation ~= "" then
      return join(e.values.InstallLocation, "Battle.net.exe")
    end
  end
  return nil
end
function A.battlenet.available()
  if not windows() then return off_windows() end
  return { os = true, launcher = bnet_app() ~= nil, via = "uninstall", data = false }
end
function A.battlenet.installed()
  local out, skipped = {}, { ["unknown-title"] = 0, ["folder-missing"] = 0 }
  local app = bnet_app()
  for _, e in ipairs(uninstall().entries()) do
    local us = tostring(e.values.UninstallString or "")
    local uid = us:lower():find("blizzard uninstaller", 1, true) and us:match("%-%-uid=([%w_%-]+)") or nil
    local root = e.values.InstallLocation
    if uid and uid:lower() ~= "battle.net" then
      local code = A.battlenet.code_of(uid)
      if not root or root == "" or not exists(root) then skipped["folder-missing"] = skipped["folder-missing"] + 1
      else
        if not code then skipped["unknown-title"] = skipped["unknown-title"] + 1 end
        out[#out + 1] = { key = uid, title = e.values.DisplayName or uid, root = root, code = code,
          launch = code and uri_spec("battlenet://" .. code) or (app and exe_spec(app, "", nil)) }
      end
    end
  end
  return out, skipped
end
function A.battlenet.match(entry, games)
  local opts = tostring(entry.launch_options or "")
  for _, g in ipairs(games or {}) do
    if g.code and opts:find("battlenet://" .. g.code, 1, true) then return g, "launch-link" end
    if inside(entry.exe, g.root) then return g, "folder" end
  end
  return nil
end
function A.battlenet.install_action(key)
  local code = A.battlenet.code_of(key)
  if code then return { uri = "battlenet://" .. code } end
  local app = bnet_app()
  return app and { exe = quote(app), args = "" } or nil
end

-- ---------------------------------------------------------------- EA app (and Origin leftovers)
-- EXPERIMENTAL and the least certain adapter: no reference documents where the EA app keeps its installed games, so this reads
-- every trace the probe (store_ea_local.probe) looks for and keeps the strongest: an Uninstall entry matching EA/Origin/PopCap
-- (using InstallLocation or deriving the root from UninstallString's __Installer\Cleanup.exe), 32-bit and 64-bit game keys
-- under EA Games / Electronic Arts / PopCap with an Install Dir, and (when Steam shortcuts are passed) any shortcut whose folder
-- contains __Installer\installerdata.xml. The game is launched through its own exe, named by __Installer\installerdata.xml
-- (resolving [HKEY_...] across 64/32-bit views and falling back to root + rest); a game with no resolvable exe is listed with
-- launch=none and cannot be auto-added.
local EA_REG_32 = {
  [[HKLM\SOFTWARE\WOW6432Node\EA Games]], -- os-ok
  [[HKLM\SOFTWARE\WOW6432Node\Electronic Arts]], -- os-ok
  [[HKLM\SOFTWARE\WOW6432Node\PopCap]], -- os-ok
}
local EA_REG_64 = {
  [[HKLM\SOFTWARE\EA Games]], -- os-ok
  [[HKLM\SOFTWARE\Electronic Arts]], -- os-ok
  [[HKLM\SOFTWARE\PopCap]], -- os-ok
}
A.ea = {}
function A.ea.available()
  if not windows() then return off_windows() end
  local app = next(reg().query([[HKLM\SOFTWARE\Electronic Arts\EA Desktop]])[""] or {}) ~= nil -- os-ok
  local origin = next(reg().query([[HKLM\SOFTWARE\WOW6432Node\Origin]])[""] or {}) ~= nil -- os-ok
  local pd, la = env("ProgramData"), env("LOCALAPPDATA")
  local data = (pd and exists(join(pd, "EA Desktop"))) or (la and exists(join(la, "Electronic Arts", "EA Desktop"))) or (pd and exists(join(pd, "Origin", "LocalContent"))) or false
  -- an EA game's own Uninstall entry is evidence too (the EA app may keep its markers somewhere not listed here)
  local game = false
  if not (app or origin or data) then
    local ea = require("store_ea_local")
    for _, e in ipairs(uninstall().entries()) do
      if ea.is_ea_entry(e) then game = true break end
    end
  end
  return { os = true, launcher = app or origin or data or game, via = "registry", data = data and true or false }
end
--- A title that is the EA app, a runtime or an anti-cheat helper, not a game (pure).
function A.ea.not_a_game(title)
  local t = tostring(title or ""):lower()
  for _, bad in ipairs({ "ea app", "ea desktop", "origin", "anticheat", "anti-cheat", "redistributable", "ea link", "ea help", "ea javelin" }) do
    if t:find(bad, 1, true) then return true end
  end
  return t == ""
end
--- Alternate 32/64-bit HKLM\SOFTWARE view of a registry key, or nil (pure).
local function alt_reg_view(k)
  local stripped, n = k:gsub("^(HKLM\\SOFTWARE\\)WOW6432Node\\", "%1", 1) -- os-ok
  if n > 0 then return stripped end
  local added, n2 = k:gsub("^(HKLM\\SOFTWARE\\)", "%1WOW6432Node\\", 1) -- os-ok
  if n2 > 0 then return added end
  return nil
end
--- "[HKEY_LOCAL_MACHINE\SOFTWARE\...\Key\Value]rest.exe" | a plain path -> path, how ("reg"|"reg-alt-view"|"root-fallback"|"abs"|"rel"|nil).
function A.ea.resolve_path(raw, root)
  raw = tostring(raw or "")
  local key, rest = raw:match("^%[(.-)%](.*)$")
  if key then
    local k, name = key:match("^(.*)\\([^\\]+)$") -- os-ok
    if k then
      k = k:gsub("^HKEY_LOCAL_MACHINE", "HKLM"):gsub("^HKEY_CURRENT_USER", "HKCU")
      local dir = (reg().query(k)[""] or {})[name]
      if dir and dir ~= "" then return join(dir, rest), "reg" end
      local alt = alt_reg_view(k)
      if alt then
        local dir2 = (reg().query(alt)[""] or {})[name]
        if dir2 and dir2 ~= "" then return join(dir2, rest), "reg-alt-view" end
      end
    end
    local clean_rest = tostring(rest or ""):gsub("^[\\/]+", "")
    if root and root ~= "" and clean_rest ~= "" then
      return join(root, clean_rest), "root-fallback"
    end
    return nil, nil
  end
  if raw:match("^%a:") or raw:sub(1, 2) == "\\\\" then return raw, "abs" end -- os-ok
  if raw == "" then return nil, nil end
  return join(root, raw), "rel"
end
local function parent_dir(p)
  local s = tostring(p or ""):gsub('"', ""):gsub("[\\/]+$", "")
  return s:match("^(.*)[\\/][^\\/]+$")
end
function A.ea.installed(opts)
  local ea = require("store_ea_local")
  local out = {}
  local skipped = { ["no-root"] = 0, ["folder-missing"] = 0, ["not-a-game"] = 0, ["dup-folder"] = 0, ["no-launcher"] = 0 }
  local sources = { uninstall = 0, reg32 = 0, reg64 = 0, shortcut = 0 }
  local seen = {}
  local function add(key, title, root, via, fallback_exe)
    if not root or root == "" then skipped["no-root"] = skipped["no-root"] + 1 return end
    if not exists(root) then skipped["folder-missing"] = skipped["folder-missing"] + 1 return end
    local nroot = norm(root)
    if seen[nroot] then skipped["dup-folder"] = skipped["dup-folder"] + 1 return end
    seen[nroot] = true
    local xml = read(join(root, "__Installer", "installerdata.xml"))
    local info = xml and ea.parse_launchers(xml) or nil
    local name = (title and title ~= "" and title) or (info and info.title) or (win(root):match("([^\\]+)$")) or key -- os-ok
    if A.ea.not_a_game(name) then skipped["not-a-game"] = skipped["not-a-game"] + 1 return end
    local launch, resolve_how
    for _, l in ipairs(info and info.launchers or {}) do
      local exe, how = A.ea.resolve_path(l.path, root)
      if exe and exists(exe) then launch, resolve_how = exe_spec(exe, l.args, root), how break end
    end
    if not launch and fallback_exe and fallback_exe ~= "" and exists(fallback_exe) then
      launch, resolve_how = exe_spec(fallback_exe, "", root), "shortcut-exe"
    end
    if not launch then skipped["no-launcher"] = skipped["no-launcher"] + 1 end
    sources[via] = (sources[via] or 0) + 1
    out[#out + 1] = { key = key, title = name, root = root, launch = launch,
      via = via, resolve = resolve_how or "none", has_xml = xml ~= nil }
  end
  for _, e in ipairs(uninstall().entries()) do
    if ea.is_ea_entry(e) then
      local root = ea.root_of_entry(e)
      add("u-" .. tostring(e.key), e.values.DisplayName, root, "uninstall")
    end
  end
  for _, base in ipairs(EA_REG_32) do
    for rel, values in pairs(reg().query(base)) do
      local dir = values["Install Dir"] or values.InstallDir
      if rel ~= "" and not rel:find("\\", 1, true) and rel ~= "ea desktop" and dir then add("k-" .. rel, nil, dir, "reg32") end -- os-ok
    end
  end
  for _, base in ipairs(EA_REG_64) do
    for rel, values in pairs(reg().query(base)) do
      local dir = values["Install Dir"] or values.InstallDir
      if rel ~= "" and not rel:find("\\", 1, true) and rel ~= "ea desktop" and dir then add("k-" .. rel, nil, dir, "reg64") end -- os-ok
    end
  end
  -- Shortcut-folder fallback: any existing Steam shortcut whose exe folder (or parent) holds __Installer\installerdata.xml.
  for _, e in ipairs(type(opts) == "table" and type(opts.entries) == "table" and opts.entries or {}) do
    local raw_exe = tostring(e.exe or ""):gsub('"', "")
    if raw_exe ~= "" then
      local dir = parent_dir(raw_exe)
      local candidates = {}
      if dir and dir ~= "" then
        candidates[1] = dir
        local up = parent_dir(dir)
        if up and up ~= "" then candidates[2] = up end
      end
      for _, cand in ipairs(candidates) do
        if not seen[norm(cand)] and exists(join(cand, "__Installer", "installerdata.xml")) then
          local id = e.appid and tostring(e.appid) or (win(cand):match("([^\\]+)$") or "shortcut") -- os-ok
          add("s-" .. id, e.name, cand, "shortcut", raw_exe)
          break
        end
      end
    end
  end
  table.sort(out, function(a, b) return a.key < b.key end)
  return out, skipped, { sources = sources }
end
function A.ea.match(entry, games)
  for _, g in ipairs(games or {}) do if inside(entry.exe, g.root) then return g, "folder" end end
  return nil
end
function A.ea.install_action() return nil end -- no link opens an install page without the game's offer id (known only after sign-in)

-- ---------------------------------------------------------------- the § 4.9 lines
local SCAN_TTL = 60
local said = {}
local scan_cache = {}
function M._reset() said = {}; scan_cache = {} end

--- One store's scan with its log lines once per session: games (or {} when the launcher is missing / off Windows), and
--- whether the store's data was really read (a launcher found and its files parsed). ADR-0118: an empty list from a read that
--- did not happen proves nothing is uninstalled, so callers act on "gone" only when the second value is true.
--- Cached SCAN_TTL seconds per store so LibraryScan (which calls match_entry for every shortcut) is O(N) instead of O(N^2).
function M.scan(id, opts)
  local a = A[id]
  if not a then return {}, false end
  local now = (M.deps.now or os.time)()
  local want_entries = type(opts) == "table" and type(opts.entries) == "table"
  local fresh = type(opts) == "table" and opts.fresh == true
  local c = scan_cache[id]
  if c and not fresh and (now - c.at) < SCAN_TTL and (not want_entries or c.with_entries) then
    return c.games, c.read_ok
  end
  local ok, av = pcall(a.available)
  av = ok and av or off_windows()
  local games, skipped, diag = {}, {}, nil
  local read_ok = false
  if av.launcher then
    local ok2, g, s, d = pcall(a.installed, opts)
    if ok2 then games, skipped, diag = g or {}, s or {}, d else skipped = { ["parse-failed"] = 1 } end
    read_ok = ok2 and (tonumber(skipped["parse-failed"]) or 0) == 0
  end
  scan_cache[id] = { at = now, games = games, read_ok = read_ok, with_entries = want_entries }
  if not said[id] then
    said[id] = true
    logger:info(string.format("[store:%s] available os=%s launcher=%s via=%s data=%s", id, tostring(av.os), tostring(av.launcher), av.via, tostring(av.data)))
    if av.launcher then
      local parts = {}
      for k, v in pairs(skipped) do if v > 0 then parts[#parts + 1] = k .. "=" .. v end end
      table.sort(parts)
      local src_note = ""
      if type(diag) == "table" and type(diag.sources) == "table" then
        local sp = {}
        for k, v in pairs(diag.sources) do sp[#sp + 1] = k .. "=" .. tostring(v) end
        table.sort(sp)
        src_note = " sources(" .. table.concat(sp, " ") .. ")"
      end
      logger:info(string.format("[store:%s] scan installed=%d skipped (%s)%s", id, #games, table.concat(parts, ", "), src_note))
      -- one line per game: its store id and what the plugin could make of it (never a name or a path)
      for _, g in ipairs(games) do
        local kind = (g.launch and g.launch.launch_options and g.launch.launch_options:find("://", 1, true)) and "uri" or (g.launch and "exe" or "none")
        local extra = ""
        if id == "gog" then extra = " client-id-in-info=" .. tostring(g.clientId ~= nil)
        elseif id == "battlenet" then extra = " product-code=" .. tostring(g.code ~= nil)
        elseif id == "ea" then extra = string.format(" via=%s resolve=%s xml=%s", tostring(g.via or "unknown"), tostring(g.resolve or "none"), tostring(g.has_xml == true))
        end
        logger:info(string.format("[store:%s] game %s launch=%s folder=%s%s", id, tostring(g.key), kind, tostring(g.root ~= nil and g.root ~= ""), extra))
      end
      if id == "gog" and av.data then
        local t = A.gog.db_tables()
        logger:info("[store:gog] galaxy-db tables=" .. (t and table.concat(t, ",") or "unreadable"))
      end
    end
  end
  return games, read_ok
end

return M
