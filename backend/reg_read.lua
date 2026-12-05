--- One registry key and everything under it, through one `reg query "<key>" /s` (store-library plan phase 7: GOG, Ubisoft).
--- Cached REG_TTL seconds per key. Windows only: elsewhere every key reads as empty (the stores log `available os=false`).
-- Guardrail 23: the registry exists only on Windows; callers pass Windows keys.

local M = {}

M.deps = {
  run = nil,        -- fun(cmd) -> string ; nil = silent_exec.run
  now = nil,        -- fun() -> seconds ; nil = os.time
  is_windows = nil, -- boolean ; nil = platform.is_windows()
}

local REG_TTL = 300
local cache = {}
function M._reset() cache = {} end

local function windows()
  if M.deps.is_windows ~= nil then return M.deps.is_windows end
  return require("platform").is_windows()
end

--- `reg query <root> /s` output -> { [path under root, lower case, "" for the root itself] = { [value] = data } } (pure).
function M.parse(output, root)
  local out, cur = {}, nil
  local r = tostring(root or ""):lower():gsub("^hklm\\", "hkey_local_machine\\"):gsub("^hkcu\\", "hkey_current_user\\") -- os-ok
  for line in (tostring(output or "") .. "\n"):gmatch("(.-)\r?\n") do
    if line:match("^HKEY_") then
      local l = line:lower()
      if l:sub(1, #r) == r then
        local rel = l:sub(#r + 2)
        cur = {}
        out[rel] = cur
      else
        cur = nil
      end
    elseif cur then
      local name, data = line:match("^%s%s%s%s(.-)%s%s%s%sREG_%u[%u_]*%s%s%s%s(.*)$")
      if name then cur[name] = data end
    end
  end
  return out
end

--- The key and its subkeys, cached; {} when it does not exist or off Windows.
function M.query(root)
  if not windows() then return {} end
  local t = (M.deps.now or os.time)()
  local c = cache[root]
  if c and t - c.at < REG_TTL then return c.keys end
  local ok, text = pcall(M.deps.run or require("silent_exec").run, 'reg query "' .. root .. '" /s')
  local keys = M.parse(ok and text or "", root)
  cache[root] = { at = t, keys = keys }
  return keys
end

return M
