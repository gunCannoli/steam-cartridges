--- steam-cartridges - Vita3K Local PlayStation Vita Trophy Provider.
---
--- Trophies for games launched through Vita3K, read from the emulator's own files (no sign-in, no network, same on
--- Windows and Linux). Layout (PlayniteAchievements' Vita3K provider, MIT, and Vita3K's own source):
---   data root      <Vita3K folder>/portable/fs            when a `portable` folder sits next to the exe
---                  config.yml `pref-path`                 else, when set
---                  %APPDATA%/Vita3K/Vita3K                else (Linux: ~/.local/share/Vita3K/Vita3K, Flatpak too)
---   definitions    ux0/user/<id>/trophy/conf/<NPWR>/TROPCONF.SFM + TROPnnn.PNG  (Vita3K copies them out of the game's
---                  TROPHY.TRP on its first boot: a game never booted has none, and says so)
---   progress       ux0/user/<id>/trophy/data/<NPWR>/TROPUSR.DAT  (Vita3K's OWN 1648-byte little-endian record, not
---                  Sony's: magic 0x12D5819A, unlocked bitset 4 x u32 at +4, trophy count u32 at +0x28, unlock times
---                  128 x u64 (Unix seconds) at +0x70)
---   NPWR of a game ux0/app/<PCSxnnnnn>/sce_sys/trophy/<NPWR>/
--- The title id (PCSx#####) comes from the shortcut's command line (Vita3K's `-r <title id>`, or any title-id token in a
--- path), else from a .vpk's sce_sys/param.sfo (TITLE_ID); with none, or an app that ships no set, the game's name is
--- matched to the user's installed sets by title (trophy_match.lua). The user: config.yml's `user-id` when its folder
--- exists, else the user folders in name order (Vita3K's own fallback, app.cpp init_user). All after PlayniteAchievements'
--- Vita3K provider (Vita3KTitleIdResolver, Vita3KInstallationContext, MatchConfFolderByName).

local utils       = require("utils")
local fs          = require("fs")
local logger      = require("logger")
local platform    = require("platform")
local steam_paths = require("steam_paths")
local shortcuts   = require("shortcuts")
local store       = require("achievements_store")

local M = {}

--- Injectable dependencies for testing.
M.deps = {
  steam_paths = nil,
  shortcuts = nil,
  store = nil,
  default_roots = nil, -- fun() -> { data root, ... } ; nil = the per-user Vita3K folders found through platform.lua
}

local MAGIC, FILE_SIZE, MAX_TROPHIES = 0x12D5819A, 0x670, 128

local function is_file(p)
  if not p or p == "" then return false end
  local f = io.open(p, "rb")
  if f then f:close() return true end
  return false
end

local function is_dir(p)
  if not p or p == "" then return false end
  local ok, res = pcall(fs.is_directory, p)
  return ok and res == true
end

local function list(dir)
  local ok, entries = pcall(fs.list, dir)
  local out = {}
  if not ok or type(entries) ~= "table" then return out end
  for _, e in ipairs(entries) do
    local name = type(e) == "table" and (e.name or e.path) or tostring(e)
    name = tostring(name):gsub("\\", "/"):match("([^/]+)$")
    if name then out[#out + 1] = name end
  end
  table.sort(out)
  return out
end

local function slashes(p) return (tostring(p or ""):gsub("\\", "/"):gsub("/+$", "")) end

--- Distinct unlocks in a table that lists each one under its plain and zero-padded id.
local function count_unlocks(t)
  local seen, c = {}, 0
  for _, v in pairs(t or {}) do
    if not seen[v] then seen[v] = true c = c + 1 end
  end
  return c
end

--- A file:// address that is right on Windows ("C:/x") and Linux ("/home/x").
local function file_url(p)
  p = slashes(p)
  if p:sub(1, 1) == "/" then return "file://" .. p end
  return "file:///" .. p
end

-- ---------- pure readers ----------

local function u32le(data, pos) -- pos is 1-based
  local a, b, c, d = data:byte(pos, pos + 3)
  if not d then return nil end
  return ((d * 256 + c) * 256 + b) * 256 + a
end

--- Unlocked trophies of Vita3K's TROPUSR.DAT: id string ("0" and "000") -> { unlocked_time }, or nil and why.
--- A time Vita3K did not record is 0 there; the unlock then carries the current time (never invented as an old date).
function M.parse_tropusr(data, now)
  if type(data) ~= "string" or #data ~= FILE_SIZE then
    return nil, "unexpected file size " .. tostring(type(data) == "string" and #data or 0)
  end
  if u32le(data, 1) ~= MAGIC then return nil, "unexpected file magic" end
  local count = u32le(data, 0x28 + 1)
  if not count or count > MAX_TROPHIES then return nil, "trophy count out of range" end
  local out = {}
  for id = 0, count - 1 do
    local word = u32le(data, 0x04 + math.floor(id / 32) * 4 + 1)
    if word and math.floor(word / 2 ^ (id % 32)) % 2 == 1 then
      local at = 0x70 + id * 8 + 1
      local lo, hi = u32le(data, at), u32le(data, at + 4)
      local secs = (lo or 0) + (hi or 0) * 4294967296
      if secs <= 0 or secs > 4102444800 then secs = now or os.time() end
      local t = { unlocked_time = secs }
      out[tostring(id)] = t
      out[string.format("%03d", id)] = t
    end
  end
  return out
end

--- A top-level `key: value` of Vita3K's config.yml (yaml-cpp writes plain lines, values optionally quoted).
function M.config_value(text, key)
  for line in tostring(text or ""):gmatch("[^\r\n]+") do
    if not line:match("^%s") and line:sub(1, 1) ~= "#" then
      local k, v = line:match("^([^:]+):%s*(.-)%s*$")
      if k == key then
        v = v:gsub("^['\"]", ""):gsub("['\"]$", "")
        return v ~= "" and v or nil
      end
    end
  end
  return nil
end

--- The PS Vita title id in a command line (Vita3K's `-r PCSE00001`), upper case, or nil.
function M.title_id(cmd)
  local s = tostring(cmd or "")
  local id = s:match("%f[%w]([Pp][Cc][Ss][A-Za-z]%d%d%d%d%d)%f[%W]")
  return id and id:upper() or nil
end

-- ---------- a .vpk's title id ----------

local function u16le(d, pos) local a, b = d:byte(pos, pos + 1) return (a or 0) + (b or 0) * 256 end

--- A PlayStation param.sfo: { KEY = value } (strings and 32-bit integers), or nil. Little-endian: magic "\0PSF",
--- version, key table offset, data table offset, entry count, then 16-byte index entries (key offset u16, format u16,
--- length u32, max length u32, data offset u32).
function M.parse_sfo(data)
  if type(data) ~= "string" or #data < 20 or data:sub(1, 4) ~= "\0PSF" then return nil end
  local keys, values, count = u32le(data, 9), u32le(data, 13), u32le(data, 17)
  if count > 256 then return nil end
  local out = {}
  for i = 0, count - 1 do
    local at = 21 + i * 16
    if at + 15 > #data then break end
    local koff, fmt, len, doff = u16le(data, at), u16le(data, at + 2), u32le(data, at + 4), u32le(data, at + 12)
    local key = data:match("^([^%z]*)", keys + koff + 1)
    local v = data:sub(values + doff + 1, values + doff + len)
    if key and key ~= "" then
      if fmt == 0x0404 then out[key] = u32le(v .. "\0\0\0\0", 1) else out[key] = (v:gsub("%z+$", "")) end
    end
  end
  return out
end

--- The TITLE_ID of a .vpk (a zip) from its sce_sys/param.sfo, reading only the zip's directory and that entry: a .vpk is
--- often gigabytes. Cached per path for the session; nil and a reason when it cannot be read.
local vpk_cache = {}
function M.vpk_title_id(path)
  local hit = vpk_cache[path]
  if hit ~= nil then return hit or nil, "cached" end
  local f = io.open(path, "rb")
  if not f then return nil, "unreadable" end
  local function finish(id, why) f:close() vpk_cache[path] = id or false return id, why end
  local size = f:seek("end") or 0
  local tail_len = math.min(size, 65557)
  f:seek("set", size - tail_len)
  local tail = f:read(tail_len) or ""
  local eocd
  for i = #tail - 21, 1, -1 do
    if tail:sub(i, i + 3) == "PK\5\6" then eocd = i break end
  end
  if not eocd then return finish(nil, "not a zip") end
  local cd_size, cd_off = u32le(tail, eocd + 12), u32le(tail, eocd + 16)
  if cd_off == 0xFFFFFFFF or cd_size > 4 * 1024 * 1024 then return finish(nil, "zip64 or a huge directory") end
  f:seek("set", cd_off)
  local cd = f:read(cd_size) or ""
  local pos = 1
  while pos + 45 <= #cd and cd:sub(pos, pos + 3) == "PK\1\2" do
    local method, comp, real = u16le(cd, pos + 10), u32le(cd, pos + 20), u32le(cd, pos + 24)
    local nlen, xlen, clen = u16le(cd, pos + 28), u16le(cd, pos + 30), u16le(cd, pos + 32)
    local lho = u32le(cd, pos + 42)
    local name = cd:sub(pos + 46, pos + 45 + nlen):gsub("\\", "/"):lower()
    if name == "sce_sys/param.sfo" then
      if comp > 1024 * 1024 then return finish(nil, "param.sfo too big") end
      f:seek("set", lho)
      local lh = f:read(30) or ""
      if lh:sub(1, 4) ~= "PK\3\4" then return finish(nil, "bad local header") end
      f:seek("set", lho + 30 + u16le(lh, 27) + u16le(lh, 29))
      local raw = f:read(comp) or ""
      local sfo
      if method == 0 then sfo = raw
      elseif method == 8 then sfo = require("rom_hash").inflate(raw, real)
      else return finish(nil, "compression " .. tostring(method)) end
      local fields = M.parse_sfo(sfo)
      local id = fields and type(fields.TITLE_ID) == "string" and fields.TITLE_ID:match("^(PCS%u%d%d%d%d%d)$")
      return finish(id, id and "found" or "no TITLE_ID")
    end
    pos = pos + 46 + nlen + xlen + clen
  end
  return finish(nil, "no sce_sys/param.sfo")
end

--- Vita3K commands that found nothing, already logged (once per command per session).
local none_noted = {}
function M.reset_cache() vpk_cache, none_noted = {}, {} end

-- ---------- finding the files ----------

local function tokens(exe, launch_options)
  local full = slashes(tostring(exe or "") .. " " .. tostring(launch_options or ""))
  local out = {}
  for q in full:gmatch('"([^"]+)"') do out[#out + 1] = q end
  for t in full:gmatch("%S+") do out[#out + 1] = (t:gsub('"', "")) end
  return out
end

--- Vita3K's system language (config.yml `sys-lang`, the console's number), or nil: the portable config beside the data
--- root, then the one beside the emulator.
function M.language(exe, launch_options, data_root)
  local files = {}
  if type(data_root) == "string" and data_root:match("/portable/fs$") then files[#files + 1] = data_root:gsub("/fs$", "") .. "/config.yml" end
  for _, tok in ipairs(tokens(exe, launch_options)) do
    if tok:lower():find("vita3k", 1, true) then
      local dir = tok:match("^(.*)/[^/]+$") or tok
      files[#files + 1] = dir .. "/portable/config.yml"
      files[#files + 1] = dir .. "/config.yml"
    end
  end
  for _, f in ipairs(files) do
    local text = is_file(f) and utils.read_file(f) or nil
    local v = text and tonumber(M.config_value(text, "sys-lang"))
    if v then return v end
  end
  return nil
end

local function default_roots()
  if M.deps.default_roots then return M.deps.default_roots() end
  return platform.locate({ "Vita3K/Vita3K" }, is_dir)
end

--- Candidate emulated-filesystem roots for a command, best first (a folder that holds ux0).
--- Each root's configured user (config.yml `user-id`), by root, from the last data_roots call.
local configured_user = {}
function M.data_roots(exe, launch_options)
  local out, seen = {}, {}
  local function add(p, user)
    p = slashes(p)
    if p ~= "" and not seen[p] and is_dir(p .. "/ux0") then
      seen[p] = true
      out[#out + 1] = p
      configured_user[p] = (user and user ~= "") and user or nil -- set at each lookup: config.yml can change
    end
  end
  for _, tok in ipairs(tokens(exe, launch_options)) do
    if tok:lower():find("vita3k", 1, true) then
      local dir = tok:match("^(.*)/[^/]+$") or tok
      if is_dir(dir .. "/portable") then
        local cfg = utils.read_file(dir .. "/portable/config.yml")
        add(dir .. "/portable/fs", cfg and M.config_value(cfg, "user-id"))
      else
        local cfg = utils.read_file(dir .. "/config.yml")
        local pref = cfg and M.config_value(cfg, "pref-path")
        local user = cfg and M.config_value(cfg, "user-id")
        if pref then add(pref, user) end
        -- config.yml beside the exe also names the user of the default root (no pref-path)
        if not pref and user then
          for _, p in ipairs(default_roots()) do add(p, user) end
        end
      end
    end
  end
  for _, p in ipairs(default_roots()) do add(p) end
  return out
end

--- The user folders to read, best first: config.yml's user-id when its folder exists, else every folder with a user.xml
--- in name order (Vita3K falls back to the first). Progress is never combined across users.
local function user_ids(root)
  local users = root .. "/ux0/user"
  local out = {}
  local want = configured_user[root]
  if want and is_dir(users .. "/" .. want) then return { want } end
  for _, name in ipairs(list(users)) do
    if is_file(users .. "/" .. name .. "/user.xml") then out[#out + 1] = name end
  end
  table.sort(out)
  return out
end

--- The trophy files of a game: { title_id, npcommid, conf_dir, data_path, data_root, user, via } or nil.
--- Needs "vita3k" in the command; the game must have been booted once (its conf folder exists).
--- `hint` (optional): { names = { shortcut name, ... }, npcommid = "NPWR..." (stored, the observer's) }.
function M.find_trophy_dir(exe, launch_options, hint)
  local cmd = tostring(exe or "") .. " " .. tostring(launch_options or "")
  if not cmd:lower():find("vita3k", 1, true) then return nil end
  local toks = tokens(exe, launch_options)
  local tid, tid_via = M.title_id(cmd), "command"
  local vpk_why
  if not tid then
    for _, t in ipairs(toks) do
      if t:lower():match("%.vpk$") and is_file(t) then
        tid, vpk_why = M.vpk_title_id(t)
        if tid then tid_via = "vpk" break end
      end
    end
  end
  local known = type(hint) == "table" and type(hint.npcommid) == "string" and hint.npcommid:match("^NPWR%d+_%d+$") and hint.npcommid
  local roots = M.data_roots(exe, launch_options)
  local function result(root, user, npwr, via)
    return {
      title_id = tid, npcommid = npwr, data_root = root, user = user, via = via,
      conf_dir = root .. "/ux0/user/" .. user .. "/trophy/conf/" .. npwr,
      data_path = root .. "/ux0/user/" .. user .. "/trophy/data/" .. npwr .. "/TROPUSR.DAT",
    }
  end
  local sets, users_seen = {}, 0
  for _, root in ipairs(roots) do
    local npwrs = {}
    if known then npwrs[1] = known end
    if tid then
      for _, name in ipairs(list(root .. "/ux0/app/" .. tid .. "/sce_sys/trophy")) do
        if name:match("^NPWR%d+_%d+$") then npwrs[#npwrs + 1] = name end
      end
    end
    for _, user in ipairs(user_ids(root)) do
      users_seen = users_seen + 1
      for _, npwr in ipairs(npwrs) do
        if is_file(root .. "/ux0/user/" .. user .. "/trophy/conf/" .. npwr .. "/TROPCONF.SFM") then
          return result(root, user, npwr, known == npwr and "stored" or tid_via)
        end
      end
      -- the user's installed sets, for the title match below
      local conf_root = root .. "/ux0/user/" .. user .. "/trophy/conf"
      for _, name in ipairs(list(conf_root)) do
        if name:match("^NPWR%d+_%d+$") then
          local text = utils.read_file(conf_root .. "/" .. name .. "/TROPCONF.SFM")
          if type(text) == "string" then
            sets[#sets + 1] = { id = name, title = text:match("<title%-name>%s*(.-)%s*</title%-name>") or "", unlocked = 0,
              root = root, user = user }
          end
        end
      end
    end
  end
  -- By title: no title id, or an app folder with no set (installed elsewhere).
  local names = {}
  for _, n in ipairs(type(hint) == "table" and type(hint.names) == "table" and hint.names or {}) do names[#names + 1] = n end
  for _, t in ipairs(toks) do
    local b = t:match("([^/]+)%.[Vv][Pp][Kk]$")
    if b then names[#names + 1] = b end
  end
  local set, title_why = require("trophy_match").best(names, sets)
  if set then return result(set.root, set.user, set.id, "title") end
  if not none_noted[cmd] then
    none_noted[cmd] = true
    logger:info(string.format("[vita3k] no trophy set for a shortcut (title id=%s, vpk=%s, data roots=%d, users=%d, "
      .. "installed sets=%d, title match=%s, os=%s)", tid and tid_via or "no", tostring(vpk_why or "no .vpk"), #roots,
      users_seen, #sets, tostring(title_why), platform.os_name()))
  end
  return nil
end

--- Main entry point for Vita3K shortcuts: reads the definitions and the player's progress and saves both.
function M.get_or_fetch(shortcut_appid)
  local s_appid = tonumber(shortcut_appid) or 0
  if s_appid <= 0 then return nil, "invalid shortcut_appid" end

  local store_mod = M.deps.store or store
  local paths = (M.deps.steam_paths or steam_paths).resolve()
  if not paths or not paths.shortcuts then return nil, "missing shortcuts path" end
  local sc
  for _, entry in ipairs((M.deps.shortcuts or shortcuts).parse(paths.shortcuts) or {}) do
    if entry.appid == s_appid then sc = entry break end
  end
  if not sc then return nil, "shortcut not found" end

  local found = M.find_trophy_dir(sc.exe, sc.launch_options, { names = { sc.name, sc.appname } })
  if not found then return nil, "vita3k trophy files not found (boot the game once in Vita3K)" end

  local sfm = utils.read_file(found.conf_dir .. "/TROPCONF.SFM")
  if not sfm then return nil, "cannot read TROPCONF.SFM" end
  -- Names as Vita3K reads them: TROP_<sys-lang>.SFM, then TROP.SFM (np/src/trophy/context.cpp).
  local names
  for _, n in ipairs(require("ps3_trophies").names_files(M.language(sc.exe, sc.launch_options, found.data_root))) do
    if is_file(found.conf_dir .. "/" .. n) then names = utils.read_file(found.conf_dir .. "/" .. n) break end
  end
  local parsed, err = require("ps3_trophies").parse_set(sfm, names, found.conf_dir)
  if not parsed then return nil, err end
  for _, a in ipairs(parsed.achievements) do
    a.icon = file_url(found.conf_dir .. "/TROP" .. a.id .. ".PNG")
    a.icon_locked = a.icon
  end

  local unlocks, usr_err = {}, nil
  if is_file(found.data_path) then
    unlocks, usr_err = M.parse_tropusr(utils.read_file(found.data_path) or "")
    if not unlocks then
      -- A foreign or half-written file: say so and keep what is already saved, never wipe it.
      logger:info(string.format("[vita3k] progress file ignored (%s)", tostring(usr_err)))
      local st = store_mod.get_state(s_appid)
      unlocks = st and st.unlocks or {}
    end
  end

  local schema = {
    vita_title_id = found.title_id,
    vita_npcommid = found.npcommid,
    native_appid = 0,
    title = sc.name or sc.appname or found.title_id,
    set_title = parsed.title_name,
    total = parsed.total,
    fetched_at = os.time(),
    achievements = parsed.achievements,
    groups = parsed.groups,
  }
  -- Rebuilt at every call: the stored set's converted icons and provider rarity are kept, the rest converted within
  -- emu_icons' budget (Steam refuses file:///).
  local prev = store_mod.get_state(s_appid)
  local old = prev and prev.schema_appid == "vita_" .. found.npcommid and prev.schema or nil
  local icons = require("emu_icons").describe(require("emu_icons").apply(schema, old))
  if icons then logger:info(string.format("[vita3k] set for shortcut %d: %s", s_appid, icons)) end
  store_mod.save_schema_and_sync(s_appid, "vita_" .. found.npcommid, schema, unlocks, "vita3k")

  local state = store_mod.get_state(s_appid) or {}
  state.schema, state.unlocks = schema, unlocks
  logger:info(string.format("[vita3k] loaded set for shortcut %d: %d trophies, %d unlocked", s_appid, schema.total,
    count_unlocks(unlocks)))
  return state
end

return M
