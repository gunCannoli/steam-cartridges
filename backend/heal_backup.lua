--- 0.3.0 self-heal (ADR-0118): every shortcut the heal takes out of the library is written here first, so it can be put back:
--- <data dir>/removed_shortcuts.json, { version = 1, removed = { { appid, kind, key, title, exe, start_dir, launch_options, at } } }.
--- Written before the frontend removes anything; a write that fails stops the heal (nothing is removed without its record).
--- No network. The file stays in the plugin's own folder and is never logged (it holds launch lines).

local json     = require("json")
local utils    = require("utils")
local data_dir = require("data_dir")

local M = {}

M.FILE = "removed_shortcuts.json"
M.MAX = 2000 -- the oldest records go first past this
M._path = nil -- test override

local function path() return M._path or data_dir.file(M.FILE) end

function M.load()
  local text = utils.read_file(path())
  if text and #text > 0 and text:find("^%s*{") then
    local ok, data = pcall(json.decode, text)
    if ok and type(data) == "table" and type(data.removed) == "table" then return data end
  end
  return { version = 1, removed = {} }
end

local function str(v) return type(v) == "string" and v or "" end

--- Append the records (each a heal candidate). Returns true when they are on disk.
function M.append(entries, now)
  if type(entries) ~= "table" or #entries == 0 then return true end
  local data = M.load()
  local at = now or os.time()
  for _, e in ipairs(entries) do
    if type(e) == "table" and tonumber(e.appid) then
      data.removed[#data.removed + 1] = { appid = math.floor(tonumber(e.appid)), kind = str(e.kind), key = str(e.key), title = str(e.title),
        exe = str(e.exe), start_dir = str(e.start_dir), launch_options = str(e.launch_options), at = at }
    end
  end
  while #data.removed > M.MAX do table.remove(data.removed, 1) end
  local tmp = path() .. ".tmp"
  local ok = utils.write_file(tmp, json.encode(data))
  if not ok then return false end
  pcall(os.remove, path())
  if not os.rename(tmp, path()) then
    ok = utils.write_file(path(), json.encode(data))
    pcall(os.remove, tmp)
  end
  return ok and true or false
end

return M
