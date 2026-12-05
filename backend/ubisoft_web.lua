--- Ubisoft Connect achievements (store-library plan phase 11, ported from PlayniteAchievements 83bc29d, MIT:
--- UbisoftApiClient / UbisoftParsing). EXPERIMENTAL: no Ubisoft account or launcher on the PC this was built on.
---
--- Sign-in (the user's choice, 2026-11-18): PlayniteAchievements reads a logged-in web page's session, which a Steam
--- browser view cannot; so the user types their Ubisoft email and password once in the panel. They are sent only to
--- Ubisoft's sessions API, never stored, never logged; what is kept is the remember-me ticket (to open a new session
--- later) in the data folder's .env through web_config. A 2-step account answers a 2FA ticket: the panel asks the code.
---   POST public-ubiservices.ubi.com/v3/profiles/sessions  Ubi-AppId (Ubisoft Connect's own desktop client), body
---        {"rememberMe":true}; Authorization "Basic <base64 email:password>" | "ubi_2fa_v1 t=<2FA ticket>" + Ubi-2faCode |
---        "rm_v1 t=<remember-me ticket>"  -> { ticket, sessionId, userId, expiration, rememberMeTicket?,
---        twoFactorAuthenticationTicket? }   (the Basic and 2FA spellings are Ubisoft's web login's, not
---        PlayniteAchievements'; the first tester's log confirms them)
---   GET  api-ubiservices.ubi.com/v1/profiles/me/global/ubiconnect/entitlement/api/entitlements   product id -> space id
---   POST public-ubiservices.ubi.com/v1/profiles/me/uplay/graphql   the Ubisoft Connect client's own achievements query
--- Every request: Ubi-AppId, Authorization "ubi_v1 t=<ticket>", Ubi-SessionId.

local json   = require("json")
local logger = require("logger")

local M = {}

M.APP_ID = "f68a4bb5-608a-4ff2-8123-be8ef797e0a6" -- the Ubisoft Connect desktop client's application id (PA)
M.SESSIONS_URL = "https://public-ubiservices.ubi.com/v3/profiles/sessions"
M.ENTITLEMENTS_URL = "https://api-ubiservices.ubi.com/v1/profiles/me/global/ubiconnect/entitlement/api/entitlements"
M.GRAPHQL_URL = "https://public-ubiservices.ubi.com/v1/profiles/me/uplay/graphql"
M.QUERY = [[query GetAchievements($spaceId: String!, $productId: Int) {
  game(spaceId: $spaceId) {
    id
    name
    viewer {
      meta {
        id
        achievements(productId: $productId) {
          totalCount
          completedCount
          nodes {
            id
            achievementId
            title
            description
            icon
            viewer { meta { id completionDate isCompleted } }
          }
        }
      }
    }
  }
}]]

M.deps = {
  post = nil,   -- fun(url, body, opts) -> res | nil, err ; nil = net.post
  get = nil,    -- fun(url, opts) -> res | nil, err ; nil = net.get
  now = nil,    -- fun() -> unix seconds ; nil = os.time
  store = nil,  -- { get = fun(key), save = fun(map) } ; nil = web_config
}

local session = nil -- { ticket, sessionId, until_ }
local spaces = nil  -- { [productId] = spaceId }, per session
local expired = false -- Ubisoft refused the remember-me ticket (the panel shows "Expired" until a new sign-in)
function M._reset() session, spaces = nil, nil end

local function now() return (M.deps.now or os.time)() end
local function post(url, body, opts) return (M.deps.post or require("net").post)(url, body, opts) end
local function get(url, opts) return (M.deps.get or require("net").get)(url, opts) end
local function stored(key)
  if M.deps.store then return M.deps.store.get(key) end
  return require("web_config").get_value(key)
end
local function save(map)
  if M.deps.store then return M.deps.store.save(map) end
  return require("web_config").save_credentials(map)
end
-- Only text that looks like JSON reaches the C decoder (a C-function error can kill the backend host even under pcall; seen
-- live 2026-11-18 with pasted text, knowledgebase "backend host crashes").
local function decode(res)
  if not res or type(res.body) ~= "string" or not res.body:find("^%s*[{%[]") then return nil end
  local ok, v = pcall(json.decode, res.body)
  return ok and type(v) == "table" and v or nil
end

local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
--- Base64 (pure; the Basic header).
function M.base64(s)
  return ((s:gsub(".", function(x)
    local r, b = "", x:byte()
    for i = 8, 1, -1 do r = r .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0") end
    return r
  end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
    if #x < 6 then return "" end
    local c = 0
    for i = 1, 6 do c = c + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0) end
    return B64:sub(c + 1, c + 1)
  end) .. ({ "", "==", "=" })[#s % 3 + 1])
end

--- "2026-11-18T10:00:00.000Z" (or no zone: Ubisoft's completionDate is UTC, PlayniteAchievements) -> unix seconds (pure).
function M.iso_time(s)
  local y, mo, d, h, mi, se = tostring(s or ""):match("^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)")
  if not y then return nil end
  local yy, mm = tonumber(y), tonumber(mo)
  if mm <= 2 then yy = yy - 1 end
  local era = math.floor(yy / 400)
  local yoe = yy - era * 400
  local doy = math.floor((153 * ((mm + 9) % 12) + 2) / 5) + tonumber(d) - 1
  local days = era * 146097 + yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy - 719468
  return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(se)
end

local function headers(auth, extra)
  local h = { ["Ubi-AppId"] = M.APP_ID, ["Content-Type"] = "application/json", Accept = "application/json", Authorization = auth }
  for k, v in pairs(extra or {}) do h[k] = v end
  return h
end

--- A string field, or nil: JSON null decodes to cjson.null, a lightuserdata that is truthy in Lua (0.1.0 read Ubisoft's
--- 2-step answer `"ticket": null` as a ticket, so 2-step accounts failed with "HTTP 200", Mohamed Hany 2026-11-27). Pure.
local function str(v)
  return type(v) == "string" and v ~= "" and v or nil
end
M._str = str

--- The top-level key names of an answer, sorted, for the log (never a value). Pure.
function M.key_names(body)
  local names = {}
  for k, v in pairs(type(body) == "table" and body or {}) do
    names[#names + 1] = tostring(k) .. (type(v) == "string" and v ~= "" and "" or "(empty)")
  end
  table.sort(names)
  return table.concat(names, ",")
end

--- A sessions answer -> what happens next (pure): { session = {...} } | { two_factor = ticket } | { error, reason }.
--- `reason` is a short code for the log: not-json, two-factor, no-ticket, no-session-id, refused.
function M.parse_session(body, status)
  if type(body) ~= "table" then return { error = "HTTP " .. tostring(status) .. " (not a JSON answer)", reason = "not-json" } end
  if str(body.twoFactorAuthenticationTicket) and not str(body.ticket) then
    return { two_factor = body.twoFactorAuthenticationTicket, reason = "two-factor" }
  end
  if not str(body.ticket) or not str(body.sessionId) then
    local code = tonumber(status)
    if code == 401 then return { error = "wrong email or password", reason = "refused" } end
    local msg = str(body.message) and ("Ubisoft said: " .. body.message:sub(1, 80)) or ("HTTP " .. tostring(status))
    return { error = msg, reason = not str(body.ticket) and "no-ticket" or "no-session-id",
      ubi_code = tonumber(body.errorCode) or (type(body.errorCode) == "string" and body.errorCode:sub(1, 20)) or nil }
  end
  local exp = M.iso_time(body.expiration)
  return { session = { ticket = body.ticket, sessionId = body.sessionId, until_ = (exp or (now() + 3 * 3600)) - 120,
    remember = str(body.rememberMeTicket) } }
end

local function open(auth, extra, how)
  local res, err = post(M.SESSIONS_URL, '{"rememberMe":true}', { source = "ubisoft-auth", headers = headers(auth, extra), timeout = 20 })
  local body = decode(res)
  local r = M.parse_session(body, res and res.status or err)
  -- every step says what came back: the outcome, the reason code, the key names (never a value) and the body's size
  logger:info(string.format("[store:ubisoft] session %s ok=%s two-factor=%s status=%s reason=%s ubi-code=%s remember-me=%s json=%s bytes=%d keys=%s",
    how, tostring(r.session ~= nil), tostring(r.two_factor ~= nil), tostring(res and res.status or err or "none"),
    tostring(r.reason or (r.session and "ok") or "none"), tostring(r.ubi_code or "none"),
    tostring(r.session ~= nil and r.session.remember ~= nil), tostring(body ~= nil),
    res and type(res.body) == "string" and #res.body or 0, M.key_names(body)))
  if r.session then
    session, spaces, expired = r.session, nil, false
    if r.session.remember then save({ ubisoft_remember_ticket = r.session.remember }) end
  end
  return r
end

--- Sign in with the email and password the user typed (never kept). { ok } | { two_factor = true, ticket } | { error }.
function M.sign_in(email, password)
  if type(email) ~= "string" or email == "" or type(password) ~= "string" or password == "" then return { error = "email and password are needed" } end
  local r = open("Basic " .. M.base64(email .. ":" .. password), nil, "password")
  if r.two_factor then
    logger:info("[store:ubisoft] sign-in step=password-ok next=two-step-code")
    return { two_factor = true, ticket = r.two_factor }
  end
  if r.session then return M.signed_in_report({ ok = true }) end
  logger:info("[store:ubisoft] sign-in step=password failed reason=" .. tostring(r.reason or "none"))
  return { error = r.error, reason = r.reason }
end

--- After a sign-in: whether Ubisoft Connect is on this PC (achievements come only for games installed through it), into
--- the log and the answer (`launcher`), so "signed in but nothing shows" names its cause.
function M.signed_in_report(out)
  local ok, av = pcall(function() return (M.deps.more_local or require("store_more_local")).adapters.ubisoft.available() end)
  local launcher = ok and type(av) == "table" and av.launcher == true
  logger:info(string.format("[store:ubisoft] signed in ok=true launcher-installed=%s%s", tostring(launcher),
    launcher and "" or " (achievements need a game installed through Ubisoft Connect on this PC)"))
  out.launcher = launcher
  return out
end

--- The 2-step code for the ticket sign_in returned.
function M.sign_in_2fa(ticket, code)
  if type(ticket) ~= "string" or ticket == "" or not tostring(code or ""):match("^%d+$") then return { error = "the code is 6 digits" } end
  local r = open("ubi_2fa_v1 t=" .. ticket, { ["Ubi-2faCode"] = tostring(code) }, "2fa")
  if r.session then return M.signed_in_report({ ok = true }) end
  logger:info("[store:ubisoft] sign-in step=two-step-code failed reason=" .. tostring(r.reason or "none"))
  return { error = r.error or "Ubisoft did not accept the code", reason = r.reason }
end

function M.sign_out()
  session, spaces, expired = nil, nil, false
  save({ ubisoft_remember_ticket = "" })
  logger:info("[store:ubisoft] signed out")
  return { ok = true }
end

function M.status()
  local signed = stored("ubisoft_remember_ticket") ~= nil
  return { signed_in = signed, expired = signed and expired or nil }
end

--- A live session: the one in memory, else a new one from the remember-me ticket. nil and the reason otherwise.
function M.ensure()
  if session and now() < session.until_ then return session end
  local rm = stored("ubisoft_remember_ticket")
  if not rm then return nil, "not signed in" end
  local r = open("rm_v1 t=" .. rm, nil, "remember-me")
  if not r.session then
    if tostring(r.error):match("^HTTP 4") or r.error == "wrong email or password" then expired = true end
    return nil, r.error or "refused"
  end
  return session
end

local function authed(s, locale)
  local extra = { ["Ubi-SessionId"] = s.sessionId }
  if locale then extra["Ubi-LocaleCode"] = locale end
  return headers("ubi_v1 t=" .. s.ticket, extra)
end

--- The entitlements answer -> { [productId] = spaceId } for games (pure): addons and bundles carry no space id; the first
--- game entry of a product wins (PlayniteAchievements' IndexGameSpaces).
function M.index_spaces(body)
  local out = {}
  for _, e in ipairs(type(body) == "table" and type(body.entitlements) == "table" and body.entitlements or {}) do
    if type(e) == "table" and tostring(e.type or ""):lower() == "game" and type(e.spaceId) == "string" and e.spaceId ~= "" and e.productId then
      local pid = tostring(math.floor(tonumber(e.productId) or -1))
      if pid ~= "-1" and not out[pid] then out[pid] = e.spaceId end
    end
  end
  return out
end

--- The GraphQL answer -> a set for reportAchievementSet (pure), or nil. Hidden flags are not in the query.
function M.parse_achievements(body, product_id, title)
  local game = type(body) == "table" and type(body.data) == "table" and body.data.game or nil
  local ach = type(game) == "table" and type(game.viewer) == "table" and type(game.viewer.meta) == "table" and game.viewer.meta.achievements or nil
  if type(ach) ~= "table" or type(ach.nodes) ~= "table" then return nil end
  local list, unlocks = {}, {}
  for _, n in ipairs(ach.nodes) do
    if type(n) == "table" then
      local id = n.achievementId ~= nil and tostring(n.achievementId) or (type(n.id) == "string" and n.id or nil)
      if id and id ~= "" then
        list[#list + 1] = { id = id, name = tostring(n.title or id), description = tostring(n.description or ""), icon = tostring(n.icon or "") }
        local meta = type(n.viewer) == "table" and n.viewer.meta or nil
        if type(meta) == "table" and meta.isCompleted == true then
          unlocks[id] = M.iso_time(meta.completionDate) or 0
        end
      end
    end
  end
  if #list == 0 then return nil end
  return { source = "ubisoft", key = tostring(product_id), title = title or (type(game.name) == "string" and game.name or nil), achievements = list, unlocks = unlocks }
end

--- One installed game's achievements by its launcher product id, or nil and the failing step.
function M.achievements(product_id, title)
  local s, err = M.ensure()
  if not s then return nil, err end
  if not spaces then
    local res = get(M.ENTITLEMENTS_URL, { source = "ubisoft-api", headers = authed(s, "en-US"), timeout = 20 })
    spaces = (res and tonumber(res.status) == 200) and M.index_spaces(decode(res)) or nil
    local n = 0
    for _ in pairs(spaces or {}) do n = n + 1 end
    logger:info(string.format("[store:ubisoft] entitlements read ok=%s status=%s games=%d format=json", tostring(spaces ~= nil), tostring(res and res.status or "none"), n))
    if not spaces then return nil, "entitlements" end
  end
  local space = spaces[tostring(product_id)]
  if not space then
    logger:info("[store:ubisoft] achievements read ok=false step=space-id (product not in the entitlements)")
    return nil, "space-id"
  end
  local body = json.encode({ operationName = "GetAchievements", query = M.QUERY, variables = { spaceId = space, productId = tonumber(product_id) } })
  local res, perr = post(M.GRAPHQL_URL, body, { source = "ubisoft-api", headers = authed(s, "en-US"), timeout = 20 })
  local doc = decode(res)
  local set = doc and M.parse_achievements(doc, product_id, title) or nil
  local unlocked = 0
  for _ in pairs(set and set.unlocks or {}) do unlocked = unlocked + 1 end
  local gql_error = type(doc) == "table" and type(doc.errors) == "table" and doc.errors[1] and tostring(type(doc.errors[1].extensions) == "table" and doc.errors[1].extensions.code or "error") or nil
  logger:info(string.format("[store:ubisoft] achievements read ok=%s status=%s items=%d unlocked=%d error=%s format=json",
    tostring(set ~= nil), tostring(res and res.status or perr or "none"), set and #set.achievements or 0, unlocked, tostring(gql_error or "none")))
  if res and tonumber(res.status) == 401 then session = nil end
  if not set then return nil, gql_error or "no achievements" end
  return set
end

return M
