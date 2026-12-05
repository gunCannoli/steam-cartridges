--- Store search: title -> native Steam appid (resolution step 3).
---
--- Adapted from research/game-data-linker `steam_search_appid` (MIT). Only an
--- exact normalised match is returned as `exact`; edition-word and near matches
--- are suggestions and are never applied automatically (ADR-0008 spirit).

local json      = require("json")
local normalize = require("steam_store_normalize")
local throttle  = require("steam_store_throttle")

local M = {}

local MAX_SUGGESTIONS = 5

local function url_encode(str)
  return (tostring(str):gsub("([^%w%-%_%.%~])", function(c) return string.format("%%%02X", c:byte()) end))
end

function M.url(title)
  return "https://store.steampowered.com/api/storesearch/?term=" .. url_encode(title) .. "&cc=us&l=english"
end

--- Classify parsed storesearch items against the query. Pure.
---@return table { exact = {appid,name}|nil, suggestions = { {steam_appid,name,reason} } }
function M.classify_items(title, items)
  local exacts, suggestions = {}, {}
  for _, it in ipairs(type(items) == "table" and items or {}) do
    if type(it) == "table" and it.id and it.name and (it.type == nil or it.type == "app") then
      local kind = normalize.classify(title, it.name)
      if kind == "exact" then
        exacts[#exacts + 1] = { appid = tonumber(it.id), name = it.name }
      elseif kind == "edition" then
        suggestions[#suggestions + 1] = { steam_appid = tonumber(it.id), name = it.name, reason = "edition" }
      elseif normalize.is_near(title, it.name) then
        suggestions[#suggestions + 1] = { steam_appid = tonumber(it.id), name = it.name, reason = "near" }
      end
    end
  end
  local out = { suggestions = {} }
  if #exacts == 1 then
    out.exact = exacts[1]
  else
    -- Zero exacts, or several with the same name: never pick one silently.
    for _, e in ipairs(exacts) do
      out.suggestions[#out.suggestions + 1] = { steam_appid = e.appid, name = e.name, reason = "near" }
    end
  end
  for _, s in ipairs(suggestions) do
    if #out.suggestions < MAX_SUGGESTIONS then out.suggestions[#out.suggestions + 1] = s end
  end
  return out
end

--- The Steam game Library Setup proposes for a search result (plan Q9, the user 2026-10-22): the exact hit, else the first
--- edition hit ("The Witcher 3: Wild Hunt" is only on Steam as "... — Remastered"). Safe because nothing is applied
--- before the user's Yes (ADR-0086); two exact hits of one name (Resident Evil 4, 2005 and 2023) still propose nothing.
---@param result table  what M.search / M.classify_items returned
---@return table|nil { appid, name, kind = "exact" | "edition" }
function M.proposal(result)
  if type(result) ~= "table" then return nil end
  if result.exact then return { appid = result.exact.appid, name = result.exact.name, kind = "exact" } end
  for _, s in ipairs(result.suggestions or {}) do
    if s.reason == "edition" then return { appid = s.steam_appid, name = s.name, kind = "edition" } end
  end
  return nil
end

local MAX_CANDIDATES = 10

--- The Steam app id a Cartridge search names (pure): a store, community, SteamDB or s.team link gives the id alone
--- (`only` = true); plain digits give the id and are searched as a title too (`only` = false: "1942" is also a title).
--- nil when the term names no id.
function M.app_id_of(term)
  local t = tostring(term or "")
  local id = t:match("store%.steampowered%.com/app/(%d+)") or t:match("steamcommunity%.com/app/(%d+)")
    or t:match("steamdb%.info/app/(%d+)") or t:match("s%.team/a/(%d+)")
  if id then return tonumber(id), true end
  id = t:match("^%s*(%d+)%s*$")
  if id and #id <= 10 and tonumber(id) > 0 then return tonumber(id), false end
  return nil, nil
end

--- Manual link picker (Cartridge page, Game Data editor): the store's own hits for a typed term, unclassified. Read-only:
--- nothing is mapped, suggested or cached (unlike M.search). Returns { candidates = { { steam_appid, name, by_id?, kind?, unverified? } } } | { error }.
--- An app id or a Steam link looks that app up directly (a request from a user: an unlisted game is never in the title
--- search, but its appdetails answer). An id Steam's store has no page for (unlisted, removed, region-locked) is still
--- offered, `unverified`, when nothing else matched: linking it is what editing steam_store.json by hand did.
---@param details? fun(steam_appid: number, http_get: function): table|nil, string|nil   injectable for tests
function M.candidates(term, http_get, details)
  term = tostring(term or ""):match("^%s*(.-)%s*$")
  -- The user's own search: never held back by the offline breaker (see steam_store_throttle.http_get).
  http_get = http_get or function(url) return throttle.http_get(url, { user_action = true }) end
  local out = {}
  local id, only = M.app_id_of(term)
  local id_missing = false
  if id then
    details = details or function(appid, get) return require("steam_store_appdetails").fetch(appid, get) end
    local data, derr = details(id, http_get)
    if type(data) == "table" and data.name then
      out[1] = { steam_appid = id, name = tostring(data.name), by_id = true, kind = data.type and tostring(data.type) or nil }
    elseif derr ~= nil and derr ~= "app not found" then
      if only then return { error = tostring(derr), candidates = {} } end
    else
      id_missing = true
    end
    if only then
      if id_missing then out[1] = { steam_appid = id, name = "Steam app " .. id, by_id = true, unverified = true } end
      return { candidates = out }
    end
  end
  if #term < 2 then
    if id_missing then out[#out + 1] = { steam_appid = id, name = "Steam app " .. id, by_id = true, unverified = true } end
    return { candidates = out }
  end
  local body, err = http_get(M.url(term))
  if not body then
    if #out > 0 then return { candidates = out } end
    return { error = tostring(err or "request failed"), candidates = {} }
  end
  local ok, data = pcall(json.decode, body)
  if not ok or type(data) ~= "table" then
    if #out > 0 then return { candidates = out } end
    return { error = "bad response", candidates = {} }
  end
  for _, it in ipairs(type(data.items) == "table" and data.items or {}) do
    if type(it) == "table" and it.id and it.name and (it.type == nil or it.type == "app") and tonumber(it.id) ~= id then
      out[#out + 1] = { steam_appid = tonumber(it.id), name = it.name }
      if #out >= MAX_CANDIDATES then break end
    end
  end
  if id_missing and #out == 0 then out[1] = { steam_appid = id, name = "Steam app " .. id, by_id = true, unverified = true } end
  return { candidates = out }
end

--- Search the store for a shortcut title.
---@param title string
local search_cache = {}

function M.put_search(title, result)
  local norm = normalize.normalize(title)
  if norm ~= "" and result then search_cache[norm] = result end
end

---@param http_get? fun(url: string): string|nil, string|nil   injectable for tests
---@param store? table   steam_store_store; enables the negative cache
---@return table  { exact?, suggestions } | { skipped = "negative" } | { error }
function M.search(title, http_get, store)
  local norm = normalize.normalize(title)
  if norm == "" then return { suggestions = {} } end
  if search_cache[norm] then return search_cache[norm] end
  if store and store.is_negative(norm) then return { skipped = "negative", suggestions = {} } end

  http_get = http_get or throttle.http_get
  local body, err = http_get(M.url(title))
  if not body then return { error = tostring(err or "request failed"), suggestions = {} } end

  local ok, data = pcall(json.decode, body)
  if not ok or type(data) ~= "table" then return { error = "bad response", suggestions = {} } end

  local out = M.classify_items(title, data.items)
  if not out.exact and #out.suggestions == 0 and store then store.set_negative(norm) end
  return out
end

return M
