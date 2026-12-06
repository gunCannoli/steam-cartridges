--- Persistent achievement state (ADR-0032 & P5): the store only, no network (M10: the keyless Steam
--- schema fetch moved to steam_schema.lua, a source like retroachievements.lua and the trophy readers).
---
--- Storage: <data dir>/achievements.json
--- Caches native Steam schemas by native_appid and tracks local unlocks by shortcut appid.

local json     = require("json")
local utils    = require("utils")
local data_dir = require("data_dir")

local M = {}

local FILE = "achievements.json"
local state = nil
M._path = nil -- test override

local function path() return M._path or data_dir.file(FILE) end

local function blank()
  return { version = 1, schemas = {}, shortcuts = {} }
end

local function load()
  if state then return state end
  state = blank()
  local text = utils.read_file(path())
  if text and #text > 0 then
    local ok, data = pcall(json.decode, text)
    if ok and type(data) == "table" then
      if type(data.schemas) == "table" then state.schemas = data.schemas end
      if type(data.shortcuts) == "table" then state.shortcuts = data.shortcuts end
      state.version = 1
    end
  end
  return state
end

--- Milliseconds, for the store's timing lines in the plugin log (Millennium's datetime.now() is ms; os.clock() is the fallback).
local function now_ms()
  local ok, dt = pcall(require, "datetime")
  if ok and type(dt) == "table" and type(dt.now) == "function" then
    local ms = dt.now()
    if type(ms) == "number" then return ms end
  end
  return os.clock() * 1000
end

local saves, save_ms, save_bytes = 0, 0, 0

--- What the store has cost since the backend started: how many whole-file saves, their total time and bytes.
function M.stats() return { saves = saves, ms = save_ms, bytes = save_bytes } end

local function save()
  local p = path()
  local tmp = p .. ".tmp"
  local t0 = now_ms()
  local body = json.encode(load())
  local t1 = now_ms()
  local ok, err = utils.write_file(tmp, body)
  if not ok then error("could not write " .. tmp .. ": " .. tostring(err)) end
  pcall(os.remove, p)
  local renamed, rerr = os.rename(tmp, p)
  if not renamed then
    local ok2, err2 = utils.write_file(p, body)
    pcall(os.remove, tmp)
    if not ok2 then error("could not save " .. p .. ": " .. tostring(rerr or err2)) end
  end
  -- One line per whole-file save: this rewrites every game's schema and unlocks each time (plan: the store split).
  local t2 = now_ms()
  saves, save_ms, save_bytes = saves + 1, save_ms + (t2 - t0), save_bytes + #body
  pcall(function()
    require("plog").event("store", string.format("achievements.json saved: %d KB in %d ms (encode %d, write %d); save #%d this session",
      math.floor(#body / 1024), math.floor(t2 - t0), math.floor(t1 - t0), math.floor(t2 - t1), saves))
  end)
end

-- Batch mode (0.7.1): a run that stores many games' lists (Confirm all, the sync after it) rewrote the whole file once or
-- twice per game (420 saves of ~4 MB in one run). While a batch is open, the schema/sync writes only mark the file dirty
-- and it is written every BATCH_MAX writes and when the batch ends. Unlocks, resets and erasures always save at once.
local BATCH_MAX = 20
local batching, dirty, deferred = false, false, 0

--- Write the file now if a deferred write is pending. Returns true when it wrote.
function M.flush()
  if not dirty then return false end
  dirty, deferred = false, 0
  save()
  return true
end

--- Open a batch: schema/sync writes are deferred until M.end_batch() (or BATCH_MAX of them).
function M.begin_batch() batching = true end

--- Close the batch and write what is pending. Safe to call without begin_batch.
function M.end_batch()
  batching = false
  local wrote = M.flush()
  pcall(function()
    require("plog").event("store", string.format("achievements.json batch closed (%s)", wrote and "wrote the pending changes" or "nothing pending"))
  end)
  return wrote
end

-- Guardrail 26 (0.7.6, ADR-0119): writes are spaced when they come fast. Past FAST_SAVES saves in a minute, a save less than
-- MIN_GAP_MS after the last one only marks the file dirty; the next save after the gap, a batch end and the backend's unload
-- write it (readers always get the in-memory state). One line says when it starts.
M.FAST_SAVES = 10
M.MIN_GAP_MS = 3000
local recent, last_save_ms, spaced, spaced_told = {}, nil, 0, false
function M.spaced_count() return spaced end

--- save() that a batch may defer.
local function save_deferrable()
  if not batching then
    local t = now_ms()
    local keep = {}
    for _, at in ipairs(recent) do if t - at < 60000 then keep[#keep + 1] = at end end
    recent = keep
    if #recent >= M.FAST_SAVES and last_save_ms and t - last_save_ms < M.MIN_GAP_MS then
      dirty, deferred = true, deferred + 1
      spaced = spaced + 1
      if not spaced_told then
        spaced_told = true
        pcall(function()
          require("plog").event("store", string.format("achievements.json: %d saves in the last minute; writes are spaced (one each %d s) while it lasts",
            #recent, math.floor(M.MIN_GAP_MS / 1000)))
        end)
      end
      return
    end
    recent[#recent + 1] = t
    last_save_ms = t
    dirty, deferred = false, 0
    return save()
  end
  dirty, deferred = true, deferred + 1
  if deferred >= BATCH_MAX then M.flush() end
end

local missing_schema_told = {}
function M._reset() state = nil; batching, dirty, deferred = false, false, 0; recent, last_save_ms, spaced, spaced_told = {}, nil, 0, false; missing_schema_told = {} end

local function to_schema_key(id)
  -- A source's own list uses a prefixed string key ("ra_<game>", "exo_<slug>", "ps3_<id>", "ps4_<id>", "vita_<id>",
  -- "xenia_<id>", "epic_<namespace>", "xbox_<title id>", "native_port_<game>", "pack_<id>", "none"); a number (or
  -- integer string) is a native Steam appid. Preserving every non-numeric string key prevents future sources from
  -- colliding on "0" (which previously broke native_port_, exo_, vita_, and xenia_).
  if type(id) == "string" and id ~= "" then
    local n = id:match("^%-?%d+$")
    if n then return n end
    return id
  end
  local num = tonumber(id)
  if num then return tostring(math.floor(num)) end
  pcall(function()
    require("plog").warn("store", "to_schema_key: invalid schema key (" .. tostring(type(id)) .. "), falling back to 0")
  end)
  return "0"
end

function M.get_schema(native_appid)
  local s = load()
  return s.schemas[to_schema_key(native_appid)]
end

function M.save_schema(native_appid, schema)
  local s = load()
  s.schemas[to_schema_key(native_appid)] = schema
  save()
end

function M.bind_schema(shortcut_appid, schema_id)
  local s = load()
  local sc_key = tostring(math.floor(tonumber(shortcut_appid) or 0))
  local sc = s.shortcuts[sc_key]
  if not sc then
    sc = { schema_appid = schema_id, unlocks = {} }
    s.shortcuts[sc_key] = sc
  else
    sc.schema_appid = schema_id
  end
  save()
end

function M.get_state(shortcut_appid, native_appid)
  local s = load()
  local sc_key = tostring(math.floor(tonumber(shortcut_appid) or 0))
  local sc = s.shortcuts[sc_key]
  if not sc and native_appid then
    sc = { schema_appid = native_appid, unlocks = {} }
    s.shortcuts[sc_key] = sc
    save()
  end

  local schema_id = sc and sc.schema_appid or native_appid
  if schema_id == "none" or (sc and sc.source == "none") then
    return {
      schema = { title = "none", total = 0, achievements = {} },
      unlocks = {},
      source = "none",
      schema_appid = "none",
    }
  end

  local schema = schema_id and s.schemas[to_schema_key(schema_id)] or nil
  if schema_id and not schema and sc and sc.schema_appid then
    local tk = sc_key .. ":" .. tostring(schema_id)
    if not missing_schema_told[tk] then
      missing_schema_told[tk] = true
      pcall(function()
        require("plog").warn("store", string.format("get_state: missing schema for shortcut=%s schema_key=%s source=%s",
          sc_key, tostring(to_schema_key(schema_id)), tostring(sc.source)))
      end)
    end
  end
  return {
    schema = schema,
    unlocks = sc and sc.unlocks or {},
    -- The source that wrote the unlocks when it is a synced store ("epic", "xbox"; ADR-0056), else nil.
    source = sc and sc.source or nil,
    schema_appid = sc and sc.schema_appid or nil,
  }
end

--- Emulator sources whose lists carry no rarity of their own (their global_pct is a per-grade default).
M.RARITY_SOURCES = { rpcs3 = "ps3", shadps4 = "ps4", vita3k = "vita", xenia = "x360" }
--- A provider's rarity is asked again after this long (it moves slowly).
M.RARITY_TTL_S = 30 * 24 * 3600
--- The provider matcher's generation: a list a provider filled only in part under an older one is asked once more
--- (2: Exophase fills by position what the names left, a regional disc's translated trophy names).
M.RARITY_MATCHER = 2

--- The stored emulator sets whose rarity a provider may fill: { { appid, title, platform, achievements = { {id, name} } } },
--- those with none yet, one older than RARITY_TTL_S, or one filled only in part under an older matcher. Disk only.
function M.rarity_wanted(now_s)
  local s = load()
  local now = now_s or os.time()
  local out = {}
  for key, sc in pairs(s.shortcuts or {}) do
    local platform = type(sc) == "table" and M.RARITY_SOURCES[tostring(sc.source)] or nil
    local schema = platform and sc.schema_appid and s.schemas[to_schema_key(sc.schema_appid)] or nil
    if schema and type(schema.achievements) == "table" and #schema.achievements > 0 then
      local r = type(schema.rarity) == "table" and schema.rarity or nil
      local partial_old = r and (tonumber(r.matched) or 0) < (tonumber(r.total) or 0) and (tonumber(r.v) or 1) < M.RARITY_MATCHER
      if not r or partial_old or (tonumber(r.at) or 0) < now - M.RARITY_TTL_S then
        local list = {}
        for _, a in ipairs(schema.achievements) do list[#list + 1] = { id = tostring(a.id), name = tostring(a.name or "") } end
        out[#out + 1] = { appid = tonumber(key), title = tostring(schema.title or ""), set_title = type(schema.set_title) == "string" and schema.set_title or nil,
          platform = platform, achievements = list }
      end
    end
  end
  table.sort(out, function(a, b) return a.appid < b.appid end)
  return out
end

--- Writes a provider's rarity into a shortcut's stored emulator set: `by_id` = { [achievement id] = percent 0-100 }.
--- Only ids of the set and numbers in range are taken; the others keep their value. Returns the count written, or nil
--- and why. `schema.rarity` = { source, at, matched, total } says where the figures came from.
function M.set_rarity(shortcut_appid, by_id, source)
  local s = load()
  local sc = s.shortcuts[tostring(math.floor(tonumber(shortcut_appid) or 0))]
  if not sc or not M.RARITY_SOURCES[tostring(sc.source)] then return nil, "not an emulator set" end
  local schema = sc.schema_appid and s.schemas[to_schema_key(sc.schema_appid)] or nil
  if not schema or type(schema.achievements) ~= "table" then return nil, "no stored set" end
  if type(by_id) ~= "table" then return nil, "no rarity" end
  local n = 0
  for _, a in ipairs(schema.achievements) do
    local v = tonumber(by_id[tostring(a.id)])
    if v and v == v and v >= 0 and v <= 100 then
      a.global_pct = math.floor(v * 100 + 0.5) / 100
      n = n + 1
    end
  end
  schema.rarity = { source = tostring(source or "provider"):sub(1, 32), at = os.time(), matched = n, total = #schema.achievements,
    v = M.RARITY_MATCHER }
  save_deferrable()
  return n
end

local function norm_ach_name(s)
  return tostring(s or ""):lower():gsub("[^%w%s]", " "):gsub("%s+", " "):match("^%s*(.-)%s*$") or ""
end

--- Shortcuts whose achievement list was hand-linked from Exophase (`source == "exophase"`). Disk only.
function M.exophase_wanted()
  local s = load()
  local out = {}
  for key, sc in pairs(s.shortcuts or {}) do
    local appid = tonumber(key)
    if appid and type(sc) == "table" and sc.source == "exophase" and sc.schema_appid then
      local schema = s.schemas[to_schema_key(sc.schema_appid)]
      if type(schema) == "table" and type(schema.exophase_url) == "string" and type(schema.achievements) == "table" and #schema.achievements > 0 then
        local list = {}
        for _, a in ipairs(schema.achievements) do
          list[#list + 1] = { id = tostring(a.id), name = tostring(a.name or "") }
        end
        out[#out + 1] = {
          appid = appid,
          title = tostring(schema.title or ""),
          platform = type(schema.platform) == "string" and schema.platform or nil,
          exophase_url = schema.exophase_url,
          slug = schema.exophase_url:match("/game/([^/]+)/") or tostring(sc.schema_appid):gsub("^exo_", ""),
          achievements = list,
        }
      end
    end
  end
  table.sort(out, function(a, b) return a.appid < b.appid end)
  return out
end

--- Updates unlocks on a hand-linked Exophase shortcut from a provider's unlock map (`{ [id] = unix_time }`).
--- Matches by achievement id first, and falls back to normalized achievement name when `items` (`{ { id, name } }`)
--- are supplied (e.g. Xbox Live numeric IDs mapped onto an Exophase schema). Returns matched_count, new_ids; or nil, why.
function M.set_exophase_unlocks(shortcut_appid, raw_unlocks, items)
  local s = load()
  local sc_key = tostring(math.floor(tonumber(shortcut_appid) or 0))
  local sc = s.shortcuts[sc_key]
  if not sc or sc.source ~= "exophase" then return nil, "not an exophase link" end
  local schema = sc.schema_appid and s.schemas[to_schema_key(sc.schema_appid)] or nil
  if not schema or type(schema.achievements) ~= "table" then return nil, "no stored set" end
  if type(raw_unlocks) ~= "table" then return nil, "no unlocks" end

  local by_id, by_name = {}, {}
  for _, a in ipairs(schema.achievements) do
    local aid = tostring(a.id)
    by_id[aid] = aid
    local nn = norm_ach_name(a.name)
    if nn ~= "" and not by_name[nn] then by_name[nn] = aid end
  end

  local item_name = {}
  for _, it in ipairs(type(items) == "table" and items or {}) do
    if type(it) == "table" and it.id ~= nil then
      item_name[tostring(it.id)] = norm_ach_name(it.name)
    end
  end

  local next_unlocks = {}
  local matched = 0
  for k, v in pairs(raw_unlocks) do
    local t = type(v) == "table" and v.unlocked_time or v
    local ts = tonumber(t) or 0
    local kid = tostring(k)
    local target_id = by_id[kid]
    if not target_id and item_name[kid] and item_name[kid] ~= "" then
      target_id = by_name[item_name[kid]]
    end
    if target_id then
      next_unlocks[target_id] = { unlocked_time = ts }
      matched = matched + 1
    end
  end

  local before = type(sc.unlocks) == "table" and sc.unlocks or {}
  local new_ids = {}
  for id in pairs(next_unlocks) do
    if not before[id] then new_ids[#new_ids + 1] = id end
  end
  table.sort(new_ids)

  if not M.same(before, next_unlocks) then
    sc.unlocks = next_unlocks
    save_deferrable()
  end
  return matched, new_ids
end

--- Points a shortcut's Steam binding at another Steam game (or at none, nid 0). The unlocks belong to the game they
--- were earned in: they are parked under its appid, and the new game's parked ones (an earlier link) come back, so a
--- wrong match never mixes two games' progress and an undone one loses nothing. Only a binding to a Steam game moves:
--- a store's or emulator's list (a string id, or a `source`) is not this link's. Returns true when it changed.
local function move_binding(sc, nid)
  local old = sc.schema_appid
  if sc.source or (old ~= nil and type(old) ~= "number") or (old or 0) == nid then return false end
  sc.parked = sc.parked or {}
  if old and old > 0 and sc.unlocks and next(sc.unlocks) ~= nil then sc.parked[tostring(old)] = sc.unlocks end
  sc.unlocks = (nid > 0 and sc.parked[tostring(nid)]) or {}
  if nid > 0 then sc.parked[tostring(nid)] = nil end
  if next(sc.parked) == nil then sc.parked = nil end
  sc.schema_appid = nid > 0 and nid or nil
  return true
end

--- A shortcut's Steam match changed (a link, or an unlink with nid 0; steam_store_rpc): moves the binding so the old
--- game's list and unlocks stop showing. Nothing is fetched: the next EnsureFresh builds the new game's list.
function M.rebind(shortcut_appid, native_appid)
  local sc_key = tostring(math.floor(tonumber(shortcut_appid) or 0))
  local sc = load().shortcuts[sc_key]
  if sc and move_binding(sc, tonumber(native_appid) or 0) then save() end
end

--- The shortcut's entry, created (bound to `native_appid`) when missing, re-bound when the native app changed.
function M.ensure_shortcut(shortcut_appid, native_appid)
  local nid = tonumber(native_appid) or 0
  local sc_key = tostring(math.floor(tonumber(shortcut_appid) or 0))
  local s = load()
  local sc = s.shortcuts[sc_key]
  if not sc then
    sc = { schema_appid = nid, unlocks = {} }
    s.shortcuts[sc_key] = sc
    save()
  elseif nid > 0 and sc.schema_appid ~= nid then
    if not move_binding(sc, nid) then sc.schema_appid = nid end
    save()
  end
  return sc
end

function M.unlock(shortcut_appid, achievement_id, unlock_time)
  local s = load()
  local sc_key = tostring(math.floor(tonumber(shortcut_appid) or 0))
  local sc = s.shortcuts[sc_key]
  if not sc then
    sc = { unlocks = {} }
    s.shortcuts[sc_key] = sc
  end
  sc.unlocks = sc.unlocks or {}
  sc.unlocks[tostring(achievement_id)] = {
    unlocked_time = tonumber(unlock_time) or os.time(),
  }
  save()
  return { ok = true, unlocks = sc.unlocks }
end

--- A store sync (ADR-0056): the shortcut's list and its unlocks as the store reports them (the store is the truth,
--- so the unlocks are replaced, not merged), and which store wrote them.
function M.sync(shortcut_appid, schema_id, unlocks, source)
  local s = load()
  local sc_key = tostring(math.floor(tonumber(shortcut_appid) or 0))
  local sc = s.shortcuts[sc_key] or {}
  sc.schema_appid = schema_id
  sc.unlocks = unlocks or {}
  sc.source = source
  s.shortcuts[sc_key] = sc
  save_deferrable()
  return sc
end

--- Atomically updates a schema and shortcut's unlocks in memory, saving once to disk (ADR-0056).
--- Eliminates redundant back-to-back serialization and disk writes of achievements.json.
--- Same value, deeply (pure; tables compared key by key, so key order never matters).
function M.same(a, b)
  if a == b then return true end
  if type(a) ~= "table" or type(b) ~= "table" then return false end
  for k, v in pairs(a) do
    if not M.same(v, b[k]) then return false end
  end
  for k in pairs(b) do
    if a[k] == nil then return false end
  end
  return true
end

-- 0.7.6: writes skipped because nothing changed (the [store] line on shutdown and the tests read it).
local unchanged = 0
function M.unchanged_count() return unchanged end

function M.save_schema_and_sync(shortcut_appid, schema_id, schema, unlocks, source)
  local s = load()
  -- 0.7.6: a store that pushes the same set at every start (Third Party's Xbox sets: 5 MB rewritten 15 times in a minute,
  -- 8thhood 2026-11-28) changes nothing, so the whole file is not written again.
  do
    local key = tostring(math.floor(tonumber(shortcut_appid) or 0))
    local sc = s.shortcuts[key]
    local stored = s.schemas[to_schema_key(schema_id)]
    -- the stored tables themselves handed back (changed in place by the caller) cannot be compared: those are saved
    local fresh_tables = (unlocks == nil or not rawequal(unlocks, sc and sc.unlocks)) and (schema == nil or not rawequal(schema, stored))
    if sc and fresh_tables and sc.schema_appid == schema_id and sc.source == source and M.same(sc.unlocks or {}, unlocks or {})
      and (not schema or M.same(stored, schema)) then
      unchanged = unchanged + 1
      return sc
    end
  end
  if schema then
    s.schemas[to_schema_key(schema_id)] = schema
  end
  local sc_key = tostring(math.floor(tonumber(shortcut_appid) or 0))
  local sc = s.shortcuts[sc_key] or {}
  sc.schema_appid = schema_id
  sc.unlocks = unlocks or {}
  sc.source = source
  s.shortcuts[sc_key] = sc
  save_deferrable()
  return sc
end

function M.reset(shortcut_appid)
  local s = load()
  local sc_key = tostring(math.floor(tonumber(shortcut_appid) or 0))
  local sc = s.shortcuts[sc_key]
  if sc then
    sc.unlocks = {}
    save()
  end
  return { ok = true, unlocks = {} }
end

--- Forget a shortcut's entry (prune_removed.lua), unless it holds unlocks: those are the player's progress, kept in case
--- the game comes back. Shared schemas are left alone. Returns true when the entry was removed.
function M.forget(shortcut_appid)
  local s = load()
  local sc_key = tostring(math.floor(tonumber(shortcut_appid) or 0))
  local sc = s.shortcuts[sc_key]
  if not sc or (type(sc.unlocks) == "table" and next(sc.unlocks) ~= nil) then return false end
  s.shortcuts[sc_key] = nil
  save()
  return true
end

--- Erase a shortcut's entry whatever it holds, unlocks included (Delete metadata, ADR-0098: achievements are part of a game's metadata and come
--- back when the game is set up again). Shared schemas are left alone. Returns true when there was an entry.
function M.erase(shortcut_appid)
  local s = load()
  local sc_key = tostring(math.floor(tonumber(shortcut_appid) or 0))
  if not s.shortcuts[sc_key] then return false end
  s.shortcuts[sc_key] = nil
  save()
  return true
end

--- Every shortcut key (a string) the store holds an entry for, in no order. Disk only (ADR-0045).
function M.shortcut_keys()
  local keys = {}
  for key in pairs(load().shortcuts) do keys[#keys + 1] = key end
  return keys
end

return M
