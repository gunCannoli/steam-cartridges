--- The Windows Uninstall list, the shared reader for Rockstar, GOG and Battle.net (store-library plan § 3.3, phase 5).
--- Three views (64-bit machine, 32-bit machine, the user's), one `reg query ... /s` each, cached UNINSTALL_TTL seconds (longer than
--- store_service's installed list). Each entry: { key = <subkey name>, view = "hklm64" | "hklm32" | "hkcu", values = { [name] = data } }.
--- Off Windows: an empty list and one `[uninstall] available os=false` line (guardrail 23).
-- Guardrail 23: the lines marked os-ok are Windows registry paths; this reader returns nothing elsewhere.

local logger = require("logger")

local M = {}

M.deps = {
  run = nil,        -- fun(cmd) -> string ; nil = silent_exec.run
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
function M._reset() cache, cached_at, warned = nil, 0, false end

local function run(cmd) return (M.deps.run or require("silent_exec").run)(cmd) or "" end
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
  local views = 0
  for _, v in ipairs(VIEWS) do
    local ok, text = pcall(run, 'reg query "' .. v.key .. '" /s')
    if ok and text ~= "" then
      views = views + 1
      for _, e in ipairs(M.parse(text)) do
        e.view = v.id
        all[#all + 1] = e
      end
    end
  end
  cache, cached_at = all, t
  -- Re-read every 5 minutes: a line only on the first read, when the count changes, or when a read is slow (it filled the log).
  local ms = math.floor(((M.deps.clock or os.clock)() - c0) * 1000)
  if M._last_logged ~= #all or ms > 5000 then
    M._last_logged = #all
    logger:info(string.format("[uninstall] keys=%d views=%d ms=%d", #all, views, ms))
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
