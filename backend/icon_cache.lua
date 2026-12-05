--- Achievement icons this plugin fixed (cropped to Steam's square) and the ones it checked and could not read, per
--- shortcut: <data folder>/third_party_icons/ach_<appid>.json, { [https url] = file address | "x" | "ok" | data: URL }.
--- The frontend asks before downloading an image, so each icon is fetched once, ever (a push every start would otherwise
--- fetch them all again).
---
--- 0.8.1 (ADR-0126): the frontend sends a fixed icon as a PNG data: URL; it is written as a PNG file
--- `store/<appid>/<hash of the url>.png` in the shared icon folder (icon_files) and its steamloopback.host address is
--- stored, never the picture. Only when that folder cannot be written is the PNG data: URL kept. A JPEG data: URL from
--- 0.3.0-0.8.0 stays valid (read) but the frontend makes it again as a PNG.

local json = require("json")

local M = {}

M.MAX_ENTRIES = 600
M.MAX_VALUE = 120000 -- a 128 px PNG is at most ~65 KB of base64 (a JPEG ~6 KB); anything bigger is not ours

M.deps = { dir = nil } -- fun() -> folder ; nil = the data folder's third_party_icons

local function dir()
  if M.deps.dir then return M.deps.dir() end
  local d = require("data_dir").path() .. "/third_party_icons"
  pcall(function() local fs = require("fs") if not fs.is_directory(d) then fs.create_directories(d) end end)
  return d
end

local function file(appid) return dir() .. "/ach_" .. math.floor(tonumber(appid) or 0) .. ".json" end

--- An entry the cache may hold (pure).
function M.valid(url, value)
  if type(url) ~= "string" or not url:match("^https://") or #url > 600 then return false end
  if value == "ok" or value == "x" then return true end -- "x" (0.3.0): could not be read, never downloaded again
  if type(value) ~= "string" then return false end
  if require("icon_files").is_url(value) then return #value <= 300 and value:match("^[%w%.:/_%-%?=]+$") ~= nil end
  return #value <= M.MAX_VALUE and value:match("^data:image/[jp][pn]e?g;base64,[%w%+/=]+$") ~= nil
end

--- A PNG data: URL as its file (the address), else the value as it is.
local function as_file(appid, url, value)
  local files = require("icon_files")
  local png = files.png_of_data_url(value)
  if not png then return value end
  local rel = "store/" .. math.floor(tonumber(appid) or 0) .. "/" .. files.hash(url) .. ".png"
  return files.put_png(rel, png) or value
end

function M.get(appid)
  local f = io.open(file(appid), "rb")
  if not f then return {} end
  local text = f:read("*a")
  f:close()
  if not text or not text:find("^%s*{") then return {} end
  local ok, t = pcall(json.decode, text)
  return ok and type(t) == "table" and t or {}
end

--- Merge entries into the file; returns how many were kept.
function M.put(appid, entries)
  local have = M.get(appid)
  local n = 0
  for _ in pairs(have) do n = n + 1 end
  local added = 0
  for url, value in pairs(type(entries) == "table" and entries or {}) do
    if M.valid(url, value) and (have[url] ~= nil or n < M.MAX_ENTRIES) then
      value = as_file(appid, url, value)
      if have[url] == nil then n = n + 1 end
      have[url] = value
      added = added + 1
    end
  end
  if added > 0 then
    local f = io.open(file(appid), "wb")
    if not f then return 0 end
    f:write(json.encode(have))
    f:close()
  end
  return added
end

return M
