--- GOG achievements through GOG's own web API (store-library plan phase 11, ported from PlayniteAchievements 83bc29d,
--- MIT: GogApiClient / GogDataProvider). EXPERIMENTAL: no GOG account or Galaxy on the PC this was built on.
---
--- Sign-in: GOG Galaxy's OAuth code flow. The panel opens GOG's login page in a Steam browser window and catches the page
--- it lands on (embed.gog.com/on_login_success?code=...); the code is exchanged here for an access token (about 1 h) and a
--- refresh token. PlayniteAchievements reads a logged-in web page's session instead, which a Steam browser view cannot.
---   auth.gog.com/auth   ?client_id&redirect_uri&response_type=code&layout=client2
---   auth.gog.com/token  ?client_id&client_secret&grant_type=authorization_code&code&redirect_uri  -> access_token,
---                       refresh_token, user_id, expires_in;  grant_type=refresh_token&refresh_token  -> the same
--- Achievements (PlayniteAchievements):
---   gameplay.gog.com/clients/<clientId>/users/<userId>/achievements?locale=<l>   Bearer; items[] { achievement_key, name,
---                       description, image_url_unlocked, image_url_locked, date_unlocked, visible, rarity }
---   clientId: the game folder's goggame-<id>.info `clientId` when it has one, else gogdb.org/data/products/<id>/product.json
---   (`client_id` / `clientId`), remembered per product.
--- Credentials: only the refresh token and the user id are stored (the data folder's .env, through web_config); the access
--- token lives in memory. Nothing here logs a token, a code or a user id.

local json   = require("json")
local logger = require("logger")

local M = {}

--- GOG Galaxy's own public client pair, as GOG ships it in Galaxy and Heroic, minigalaxy and lgogdownloader publish it in
--- their source. Not a secret of this project or of the user (AGENTS.md rule 7 exception: a store app's published pair).
M.CLIENT_ID = "46899977096215655"
M.CLIENT_SECRET = "9d85c43b1482497dbbce61f6e4aa173a433796eeae2ca8c5f6129f2dc4de46d9"
M.REDIRECT = "https://embed.gog.com/on_login_success?origin=client"
M.AUTH_URL = "https://auth.gog.com/auth"
M.TOKEN_URL = "https://auth.gog.com/token"
M.ACH_URL = "https://gameplay.gog.com/clients/%s/users/%s/achievements?locale=%s"
M.GOGDB_URL = "https://www.gogdb.org/data/products/%s/product.json"

M.deps = {
  get = nil,     -- fun(url, opts) -> res | nil, err ; nil = net.get
  now = nil,     -- fun() -> unix seconds ; nil = os.time
  store = nil,   -- { get = fun(key) -> string|nil, save = fun(map) } ; nil = web_config
  lookup = nil,  -- { get = fun(key) -> table|nil, set = fun(key, value) } ; nil = store_copies_store
}

local session = nil -- { access, until_, user }
local expired = false -- GOG refused the stored refresh token (the panel shows "Expired" until a new sign-in)
function M._reset() session = nil; expired = false end

local function now() return (M.deps.now or os.time)() end
local function get(url, opts) return (M.deps.get or require("net").get)(url, opts) end
local function stored(key)
  if M.deps.store then return M.deps.store.get(key) end
  return require("web_config").get_value(key)
end
local function save(map)
  if M.deps.store then return M.deps.store.save(map) end
  return require("web_config").save_credentials(map)
end
local function remembered(key)
  if M.deps.lookup then return M.deps.lookup.get(key) end
  return require("store_copies_store").lookup(key)
end
local function remember(key, value)
  if M.deps.lookup then return M.deps.lookup.set(key, value) end
  return require("store_copies_store").remember(key, value)
end

local function enc(s) return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end)) end
-- Only text that looks like JSON reaches the C decoder (a C-function error can kill the backend host even under pcall; seen
-- live 2026-11-18 with pasted text, knowledgebase "backend host crashes").
local function decode(res)
  if not res or type(res.body) ~= "string" or not res.body:find("^%s*[{%[]") then return nil end
  local ok, v = pcall(json.decode, res.body)
  return ok and type(v) == "table" and v or nil
end

--- The login page the panel opens.
function M.login_url()
  return M.AUTH_URL .. "?client_id=" .. M.CLIENT_ID .. "&redirect_uri=" .. enc(M.REDIRECT) .. "&response_type=code&layout=client2"
end

--- The code in the page the login lands on (or a pasted address), or nil (pure).
function M.code_from_url(url)
  local u = tostring(url or "")
  if not u:find("on_login_success", 1, true) then return nil end
  local code = u:match("[?&]code=([%w%-_%.~]+)")
  return code
end

local function token(params)
  local res, err = get(M.TOKEN_URL .. "?client_id=" .. M.CLIENT_ID .. "&client_secret=" .. M.CLIENT_SECRET .. params,
    { source = "gog-auth", headers = { Accept = "application/json" }, timeout = 20 })
  if not res then return nil, err or "no answer" end
  local body = decode(res)
  if tonumber(res.status) ~= 200 or not body or type(body.access_token) ~= "string" then
    -- GOG names its refusal (invalid_grant: a used or expired code); the code, never a value, goes into the log
    local code = type(body) == "table" and type(body.error) == "string" and body.error:sub(1, 40) or nil
    logger:info(string.format("[store:gog] token step=%s ok=false status=%s json=%s error=%s", params:find("refresh_token", 1, true) and "refresh" or "code",
      tostring(res.status), tostring(body ~= nil), tostring(code or "none")))
    return nil, "HTTP " .. tostring(res.status) .. (code and (" " .. code) or "")
  end
  expired = false
  session = { access = body.access_token, until_ = now() + (tonumber(body.expires_in) or 3600) - 60, user = tostring(body.user_id or "") }
  if type(body.refresh_token) == "string" and body.refresh_token ~= "" then
    save({ gog_refresh_token = body.refresh_token, gog_user_id = session.user })
  end
  return session
end

--- Finish the sign-in with the page the login landed on. { ok, error? }.
function M.sign_in_finish(url)
  local code = M.code_from_url(url)
  if not code then
    logger:info("[store:gog] sign-in finish ok=false (no code in the page)")
    return { ok = false, error = "That page holds no sign-in code." }
  end
  local s, err = token("&grant_type=authorization_code&code=" .. enc(code) .. "&redirect_uri=" .. enc(M.REDIRECT))
  logger:info("[store:gog] sign-in finish ok=" .. tostring(s ~= nil) .. (s and "" or (" (" .. tostring(err) .. ")")))
  if not s then return { ok = false, error = "GOG did not accept the sign-in (" .. tostring(err) .. ")." } end
  return { ok = true }
end

function M.sign_out()
  session, expired = nil, false
  save({ gog_refresh_token = "", gog_user_id = "" })
  logger:info("[store:gog] signed out")
  return { ok = true }
end

function M.status()
  local signed = stored("gog_refresh_token") ~= nil
  return { signed_in = signed, expired = signed and expired or nil }
end

--- A live session: the one in memory, else a refresh. nil and the reason when signed out or refused.
function M.ensure()
  if session and now() < session.until_ then return session end
  local rt = stored("gog_refresh_token")
  if not rt then return nil, "not signed in" end
  local s, err = token("&grant_type=refresh_token&refresh_token=" .. enc(rt))
  if not s then
    if tostring(err):match("^HTTP 4") then expired = true end -- an answer that refuses, not a network failure
    logger:info("[store:gog] session refresh ok=false (" .. tostring(err) .. ")")
    return nil, err
  end
  if s.user == "" then s.user = stored("gog_user_id") or "" end
  return s
end

--- GOGDB's builds -> their links, listed first then newest published, at most 5 (pure; PlayniteAchievements' order).
function M.build_links(builds)
  local list = {}
  for _, b in ipairs(type(builds) == "table" and builds or {}) do
    if type(b) == "table" and type(b.link) == "string" and b.link:match("^https://") then list[#list + 1] = b end
  end
  table.sort(list, function(a, b)
    if (a.listed == true) ~= (b.listed == true) then return a.listed == true end
    return tostring(a.date_published or "") > tostring(b.date_published or "")
  end)
  local out, seen = {}, {}
  for _, b in ipairs(list) do
    if not seen[b.link] and #out < 5 then seen[b.link] = true; out[#out + 1] = b.link end
  end
  return out
end

--- The first `clientId` / `client_id` anywhere in a build document (pure).
function M.find_client_id(doc, depth)
  depth = depth or 0
  if type(doc) ~= "table" or depth > 4 then return nil end
  local v = doc.clientId or doc.client_id
  if v ~= nil and tostring(v):match("^%d+$") then return tostring(v) end
  for _, x in pairs(doc) do
    local r = M.find_client_id(x, depth + 1)
    if r then return r end
  end
  return nil
end

--- A product's Galaxy client id: the .info's (local), else GOGDB's, remembered. nil when neither knows it.
function M.client_id(product_id, info_client_id)
  if type(info_client_id) == "string" and info_client_id:match("^%d+$") then return info_client_id end
  if not tostring(product_id):match("^%d+$") then return nil end
  local key = "gog-client:" .. product_id
  local known = remembered(key)
  if type(known) == "table" and type(known.clientId) == "string" then return known.clientId end
  local res = get(string.format(M.GOGDB_URL, product_id), { source = "gogdb", headers = { Accept = "application/json" }, timeout = 15 })
  local body = res and tonumber(res.status) == 200 and decode(res) or nil
  local cid = body and (body.client_id or body.clientId)
  local via = "gogdb"
  -- PlayniteAchievements: else the product's build documents (listed builds first, newest first, at most 5; every build of
  -- a product shares one client id). A zlib-wrapped document cannot be read here (no inflate in Lua): skipped and counted.
  local tried, packed = 0, 0
  if not cid and type(body) == "table" then
    local builds = {}
    for _, b in ipairs(M.build_links(body.builds)) do builds[#builds + 1] = b end
    for _, link in ipairs(builds) do
      tried = tried + 1
      local r2 = get(link, { source = "gogdb", headers = { Accept = "*/*" }, timeout = 15 })
      local doc = r2 and tonumber(r2.status) == 200 and decode(r2) or nil
      if not doc and r2 and type(r2.body) == "string" and r2.body:byte(1) == 0x78 then packed = packed + 1 end
      cid = doc and M.find_client_id(doc) or nil
      if cid then via = "gogdb-build" break end
    end
  end
  cid = cid and tostring(cid) or nil
  logger:info(string.format("[store:gog] client id via=%s found=%s status=%s builds-tried=%d zlib-skipped=%d", via, tostring(cid ~= nil),
    tostring(res and res.status or "none"), tried, packed))
  if cid and cid:match("^%d+$") then
    remember(key, { clientId = cid })
    return cid
  end
  return nil
end

--- GOG's "2023-03-04T05:06:07+0000" / "...Z" -> unix seconds (UTC), or nil (pure).
function M.iso_time(s)
  local y, mo, d, h, mi, se = tostring(s or ""):match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)")
  if not y then return nil end
  local yy, mm = tonumber(y), tonumber(mo)
  if mm <= 2 then yy = yy - 1 end
  local era = math.floor(yy / 400)
  local yoe = yy - era * 400
  local doy = math.floor((153 * ((mm + 9) % 12) + 2) / 5) + tonumber(d) - 1
  local days = era * 146097 + yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy - 719468
  local t = days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(se)
  local sign, oh, om = tostring(s):match("([%+%-])(%d%d):?(%d%d)$")
  if sign then
    local off = tonumber(oh) * 3600 + tonumber(om) * 60
    t = sign == "+" and t - off or t + off
  end
  return t
end

--- gameplay.gog.com's answer -> a set for reportAchievementSet (pure): achievements with names and icons, unlocks with
--- their time, global_pct from `rarity`. nil when the answer has no items.
function M.parse_achievements(body, product_id, title)
  if type(body) ~= "table" or type(body.items) ~= "table" then return nil end
  local list, unlocks = {}, {}
  for _, it in ipairs(body.items) do
    if type(it) == "table" then
      local id = it.achievement_key or it.achievement_id or it.id
      if type(id) == "string" and id ~= "" then
        list[#list + 1] = {
          id = id,
          name = tostring(it.name or id),
          description = tostring(it.description or ""),
          icon = tostring(it.image_url_locked or it.imageUrlLocked or it.image_url_unlocked or ""),
          unlockedIcon = tostring(it.image_url_unlocked or it.imageUrlUnlocked or ""),
          hidden = it.visible == false,
          global_pct = tonumber(it.rarity),
        }
        local t = M.iso_time(it.date_unlocked)
        if t then unlocks[id] = t end
      end
    end
  end
  if #list == 0 then return nil end
  return { source = "gog", key = tostring(product_id), title = title, achievements = list, unlocks = unlocks }
end

--- One game's achievements with names, icons and unlocks, or nil and the failing step (logged as counts only).
function M.achievements(product_id, info_client_id, title)
  local s, err = M.ensure()
  if not s then return nil, err end
  if s.user == "" then return nil, "no user id" end
  local cid = M.client_id(product_id, info_client_id)
  if not cid then
    logger:info("[store:gog] achievements read ok=false step=client-id")
    return nil, "client-id"
  end
  local res, gerr = get(string.format(M.ACH_URL, cid, enc(s.user), "en-US"),
    { source = "gog-gameplay", headers = { Accept = "application/json", Authorization = "Bearer " .. s.access, ["Accept-Language"] = "en-US" }, timeout = 20 })
  local status = res and tonumber(res.status) or 0
  if status == 401 then session = nil end
  local set = status == 200 and M.parse_achievements(decode(res), product_id, title) or nil
  local n_unlocked = 0
  for _ in pairs(set and set.unlocks or {}) do n_unlocked = n_unlocked + 1 end
  logger:info(string.format("[store:gog] achievements read ok=%s status=%s items=%d unlocked=%d format=json",
    tostring(set ~= nil), tostring(res and res.status or gerr or "none"), set and #set.achievements or 0, n_unlocked))
  if not set then return nil, status == 404 and "no achievements" or ("HTTP " .. tostring(status)) end
  return set
end

return M
