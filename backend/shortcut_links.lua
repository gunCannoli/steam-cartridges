--- ADR-0117: a user's own shortcut linked to the store game it matches (by its name, or a launch link such as ms-xbl-), so
--- the plugin adds that game's achievements, Game Info and artwork to the user's shortcut instead of making a second one.
--- <data dir>/shortcut_links.json: { version = 1, links = { ["<appid>"] = { kind, key, by, at } } }.
--- A link never changes the shortcut (name, target, collection): it only tells store_service which store game it is.
--- No network here.

local json     = require("json")
local utils    = require("utils")
local data_dir = require("data_dir")

local M = {}

local FILE = "shortcut_links.json"
local state = nil
M._path = nil -- test override

--- Stores a link can name: the ones whose achievements or Game Info this plugin can push (store_service reads them).
M.KINDS = { xbox = true, epic = true, gog = true, ubisoft = true, ea = true, battlenet = true }

local function path() return M._path or data_dir.file(FILE) end

local function load()
  if state then return state end
  state = { version = 1, links = {} }
  local text = utils.read_file(path())
  if text and #text > 0 and text:find("^%s*{") then
    local ok, data = pcall(json.decode, text)
    if ok and type(data) == "table" and type(data.links) == "table" then state.links = data.links end
  end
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

local function id_of(appid)
  local n = tonumber(appid)
  return n and tostring(math.floor(n)) or nil
end

--- Link a user's shortcut to a store game. `by`: "name" | "title-id". Returns whether it was stored.
function M.link(appid, kind, key, by)
  local id = id_of(appid)
  if not id or not M.KINDS[kind] or type(key) ~= "string" or key == "" then return false end
  load().links[id] = { kind = kind, key = key, by = tostring(by or "name"), at = os.time() }
  save()
  return true
end

--- The link of a shortcut ({ kind, key, by }) or nil.
function M.of(appid)
  local id = id_of(appid)
  local l = id and load().links[id]
  if type(l) ~= "table" or type(l.kind) ~= "string" or type(l.key) ~= "string" then return nil end
  return l
end

--- Every link of one store: { { appid, key, by } }.
function M.list(kind)
  local out = {}
  for id, l in pairs(load().links) do
    if type(l) == "table" and l.kind == kind then out[#out + 1] = { appid = tonumber(id), key = l.key, by = l.by } end
  end
  table.sort(out, function(a, b) return a.appid < b.appid end)
  return out
end

function M.unlink(appid)
  local id = id_of(appid)
  if not id or load().links[id] == nil then return false end
  load().links[id] = nil
  save()
  return true
end

--- Tests: forget the cached state (after changing _path).
function M._reset() state = nil end

return M
