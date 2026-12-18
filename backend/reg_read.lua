--- One registry key and everything under it (store-library plan phase 7: GOG, Ubisoft), read in-process (win_registry) or, where
--- that cannot run, through one `reg query "<key>" /s`. Cached REG_TTL seconds per key; a read cut off or failed keeps the last
--- good answer for that key. Windows only: elsewhere every key reads as empty (the stores log `available os=false`).
-- Guardrail 23: the registry exists only on Windows; callers pass Windows keys.

local M = {}

M.deps = {
  run = nil,        -- fun(cmd) -> string, err ; nil = silent_exec.run (err "timeout": the text is cut off)
  native = nil,     -- fun(root) -> text | nil, why ; nil = win_registry.query_text (false: never)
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
  local native = M.deps.native
  if native == nil then
    local okr, wr = pcall(require, "win_registry")
    native = okr and wr.available() and wr.query_text or false
  end
  local text, failed = nil, false
  if native then
    local ok, t_, why = pcall(native, root)
    if ok and t_ then text = t_ elseif ok and why == "not-found" then text = "" end
  end
  if text == nil then
    local ok, t_, err = pcall(M.deps.run or require("silent_exec").run, 'reg query "' .. root .. '" /s')
    text = ok and t_ or ""
    failed = not ok or err == "timeout"
  end
  if failed and c then
    c.at = t -- a cut-off read: keep the last good answer, try again after REG_TTL
    return c.keys
  end
  local keys = M.parse(failed and "" or text, root)
  cache[root] = { at = t, keys = keys }
  return keys
end

return M
