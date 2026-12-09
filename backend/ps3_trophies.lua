--- steam-cartridges - RPCS3 Local PlayStation 3 Trophy Provider (Phase 5).
---
--- Integrates local PlayStation 3 trophies for games launched via RPCS3.
--- Key features:
---   1. Parses official offline TROPCONF.SFM XML schema (titles, descriptions, types, hidden status).
---   2. Parses TROPUSR.DAT binary unlock database (its trophy state table, achievement_files.lua) without network access.
---   3. Maps trophy types (Platinum, Gold, Silver, Bronze) to canonical points and rarity percentiles.
---   4. Integrates with achievements_store and out-of-process RPCS3.log tailer.

local utils       = require("utils")
local fs          = require("fs")
local logger      = require("logger")
local steam_paths = require("steam_paths")
local shortcuts   = require("shortcuts")
local store       = require("achievements_store")

local M = {}

--- Injectable dependencies for testing
M.deps = {
  steam_paths = nil,
  shortcuts = nil,
  store = nil,
  list_disc_dir = nil, -- fun(image, dir) -> { { name, is_dir } } | nil, reason ; nil = disc_hash.list_dir
  read_disc_file = nil, -- fun(image, path, offset, len) -> bytes | nil, reason ; nil = disc_hash.read_file
}

--- A disc image's trophy set id (the NPWR folder in its PS3_GAME/TROPDIR), per image path for the session: false when the
--- image has none. find_trophy_dir runs at every scan and every unlock check, and an image never changes its game.
local iso_packs = {}
--- Images whose trophy set has no user-side folder yet, already logged (once per image per session).
local iso_waiting_noted = {}
--- RPCS3 commands that found no trophy set, already logged (once per command per session).
local none_noted = {}
--- RPCS3 commands matched to a set by title, already logged (once per command per session).
local title_noted = {}
--- Installed trophy sets read this session, by folder (M.installed_sets).
local set_cache = {}
--- Raw scans done this session and their answers by path (M.raw_npcommid).
local raw_scans, raw_cache = 0, {}
--- Disc images whose PS3_GAME/TROPDIR/<set>/TROPHY.TRP exists, per image for the session (true / false).
local iso_trps = {}
--- Sets read from the game's own TROPHY.TRP, already logged (once per pack per session).
local trp_noted = {}

--- Where an RPCS3 install keeps dev_hdd0: `install/dev_hdd0`, or what its `config/vfs.yml` (older builds: `vfs.yml`)
--- says, since RPCS3 lets the user move it (`/dev_hdd0/: D:/PS3/dev_hdd0/`, `$(EmulatorDir)` = the install, or the
--- `$(EmulatorDir):` line when set). Returns a list, the default first. Text checks only, no path is logged.
function M.dev_hdd0_dirs(install)
  install = tostring(install):gsub("\\", "/"):gsub("/+$", "")
  local out, seen = {}, {}
  local function add(d)
    d = tostring(d):gsub("\\", "/"):gsub("/+$", "")
    if d ~= "" and not seen[d:lower()] then
      seen[d:lower()] = true
      out[#out + 1] = d
    end
  end
  add(install .. "/dev_hdd0")
  for _, name in ipairs({ "/config/vfs.yml", "/vfs.yml" }) do
    local text = utils.read_file(install .. name)
    if type(text) == "string" then
      local emu = install .. "/"
      local e = text:match("\n%s*%$%(EmulatorDir%)%s*:%s*([^\r\n]*)") or text:match("^%s*%$%(EmulatorDir%)%s*:%s*([^\r\n]*)")
      e = e and e:gsub("^[\"']", ""):gsub("[\"']%s*$", ""):gsub("%s+$", "") or ""
      if e ~= "" then emu = e:gsub("\\", "/"):gsub("/*$", "/") end
      local v = text:match("\n%s*/dev_hdd0/%s*:%s*([^\r\n]*)") or text:match("^%s*/dev_hdd0/%s*:%s*([^\r\n]*)")
      if v then
        v = v:gsub("^[\"']", ""):gsub("[\"']%s*$", ""):gsub("%s+$", "")
        v = v:gsub("%$%(EmulatorDir%)", function() return emu end)
        if v ~= "" then add(v) end
      end
    end
  end
  return out
end

--- Forget the per-session disc image answers (tests).
function M.reset_cache()
  iso_packs, iso_waiting_noted, none_noted, set_cache, title_noted = {}, {}, {}, {}, {}
  raw_scans, raw_cache = 0, {}
  iso_trps, trp_noted = {}, {}
end

--- Whether a disc image holds its set's TROPHY.TRP (PS3_GAME/TROPDIR/<id>/TROPHY.TRP). One folder read, once per session.
local function iso_has_trp(image, id)
  local key = image .. "|" .. id
  if iso_trps[key] ~= nil then return iso_trps[key] end
  local list_dir = M.deps.list_disc_dir or require("disc_hash").list_dir
  local ok, list = pcall(list_dir, image, "PS3_GAME/TROPDIR/" .. id)
  local found = false
  for _, e in ipairs(ok and type(list) == "table" and list or {}) do
    if not e.is_dir and tostring(e.name):upper() == "TROPHY.TRP" then found = true break end
  end
  iso_trps[key] = found
  return found
end

local function iso_pack(image)
  local hit = iso_packs[image]
  if hit ~= nil then return hit or nil end
  local list_dir = M.deps.list_disc_dir or require("disc_hash").list_dir
  local ok, list, why = pcall(list_dir, image, "PS3_GAME/TROPDIR")
  local id = false
  for _, e in ipairs(ok and type(list) == "table" and list or {}) do
    if e.is_dir and tostring(e.name):match("^NPWR%d+_%d+$") then
      id = e.name
      break
    end
  end
  iso_packs[image] = id
  -- No path or name: the set id is the game's public trophy list id.
  logger:info(string.format("RPCS3: disc image read, trophy set %s%s", id or "not found",
    id and "" or (" (" .. tostring(ok and (why or "no NPWR folder in PS3_GAME/TROPDIR") or "read error") .. ")")))
  return id or nil
end

local function file_exists(p)
  if not p or p == "" then return false end
  local ok, res = pcall(fs.is_file, p)
  if ok and res ~= nil then return res end
  local f = io.open(p, "rb")
  if f then f:close(); return true end
  return false
end

local function dir_exists(p)
  if not p or p == "" then return false end
  local ok, res = pcall(fs.is_directory, p)
  if ok and res ~= nil then return res end
  return false
end

local function list_entries(dir)
  if not dir or dir == "" then return {} end
  local ok, entries = pcall(fs.list, dir)
  if ok and type(entries) == "table" then return entries end
  return {}
end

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
  -- Sony timestamps in microseconds since 0001-01-01 or Unix epoch
  if high > 0x01000000 then
    -- Convert Windows/Sony filetime to Unix timestamp
    local unix_sec = math.floor((high * 4294967296 + low) / 1000000) - 11644473600
    if unix_sec > 0 and unix_sec < 2500000000 then return unix_sec end
  end
  return low > 0 and low or os.time()
end

--- XML text as plain text: the five named entities and numeric ones (&#39; &#x2019;), &amp; last so "&amp;lt;" stays "&lt;".
--- Before 0.7.9 &apos; and numeric entities were left in (a live LittleBigPlanet 2 name read "Da Vinci&apos;s Hideout").
local function utf8_char(cp)
  if cp < 0x80 then return string.char(cp) end
  if cp < 0x800 then return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64) end
  if cp < 0x10000 then return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64) end
  if cp < 0x110000 then
    return string.char(0xF0 + math.floor(cp / 262144), 0x80 + math.floor(cp / 4096) % 64, 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
  end
  return ""
end
function M.xml_text(s)
  s = tostring(s or "")
  s = s:gsub("&#[xX](%x+);", function(h) return utf8_char(tonumber(h, 16) or 0) end)
  s = s:gsub("&#(%d+);", function(d) return utf8_char(tonumber(d) or 0) end)
  s = s:gsub("&lt;", "<"):gsub("&gt;", ">"):gsub("&quot;", "\""):gsub("&apos;", "'"):gsub("&amp;", "&")
  return s
end

--- A stored set's names and descriptions with entities an older version left in, decoded in place. Returns true when
--- something changed (the caller saves).
function M.clean_stored_text(schema)
  local changed = false
  for _, a in ipairs(type(schema) == "table" and type(schema.achievements) == "table" and schema.achievements or {}) do
    for _, k in ipairs({ "name", "description" }) do
      local v = a[k]
      if type(v) == "string" and v:find("&[#%w]+;") then
        local c = M.xml_text(v)
        if c ~= v then a[k], changed = c, true end
      end
    end
  end
  return changed
end

--- Parses `<group id="...">` names from Sony's TROPCONF.SFM / TROP.SFM / TROP.XML into `{ [num_id] = name }`.
function M.parse_xml_groups(xml_text)
  local names = {}
  if type(xml_text) ~= "string" or #xml_text == 0 then return names end
  local pos = 1
  while true do
    local s, e, attrs, slash = xml_text:find("<group%s+([^>]-)(/?)>", pos)
    if not s then break end
    local id = tonumber(attrs:match('id="([^"]+)"'))
    if slash == "/" then
      if id and names[id] == nil then names[id] = "" end
      pos = e + 1
    else
      local ce = select(2, xml_text:find("</group>", e + 1, true))
      local block = xml_text:sub(s, ce or e)
      if id then
        local gname = block:match("<name>(.-)</name>")
        if gname then names[id] = M.xml_text(gname) elseif names[id] == nil then names[id] = "" end
      end
      pos = (ce or e) + 1
    end
  end
  return names
end

--- Builds a sorted Steam Achievement Sets `groups` list from trophy `group_id`s and XML group names, or nil if flat.
function M.build_xml_groups(achievements, group_names)
  local used = {}
  local has_dlc = false
  for _, a in ipairs(achievements or {}) do
    local gid = tonumber(a.group_id) or 0
    used[gid] = true
    if gid > 0 then has_dlc = true end
  end
  if not has_dlc then
    for _, a in ipairs(achievements or {}) do a.group_id = nil end
    return nil
  end
  local ids = {}
  for gid in pairs(used) do ids[#ids + 1] = gid end
  table.sort(ids)
  local groups = {}
  for _, gid in ipairs(ids) do
    local gname = type(group_names) == "table" and group_names[gid] or ""
    if gid == 0 then
      gname = ""
    elseif gname == "" then
      gname = "DLC " .. tostring(gid)
    end
    groups[#groups + 1] = {
      id = gid,
      name = gname,
      dlc_appid = 0,
      order = gid,
      kind = gid > 0 and "dlc" or "base",
    }
  end
  return groups
end

--- Parses TROPCONF.SFM XML file into canonical schema achievements
function M.parse_tropconf(xml_text, base_dir)
  if not xml_text or #xml_text == 0 then return nil, "empty xml" end

  local npcommid = xml_text:match("<npcommid>([^<]+)</npcommid>") or "NPWR_UNKNOWN"
  npcommid = npcommid:gsub("%s+", "")

  local group_names = M.parse_xml_groups(xml_text)
  local achievements = {}
  local base_uri = (base_dir or ""):gsub("\\", "/")
  if #base_uri > 0 and not base_uri:match("/$") then
    base_uri = base_uri .. "/"
  end

  -- Scan <trophy id="..." hidden="..." ttype="...">...</trophy>, and the self-closing <trophy ... /> of a real PS3 pack's
  -- TROPCONF.SFM (ids and types only; the names are in TROP.SFM, M.parse_set).
  local blocks, pos = {}, 1
  while true do
    local s, e, attrs, slash = xml_text:find("<trophy%s+([^>]-)(/?)>", pos)
    if not s then break end
    if slash == "/" then
      blocks[#blocks + 1] = "<trophy " .. attrs .. ">"
      pos = e + 1
    else
      local ce = select(2, xml_text:find("</trophy>", e + 1, true))
      blocks[#blocks + 1] = xml_text:sub(s, ce or e)
      pos = (ce or e) + 1
    end
  end
  for _, trophy_block in ipairs(blocks) do
    local id = trophy_block:match('id="([^"]+)"')
    local gid = tonumber(trophy_block:match('gid="([^"]+)"')) or 0
    local hidden = trophy_block:match('hidden="([^"]+)"') == "yes"
    local ttype = (trophy_block:match('ttype="([^"]+)"') or "B"):upper()
    local name = trophy_block:match("<name>(.-)</name>") or ("Trophy " .. tostring(id))
    local detail = trophy_block:match("<detail>(.-)</detail>") or ""

    -- Clean XML entities
    name = M.xml_text(name)
    detail = M.xml_text(detail)

    local metrics = TROPHY_METRICS[ttype] or TROPHY_METRICS.B
    local icon_path = #base_uri > 0 and (base_uri .. "TROP" .. tostring(id) .. ".PNG") or ""
    local icon_url = #icon_path > 0 and ("file:///" .. icon_path) or ""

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

  local groups = M.build_xml_groups(achievements, group_names)
  local title_name = xml_text:match("<title%-name>%s*(.-)%s*</title%-name>")
  return {
    title_id = npcommid,
    -- The set's own title (TROPCONF.SFM <title-name>): a provider matches it better than a shortcut name the user typed.
    title_name = title_name and M.xml_text(title_name) or nil,
    total = #achievements,
    achievements = achievements,
    groups = groups,
  }
end

--- PS3 / Vita system language numbers (CellSysutilLang, SCE_SYSTEM_PARAM_LANG: the same list), by the name RPCS3's
--- config.yml writes (`System:` / `Language: English (US)`). Vita3K (`sys-lang`) and shadPS4 (`consoleLanguage`) store
--- the number itself.
M.LANGUAGES = {
  ["japanese"] = 0, ["english (us)"] = 1, ["english"] = 1, ["french"] = 2, ["spanish"] = 3, ["german"] = 4,
  ["italian"] = 5, ["dutch"] = 6, ["portuguese (portugal)"] = 7, ["portuguese"] = 7, ["russian"] = 8, ["korean"] = 9,
  ["chinese (traditional)"] = 10, ["chinese (simplified)"] = 11, ["finnish"] = 12, ["swedish"] = 13, ["danish"] = 14,
  ["norwegian"] = 15, ["polish"] = 16, ["portuguese (brazil)"] = 17, ["english (uk)"] = 18, ["turkish"] = 19,
}

--- The console language an RPCS3 install is set to (its config.yml), as a number, or nil (then the default names).
function M.rpcs3_language(install)
  for _, f in ipairs({ "/config/config.yml", "/config.yml" }) do
    local text = file_exists(install .. f) and utils.read_file(install .. f) or nil
    local v = type(text) == "string" and text:match("\n%s+Language:%s*([^\r\n]-)%s*[\r\n]") or nil
    if v then return M.LANGUAGES[v:gsub("^[\"']", ""):gsub("[\"']$", ""):lower()] end
  end
  return nil
end

--- The names files an emulator reads, best first: the language's own (TROP_01.SFM), then the default (TROP.SFM).
function M.names_files(lang, ext)
  ext = ext or "SFM"
  local out = {}
  if type(lang) == "number" and lang >= 0 and lang <= 99 then out[1] = string.format("TROP_%02d.%s", lang, ext) end
  out[#out + 1] = "TROP." .. ext
  return out
end

--- A set from its TROPCONF.SFM and, when that has no names (a real PS3 or Vita pack: ids and types only), its TROP.SFM
--- (the default language's names, details and `<title-name>`). `sfm_text` may be nil. Returns parse_tropconf's table.
function M.parse_set(conf_text, sfm_text, base_dir)
  local parsed, err = M.parse_tropconf(conf_text, base_dir)
  if not parsed then return nil, err end
  if type(sfm_text) ~= "string" or sfm_text == "" then return parsed end
  local names = M.parse_tropconf(sfm_text, nil)
  if not names then return parsed end
  if parsed.total == 0 and names.total > 0 then
    -- TROPCONF.SFM unreadable as a list: TROP.SFM carries the same ids and types.
    local again = M.parse_tropconf(sfm_text, base_dir)
    again.title_id = parsed.title_id ~= "NPWR_UNKNOWN" and parsed.title_id or again.title_id
    return again
  end
  -- The names file wins whenever it carries names (RPCS3 installs it as TROPCONF.SFM; Vita3K reads names from it).
  if sfm_text:find("<name>", 1, true) then
    local by_id = {}
    for _, a in ipairs(names.achievements) do by_id[tostring(tonumber(a.id) or a.id)] = a end
    for _, a in ipairs(parsed.achievements) do
      local hit = by_id[tostring(tonumber(a.id) or a.id)]
      if hit then a.name, a.description = hit.name, hit.description end
    end
    local sfm_groups = M.parse_xml_groups(sfm_text)
    if type(parsed.groups) == "table" then
      for _, g in ipairs(parsed.groups) do
        if g.id > 0 and type(sfm_groups[g.id]) == "string" and #sfm_groups[g.id] > 0 then
          g.name = sfm_groups[g.id]
        end
      end
    end
  end
  parsed.title_name = names.title_name or parsed.title_name
  return parsed
end

--- Unlocked trophies in a TROPUSR.DAT (RPCS3's format, achievement_files.lua):
--- id ("0" and "000") -> { unlocked_time }.
function M.parse_tropusr(binary_data)
  return require("achievement_files").rpcs3_unlocked(binary_data)
end

--- Locates the trophy directory and user unlock file for a given RPCS3 game path.
--- Returns a table { schema_dir = ..., unlocks_path = ..., pack_id = ... } with metatable __tostring.
--- A raw scan of a game file's first bytes for `<npcommid>NPWR...</npcommid>`, when the image's file system cannot be read
--- (a PS3 game's TROPHY.TRP keeps TROPCONF.SFM as plain XML: PlayniteAchievements' Rpcs3NpCommIdExtractor scans the same
--- way, 100 MB). Bounded: RAW_SCAN_BYTES per file, MAX_RAW_SCANS files per session; the answer is kept per path.
M.RAW_SCAN_BYTES = 32 * 1024 * 1024
M.MAX_RAW_SCANS = 10
function M.raw_npcommid(path)
  local hit = raw_cache[path]
  if hit ~= nil then return hit or nil, "cached" end
  if raw_scans >= M.MAX_RAW_SCANS then return nil, "budget" end
  local f = io.open(path, "rb")
  if not f then return nil, "unreadable" end
  raw_scans = raw_scans + 1
  local id, read, tail = nil, 0, ""
  while read < M.RAW_SCAN_BYTES do
    local chunk = f:read(math.min(1024 * 1024, M.RAW_SCAN_BYTES - read))
    if not chunk or #chunk == 0 then break end
    read = read + #chunk
    local buf = tail .. chunk
    id = buf:match("<npcommid>%s*(NPWR%d%d%d%d%d_%d%d)%s*</npcommid>")
    if id then break end
    tail = buf:sub(-64)
  end
  f:close()
  raw_cache[path] = id or false
  return id, id and "found" or (read >= M.RAW_SCAN_BYTES and "cap" or "none")
end

--- RPCS3's games.yml (serial -> game folder or image), read from an install's `config/games.yml` (older: `games.yml`).
--- Lines `BLES01039: D:/PS3/Game/` (quotes optional). Returns { [serial] = path }.
function M.games_yml(install)
  local out = {}
  for _, name in ipairs({ "/config/games.yml", "/games.yml" }) do
    local text = utils.read_file(install .. name)
    if type(text) == "string" then
      for line in text:gmatch("[^\r\n]+") do
        local serial, path = line:match("^%s*([A-Z][A-Z][A-Z][A-Z]%d%d%d%d%d)%s*:%s*(.-)%s*$")
        if serial and path and path ~= "" then
          path = path:gsub("^[\"']", ""):gsub("[\"']$", ""):gsub("\\", "/"):gsub("/+$", "")
          out[serial] = path
        end
      end
    end
  end
  return out
end

--- The first NPWR... set folder name under a game folder's TROPDIR (the folder itself or its PS3_GAME), or nil; second,
--- that set's TROPHY.TRP when the folder has one (the list before RPCS3 installs the set).
local function tropdir_id(game_dir)
  for _, d in ipairs({ game_dir .. "/TROPDIR", game_dir .. "/PS3_GAME/TROPDIR" }) do
    for _, e in ipairs(list_entries(d)) do
      local n = tostring(type(e) == "table" and (e.name or e.path) or e):gsub("\\", "/"):match("([^/]+)$") or ""
      if n:match("^NPWR%d+_%d+$") then
        local trp = d .. "/" .. n .. "/TROPHY.TRP"
        return n, file_exists(trp) and trp or nil
      end
    end
  end
  return nil
end

--- Whether a game folder's PARAM.SFO (PS3_GAME/PARAM.SFO, or the folder's own) carries `serial` as its TITLE_ID: RPCS3
--- boots `%RPCS3_GAMEID%:<serial>` by that id, and games.yml may list the folder under another serial (a regional copy).
local function sfo_has_serial(game_dir, serial)
  -- games.yml may list a disc image itself: its PARAM.SFO is read from inside it.
  if game_dir:lower():match("%.iso$") then
    if not file_exists(game_dir) then return false end
    local read = M.deps.read_disc_file or require("disc_hash").read_file
    local ok, data = pcall(read, game_dir, "PS3_GAME/PARAM.SFO")
    return ok and type(data) == "string" and #data < 64 * 1024 and data:find(serial, 1, true) ~= nil
  end
  for _, f in ipairs({ game_dir .. "/PS3_GAME/PARAM.SFO", game_dir .. "/PARAM.SFO" }) do
    if file_exists(f) then
      local data = utils.read_file(f)
      if type(data) == "string" and #data < 64 * 1024 and data:find(serial, 1, true) then return true end
    end
  end
  return false
end

--- Every trophy set installed under RPCS3's user trophy folders: { id, title, dir, unlocked }. The title comes from the
--- set's TROPCONF.SFM (`<title-name>`), the unlock count from its TROPUSR.DAT. Read once per folder per session.
function M.installed_sets(user_roots)
  local out, seen = {}, {}
  for _, root in ipairs(user_roots or {}) do
    for _, e in ipairs(list_entries(root)) do
      local name = tostring(type(e) == "table" and (e.name or e.path) or e):gsub("\\", "/"):match("([^/]+)$") or ""
      local dir = root .. "/" .. name
      if name:match("^NPWR%d+_%d+$") and not seen[dir] then
        seen[dir] = true
        local hit = set_cache[dir]
        if hit == nil then
          hit = false
          local text = file_exists(dir .. "/TROPCONF.SFM") and utils.read_file(dir .. "/TROPCONF.SFM") or nil
          if type(text) == "string" then
            local title = text:match("<title%-name>%s*(.-)%s*</title%-name>")
            -- A real set keeps its title in TROP.SFM only.
            if not title and file_exists(dir .. "/TROP.SFM") then
              title = (utils.read_file(dir .. "/TROP.SFM") or ""):match("<title%-name>%s*(.-)%s*</title%-name>")
            end
            title = title and M.xml_text(title) or nil
            local unlocked = 0
            local dat = file_exists(dir .. "/TROPUSR.DAT") and utils.read_file(dir .. "/TROPUSR.DAT") or nil
            if dat then
              local okc, map = pcall(require("achievement_files").rpcs3_unlocked, dat)
              if okc and type(map) == "table" then for _ in pairs(map) do unlocked = unlocked + 1 end end
            end
            hit = { id = name, title = title or "", dir = dir, unlocked = unlocked, unlock_file = dat ~= nil }
          end
          set_cache[dir] = hit
        end
        if hit then out[#out + 1] = hit end
      end
    end
  end
  return out
end

--- `hint` (optional): { names = { shortcut name, ... }, pack_id = "NPWR..." (a set id already known, e.g. stored) }.
--- The names let a game whose files give no set id be matched to an installed set by title (trophy_match.lua).
function M.find_trophy_dir(cmd, launch_options, hint)
  local full = (tostring(cmd or "") .. " " .. tostring(launch_options or "")):gsub("\\", "/")
  
  -- Scan quoted arguments or file tokens
  local candidates = {}
  for q in full:gmatch('"([^"]+)"') do
    candidates[#candidates + 1] = q
  end
  for token in full:gmatch("(%S+)") do
    candidates[#candidates + 1] = (token:gsub('"', ''))
  end

  local schema_dir = nil
  local pack_id = nil
  -- The game's own trophy pack (TROPDIR/<set>/TROPHY.TRP in a game folder): the list before RPCS3 installs the set.
  local trp_file = nil
  -- Only an RPCS3 command reads disc images or matches by title: rpcs3 named, or a PS3 game's files. Without this every
  -- shortcut with an .iso was opened as a PS3 image (a GameCube one logged "RPCS3: disc image read"), and a PC game
  -- named like a PS3 set could have taken its trophies.
  local rpcs3_cmd = (function()
    local l = full:lower()
    return l:find("rpcs3", 1, true) ~= nil or l:find("eboot%.bin") ~= nil or l:find("ps3_game", 1, true) ~= nil
      or l:find("dev_hdd0", 1, true) ~= nil
  end)()
  if type(hint) == "table" and type(hint.pack_id) == "string" and hint.pack_id:match("^NPWR%d+_%d+$") then pack_id = hint.pack_id end

  -- 1. Look for game-side TROPDIR and NPWR* child
  for _, p in ipairs(candidates) do
    local s = p:lower()
    if s:find("eboot%.bin") or s:find("ps3_game") or s:find("npwr") then
      local dir = p:match("^(.*)[/\\][^/\\]+$") or p
      local game_dir = dir
      if game_dir:lower():match("[/\\]usrdir$") then
        game_dir = game_dir:match("^(.*)[/\\][^/\\]+$") or game_dir
      end
      local subpaths = {
        game_dir .. "/TROPDIR",
        dir .. "/TROPDIR",
        game_dir .. "/PS3_GAME/TROPDIR",
        dir .. "/PS3_GAME/TROPDIR",
        dir .. "/../TROPDIR",
        dir .. "/../../TROPDIR",
        dir,
        game_dir,
      }
      for _, sp in ipairs(subpaths) do
        -- Check if direct child matching ^NPWR%d+_%d+$ exists
        for _, e in ipairs(list_entries(sp)) do
          local name = type(e) == "table" and (e.name or e.path) or tostring(e)
          name = tostring(name):gsub("\\", "/"):match("([^/]+)$") or tostring(name)
          if name:match("^NPWR%d+_%d+$") then
            pack_id = pack_id or name
            local child_path = sp .. "/" .. name
            if file_exists(child_path .. "/TROPCONF.SFM") then
              schema_dir = child_path
              pack_id = name
              break
            end
            if not trp_file and file_exists(child_path .. "/TROPHY.TRP") then trp_file = child_path .. "/TROPHY.TRP" end
          end
        end
        if schema_dir then break end

        -- Check if TROPCONF.SFM exists directly in sp (colocated/flat layout)
        if file_exists(sp .. "/TROPCONF.SFM") then
          schema_dir = sp
          pack_id = sp:match("(NPWR%d+_%d+)")
          break
        end
      end
      if schema_dir then break end
    end
  end

  -- If pack_id wasn't in directory name, inspect TROPCONF.SFM if we have schema_dir
  if schema_dir and not pack_id and file_exists(schema_dir .. "/TROPCONF.SFM") then
    local content = utils.read_file(schema_dir .. "/TROPCONF.SFM")
    if content then
      local mid = content:match("<npcommid>([^<]+)</npcommid>")
      if mid then pack_id = mid:gsub("%s+", ""):match("(NPWR%d+_%d+)") end
    end
  end

  -- A disc image (RPCS3 boots a PS3 .iso): no game folder to look in, so the set id is read from the image's
  -- PS3_GAME/TROPDIR. RPCS3 installs that set user-side on the game's first boot, where the split layout below finds the
  -- schema and the unlocks (Sparks, 0.7.6-beta: "I get the achievement on rpcs3 but not steam").
  -- A PS3 serial (BLES01039: 4 letters, 5 digits) in the command, or the game file RPCS3's games.yml lists under a serial:
  -- the set id from that game's TROPDIR, in the command's folder or RPCS3's dev_hdd0/game (PlayniteAchievements'
  -- Rpcs3SerialNpwrBridge).
  local serial_via
  local yml_iso -- a disc image games.yml names for the serial
  if rpcs3_cmd and not schema_dir and not pack_id then
    local installs = {}
    for _, p in ipairs(candidates) do
      local base = p:match("([^/\\]+)$") or p
      if base:lower():find("rpcs3", 1, true) then installs[#installs + 1] = (p:match("^(.*)[/\\][^/\\]+$") or p) end
    end
    local serials, seen_serial = {}, {}
    local function add_serial(sr) if sr and not seen_serial[sr] then seen_serial[sr] = true serials[#serials + 1] = sr end end
    for sr in full:upper():gmatch("%f[%w]([A-Z][A-Z][A-Z][A-Z]%d%d%d%d%d)%f[%W]") do add_serial(sr) end
    local yml_paths = {}
    for _, inst in ipairs(installs) do
      for sr, path in pairs(M.games_yml(inst)) do
        yml_paths[sr] = path
        for _, c in ipairs(candidates) do
          local cl, pl = c:lower(), path:lower()
          if cl == pl or cl:sub(1, #pl + 1) == pl .. "/" then add_serial(sr) end
        end
      end
    end
    for _, sr in ipairs(serials) do
      local dirs = {}
      if yml_paths[sr] then dirs[#dirs + 1] = yml_paths[sr] end
      for _, inst in ipairs(installs) do
        for _, d in ipairs(M.dev_hdd0_dirs(inst)) do dirs[#dirs + 1] = d .. "/game/" .. sr end
      end
      -- games.yml listing the game under another serial: the folder whose PARAM.SFO carries this one.
      if not yml_paths[sr] then
        for other, path in pairs(yml_paths) do
          if other ~= sr and sfo_has_serial(path, sr) then dirs[#dirs + 1] = path serial_via = "param.sfo" break end
        end
      end
      for _, d in ipairs(dirs) do
        local id, trp
        if d:lower():match("%.iso$") then
          -- games.yml listing the disc image itself: the set id from inside it (its TROPHY.TRP, below).
          if file_exists(d) then
            id = iso_pack(d)
            if id then yml_iso = d end
          end
        else
          id, trp = tropdir_id(d)
        end
        if id then
          pack_id, serial_via = id, serial_via or "serial"
          trp_file = trp_file or trp
          break
        end
      end
      if pack_id then break end
    end
  end

  local iso_image, raw_why = yml_iso, nil
  if rpcs3_cmd and not schema_dir and not pack_id then
    for _, p in ipairs(candidates) do
      if p:lower():match("%.iso$") and file_exists(p) then
        local id = iso_pack(p)
        if not id then
          -- The image's file system could not be read: its first bytes, for the trophy archive's plain <npcommid>.
          id, raw_why = M.raw_npcommid(p)
        end
        if id then
          pack_id, iso_image = id, p
          break
        end
      end
    end
  end

  -- User-side trophy roots (TROPUSR.DAT, and the schema when the game side has none)
  local user_roots = {}
  local seen_roots = {}
  local function add_root(r)
    r = r:gsub("\\", "/"):gsub("/+$", "")
    if not seen_roots[r] then
      seen_roots[r] = true
      user_roots[#user_roots + 1] = r
    end
  end

  local function add_home(home_dir)
    for _, e in ipairs(list_entries(home_dir)) do
      local uname = type(e) == "table" and (e.name or e.path) or tostring(e)
      uname = tostring(uname):gsub("\\", "/"):match("([^/]+)$") or tostring(uname)
      add_root(home_dir .. "/" .. uname .. "/trophy")
    end
    add_root(home_dir .. "/00000001/trophy")
  end

  for _, p in ipairs(candidates) do
    -- A path inside the emulator's own dev_hdd0 (a game, a save): the install is the folder above it.
    local dev_hdd0 = p:match("^(.-[/\\]dev_hdd0)")
    if dev_hdd0 then add_home(dev_hdd0:gsub("\\", "/") .. "/home") end

    -- The emulator itself (rpcs3.exe, rpcs3-linux.AppImage): the folder holding it is the portable install.
    -- Only the file name counts, so a game stored under a folder called "rpcs3" is not mistaken for it.
    local base = p:match("([^/\\]+)$") or p
    if base:lower():find("rpcs3") and not dev_hdd0 then
      for _, d in ipairs(M.dev_hdd0_dirs((p:match("^(.*)[/\\][^/\\]+$") or p))) do add_home(d .. "/home") end
    end
  end

  -- Per-user installs: %APPDATA%/rpcs3, ~/.config/rpcs3, Flatpak ~/.var/app/net.rpcs3.RPCS3/config/rpcs3
  for _, install in ipairs(require("platform").locate({ "rpcs3", "RPCS3" }, dir_exists)) do
    for _, d in ipairs(M.dev_hdd0_dirs(install)) do add_home(d .. "/home") end
  end

  -- Split layout: the game-side NPWR folder named the pack, the schema lives in the user-side trophy root
  if not schema_dir and pack_id then
    for _, root in ipairs(user_roots) do
      if file_exists(root .. "/" .. pack_id .. "/TROPCONF.SFM") then
        schema_dir = root .. "/" .. pack_id
        break
      end
    end
  end

  -- Flat layout: a trophy root that is itself the pack (TROPCONF.SFM directly inside)
  if not schema_dir then
    for _, root in ipairs(user_roots) do
      if file_exists(root .. "/TROPCONF.SFM") then
        schema_dir = root
        pack_id = pack_id or root:match("(NPWR%d+_%d+)")
        break
      end
    end
  end

  -- By title, when the game's files gave no set id, or a set id RPCS3 has not installed (a regional copy): the shortcut's
  -- name and the game file's name against every installed set's title, a certain match only (trophy_match.lua).
  local title_why
  if rpcs3_cmd and not schema_dir then
    local names = {}
    for _, n in ipairs(type(hint) == "table" and type(hint.names) == "table" and hint.names or {}) do names[#names + 1] = n end
    for _, c in ipairs(candidates) do
      local b = c:match("([^/\\]+)%.[Ii][Ss][Oo]$")
      if b then names[#names + 1] = b end
    end
    local set, why = require("trophy_match").best(names, M.installed_sets(user_roots))
    title_why = why
    if set then
      schema_dir, pack_id = set.dir, set.id
      if not title_noted[full] then
        title_noted[full] = true
        logger:info(string.format("RPCS3: trophy set %s matched by title (%d unlocked, unlock file=%s)", set.id, set.unlocked,
          set.unlock_file and "yes" or "no"))
      end
    end
  end

  -- Not installed by RPCS3 yet, but the game's own TROPHY.TRP is there (a game folder's TROPDIR, or inside the .iso): the
  -- list and icons come from it (all locked); the unlocks file RPCS3 will write is where the observer looks.
  -- Sparks, 0.7.8-beta: a game added to Steam showed no list until RPCS3 had booted it once.
  if not schema_dir and pack_id then
    local trp
    if trp_file then
      trp = { kind = "range", path = trp_file }
    elseif iso_image and iso_has_trp(iso_image, pack_id) then
      trp = { kind = "disc", image = iso_image, path = "PS3_GAME/TROPDIR/" .. pack_id .. "/TROPHY.TRP" }
    end
    if trp then
      for _, c in ipairs(candidates) do
        local base = c:match("([^/]+)$") or c
        if base:lower():find("rpcs3", 1, true) then
          trp.lang = M.rpcs3_language(c:match("^(.*)/[^/]+$") or c)
          if trp.lang then break end
        end
      end
      if not trp_noted[pack_id] then
        trp_noted[pack_id] = true
        logger:info(string.format("RPCS3: trophy set %s read from the game's own TROPHY.TRP (%s): RPCS3 has not installed it "
          .. "yet, so the list shows locked until the game's first boot", pack_id, trp.kind == "disc" and "disc image" or "game folder"))
      end
      local unlocks_path = #user_roots > 0 and (user_roots[1] .. "/" .. pack_id .. "/TROPUSR.DAT") or nil
      local res = { schema_dir = nil, trp = trp, unlocks_path = unlocks_path, pack_id = pack_id }
      return setmetatable(res, {
        __tostring = function() return "" end,
        __concat = function(a, b) return tostring(a) .. tostring(b) end,
      })
    end
  end

  if not schema_dir then
    if iso_image and not iso_waiting_noted[iso_image] then
      iso_waiting_noted[iso_image] = true
      logger:info(string.format("RPCS3: trophy set %s from the disc image is not installed in any RPCS3 user folder yet "
        .. "(%d trophy roots looked at): start the game once in RPCS3", pack_id, #user_roots))
    end
    -- An RPCS3 command that found nothing: once per command, what was looked at (counts and kinds, no path, no name).
    -- Before, the source's "supports" check said no silently (Sparks, 0.7.7-beta: "Achievements missing" and no line).
    local low = full:lower()
    if low:find("rpcs3", 1, true) and not iso_image and not none_noted[full] then
      none_noted[full] = true
      local iso_seen = false
      for _, c in ipairs(candidates) do
        if c:lower():match("%.iso$") and file_exists(c) then iso_seen = true end
      end
      local kind = (low:find("%.iso[\"%s]") or low:find("%.iso$")) and ("iso (file found=" .. (iso_seen and "yes" or "no") .. ")")
        or low:find("eboot%.bin") and "eboot" or low:find("ps3_game") and "game folder" or "none"
      local roots_found, sets = 0, 0
      for _, root in ipairs(user_roots) do
        local entries = list_entries(root)
        if #entries > 0 then roots_found = roots_found + 1 end
        for _, e in ipairs(entries) do
          local n = tostring(type(e) == "table" and (e.name or e.path) or e):gsub("\\", "/"):match("([^/]+)$") or ""
          if n:match("^NPWR%d+_%d+$") then sets = sets + 1 end
        end
      end
      logger:info(string.format("RPCS3: no trophy set for a shortcut (game file=%s, set id=%s, trophy roots=%d, with entries=%d, "
        .. "installed sets=%d, title match=%s, raw scan=%s, os=%s)", kind, pack_id and "yes" or "no", #user_roots, roots_found,
        sets, tostring(title_why or "not tried"), tostring(raw_why or "not needed"), require("platform").os_name()))
    end
    return nil
  end

  local unlocks_path = nil
  if pack_id then
    for _, root in ipairs(user_roots) do
      local cand_usr = root .. "/" .. pack_id .. "/TROPUSR.DAT"
      if file_exists(cand_usr) then
        unlocks_path = cand_usr
        break
      end
    end
  end

  -- Fallback for colocated layouts
  if not unlocks_path and file_exists(schema_dir .. "/TROPUSR.DAT") then
    unlocks_path = schema_dir .. "/TROPUSR.DAT"
  end

  -- Target path for user unlocks even if TROPUSR.DAT does not exist yet
  if not unlocks_path and pack_id and #user_roots > 0 then
    unlocks_path = user_roots[1] .. "/" .. pack_id .. "/TROPUSR.DAT"
  end

  local res = {
    schema_dir = schema_dir,
    unlocks_path = unlocks_path,
    pack_id = pack_id,
  }
  setmetatable(res, {
    __tostring = function() return schema_dir end,
    __concat = function(a, b) return tostring(a) .. tostring(b) end,
  })

  return res
end

--- A trophy pack's bytes reader for find_trophy_dir's `trp` ({ kind = "range", path } | { kind = "disc", image, path }).
local function trp_reader(trp)
  if trp.kind == "disc" then
    local read = M.deps.read_disc_file or require("disc_hash").read_file
    return function(offset, len) return (read(trp.image, trp.path, offset, len)) end
  end
  return require("trophy_pack_icons").file_reader(trp.path)
end

--- The list in a PS3 game's own TROPHY.TRP (PlayniteAchievements' TrpArchiveReader reads the same entries): parse_tropconf
--- of its TROPCONF.SFM (plain XML on PS3), names from TROP.SFM when TROPCONF.SFM has none, and each TROP###.PNG named as
--- a pending icon (emu_icons). Returns parse_tropconf's table plus `icon_src`, or nil and why.
function M.read_trp_set(trp)
  local read_at = trp_reader(trp)
  local index, err = require("trophy_pack_icons").trp_index(read_at)
  if not index then return nil, err end
  local conf = index["TROPCONF.SFM"]
  if not conf then return nil, "no TROPCONF.SFM in the pack" end
  local text = read_at(conf.offset, conf.size)
  if type(text) ~= "string" or text == "" then return nil, "TROPCONF.SFM unreadable" end
  -- Names and title: TROPCONF.SFM carries them in some packs; a real PS3 pack keeps them in TROP.SFM only.
  local sfm
  for _, name in ipairs(M.names_files(trp.lang)) do
    if index[name] then sfm = read_at(index[name].offset, index[name].size) break end
  end
  local parsed, perr = M.parse_set(text, sfm, nil)
  if not parsed then return nil, perr end
  if parsed.total == 0 then return nil, "no trophy in the pack" end
  local icon_src = {}
  for _, a in ipairs(parsed.achievements) do
    local e = index[string.format("TROP%03d.PNG", tonumber(a.id) or -1)]
    if e then
      icon_src[tostring(a.id)] = trp.kind == "disc"
        and { kind = "disc", image = trp.image, path = trp.path, offset = e.offset, size = e.size }
        or { kind = "range", path = trp.path, offset = e.offset, size = e.size }
    end
    a.icon, a.icon_locked = "", ""
  end
  parsed.icon_src = next(icon_src) ~= nil and icon_src or nil
  return parsed
end

--- Main entry point for RPCS3 shortcuts
function M.get_or_fetch(shortcut_appid)
  local s_appid = tonumber(shortcut_appid) or 0
  if s_appid <= 0 then return nil, "invalid shortcut_appid" end

  local store_mod = M.deps.store or store
  local sp_mod = M.deps.steam_paths or steam_paths
  local sc_mod = M.deps.shortcuts or shortcuts

  -- 1. Check existing state in achievements.json
  local st = store_mod.get_state(s_appid)
  -- A set stored with data: icons and no sources (0.7.8-0.8.0) is rebuilt once from the game's files (ADR-0125: files).
  if st and st.schema and st.schema.ps3_title_id and not require("emu_icons").needs_rebuild(st.schema) then
    -- A stored set whose icons are still file:/// (before 0.7.9) or not all converted yet: the next batch. Names an older
    -- version stored with entities in them are decoded once.
    if M.clean_stored_text(st.schema) and not require("emu_icons").due(st.schema) then
      store_mod.save_schema_and_sync(s_appid, st.schema_appid, st.schema, st.unlocks or {}, st.source)
    end
    return require("emu_icons").refresh_stored(store_mod, s_appid, st, "RPCS3")
  end

  -- 2. Resolve shortcut
  local paths = sp_mod.resolve()
  if not paths or not paths.shortcuts then return nil, "missing shortcuts path" end

  local list = sc_mod.parse(paths.shortcuts) or {}
  local sc = nil
  for _, entry in ipairs(list) do
    if entry.appid == s_appid then
      sc = entry
      break
    end
  end

  if not sc then return nil, "shortcut not found" end

  local full_cmd = (tostring(sc.exe or "") .. " " .. tostring(sc.launch_options or "")):lower()
  if not full_cmd:find("rpcs3") and not full_cmd:find("ps3_game") and not full_cmd:find("eboot%.bin") then
    return nil, "not an rpcs3 shortcut"
  end

  -- 3. Locate Trophy Directory
  local trop = M.find_trophy_dir(sc.exe, sc.launch_options, { names = { sc.name, sc.appname } })
  if not trop then
    logger:info(string.format("RPCS3: no trophy folder found (os=%s)", require("platform").os_name()))
    return nil, "rpcs3 trophy directory not found"
  end

  local schema_dir = type(trop) == "table" and trop.schema_dir or trop
  local unlocks_path = type(trop) == "table" and trop.unlocks_path or (trop .. "/TROPUSR.DAT")

  -- 4. Parse TROPCONF.SFM: RPCS3's installed copy, or the game's own TROPHY.TRP before the first boot
  local parsed_schema, err
  if type(trop) == "table" and trop.trp then
    parsed_schema, err = M.read_trp_set(trop.trp)
    if not parsed_schema then
      logger:info(string.format("RPCS3: the game's TROPHY.TRP could not be read (%s)", tostring(err)))
      return nil, err
    end
  else
    local sfm_text = utils.read_file(schema_dir .. "/TROPCONF.SFM")
    if not sfm_text then
      return nil, "cannot read TROPCONF.SFM"
    end
    local names_text = file_exists(schema_dir .. "/TROP.SFM") and utils.read_file(schema_dir .. "/TROP.SFM") or nil
    parsed_schema, err = M.parse_set(sfm_text, names_text, schema_dir)
    if not parsed_schema then return nil, err end
  end

  -- 5. Parse TROPUSR.DAT (may be absent if no trophies earned yet)
  local usr_data = (unlocks_path and file_exists(unlocks_path)) and utils.read_file(unlocks_path) or nil
  local unlocks = usr_data and M.parse_tropusr(usr_data) or {}
  if not usr_data then
    logger:info("RPCS3: the trophy list is there but no unlock file yet (TROPUSR.DAT): no trophy earned in RPCS3 for this game yet")
  end

  local schema = {
    ps3_title_id = parsed_schema.title_id,
    native_appid = 0,
    title = sc.name or sc.appname or parsed_schema.title_id,
    set_title = parsed_schema.title_name,
    total = parsed_schema.total,
    fetched_at = os.time(),
    achievements = parsed_schema.achievements,
    groups = parsed_schema.groups,
    icon_src = parsed_schema.icon_src,
    from_trp = (type(trop) == "table" and trop.trp ~= nil) or nil,
  }

  -- 6. Save in achievements_store (atomic sync). Icons as data: URLs (Steam refuses file:///), the stored set's
  -- converted icons and provider rarity kept, unlocks already stored for this set kept.
  local schema_key = "ps3_" .. tostring(parsed_schema.title_id)
  local old = st and st.schema_appid == schema_key and st.schema or nil
  if old then
    for id, info in pairs(st.unlocks or {}) do if unlocks[id] == nil then unlocks[id] = info end end
  end
  local icons = require("emu_icons").describe(require("emu_icons").apply(schema, old))
  store_mod.save_schema_and_sync(s_appid, schema_key, schema, unlocks, "rpcs3")
  if icons then logger:info(string.format("RPCS3: set %s for shortcut %d: %s", schema.ps3_title_id, s_appid, icons)) end

  local final_state = store_mod.get_state(s_appid) or {}
  final_state.schema = schema
  final_state.unlocks = unlocks

  logger:info(string.format(
    "RPCS3: loaded '%s' (TitleID %s) for shortcut %d: %d trophies, %d unlocked",
    schema.title, parsed_schema.title_id, s_appid, schema.total, count_keys(unlocks)
  ))

  return final_state
end

return M
