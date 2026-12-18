--- Public Exophase profile achievements (ported from PlayniteAchievements, MIT: ExophasePublicApiClient / ExophaseApiClient).
--- Uses Exophase's public profile page and public JSON API: no password, no cookies, no expiring tokens.
--- Serves as the achievement source for EA and Battle.net, and as a fallback for Xbox, Epic, GOG and Ubisoft when not signed in.
---
--- Endpoints (all public GET, no auth):
---   https://www.exophase.com/user/<username>/                                       -> numeric playerProfileId + linked services
---   https://api.exophase.com/public/player/<profileId>/games?page=<p>&environment=<env>&sort=1&showHidden=0&me=0&query=
---                                                                                   -> player's games on that platform
---   https://api.exophase.com/public/player/<masterPlayerId>/game/<masterId>/earned?last=0
---                                                                                   -> earned awards + unix timestamps
---   <endpoint_awards without #fragment>                                             -> full award list (names, descriptions, icons, rarity, hidden)
---
--- Stored in data_dir .env (via web_config): exophase_username, exophase_profile_id, exophase_services. Never logged.

local json   = require("json")
local switch = require("exophase_switch")
local logger = require("logger")

local M = {}

M.PROFILE_URL = "https://www.exophase.com/user/%s/"
M.GAMES_URL   = "https://api.exophase.com/public/player/%s/games?page=%d&environment=%s&sort=1&showHidden=0&me=0&query="
M.EARNED_URL  = "https://api.exophase.com/public/player/%s/game/%s/earned?last=0"

M.GAMES_TTL_SECONDS = 300
M.MAX_GAMES_PAGES   = 20
M.PAGE_SIZE         = 50
M.PAUSE_S           = 30 * 60
M.PAUSE_LONG_S      = 6 * 3600

--- Store id -> Exophase environment_slug candidates (in query order).
M.STORE_ENVS = {
  ea        = { "origin" },
  xbox      = { "xbox" },
  epic      = { "epic" },
  gog       = { "gog" },
  ubisoft   = { "uplay", "ubisoft" },
  battlenet = { "blizzard" },
}

local HEADERS = {
  ["User-Agent"] = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
  Accept = "text/html,application/xhtml+xml,application/xml;q=0.9,application/json;q=0.8,*/*;q=0.7",
  ["Accept-Language"] = "en-US,en;q=0.9",
}

--- Injectable for tests. nil = the real dependency.
M.deps = {
  get   = nil, -- fun(url, opts) -> res | nil, err ; nil = net.get
  now   = nil, -- fun() -> unix seconds ; nil = os.time
  store = nil, -- { get = fun(key) -> string|nil, save = fun(map) } ; nil = web_config
}

local games_cache = {} -- [env] = { games = {}, at = unix }
local page_cache  = {} -- [url] = { { id, name, description, icon, unlockedIcon, hidden, global_pct }, ... }
local paused_until, pause_why = 0, nil

function M._reset()
  games_cache = {}
  page_cache  = {}
  paused_until, pause_why = 0, nil
end

local function now() return (M.deps.now or os.time)() end

local function trip_breaker(why, long_pause)
  local secs = long_pause and M.PAUSE_LONG_S or M.PAUSE_S
  paused_until = now() + secs
  pause_why = tostring(why or "unavailable")
  logger:warn(string.format("[store:exophase] paused %dm (%s); plugin keeps working without Exophase", math.floor(secs / 60), pause_why))
end

local function is_paused()
  if paused_until <= 0 then return false end
  if now() >= paused_until then
    paused_until, pause_why = 0, nil
    return false
  end
  return true
end
local function get(url)
  return (M.deps.get or require("net").get)(url, { source = "exophase", headers = HEADERS, timeout = 20 })
end
local function stored(key)
  if M.deps.store then return M.deps.store.get(key) end
  return require("web_config").get_value(key)
end
local function save(map)
  if M.deps.store then return M.deps.store.save(map) end
  return require("web_config").save_credentials(map)
end

local function is_cloudflare(body)
  if type(body) ~= "string" or body == "" then return false end
  local head = body:sub(1, 4096):lower()
  return head:find("just a moment", 1, true) ~= nil
    or head:find("cf-browser-verification", 1, true) ~= nil
    or head:find("challenge-platform", 1, true) ~= nil
    or head:find("attention required! | cloudflare", 1, true) ~= nil
end

local function clean_err(err)
  if err == nil then return "none" end
  local s = tostring(err):gsub("%s+", " "):sub(1, 80)
  return s ~= "" and s or "none"
end

-- Only text that looks like JSON reaches the C decoder (a C-function error can take down the host even under pcall).
local function decode(res)
  if not res or type(res.body) ~= "string" or not res.body:find("^%s*[{%[]") then return nil end
  local ok, v = pcall(json.decode, res.body)
  return ok and type(v) == "table" and v or nil
end

local function url_encode(s)
  return (tostring(s or ""):gsub("([^%w%-%_%.%~])", function(c)
    return string.format("%%%02X", string.byte(c))
  end))
end

local function utf8_char(cp)
  if cp < 0x80 then return string.char(cp) end
  if cp < 0x800 then
    return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + (cp % 0x40))
  end
  if cp < 0x10000 then
    return string.char(
      0xE0 + math.floor(cp / 0x1000),
      0x80 + (math.floor(cp / 0x40) % 0x40),
      0x80 + (cp % 0x40)
    )
  end
  if cp <= 0x10FFFF then
    return string.char(
      0xF0 + math.floor(cp / 0x40000),
      0x80 + (math.floor(cp / 0x1000) % 0x40),
      0x80 + (math.floor(cp / 0x40) % 0x40),
      0x80 + (cp % 0x40)
    )
  end
  return ""
end

local NAMED_ENTITIES = {
  amp = "&", lt = "<", gt = ">", quot = '"', apos = "'", nbsp = " ",
  ndash = "-", mdash = "-", lsquo = "'", rsquo = "'", ldquo = '"', rdquo = '"', hellip = "...",
}

--- Decode HTML entities and collapse whitespace (pure).
function M.html_unescape(s)
  local out = tostring(s or "")
  out = out:gsub("&#[xX](%x+);", function(h)
    local cp = tonumber(h, 16)
    return cp and utf8_char(cp) or ""
  end)
  out = out:gsub("&#(%d+);", function(d)
    local cp = tonumber(d)
    return cp and utf8_char(cp) or ""
  end)
  out = out:gsub("&(%a+);", function(name)
    return NAMED_ENTITIES[name:lower()] or ("&" .. name .. ";")
  end)
  out = out:gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  return out
end

local function strip_tags(s)
  return M.html_unescape(tostring(s or ""):gsub("<[^>]+>", " "))
end

--- Normalize a host-relative Exophase image path to a full https://m.exophase.com/ URL (pure).
function M.normalize_image_url(url)
  local s = tostring(url or ""):gsub("^%s+", ""):gsub("%s+$", "")
  if s == "" then return "" end
  if s:find("^https?://") then return s end
  if s:find("^//") then return "https:" .. s end
  return "https://m.exophase.com/" .. s:gsub("^/+", "")
end

--- An award icon at Exophase's large size (pure). Award pages show `/awards/s/` (64 px); `/awards/l/` is the same picture
--- at 240 px where Exophase has it (PSN, Xbox, Steam; GOG answers 64 there too), checked live 2026-12-05. Steam draws an
--- achievement up to 184 px, so the 64 px one was blurry; the icon fixer then makes it a 128 px centre square (ADR-0126).
function M.large_award_icon(url)
  local s = tostring(url or "")
  if not s:find("^https://m%.exophase%.com/") then return s end
  return (s:gsub("/awards/s/", "/awards/l/", 1))
end

--- Parse a public Exophase user profile page HTML -> profile_id (string), services (list of slugs) (pure).
function M.parse_profile(html)
  if type(html) ~= "string" or html == "" then return nil, {} end
  local pid
  for tag in html:gmatch("<div[^>]+>") do
    if tag:find("user%-header", 1, false) then
      pid = tag:match('data%-playerid="(%d+)"')
      if pid then break end
    end
  end
  if not pid then pid = html:match("window%.playerProfileId%s*=%s*['\"]?(%d+)['\"]?") end
  if not pid then pid = html:match('"master_playerid"%s*:%s*(%d+)') end
  if not pid then pid = html:match("\\u0022master_playerid\\u0022\\u003A(%d+)") end
  if not pid or pid == "0" then return nil, {} end

  local services, seen = {}, {}
  for tag in html:gmatch("<li[^>]+>") do
    local env = tag:match('data%-environment="([%w%-]+)"')
    local spid = tag:match('data%-playerid="(%d+)"')
    if env and spid and env ~= "global" and not seen[env] then
      seen[env] = true
      services[#services + 1] = env
    end
  end
  return pid, services
end

--- Clean an Exophase `<h3 class="dlc-add-on">` heading into a Steam achievement-set name (pure).
local function clean_group_heading(raw)
  local s = strip_tags(raw)
  s = s:gsub("%s+[Aa]chievements$", ""):gsub("%s+[Tt]rophies$", ""):gsub("%s+[Aa]wards$", "")
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Parse an Exophase game achievement page HTML into a list of achievement definitions, plus an optional `groups`
--- array when `<h3 class="dlc-add-on">` sections are present (pure).
--- Returns (list, groups) where `groups` is nil for single-group pages so existing 1-return callers keep working.
function M.parse_awards_html(html)
  if type(html) ~= "string" or html == "" then return nil, nil end

  -- Find all DLC / add-on section headings in document order: `<h3 class="dlc-add-on"><span>...</span></h3>`.
  local headers = {}
  local hpos = 1
  while true do
    local s, e, tag_attrs, inner = html:find("<h3([^>]*)>(.-)</h3>", hpos)
    if not s then break end
    if tag_attrs:find("dlc%-add%-on", 1, false) then
      local name = clean_group_heading(inner)
      if name ~= "" then
        headers[#headers + 1] = { pos = s, name = name }
      end
    end
    hpos = e + 1
  end

  local list, seen = {}, {}
  local group_counts = {}
  local has_headers = #headers > 0
  local h_idx = 0
  local cursor = 1

  while true do
    local s, e, attrs, inner = html:find("<li([^>]*)>(.-)</li>", cursor)
    if not s then break end
    cursor = e + 1
    if has_headers then
      while headers[h_idx + 1] and headers[h_idx + 1].pos < s do
        h_idx = h_idx + 1
      end
    end
    local master = attrs:match('data%-master="(%d+)"')
    if master and master ~= "" and not seen[master] then
      local title_block = inner:match('<div[^>]*award%-title[^>]*>(.-)</div>')
      if title_block then
        seen[master] = true
        local link_text = title_block:match("<a[^>]*>(.-)</a>")
        local name = strip_tags(link_text or title_block)
        if name == "" then name = master end
        local desc_block = inner:match('<div[^>]*award%-description[^>]*>(.-)</div>')
        local desc = desc_block and strip_tags(desc_block) or ""
        -- An attribute before src can hold markup (data-tippy-content="<strong>Name</strong> ..."): `<img[^>]*src=` stops at
        -- its `>` and found no icon on such pages (a Steam game's, 2026-12-05). The award image's own src first.
        local img_src = inner:match('award%-image[^"]*"[^<]-src="([^"]+)"') or inner:match('<img[^>]*src="([^"]+)"')
          or inner:match('<img.-src="([^"]+)"') or ""
        local icon = M.large_award_icon(M.normalize_image_url(img_src))
        local cls = " " .. (attrs:match('class="([^"]*)"') or "") .. " "
        local hidden = cls:find(" secret ", 1, true) ~= nil
        local avg = tonumber(attrs:match('data%-average="([%d%.]+)"'))
        local id = "exophase:" .. master
        local gid = has_headers and h_idx or nil
        if gid ~= nil then
          group_counts[gid] = (group_counts[gid] or 0) + 1
        end
        list[#list + 1] = {
          id = id,
          name = name,
          description = desc,
          icon = icon,
          unlockedIcon = icon,
          hidden = hidden,
          global_pct = avg,
          group_id = gid,
        }
      end
    end
  end
  if #list == 0 then return nil, nil end

  if not has_headers then return list, nil end
  local groups = {}
  if (group_counts[0] or 0) > 0 then
    groups[#groups + 1] = { id = 0, name = "", dlc_appid = 0, order = 0, kind = "base" }
  end
  for i, h in ipairs(headers) do
    if (group_counts[i] or 0) > 0 then
      groups[#groups + 1] = { id = i, name = h.name, dlc_appid = 0, order = i, kind = "dlc" }
    end
  end
  if #groups > 1 or (#groups == 1 and groups[1].id ~= 0) then
    return list, groups
  end
  return list, nil
end

--- Parse /public/player/<masterPlayerId>/game/<masterId>/earned?last=0 JSON -> { ["exophase:<id>"] = unix } (pure).
function M.parse_earned(doc)
  if type(doc) ~= "table" or doc.success ~= true or type(doc.list) ~= "table" then return nil end
  local unlocks = {}
  for _, it in ipairs(doc.list) do
    if type(it) == "table" then
      local mid = it.masterAwardId or it.awardid
      if mid and tonumber(mid) and tonumber(mid) > 0 then
        local key = "exophase:" .. tostring(math.floor(tonumber(mid)))
        unlocks[key] = tonumber(it.timestamp) or 0
      end
    end
  end
  return unlocks
end

local function norm_title(s)
  return tostring(s or "")
    :gsub("\226\132\162", ""):gsub("\194\174", ""):gsub("\194\169", "")
    :lower():gsub("[^%w]+", " "):gsub("^%s+", ""):gsub("%s+$", "")
end

local EDITION_SUFFIXES = {
  "game of the year edition",
  "ea play pro edition",
  "definitive edition",
  "complete edition",
  "ultimate edition",
  "deluxe edition",
  "standard edition",
  "gold edition",
  "goty edition",
  "windows 10",
  "windows",
  "edition",
  "goty",
  "pc",
}

local function base_title(s)
  local n = norm_title(s)
  local changed = true
  while changed do
    changed = false
    for _, suf in ipairs(EDITION_SUFFIXES) do
      local pat = " " .. suf .. "$"
      if n:find(pat) then
        n = n:gsub(pat, ""):gsub("%s+$", "")
        changed = true
        break
      end
    end
  end
  return n
end

local function game_score(g)
  local has_url = type(g.endpoint_awards) == "string" and g.endpoint_awards ~= "" and 1 or 0
  local total   = tonumber(g.total_awards) or 0
  local earned  = tonumber(g.earned_awards) or 0
  return has_url * 1000000 + (total > 0 and 100000 or 0) + earned * 100 + math.min(total, 99)
end

local function best_of(candidates)
  if #candidates == 0 then return nil end
  table.sort(candidates, function(a, b) return game_score(a) > game_score(b) end)
  return candidates[1]
end

--- Match an installed game's title against a player's Exophase games list (pure).
--- Returns the matched game entry, and how it matched ("exact" | "base" | "contains"), or nil.
function M.match_game(games, title)
  local want = norm_title(title)
  if want == "" or type(games) ~= "table" or #games == 0 then return nil end

  local exact = {}
  for _, g in ipairs(games) do
    if norm_title(g.title) == want then exact[#exact + 1] = g end
  end
  if #exact > 0 then return best_of(exact), "exact" end

  local want_base = base_title(title)
  if want_base ~= "" then
    local base_hits = {}
    for _, g in ipairs(games) do
      if base_title(g.title) == want_base then base_hits[#base_hits + 1] = g end
    end
    if #base_hits > 0 then return best_of(base_hits), "base" end
  end

  local sub_hits = {}
  for _, g in ipairs(games) do
    local gt = norm_title(g.title)
    if #gt >= 4 and #want >= 4 and (want:find(gt, 1, true) or gt:find(want, 1, true)) then
      sub_hits[#sub_hits + 1] = g
    end
  end
  if #sub_hits == 1 then return sub_hits[1], "contains" end
  return nil
end

--- Public status for the settings panel and diagnostics.
function M.status()
  -- ADR-0137: off, so every caller (store fallbacks, the settings panel, the report) sees it as not set up.
  if not switch.ENABLED then return { configured = false, disabled = true } end
  local user = stored("exophase_username")
  local pid  = stored("exophase_profile_id")
  if not user or not pid or not pid:match("^%d+$") then
    return { configured = false }
  end
  local raw = stored("exophase_services") or ""
  local services = {}
  for s in raw:gmatch("[^,]+") do
    if s ~= "" then services[#services + 1] = s end
  end
  return { configured = true, username = user, services = services }
end

--- Validate a public Exophase username and save its numeric profile id.
function M.set_user(username)
  if not switch.on("set_user") then return { ok = false, error = switch.MESSAGE } end
  local u = tostring(username or ""):gsub("^%s+", ""):gsub("%s+$", "")
  -- Also accept a pasted profile URL like https://www.exophase.com/user/foo/
  u = u:match("exophase%.com/user/([^/%?#]+)") or u
  if u == "" or not u:match("^[%w%-%_%.]+$") then
    logger:info("[store:exophase] profile lookup ok=false reason=invalid-username")
    return { ok = false, error = "Enter a valid Exophase username." }
  end
  local url = string.format(M.PROFILE_URL, url_encode(u))
  local res, err = get(url)
  local status = res and tonumber(res.status) or 0
  local body = res and type(res.body) == "string" and res.body or ""
  local cf = is_cloudflare(body)
  if status == 404 then
    logger:info(string.format("[store:exophase] profile lookup ok=false status=404 bytes=%d", #body))
    return { ok = false, error = "Exophase profile not found. Check the username and make sure your profile is public." }
  end
  if status ~= 200 or body == "" then
    logger:warn(string.format("[store:exophase] profile lookup ok=false status=%d err=%s cloudflare=%s bytes=%d",
      status, clean_err(err), tostring(cf), #body))
    local msg = cf and "Exophase blocked the request (Cloudflare challenge). Try again later."
      or (err == "paused" and "Exophase is temporarily paused after rate limiting. Try again later.")
      or ("Could not reach Exophase right now (HTTP " .. tostring(status) .. ").")
    return { ok = false, error = msg }
  end
  local pid, services = M.parse_profile(body)
  if not pid then
    logger:warn(string.format("[store:exophase] profile lookup ok=false status=200 reason=no-profile-id cloudflare=%s bytes=%d",
      tostring(cf), #body))
    return { ok = false, error = "Could not read that Exophase profile. Make sure it is public." }
  end
  save({
    exophase_username   = u,
    exophase_profile_id = pid,
    exophase_services   = table.concat(services, ","),
  })
  M._reset()
  logger:info(string.format("[store:exophase] profile lookup ok=true status=200 services=%d list=%s",
    #services, #services > 0 and table.concat(services, ",") or "none"))
  return { ok = true, username = u, services = services }
end

--- Clear the saved Exophase profile.
function M.clear_user()
  M._reset()
  save({ exophase_username = "", exophase_profile_id = "", exophase_services = "" })
  logger:info("[store:exophase] profile cleared")
  return { ok = true }
end

local function fetch_env_games(profile_id, env)
  local cached = games_cache[env]
  if cached and (now() - cached.at) < M.GAMES_TTL_SECONDS then
    return cached.games, nil, true
  end
  local out, seen, pages_read, with_awards = {}, {}, 0, 0
  for page = 1, M.MAX_GAMES_PAGES do
    local url = string.format(M.GAMES_URL, profile_id, page, url_encode(env))
    local res, err = get(url)
    local status = res and tonumber(res.status) or 0
    local body = res and type(res.body) == "string" and res.body or ""
    local cf = is_cloudflare(body)
    local doc = status == 200 and decode(res) or nil
    if not doc or doc.success ~= true then
      if page == 1 then
        logger:warn(string.format("[store:exophase] games env=%s page=1 ok=false status=%d err=%s cloudflare=%s json=%s bytes=%d",
          env, status, clean_err(err), tostring(cf), tostring(doc ~= nil), #body))
        if cf then
          trip_breaker("cloudflare", true)
        elseif status == 429 or status >= 500 or status == 0 then
          trip_breaker(err or ("http-" .. tostring(status)), false)
        elseif status == 200 and not doc then
          trip_breaker("unexpected-shape", true)
        end
        return nil, err or (cf and "cloudflare") or ("http-" .. tostring(status)), false
      end
      if status ~= 200 or not doc then
        logger:warn(string.format("[store:exophase] games env=%s page=%d truncated status=%d err=%s cloudflare=%s",
          env, page, status, clean_err(err), tostring(cf)))
      end
      break
    end
    pages_read = page
    local page_games = type(doc.games) == "table" and doc.games or {}
    for _, g in ipairs(page_games) do
      if type(g) == "table" and tonumber(g.master_id) and tonumber(g.master_id) > 0 then
        local mid = math.floor(tonumber(g.master_id))
        if not seen[mid] then
          seen[mid] = true
          local meta = type(g.meta) == "table" and g.meta or {}
          local ep = type(meta.endpoint_awards) == "string" and meta.endpoint_awards or ""
          local mpid = tonumber(g.master_playerid)
          if not mpid or mpid <= 0 then
            mpid = tonumber(ep:match("#(%d+)$"))
          end
          local total = tonumber(g.total_awards or meta.total_awards) or 0
          if total > 0 and ep ~= "" then with_awards = with_awards + 1 end
          out[#out + 1] = {
            master_id       = mid,
            master_playerid = mpid and math.floor(mpid) or nil,
            title           = tostring(meta.title or g.title or ""),
            environment     = tostring(meta.environment_slug or env),
            total_awards    = total,
            earned_awards   = tonumber(g.earned_awards) or 0,
            endpoint_awards = ep:gsub("#.*$", ""),
          }
        end
      end
    end
    if #page_games < M.PAGE_SIZE then break end
  end
  games_cache[env] = { games = out, at = now() }
  logger:info(string.format("[store:exophase] games env=%s ok=true pages=%d total=%d with-awards=%d ttl=%ds",
    env, pages_read, #out, with_awards, M.GAMES_TTL_SECONDS))
  return out, nil, false
end

--- Fetch achievements for one game on `store` ("ea"|"xbox"|"epic"|"gog"|"ubisoft"|"battlenet") matched by `title`.
--- Returns { source = "exophase", key, title, achievements, unlocks } or nil, reason.
function M.achievements(store, title)
  if not switch.on("achievements") then return nil, switch.REASON end
  if is_paused() then
    return nil, "paused (" .. tostring(pause_why or "unavailable") .. ")"
  end
  local pid = stored("exophase_profile_id")
  if not pid or not pid:match("^%d+$") then
    logger:info(string.format("[store:exophase] achievements store=%s ok=false reason=not-configured", tostring(store)))
    return nil, "not configured"
  end
  local envs = M.STORE_ENVS[tostring(store or ""):lower()]
  if not envs then
    logger:info(string.format("[store:exophase] achievements store=%s ok=false reason=unsupported-store", tostring(store)))
    return nil, "unsupported store"
  end

  local game, how
  local total_candidates = 0
  local last_err = nil
  for _, env in ipairs(envs) do
    local list, err = fetch_env_games(pid, env)
    if err then last_err = err end
    if list and #list > 0 then
      total_candidates = total_candidates + #list
      game, how = M.match_game(list, title)
      if game then break end
    end
  end
  if not game then
    logger:info(string.format("[store:exophase] achievements store=%s ok=false reason=%s candidates=%d err=%s",
      tostring(store), total_candidates == 0 and (last_err and "games-fetch-failed" or "no-games-on-profile") or "no-match",
      total_candidates, clean_err(last_err)))
    return nil, last_err or "not on profile"
  end
  if game.endpoint_awards == "" or game.total_awards == 0 then
    logger:info(string.format("[store:exophase] achievements store=%s ok=false reason=no-awards match=%s total-awards=%d has-url=%s",
      tostring(store), tostring(how), game.total_awards, tostring(game.endpoint_awards ~= "")))
    return nil, "no achievements"
  end

  -- 1. Achievement definitions from the game's public awards page (cached for the session)
  local cached_page = page_cache[game.endpoint_awards]
  local defs = cached_page and cached_page.list or nil
  local groups = cached_page and cached_page.groups or nil
  local from_page_cache = defs ~= nil
  if not defs then
    local res, err = get(game.endpoint_awards)
    local status = res and tonumber(res.status) or 0
    local body = res and type(res.body) == "string" and res.body or ""
    local cf = is_cloudflare(body)
    if status == 200 and body ~= "" then
      defs, groups = M.parse_awards_html(body)
      if defs then
        page_cache[game.endpoint_awards] = { list = defs, groups = groups }
        local sec, rar, ico = 0, 0, 0
        for _, d in ipairs(defs) do
          if d.hidden then sec = sec + 1 end
          if d.global_pct then rar = rar + 1 end
          if d.icon and d.icon ~= "" then ico = ico + 1 end
        end
        logger:info(string.format("[store:exophase] page store=%s ok=true status=200 parsed=%d groups=%d secret=%d rarity=%d icons=%d",
          tostring(store), #defs, groups and #groups or 0, sec, rar, ico))
      end
    end
    if not defs then
      logger:warn(string.format("[store:exophase] page store=%s ok=false status=%d err=%s cloudflare=%s bytes=%d parsed=0",
        tostring(store), status, clean_err(err), tostring(cf), #body))
      if cf then
        trip_breaker("cloudflare", true)
      elseif status == 429 or status >= 500 or status == 0 then
        trip_breaker(err or ("http-" .. tostring(status)), false)
      elseif status == 200 then
        trip_breaker("page-shape", true)
      end
      return nil, err or (cf and "cloudflare") or "page"
    end
  end

  -- 2. Earned awards (fetched fresh so newly unlocked achievements show up)
  local unlocks = {}
  if game.master_playerid and game.master_playerid > 0 then
    local eurl = string.format(M.EARNED_URL, tostring(game.master_playerid), tostring(game.master_id))
    local eres, eerr = get(eurl)
    local estatus = eres and tonumber(eres.status) or 0
    local ebody = eres and type(eres.body) == "string" and eres.body or ""
    local ecf = is_cloudflare(ebody)
    local edoc = estatus == 200 and decode(eres) or nil
    local parsed = edoc and M.parse_earned(edoc) or nil
    if parsed then
      unlocks = parsed
    else
      logger:warn(string.format("[store:exophase] earned store=%s ok=false status=%d err=%s cloudflare=%s json=%s bytes=%d",
        tostring(store), estatus, clean_err(eerr), tostring(ecf), tostring(edoc ~= nil), #ebody))
      if ecf then
        trip_breaker("cloudflare", true)
      elseif estatus == 429 or estatus >= 500 or estatus == 0 then
        trip_breaker(eerr or ("http-" .. tostring(estatus)), false)
      elseif estatus == 200 and not edoc then
        trip_breaker("earned-shape", true)
      end
      return nil, eerr or (ecf and "cloudflare") or "earned"
    end
  else
    logger:warn(string.format("[store:exophase] earned store=%s ok=false reason=no-master-playerid", tostring(store)))
  end

  local unlocked_count = 0
  for _ in pairs(unlocks) do unlocked_count = unlocked_count + 1 end
  logger:info(string.format("[store:exophase] achievements store=%s ok=true match=%s page-cache=%s total=%d unlocked=%d",
    tostring(store), tostring(how), tostring(from_page_cache), #defs, unlocked_count))
  return {
    source = "exophase",
    key = tostring(game.master_id),
    title = title or game.title,
    achievements = defs,
    groups = groups,
    unlocks = unlocks,
  }
end

-- ---------------------------------------------------------------------------------------------------------------
-- 0.8.1: the player's unlocks for a list linked by hand on the Cartridge page (ADR-0122 phase 2). Until then a linked
-- list was the page's awards with no unlock at all (8thhood, 2026-12-06: "the list comes, nothing is unlocked").

--- Exophase's platform for a game page's slug suffix ("forza-horizon-5-xbox" -> "xbox"), as its games API names it.
M.SLUG_ENVS = {
  xbox = "xbox", psn = "psn", ps3 = "psn", ps4 = "psn", ps5 = "psn", vita = "psn", steam = "steam", gog = "gog",
  epic = "epic", origin = "origin", ea = "origin", uplay = "uplay", ubisoft = "uplay", blizzard = "blizzard",
  retro = "retro", stadia = "stadia", android = "android", ios = "apple", apple = "apple", nintendo = "nintendo",
}

--- The platforms to look a linked page up on, in order: the one its slug names, then the profile's linked services
--- (a slug with no known suffix). Pure but for the stored services.
function M.page_envs(slug)
  local envs, seen = {}, {}
  local function add(e) if e and e ~= "" and not seen[e] then seen[e] = true; envs[#envs + 1] = e end end
  add(M.SLUG_ENVS[tostring(slug or ""):lower():match("%-(%a+%d?)$") or ""])
  if #envs == 0 then
    for svc in tostring(stored("exophase_services") or ""):gmatch("[^,]+") do add(svc:lower():match("^%s*(.-)%s*$")) end
  end
  return envs
end

--- The earned awards of one profile game: { ["exophase:<id>"] = unix } or nil, why. Trips the breaker like the store path.
local function fetch_earned(game, label)
  local eurl = string.format(M.EARNED_URL, tostring(game.master_playerid), tostring(game.master_id))
  local eres, eerr = get(eurl)
  local estatus = eres and tonumber(eres.status) or 0
  local ebody = eres and type(eres.body) == "string" and eres.body or ""
  local ecf = is_cloudflare(ebody)
  local edoc = estatus == 200 and decode(eres) or nil
  local parsed = edoc and M.parse_earned(edoc) or nil
  if parsed then return parsed end
  logger:warn(string.format("[store:exophase] earned %s ok=false status=%d err=%s cloudflare=%s json=%s bytes=%d",
    label, estatus, clean_err(eerr), tostring(ecf), tostring(edoc ~= nil), #ebody))
  if ecf then
    trip_breaker("cloudflare", true)
  elseif estatus == 429 or estatus >= 500 or estatus == 0 then
    trip_breaker(eerr or ("http-" .. tostring(estatus)), false)
  elseif estatus == 200 and not edoc then
    trip_breaker("earned-shape", true)
  end
  return nil, eerr or (ecf and "cloudflare") or ("earned http-" .. tostring(estatus))
end

--- The player's earned awards for a linked Exophase page: the game is found on the player's profile by the page's
--- slug (its awards address names it), else by title on the slug's own platform. The ids are the page's own
--- ("exophase:<award>"), so they match the linked list one to one.
--- Returns { unlocks, env, match = "slug"|"exact"|"base"|"contains", earned = n } or nil and why: "not configured",
--- "paused (...)", "no platform", "not on profile", "no player id", or a fetch error. Each outcome is one log line.
function M.earned_for_page(page_url, title)
  if not switch.on("earned") then return nil, switch.REASON end
  if is_paused() then return nil, "paused (" .. tostring(pause_why or "unavailable") .. ")" end
  local pid = stored("exophase_profile_id")
  if not pid or not pid:match("^%d+$") then return nil, "not configured" end
  local slug = tostring(page_url or ""):match("/game/([^/#]+)")
  if not slug then return nil, "no page" end
  local envs = M.page_envs(slug)
  -- Exophase answers success=false for a platform the profile has not linked: say that instead of a failed fetch.
  local services = tostring(stored("exophase_services") or "")
  if #envs == 1 and services ~= "" and not ("," .. services:lower() .. ","):find("," .. envs[1] .. ",", 1, true) then
    logger:info(string.format("[store:exophase] linked ok=false reason=platform-not-on-profile platform=%s profile-services=%d",
      envs[1], select(2, services:gsub("[^,]+", ""))))
    return nil, "the Exophase profile has no " .. envs[1] .. " account linked"
  end
  if #envs == 0 then
    logger:info("[store:exophase] linked ok=false reason=no-platform (slug has no platform suffix, profile lists no service)")
    return nil, "no platform"
  end
  local needle = "/game/" .. slug:lower() .. "/"
  local game, how, candidates, last_err = nil, nil, 0, nil
  for i, env in ipairs(envs) do
    local list, err = fetch_env_games(pid, env)
    if err then last_err = err end
    if list then
      candidates = candidates + #list
      for _, g in ipairs(list) do
        if tostring(g.endpoint_awards):lower():find(needle, 1, true) then game, how = g, "slug"; break end
      end
      -- by title only on the platform the slug names (the first): another platform's game is another list
      if not game and i == 1 and title and title ~= "" then game, how = M.match_game(list, title) end
    end
    if game then break end
  end
  if not game then
    local why = candidates == 0 and (last_err and "games-fetch-failed" or "no-games-on-profile") or "not-on-profile"
    logger:info(string.format("[store:exophase] linked ok=false reason=%s platforms=%s profile-games=%d err=%s",
      why, table.concat(envs, ","), candidates, clean_err(last_err)))
    return nil, candidates == 0 and last_err or "not on profile"
  end
  if not (game.master_playerid and game.master_playerid > 0) then
    logger:warn(string.format("[store:exophase] linked ok=false reason=no-player-id match=%s platform=%s", tostring(how), tostring(game.environment)))
    return nil, "no player id"
  end
  local unlocks, eerr = fetch_earned(game, "linked")
  if not unlocks then return nil, eerr end
  local n = 0
  for _ in pairs(unlocks) do n = n + 1 end
  logger:info(string.format("[store:exophase] linked ok=true match=%s platform=%s earned=%d profile-says=%d",
    tostring(how), tostring(game.environment), n, tonumber(game.earned_awards) or -1))
  return { unlocks = unlocks, env = game.environment, match = how, earned = n }
end

return M
