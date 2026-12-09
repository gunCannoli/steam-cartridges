--- steam-cartridges - shadPS4 Local PlayStation 4 Trophy Provider.
---
--- Integrates local PlayStation 4 trophies for games launched via shadPS4.
--- Key features:
---   1. Parses offline TROP.XML / TROPCONF.SFM schemas (titles, descriptions, trophy types, hidden status).
---   2. Reads unlocks from shadPS4's trophy XML save files (find_save_files) without network access.
---   3. Detects shadPS4 trophy directories across AppData, portable emulator dirs, and game directories.
---   4. Integrates with achievements_store and out-of-process shadps4.log tailer.

local utils       = require("utils")
local fs          = require("fs")
local logger      = require("logger")
local steam_paths = require("steam_paths")
local shortcuts   = require("shortcuts")
local store       = require("achievements_store")

local M = {}

--- Points and default rarity percentiles by Sony trophy type
local TROPHY_METRICS = {
  P = { points = 300, global_pct = 5,  name = "Platinum" },
  G = { points = 90,  global_pct = 15, name = "Gold" },
  S = { points = 30,  global_pct = 30, name = "Silver" },
  B = { points = 15,  global_pct = 60, name = "Bronze" },
}

local function count_keys(tbl)
  local c = 0
  for _ in pairs(tbl or {}) do c = c + 1 end
  return c
end

local function file_exists(path)
  local f = io.open(path, "rb")
  if f then
    f:close()
    return true
  end
  return false
end

--- Read 32-bit unsigned big-endian integer from string
local function read_u32_be(data, offset)
  local b1, b2, b3, b4 = data:byte(offset, offset + 3)
  if not b4 then return 0 end
  return b1 * 0x1000000 + b2 * 0x10000 + b3 * 0x100 + b4
end

--- Read 64-bit unsigned big-endian integer (approximate to seconds)
local function read_u64_be(data, offset)
  local high = read_u32_be(data, offset)
  local low = read_u32_be(data, offset + 4)
  if high == 0 and low == 0 then return 0 end
  if high > 0x01000000 then
    local unix_sec = math.floor((high * 4294967296 + low) / 1000000) - 11644473600
    if unix_sec > 0 and unix_sec < 2500000000 then return unix_sec end
  end
  return low > 0 and low or os.time()
end

--- shadPS4's console language (config.toml `consoleLanguage = N`, the console's number), or nil: the first config.toml
--- in the folders above the trophy folder (the user folder holds both).
function M.language(trop_dir)
  local dir = tostring(trop_dir or "")
  for _ = 1, 6 do
    local f = dir .. "/config.toml"
    if file_exists(f) then
      local v = (utils.read_file(f) or ""):match("[%s]consoleLanguage%s*=%s*(%d+)") or (utils.read_file(f) or ""):match("^consoleLanguage%s*=%s*(%d+)")
      return tonumber(v)
    end
    dir = dir:match("^(.*)/[^/]+$")
    if not dir then break end
  end
  return nil
end

--- Parses TROP.XML / TROPCONF.SFM into canonical schema achievements
function M.parse_trop_xml(xml_text, base_dir)
  if not xml_text or #xml_text == 0 then return nil, "empty xml" end

  local title_id = xml_text:match("<npcommid>([^<]+)</npcommid>") or
                   xml_text:match("<title_id>([^<]+)</title_id>") or
                   "CUSA_UNKNOWN"
  title_id = title_id:gsub("%s+", "")

  local ps3 = require("ps3_trophies")
  local group_names = ps3.parse_xml_groups(xml_text)
  local achievements = {}
  local base_uri = (base_dir or ""):gsub("\\", "/")
  if #base_uri > 0 and not base_uri:match("/$") then
    base_uri = base_uri .. "/"
  end

  for trophy_block in xml_text:gmatch("<trophy%s+[^>]*>.-</trophy>") do
    local id = trophy_block:match('id="([^"]+)"') or trophy_block:match('<id>([^<]+)</id>')
    local gid = tonumber(trophy_block:match('gid="([^"]+)"')) or 0
    local hidden = (trophy_block:match('hidden="([^"]+)"') == "yes") or
                   (trophy_block:match('<hidden>([^<]+)</hidden>') == "yes")
    local ttype = (trophy_block:match('ttype="([^"]+)"') or
                   trophy_block:match('<ttype>([^<]+)</ttype>') or "B"):upper()
    local name = trophy_block:match("<name>(.-)</name>") or ("Trophy " .. tostring(id))
    local detail = trophy_block:match("<detail>(.-)</detail>") or
                   trophy_block:match("<description>(.-)</description>") or ""

    name = ps3.xml_text(name)
    detail = ps3.xml_text(detail)

    local metrics = TROPHY_METRICS[ttype] or TROPHY_METRICS.B

    -- Check icon file candidates: TROP000.PNG or TROP0.PNG or trophy icon tag
    local num_id = tonumber(id) or 0
    local icon_candidates = {
      base_uri .. string.format("TROP%03d.PNG", num_id),
      base_uri .. "TROP" .. tostring(id) .. ".PNG",
      base_uri .. string.format("trop%03d.png", num_id),
      base_uri .. "trop" .. tostring(id) .. ".png",
    }
    local icon_url = ""
    for _, ic in ipairs(icon_candidates) do
      if file_exists(ic) then
        icon_url = "file:///" .. ic
        break
      end
    end
    if #icon_url == 0 and #base_uri > 0 then
      icon_url = "file:///" .. icon_candidates[1]
    end

    if id then
      table.insert(achievements, {
        id = tostring(id),
        name = name,
        description = detail,
        icon = icon_url,
        icon_locked = icon_url,
        points = metrics.points,
        global_pct = metrics.global_pct,
        ttype = ttype,
        hidden = hidden,
        group_id = gid,
      })
    end
  end

  local groups = ps3.build_xml_groups(achievements, group_names)
  return {
    title_id = title_id,
    total = #achievements,
    achievements = achievements,
    groups = groups,
  }
end

--- shadPS4 keeps unlocks in a trophy XML (`unlockstate="true"`, `timestamp`): its per-user save
--- file <shadPS4>/[user/]home/<user id>/trophy/<npcommid>.xml, or, on older builds, the TROP*.XML
--- in the game's trophy folder. Returns every such file that exists and holds unlock state.
--- `npcommid` may be nil: it is then read from the folder's TROP.XML.
function M.find_save_files(trop_dir, npcommid)
  if not trop_dir then return {} end
  trop_dir = tostring(trop_dir):gsub("\\", "/")
  if not npcommid or not tostring(npcommid):match("^NPWR") then
    local text = utils.read_file(trop_dir .. "/TROP.XML") or ""
    npcommid = text:match("<npcommid>%s*([^<%s]+)%s*</npcommid>")
  end
  local out, seen = {}, {}
  local function add(p)
    if seen[p] or not file_exists(p) then return end
    local text = utils.read_file(p) or ""
    if text:find('unlockstate="', 1, true) then
      seen[p] = true
      out[#out + 1] = p
    end
  end
  -- Older builds: the state in the game's own trophy XML.
  for _, dir in ipairs({ trop_dir, trop_dir .. "/Xml" }) do
    add(dir .. "/TROP.XML")
    for i = 0, 30 do add(string.format("%s/TROP_%02d.XML", dir, i)) end
  end
  -- Current builds: a per-user save file under a home folder above the trophy folder.
  if npcommid then
    local dir = trop_dir
    for _ = 1, 5 do
      dir = dir:match("^(.*)/[^/]+$")
      if not dir then break end
      for _, home in ipairs({ dir .. "/home", dir .. "/user/home" }) do
        if fs.is_directory(home) then
          local ok, entries = pcall(fs.list, home)
          for _, e in ipairs(ok and entries or {}) do
            local user = type(e) == "table" and (e.path or e.name) or e
            user = tostring(user):gsub("\\", "/")
            if not user:find("/", 1, true) then user = home .. "/" .. user end
            add(user .. "/trophy/" .. npcommid .. ".xml")
          end
        end
      end
    end
  end
  return out
end

--- Locates the trophy directory for a given shadPS4 game path
--- shadPS4 commands already logged (matched by title, or nothing found): once per command per session.
local title_noted, none_noted = {}, {}

--- Forget the per-session notes (tests).
function M.reset_notes()
  title_noted, none_noted = {}, {}
end

--- Current shadPS4 (read in its source, 2026-11): a game's trophy list is `<user>/trophy/<NPWR...>/Xml/TROP.XML` (or the
--- TROP_XX.XML of the console language), keyed by the NP communication id, and the unlocks are a save file
--- `<home>/<user id>/trophy/<NPWR...>.xml` (find_save_files). The folder holding TROP.XML for a set folder, or nil.
local function xml_dir_of(set_dir)
  for _, d in ipairs({ set_dir .. "/Xml", set_dir }) do
    if file_exists(d .. "/TROP.XML") then return d end
  end
  return nil
end

--- `hint` (optional): { names = { shortcut name, ... }, npcommid = "NPWR..." (stored) }: current shadPS4 keys trophies by
--- the NP communication id, which no command holds, so a stored id is used first and the title matches otherwise.
function M.find_trophy_dir(cmd, launch_options, hint)
  local full = (tostring(cmd or "") .. " " .. tostring(launch_options or "")):gsub("\\", "/")
  local candidates = {}
  for q in full:gmatch('"([^"]+)"') do
    table.insert(candidates, q)
  end
  for token in full:gmatch("(%S+)") do
    table.insert(candidates, (token:gsub('"', '')))
  end

  -- Search for CUSA or Title ID in command line
  local cusa_id = full:match("(CUSA%d+)") or full:match("(cusa%d+)")
  if cusa_id then cusa_id = cusa_id:upper() end

  local platform = require("platform")
  local function dir_exists(p)
    local ok, res = pcall(fs.is_directory, p)
    return ok and res == true
  end

  -- Installs, best first. Portable: the folder holding the emulator itself (only the file name counts, so a game stored
  -- under a folder called "shadPS4" is not mistaken for it). Per-user: %APPDATA%, ~/.local/share/shadPS4, Flatpak.
  local installs, seen_inst = {}, {}
  local function add_install(d)
    d = tostring(d):gsub("\\", "/"):gsub("/+$", "")
    if d ~= "" and not seen_inst[d] then seen_inst[d] = true installs[#installs + 1] = d end
  end
  for _, p in ipairs(candidates) do
    local base = p:match("([^/\\]+)$") or p
    if base:lower():find("shadps4") then
      add_install(p:match("^(.*)[/\\][^/\\]+$") or p)
    end
    -- A game stored inside the emulator's folder (<install>/shadPS4/games/CUSA.../eboot.bin): the install is that folder.
    local _, ej = p:lower():find("^.-[/\\]shadps4[/\\]")
    if ej then add_install(p:sub(1, ej - 1)) end
    -- A path inside the emulator's own user folder (a game, a save): that folder's parent is the install.
    local user_parent = p:match("^(.-)[/\\]user[/\\]")
    if user_parent then add_install(user_parent) end
  end
  for _, d in ipairs(platform.locate({ "shadps4", "shadPS4" }, dir_exists)) do add_install(d) end

  local root_dirs = {}
  for _, d in ipairs(installs) do
    root_dirs[#root_dirs + 1] = d .. "/user/trophy"
    root_dirs[#root_dirs + 1] = d .. "/home/1000/trophy"
    -- A per-user install (%APPDATA%/shadPS4, ~/.local/share/shadPS4) is itself the user folder: <install>/trophy.
    root_dirs[#root_dirs + 1] = d .. "/trophy"
  end

  -- 1. If we have a CUSA ID, check root_dirs/[CUSA_ID]
  if cusa_id then
    for _, root in ipairs(root_dirs) do
      local target = root .. "/" .. cusa_id
      if file_exists(target .. "/TROP.XML") or file_exists(target .. "/TROPCONF.SFM") then
        return target, cusa_id
      end
    end
  end

  -- 2. Check candidate paths from command tokens
  for _, p in ipairs(candidates) do
    local s = p:lower()
    if s:find("eboot%.bin") or s:find("cusa") or s:find("trophy") then
      local dir = p:match("^(.*)[/\\][^/\\]+$") or p
      local subpaths = {
        dir .. "/trophy",
        dir .. "/sce_sys/trophy",
        dir .. "/TROPDIR",
        dir,
      }
      for _, sp in ipairs(subpaths) do
        if file_exists(sp .. "/TROP.XML") or file_exists(sp .. "/TROPCONF.SFM") then
          return sp, cusa_id
        end
      end
    end
  end

  -- 3. Current builds: <user>/trophy/<NPWR...>/Xml. A stored id first, then the id the game's own sce_sys/npbind.dat
  -- names (exact: PlayniteAchievements' ShadPS4 provider reads it the same way), then the game by title (trophy_match.lua).
  local npbind_id
  for _, c in ipairs(candidates) do
    if not npbind_id and c:lower():find("eboot%.bin$") then
      local dir = c:match("^(.*)[/\\][^/\\]+$") or "."
      for _, nb in ipairs({ dir .. "/sce_sys/npbind.dat", dir .. "/../sce_sys/npbind.dat" }) do
        if not npbind_id and file_exists(nb) then
          local f = io.open(nb, "rb")
          local data = f and f:read(1048576)
          if f then f:close() end
          npbind_id = data and data:match("(NPWR%d%d%d%d%d_%d%d)")
        end
      end
    end
  end
  local npc = type(hint) == "table" and hint.npcommid
  if not (type(npc) == "string" and npc:match("^NPWR%d+_%d+$")) then npc = npbind_id end
  if type(npc) == "string" and npc:match("^NPWR%d+_%d+$") then
    for _, root in ipairs(root_dirs) do
      local d = xml_dir_of(root .. "/" .. npc)
      if d then return d, cusa_id end
    end
  end
  -- Only a shadPS4 command matches by title: a PC game named like a PS4 set must not take its trophies.
  local shad_cmd = full:lower():find("shadps4", 1, true) ~= nil
  local sets, roots_found = {}, 0
  for _, root in ipairs(shad_cmd and root_dirs or {}) do
    local ok, entries = pcall(fs.list, root)
    entries = ok and type(entries) == "table" and entries or {}
    if #entries > 0 then roots_found = roots_found + 1 end
    for _, e in ipairs(entries) do
      local name = tostring(type(e) == "table" and (e.name or e.path) or e):gsub("\\", "/"):match("([^/]+)$") or ""
      if name:match("^NPWR%d+_%d+$") then
        local d = xml_dir_of(root .. "/" .. name)
        local text = d and utils.read_file(d .. "/TROP.XML") or nil
        if type(text) == "string" then
          sets[#sets + 1] = { id = name, title = text:match("<title%-name>%s*(.-)%s*</title%-name>") or "", dir = d, unlocked = 0 }
        end
      end
    end
  end
  local names = {}
  for _, n in ipairs(type(hint) == "table" and type(hint.names) == "table" and hint.names or {}) do names[#names + 1] = n end
  for _, c in ipairs(candidates) do
    -- The game's folder name (<games>/Bloodborne/eboot.bin) often is its title.
    local parent = c:lower():find("eboot%.bin$") and c:match("([^/\\]+)[/\\][^/\\]+$")
    if parent and not parent:upper():match("^CUSA%d+$") then names[#names + 1] = parent end
  end
  local set, title_why = require("trophy_match").best(names, sets)
  if set then
    if not title_noted[full] then
      title_noted[full] = true
      logger:info(string.format("shadPS4: trophy set %s matched by title", set.id))
    end
    return set.dir, cusa_id
  end

  -- 4. Check any existing folder in root_dirs
  for _, root in ipairs(root_dirs) do
    if file_exists(root .. "/TROP.XML") then
      return root, cusa_id
    end
  end

  -- Nothing found for a shadPS4 command: once per command, what was looked at (counts, no path, no name).
  if full:lower():find("shadps4", 1, true) and not none_noted[full] then
    none_noted[full] = true
    logger:info(string.format("shadPS4: no trophy set for a shortcut (CUSA id=%s, npbind id=%s, installs=%d, trophy roots with "
      .. "entries=%d, installed sets=%d, title match=%s, os=%s)", cusa_id and "yes" or "no", npbind_id and "yes" or "no",
      #installs, roots_found, #sets, tostring(title_why), platform.os_name()))
  end
  return nil, nil
end

--- Main entry point for shadPS4 shortcuts
function M.get_or_fetch(shortcut_appid)
  local s_appid = tonumber(shortcut_appid) or 0
  if s_appid <= 0 then return nil, "invalid shortcut_appid" end

  -- 1. Check existing state in achievements.json
  local st = store.get_state(s_appid)
  -- A set stored with data: icons and no sources (0.7.8-0.8.0) is rebuilt once from the game's files (ADR-0125: files).
  if st and st.schema and st.schema.ps4_title_id and not require("emu_icons").needs_rebuild(st.schema) then
    -- A stored set whose icons are still file:/// (before 0.7.9) or not all converted yet: the next batch.
    if require("ps3_trophies").clean_stored_text(st.schema) and not require("emu_icons").due(st.schema) then
      store.save_schema_and_sync(s_appid, st.schema_appid, st.schema, st.unlocks or {}, st.source)
    end
    return require("emu_icons").refresh_stored(store, s_appid, st, "shadPS4")
  end

  -- 2. Resolve shortcut
  local paths = steam_paths.resolve()
  if not paths or not paths.shortcuts then return nil, "missing shortcuts path" end

  local list = shortcuts.parse(paths.shortcuts) or {}
  local sc = nil
  for _, entry in ipairs(list) do
    if entry.appid == s_appid then
      sc = entry
      break
    end
  end

  if not sc then return nil, "shortcut not found" end

  local full_cmd = (tostring(sc.exe or "") .. " " .. tostring(sc.launch_options or "")):lower()
  if not full_cmd:find("shadps4") and not full_cmd:find("cusa") then
    return nil, "not a shadps4 shortcut"
  end

  -- 3. Locate Trophy Directory
  local trop_dir, detected_id = M.find_trophy_dir(sc.exe, sc.launch_options, { names = { sc.name, sc.appname } })
  if not trop_dir then
    logger:info(string.format("shadPS4: no trophy folder found (os=%s, cusa=%s)", require("platform").os_name(), tostring(detected_id ~= nil)))
    return nil, "shadps4 trophy directory not found"
  end

  -- 4. Parse XML
  -- As shadPS4 reads it: TROP_<consoleLanguage>.XML, then TROP.XML (np_trophy.cpp GetTrophyXmlPath); TROPCONF.SFM last.
  local xml_path = trop_dir .. "/TROPCONF.SFM"
  for _, n in ipairs(require("ps3_trophies").names_files(M.language(trop_dir), "XML")) do
    if file_exists(trop_dir .. "/" .. n) then xml_path = trop_dir .. "/" .. n break end
  end
  local xml_text = utils.read_file(xml_path)
  if not xml_text then
    return nil, "cannot read TROP.XML"
  end

  local parsed_schema, err = M.parse_trop_xml(xml_text, trop_dir)
  if not parsed_schema then return nil, err end

  local effective_title_id = detected_id or parsed_schema.title_id

  -- 5. Unlocks from shadPS4's trophy XML save files
  local unlocks = {}
  for _, path in ipairs(M.find_save_files(trop_dir, parsed_schema.title_id)) do
    for id, info in pairs(require("achievement_files").shadps4_unlocked(utils.read_file(path) or "")) do
      unlocks[id] = info
    end
  end

  local schema = {
    ps4_title_id = effective_title_id,
    ps4_npcommid = parsed_schema.title_id,
    native_appid = 0,
    title = sc.name or sc.appname or effective_title_id,
    total = parsed_schema.total,
    fetched_at = os.time(),
    achievements = parsed_schema.achievements,
    groups = parsed_schema.groups,
  }

  -- 6. Save in achievements_store (atomic sync)
  local schema_key = "ps4_" .. tostring(effective_title_id)
  -- Icons as data: URLs (Steam refuses file:///), within emu_icons' budget; the rest at the next call.
  local prev = store.get_state(s_appid)
  local old = prev and prev.schema_appid == schema_key and prev.schema or nil
  local icons = require("emu_icons").describe(require("emu_icons").apply(schema, old))
  store.save_schema_and_sync(s_appid, schema_key, schema, unlocks, "shadps4")
  if icons then logger:info(string.format("shadPS4: set for shortcut %d: %s", s_appid, icons)) end

  local final_state = store.get_state(s_appid)
  final_state.schema = schema
  final_state.unlocks = unlocks

  logger:info(string.format(
    "shadPS4: loaded '%s' (TitleID %s) for shortcut %d: %d trophies, %d unlocked",
    schema.title, effective_title_id, s_appid, schema.total, count_keys(unlocks)
  ))

  return final_state
end

return M
