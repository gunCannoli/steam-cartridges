--- steam-cartridges - RetroAchievements' own profile as the unlock channel of a running game (ADR-0133).
---
--- Every emulator with RetroAchievements built in (RetroArch, Dolphin, PPSSPP, Flycast, DuckStation, PCSX2) sends each
--- unlock to the server, but the observer saw unlocks only in emulator log files: RetroArch writes one only with
--- `log_to_file` on, and Dolphin, PPSSPP and Flycast write none by default (a tester, 0.8.1-beta: portable emulators set
--- up by Steam ROM Manager; the list changed only when they asked for RetroAchievements again by hand). So while a game
--- keyed to a RetroAchievements set runs, its profile is asked too:
---
---   * every INTERVAL_KEY seconds with a Web API key (one request), INTERVAL_NOKEY without (the list is reused, so two);
---   * not while the emulator's log already reported an unlock this session (that log is live; the quit still asks);
---   * once when the game quits, unless a periodic ask ran less than FINAL_GAP seconds before;
---   * a failed ask doubles the wait, up to MAX_WAIT; at most MAX_ASKS asks a session.
---
--- Returns only what the store does not hold yet; the observer records and announces it like a log unlock.
--- finish() hands the session's counts to the observer's end-of-session line.

local M = {}

M.INTERVAL_KEY = 120
M.INTERVAL_NOKEY = 300
M.MAX_WAIT = 900
M.MAX_ASKS = 60
M.FINAL_GAP = 20

--- Tests replace these: now() in seconds; fetch(s_appid, game_id, hardcore) -> schema, unlocks; has_key(s_appid) -> bool.
M.now = os.time
M.deps = {}

local sessions = {}

local function creds_for(s_appid)
  local entry = require("registry").shortcut(s_appid)
  return require("retroachievements").get_credentials(entry and entry.exe or "") or {}
end

local function default_fetch(s_appid, game_id, hardcore)
  local c = creds_for(s_appid)
  return require("retroachievements").fetch_game_data(game_id, c.username, c.token, hardcore, c.api_key)
end

--- The same key fetch_game_data would use: the emulator's, else the one saved in Settings.
local function default_has_key(s_appid)
  local ok, has = pcall(function()
    local c = creds_for(s_appid)
    if type(c.api_key) == "string" and #c.api_key > 0 then return true end
    local web = require("web_config")
    local env = web.get_retroachievements_credentials and web.get_retroachievements_credentials()
    return type(env) == "table" and ((type(env.api_key) == "string" and #env.api_key > 0) or (type(env.token) == "string" and #env.token > 0))
  end)
  return ok and has == true
end

--- The RetroAchievements GameID a stored state is keyed to, or nil.
function M.game_id(st)
  local gid = type(st) == "table" and type(st.schema) == "table" and tonumber(st.schema.ra_game_id) or nil
  if gid and gid > 0 and gid < 1000000000 then return gid end
  return nil
end

--- The session of a running game, made on first use. nil for a game with no RetroAchievements set.
function M.session(s_appid, st)
  if not M.game_id(st) then return nil end
  local s = sessions[s_appid]
  if not s then
    local enabled = true
    pcall(function() enabled = require("retroachievements").enabled() end)
    local key = enabled and (M.deps.has_key or default_has_key)(s_appid) or false
    local now = M.now()
    s = { enabled = enabled, key = key, interval = key and M.INTERVAL_KEY or M.INTERVAL_NOKEY,
          asked = 0, failed = 0, found = 0, started = now }
    s.next_at = now + s.interval
    sessions[s_appid] = s
  end
  return s
end

--- Unlocks the profile holds and the store does not: { [id] = { unlocked_time } } (empty when not asked now).
--- opts.final: the game quit. opts.log_hits: unlocks the emulator's log gave this session.
function M.ask(s_appid, st, opts)
  opts = opts or {}
  local s = M.session(s_appid, st)
  if not s or not s.enabled then return {} end
  local now = M.now()
  if opts.final then
    if s.last and now - s.last < M.FINAL_GAP then return {} end
  else
    if (tonumber(opts.log_hits) or 0) > 0 then return {} end
    if now < s.next_at or s.asked >= M.MAX_ASKS then return {} end
  end
  s.asked = s.asked + 1
  s.last = now
  local ok, schema, unlocks = pcall(M.deps.fetch or default_fetch, s_appid, M.game_id(st), st.schema.hardcore ~= false)
  if not ok or type(schema) ~= "table" or type(unlocks) ~= "table" then
    s.failed = s.failed + 1
    s.wait = math.min(M.MAX_WAIT, (s.wait or s.interval) * 2)
    s.next_at = now + s.wait
    return {}
  end
  s.wait = nil
  s.next_at = now + s.interval
  local have = type(st.unlocks) == "table" and st.unlocks or {}
  local out = {}
  for id, info in pairs(unlocks) do
    local key = tostring(id)
    if not have[key] then
      out[key] = { unlocked_time = type(info) == "table" and tonumber(info.unlocked_time) or now }
      s.found = s.found + 1
    end
  end
  return out
end

--- Ends a game's session: its counts { asked, failed, found, key, interval, enabled }, or nil when it had none.
function M.finish(s_appid)
  local s = sessions[s_appid]
  sessions[s_appid] = nil
  return s
end

function M._reset() sessions = {} end

return M
