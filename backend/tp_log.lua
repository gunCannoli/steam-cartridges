--- steam-cartridges-third-party's own log file, the one testers send: every logger line also goes to
--- <Steam>/millennium/config/steam-cartridges-third-party/steam-cartridges-third-party.log, because Millennium does not keep a
--- plugin's backend lines on disk on every install (found 2026-11-16). One file, cut to its newest half past MAX_BYTES; a
--- header and a [report] block (build, OS, every store, sign-ins yes/no, settings yes/no) per Steam start. Lines carry counts,
--- booleans, statuses and store product ids only (AGENTS rule 7): never a path, a name, a token or an account id.

local M = {}

local MAX_BYTES = 2 * 1024 * 1024
local FOLDER = "steam-cartridges-third-party"
local FILE = "steam-cartridges-third-party.log"
M.deps = { path = nil, now = nil } -- path: string ; now: fun() -> string

local folder_made = false
local via = "steam" -- where the folder came from: "steam" (millennium.steam_path) or "cwd" (it said nothing: a host to look at)
local wrote = nil   -- nil until a line was tried; then whether the file could be opened

--- A line with machine paths taken out (AGENTS rule 7): drive paths, UNC paths, and /home, /Users, /root, /mnt, /run,
--- /var, /opt, /usr, /tmp, /media paths become <path>. Pure.
function M.scrub(s)
  s = tostring(s or "")
  s = s:gsub("%a:[\\/][^%s\"'<>|]*", "<path>")
  s = s:gsub("\\\\[^%s\"'<>|]*", "<path>")
  for _, root in ipairs({ "home", "Users", "root", "mnt", "run", "var", "opt", "usr", "tmp", "media", "etc" }) do
    s = s:gsub("/" .. root .. "/[^%s\"'<>|]*", "<path>")
  end
  return s
end

--- Where the log folder came from and whether the file could be written (for the [host] line).
function M.where() return { via = via, writable = wrote } end
--- <Steam>/millennium/config/steam-cartridges-third-party/steam-cartridges-third-party.log (the folder is made on first use).
local function path()
  if M.deps.path then return M.deps.path end
  local ok, sp = pcall(function() return require("millennium").steam_path() end)
  local base = "."
  via = "cwd"
  if ok and type(sp) == "string" and sp ~= "" then base = (sp:gsub("\\", "/"):gsub("/+$", "")); via = "steam" end
  local dir = base .. "/millennium/config/" .. FOLDER
  if not folder_made then
    folder_made = true
    pcall(function()
      local fs = require("fs")
      if not fs.is_directory(dir) then fs.create_directories(dir) end
    end)
  end
  return dir .. "/" .. FILE
end
local function stamp() return M.deps.now and M.deps.now() or os.date("!%Y-%m-%d %H:%M:%S") end

local function cut_if_big(p)
  local f = io.open(p, "rb")
  if not f then return end
  local size = f:seek("end")
  if size <= MAX_BYTES then f:close() return end
  f:seek("set", size - math.floor(MAX_BYTES / 2))
  local tail = f:read("*a") or ""
  f:close()
  tail = tail:gsub("^[^\n]*\n", "") -- drop the cut line
  local w = io.open(p, "wb")
  if w then w:write("[log] older lines removed\n", tail) w:close() end
end

--- Append one line (never throws).
function M.write(level, line)
  pcall(function()
    local p = path()
    local f = io.open(p, "ab")
    wrote = f ~= nil
    if not f then return end
    local one = tostring(line):gsub("[\r\n]+", " ")
    f:write("[", stamp(), "] ", level, " ", one, "\n")
    f:close()
  end)
end

--- Tee a logger: its info / warn / error lines also go to the file. Called once from main.lua.
function M.tee(logger)
  if type(logger) ~= "table" or logger.__tp_teed then return logger end
  pcall(function() cut_if_big(path()) end)
  for _, level in ipairs({ "info", "warn", "error" }) do
    local orig = logger[level]
    if type(orig) == "function" then
      logger[level] = function(self, line, ...)
        M.write(level:upper(), line)
        return orig(self, line, ...)
      end
    end
  end
  logger.__tp_teed = true
  -- the file this plugin wrote before 2026-11-19 (config/steam-cartridges/third-party.log) is not read any more
  pcall(function() if not M.deps.path then os.remove(require("data_dir").legacy_file("third-party.log")) end end)
  local os_name, version = "?", "?"
  pcall(function() os_name = require("platform").os_name() end)
  pcall(function() version = require("plugin_version").get().version end)
  -- A session opens with a rule a reader can find, then what ties a bug to a build: plugin, Millennium, Steam client, machine.
  M.write("INFO", "[startup] ==================== new Steam session (times are UTC) ====================")
  M.write("INFO", "[startup] steam-cartridges-third-party " .. version .. " log start os=" .. os_name .. " logdir=" .. via)
  pcall(function()
    local h = require("host_info")
    M.write("INFO", "[startup] millennium=" .. h.millennium())
    local root = nil
    pcall(function() root = require("millennium").steam_path() end)
    M.write("INFO", "[startup] " .. h.steam_client(root))
    M.write("INFO", "[startup] " .. h.system())
  end)
  return logger
end

function M.path() return path() end


return M
