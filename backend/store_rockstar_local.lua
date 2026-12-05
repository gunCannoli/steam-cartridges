--- Rockstar Games Launcher copies (ADR-0110, store-library plan § 3.4, § 4.4). Local data, plus Rockstar's public
--- title_metadata.json read once a day as data (never copied into the repo). EXPERIMENTAL until a tester's log confirms it.
---
---   titles()     the manifest's titles (cached a day in the data folder) merged with BUILTIN for the ones it lacks
---   installed()  the titles on this PC: an Uninstall entry naming `-uninstall=<titleId>` (or one of its installshieldGuid
---                keys), else `HKLM\SOFTWARE\WOW6432Node\<installFolderRegKey>` InstallFolder. The folder must exist and must
---                not be inside a Steam library's steamapps (the GTA V Enhanced trap: a key under "Rockstar Games\" with no
---                values while the game is the Steam copy). The launcher's own entry is skipped.
---   match(entry, games)  the Rockstar game a shortcut runs (launcher switches naming its folder or id, or an exe inside it)
---   launch_spec(game, mode)  "launcher" (a): Launcher.exe -launchTitleInFolder "<folder>"; "exe" (b): the game's own exe
---   install_spec(title_id)   Launcher.exe -enableFullMode -install=<titleId> (Galaxy plugin's switch; unverified today)
-- Guardrail 23: the Rockstar Games Launcher exists only on Windows; the lines marked os-ok are its registry keys and paths,
-- and installed() answers `[store:rockstar] available os=false` elsewhere.

local logger = require("logger")
local json = require("json")

local M = {}

M.deps = {
  run = nil,        -- fun(cmd) -> string ; nil = silent_exec.run
  get = nil,        -- fun(url, opts) -> res, err ; nil = net.get
  read = nil,       -- fun(path) -> string|nil ; nil = utils.read_file
  write = nil,      -- fun(path, text) ; nil = utils.write_file
  now = nil,        -- fun() -> seconds ; nil = os.time
  is_dir = nil,     -- fun(path) -> bool ; nil = fs.is_directory
  is_windows = nil, -- boolean ; nil = platform.is_windows()
  uninstall = nil,  -- the uninstall_entries module
  cache_path = nil, -- string ; nil = data_dir.file("rockstar_titles.json")
}

local MANIFEST_URL = "https://gamedownloads-rockstargames-com.akamaized.net/public/title_metadata.json"
local MANIFEST_TTL = 24 * 3600
local REG_TTL = 300
local REG_ROOT = [[HKLM\SOFTWARE\WOW6432Node\Rockstar Games]] -- os-ok

--- Titles Rockstar's manifest lacks (2026-11-16: the 2024+ ones), from Playnite's RockstarLibrary table (MIT).
--- `rdr`'s registry key is not seen on a real PC yet: the Uninstall entry finds it first when it exists.
M.BUILTIN = {
  { titleId = "gta5_gen9", friendlyName = "Grand Theft Auto V Enhanced", regKey = [[Rockstar Games\GTA V Enhanced]], exe = "GTA5_Enhanced_BE.exe", guids = {}, origin = "builtin" }, -- os-ok
  { titleId = "rdr", friendlyName = "Red Dead Redemption", regKey = [[Rockstar Games\Red Dead Redemption]], exe = "RDR.exe", guids = {}, origin = "builtin" }, -- os-ok
}

local function now() return (M.deps.now or os.time)() end
local function run(cmd) return (M.deps.run or require("silent_exec").run)(cmd) or "" end
local function read(p) return (M.deps.read or require("utils").read_file)(p) end
local function write(p, t) return (M.deps.write or require("utils").write_file)(p, t) end
local function is_dir(p)
  if M.deps.is_dir then return M.deps.is_dir(p) end
  local ok, r = pcall(function() return require("fs").is_directory(p) end)
  return ok and r == true
end
local function windows()
  if M.deps.is_windows ~= nil then return M.deps.is_windows end
  return require("platform").is_windows()
end
local function uninstall() return M.deps.uninstall or require("uninstall_entries") end
local function cache_path() return M.deps.cache_path or require("data_dir").file("rockstar_titles.json") end

local function norm(p) return (tostring(p or ""):gsub('"', ""):gsub("/", "\\"):gsub("\\+$", ""):lower()) end -- os-ok

--- title_metadata.json -> titles (pure): { { titleId, friendlyName, regKey, regValue, exe, guids, origin } } and how many
--- were skipped as add-ons (a child id with `parentApp` and no folder of its own) or the launcher itself.
function M.parse_manifest(text)
  local ok, doc = pcall(json.decode, tostring(text or ""))
  if not ok or type(doc) ~= "table" or type(doc.titles) ~= "table" then return nil, "decode" end
  local out, skipped = {}, { addon = 0, launcher = 0 }
  local keys = {}
  for k in pairs(doc.titles) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return (tonumber(a) or 0) < (tonumber(b) or 0) end)
  for _, k in ipairs(keys) do
    local t = doc.titles[k]
    if type(t) == "table" and type(t.titleId) == "string" then
      if t.titleId == "launcher" then skipped.launcher = skipped.launcher + 1
      elseif type(t.installFolderRegKey) ~= "string" or type(t.principalFileName) ~= "string" then skipped.addon = skipped.addon + 1
      else
        local guids = {}
        for _, g in ipairs(type(t.installshieldGuid) == "table" and t.installshieldGuid or {}) do guids[#guids + 1] = tostring(g):upper() end
        out[#out + 1] = {
          titleId = t.titleId, friendlyName = tostring(t.friendlyName or t.titleId),
          regKey = t.installFolderRegKey, regValue = t.installFolderRegValueName or "InstallFolder",
          exe = t.principalFileName, guids = guids, origin = "manifest",
        }
      end
    end
  end
  return out, skipped
end

--- The manifest's titles plus BUILTIN rows for the ids it lacks. Network at most once a day; offline: the cache, else BUILTIN.
local titles_cache = nil
function M.titles()
  if titles_cache then return titles_cache end
  local list, via
  local cached = read(cache_path())
  local cdoc = cached and select(2, pcall(json.decode, cached)) or nil
  if type(cdoc) == "table" and type(cdoc.at) == "number" and now() - cdoc.at < MANIFEST_TTL and type(cdoc.text) == "string" then
    list = M.parse_manifest(cdoc.text); via = "cache"
  end
  if not list then
    local res = (M.deps.get or require("net").get)(MANIFEST_URL, { source = "rockstar-manifest", timeout = 15 })
    if res and tonumber(res.status) == 200 and type(res.body) == "string" then
      list = M.parse_manifest(res.body)
      if list then
        via = "network"
        pcall(write, cache_path(), json.encode({ at = now(), text = res.body }))
      end
    end
  end
  if not list and type(cdoc) == "table" and type(cdoc.text) == "string" then list = M.parse_manifest(cdoc.text); via = "stale-cache" end
  list = list or {}
  via = via or "builtin-only"
  local have = {}
  for _, t in ipairs(list) do have[t.titleId] = true end
  local added = 0
  for _, b in ipairs(M.BUILTIN) do
    if not have[b.titleId] then list[#list + 1] = b; added = added + 1 end
  end
  logger:info(string.format("[store:rockstar] titles read ok=%s via=%s entries=%d builtin=%d format=json", tostring(via ~= "builtin-only"), via, #list, added))
  titles_cache = list
  return list
end

--- `reg query "HKLM\...\Rockstar Games" /s` -> { [subkey lower] = { [value] = data } } (pure).
function M.parse_reg(output)
  local out, cur = {}, nil
  for line in (tostring(output or "") .. "\n"):gmatch("(.-)\r?\n") do
    if line:match("^HKEY_") then
      local sub = line:match("\\[Rr][Oo][Cc][Kk][Ss][Tt][Aa][Rr] [Gg][Aa][Mm][Ee][Ss]\\(.+)$")
      if sub then
        cur = {}
        out["rockstar games\\" .. sub:lower()] = cur -- os-ok
      else
        cur = nil
      end
    elseif cur then
      local name, data = line:match("^%s%s%s%s(.-)%s%s%s%sREG_%u[%u_]*%s%s%s%s(.*)$")
      if name then cur[name] = data end
    end
  end
  return out
end

local reg_cache, reg_at = nil, 0
local function reg_keys()
  if reg_cache and now() - reg_at < REG_TTL then return reg_cache end
  reg_cache, reg_at = M.parse_reg(run('reg query "' .. REG_ROOT .. '" /s')), now()
  return reg_cache
end

function M._reset() titles_cache, reg_cache, reg_at = nil, nil, 0 end

--- The launcher's exe ("<folder>\Launcher.exe" in quotes), or nil.
function M.launcher_exe()
  local k = reg_keys()["rockstar games\\launcher"] -- os-ok
  local dir = k and k.InstallFolder
  if not dir or dir == "" then return nil end
  return '"' .. tostring(dir):gsub("[\\/]+$", "") .. '\\Launcher.exe"' -- os-ok
end

--- A Steam copy, never a Rockstar one: the folder is inside a Steam library (pure).
function M.is_steam_folder(folder)
  return norm(folder):find("\\steamapps\\", 1, true) ~= nil -- os-ok
end

--- The Rockstar titles installed on this PC: { { titleId, title, root, exe, via, origin } } and the skip counts.
function M.installed()
  if not windows() then
    logger:info("[store:rockstar] available os=false")
    return {}, {}
  end
  -- no launcher, no Rockstar game: Rockstar's manifest is never fetched for a PC without its launcher
  if not M.launcher_exe() then return {}, { ["no-launcher"] = 1 } end
  local titles = M.titles()
  local by_id, guid_of = {}, {}
  for _, t in ipairs(titles) do
    by_id[t.titleId:lower()] = t
    for _, g in ipairs(t.guids or {}) do guid_of[g] = t end
  end
  local found, skipped = {}, { ["steam-copy"] = 0, ["folder-missing"] = 0, ["unknown-title"] = 0 }
  local seen = {}
  local function take(t, folder, via)
    if seen[t.titleId] then return end
    if not folder or folder == "" then return end
    if M.is_steam_folder(folder) then skipped["steam-copy"] = skipped["steam-copy"] + 1; seen[t.titleId] = true; return end
    if not is_dir(folder) then skipped["folder-missing"] = skipped["folder-missing"] + 1; seen[t.titleId] = true; return end
    seen[t.titleId] = true
    found[#found + 1] = { titleId = t.titleId, title = t.friendlyName, root = tostring(folder):gsub("[\\/]+$", ""), exe = t.exe, via = via, origin = t.origin }
  end
  -- 1. the Uninstall list: `-uninstall=<titleId>` (Launcher.exe or uninstall.exe), or an installshield guid key
  for _, m in ipairs(uninstall().matching("UninstallString", "%-uninstall=([%w_]+)")) do
    local id = m.captures[1]
    if id ~= "launcher" then
      local t = by_id[id]
      if t then take(t, m.entry.values.InstallLocation, "uninstall")
      else skipped["unknown-title"] = skipped["unknown-title"] + 1 end
    end
  end
  for _, e in ipairs(uninstall().entries()) do
    local g = tostring(e.key or ""):upper():match("^{?([%x%-]+)}?$")
    local t = g and guid_of[g]
    if t then take(t, e.values.InstallLocation, "uninstall-guid") end
  end
  -- 2. the title's own InstallFolder value
  local keys = reg_keys()
  for _, t in ipairs(titles) do
    if not seen[t.titleId] then
      local k = keys[tostring(t.regKey):lower()]
      take(t, k and k[t.regValue or "InstallFolder"], "registry")
    end
  end
  return found, skipped
end

--- The Rockstar game a shortcut runs (pure over `games`): "launcher-switch" (-launchTitleInFolder / -install= /
--- -uninstall=) or "folder" (its exe inside the game's folder). Returns the game and how it matched, or nil.
function M.match(entry, games)
  if type(entry) ~= "table" then return nil end
  local opts = tostring(entry.launch_options or "")
  local folder = opts:match('%-launchTitleInFolder%s+"([^"]+)"') or opts:match("%-launchTitleInFolder%s+(%S+)")
  local id = opts:match("%-install=([%w_]+)") or opts:match("%-uninstall=([%w_]+)")
  for _, g in ipairs(games or {}) do
    if folder and norm(folder) == norm(g.root) then return g, "launcher-switch" end
    if id and id:lower() == g.titleId:lower() then return g, "launcher-switch" end
  end
  local exe = norm(entry.exe)
  if exe == "" then return nil end
  for _, g in ipairs(games or {}) do
    local root = norm(g.root)
    if root ~= "" and exe:sub(1, #root + 1) == root .. "\\" then return g, "folder" end -- os-ok
  end
  return nil
end

--- How Play starts the game (§ 4.4 item 4): "launcher" (a, the default) or "exe" (b). nil without what it needs.
function M.launch_spec(game, mode)
  if not game or not game.root or game.root == "" then return nil end
  if mode == "exe" and game.exe and game.exe ~= "" then
    return { exe = '"' .. game.root .. "\\" .. tostring(game.exe):gsub("/", "\\") .. '"', start_dir = '"' .. game.root .. '\\"', launch_options = "", spec = "b" } -- os-ok
  end
  local launcher = M.launcher_exe()
  if not launcher then return nil end
  return { exe = launcher, start_dir = "", launch_options = '-launchTitleInFolder "' .. game.root .. '"', spec = "a" }
end

--- PLACEHOLDER (store-library plan phase 12; phase 10's verdict: Social Club achievements are not feasible now). Logs what a
--- future route could use, as yes/no only: Social Club's profile folder and the launcher's log folder in the user's Documents
--- (found through Windows' own "Personal" shell folder, so a redirected Documents counts). Never reads their content: the
--- launcher log prints the Social Club user name.
function M.achievements_probe(installed_count)
  if not windows() then return nil end
  local reg = M.deps.reg or require("reg_read")
  local shell = reg.query([[HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders]])[""] or {} -- os-ok
  local docs = shell.Personal
  if type(docs) == "string" then
    docs = docs:gsub("%%(%w+)%%", function(n) return require("platform").getenv(n) or ("%" .. n .. "%") end)
  end
  local function has(...) return type(docs) == "string" and is_dir(require("platform").join(docs, ...)) or false end
  local r = { documents = type(docs) == "string", socialclub_profiles = has("Rockstar Games", "Social Club", "Profiles"), launcher_logs = has("Rockstar Games", "Launcher") }
  logger:info(string.format("[store:rockstar] achievements placeholder documents=%s socialclub-profiles=%s launcher-logs=%s titles-installed=%d (not built: Social Club needs a browser session)",
    tostring(r.documents), tostring(r.socialclub_profiles), tostring(r.launcher_logs), tonumber(installed_count) or 0))
  return r
end

--- Install / uninstall through the launcher (Galaxy plugin's switches; whether today's launcher still takes them is the first
--- tester log's question). { exe, args } or nil.
function M.install_spec(title_id, uninstall_too)
  local launcher = M.launcher_exe()
  if not launcher or type(title_id) ~= "string" or not title_id:match("^[%w_]+$") then return nil end
  return { exe = launcher, args = "-enableFullMode -" .. (uninstall_too and "uninstall" or "install") .. "=" .. title_id }
end

return M
