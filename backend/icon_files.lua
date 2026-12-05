--- steam-cartridges - achievement icons as square PNG files Steam's page loads by URL (ADR-0125, ADR-0126).
---
--- Steam serves `<Steam>/steamui/<path>` at `https://steamloopback.host/<path>` (same origin as its page: verified live
--- 2026-12-04). Every icon this plugin processes (emulators, packs, RetroAchievements badges, store icons) is written once
--- under `<Steam>/steamui/steam-cartridges/achievements/<rel>` and stored as its address, never as a data: URL in a JSON
--- file. One picture per achievement: the page makes the grey (locked) one (grey-icon.ts).
---
--- `rel` is always built here from safe parts (letters, digits, `_`, `-`, one `/` per folder): never a path a source gave.
--- When the folder cannot be written the callers fall back to data: URLs for the session (`M.broken()`), logged once.

local M = {}

M.FOLDER = "steam-cartridges/achievements"
M.URL_BASE = "https://steamloopback.host/" .. M.FOLDER .. "/"
--- Largest side written as it is; a bigger picture is shrunk to this.
M.MAX_SIDE = 256

M.deps = {
  root = nil, -- fun() -> the folder M.FOLDER names, or nil ; nil = <Steam>/steamui/steam-cartridges/achievements
  write_file = nil, -- fun(path, bytes) -> ok ; nil = io.open "wb"
  exists = nil, -- fun(path) -> bool ; nil = fs.exists
  mkdir = nil, -- fun(dir) ; nil = fs.create_directories
}

local broken = false
function M.reset_session() broken = false end
function M.broken() return broken end

--- A name part made safe for a file name (letters, digits, `_`, `-`).
function M.safe(s) return (tostring(s or ""):gsub("[^%w_%-]", "_")) end

function M.root()
  if M.deps.root then return M.deps.root() end
  local ok, steam = pcall(function() return require("millennium").steam_path() end)
  if not ok or type(steam) ~= "string" or steam == "" then return nil end
  return require("platform").join(steam, "steamui", M.FOLDER)
end

function M.exists_path(p)
  if M.deps.exists then return M.deps.exists(p) end
  local ok, r = pcall(function() return require("fs").exists(p) end)
  return ok and r == true
end

local function mkdir(d)
  if M.deps.mkdir then return M.deps.mkdir(d) end
  pcall(function() local fs = require("fs") if not fs.is_directory(d) then fs.create_directories(d) end end)
end

local function write_file(p, bytes)
  if M.deps.write_file then return M.deps.write_file(p, bytes) end
  local f = io.open(p, "wb")
  if not f then return false end
  local ok = f:write(bytes)
  f:close()
  return ok ~= nil
end

--- Whether an address is one of these files.
function M.is_url(url) return type(url) == "string" and url:sub(1, #M.URL_BASE) == M.URL_BASE end

--- The `rel` of one of these addresses (query dropped), or nil.
function M.rel_of(url)
  if not M.is_url(url) then return nil end
  return (url:sub(#M.URL_BASE + 1):gsub("%?.*$", ""))
end

--- Whether the file `rel` names is on disk.
function M.exists(rel)
  local root = M.root()
  return root ~= nil and M.exists_path(root .. "/" .. rel)
end

-- Files seen on disk this session (rel -> true): a set is checked once, not on every view. A missing file is not
-- remembered, so it is looked for again after the rebuild that writes it.
local present = {}
function M._reset_present() present = {} end

--- Whether an address names one of these files and that file is gone (a Steam update or the user cleared `steamui/`).
--- A data: URL, a remote URL or an empty icon is never lost.
function M.lost_url(url)
  local rel = M.rel_of(url)
  if not rel or present[rel] then return false end
  if M.exists(rel) then present[rel] = true return false end
  return M.root() ~= nil
end

--- Whether a stored list's pictures are gone: its first file address is checked (a set is written in one folder, so one
--- file tells). `achievements` = { { icon = ... }, ... }.
function M.lost(achievements)
  if type(achievements) ~= "table" then return false end
  for _, a in ipairs(achievements) do
    if type(a) == "table" and M.is_url(a.icon) then return M.lost_url(a.icon) end
  end
  return false
end

--- The address of `rel` when its file is on disk, else nil.
function M.url_if_exists(rel)
  if M.exists(rel) then return M.URL_BASE .. rel end
  return nil
end

--- The bytes to write for a PNG: as it is when square and not too big, else its centre square (never stretched), shrunk
--- to MAX_SIDE. A PNG that cannot be decoded is written as it is. Returns bytes, or nil and why.
function M.square_png(png)
  if type(png) ~= "string" or png:sub(1, 8) ~= "\137PNG\r\n\26\n" then return nil, "not a PNG" end
  local icons = require("trophy_pack_icons")
  local w, h = icons.png_size(png)
  if w and w == h and w <= M.MAX_SIDE then return png end
  local ok, out = pcall(function()
    local img = icons.decode_png(png)
    if not img then return nil end
    img = icons.crop_square(img)
    if img.w > M.MAX_SIDE then img = icons.resize(img, M.MAX_SIDE) end
    return icons.encode_png(img)
  end)
  if ok and type(out) == "string" then return out end
  return png
end

--- Writes `bytes` (a PNG, already square) as `rel` ("ps3_NPWR01249_00/000.png"). Returns its address, or nil when the
--- folder cannot be written (then `M.broken()` for the session, one log line).
function M.put(rel, bytes)
  if broken or type(bytes) ~= "string" or bytes == "" then return nil end
  local root = M.root()
  if not root then return nil end
  local dir = rel:match("^(.*)/[^/]+$")
  if dir then mkdir(root .. "/" .. dir) end
  if write_file(root .. "/" .. rel, bytes) then return M.URL_BASE .. rel .. "?v=" .. #bytes end
  broken = true
  pcall(function()
    require("logger"):info("[icons] the icon folder under Steam's steamui could not be written: icons fall back to data: URLs this session")
  end)
  return nil
end

--- A PNG (any shape) written as its centre square: the address, or nil (not a PNG, or the folder cannot be written).
function M.put_png(rel, png)
  local bytes = M.square_png(png)
  if not bytes then return nil end
  return M.put(rel, bytes)
end

local B64 = {}
do
  local alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  for i = 1, #alphabet do B64[alphabet:byte(i)] = i - 1 end
end

--- The bytes of a base64 text (whitespace and `=` ignored), or nil.
function M.base64_decode(s)
  if type(s) ~= "string" then return nil end
  local out, bits, nbits = {}, 0, 0
  for i = 1, #s do
    local v = B64[s:byte(i)]
    if v then
      bits = bits * 64 + v
      nbits = nbits + 6
      if nbits >= 8 then
        nbits = nbits - 8
        local byte = math.floor(bits / 2 ^ nbits)
        out[#out + 1] = string.char(byte)
        bits = bits - byte * 2 ^ nbits
      end
    end
  end
  return table.concat(out)
end

--- The PNG inside a `data:image/png;base64,` URL, or nil.
function M.png_of_data_url(url)
  if type(url) ~= "string" then return nil end
  local b64 = url:match("^data:image/png;base64,(.+)$")
  local bytes = b64 and M.base64_decode(b64)
  if bytes and bytes:sub(1, 8) == "\137PNG\r\n\26\n" then return bytes end
  return nil
end

--- A short stable name for a text (djb2 kept to 32 bits, hex): a store icon's file name from its address.
function M.hash(s)
  s = tostring(s or "")
  local h = 5381
  for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
  return string.format("%08x", h)
end

return M
