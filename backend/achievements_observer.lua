--- steam-cartridges - In-game achievement observer (Phase 5).
---
--- Detects unlocks out-of-process from console emulators: their logs (RetroArch, DuckStation, PCSX2,
--- Dolphin, PPSSPP, RPCS3, shadPS4), RPCS3 / shadPS4 trophy files and native ports' unlock files
--- (native_ports.lua, ADR-0072). Steam API emulator saves and
--- PC-game engine logs belong to the steam-cartridges-local extension (ADR-0063).
---
--- Matches observed tokens against the mirrored Steam schema (achievements_store)
--- and registers new unlocks without requiring third-party storefront APIs or DLL injection.

local json   = require("json")
local logger = require("logger")
local store  = require("achievements_store")

local M = {}

local files  = require("achievement_files")

local watch_begin, watch_end -- the session sensor, below
local xenia_paths              -- [s_appid] = the game's .gpd copies this session (set below)

--- How far each log has been read (byte offset by path), kept on disk so a Steam restart does
--- not read a whole log again and bring back unlocks a reset cleared (ADR-0054). Loaded on first
--- use; written only when it changed. M._offsets_path overrides the file (tests).
local log_offsets = nil
local offsets_dirty = false
M._offsets_path = nil

local function offsets_path()
  return M._offsets_path or require("data_dir").file("log_offsets.json")
end

local function load_offsets()
  if log_offsets then return end
  log_offsets = {}
  local f = io.open(offsets_path(), "rb")
  if not f then return end
  local ok, data = pcall(json.decode, f:read("*a") or "")
  f:close()
  if ok and type(data) == "table" then
    for k, v in pairs(data) do
      if type(k) == "string" and tonumber(v) then log_offsets[k] = tonumber(v) end
    end
  end
end

local function save_offsets()
  if not offsets_dirty then return end
  offsets_dirty = false
  local f = io.open(offsets_path(), "wb")
  if not f then return end
  f:write(json.encode(log_offsets or {}))
  f:close()
end

--- Tests: forget the offsets held in memory.
function M._reset_offsets() log_offsets, offsets_dirty = nil, false end
function M._offset_keys() load_offsets(); local k = {} for p in pairs(log_offsets) do k[#k + 1] = p end table.sort(k) return k end

--- Shortcuts whose sources were asked this session because no schema was stored (ADR-0060): a poll runs every 2 s,
--- and asking the sources (RetroAchievements: a ROM hash and network) on each one held the backend for every other call.
local resolved_once = {}
function M._reset_resolved() resolved_once = {} end

local function normalize(s)
  return tostring(s or ""):lower():gsub("[^%w]", "")
end

local function read_file(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local content = f:read("*a")
  f:close()
  return content
end

local function file_exists(path)
  local f = io.open(path, "rb")
  if f then
    f:close()
    return true
  end
  return false
end

--- Tails an engine log file incrementally from the last known byte offset.
function M.scan_log_for_unlocks(filepath)
  local f = io.open(filepath, "rb")
  if not f then return {} end

  load_offsets()
  local current_size = f:seek("end")
  local last_offset = log_offsets[filepath] or 0

  if current_size < last_offset then
    -- File was truncated or rotated
    last_offset = 0
  end

  f:seek("set", last_offset)
  local new_bytes = f:read("*a")
  local read_to = f:seek()
  if log_offsets[filepath] ~= read_to then
    log_offsets[filepath] = read_to
    offsets_dirty = true
  end
  f:close()

  if not new_bytes or #new_bytes == 0 then
    return {}
  end

  local detected = {}
  for line in new_bytes:gmatch("[^\r\n]+") do
    -- Achievement trigger patterns of console emulators: RetroArch / DuckStation / PCSX2 / Dolphin / PPSSPP / RPCS3 / shadPS4
    -- rcheevos' client (RetroArch 1.17+): "Awarding achievement 4615: <title>", then "Achievement 4615 awarded, new score: 7"
    -- The tag may carry a colon ("[RCHEEVOS]: "): builds differ.
    local ach = line:match("%[RCHEEVOS%]:?%s*Awarding achievement%s*(%d+)")
             or line:match("%[RCHEEVOS%]:?%s*Achievement%s*(%d+)%s*awarded")
             or line:match("%[RCHEEVOS%]:?%s*Awarded achievement%s*(%d+)")
             or line:match("%[CHEEVOS%]:?%s*Awarded achievement%s*(%d+)")
             or line:match("[aA]warded achievement%s*(%d+)")
             -- rcheevos' rc_client through any emulator's logger (Dolphin "I[RetroAchievements]: Awarding achievement N: title",
             -- PPSSPP "RetroAchievements: Awarding achievement N: title"), untagged (ADR-0133, read from their source).
             or line:match("Awarding achievement%s+(%d+)")
             or line:match("Achievement%s+(%d+)%s+awarded")
             -- PPSSPP's own event line: "Achievement unlocked: 'title' (N)".
             or line:match("Achievement unlocked: .*%((%d+)%)%s*$")
             -- Flycast debug builds only (release builds compile Info lines out): "RA: Achievement title (N) for game X unlocked".
             or line:match("RA: Achievement .*%((%d+)%) for game .* unlocked")
             or line:match("%[Achievements%]%s*Unlocked%s*(%d+)")
             or line:match("%[Achievements%]%s*Awarded%s*(%d+)")
             or line:match("[aA]chievement%s*(%d+)%s*unlocked")
             or line:match("[tT]rophy [uU]nlocked:%s*[%w_]+%s*%[(%d+)%]")
             or line:match("%{Emu%.Trophy%}%s*[tT]rophy%s*[uU]nlocked:%s*[%w_]+%s*%[(%d+)%]")
             or line:match("[tT]rophy [uU]nlocked:%s*([%w_%-]+)")
             or line:match("[tT]rophy%s*(%d+)%s*[uU]nlocked")
    if ach and #ach > 0 then
      detected[ach] = { unlocked_time = os.time() }
    end
  end

  return detected
end

--- Resolves a raw token (ID or display name) to a canonical schema achievement item.
function M.resolve_canonical_item(token, schema_achievements)
  if not token or not schema_achievements then return nil end
  local str_token = tostring(token)
  local token_norm = normalize(str_token)

  -- 1. Exact ID
  for _, item in ipairs(schema_achievements) do
    if item.id == str_token then return item end
  end

  -- 2. Case-insensitive ID
  for _, item in ipairs(schema_achievements) do
    if item.id:lower() == str_token:lower() then return item end
  end

  -- 3. Exact Name
  for _, item in ipairs(schema_achievements) do
    if item.name:lower() == str_token:lower() then return item end
  end

  -- 4. Normalized match (alphanumeric only)
  for _, item in ipairs(schema_achievements) do
    if normalize(item.name) == token_norm or normalize(item.id) == token_norm then
      return item
    end
  end

  return nil
end

--- Scans the console-emulator logs and trophy files of a running game.
--- Updates achievements_store and returns newly unlocked items.
--- K1: Millennium's cjson encodes an empty Lua table as `{}`; mark lists as arrays when it can.
local function as_array(list)
  local ok, cjson = pcall(require, "cjson")
  if ok and type(cjson) == "table" and cjson.array_mt then setmetatable(list, cjson.array_mt) end
  return list
end

-- ---------- where a shortcut's unlocks can come from (shared with achievements_reset.lua) ----------

--- The shortcut's shortcuts.vdf entry and its executable's folder ("" when unknown).
function M.shortcut_entry(s_appid)
  local paths = require("steam_paths").resolve()
  if not (paths and paths.shortcuts) then return nil, "" end
  for _, sc in ipairs(require("shortcuts").parse(paths.shortcuts) or {}) do
    if sc.appid == s_appid and sc.exe then
      local s = tostring(sc.exe):gsub('^"(.*)"$', "%1"):gsub("\\", "/")
      return sc, (s:match("^(.*)/[^/]+$") or "")
    end
  end
  return nil, ""
end

--- The trophy files holding the unlocks of an RPCS3 or shadPS4 shortcut that exist: RPCS3's
--- TROPUSR.DAT, or shadPS4's trophy XML (its per-user save file, or the older in-folder TROP*.XML).
function M.trophy_files(schema, sc_match, exe_dir)
  local out = {}
  local cmd, opts = sc_match and sc_match.exe or exe_dir, sc_match and sc_match.launch_options
  if schema and schema.ps3_title_id then
    -- The stored set id first (a game matched by title has no id in its command), the shortcut name as a fallback.
    local dir = require("ps3_trophies").find_trophy_dir(cmd, opts, { names = { sc_match and sc_match.name }, pack_id = schema.ps3_title_id })
    local usr_path = type(dir) == "table" and dir.unlocks_path or (dir and (dir .. "/TROPUSR.DAT"))
    if usr_path and file_exists(usr_path) then out[#out + 1] = usr_path end
  end
  if schema and schema.ps4_title_id then
    local ps4 = require("ps4_trophies")
    local hint = { names = { sc_match and sc_match.name }, npcommid = schema.ps4_npcommid }
    for _, p in ipairs(ps4.find_save_files(ps4.find_trophy_dir(cmd, opts, hint), schema.ps4_npcommid) or {}) do
      out[#out + 1] = p
    end
  end
  return out
end

--- The port whose schema the shortcut stores (a built-in port or an achievement pack, by the stored definition id), or
--- nil for any other schema. By id, never a first match: two packs may match one exe (ADR-0081).
function M.native_port(schema, sc_match)
  if not (schema and schema.native_port and sc_match) then return nil end
  return require("native_ports").port_by_id(schema.native_port, sc_match.exe, sc_match.launch_options, sc_match.appid)
end

--- The newest RetroArch log in `dir`: with log_to_file_timestamp on, RetroArch writes one
--- "retroarch__YYYY_MM_DD__HH_MM_SS.log" per run and never "retroarch.log". The names sort by time.
function M.newest_retroarch_log(dir)
  local fs_ok, fs = pcall(require, "fs")
  if not (fs_ok and fs and fs.list and fs.is_directory) or not dir or #dir == 0 or not fs.is_directory(dir) then return nil end
  local ok, entries = pcall(fs.list, dir)
  local newest, count = nil, 0
  for _, entry in ipairs(ok and entries or {}) do
    local name = tostring(entry.name or entry.path or ""):match("([^/\\]+)$") or ""
    if name:match("^retroarch__%d+_%d+_%d+__%d+_%d+_%d+%.log$") then
      count = count + 1
      if not newest or name > newest then newest = name end
    end
  end
  return newest and (dir .. "/" .. newest) or nil, count
end

--- Drops the saved read offsets of `dir`'s older timestamped RetroArch logs: one is written per run, so without this
--- log_offsets.json would keep one entry per RetroArch run forever. Only the newest file is ever read again.
local function prune_timestamped_offsets(dir, keep)
  load_offsets()
  local prefix = dir .. "/retroarch__"
  for k in pairs(log_offsets) do
    if k ~= keep and k:sub(1, #prefix) == prefix then
      log_offsets[k] = nil
      offsets_dirty = true
    end
  end
end

--- RetroArch's log folders: next to the executable, the defaults, and log_dir from retroarch.cfg (":\" expanded)
--- when the shortcut runs RetroArch.
local function retroarch_log_dirs(exe_dir, sc_match)
  local dirs = { (require("platform").getenv("APPDATA") or "") .. "/RetroArch/logs" }
  if not require("platform").is_windows() then
    for _, p in ipairs(require("platform").locate({ "RetroArch/logs" }, function() return false end)) do dirs[#dirs + 1] = p end
  end
  if #exe_dir > 0 then dirs[#dirs + 1] = exe_dir .. "/logs" end
  if sc_match and tostring(sc_match.exe or ""):lower():find("retroarch", 1, true) then
    local ok, conf = pcall(function() return require("retroachievements").get_retroarch_config(exe_dir) end)
    if ok and type(conf) == "table" and conf.log_dir then dirs[#dirs + 1] = conf.log_dir end
  end
  return dirs
end

--- Every console-emulator log that may hold this game's unlocks and exists: next to the executable
--- and in known install folders. Engine logs are steam-cartridges-local's (ADR-0063).
function M.log_paths(game_title, sc_match, exe_dir)
  local appdata = require("platform").getenv("APPDATA") or ""
  local localappdata = require("platform").getenv("LOCALAPPDATA") or ""
  local userprofile = require("platform").getenv("USERPROFILE") or ""
  local out, seen = {}, {}
  -- One spelling per file (slashes; case on Windows only): the first one found keeps its saved read offset (ADR-0054).
  local fold_case = require("platform").is_windows()
  local function add(p)
    local key = p and p:gsub("\\", "/"):gsub("/+", "/")
    if key and fold_case then key = key:lower() end
    if p and not seen[key] and file_exists(p) then
      seen[key] = true
      out[#out + 1] = p
    end
  end
  exe_dir = exe_dir or ""
  if #exe_dir > 0 then
    for _, rel in ipairs({ "/duckstation.log", "/logs/duckstation.log", "/logs/retroarch.log", "/User/Logs/dolphin.log",
        "/Logs/dolphin.log", "/logs/emulog.txt", "/emulog.txt", "/ppsspp.log", "/RPCS3.log", "/rpcs3.log",
        "/user/log/shadps4.log", "/shadps4.log" }) do
      add(exe_dir .. rel)
    end
  end
  -- Windows keeps its exact old list: the saved read offsets are keyed by these spellings (ADR-0054).
  -- os-ok: begin (backslash spellings, Windows only)
  for _, p in ipairs(require("platform").is_windows() and {
    appdata .. "\\RetroArch\\logs\\retroarch.log",
    userprofile .. "\\Documents\\DuckStation\\duckstation.log",
    appdata .. "\\duckstation\\duckstation.log",
    localappdata .. "\\duckstation\\duckstation.log",
    userprofile .. "\\Documents\\PCSX2\\logs\\emulog.txt",
    appdata .. "\\PCSX2\\logs\\emulog.txt",
    localappdata .. "\\PCSX2\\logs\\emulog.txt",
    userprofile .. "\\Documents\\Dolphin Emulator\\Logs\\dolphin.log",
    appdata .. "\\Dolphin Emulator\\Logs\\dolphin.log",
    appdata .. "\\PPSSPP\\PSP\\SYSTEM\\ppsspp.log",
    appdata .. "\\rpcs3\\RPCS3.log",
    localappdata .. "\\rpcs3\\RPCS3.log",
    appdata .. "\\shadps4\\user\\log\\shadps4.log",
    localappdata .. "\\shadps4\\user\\log\\shadps4.log",
  } or {}) do
  -- os-ok: end
    add(p)
  end
  -- Linux: each log in whatever spelling and root it lives (case, XDG config/data, Flatpak).
  local plat = require("platform")
  if not plat.is_windows() then
    for _, p in ipairs(plat.locate({
      "RetroArch/logs/retroarch.log", "DuckStation/duckstation.log", "PCSX2/logs/emulog.txt",
      "Dolphin Emulator/Logs/dolphin.log", "dolphin-emu/Logs/dolphin.log", "PPSSPP/PSP/SYSTEM/ppsspp.log",
      "rpcs3/RPCS3.log", "shadPS4/user/log/shadps4.log",
    }, file_exists)) do
      add(p)
    end
  end
  -- PPSSPP's log (Developer tools > Log to file): PSP/SYSTEM/DUMP/log.txt in its memstick folder, portable or not.
  for _, p in ipairs(require("emu_log_setup").ppsspp_log_paths(exe_dir)) do add(p) end
  -- One spelling per folder (slashes, case), so the same log is not read twice under two names.
  local seen_dir = {}
  for _, d in ipairs(retroarch_log_dirs(exe_dir, sc_match)) do
    local key = d:gsub("\\", "/"):gsub("/+$", ""):lower()
    if not seen_dir[key] then
      seen_dir[key] = true
      local dir = (d:gsub("\\", "/"):gsub("/+$", ""))
      -- log_to_file_timestamp: a new file per run, so the folder is listed on every check and its newest file read.
      local newest = M.newest_retroarch_log(dir)
      if newest then
        add(newest)
        prune_timestamped_offsets(dir, newest)
      end
      -- log_dir from retroarch.cfg with log_to_file_timestamp off: a plain retroarch.log there (portable installs).
      if #dir > 0 then add(dir .. "/retroarch.log") end
    end
  end

  return out
end

--- Marks every log of this shortcut as read up to its current end, so lines written before a
--- reset never unlock again (ADR-0054). Saved at once.
function M.mark_logs_read(s_appid, game_title)
  local sc_match, exe_dir = M.shortcut_entry(tonumber(s_appid) or 0)
  load_offsets()
  for _, p in ipairs(M.log_paths(game_title, sc_match, exe_dir)) do
    local f = io.open(p, "rb")
    if f then
      log_offsets[p] = f:seek("end")
      offsets_dirty = true
      f:close()
    end
  end
  save_offsets()
end

-- ---------- the session sensor (0.8.2): one line when a game's watch starts, one when it ends ----------

--- Which emulator a log file belongs to, by its name only (a tool name: safe to log).
function M.log_kind(path)
  local name = tostring(path or ""):match("([^/\\]+)$") or ""
  name = name:lower()
  if name:find("^retroarch") then return "retroarch" end
  if name == "emulog.txt" then return "pcsx2" end
  if tostring(path or ""):lower():gsub("\\", "/"):find("psp/system/dump/log%.txt$") then return "ppsspp" end
  return (name:gsub("%.[%w]+$", ""))
end

--- A shortcut's emulator as a known tool name, "other" or "none".
local function emulator_of(sc_match)
  if not sc_match then return "none" end
  local ok, name = pcall(function() return require("steam_store_emulators").emulator_name(sc_match.exe) end)
  return ok and name or "other"
end

-- ---------- the setup sensor (0.8.3): per emulator, how its RetroAchievements unlocks will reach Steam ----------

--- Emulators whose RetroAchievements unlocks are read from their log (the log kind each one writes), and the ones that
--- keep their own progress file.
local LOG_EMULATORS = { retroarch = "retroarch", dolphin = "dolphin", primehack = "dolphin", ppsspp = "ppsspp",
  duckstation = "duckstation", pcsx2 = "pcsx2", flycast = "flycast" }
local FILE_EMULATORS = { rpcs3 = true, shadps4 = true, vita3k = true, xenia = true }
local MAX_INSTALLS = 8

local function exe_dir_of(sc)
  local s = tostring(sc.exe or ""):gsub('^"(.*)"$', "%1"):gsub("\\", "/")
  return s:match("^(.*)/[^/]+$") or ""
end

--- One line per emulator the shortcuts use: shortcuts, installs, its log setting (read from its own config), the log files
--- found (RetroArch's timestamped ones counted per folder), and which channel brings unlocks: `live=` the log while you
--- play, `fallback=` the RetroAchievements profile check. Tool names, counts and setting names only: no path.
function M.emulator_setup_lines(shortcuts, ra_enabled)
  local by, order = {}, {}
  for _, sc in ipairs(shortcuts or {}) do
    local name = emulator_of(sc)
    if LOG_EMULATORS[name] or FILE_EMULATORS[name] then
      local e = by[name]
      if not e then
        e = { n = 0, installs = {}, list = {}, canary = 0 }
        by[name] = e
        order[#order + 1] = name
      end
      e.n = e.n + 1
      if tostring(sc.exe or ""):lower():find("canary", 1, true) then e.canary = e.canary + 1 end
      local dir = exe_dir_of(sc)
      local key = require("platform").is_windows() and dir:lower() or dir
      if not e.installs[key] and #e.list < MAX_INSTALLS then
        e.installs[key] = true
        e.list[#e.list + 1] = { sc = sc, dir = dir }
      end
    end
  end
  table.sort(order)
  local fallback = ra_enabled and "profile-check" or "none(RetroAchievements off)"
  local lines = {}
  for _, name in ipairs(order) do
    local e = by[name]
    if FILE_EMULATORS[name] then
      local live = "progress-file"
      local extra = ""
      if name == "xenia" then
        extra = string.format(" canary=%d original=%d", e.canary, e.n - e.canary)
        if e.canary == 0 then live = "none(only Xenia Canary saves unlocks)" end
      end
      lines[#lines + 1] = string.format("%s: shortcuts=%d installs=%d%s live=%s", name, e.n, #e.list, extra, live)
    else
      -- A shared file or folder (the user-folder one) counts once, however many installs find it.
      local states, state_seen, files, stamped, file_seen, seen = {}, {}, 0, 0, {}, {}
      local sources, source_seen = {}, {}
      for _, inst in ipairs(e.list) do
        local st = require("emu_log_setup").state(name, inst.dir)
        if not state_seen[st] then state_seen[st] = true; states[#states + 1] = st end
        local src = require("emu_log_setup").config_source(name, inst.dir)
        if src and not source_seen[src] then source_seen[src] = true; sources[#sources + 1] = src end
        for _, p in ipairs(M.log_paths(nil, inst.sc, inst.dir)) do
          local fk = p:gsub("\\", "/"):lower()
          if M.log_kind(p) == LOG_EMULATORS[name] and not file_seen[fk] then file_seen[fk] = true; files = files + 1 end
        end
        if name == "retroarch" then
          for _, d in ipairs(retroarch_log_dirs(inst.dir, inst.sc)) do
            local dk = d:gsub("\\", "/"):gsub("/+$", ""):lower()
            if not seen[dk] then
              seen[dk] = true
              local _, n = M.newest_retroarch_log((d:gsub("\\", "/"):gsub("/+$", "")))
              stamped = stamped + (n or 0)
            end
          end
        end
      end
      local state = table.concat(states, "/")
      local live
      if name == "flycast" then live = "no(release builds log no unlock line)"
      elseif state == "on" or state == "n/a" then live = files > 0 and "log" or "no(no log file yet)"
      elseif state:find("on", 1, true) == 1 and files > 0 then live = "log(some installs)"
      else live = "no(log setting off)" end
      lines[#lines + 1] = string.format("%s: shortcuts=%d installs=%d log-setting=%s%s log-files=%d%s live=%s fallback=%s",
        name, e.n, #e.list, state == "n/a" and "not-read" or state,
        #sources > 0 and (" config=" .. table.concat(sources, "/")) or "", files,
        name == "retroarch" and string.format(" timestamped=%d", stamped) or "", live, fallback)
    end
  end
  return lines
end

local watching = {}
--- Xenia's .gpd copies of a running game, found on its first check and kept until it quits.
xenia_paths = {}
function M._reset_watching() watching = {}; xenia_paths = {} end

watch_begin = function(s_appid, st, sc_match, exe_dir, log_list, port, progress_files)
  local w = watching[s_appid]
  if w then return w end
  local kinds, seen = {}, {}
  for _, p in ipairs(log_list or {}) do
    local k = M.log_kind(p)
    if not seen[k] then seen[k] = true; kinds[#kinds + 1] = k end
  end
  local emulator = emulator_of(sc_match)
  local emu_log_state = require("emu_log_setup").state(emulator, exe_dir or "")
  local want_kind = LOG_EMULATORS[emulator]
  local log_live = (emu_log_state == "on") and (want_kind ~= nil and seen[want_kind] == true)
  w = { started = os.time(), checks = 0, log_hits = 0, log_new = 0, web_new = 0, log_live = log_live }
  watching[s_appid] = w
  local ra = require("ra_live").session(s_appid, st)
  local web = not ra and "no (not a RetroAchievements set)"
    or not ra.enabled and "no (RetroAchievements is off)"
    or log_live and string.format("at quit only (live log; key=%s)", ra.key and "yes" or "no")
    or string.format("every %ds (key=%s) and at quit", ra.interval, ra.key and "yes" or "no")
  pcall(function()
    require("plog").event("observer", string.format(
      "game %d: watching: source=%s emulator=%s logs=%d (%s) emulator-log=%s trophy-files=%d port=%s web-check=%s",
      s_appid, tostring(st.source or (ra and "retroachievements") or "other"), emulator, #(log_list or {}),
      #kinds > 0 and table.concat(kinds, ",") or "none", emu_log_state,
      #M.trophy_files(st.schema, sc_match, exe_dir or "") + (progress_files or 0), port and "yes" or "no", web))
  end)
  return w
end

watch_end = function(s_appid)
  local w = watching[s_appid]
  watching[s_appid] = nil
  xenia_paths[s_appid] = nil
  local ra = require("ra_live").finish(s_appid)
  if not w then return end
  pcall(function()
    require("plog").event("observer", string.format(
      "game %d: session ended after %d min: checks=%d, unlocks new from logs=%d (log lines for this game=%d), from RetroAchievements=%d; web asks=%d failed=%d",
      s_appid, math.floor((os.time() - w.started) / 60), w.checks, w.log_new, w.log_hits, w.web_new,
      ra and ra.asked or 0, ra and ra.failed or 0))
  end)
end

function M.check_unlocks(shortcut_appid, native_appid, game_title, opts)
  local s_appid = tonumber(shortcut_appid) or 0
  local n_appid = tonumber(native_appid) or 0
  local is_final = type(opts) == "table" and opts.final == true
  if s_appid <= 0 then
    return { new_unlocks = as_array({}) }
  end

  local st = store.get_state(s_appid)
  if (not st or not st.schema or not st.schema.achievements) and not resolved_once[s_appid] then
    -- One resolver for every source, so a PC game with no trophy dir or ROM path stays silent (K2). Once per
    -- session: the quit reload asks again (ADR-0060).
    resolved_once[s_appid] = true
    local _, raw = require("ach_service")._resolve(s_appid, { native = n_appid })
    st = raw
  end
  if not st or not st.schema or not st.schema.achievements then
    return { new_unlocks = as_array({}) }
  end

  local schema_achievements = st.schema.achievements
  local existing_unlocks = st.unlocks or {}
  local candidate_unlocks = {}

  local sc_match, exe_dir = M.shortcut_entry(s_appid)

  -- 1. Native ports' unlock files, the platinum included (native_ports.read_unlocks), plus pack watcher (file/memory)
  local port = M.native_port(st.schema, sc_match)
  local poll_ms = nil
  if port then
    for id, info in pairs(require("native_ports").read_unlocks(port)) do candidate_unlocks[id] = info end
    local ok_pw, pw = pcall(require, "pack_watcher")
    if port.def and port.def.watch and ok_pw and pw then
      local watched, w_ms = pw.poll(s_appid, port, existing_unlocks, is_final)
      poll_ms = w_ms
      for id, info in pairs(watched) do candidate_unlocks[id] = info end
    elseif is_final and ok_pw and pw then
      pw.stop(s_appid)
    end
  elseif is_final then
    local ok_pw, pw = pcall(require, "pack_watcher")
    if ok_pw and pw then pw.stop(s_appid) end
  end

  -- 2. RPCS3 / shadPS4 trophy files
  for _, path in ipairs(M.trophy_files(st.schema, sc_match, exe_dir)) do
    local data = read_file(path)
    local parsed = data and (path:match("%.[Dd][Aa][Tt]$") and files.rpcs3_unlocked(data) or files.shadps4_unlocked(data)) or {}
    for id, info in pairs(parsed) do
      candidate_unlocks[id] = info
    end
  end

  local progress_files = 0 -- Vita3K's and Xenia's own unlock files found (the session line counts them with the trophy files)

  -- 2b. Vita3K's own progress file (its layout, not Sony's, so not in trophy_files, which Reset Achievements also reads).
  if st.schema and st.schema.vita_npcommid and sc_match then
    local vita = require("vita3k_trophies")
    local found = vita.find_trophy_dir(sc_match.exe, sc_match.launch_options,
      { npcommid = st.schema.vita_npcommid, names = { sc_match.name } })
    local data = found and file_exists(found.data_path) and read_file(found.data_path) or nil
    if data then progress_files = progress_files + 1 end
    local parsed = data and vita.parse_tropusr(data) or nil
    for id, info in pairs(type(parsed) == "table" and parsed or {}) do
      candidate_unlocks[id] = info
    end
  end

  -- 2c. Xenia Canary's .gpd for the game, rewritten at each unlock: its copies are found once a session, then read.
  if st.schema and st.schema.xenia_title_id and sc_match then
    local xenia = require("xenia_achievements")
    local paths = xenia_paths[s_appid]
    if paths == nil then
      local game = xenia.find_game(sc_match.exe, sc_match.launch_options, sc_match.name or sc_match.appname)
      paths = (game and game.title_id == st.schema.xenia_title_id) and game.gpds or {}
      xenia_paths[s_appid] = paths
    end
    progress_files = progress_files + #paths
    for id, info in pairs(xenia.read_unlocks(paths)) do
      candidate_unlocks[id] = info
    end
  end

  -- 3. Console-emulator logs, read from where the last check stopped
  local log_list = M.log_paths(game_title, sc_match, exe_dir)
  local w = watch_begin(s_appid, st, sc_match, exe_dir, log_list, port, progress_files)
  local from = {}
  for _, logpath in ipairs(log_list) do
    local detected = M.scan_log_for_unlocks(logpath)
    for id, info in pairs(detected) do
      candidate_unlocks[id] = info
      from[id] = "log"
    end
  end
  save_offsets()

  -- 3b. The RetroAchievements profile (ADR-0133): the emulators that write no log, or one the observer cannot read.
  local web = require("ra_live").ask(s_appid, st, { final = is_final, log_hits = w.log_hits, log_live = w.log_live })
  for id, info in pairs(web) do
    if not candidate_unlocks[id] then
      candidate_unlocks[id] = info
      from[id] = "web"
    end
  end

  -- 4. Match Candidates Against Schema & Record Unlocks
  local new_unlocks, new_from = {}, {}
  for raw_id, info in pairs(candidate_unlocks) do
    local canonical = M.resolve_canonical_item(raw_id, schema_achievements)
    -- A log line that names this game's achievement proves the log is live, recorded before or not.
    if canonical and from[raw_id] == "log" then w.log_hits = w.log_hits + 1 end
    if canonical and not existing_unlocks[canonical.id] then
      if from[raw_id] == "web" then w.web_new = w.web_new + 1 elseif from[raw_id] == "log" then w.log_new = w.log_new + 1 end
      new_from[canonical.id] = from[raw_id] or "file"
      local unlock_time = info.unlocked_time or os.time()
      store.unlock(s_appid, canonical.id, unlock_time)
      existing_unlocks[canonical.id] = { unlocked_time = unlock_time }

      table.insert(new_unlocks, {
        id = canonical.id,
        name = canonical.name,
        description = canonical.description,
        icon = canonical.icon,
        global_pct = canonical.global_pct,
        rtime_unlocked = unlock_time,
      })
    end
  end

  if #new_unlocks > 0 then
    local by = { log = 0, web = 0, file = 0 }
    for _, u in ipairs(new_unlocks) do
      local k = new_from[u.id] or "file"
      by[k] = (by[k] or 0) + 1
    end
    pcall(function()
      require("plog").event("observer", string.format("game %d: %d new unlock(s): from logs=%d, RetroAchievements profile=%d, trophy or port files=%d%s",
        s_appid, #new_unlocks, by.log, by.web, by.file, is_final and " (at quit)" or ""))
    end)
  end

  w.checks = w.checks + 1
  if is_final then watch_end(s_appid) end

  local res = { new_unlocks = as_array(new_unlocks) }
  if poll_ms then res.poll_ms = poll_ms end
  return res
end

return M
