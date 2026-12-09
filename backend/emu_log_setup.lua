--- steam-cartridges - Is the shortcut's emulator set to write its RetroAchievements unlocks to a log file? (ADR-0133)
---
--- The observer reads unlocks from emulator logs as they happen; the RetroAchievements profile check covers the rest
--- a few minutes later. This reads each emulator's own settings, checked against its source code (2026-12-08):
---
---   retroarch  retroarch.cfg  log_to_file = "true", log_verbosity = "true", frontend_log_level <= 1 (Info, the default)
---   dolphin    Logger.ini     [Options] WriteToFile = True and Verbosity >= 4 (Info; default 1), [Logs] RetroAchievements = True;
---              the file is the one Dolphin itself picks (dolphin_config: portable.txt, registry, Documents, AppData).
---              Release builds keep Info lines; rc_client's "Awarding achievement N: title" is logged at Info.
---   ppsspp     ppsspp.ini     [General] FileLogging = True (Developer tools > Log to file), [Log] AchievementsLevel >= 4
---              (unset reads as errors only). The file is PSP/SYSTEM/DUMP/log.txt in the memstick folder.
---   flycast    none: release builds compile out Info lines (MAX_LOGLEVEL is Warning), so "RA: Achievement ... unlocked"
---              never reaches flycast.log; only the profile check sees its unlocks.
---
--- state(emulator, exe_dir) returns one short token for the log line, never a path:
---   "on", "off(<what is missing>)", "no-config", "no-unlock-line", "n/a".

local M = {}

local function read(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

--- An INI file as { [section_lower] = { [key_lower] = value } }; keys before any section go under "".
function M.parse_ini(text)
  local out, cur = { [""] = {} }, ""
  for line in tostring(text or ""):gmatch("[^\r\n]+") do
    local sec = line:match("^%s*%[([^%]]+)%]")
    if sec then
      cur = sec:lower()
      out[cur] = out[cur] or {}
    else
      local k, v = line:match("^%s*([^=;#]-)%s*=%s*(.-)%s*$")
      if k and #k > 0 then out[cur][k:lower()] = v end
    end
  end
  return out
end

local function truthy(v) return v ~= nil and tostring(v):lower() == "true" end

local function first_existing(paths)
  for _, p in ipairs(paths) do
    local text = read(p)
    if text then return text end
  end
  return nil
end

local function env(name) return require("platform").getenv(name) or "" end

--- Where PPSSPP keeps its memstick folder (portable next to the exe, custom path in installed.txt, Documents/OneDrive, AppData).
local function ppsspp_memstick_dirs(exe_dir)
  local plat = require("platform")
  local out, seen = {}, {}
  local function add(d)
    if type(d) ~= "string" or #d == 0 then return end
    local norm = d:gsub("\\", "/"):gsub("/+$", "")
    local key = plat.is_windows() and norm:lower() or norm
    if #norm > 0 and not seen[key] then
      seen[key] = true
      out[#out + 1] = norm
    end
  end
  if exe_dir and #exe_dir > 0 then
    local installed = read(exe_dir .. "/installed.txt")
    if installed then
      local custom = installed:match("^%s*(.-)%s*$")
      if custom and #custom > 0 then add(custom) end
    end
    add(exe_dir .. "/memstick")
    add(exe_dir)
  end
  if plat.is_windows() then
    local prof = env("USERPROFILE")
    if #prof > 0 then
      add(prof .. "/Documents/PPSSPP")
      add(prof .. "/OneDrive/Documents/PPSSPP")
    end
    local appdata = env("APPDATA")
    if #appdata > 0 then add(appdata .. "/PPSSPP") end
  end
  return out
end

--- Where each emulator keeps the settings file read here (portable install first).
function M.settings_paths(emulator, exe_dir)
  if emulator == "dolphin" or emulator == "primehack" then
    local path = M.dolphin_config(exe_dir)
    return path and { path } or {}
  elseif emulator == "ppsspp" then
    local plat = require("platform")
    local out = {}
    for _, dir in ipairs(ppsspp_memstick_dirs(exe_dir)) do out[#out + 1] = dir .. "/PSP/SYSTEM/ppsspp.ini" end
    if not plat.is_windows() then
      for _, p in ipairs(plat.locate({ "ppsspp/PSP/SYSTEM/ppsspp.ini" }, function() return false end) or {}) do
        out[#out + 1] = p
      end
    end
    return out
  end
  return {}
end

--- PPSSPP's own log file (Developer tools > Log to file): PSP/SYSTEM/DUMP/log.txt in its memstick folder.
function M.ppsspp_log_paths(exe_dir)
  local plat = require("platform")
  local out = {}
  for _, dir in ipairs(ppsspp_memstick_dirs(exe_dir)) do out[#out + 1] = dir .. "/PSP/SYSTEM/DUMP/log.txt" end
  if not plat.is_windows() then
    for _, p in ipairs(plat.locate({ "ppsspp/PSP/SYSTEM/DUMP/log.txt" }, function() return false end) or {}) do
      out[#out + 1] = p
    end
  end
  return out
end

--- Injectable for tests: file / folder tests and Dolphin's registry values (nil = the real ones).
M.deps = {
  is_file = nil, -- fun(path) -> boolean
  is_dir = nil,  -- fun(path) -> boolean
  reg = nil,     -- fun() -> { LocalUserConfig = "0x1", UserConfigPath = "<dir>" } (HKCU\Software\Dolphin Emulator)
}

local function is_file(p)
  if M.deps.is_file then return M.deps.is_file(p) end
  local f = io.open(p, "rb")
  if f then f:close() return true end
  return false
end

local function is_dir(p)
  if M.deps.is_dir then return M.deps.is_dir(p) end
  local ok_fs, fs = pcall(require, "fs")
  if not ok_fs or type(fs) ~= "table" or type(fs.is_directory) ~= "function" then return false end
  local ok, res = pcall(fs.is_directory, p)
  return ok and res == true
end

local function dolphin_reg()
  if M.deps.reg then return M.deps.reg() or {} end
  local ok, keys = pcall(function() return require("reg_read").query("HKCU\\Software\\Dolphin Emulator") end) -- os-ok: Dolphin's own key, Windows only
  return ok and type(keys) == "table" and keys[""] or {}
end

local function strip(d) return (tostring(d or ""):gsub("\\", "/"):gsub("/+$", "")) end

--- The Logger.ini Dolphin itself reads, and where that came from (a token for the log, never a path), following
--- UICommon::SetUserDirectory (dolphin-emu master, read 2026-12-09). Windows: portable.txt or the registry's LocalUserConfig ->
--- <exe>/User; the registry's UserConfigPath; Documents/Dolphin Emulator when that folder exists; %APPDATA%/Dolphin Emulator;
--- else <exe>/User. Linux: portable.txt -> <exe>/User; $DOLPHIN_EMU_USERPATH; ~/.dolphin-emu; else XDG config/dolphin-emu.
--- Returns path, source ("portable", "registry", "documents", "appdata", "exe-default", "env", "home-dir", "xdg", "none").
function M.dolphin_config(exe_dir)
  local plat = require("platform")
  local exe = strip(exe_dir)
  local portable = #exe > 0 and is_file(exe .. "/portable.txt")
  if plat.is_windows() then
    if portable then return exe .. "/User/Config/Logger.ini", "portable" end
    local reg = dolphin_reg()
    local local_flag = tonumber(reg.LocalUserConfig or "") or 0
    if local_flag ~= 0 and #exe > 0 then return exe .. "/User/Config/Logger.ini", "portable" end
    local custom = strip(reg.UserConfigPath)
    if #custom > 0 then return custom .. "/Config/Logger.ini", "registry" end
    local prof = strip(env("USERPROFILE"))
    if #prof > 0 then
      for _, docs in ipairs({ prof .. "/Documents", prof .. "/OneDrive/Documents" }) do
        if is_dir(docs .. "/Dolphin Emulator") then return docs .. "/Dolphin Emulator/Config/Logger.ini", "documents" end
      end
    end
    local appdata = strip(env("APPDATA"))
    if #appdata > 0 then return appdata .. "/Dolphin Emulator/Config/Logger.ini", "appdata" end
    if #exe > 0 then return exe .. "/User/Config/Logger.ini", "exe-default" end
    return nil, "none"
  end
  if portable then return exe .. "/User/Config/Logger.ini", "portable" end
  local userpath = strip(env("DOLPHIN_EMU_USERPATH"))
  if #userpath > 0 then return userpath .. "/Config/Logger.ini", "env" end
  local home = strip(plat.home())
  if #home > 0 and not plat.is_flatpak() and is_dir(home .. "/.dolphin-emu") then
    return home .. "/.dolphin-emu/Config/Logger.ini", "home-dir"
  end
  local found = plat.locate({ "dolphin-emu/Logger.ini" }, function() return false end) or {}
  if found[1] then return found[1], "xdg" end
  return nil, "none"
end

--- Where the settings of `emulator` came from, for the setup log line (Dolphin only; nil for the others).
function M.config_source(emulator, exe_dir)
  if emulator == "dolphin" or emulator == "primehack" then
    local _, source = M.dolphin_config(exe_dir)
    return source
  end
  return nil
end

--- From the settings text: the token for the log line.
function M.dolphin_state(text)
  if not text then return "no-config" end
  local ini = M.parse_ini(text)
  local opts, logs = ini["options"] or {}, ini["logs"] or {}
  local missing = {}
  if not truthy(opts["writetofile"]) then missing[#missing + 1] = "WriteToFile" end
  if (tonumber(opts["verbosity"]) or 1) < 4 then missing[#missing + 1] = "Verbosity<Info" end
  if not truthy(logs["retroachievements"]) then missing[#missing + 1] = "RetroAchievements-log-type" end
  return #missing == 0 and "on" or ("off(" .. table.concat(missing, ",") .. ")")
end

function M.ppsspp_state(text)
  if not text then return "no-config" end
  local ini = M.parse_ini(text)
  local general, log = ini["general"] or {}, ini["log"] or {}
  local missing = {}
  if not truthy(general["filelogging"]) then missing[#missing + 1] = "Log-to-file" end
  if log["achievementsenabled"] ~= nil and not truthy(log["achievementsenabled"]) then missing[#missing + 1] = "Achievements-channel" end
  if (tonumber(log["achievementslevel"]) or 2) < 4 then missing[#missing + 1] = "Achievements-level<Info" end
  return #missing == 0 and "on" or ("off(" .. table.concat(missing, ",") .. ")")
end

--- RetroArch: RARCH_LOG returns early unless log_verbosity is on and frontend_log_level <= 1 (Info, the default), and
--- writes to a file only with log_to_file (verbosity.c, 2026-12-08).
function M.retroarch_state(conf)
  local missing = {}
  if conf.log_to_file ~= true then missing[#missing + 1] = "log_to_file" end
  if conf.log_verbosity ~= true then missing[#missing + 1] = "log_verbosity" end
  if (tonumber(conf.frontend_log_level) or 1) > 1 then missing[#missing + 1] = "frontend_log_level>Info" end
  return #missing == 0 and "on" or ("off(" .. table.concat(missing, ",") .. ")")
end

--- One token: is `emulator` (a name from steam_store_emulators.emulator_name) set to log its unlocks?
function M.state(emulator, exe_dir)
  if emulator == "retroarch" then
    local ok, conf = pcall(function() return require("retroachievements").get_retroarch_config(exe_dir) end)
    if not ok or type(conf) ~= "table" then return "no-config" end
    return M.retroarch_state(conf)
  elseif emulator == "dolphin" or emulator == "primehack" then
    local path = M.dolphin_config(exe_dir)
    return M.dolphin_state(path and read(path) or nil)
  elseif emulator == "ppsspp" then
    return M.ppsspp_state(first_existing(M.settings_paths("ppsspp", exe_dir)))
  elseif emulator == "flycast" then
    return "no-unlock-line"
  end
  return "n/a"
end

--- Short user-facing hint explaining how unlocks arrive for this emulator, or nil when nothing needs action.
function M.hint(emulator, state)
  if state == "on" then return "Live log active (instant unlocks)." end
  if emulator == "flycast" or state == "no-unlock-line" then
    return "Release builds don't log unlocks; checked via RetroAchievements profile while playing."
  end
  if type(state) == "string" and state:sub(1, 4) == "off(" then
    local missing = state:sub(5, -2)
    if emulator == "dolphin" or emulator == "primehack" then
      return "Live log off (" .. missing .. "). In Dolphin: View > Show Log Configuration > enable Write to File, set Verbosity to Info, and tick Achievements (RetroAchievements) under Log Types."
    elseif emulator == "ppsspp" then
      return "Live log off (" .. missing .. "). In PPSSPP: Settings > Tools > Developer tools > enable Log to file and set Achievements log level to Info."
    elseif emulator == "retroarch" then
      return "Live log off (" .. missing .. "). In RetroArch: Settings > Logging > enable Logging Verbosity and Log to File."
    end
  elseif state == "no-config" then
    if emulator == "dolphin" or emulator == "primehack" then
      return "Logger.ini not found; unlocks use the RetroAchievements profile check."
    elseif emulator == "ppsspp" then
      return "ppsspp.ini not found; unlocks use the RetroAchievements profile check."
    end
  end
  return nil
end

return M
