--- The Windows Uninstall list, the shared reader for Rockstar, GOG and Battle.net (store-library plan § 3.3, phase 5).
--- Three views (64-bit machine, 32-bit machine, the user's), read in-process (win_registry) or, where that cannot run, one
--- `reg query ... /s` each; cached UNINSTALL_TTL seconds (longer than store_service's installed list). A view whose read fails or
--- is cut off keeps its last good entries (Mohamed Hany's log, 2026-12-18: a `reg query` out of time gave 35 of 217 keys). Each entry: { key = <subkey name>, view = "hklm64" | "hklm32" | "hkcu", values = { [name] = data } }.
--- Off Windows: an empty list and one `[uninstall] available os=false` line (guardrail 23).
-- Guardrail 23: the lines marked os-ok are Windows registry paths; this reader returns nothing elsewhere.

local logger = require("logger")

local M = {}

M.deps = {
  run = nil,        -- fun(cmd) -> string, err ; nil = silent_exec.run (err "timeout": the text is cut off)
  native = nil,     -- fun(root) -> text | nil, why ; nil = win_registry.query_text (false: never)
  now = nil,        -- fun() -> seconds ; nil = os.time
  clock = nil,      -- fun() -> seconds (fractional) ; nil = os.clock
  is_windows = nil, -- boolean ; nil = platform.is_windows()
}

-- 300 s, not 60: one read is three `reg query` processes, ~2 s of the backend's single thread on a PC with 415 entries (2026-11-17)
local UNINSTALL_TTL = 300
local VIEWS = {
  { id = "hklm64", key = [[HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall]] }, -- os-ok
  { id = "hklm32", key = [[HKLM\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall]] }, -- os-ok
  { id = "hkcu", key = [[HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall]] }, -- os-ok
}

local cache, cached_at, warned = nil, 0, false
local last_good = {} -- [view id] = its entries from the last read that finished
function M._reset() cache, cached_at, warned, last_good, M._last_logged, M._last_via = nil, 0, false, {}, nil, nil end

local function run(cmd)
  local out, err = (M.deps.run or require("silent_exec").run)(cmd)
  return out or "", err
end

--- The view's text: in-process first, then `reg query`. text ("" = the key is absent), how ("native" / "reg"), and a failure
--- ("timeout", "error") when the text must not be used.
local function read_view(key)
  local native = M.deps.native
  if native == nil then
    local ok, wr = pcall(require, "win_registry")
    native = ok and wr.available() and wr.query_text or false
  end
  if native then
    local ok, text, why = pcall(native, key)
    if ok and text then return text, "native" end
    if ok and why == "not-found" then return "", "native" end
  end
  local ok, text, err = pcall(run, 'reg query "' .. key .. '" /s')
  if not ok then return "", "reg", "error" end
  if err == "timeout" then return text, "reg", "timeout" end
  return text, "reg"
end
local function windows()
  if M.deps.is_windows ~= nil then return M.deps.is_windows end
  return require("platform").is_windows()
end

--- `reg query <root> /s` output -> { { key, values } } (pure). A block starts with a full key line; each value line is
--- "    <name>    REG_<type>    <data>" (a name may hold spaces; "(Default)" is the unnamed value).
function M.parse(output)
  local out, cur = {}, nil
  for line in (tostring(output or "") .. "\n"):gmatch("(.-)\r?\n") do
    if line:match("^HKEY_") then
      local sub = nil
      -- the subkey directly under the root ("...\Uninstall\<name>"); deeper keys belong to their entry
      local tail = line:match("\\[Uu][Nn][Ii][Nn][Ss][Tt][Aa][Ll][Ll]\\(.+)$")
      if tail then sub = tail:match("^([^\\]+)") end
      if sub then
        if not cur or cur.key ~= sub then
          cur = { key = sub, values = {} }
          out[#out + 1] = cur
        end
      else
        cur = nil
      end
    elseif cur then
      local name, kind, data = line:match("^%s%s%s%s(.-)%s%s%s%s(REG_%u[%u_]*)%s%s%s%s(.*)$")
      if not name then name, kind = line:match("^%s%s%s%s(.-)%s%s%s%s(REG_%u[%u_]*)%s*$"); data = "" end
      if name and cur.values[name] == nil then cur.values[name] = data end
    end
  end
  return out
end

--- Every entry of the three views, cached. `fresh`: read again now.
function M.entries(fresh)
  if not windows() then
    if not warned then
      warned = true
      logger:info("[uninstall] available os=false")
    end
    return {}
  end
  local t = (M.deps.now or os.time)()
  if cache and not fresh and t - cached_at < UNINSTALL_TTL then return cache end
  local c0 = (M.deps.clock or os.clock)()
  local all = {}
  local views, kept, via = 0, 0, {}
  for _, v in ipairs(VIEWS) do
    local text, how, failed = read_view(v.key)
    via[how] = true
    local list
    if failed then
      -- Half a list would read as "these games were uninstalled": keep what the last finished read found.
      list = last_good[v.id] or {}
      kept = kept + 1
    else
      list = M.parse(text)
      for _, e in ipairs(list) do e.view = v.id end
      last_good[v.id] = list
    end
    if text ~= "" or failed then views = views + 1 end
    for _, e in ipairs(list) do all[#all + 1] = e end
  end
  cache, cached_at = all, t
  local how = (via.native and via.reg) and "native+reg" or (via.native and "native" or "reg")
  -- A line only on the first read, when the count or the way changes, when a view was kept, or when a read is slow.
  local ms = math.floor(((M.deps.clock or os.clock)() - c0) * 1000)
  if M._last_logged ~= #all or M._last_via ~= how or kept > 0 or ms > 5000 then
    M._last_logged, M._last_via = #all, how
    logger:info(string.format("[uninstall] keys=%d views=%d ms=%d via=%s kept-last-good=%d", #all, views, ms, how, kept))
  end
  return all
end

--- Entries whose value `name` matches a Lua pattern, matched against the value in lower case (so write the pattern in
--- lower case): { { entry, captures } }.
function M.matching(name, pattern, fresh)
  local out = {}
  for _, e in ipairs(M.entries(fresh)) do
    local v = e.values[name]
    if type(v) == "string" then
      local caps = { v:lower():match(pattern) }
      if caps[1] ~= nil then out[#out + 1] = { entry = e, captures = caps } end
    end
  end
  return out
end

return M
