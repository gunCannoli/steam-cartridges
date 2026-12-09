--- steam-cartridges - Is the shortcut's emulator set to write its RetroAchievements unlocks to a log file? (ADR-0133)
---
--- The observer reads unlocks from emulator logs as they happen; the RetroAchievements profile check covers the rest
--- a few minutes later. This reads each emulator's own settings, checked against its source code (2026-12-08):
---
---   retroarch  retroarch.cfg  log_to_file = "true", log_verbosity = "true", frontend_log_level <= 1 (Info, the default)
---   dolphin    Logger.ini     [Options] WriteToFile = True and Verbosity >= 4 (Info; default 1), [Logs] RetroAchievements = True.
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

local function candidates(exe_dir, portable_rels, windows_rels, linux_rels)
  local plat = require("platform")
  local out = {}
  if exe_dir and #exe_dir > 0 then
    for _, rel in ipairs(portable_rels) do out[#out + 1] = exe_dir .. rel end
  end
  if plat.is_windows() then
    for _, rel in ipairs(windows_rels) do out[#out + 1] = rel end
  else
    for _, p in ipairs(plat.locate(linux_rels, function() return false end) or {}) do out[#out + 1] = p end
  end
  return out
end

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
  local prof = env("USERPROFILE")
  local docs = #prof > 0 and (prof .. "/Documents") or ""
  local onedrive_docs = #prof > 0 and (prof .. "/OneDrive/Documents") or ""
  if emulator == "dolphin" then
    local win = {}
    if #docs > 0 then win[#win + 1] = docs .. "/Dolphin Emulator/Config/Logger.ini" end
    if #onedrive_docs > 0 then win[#win + 1] = onedrive_docs .. "/Dolphin Emulator/Config/Logger.ini" end
    local appdata = env("APPDATA")
    if #appdata > 0 then win[#win + 1] = appdata .. "/Dolphin Emulator/Config/Logger.ini" end
    return candidates(exe_dir, { "/User/Config/Logger.ini" }, win, { "dolphin-emu/Logger.ini" })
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
    return M.dolphin_state(first_existing(M.settings_paths("dolphin", exe_dir)))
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
      return "Live log off (" .. missing .. "). In Dolphin: View > Show Log Configuration > enable Write to File, Verbosity = Info, and RetroAchievements."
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
