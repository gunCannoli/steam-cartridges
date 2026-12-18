--- Trophy and achievement rarity from Exophase's public pages, for the emulator lists the core reads from local files
--- (RPCS3, shadPS4, Vita3K, Xenia: their files hold no rarity). No account, no cookies: the public game search and the
--- game's public trophy page (exophase_web.parse_awards_html reads its `data-average`). ADR-0123.
---
--- Exophase's API is unofficial and can change or go away at any time, so nothing depends on it:
---   - The core keeps its per-grade defaults until a figure arrives, and keeps a figure once written (the core's own copy).
---   - Every answer is cached on disk (exophase_rarity.json): a found game for M.FOUND_TTL_S, a miss for M.MISS_TTL_S. A
---     cached game's rarity is handed out again without a request, so Exophase being down changes nothing already filled.
---   - A breaker: a 429, a 5xx or no answer pauses the lookups for M.PAUSE_S (net.lua's own breaker on top); a Cloudflare
---     challenge or a reply that is not the expected shape (the API changed) pauses them for M.PAUSE_LONG_S. One log line each.
---   - Every response is shape-checked; a parse that finds nothing is "no match", never an empty rarity.
---
---   lookup({ title, alt_title?, platform = "ps3"|"ps4"|"vita"|"x360", achievements = { {id, name} } })
---     alt_title: the trophy set's own title (TROPCONF.SFM), searched when the shortcut's name finds no same-titled game.
---     -> { rarity = { [id] = pct }, matched, by_position, total, cached } | nil, reason
---     Names first (M.MIN_OVERLAP of them decide the page is the game), then position for the rest (M.map_awards).

local json = require("json")
local logger = require("logger")

local M = {}

M.SEARCH_URL = "https://api.exophase.com/public/archive/games?q=%s"
--- Exophase's platform slugs per console (a PS4 game sold for PS5 too lists both).
M.PLATFORMS = { ps3 = { "ps3" }, ps4 = { "ps4", "ps5" }, vita = { "ps-vita" }, x360 = { "xbox-360" } }
M.FOUND_TTL_S = 30 * 24 * 3600
M.MISS_TTL_S = 7 * 24 * 3600
M.PAUSE_S = 30 * 60
M.PAUSE_LONG_S = 6 * 3600
--- Trophy pages tried per game (regional copies of one game: the closest trophy count first).
M.MAX_PAGES = 2
--- Share of the local names that must match the page's for the page to be the game (certainty, plan § 4.2).
M.MIN_OVERLAP = 0.5

local HEADERS = {
  ["User-Agent"] = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
  Accept = "text/html,application/xhtml+xml,application/xml;q=0.9,application/json;q=0.8,*/*;q=0.7",
  ["Accept-Language"] = "en-US,en;q=0.9",
}

M.deps = {
  get = nil, -- fun(url, opts) -> res | nil, err ; nil = net.get
  now = nil, -- fun() -> unix seconds ; nil = os.time
  path = nil, -- fun() -> cache file ; nil = <data dir>/exophase_rarity.json
}

local cache = nil
local paused_until, pause_why = 0, nil

function M._reset() cache, paused_until, pause_why = nil, 0, nil end

local function now() return (M.deps.now or os.time)() end
local function cache_path()
  if M.deps.path then return M.deps.path() end
  return require("data_dir").path() .. "/exophase_rarity.json"
end

local function load()
  if cache then return cache end
  cache = {}
  local f = io.open(cache_path(), "rb")
  if f then
    local text = f:read("*a") or ""
    f:close()
    -- Only text that looks like JSON reaches the C decoder (knowledgebase: Backend RPC crash trap item 5).
    if text:find("^%s*{") then
      local ok, v = pcall(json.decode, text)
      if ok and type(v) == "table" then cache = v end
    end
  end
  return cache
end

local function save()
  local ok, text = pcall(json.encode, cache or {})
  if not ok then return end
  local f = io.open(cache_path(), "wb")
  if f then f:write(text) f:close() end
end

local function norm(s)
  s = tostring(s or ""):gsub("\226\132\162", ""):gsub("\194\174", ""):gsub("\194\169", "")
  s = require("exophase_web").html_unescape(s)
  return (s:lower():gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", ""))
end
M.norm = norm

local function url_encode(s)
  return (tostring(s or ""):gsub("([^%w%-%_%.%~])", function(c) return string.format("%%%02X", string.byte(c)) end))
end

local function is_cloudflare(body)
  local head = tostring(body or ""):sub(1, 4096):lower()
  return head:find("just a moment", 1, true) ~= nil or head:find("challenge-platform", 1, true) ~= nil
    or head:find("cf-browser-verification", 1, true) ~= nil
end

local function pause(seconds, why)
  paused_until, pause_why = now() + seconds, why
  logger:warn(string.format("[exophase:rarity] paused %d min (%s): the lists keep their default rarity, nothing else changes",
    math.floor(seconds / 60), why))
end

--- One GET through the breaker: the body, or nil and why (and the breaker trips).
local function fetch(url, want_json)
  local res, err = (M.deps.get or require("net").get)(url, { source = "exophase-rarity", headers = HEADERS, timeout = 20 })
  if not res then
    if err ~= "paused" then pause(M.PAUSE_S, "no answer") end
    return nil, err == "paused" and "paused" or "network"
  end
  local status, body = tonumber(res.status) or 0, type(res.body) == "string" and res.body or ""
  if is_cloudflare(body) then pause(M.PAUSE_LONG_S, "cloudflare") return nil, "cloudflare" end
  if status == 429 or status >= 500 or status == 0 then pause(M.PAUSE_S, "status=" .. status) return nil, "status-" .. status end
  if status ~= 200 then return nil, "status-" .. status end
  if want_json and not body:find("^%s*[{%[]") then pause(M.PAUSE_LONG_S, "shape: not JSON") return nil, "shape" end
  return body
end

--- Whether the lookups are paused (and why), for the frontend's log line.
function M.paused()
  if now() < paused_until then return true, pause_why end
  return false
end

--- The archive search's games for one console: { { title, total, url } }, or nil and why.
function M.search(title, platform)
  if not require("exophase_switch").on("search") then return nil, "disabled" end
  local body, why = fetch(string.format(M.SEARCH_URL, url_encode(title)), true)
  if not body then return nil, why end
  local ok, doc = pcall(json.decode, body)
  local list = ok and type(doc) == "table" and doc.success == true and type(doc.games) == "table" and doc.games.list or nil
  if type(list) ~= "table" then pause(M.PAUSE_LONG_S, "shape: no games.list") return nil, "shape" end
  local slugs, out = {}, {}
  for _, s in ipairs(M.PLATFORMS[platform] or {}) do slugs[s] = true end
  local any = platform == nil -- the Cartridge page's Exophase source: every platform
  for _, g in ipairs(list) do
    if type(g) == "table" and type(g.platforms) == "table" and type(g.endpoint_awards) == "string" then
      local on, names = any, {}
      for _, p in ipairs(g.platforms) do
        if type(p) == "table" then
          if slugs[tostring(p.slug)] then on = true end
          names[#names + 1] = tostring(p.name or p.slug or "")
        end
      end
      if on and (tonumber(g.total_awards) or 0) > 0 then
        out[#out + 1] = { title = tostring(g.title or ""), total = tonumber(g.total_awards) or 0,
          url = (g.endpoint_awards:gsub("#.*$", "")), platforms = table.concat(names, ", ") }
      end
    end
  end
  return out
end

--- Maps a page's awards onto the local list by name: { [id] = pct }, matched count. Pure.
function M.map_by_name(local_list, awards)
  local by_name, dup = {}, {}
  for _, a in ipairs(awards or {}) do
    local k = norm(a.name)
    if k ~= "" and type(a.global_pct) == "number" then
      if by_name[k] and by_name[k] ~= a.global_pct then dup[k] = true end
      by_name[k] = a.global_pct
    end
  end
  local out, n = {}, 0
  for _, a in ipairs(local_list or {}) do
    local k = norm(a.name)
    -- Two awards with the same name and different figures: neither is certain.
    if k ~= "" and by_name[k] and not dup[k] then
      out[tostring(a.id)] = by_name[k]
      n = n + 1
    end
  end
  return out, n
end

--- map_by_name, then position for what the names left: only when the page lists exactly as many awards as the local list
--- and every name match sits at its own position (one game, one order; a regional disc that translates some names
--- differently, e.g. the EU Demon's Souls' "Master Basher's Trophy" is Exophase's "Master Hitter's Trophy").
--- Returns { [id] = pct }, matched by name, filled by position. Pure.
function M.map_awards(local_list, awards)
  local rarity, n = M.map_by_name(local_list, awards)
  local list, pos = local_list or {}, 0
  if n == 0 or n == #list or #(awards or {}) ~= #list then return rarity, n, 0 end
  for i, a in ipairs(list) do
    if rarity[tostring(a.id)] ~= nil and norm(awards[i].name) ~= norm(a.name) then return rarity, n, 0 end
  end
  for i, a in ipairs(list) do
    local id, v = tostring(a.id), awards[i].global_pct
    if rarity[id] == nil and type(v) == "number" then rarity[id] = v pos = pos + 1 end
  end
  return rarity, n, pos
end

local function key_of(req) return tostring(req.platform) .. "|" .. norm(req.title) end

--- The rarity of one emulator list (see the header). Cached answers first; a miss is remembered.
function M.lookup(req)
  if not require("exophase_switch").on("rarity") then return nil, "disabled" end
  if type(req) ~= "table" or not M.PLATFORMS[tostring(req.platform)] or norm(req.title) == "" then return nil, "bad request" end
  local list = type(req.achievements) == "table" and req.achievements or {}
  if #list == 0 then return nil, "empty list" end
  local c = load()
  local key = key_of(req)
  local hit = c[key]
  if type(hit) == "table" then
    local age = now() - (tonumber(hit.at) or 0)
    if hit.miss and age < M.MISS_TTL_S then return nil, "no match (cached)" end
    if type(hit.awards) == "table" and age < M.FOUND_TTL_S then
      local rarity, n, pos = M.map_awards(list, hit.awards)
      if n > 0 then return { rarity = rarity, matched = n + pos, by_position = pos, total = #list, cached = true } end
    end
  end
  if M.paused() then return nil, "paused" end

  local titles = { req.title }
  if type(req.alt_title) == "string" and norm(req.alt_title) ~= "" and norm(req.alt_title) ~= norm(req.title) then titles[2] = req.alt_title end
  local games, cands = {}, {}
  for _, t in ipairs(titles) do
    local found, why = M.search(t, req.platform)
    if not found then return nil, why end
    games = found
    local want = norm(t)
    for _, g in ipairs(found) do if norm(g.title) == want then cands[#cands + 1] = g end end
    if #cands > 0 then break end
  end
  table.sort(cands, function(a, b) return math.abs(a.total - #list) < math.abs(b.total - #list) end)

  local tried = 0
  for _, g in ipairs(cands) do
    if tried >= M.MAX_PAGES then break end
    tried = tried + 1
    local body, perr = fetch(g.url, false)
    if not body then return nil, perr end
    local awards = require("exophase_web").parse_awards_html(body)
    if type(awards) == "table" then
      local slim = {}
      for _, a in ipairs(awards) do
        if type(a.global_pct) == "number" then slim[#slim + 1] = { name = a.name, global_pct = a.global_pct } end
      end
      local rarity, n, pos = M.map_awards(list, slim)
      if n > 0 and n >= #list * M.MIN_OVERLAP then
        c[key] = { at = now(), awards = slim }
        save()
        logger:info(string.format("[exophase:rarity] %s list: page %d of %d, matched %d of %d by name, %d by position", tostring(req.platform),
          tried, #cands, n, #list, pos))
        return { rarity = rarity, matched = n + pos, by_position = pos, total = #list, cached = false }
      end
    elseif #body > 0 then
      logger:info(string.format("[exophase:rarity] %s list: a trophy page parsed to nothing (bytes=%d)", tostring(req.platform), #body))
    end
  end
  c[key] = { at = now(), miss = true }
  save()
  logger:info(string.format("[exophase:rarity] %s list: no certain match (search=%d same-title=%d pages=%d)", tostring(req.platform),
    #games, #cands, tried))
  return nil, "no match"
end

-- ---------------------------------------------------------------------------------------------------------------
-- The Cartridge page's Exophase source (ADR-0122 phase 2): any game's public awards page, linked by hand.

--- An Exophase game page address, normalised to https://www.exophase.com/game/<slug>/<kind>/, and its slug; or nil. Pure.
function M.page_url(text)
  local s = tostring(text or ""):match("^%s*(.-)%s*$")
  local slug, kind = s:match("^https?://[%w%.]*exophase%.com/game/([%w%-_]+)/(%a+)")
  if not slug then slug, kind = s:match("^[%w%.]*exophase%.com/game/([%w%-_]+)/(%a+)") end
  if not slug then return nil end
  kind = kind:lower()
  if kind ~= "achievements" and kind ~= "trophies" and kind ~= "awards" then return nil end
  return "https://www.exophase.com/game/" .. slug .. "/" .. kind .. "/", slug
end

--- The game's name and platform from a page's <title> ("Demon&#039;s Souls Trophies - PS3 - Exophase.com"). Pure.
function M.page_title(html)
  local t = tostring(html or ""):match("<title>(.-)</title>")
  if not t then return nil end
  t = require("exophase_web").html_unescape(t):gsub("%s+", " "):match("^%s*(.-)%s*$")
  t = t:gsub("%s*%-%s*Exophase%.com$", "")
  local name, platform = t:match("^(.-)%s+%-%s+([^%-]+)$")
  name = name or t
  name = name:gsub("%s+[Tt]rophies$", ""):gsub("%s+[Aa]chievements$", ""):gsub("%s+[Aa]wards$", "")
  if name == "" then return nil end
  return name, platform and platform:match("^%s*(.-)%s*$") or nil
end

--- One game page, read through the breaker: { url, slug, title, platform, awards = { {id, name, description, icon,
--- hidden, global_pct} } }, or nil and why ("address", "paused", "cloudflare", "status-404", "no awards").
function M.page(text)
  local url, slug = M.page_url(text)
  if not url then return nil, "address" end
  if not require("exophase_switch").on("page") then return nil, "disabled" end
  if M.paused() then return nil, "paused" end
  local body, why = fetch(url, false)
  if not body then return nil, why end
  local awards, groups = require("exophase_web").parse_awards_html(body)
  if type(awards) ~= "table" or #awards == 0 then
    logger:info(string.format("[exophase:link] page parsed to nothing (bytes=%d)", #body))
    return nil, "no awards"
  end
  local title, platform = M.page_title(body)
  logger:info(string.format("[exophase:link] page ok awards=%d groups=%d rarity=%s platform=%s", #awards,
    groups and #groups or 0, tostring(awards[1].global_pct ~= nil), tostring(platform ~= nil)))
  return { url = url, slug = slug, title = title or slug, platform = platform, awards = awards, groups = groups }
end

return M
