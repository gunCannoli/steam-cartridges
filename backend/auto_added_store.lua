--- The games auto-add made a shortcut for (ADR-0070): <data dir>/auto_added.json. The store stores; store_service.lua
--- decides. No network here.
---
--- { version = 1, games = { ["epic:<AppName>" | "xbox:<PFN>"] = { appid, title, at } }, made = { ["<appid>"] = kind } }.
--- A game in `games` is never auto-added again, so a shortcut the user deleted stays deleted; the entry is dropped when the
--- game is no longer installed, so uninstalling and reinstalling counts as new (it is added again).
--- `made` (0.2.0) is every shortcut this plugin created, never pruned while it exists: the only shortcuts the plugin may
--- grey out or remove. A shortcut the user made by hand, or through another tool, is never in it and is never touched.

local json     = require("json")
local utils    = require("utils")
local data_dir = require("data_dir")

local M = {}

local FILE = "auto_added.json"
local state = nil
M._path = nil -- test override

local function path() return M._path or data_dir.file(FILE) end

local function load()
  if state then return state end
  state = { version = 1, games = {}, made = {} }
  local had_made = false
  local text = utils.read_file(path())
  if text and #text > 0 and text:find("^%s*{") then
    local ok, data = pcall(json.decode, text)
    if ok and type(data) == "table" and type(data.games) == "table" then state.games = data.games end
    if ok and type(data) == "table" and type(data.made) == "table" then state.made = data.made; had_made = true end
  end
  -- 0.1.0 kept no `made` list: every shortcut still on the auto-add list was made by this plugin. Seeded once, from a file
  -- with no `made` at all: seeding at every load put a removed shortcut back into `made` (forget_made undone at the next
  -- start, found by tests/live/probes/sim_store_install.mjs, 2026-12-02), and `made` is what the plugin may grey or remove.
  local seeded = false
  for k, v in pairs(had_made and {} or state.games) do
    local kind = tostring(k):match("^(%a+):")
    local id = type(v) == "table" and tonumber(v.appid)
    if kind and id and state.made[tostring(math.floor(id))] == nil then
      state.made[tostring(math.floor(id))] = kind
      seeded = true
    end
  end
  if seeded then pcall(function() M._save() end) end
  return state
end

local function save()
  local tmp = path() .. ".tmp"
  local ok, err = utils.write_file(tmp, json.encode(load()))
  if not ok then error("could not write " .. tmp .. ": " .. tostring(err)) end
  pcall(os.remove, path())
  if not os.rename(tmp, path()) then
    utils.write_file(path(), json.encode(load()))
    pcall(os.remove, tmp)
  end
end

M._save = save

local function key(kind, id) return tostring(kind) .. ":" .. tostring(id) end

--- Was this game auto-added before (and is it still in the list)?
function M.has(kind, id)
  return load().games[key(kind, id)] ~= nil
end

--- The stores a record may name (letters only: prune and list read the kind with "^(%a+):").
-- (Rockstar, Humble, Amazon and itch were removed, ADR-0130: records already kept for them stay in the file, none is written.)
local KINDS = { epic = true, xbox = true, xboxowned = true,
  gog = true, ubisoft = true, battlenet = true, ea = true }
M.KINDS = KINDS -- tests add a fake store to it

--- Remember a game auto-add (or the settings panel's Add) made a shortcut for.
function M.record(kind, id, appid, title)
  if type(id) ~= "string" or id == "" or not KINDS[kind] then return false end
  load().games[key(kind, id)] = { appid = tonumber(appid), title = title, at = os.time() }
  local n = tonumber(appid)
  if n then load().made[tostring(math.floor(n))] = kind end
  save()
  return true
end

--- Did this plugin create the shortcut with this appid (unsigned)? The only ones it may grey out or remove.
function M.is_made(appid)
  local n = tonumber(appid)
  return n ~= nil and load().made[tostring(math.floor(n))] ~= nil
end

--- The store kind this plugin made the shortcut for ("xbox", "xboxowned", ...), or nil when it did not make it.
function M.made_kind(appid)
  local n = tonumber(appid)
  return n ~= nil and load().made[tostring(math.floor(n))] or nil
end

--- The recorded game key ("<kind>:<id>") whose shortcut has this appid, or nil (pruned, or never recorded).
function M.key_of(appid)
  local n = tonumber(appid)
  if not n then return nil end
  for k, v in pairs(load().games) do
    if type(v) == "table" and tonumber(v.appid) == n then return k, v end
  end
  return nil
end

--- The shortcut is gone (removed by the plugin): drop it from `made`.
function M.forget_made(appid)
  local n = tonumber(appid)
  if not n or load().made[tostring(math.floor(n))] == nil then return false end
  load().made[tostring(math.floor(n))] = nil
  save()
  return true
end

--- Drop every entry whose game is not installed any more (`installed`: { ["epic:<id>"] = true, ... }). Returns how many.
--- `kinds` (optional, { xbox = true }): only those stores' entries are pruned (a store that was not scanned keeps its list).
function M.prune(installed, kinds)
  local games, n = load().games, 0
  for k in pairs(games) do
    local kind = k:match("^(%a+):")
    if (not kinds or kinds[kind]) and not installed[k] then
      games[k] = nil
      n = n + 1
    end
  end
  if n > 0 then save() end
  return n
end

--- Drop these entries ({ "<kind>:<id>", ... }) so the game counts as new again. Returns how many were there.
function M.forget_games(keys)
  local games, n = load().games, 0
  for _, k in ipairs(type(keys) == "table" and keys or {}) do
    if games[k] ~= nil then games[k] = nil n = n + 1 end
  end
  if n > 0 then save() end
  return n
end

--- Every entry of one store: { { id, appid, title, at } }, sorted by id.
function M.list(kind)
  local out = {}
  for k, v in pairs(load().games) do
    local kd, id = k:match("^(%a+):(.+)$")
    if kd == kind and type(v) == "table" then out[#out + 1] = { id = id, appid = tonumber(v.appid), title = v.title, at = v.at } end
  end
  table.sort(out, function(a, b) return a.id < b.id end)
  return out
end

--- Tests: forget the cached state (after changing _path).
function M._reset() state = nil end

return M
