--- steam-cartridges - RetroAchievements badges as achievement icons for packs (a pack's `ra_icon`, ADR-0082).
---
--- A badge is https://media.retroachievements.org/Badge/<name>.png (64x64, public, no key). The plugin ships only the
--- names a pack lists; the player's machine fetches the art, and only while the player has a RetroAchievements key in
--- the plugin's .env (the user's decision: no key, no request). Each badge is written once as a square PNG file
--- `ra/<name>.png` in the shared icon folder (icon_files, ADR-0126) and given as its steamloopback.host address, so a
--- restart or a rebuilt schema never fetches it again. When that folder cannot be written it falls back to a `data:` URL
--- kept under <data dir>/ra_badges/<name>.txt (the old cache: such a file is turned into a PNG file when next read).
---
--- Fetching is parallel when curl is there (fetch_together), else sequential (one request at a time, through net.get_binary and its circuit breaker), at most PER_CALL
--- badges and BUDGET_S seconds per call; the rest wait for the next page view. A badge that fails is left alone for
--- RETRY_S; two failures in a row stop the call and pause every badge for RETRY_S. Called from the schema build only
--- (src_native_ports.fetch), never from the 2 s poll. Nothing here logs or stores the key.

local M = {}

M.URL = "https://media.retroachievements.org/Badge/%s.png"
M.MAX_NAME = 16        -- a badge name is digits (sometimes letters): never a path
M.MAX_BYTES = 256 * 1024
M.PER_CALL = 12
--- The RetroAchievements source's own set (localize): 64 px badges, a few KB each, still one at a time within BUDGET_S.
M.SOURCE_PER_CALL = 48
M.BUDGET_S = 10
M.PARALLEL = 8          -- badges in flight at once when curl is there (fetch_together)
M.RETRY_S = 10 * 60
M.STOP_AFTER_FAILURES = 2

--- Injectable for tests. nil = the real dependency.
M.deps = {
  key = nil,      -- fun() -> boolean ; nil = a RetroAchievements key is in the plugin's .env
  get = nil,      -- fun(url, opts) -> { status, body } | nil, err ; nil = net.get_binary
  icon_url = nil, -- fun(png, size) -> data URL | nil ; nil = trophy_pack_icons.icon_url
  read = nil,     -- fun(name) -> cached data URL | nil
  write = nil,    -- fun(name, data_url)
  now = nil,      -- fun() -> seconds
}

local failed = {}       -- name -> epoch seconds before which it is not tried again
local paused_until = 0  -- every badge, after repeated failures

local function now()
  if M.deps.now then return M.deps.now() end
  return os.time()
end

function M._reset() failed, paused_until = {}, 0 end

--- Whether a badge name is safe to put in a URL: letters and digits, short.
function M.valid(name)
  return type(name) == "string" and #name >= 1 and #name <= M.MAX_NAME and name:match("^%w+$") ~= nil
end

--- Whether the player has added their RetroAchievements username and Web API key (the gate; never reads emulator files,
--- never logs or stores the key).
function M.enabled()
  if M.deps.key then return M.deps.key() and true or false end
  local ok, creds = pcall(function() return require("web_config").get_retroachievements_credentials() end)
  return ok and creds ~= nil
end

local function cache_file(name) return require("data_dir").file("ra_badges/" .. name .. ".txt") end
local function file_rel(name) return "ra/" .. name .. ".png" end

local function read_text_cache(name)
  local ok, text = pcall(function() return require("utils").read_file(cache_file(name)) end)
  if ok and type(text) == "string" and text:sub(1, 22) == "data:image/png;base64," then return text end
  return nil
end

local function read_cache(name)
  if M.deps.read then return M.deps.read(name) end
  local files = require("icon_files")
  local url = files.url_if_exists(file_rel(name))
  if url then return url end
  local text = read_text_cache(name)
  if not text then return nil end
  -- The old data: cache becomes the PNG file once; the .txt stays only while the folder cannot be written.
  local png = files.png_of_data_url(text)
  local put = png and files.put_png(file_rel(name), png)
  if put then
    pcall(function() require("fs").remove(cache_file(name)) end)
    return put
  end
  return text
end

local function write_cache(name, url)
  if M.deps.write then return M.deps.write(name, url) end
  if require("icon_files").is_url(url) then return end -- the file is the cache
  local dir = require("data_dir").file("ra_badges")
  local fs = require("fs")
  pcall(function() if not fs.is_directory(dir) then fs.create_directories(dir) end end)
  pcall(require("utils").write_file, cache_file(name), url)
end

--- Whether the badge can become an icon now: a key, and (cached, or not waiting out a failure).
function M.available(name)
  if not M.valid(name) or not M.enabled() then return false end
  if read_cache(name) then return true end
  return now() >= paused_until and now() >= (failed[name] or 0)
end

--- A downloaded badge (the PNG bytes) as its icon address: a file under steamui, or a data URL when that cannot be written.
local function store(name, body)
  if not M.deps.icon_url then
    local okf, file = pcall(function() return require("icon_files").put_png(file_rel(name), body) end)
    if okf and type(file) == "string" then return file end
  end
  local icon_url = M.deps.icon_url or function(png, size) return require("trophy_pack_icons").icon_url(png, size) end
  local oku, url = pcall(icon_url, body, 64)
  if oku and type(url) == "string" then return url end
  return nil
end

local function download(name)
  local get = M.deps.get or function(url, opts) return require("net").get_binary(url, opts) end
  local ok, res = pcall(get, M.URL:format(name), { source = "ra-badges", max_bytes = M.MAX_BYTES })
  if not ok or type(res) ~= "table" or tonumber(res.status) ~= 200 or type(res.body) ~= "string" then return nil end
  return store(name, res.body)
end

--- The badges `names` that can be fetched now (not cached, not waiting out a failure), at most `limit`.
local function wanted(names, limit)
  local list, seen = {}, {}
  for _, name in ipairs(names) do
    if #list >= limit then break end
    if M.valid(name) and not seen[name] and not read_cache(name)
      and now() >= paused_until and now() >= (failed[name] or 0) then
      seen[name] = true
      list[#list + 1] = name
    end
  end
  return list
end

--- A page view must not wait for dozens of badges one after the other (a 76-badge set held the host for 10 s, and with it
--- every other call: the Cartridge page opened late, 2026-12-05). With curl present the first `limit` missing badges go
--- out together (`curl -Z`, parallel_http); each lands in the cache, so the loop in `fetch` then finds it there. Not
--- used when `deps.get` is injected, when the user's consent gate is closed or the source is paused, or without curl:
--- the one-at-a-time path below stays the fallback. Failures are marked exactly as there. Returns how many badges came.
local function say(msg)
  local ok, logger = pcall(require, "logger")
  if ok and logger and logger.info then pcall(logger.info, logger, msg) end
end

local function fetch_together(names, limit)
  if M.deps.get then return 0 end
  local list = wanted(names, limit)
  if #list < 2 then return 0 end
  local okp, phttp = pcall(require, "parallel_http")
  if not okp or not phttp.is_available() then say("[icons] ra badges one at a time: no curl"); return 0 end
  local okn, net = pcall(require, "net")
  if not okn or not net.allowed() or net.is_paused("ra-badges") then say("[icons] ra badges one at a time: the source is closed or paused"); return 0 end
  local reqs = {}
  for _, name in ipairs(list) do reqs[#reqs + 1] = { id = name, url = M.URL:format(name) } end
  local t0 = now()
  local okx, res = pcall(phttp.execute, reqs, { concurrency = M.PARALLEL, timeout = M.BUDGET_S })
  if not okx or type(res) ~= "table" then say("[icons] ra badges one at a time: the parallel fetch failed (" .. (okx and type(res) or (tostring(res):gsub("%S*[/\\]%S*", "<path>"):sub(1, 90))) .. ")"); return 0 end
  local got = 0
  for _, name in ipairs(list) do
    local r = res[name]
    local status = r and tonumber(r.status) or 0
    pcall(net.record_external, "ra-badges", status)
    local body = r and r.body
    local url = status == 200 and type(body) == "string" and #body <= M.MAX_BYTES and store(name, body) or nil
    if url then
      got = got + 1
      write_cache(name, url)
    else
      failed[name] = now() + M.RETRY_S
    end
  end
  if got == 0 then paused_until = now() + M.RETRY_S end
  say(string.format("[icons] ra badges together asked=%d came=%d s=%d", #list, got, now() - t0))
  return got
end

--- The icon addresses of `names` ({ [name] = file address, or data URL when files cannot be written}): cached ones always, new ones fetched within the limits above.
--- Nothing at all without a key, unless `opts.ungated` (the RetroAchievements source itself: the player signed in).
function M.fetch(names, opts)
  local out = {}
  if not (opts and opts.ungated) and not M.enabled() then return out end
  local started, tried, strikes = now(), 0, 0
  local per_call = (opts and tonumber(opts.per_call)) or M.PER_CALL
  fetch_together(names, per_call)
  for _, name in ipairs(names) do
    if M.valid(name) and out[name] == nil then
      local url = read_cache(name)
      if url then
        out[name] = url
      elseif now() >= paused_until and now() >= (failed[name] or 0)
        and tried < per_call and now() - started < M.BUDGET_S and strikes < M.STOP_AFTER_FAILURES then
        tried = tried + 1
        url = download(name)
        if url then
          strikes = 0
          out[name] = url
          write_cache(name, url)
        else
          strikes = strikes + 1
          failed[name] = now() + M.RETRY_S
          if strikes >= M.STOP_AFTER_FAILURES then paused_until = now() + M.RETRY_S end
        end
      end
    end
  end
  return out
end


--- The RetroAchievements source's own icons as files (ADR-0126): each `https://media.retroachievements.org/Badge/<n>.png`
--- in `achievements` that is (or now becomes, within this module's limits) a file gets that address and an empty
--- `icon_locked` (the page greys the one picture, grey-icon.ts). The rest keep RetroAchievements' two URLs until a later
--- fetch. Returns how many are files.
local function remote_badge(a)
  if type(a) ~= "table" or type(a.icon) ~= "string" then return nil end
  local name = a.icon:match("^https://media%.retroachievements%.org/Badge/(%w+)%.png$")
  if not name then
    -- A badge file that is gone (steamui/ cleared by a Steam update): fetched again like a remote one.
    local files = require("icon_files")
    local rel = files.rel_of(a.icon)
    name = rel and rel:match("^ra/(%w+)%.png$")
    if name and not files.lost_url(a.icon) then name = nil end
  end
  return name and M.valid(name) and name or nil
end

--- Whether a stored RetroAchievements set still holds a badge that can become a file now (not waiting out a failure,
--- the folder writable): ach_service.icons_due, so the next view continues instead of waiting out the 24 h cache.
function M.due(achievements)
  if type(achievements) ~= "table" or require("icon_files").broken() or now() < paused_until then return false end
  for _, a in ipairs(achievements) do
    local name = remote_badge(a)
    if name and now() >= (failed[name] or 0) then return true end
  end
  return false
end

function M.localize(achievements)
  if type(achievements) ~= "table" then return 0 end
  local names, list = {}, {}
  for _, a in ipairs(achievements) do
    local name = remote_badge(a)
    if name then names[#names + 1] = name; list[#list + 1] = { a, name } end
  end
  if #names == 0 then return 0 end
  local ok, got = pcall(M.fetch, names, { ungated = true, per_call = M.SOURCE_PER_CALL })
  if not ok or type(got) ~= "table" then return 0 end
  local files, n = require("icon_files"), 0
  for _, pair in ipairs(list) do
    local url = got[pair[2]]
    if files.is_url(url) then pair[1].icon, pair[1].icon_locked, n = url, "", n + 1 end
  end
  return n
end

return M
