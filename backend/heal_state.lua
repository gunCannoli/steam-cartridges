--- ADR-0118: which version of the self-heal finished cleanly: <data dir>/heal_state.json, { version, at, removed }.
--- The frontend (heal.ts HEAL_VERSION) runs the heal only while this is older; a release that needs another pass raises its
--- number. Deleting the plugin's folder forgets it, and the made list with it, so a new run finds nothing of its own.

local json     = require("json")
local utils    = require("utils")
local data_dir = require("data_dir")

local M = {}

M.FILE = "heal_state.json"
M._path = nil -- test override

local function path() return M._path or data_dir.file(M.FILE) end

--- { version = n (0 when never), at?, removed? }
function M.get()
  local text = utils.read_file(path())
  if text and #text > 0 and text:find("^%s*{") then
    local ok, data = pcall(json.decode, text)
    if ok and type(data) == "table" and tonumber(data.version) then
      return { version = math.floor(tonumber(data.version)), at = tonumber(data.at), removed = tonumber(data.removed) }
    end
  end
  return { version = 0 }
end

--- Record a version as done. Never lowers it. Returns true when it is on disk.
function M.set(version, removed, now)
  local v = math.floor(tonumber(version) or 0)
  if v <= 0 then return false end
  if M.get().version >= v then return true end
  local ok = utils.write_file(path(), json.encode({ version = v, at = now or os.time(), removed = math.floor(tonumber(removed) or 0) }))
  return ok and true or false
end

return M
