--- EA app (and Origin leftovers): a PLACEHOLDER (store-library plan phase 12). No reference documents where the EA app keeps
--- its installed games (Playnite has no EA library; PlayniteAchievements takes EA games from it), and EA's achievements need
--- a cookie login a Steam browser view cannot read. So nothing here adds a shortcut or fetches anything: it looks at every
--- place an EA game is known to leave a trace, and logs what it found (counts and yes/no only), so the first EA user's log
--- says which route to build. Windows only (EA's app is a Windows program).
---
--- Places looked at (from Origin / EA app installs as commonly seen; each one is a question the log answers):
---   app      HKLM\SOFTWARE\Electronic Arts\EA Desktop (InstallLocation / ClientPath); Origin: HKLM\SOFTWARE\WOW6432Node\Origin
---   data     %ProgramData%\EA Desktop, %LOCALAPPDATA%\Electronic Arts\EA Desktop, %ProgramData%\Origin\LocalContent
---   games    Uninstall entries published by Electronic Arts, or whose uninstaller is EA's / Origin's; a game folder's
---            __Installer\installerdata.xml (its content ids: how Origin-era tools matched games)
---   keys     HKLM\SOFTWARE\WOW6432Node\EA Games\* and \Electronic Arts\* game keys (Install Dir)
-- Guardrail 23: the lines marked os-ok are Windows registry keys; off Windows this answers available os=false.

local logger = require("logger")

local M = {}

M.deps = {
  reg = nil,        -- the reg_read module
  uninstall = nil,  -- the uninstall_entries module
  exists = nil,     -- fun(path) -> bool
  read = nil,       -- fun(path) -> string|nil
  getenv = nil,     -- fun(name) -> string|nil ; nil = platform.getenv
  is_windows = nil,
}

local KEY_APP = [[HKLM\SOFTWARE\Electronic Arts\EA Desktop]] -- os-ok
local KEY_ORIGIN = [[HKLM\SOFTWARE\WOW6432Node\Origin]] -- os-ok
local KEY_EA_GAMES = [[HKLM\SOFTWARE\WOW6432Node\EA Games]] -- os-ok
local KEY_EA = [[HKLM\SOFTWARE\WOW6432Node\Electronic Arts]] -- os-ok

local function platform() return require("platform") end
local function windows()
  if M.deps.is_windows ~= nil then return M.deps.is_windows end
  return platform().is_windows()
end
local function env(n) return (M.deps.getenv or platform().getenv)(n) end
local function join(...) return platform().join(...) end
local function reg() return M.deps.reg or require("reg_read") end
local function uninstall() return M.deps.uninstall or require("uninstall_entries") end
local function read(p) return (M.deps.read or require("utils").read_file)(p) end
local function exists(p)
  if M.deps.exists then return M.deps.exists(p) end
  local f = io.open(p, "rb")
  if f then f:close() return true end
  local ok, d = pcall(function() return require("fs").is_directory(p) end)
  return ok and d == true
end

--- installerdata.xml -> its content ids and whether it names an exe (pure; Origin-era layout: <contentIDs><contentID>).
function M.parse_installerdata(xml)
  local s = tostring(xml or "")
  local ids = {}
  for id in s:gmatch("<contentID>%s*([^<%s]+)%s*</contentID>") do ids[#ids + 1] = id end
  local has_exe = s:find("<filePath>", 1, true) ~= nil or s:find("%.exe") ~= nil
  return { ids = ids, has_exe = has_exe, xml = s:find("<", 1, true) ~= nil }
end

local function unxml(s)
  return (tostring(s or ""):gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", '"'):gsub("&apos;", "'"):gsub("&amp;", "&"))
end

--- installerdata.xml -> { title, launchers = { { path, args } } } (pure). Origin-era layout, as PlayniteAchievements' and
--- Origin-era tools describe it: <gameTitles><gameTitle locale="en_US">, <runtime><launcher><filePath> holding either a
--- plain path or "[HKEY_...\Key\Value]rest.exe" (the Value of that key, then the rest), and <parameters>.
function M.parse_launchers(xml)
  local s = tostring(xml or "")
  local title = s:match("<gameTitle[^>]*>%s*([^<]-)%s*</gameTitle>")
  local launchers = {}
  for block in s:gmatch("<launcher>(.-)</launcher>") do
    local p = block:match("<filePath>%s*([^<]-)%s*</filePath>")
    if p and p ~= "" then
      launchers[#launchers + 1] = { path = unxml(p), args = unxml(block:match("<parameters>%s*([^<]-)%s*</parameters>") or "") }
    end
  end
  return { title = title and unxml(title) or nil, launchers = launchers }
end

--- An Uninstall entry that is an EA game (pure): published by Electronic Arts, or uninstalled by EA's app / Origin.
function M.is_ea_entry(e)
  if type(e) ~= "table" or type(e.values) ~= "table" then return false end
  if e.key == "EA Desktop" or e.key == "Origin" or tostring(e.values.DisplayName or "") == "EA app" then return false end
  local pub = tostring(e.values.Publisher or ""):lower()
  local us = tostring(e.values.UninstallString or ""):lower()
  return pub:find("electronic arts", 1, true) ~= nil or us:find("eainstaller", 1, true) ~= nil
    or us:find("eadesktop", 1, true) ~= nil or us:find("origin", 1, true) ~= nil and us:find("cleanup", 1, true) ~= nil
end

--- Everything the placeholder can see, as counts and booleans (never a name or a path).
function M.probe()
  if not windows() then return { os = false } end
  local r = { os = true }
  local app = reg().query(KEY_APP)[""] or {}
  r.app_key = next(app) ~= nil
  r.app_exe_value = app.ClientPath ~= nil or app.InstallLocation ~= nil
  r.origin_key = next(reg().query(KEY_ORIGIN)[""] or {}) ~= nil
  local pd, la = env("ProgramData"), env("LOCALAPPDATA")
  r.programdata_ea = pd and exists(join(pd, "EA Desktop")) or false
  r.localappdata_ea = la and exists(join(la, "Electronic Arts", "EA Desktop")) or false
  r.origin_localcontent = pd and exists(join(pd, "Origin", "LocalContent")) or false
  local ea_keys = 0
  for rel, values in pairs(reg().query(KEY_EA_GAMES)) do
    if rel ~= "" and not rel:find("\\", 1, true) and (values["Install Dir"] or values.InstallDir) then ea_keys = ea_keys + 1 end -- os-ok
  end
  for rel, values in pairs(reg().query(KEY_EA)) do
    if rel ~= "" and not rel:find("\\", 1, true) and rel ~= "ea desktop" and (values["Install Dir"] or values.InstallDir) then ea_keys = ea_keys + 1 end -- os-ok
  end
  r.game_keys = ea_keys
  local entries, with_folder, with_installer, ids, exe = 0, 0, 0, 0, 0
  for _, e in ipairs(uninstall().entries()) do
    if M.is_ea_entry(e) then
      entries = entries + 1
      local root = e.values.InstallLocation
      if root and root ~= "" and exists(root) then
        with_folder = with_folder + 1
        local xml = read(join(root, "__Installer", "installerdata.xml"))
        if xml then
          with_installer = with_installer + 1
          local p = M.parse_installerdata(xml)
          ids = ids + #p.ids
          if p.has_exe then exe = exe + 1 end
        end
      end
    end
  end
  r.uninstall_entries, r.with_folder, r.with_installerdata, r.content_ids, r.installerdata_with_exe = entries, with_folder, with_installer, ids, exe
  return r
end

local said = false
function M._reset() said = false end

--- The placeholder's lines, once per session. Returns the probe (for the diagnostics report).
function M.scan()
  local ok, r = pcall(M.probe)
  r = ok and r or { os = windows(), error = true }
  if not said then
    said = true
    if not r.os then
      logger:info("[store:ea] available os=false")
    else
      logger:info(string.format("[store:ea] placeholder app-key=%s app-exe-value=%s origin-key=%s programdata=%s localappdata=%s origin-localcontent=%s",
        tostring(r.app_key), tostring(r.app_exe_value), tostring(r.origin_key), tostring(r.programdata_ea), tostring(r.localappdata_ea), tostring(r.origin_localcontent)))
      logger:info(string.format("[store:ea] placeholder games: uninstall-entries=%d with-folder=%d installerdata=%d content-ids=%d installerdata-exe=%d registry-game-keys=%d read-ok=%s",
        r.uninstall_entries or 0, r.with_folder or 0, r.with_installerdata or 0, r.content_ids or 0, r.installerdata_with_exe or 0, r.game_keys or 0, tostring(ok)))
      logger:info("[store:ea] placeholder: no shortcut added, no achievements (not built; this log tells us how EA games can be found)")
    end
  end
  return r
end

return M
