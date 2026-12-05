--- What a tester's log needs to tie a bug to a machine: the OS build, CPU count, memory, language, the Steam client build and the
--- Millennium version. Read-only (no shell, no exec): files Steam and the OS keep, and two Windows calls through the FFI. Every
--- answer is a sensor; nothing here is needed to run. Lines name no user, no PC and no path (AGENTS rule 7).
--- Adapted from steam-cartridges' host_tools.lua (system / steam_client), without its exec parts.

local M = {}

M.deps = {
  windows = nil,  -- boolean ; nil = platform.is_windows()
  getenv = nil,   -- fun(name) -> string | nil ; nil = platform.getenv
  read = nil,     -- fun(path) -> text | nil ; nil = io.open + read
  win_info = nil, -- fun() -> { version = "10.0.26200", ram_gb = 16 } ; nil = ntdll / kernel32 through the FFI
  jit = nil,      -- { os, arch, version } ; nil = the running LuaJIT
  millennium = nil, -- fun() -> string | nil ; nil = millennium.version()
}

local function is_windows()
  if M.deps.windows ~= nil then return M.deps.windows end
  local ok, w = pcall(function() return require("platform").is_windows() end)
  return ok and w == true
end

local function env(name)
  if M.deps.getenv then return M.deps.getenv(name) end
  local ok, v = pcall(function() return require("platform").getenv(name) end)
  return ok and v or nil
end

local function read(path)
  if M.deps.read then return M.deps.read(path) end
  local f = io.open(path, "rb")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return text
end

local function clean(v, max)
  return (tostring(v or "unknown"):gsub(" ", "_"):gsub("[^%w%._%+%-]", ""):sub(1, max or 40))
end

--- Windows' own version and installed memory (ntdll RtlGetVersion, kernel32 GlobalMemoryStatusEx). Best effort: {}.
local cdef_done = false
local function windows_info()
  if M.deps.win_info then return M.deps.win_info() or {} end
  local ok, out = pcall(function()
    local ffi = require("ffi")
    if not cdef_done then
      cdef_done = true
      ffi.cdef([[
        typedef struct { unsigned long size, major, minor, build, platform; unsigned short csd[128]; } tp_osver;
        long RtlGetVersion(tp_osver* info);
        typedef struct { unsigned long length, load; unsigned long long total, avail, ptotal, pavail, vtotal, vavail, vext; } tp_memstat;
        int GlobalMemoryStatusEx(tp_memstat* buf);
      ]])
    end
    local info = {}
    local v = ffi.new("tp_osver")
    v.size = ffi.sizeof("tp_osver")
    if ffi.load("ntdll").RtlGetVersion(v) == 0 then info.version = string.format("%d.%d.%d", v.major, v.minor, v.build) end
    local m = ffi.new("tp_memstat")
    m.length = ffi.sizeof("tp_memstat")
    if ffi.load("kernel32").GlobalMemoryStatusEx(m) ~= 0 then info.ram_gb = math.floor(tonumber(m.total) / 1073741824 + 0.5) end
    return info
  end)
  return ok and type(out) == "table" and out or {}
end

--- "system: os=windows 10.0.26300; arch=x64; cpus=16; ram_gb=32; lang=unknown; distro=-; steamdeck=no; lua=LuaJIT_2.1"
function M.system()
  local j = M.deps.jit or (rawget(_G, "jit") or {})
  local os_name, version, cpus, ram, lang, distro, deck
  if is_windows() then
    local info = windows_info()
    os_name, version, ram = "windows", info.version, info.ram_gb
    cpus = tonumber(env("NUMBER_OF_PROCESSORS") or "")
    distro, deck = "-", "no"
  else
    os_name = "linux"
    version = (read("/proc/sys/kernel/osrelease") or ""):match("^[^\r\n]+")
    local mem = (read("/proc/meminfo") or ""):match("MemTotal:%s*(%d+)")
    ram = mem and math.floor(tonumber(mem) / 1048576 + 0.5) or nil
    local info = read("/proc/cpuinfo") or ""
    local n = select(2, ("\n" .. info):gsub("\nprocessor%s*:", ""))
    cpus = n > 0 and n or nil
    lang = (env("LANG") or ""):match("^([%a_]+)")
    local rel = read("/etc/os-release") or ""
    distro = rel:match('PRETTY_NAME="?([^"\r\n]+)')
    deck = (env("SteamDeck") or "") == "1" and "yes" or "no"
  end
  return string.format("system: os=%s %s; arch=%s; cpus=%s; ram_gb=%s; lang=%s; distro=%s; steamdeck=%s; lua=%s",
    os_name, clean(version), clean(j.arch), cpus or "unknown", ram or "unknown", clean(lang), clean(distro, 40), deck, clean(j.version))
end

--- "steam client: build=1764000000; manifest=win64" from Steam's own package manifest (a beta names it publicbeta_<os>), else
--- from the first line of one of Steam's logs. A digit string only. Never throws.
---@param root string|nil Steam's install root
function M.steam_client(root)
  if type(root) ~= "string" or root == "" then return "steam client: build=unknown (no Steam folder)" end
  local base = root:gsub("\\", "/"):gsub("/+$", "")
  for _, channel in ipairs({ "", "publicbeta_" }) do
    for _, os_name in ipairs({ "win64", "win32", "ubuntu12", "osx" }) do
      local name = "steam_client_" .. channel .. os_name .. ".manifest"
      local ok, text = pcall(read, base .. "/package/" .. name)
      local build = ok and type(text) == "string" and text:sub(1, 600):match('"version"%s+"(%d+)"') or nil
      if build then return "steam client: build=" .. build:sub(1, 12) .. "; manifest=" .. channel .. os_name end
    end
  end
  for _, name in ipairs({ "console_log.txt", "connection_log.txt" }) do
    local ok, text = pcall(read, base .. "/logs/" .. name)
    local build = ok and type(text) == "string" and text:sub(1, 400):match("Client version:%s*(%d+)") or nil
    if build then return "steam client: build=" .. build:sub(1, 12) .. "; manifest=none (from Steam's log)" end
  end
  return "steam client: build=unknown (no manifest and no Steam log read)"
end

--- Millennium's version string, or "unknown".
function M.millennium()
  local ok, v = pcall(function()
    if M.deps.millennium then return M.deps.millennium() end
    return require("millennium").version()
  end)
  return clean(ok and v or nil, 24)
end

return M
