--- steam-cartridges - emulator trophy icons as PNG files Steam's page loads by URL, and what a rebuilt emulator set keeps
--- from the stored one (ADR-0125, which replaces ADR-0123's data: URLs).
---
--- Steam's page (https://steamloopback.host) refuses file:/// images (checked live 2026-12-01), but Steam serves its own
--- `<Steam>/steamui/` folder at that origin (ADR-0017; a PNG written there loaded live 2026-12-04, same origin, so the
--- frontend can also read its pixels to make the grey picture). Each icon is written once to
--- `<Steam>/steamui/steam-cartridges/achievements/<set>/<id>.png` and the set stores only its address:
---   * a square PNG is copied as it is (no decode: about 1 ms an icon, the whole set inside Library Setup's fetch);
---   * a non-square one is cut to its centre square (never stretched into Steam's square icon), then written;
---   * one picture per trophy: `icon_locked` stays empty, so Steam's locked look (grey) is made by the frontend from it, as
---     Steam itself draws a locked achievement from a separate grey picture (grey-icon.ts);
---   * when the folder cannot be written, the icon falls back to a data: URL (cropped, 64x64), as before.
--- The sources stay in `schema.icon_src` (small), so a folder a Steam update removed is written again from the game's own
--- files at the next ask (one file checked per set per session). Old sets' data: icons are turned into files the same way.
---
--- icon_src[id] = { kind = "file", path }                         a PNG file
---              | { kind = "range", path, offset, size }          a PNG inside a file (a game folder's TROPHY.TRP)
---              | { kind = "disc", image, path, offset, size }    a PNG inside a file of a disc image (an .iso's TROPHY.TRP)
---
--- A rebuilt set also keeps the rarity a provider wrote into the stored one (`schema.rarity`, achievements_store.set_rarity):
--- the sources rebuild their schema from the emulator's files, which hold no rarity.

local M = {}

M.BUDGET_S = 10
--- Largest side written as it is; a bigger picture is shrunk to this (a 1920x1080 "icon" would be wasted bytes).
M.MAX_SIDE = 256
--- data: fallback only: a PNG this small is kept as it is; a bigger one is shrunk to 64x64 (trophy_pack_icons).
M.RAW_MAX = 16 * 1024
--- data: fallback only: a PNG trophy_pack_icons cannot decode (palette, 16-bit, interlaced) is kept up to this size.
M.RAW_FALLBACK_MAX = 96 * 1024
--- The address Steam's page loads `<Steam>/steamui/<M.FOLDER>/...` from.
M.FOLDER = "steam-cartridges/achievements"
M.URL_BASE = "https://steamloopback.host/" .. M.FOLDER .. "/"

M.deps = {
  read_file = nil, -- fun(path) -> bytes | nil ; nil = utils.read_file
  read_range = nil, -- fun(path, offset, size) -> bytes | nil
  read_disc = nil, -- fun(image, path, offset, size) -> bytes | nil ; nil = disc_hash.read_file
  icon_url = nil, -- fun(png, size) -> data URL | nil ; nil = trophy_pack_icons.icon_url
  clock = nil, -- fun() -> seconds ; nil = os.clock
  root = nil, -- fun() -> the folder M.FOLDER names, or nil (no Steam folder: data: fallback) ; nil = <Steam>/steamui/...
  write_file = nil, -- fun(path, bytes) -> ok ; nil = io.open "wb"
  exists = nil, -- fun(path) -> bool ; nil = fs.exists
  mkdir = nil, -- fun(dir) ; nil = fs.create_directories
}

local function clock() return (M.deps.clock or os.clock)() end

-- Session state: sets whose folder was checked (key -> true/false), and whether writing files failed (then data: URLs).
local checked, files_broken, rebuild_tried = {}, false, {}
function M.reset_session() checked, files_broken, rebuild_tried = {}, false, {} end

local function root()
  if M.deps.root then return M.deps.root() end
  return require("icon_files").root()
end

local function exists(p)
  if M.deps.exists then return M.deps.exists(p) end
  local ok, r = pcall(function() return require("fs").exists(p) end)
  return ok and r == true
end

local function mkdir(d)
  if M.deps.mkdir then return M.deps.mkdir(d) end
  pcall(function() local fs = require("fs") if not fs.is_directory(d) then fs.create_directories(d) end end)
end

local function write_file(p, bytes)
  if M.deps.write_file then return M.deps.write_file(p, bytes) end
  local f = io.open(p, "wb")
  if not f then return false end
  local ok = f:write(bytes)
  f:close()
  return ok ~= nil
end

local function safe(s) return (tostring(s or ""):gsub("[^%w_%-]", "_")) end

--- The set's folder name, the same key the store uses (`ps3_NPWR01249_00`), or nil (no id: data: fallback).
function M.set_key(schema)
  if type(schema) ~= "table" then return nil end
  for _, f in ipairs({ { "ps3_title_id", "ps3_" }, { "vita_npcommid", "vita_" }, { "ps4_title_id", "ps4_" }, { "xenia_title_id", "xenia_" } }) do
    local v = schema[f[1]]
    if type(v) == "string" and v ~= "" then return f[2] .. safe(v) end
  end
  return nil
end

--- The path a file:// URL names ("file:///C:/x" -> "C:/x", "file:///home/x" -> "/home/x").
function M.file_path(url)
  local p = tostring(url or ""):gsub("^file://", "")
  if p:match("^/%a:/") then p = p:sub(2) end
  return p
end

--- Whether an address is one of this module's files.
function M.is_file_url(url) return type(url) == "string" and url:sub(1, #M.URL_BASE) == M.URL_BASE end

--- A PNG's bytes as a data: URL (centre square, 64x64), or nil and why. The fallback when no file can be written.
function M.to_data_url(png)
  if type(png) ~= "string" or png:sub(1, 8) ~= "\137PNG\r\n\26\n" then return nil, "not a PNG" end
  local icons = require("trophy_pack_icons")
  local w, h = icons.png_size(png)
  if #png <= M.RAW_MAX and w == h then return "data:image/png;base64," .. icons.base64(png) end
  local ok, url = pcall(M.deps.icon_url or icons.icon_url, png, icons.SIZE)
  if ok and type(url) == "string" then return url end
  if #png <= M.RAW_FALLBACK_MAX then return "data:image/png;base64," .. icons.base64(png) end
  return nil, "unsupported PNG"
end

--- The bytes to write for a PNG: as it is when square and not too big, else its centre square (shrunk to MAX_SIDE).
--- A PNG that cannot be decoded is written as it is. Returns bytes, or nil and why.
function M.file_bytes(png)
  return require("icon_files").square_png(png)
end

local function read_src(src)
  if type(src) ~= "table" then return nil end
  if src.kind == "file" then
    return (M.deps.read_file or require("utils").read_file)(src.path)
  elseif src.kind == "range" then
    if M.deps.read_range then return M.deps.read_range(src.path, src.offset, src.size) end
    return require("trophy_pack_icons").file_reader(src.path)(src.offset, src.size)
  elseif src.kind == "disc" then
    return (M.deps.read_disc or require("disc_hash").read_file)(src.image, src.path, src.offset, src.size)
  end
  return nil
end

--- Whether the set's folder is still there (one file checked, once per session per set).
local function folder_ok(schema, key)
  if checked[key] ~= nil then return checked[key] end
  local dir = root()
  local ok = false
  if dir then
    for _, a in ipairs(schema.achievements or {}) do
      if M.is_file_url(a.icon) then
        ok = exists(dir .. "/" .. key .. "/" .. safe(a.id) .. ".png")
        break
      end
    end
  end
  checked[key] = ok
  return ok
end

--- Whether trophy `a` (with a source in `src`) still needs its picture made.
local function pending(schema, key, a, src)
  if not src[tostring(a.id)] then return false end
  local icon = a.icon
  if type(icon) ~= "string" or icon == "" or icon:find("^file://") then return true end
  if M.is_file_url(icon) then return not (key and folder_ok(schema, key)) end
  -- A data: icon (stored by 0.7.8-0.8.0): becomes a file when files can be written.
  if icon:find("^data:") then return key ~= nil and not files_broken and root() ~= nil end
  return false
end

--- Whether a schema still has pictures to make: pending sources, a removed folder, data: icons to turn into files, or
--- file:/// icons an earlier version stored.
function M.due(schema)
  if type(schema) ~= "table" or type(schema.achievements) ~= "table" then return false end
  local src = type(schema.icon_src) == "table" and schema.icon_src or {}
  local key = M.set_key(schema)
  for _, a in ipairs(schema.achievements) do
    if type(a.icon) == "string" and a.icon:find("^file://") then return true end
    if pending(schema, key, a, src) then return true end
  end
  return false
end

--- Whether a stored set must be rebuilt from the emulator's files (once per session): it holds data: icons whose sources an
--- earlier version dropped (0.7.8-0.8.0 stored data: URLs and cleared `icon_src`), so only a rebuild can make files.
function M.needs_rebuild(schema)
  local key = M.set_key(schema)
  if not key or rebuild_tried[key] or files_broken or root() == nil then return false end
  local src = type(schema.icon_src) == "table" and schema.icon_src or {}
  for _, a in ipairs(type(schema.achievements) == "table" and schema.achievements or {}) do
    if type(a.icon) == "string" and a.icon:find("^data:") and not src[tostring(a.id)] then
      rebuild_tried[key] = true
      return true
    end
  end
  return false
end

--- One picture: written as a file (its address), or the data: fallback. Returns url or nil.
local function make(key, id, png)
  local dir = key and not files_broken and root() or nil
  if dir then
    local bytes = M.file_bytes(png)
    if bytes then
      local set_dir = dir .. "/" .. key
      mkdir(set_dir)
      if write_file(set_dir .. "/" .. safe(id) .. ".png", bytes) then
        return M.URL_BASE .. key .. "/" .. safe(id) .. ".png?v=" .. #bytes
      end
      files_broken = true
      require("logger"):info("[emu-icons] the icon folder under Steam's steamui could not be written: icons fall back to data: URLs this session")
    end
  end
  return (M.to_data_url(png))
end

--- Prepares `schema` (changed in place): file:// icons become sources, the stored set's pictures and rarity are carried
--- over by id, then the pending pictures are made within the budget (the rest at the next call).
--- Returns { done, failed, left, ms } (counts only, for a log line).
function M.apply(schema, old_schema, budget_s)
  local out = { done = 0, failed = 0, left = 0, ms = 0 }
  if type(schema) ~= "table" or type(schema.achievements) ~= "table" then return out end
  local src = type(schema.icon_src) == "table" and schema.icon_src or {}
  for _, a in ipairs(schema.achievements) do
    local id = tostring(a.id)
    if type(a.icon) == "string" and a.icon:find("^file://") then
      src[id] = src[id] or { kind = "file", path = M.file_path(a.icon) }
      a.icon = ""
    end
    -- One picture per trophy: the locked look is made from it (frontend), never stored twice.
    if src[id] then a.icon_locked = "" end
  end
  schema.icon_src = next(src) ~= nil and src or nil
  local key = M.set_key(schema)

  local old = type(old_schema) == "table" and old_schema ~= schema and type(old_schema.achievements) == "table" and old_schema or nil
  if old then
    local by_id = {}
    for _, a in ipairs(old.achievements) do by_id[tostring(a.id)] = a end
    for _, a in ipairs(schema.achievements) do
      local o = by_id[tostring(a.id)]
      if o then
        if src[tostring(a.id)] and (a.icon == nil or a.icon == "") and type(o.icon) == "string" and o.icon ~= "" then
          a.icon = o.icon -- kept when still good; pending() below says whether it must be made again
        end
        if type(old.rarity) == "table" and type(o.global_pct) == "number" then a.global_pct = o.global_pct end
      end
    end
    if type(old.rarity) == "table" then schema.rarity = old.rarity end
  end

  local t0 = clock()
  local budget = budget_s or M.BUDGET_S
  for _, a in ipairs(schema.achievements) do
    local id = tostring(a.id)
    if pending(schema, key, a, src) then
      if clock() - t0 > budget then
        out.left = out.left + 1
      else
        local okr, png = pcall(read_src, src[id])
        local url = okr and type(png) == "string" and make(key, id, png) or nil
        if url then
          a.icon = url
          out.done = out.done + 1
        else
          -- Unreadable: Steam shows its default picture; the source is dropped so it is not tried at every call.
          a.icon = ""
          src[id] = nil
          out.failed = out.failed + 1
        end
      end
    end
  end
  schema.icon_src = next(src) ~= nil and src or nil
  -- The folder is whole again only once every pending picture was written (not after the first one).
  if key and out.left == 0 and out.done > 0 and not files_broken then checked[key] = true end
  out.ms = math.floor((clock() - t0) * 1000 + 0.5)
  return out
end

--- One log line's cell for what apply did, or nil when it did nothing: "icons made=38 failed=0 left=0 ms=40 as=files".
function M.describe(r)
  if type(r) ~= "table" or (r.done == 0 and r.failed == 0 and r.left == 0) then return nil end
  return string.format("icons made=%d failed=%d left=%d ms=%d as=%s", r.done, r.failed, r.left, r.ms,
    files_broken and "data-urls" or "files")
end

--- A stored set (st from achievements_store.get_state) whose pictures are still pending: makes the next batch and saves
--- the schema under its own key with its unlocks untouched. `label` names the source in the log ("RPCS3").
function M.refresh_stored(store_mod, appid, st, label)
  if not (st and st.schema and M.due(st.schema)) then return st end
  local key = st.schema_appid
  if key == nil then return st end
  local r = M.apply(st.schema, nil)
  local line = M.describe(r)
  if line then
    store_mod.save_schema_and_sync(appid, key, st.schema, st.unlocks or {}, st.source)
    require("logger"):info(string.format("%s: stored set for shortcut %s: %s", tostring(label), tostring(appid), line))
  end
  return st
end

return M
