--- steam-cartridges - RetroAchievements provider (Phase 5).
---
--- Integrates RetroAchievements for retro games launched through RetroArch, DuckStation, PCSX2, Dolphin, PPSSPP, etc.
--- Key features:
---   1. Auto-discovers credentials from local emulator configs (RetroArch, DuckStation, PCSX2, Dolphin, PPSSPP) keylessly.
---   2. Hashes ROM/disc files (rom_hash.lua) to discover canonical RetroAchievements GameID.
---   3. Fallback console detection and title matching for compressed disc formats (.chd) and arcade romsets.
---   4. Queries dorequest.php for official achievement schemas (titles, descriptions, points, badge URLs)
---      and user unlock history.
---   5. Caches schemas and unlocks in achievements.json so they render in Steam's native UI sinks.

local json        = require("json")
local utils       = require("utils")
local net         = require("net")
local logger      = require("logger")
local data_dir    = require("data_dir")
local steam_paths = require("steam_paths")
local shortcuts   = require("shortcuts")
local store       = require("achievements_store")
local bit         = require("bit")

local M = {}


--- Builds a candidate list, skipping nil/false entries (a nil inside a table literal would end ipairs early).
local function present(...)
  local out = {}
  for i = 1, select("#", ...) do
    local v = select(i, ...)
    if v then out[#out + 1] = v end
  end
  return out
end

local EMULATORS = { "retroarch", "duckstation", "pcsx2", "dolphin", "primehack", "ppsspp", "flycast", "rpcs3", "shadps4" }
local _emu_dirs, _emu_dirs_at = nil, 0

--- Known files/folders inside an emulator directory that confirm a candidate folder (e.g. under Downloads or Program Files)
--- is an actual install rather than an unrelated or empty directory.
local EMU_MARKERS = {
  retroarch   = { "retroarch.cfg", "retroarch.exe", "retroarch" },
  duckstation = { "settings.ini", "duckstation-qt-x64-ReleaseLTCG.exe", "duckstation-nogui-x64-ReleaseLTCG.exe", "duckstation-qt.exe", "duckstation.exe", "duckstation-qt" },
  pcsx2       = { "inis/PCSX2.ini", "portable.ini", "pcsx2-qt.exe", "pcsx2-qtx64.exe", "pcsx2-qtx64-avx2.exe", "pcsx2.exe", "pcsx2-qt", "pcsx2" },
  dolphin     = { "Dolphin.exe", "portable.txt", "User/Config/Dolphin.ini", "dolphin-emu" },
  primehack   = { "Dolphin.exe", "portable.txt", "User/Config/Dolphin.ini" },
  ppsspp      = { "PPSSPPWindows64.exe", "PPSSPPWindows.exe", "memstick/PSP/SYSTEM/ppsspp.ini", "installed.txt", "PPSSPPSDL" },
  flycast     = { "flycast.exe", "emu.cfg", "flycast" },
  rpcs3       = { "rpcs3.exe", "rpcs3", "config.yml", "dev_hdd0/home/00000001/trophy" },
  shadps4     = { "shadps4.exe", "shadPS4.exe", "shadps4", "config.toml", "user/config.toml", "user/trophy", "trophy" },
}

--- A line in the plugin log (plog.lua), tagged "retroachievements": why a game got, or did not get, its set.
M.deps = M.deps or {}

local function file_exists(p)
  if not p or #p == 0 then return false end
  if M.deps.file_exists then return M.deps.file_exists(p) == true end
  local f = io.open(p, "rb")
  if f then
    f:close()
    return true
  end
  return false
end

local function dir_exists(p)
  if not p or #p == 0 then return false end
  if M.deps.dir_exists then return M.deps.dir_exists(p) == true end
  local ok_fs, fs = pcall(require, "fs")
  if ok_fs and type(fs) == "table" and type(fs.is_directory) == "function" then
    local ok, res = pcall(fs.is_directory, p)
    return ok and res == true
  end
  return false
end

local function path_exists(p)
  return file_exists(p) or dir_exists(p)
end

local function list_dir(p)
  if not p or #p == 0 then return {} end
  if M.deps.list_dir then return M.deps.list_dir(p) or {} end
  local ok_fs, fs = pcall(require, "fs")
  if ok_fs and type(fs) == "table" and type(fs.list) == "function" then
    local ok, entries = pcall(fs.list, p)
    if ok and type(entries) == "table" then return entries end
  end
  return {}
end

local function has_emu_marker(name, dir)
  local markers = EMU_MARKERS[name]
  if not markers then return dir_exists(dir) end
  for _, rel in ipairs(markers) do
    if path_exists(dir .. "/" .. rel) then return true end
  end
  return false
end

--- Scans immediate subdirectories of `root` (1 level only, no recursion) for undetected emulators.
local function scan_root_for_emulators(root, dirs, require_marker)
  if not root or #root == 0 or not dir_exists(root) then return end
  local norm_root = root:gsub("\\", "/"):gsub("/+$", "")
  for _, e in ipairs(list_dir(norm_root)) do
    local child = tostring(type(e) == "table" and (e.name or e.path) or e):gsub("\\", "/"):match("([^/]+)$") or ""
    if #child > 0 then
      local low = child:lower()
      for _, name in ipairs(EMULATORS) do
        if not dirs[name] and low:find(name, 1, true) then
          local full = norm_root .. "/" .. child
          if dir_exists(full) and (not require_marker or has_emu_marker(name, full)) then
            dirs[name] = full
          end
        end
      end
    end
  end
end

--- Clears the 60 s emulator_dirs cache (used by tests).
function M.clear_emulator_dirs_cache()
  _emu_dirs, _emu_dirs_at = nil, 0
end

--- Emulator install folders found from the user's shortcuts, sibling folders of those emulators, Steam's RetroArch install,
--- and standard Windows install/download roots (1 level, marker-checked). Cached for 60 s.
function M.emulator_dirs()
  if not M.deps.no_cache and _emu_dirs and os.time() - _emu_dirs_at < 60 then return _emu_dirs end
  local dirs = {}
  local plat = require("platform")
  local is_win = M.deps.is_windows ~= nil and M.deps.is_windows() or plat.is_windows()
  local getenv = M.deps.getenv or plat.getenv

  -- 1. Steam shortcuts (highest priority: the exact install the user launches).
  local s_list = nil
  local steam_root = nil
  if M.deps.shortcuts then
    s_list = M.deps.shortcuts()
  else
    local p_ok, p_paths = pcall(steam_paths.resolve)
    if p_ok and p_paths then
      steam_root = p_paths.steam_root
      if p_paths.shortcuts then
        local s_ok, parsed = pcall(shortcuts.parse, p_paths.shortcuts)
        if s_ok and type(parsed) == "table" then s_list = parsed end
      end
    end
  end
  if M.deps.steam_root then steam_root = M.deps.steam_root() end

  if type(s_list) == "table" then
    for _, sc in ipairs(s_list) do
      if type(sc.exe) == "string" then
        -- Steam's exe field can hold a whole command line ("...\retroarch.exe" -L core rom): keep the program only.
        local prog = sc.exe:match('^%s*"([^"]+)"') or sc.exe:match("^%s*(.-%.[eE][xX][eE])") or sc.exe
        local es = prog:gsub("\\", "/")
        local ed = es:match("^(.*)/[^/]+$")
        if ed and #ed > 0 then
          local low = es:lower()
          for _, name in ipairs(EMULATORS) do
            if not dirs[name] and low:find(name, 1, true) then dirs[name] = ed end
          end
        end
      end
    end
  end

  -- 2. Sibling folders of already-detected emulators (e.g. D:/Emulators/Dolphin -> finds D:/Emulators/shadPS4, PCSX2, RetroArch).
  local parents, seen_parent = {}, {}
  for _, ed in pairs(dirs) do
    local parent = ed:match("^(.*)/[^/]+$")
    if parent and #parent > 0 then
      local key = is_win and parent:lower() or parent
      if not seen_parent[key] then
        seen_parent[key] = true
        parents[#parents + 1] = parent
      end
    end
  end
  for _, parent in ipairs(parents) do
    scan_root_for_emulators(parent, dirs, true)
  end

  -- 3. Steam's own RetroArch installation (steamapps/common/RetroArch, across Steam libraries).
  if not dirs.retroarch and steam_root and #steam_root > 0 then
    local sr = steam_root:gsub("\\", "/"):gsub("/+$", "")
    local steam_libs = { sr }
    local lf_text = (M.deps.read_file or utils.read_file)(sr .. "/steamapps/libraryfolders.vdf")
    if type(lf_text) == "string" then
      for p in lf_text:gmatch('"path"%s*"([^"]+)"') do
        local norm = p:gsub("\\\\", "/"):gsub("\\", "/"):gsub("/+$", "")
        if #norm > 0 and norm:lower() ~= sr:lower() then steam_libs[#steam_libs + 1] = norm end
      end
    end
    for _, lib in ipairs(steam_libs) do
      local ra_steam = lib .. "/steamapps/common/RetroArch"
      if has_emu_marker("retroarch", ra_steam) then
        dirs.retroarch = ra_steam
        break
      end
    end
  end

  -- 4. Standard Windows install & download roots (1-level scan, marker-checked; no hardcoded drive letters).
  if is_win then
    local sysdrive = (getenv("SystemDrive") or ""):gsub("\\", "/"):gsub("/+$", "")
    if not dirs.retroarch and #sysdrive > 0 then
      for _, folder in ipairs({ "RetroArch-Win64", "RetroArch-Win32", "RetroArch" }) do
        local cand = sysdrive .. "/" .. folder
        if has_emu_marker("retroarch", cand) then
          dirs.retroarch = cand
          break
        end
      end
    end
    local pf = (getenv("ProgramFiles") or ""):gsub("\\", "/"):gsub("/+$", "")
    local pf86 = (getenv("ProgramFiles(x86)") or ""):gsub("\\", "/"):gsub("/+$", "")
    local localappdata = (getenv("LOCALAPPDATA") or ""):gsub("\\", "/"):gsub("/+$", "")
    local userprofile = (getenv("USERPROFILE") or ""):gsub("\\", "/"):gsub("/+$", "")
    local scan_roots = present(
      #pf > 0 and pf,
      #pf86 > 0 and pf86,
      #localappdata > 0 and (localappdata .. "/Programs"),
      #userprofile > 0 and (userprofile .. "/Downloads")
    )
    for _, root in ipairs(scan_roots) do
      scan_root_for_emulators(root, dirs, true)
    end
  end

  _emu_dirs, _emu_dirs_at = dirs, os.time()
  return dirs
end

--- Is RetroAchievements one of the user's sources? Nothing is fetched from it, and no ROM is looked up, unless the user added it
--- (Settings > Achievements: settings.services.retroachievementsEnabled). With no settings stored at all the answer is yes, so an
--- install that never saved a setting and the unit tests behave as before. Tests inject `M.deps.enabled`.
function M.enabled()
  if M.deps.enabled ~= nil then return M.deps.enabled() == true end
  local ok, all = pcall(function() return require("settings_store").get_all() end)
  local services = ok and type(all) == "table" and all.services or nil
  if type(services) ~= "table" then return true end
  return services.retroachievementsEnabled == true
end

--- The badges as square PNG files under Steam's steamui (ra_badges.localize, ADR-0126), within its per-call budget; one
--- sensor line with counts. Never fails the fetch.
local function localize_badges(schema)
  if type(schema) ~= "table" or type(schema.achievements) ~= "table" then return end
  local ok, n = pcall(function() return require("ra_badges").localize(schema.achievements) end)
  logger:info(string.format("[icons] retroachievements badges files=%s of %d", ok and tostring(n) or "error", #schema.achievements))
end

local function note(msg)
  local ok, plog = pcall(require, "plog")
  if ok then plog.event("retroachievements", msg) end
end

local function count_keys(tbl)
  local c = 0
  for _ in pairs(tbl or {}) do c = c + 1 end
  return c
end

--- Parses standard INI text into a 2D map: data[section_name][key_name] = value
function M.parse_ini(text)
  local data = {}
  local current_section = ""
  for line in (text or ""):gmatch("[^\r\n]+") do
    line = line:gsub("^%s+", ""):gsub("%s+$", "")
    if line:sub(1, 1) == "[" and line:sub(-1) == "]" then
      current_section = line:sub(2, -2):lower()
      data[current_section] = data[current_section] or {}
    elseif #current_section > 0 then
      local k, v = line:match("^([^=]+)=(.*)$")
      if k and v then
        k = k:gsub("^%s+", ""):gsub("%s+$", ""):lower()
        v = v:gsub("^%s+", ""):gsub("%s+$", "")
        if v:sub(1, 1) == '"' and v:sub(-1) == '"' then
          v = v:sub(2, -2)
        end
        data[current_section][k] = v
      end
    end
  end
  return data
end

--- Decrypts RetroArch 1.19+ credentials from retroarch-keychain.cfg and retroarch-keychain.key
--- using Windows CNG (bcrypt.dll) and advapi32.dll (RFC 5869 HKDF-SHA256 + ChaCha20-Poly1305).
local _keychain_ffi_ready = false
local _advapi = nil
local _bcrypt = nil
local _ffi = nil

local function init_keychain_ffi()
  if _keychain_ffi_ready then return true end
  if _G.__RA_KEYCHAIN_FFI_INITIALIZED then
    _advapi = _G.__RA_KEYCHAIN_ADVAPI
    _bcrypt = _G.__RA_KEYCHAIN_BCRYPT
    _ffi = _G.__RA_KEYCHAIN_FFI
    _keychain_ffi_ready = (_advapi ~= nil and _bcrypt ~= nil and _ffi ~= nil)
    return _keychain_ffi_ready
  end

  local ok, ffi = pcall(require, "ffi")
  if not ok or not ffi then return false end
  _ffi = ffi

  if not _G.__RA_KEYCHAIN_CDEF_LOADED then
    ffi.cdef[[
        typedef void* BCRYPT_ALG_HANDLE;
        typedef void* BCRYPT_KEY_HANDLE;
        typedef void* BCRYPT_HASH_HANDLE;
        typedef void* HKEY;
        typedef unsigned long DWORD;
        typedef long LSTATUS;

        LSTATUS RegOpenKeyExA(HKEY hKey, const char* lpSubKey, DWORD ulOptions, DWORD samDesired, HKEY* phkResult);
        LSTATUS RegQueryValueExA(HKEY hKey, const char* lpValueName, DWORD* lpReserved, DWORD* lpType, unsigned char* lpData, DWORD* lpcbData);
        LSTATUS RegCloseKey(HKEY hKey);

        long BCryptOpenAlgorithmProvider(BCRYPT_ALG_HANDLE *phAlgorithm, const wchar_t *pszAlgId, const wchar_t *pszImplementation, unsigned long dwFlags);
        long BCryptCloseAlgorithmProvider(BCRYPT_ALG_HANDLE hAlgorithm, unsigned long dwFlags);
        long BCryptGenerateSymmetricKey(BCRYPT_ALG_HANDLE hAlgorithm, BCRYPT_KEY_HANDLE *phKey, unsigned char *pbKeyObject, unsigned long cbKeyObject, unsigned char *pbSecret, unsigned long cbSecret, unsigned long dwFlags);
        long BCryptDestroyKey(BCRYPT_KEY_HANDLE hKey);

        long BCryptCreateHash(BCRYPT_ALG_HANDLE hAlgorithm, BCRYPT_HASH_HANDLE *phHash, unsigned char *pbHashObject, unsigned long cbHashObject, unsigned char *pbSecret, unsigned long cbSecret, unsigned long dwFlags);
        long BCryptHashData(BCRYPT_HASH_HANDLE hHash, unsigned char *pbInput, unsigned long cbInput, unsigned long dwFlags);
        long BCryptFinishHash(BCRYPT_HASH_HANDLE hHash, unsigned char *pbOutput, unsigned long cbOutput, unsigned long dwFlags);
        long BCryptDestroyHash(BCRYPT_HASH_HANDLE hHash);

        typedef struct _BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO {
          unsigned long cbSize;
          unsigned long dwInfoVersion;
          unsigned char *pbNonce;
          unsigned long cbNonce;
          unsigned char *pbAuthData;
          unsigned long cbAuthData;
          unsigned char *pbTag;
          unsigned long cbTag;
          unsigned char *pbMacContext;
          unsigned long cbMacContext;
          unsigned char *pbAAD;
          unsigned long long cbData;
          unsigned long dwFlags;
        } BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO;

        long BCryptDecrypt(
          BCRYPT_KEY_HANDLE hKey,
          unsigned char *pbInput,
          unsigned long cbInput,
          void *pPaddingInfo,
          unsigned char *pbIV,
          unsigned long cbIV,
          unsigned char *pbOutput,
          unsigned long cbOutput,
          unsigned long *pcbResult,
          unsigned long dwFlags
        );
      ]]
    _G.__RA_KEYCHAIN_CDEF_LOADED = true
  end

  local ok_advapi, advapi = pcall(ffi.load, "advapi32.dll")
  local ok_bcrypt, bcrypt = pcall(ffi.load, "bcrypt.dll")
  if ok_advapi and ok_bcrypt then
    _advapi = advapi
    _bcrypt = bcrypt
    _G.__RA_KEYCHAIN_ADVAPI = advapi
    _G.__RA_KEYCHAIN_BCRYPT = bcrypt
    _G.__RA_KEYCHAIN_FFI = ffi
    _G.__RA_KEYCHAIN_FFI_INITIALIZED = true
    _keychain_ffi_ready = true
    return true
  end
  return false
end

--- One log line per distinct message (the lookups run for every game): the sensors below say where RetroArch's login came from, and why not.
local noted = {}
local function note_once(msg)
  if noted[msg] then return end
  noted[msg] = true
  pcall(function() require("plog").event("retroarch", msg) end)
end
M._reset_notes = function() noted = {} end

--- What a stored login looks like, never what it says: lengths and character classes only, so the line is safe to share.
--- A RetroAchievements token is 16 letters and digits; a user name has no space, quote, control or non-ASCII character.
--- Returns the description and whether both parts are well formed.
---@param user string|nil
---@param token string|nil
---@return string description
---@return boolean well_formed
function M.credential_shape(user, token)
  local function odd(v, what)
    local f = {}
    if v:find("^%s") or v:find("%s$") then f[#f + 1] = "space at an edge" end
    if v:find("%s", 1) and not (v:find("^%s") or v:find("%s$")) then f[#f + 1] = "space inside" end
    if v:find('["\']') then f[#f + 1] = "quote mark" end
    if v:find("%c") then f[#f + 1] = "control character" end
    if v:find("[\128-\255]") then f[#f + 1] = "non-ASCII character (damaged text?)" end
    if what == "token" and #f == 0 and not v:match("^%w+$") then f[#f + 1] = "symbols (a token is letters and digits)" end
    if what == "token" and #v ~= 16 then f[#f + 1] = "length is not 16" end
    if what == "user" and (#v < 2 or #v > 32) then f[#f + 1] = "length out of range" end
    return f
  end
  local function part(v, what)
    if type(v) ~= "string" or v == "" then return what .. ": missing", false end
    local f = odd(v, what)
    if #f == 0 then return string.format("%s: well formed (%d characters)", what, #v), true end
    return string.format("%s: odd (%d characters; %s)", what, #v, table.concat(f, ", ")), false
  end
  local ud, uok = part(user, "user name")
  local td, tok = part(token, "token")
  return ud .. "; " .. td, uok and tok
end

--- RetroAchievements answered 401: say once per session whether the stored login looks damaged or only refused. Never throws.
local refused_noted = false
local function note_login_refused(u, t, where)
  if refused_noted then return end
  refused_noted = true
  pcall(function()
    local shape, ok = M.credential_shape(u, t)
    local verdict = ok
      and "the login is well formed, so RetroAchievements itself refused it: the token was reset, the password changed, or this is a different account. Sign in again in RetroArch (or re-enter the key in Settings)"
      or "the stored login looks damaged or mistyped (see above): re-enter it in Settings, or sign in again in RetroArch"
    require("plog").event("retroachievements", string.format("login refused (HTTP 401, %s): %s => %s", where, shape, verdict))
  end)
end

-- In-memory cache for decrypted keychain credentials across shortcut lookups
local _cached_keychain_user = nil
local _cached_keychain_token = nil
local _cached_keychain_base_dir = nil
local _cached_ra_confs = {}

local function read_retroarch_keychain(base_dir)
  if _cached_keychain_user and _cached_keychain_token and _cached_keychain_base_dir == base_dir then
    return _cached_keychain_user, _cached_keychain_token
  end

  if not init_keychain_ffi() then return nil end
  local ffi = _ffi
  local advapi = _advapi
  local bcrypt = _bcrypt

  local ok, res = pcall(function()
    local f_key = io.open(base_dir .. "/retroarch-keychain.key", "r")
    if not f_key then return nil end
    local key_hex = f_key:read("*l")
    f_key:close()
    if not key_hex or #key_hex < 64 then return nil end

    local f_cfg = io.open(base_dir .. "/retroarch-keychain.cfg", "r")
    if not f_cfg then return nil end
    local cfg_text = f_cfg:read("*a")
    f_cfg:close()
    if not cfg_text then return nil end

    local function to_wide(str)
      local w = ffi.new("wchar_t[?]", #str + 1)
      for i = 1, #str do w[i-1] = string.byte(str, i) end
      w[#str] = 0
      return w
    end

    local function get_guid()
      local HKEY_LOCAL_MACHINE = ffi.cast("HKEY", ffi.cast("uintptr_t", 0x80000002))
      local KEY_READ = 0x20019
      local KEY_WOW64_64KEY = 0x0100
      local phk = ffi.new("HKEY[1]")
      local res = advapi.RegOpenKeyExA(HKEY_LOCAL_MACHINE, "SOFTWARE\\Microsoft\\Cryptography", 0, KEY_READ + KEY_WOW64_64KEY, phk)
      if res ~= 0 then return nil end
      local buf = ffi.new("char[128]")
      local len = ffi.new("DWORD[1]", 128)
      local t = ffi.new("DWORD[1]")
      res = advapi.RegQueryValueExA(phk[0], "MachineGuid", nil, t, ffi.cast("unsigned char*", buf), len)
      advapi.RegCloseKey(phk[0])
      if res ~= 0 then return nil end
      return ffi.string(buf, len[0] - 1)
    end

    local function hmac(key, data)
      local hAlg = ffi.new("BCRYPT_ALG_HANDLE[1]")
      if bcrypt.BCryptOpenAlgorithmProvider(hAlg, to_wide("SHA256"), nil, 0x00000008) ~= 0 then return nil end
      local hHash = ffi.new("BCRYPT_HASH_HANDLE[1]")
      if bcrypt.BCryptCreateHash(hAlg[0], hHash, nil, 0, ffi.cast("unsigned char*", key), #key, 0) ~= 0 then
        bcrypt.BCryptCloseAlgorithmProvider(hAlg[0], 0)
        return nil
      end
      bcrypt.BCryptHashData(hHash[0], ffi.cast("unsigned char*", data), #data, 0)
      local out = ffi.new("unsigned char[32]")
      bcrypt.BCryptFinishHash(hHash[0], out, 32, 0)
      bcrypt.BCryptDestroyHash(hHash[0])
      bcrypt.BCryptCloseAlgorithmProvider(hAlg[0], 0)
      return ffi.string(out, 32)
    end

    local function decrypt_field(derived_key, blob, aad)
      if #blob < 28 then return nil end
      local nonce = blob:sub(1, 12)
      local ct = blob:sub(13, #blob - 16)
      local tag = blob:sub(#blob - 15)

      local hAlg = ffi.new("BCRYPT_ALG_HANDLE[1]")
      if bcrypt.BCryptOpenAlgorithmProvider(hAlg, to_wide("CHACHA20_POLY1305"), nil, 0) ~= 0 then return nil end
      local hKey = ffi.new("BCRYPT_KEY_HANDLE[1]")
      if bcrypt.BCryptGenerateSymmetricKey(hAlg[0], hKey, nil, 0, ffi.cast("unsigned char*", derived_key), #derived_key, 0) ~= 0 then
        bcrypt.BCryptCloseAlgorithmProvider(hAlg[0], 0)
        return nil
      end
      local auth_info = ffi.new("BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO")
      auth_info.cbSize = ffi.sizeof("BCRYPT_AUTHENTICATED_CIPHER_MODE_INFO")
      auth_info.dwInfoVersion = 1
      auth_info.pbNonce = ffi.cast("unsigned char*", nonce)
      auth_info.cbNonce = #nonce
      auth_info.pbAuthData = ffi.cast("unsigned char*", aad)
      auth_info.cbAuthData = #aad
      auth_info.pbTag = ffi.cast("unsigned char*", tag)
      auth_info.cbTag = #tag

      local out = ffi.new("unsigned char[?]", #ct)
      local pcbResult = ffi.new("unsigned long[1]")
      local st = bcrypt.BCryptDecrypt(hKey[0], ffi.cast("unsigned char*", ct), #ct, auth_info, nil, 0, out, #ct, pcbResult, 0)
      bcrypt.BCryptDestroyKey(hKey[0])
      bcrypt.BCryptCloseAlgorithmProvider(hAlg[0], 0)
      if st ~= 0 then return nil end
      return ffi.string(out, pcbResult[0])
    end

    local b64_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    local b64_lookup = {}
    for i = 1, 64 do b64_lookup[b64_chars:sub(i, i)] = i - 1 end
    local function b64_decode(data)
      local clean = data:gsub("[^A-Za-z0-9+/=]", "")
      local out = {}
      local len = #clean
      local i = 1
      while i <= len do
        local c1 = b64_lookup[clean:sub(i, i)]
        local c2 = b64_lookup[clean:sub(i+1, i+1)]
        local ch3 = clean:sub(i+2, i+2)
        local ch4 = clean:sub(i+3, i+3)
        local c3 = ch3 ~= "=" and b64_lookup[ch3] or 0
        local c4 = ch4 ~= "=" and b64_lookup[ch4] or 0
        if c1 and c2 then
          local b1 = bit.bor(bit.lshift(c1, 2), bit.rshift(c2, 4))
          table.insert(out, string.char(b1))
          if ch3 ~= "=" and c3 then
            local b2 = bit.bor(bit.lshift(bit.band(c2, 0x0F), 4), bit.rshift(c3, 2))
            table.insert(out, string.char(b2))
            if ch4 ~= "=" and c4 then
              local b3 = bit.bor(bit.lshift(bit.band(c3, 0x03), 6), c4)
              table.insert(out, string.char(b3))
            end
          end
        end
        i = i + 4
      end
      return table.concat(out)
    end

    local guid = get_guid()
    if not guid then return nil end

    local salt = ""
    for i = 1, #key_hex, 2 do
      local byte = tonumber(key_hex:sub(i, i+1), 16)
      if not byte then return nil end
      salt = salt .. string.char(byte)
    end
    if #salt ~= 32 then return nil end

    local prk = hmac(salt, guid)
    if not prk then return nil end
    local derived_key = hmac(prk, "retroarch-keychain-v1" .. string.char(1)):sub(1, 32)

    local username, token
    for line in cfg_text:gmatch("[^\r\n]+") do
      local k, b64 = line:match('^([%w_]+)%s*=%s*"?%$kc1%$(.-)"?$')
      if k and b64 then
        b64 = b64:gsub('"', '')
        local raw = b64_decode(b64)
        if k == "cheevos_username" then
          username = decrypt_field(derived_key, raw, "cheevos_username")
        elseif k == "cheevos_token" then
          token = decrypt_field(derived_key, raw, "cheevos_token")
        end
      end
    end
    return { username = username, token = token }
  end)

  if ok and res and res.username and res.token then
    _cached_keychain_user = res.username
    _cached_keychain_token = res.token
    _cached_keychain_base_dir = base_dir
    return res.username, res.token
  end
  return nil
end

--- Locate retroarch.cfg and parse credentials + paths
function M.get_retroarch_config(override_dir)
  local target_key = override_dir or "default"
  if not M.deps.no_cache and _cached_ra_confs[target_key] then
    return _cached_ra_confs[target_key]
  end
  local plat = require("platform")
  local is_win = M.deps.is_windows ~= nil and M.deps.is_windows() or plat.is_windows()
  local getenv = M.deps.getenv or plat.getenv
  local read_file = M.deps.read_file or utils.read_file
  local appdata = (getenv("APPDATA") or ""):gsub("\\", "/"):gsub("/+$", "")
  local localappdata = (getenv("LOCALAPPDATA") or ""):gsub("\\", "/"):gsub("/+$", "")
  local sysdrive = (getenv("SystemDrive") or ""):gsub("\\", "/"):gsub("/+$", "")
  local candidates = {}
  if override_dir and #override_dir > 0 then
    table.insert(candidates, override_dir .. "/retroarch.cfg")
  end
  local ra_dir = M.emulator_dirs().retroarch
  if ra_dir and ra_dir ~= override_dir then
    table.insert(candidates, ra_dir .. "/retroarch.cfg")
  end
  if #appdata > 0 then table.insert(candidates, appdata .. "/RetroArch/retroarch.cfg") end
  if #localappdata > 0 then table.insert(candidates, localappdata .. "/RetroArch/retroarch.cfg") end
  if is_win and #sysdrive > 0 then
    table.insert(candidates, sysdrive .. "/RetroArch-Win64/retroarch.cfg")
    table.insert(candidates, sysdrive .. "/RetroArch-Win32/retroarch.cfg")
    table.insert(candidates, sysdrive .. "/RetroArch/retroarch.cfg")
  end
  -- Linux: any spelling/location (retroarch, .config, Flatpak ...).
  for _, p in ipairs(is_win and {} or plat.locate({ "RetroArch/retroarch.cfg" }, function() return false end)) do
    table.insert(candidates, p)
  end

  local cfg_path = nil
  for _, p in ipairs(candidates) do
    if file_exists(p) then
      cfg_path = p
      break
    end
  end

  if not cfg_path then
    note_once(string.format("retroarch.cfg not found (%d places tried, os=%s): set RetroArch's folder in the shortcut's exe, or add your RetroAchievements key in Settings",
      #candidates, plat.os_name()))
    return nil, "retroarch.cfg not found"
  end

  local base_dir = cfg_path:match("^(.*)[/\\][^/\\]+$") or "."
  local text = read_file(cfg_path)
  if not text then
    return nil, "cannot read retroarch.cfg"
  end

  local conf = {
    base_dir = base_dir,
    cfg_path = cfg_path,
    username = nil,
    token = nil,
    enabled = false,
    log_dir = base_dir .. "/logs",
    screenshots_dir = base_dir .. "/screenshots",
  }

  for line in text:gmatch("[^\r\n]+") do
    local k, v = line:match('^([%w_]+)%s*=%s*"([^"]*)"')
    if k and v then
      if k == "cheevos_username" and #v > 0 then
        conf.username = v
      elseif k == "cheevos_token" and #v > 0 then
        conf.token = v
      elseif k == "cheevos_enable" then
        conf.enabled = (v == "true")
      elseif k == "log_to_file" then
        -- Sensor (0.8.2): RetroArch writes no log file unless this is on, and the observer reads unlocks from that file.
        conf.log_to_file = (v == "true")
      elseif k == "log_verbosity" then
        -- RetroArch drops Info lines (its unlock lines among them) unless verbosity is on and the level is Info or lower.
        conf.log_verbosity = (v == "true")
      elseif k == "frontend_log_level" then
        conf.frontend_log_level = tonumber(v)
      elseif k == "log_to_file_timestamp" then
        conf.log_to_file_timestamp = (v == "true")
      elseif k == "log_dir" then
        -- Expand ":\" to base_dir
        local p = v:gsub("^:[/\\]", base_dir .. "/")
        conf.log_dir = p
      elseif k == "screenshot_directory" then
        local p = v:gsub("^:[/\\]", base_dir .. "/")
        conf.screenshots_dir = p
      end
    end
  end

  -- RetroArch 1.19+ encrypted keychain fallback if plaintext credentials not in retroarch.cfg
  conf.cred_source = (conf.username and conf.token) and "cfg" or "none"
  if not conf.username or not conf.token then
    -- Sensor: does this RetroArch keep its login in an encrypted keychain, and can this OS open it? (Windows CNG + registry only: H3.)
    conf.keychain_present = file_exists(base_dir .. "/retroarch-keychain.cfg") and file_exists(base_dir .. "/retroarch-keychain.key")
    local k_user, k_token = read_retroarch_keychain(base_dir)
    if k_user and #k_user > 0 and k_token and #k_token > 0 then
      conf.username = k_user
      conf.token = k_token
      conf.cred_source = "keychain"
    end
  end
  note_once(string.format("retroarch login: source=%s; retroarch.cfg found; keychain files %s%s; os=%s; achievements=%s; log_to_file=%s",
    conf.cred_source, conf.keychain_present == nil and "not needed" or (conf.keychain_present and "present" or "absent"),
    (conf.cred_source ~= "cfg" and conf.keychain_present and not require("platform").is_windows()) and " but cannot be opened on this OS (Windows-only decryption)" or "",
    require("platform").os_name(), conf.enabled and "on" or "off",
    conf.log_to_file == nil and "unset (off)" or (conf.log_to_file and "on" or "off (the observer reads unlocks from RetroAchievements instead)")))

  if conf.username and conf.token then
    _cached_ra_confs[conf.base_dir] = conf
    _cached_ra_confs[target_key] = conf
  end
  return conf
end


--- Discovers RetroAchievements credentials from installed emulators
--- (RetroArch, DuckStation, PCSX2, Dolphin, PPSSPP).
function M.get_credentials(exe_hint)
  local appdata = require("platform").getenv("APPDATA") or ""
  local localappdata = require("platform").getenv("LOCALAPPDATA") or ""
  local userprofile = require("platform").getenv("USERPROFILE") or ""
  local exe_str = tostring(exe_hint or ""):lower():gsub("\\", "/")
  local exe_dir = exe_str:match("^(.*)/[^/]+$") or ""
  local emu = M.emulator_dirs()

  --- Linux: the same settings file in whatever spelling and root it lives (case, XDG, Flatpak); nothing on Windows.
  local function linux_more(candidates, rels)
    local plat = require("platform")
    if plat.is_windows() then return candidates end
    for _, p in ipairs(plat.locate(rels, function() return false end)) do candidates[#candidates + 1] = p end
    return candidates
  end

  local function read_ra()
    local conf = M.get_retroarch_config(#exe_dir > 0 and exe_dir or nil)
    if conf and conf.username and #conf.username > 0 and conf.token and #conf.token > 0 then
      return {
        username = conf.username,
        token = conf.token,
        emulator = "retroarch",
        cfg_path = conf.cfg_path,
      }
    end
    return nil
  end

  local function read_duckstation()
    local candidates = present(
      #exe_dir > 0 and (exe_dir .. "/settings.ini"),
      emu.duckstation and (emu.duckstation .. "/settings.ini"),
      #userprofile > 0 and (userprofile .. "/Documents/DuckStation/settings.ini"),
      #userprofile > 0 and (userprofile .. "/OneDrive/Documents/DuckStation/settings.ini"),
      #appdata > 0 and (appdata .. "/DuckStation/settings.ini"),
      #localappdata > 0 and (localappdata .. "/DuckStation/settings.ini")
    )
    linux_more(candidates, { "DuckStation/settings.ini" })
    for _, p in ipairs(candidates) do
      if p then
        local text = (M.deps.read_file or utils.read_file)(p)
        if text then
          local ini = M.parse_ini(text)
          local cheevos = ini["cheevos"] or ini["achievements"]
          if cheevos then
            local u = cheevos["username"]
            local t = cheevos["token"] or cheevos["usertoken"]
            if u and #u > 0 and t and #t > 0 then
              return {
                username = u,
                token = t,
                emulator = "duckstation",
                cfg_path = p,
              }
            end
          end
        end
      end
    end
    return nil
  end

  local function read_pcsx2()
    local candidates = present(
      #exe_dir > 0 and (exe_dir .. "/inis/PCSX2.ini"),
      emu.pcsx2 and (emu.pcsx2 .. "/inis/PCSX2.ini"),
      #userprofile > 0 and (userprofile .. "/Documents/PCSX2/inis/PCSX2.ini"),
      #userprofile > 0 and (userprofile .. "/OneDrive/Documents/PCSX2/inis/PCSX2.ini"),
      #appdata > 0 and (appdata .. "/PCSX2/inis/PCSX2.ini"),
      #localappdata > 0 and (localappdata .. "/PCSX2/inis/PCSX2.ini")
    )
    linux_more(candidates, { "PCSX2/inis/PCSX2.ini" })
    for _, p in ipairs(candidates) do
      if p then
        local text = (M.deps.read_file or utils.read_file)(p)
        if text then
          local ini = M.parse_ini(text)
          local cheevos = ini["achievements"]
          if cheevos then
            local u = cheevos["username"]
            local t = cheevos["token"]
            if u and #u > 0 and t and #t > 0 then
              return {
                username = u,
                token = t,
                emulator = "pcsx2",
                cfg_path = p,
              }
            end
          end
        end
      end
    end
    return nil
  end

  local function read_dolphin()
    local candidates = present(
      #exe_dir > 0 and (exe_dir .. "/User/Config/RetroAchievements.ini"),
      #exe_dir > 0 and (exe_dir .. "/User/Config/Dolphin.ini"),
      emu.primehack and (emu.primehack .. "/User/Config/RetroAchievements.ini"),
      emu.primehack and (emu.primehack .. "/User/Config/Dolphin.ini"),
      emu.dolphin and (emu.dolphin .. "/User/Config/RetroAchievements.ini"),
      emu.dolphin and (emu.dolphin .. "/User/Config/Dolphin.ini"),
      #appdata > 0 and (appdata .. "/Dolphin Emulator/Config/RetroAchievements.ini"),
      #appdata > 0 and (appdata .. "/Dolphin Emulator/Config/Dolphin.ini"),
      #userprofile > 0 and (userprofile .. "/Documents/Dolphin Emulator/Config/RetroAchievements.ini"),
      #userprofile > 0 and (userprofile .. "/Documents/Dolphin Emulator/Config/Dolphin.ini"),
      #userprofile > 0 and (userprofile .. "/OneDrive/Documents/Dolphin Emulator/Config/RetroAchievements.ini"),
      #userprofile > 0 and (userprofile .. "/OneDrive/Documents/Dolphin Emulator/Config/Dolphin.ini")
    )
    linux_more(candidates, { "Dolphin Emulator/Config/RetroAchievements.ini", "Dolphin Emulator/Config/Dolphin.ini", "dolphin-emu/RetroAchievements.ini", "dolphin-emu/Dolphin.ini" })
    for _, p in ipairs(candidates) do
      if p then
        local text = (M.deps.read_file or utils.read_file)(p)
        if text then
          local ini = M.parse_ini(text)
          local cheevos = ini["achievements"]
          if cheevos then
            local u = cheevos["username"]
            local t = cheevos["token"]
            if u and #u > 0 and t and #t > 0 then
              return {
                username = u,
                token = t,
                emulator = "dolphin",
                cfg_path = p,
              }
            end
          end
        end
      end
    end
    return nil
  end

  local function read_ppsspp()
    local candidates = {}
    local seen = {}
    local function add(p)
      if type(p) == "string" and #p > 0 and not seen[p] then
        seen[p] = true
        candidates[#candidates + 1] = p
      end
    end
    local ok_els, els = pcall(require, "emu_log_setup")
    if ok_els and els and els.settings_paths then
      for _, p in ipairs(els.settings_paths("ppsspp", #exe_dir > 0 and exe_dir or emu.ppsspp)) do add(p) end
      if emu.ppsspp and emu.ppsspp ~= exe_dir then
        for _, p in ipairs(els.settings_paths("ppsspp", emu.ppsspp)) do add(p) end
      end
    else
      add(#exe_dir > 0 and (exe_dir .. "/memstick/PSP/SYSTEM/ppsspp.ini") or nil)
      add(emu.ppsspp and (emu.ppsspp .. "/memstick/PSP/SYSTEM/ppsspp.ini") or nil)
      add(#appdata > 0 and (appdata .. "/PPSSPP/PSP/SYSTEM/ppsspp.ini") or nil)
      linux_more(candidates, { "PPSSPP/PSP/SYSTEM/ppsspp.ini" })
    end
    for _, p in ipairs(candidates) do
      if p then
        local text = utils.read_file(p)
        if text then
          local ini = M.parse_ini(text)
          local cheevos = ini["achievements"]
          if cheevos then
            local u = cheevos["achievementsusername"] or cheevos["username"]
            local t = cheevos["achievementsusertoken"] or cheevos["token"]
            if u and #u > 0 and t and #t > 0 then
              return {
                username = u,
                token = t,
                emulator = "ppsspp",
                cfg_path = p,
              }
            end
          end
        end
      end
    end
    return nil
  end

  -- If exe_hint matches an emulator, test that emulator first
  local prioritized = nil
  if exe_str:find("duckstation") then
    prioritized = read_duckstation
  elseif exe_str:find("pcsx") then
    prioritized = read_pcsx2
  elseif exe_str:find("dolphin") or exe_str:find("primehack") then
    prioritized = read_dolphin
  elseif exe_str:find("ppsspp") then
    prioritized = read_ppsspp
  elseif exe_str:find("retroarch") then
    prioritized = read_ra
  end

  local web_cfg = require("web_config")
  local env_creds = web_cfg.get_retroachievements_credentials and web_cfg.get_retroachievements_credentials()

  local found = nil
  if prioritized then
    found = prioritized()
  end

  if not found then
    local all = { read_ra, read_duckstation, read_pcsx2, read_dolphin, read_ppsspp }
    for _, fn in ipairs(all) do
      if fn ~= prioritized then
        found = fn()
        if found then break end
      end
    end
  end

  if found then
    if env_creds then
      found.api_key = env_creds.api_key or env_creds.token
      if (not found.username or #found.username == 0) and env_creds.username and #env_creds.username > 0 then
        found.username = env_creds.username
      end
    end
    return found
  end

  -- Check .env credentials if no emulator config had tokens
  if env_creds and (env_creds.token or env_creds.api_key) then
    local k = env_creds.api_key or env_creds.token
    if #k > 0 then
      return {
        username = env_creds.username,
        token = env_creds.token,
        api_key = k,
        emulator = "env",
        cfg_path = ".env",
      }
    end
  end

  return { username = nil, token = nil, api_key = nil, emulator = nil }
end

--- Extracts the ROM path from a shortcut's command line or launch options
function M.extract_rom_path(cmd, launch_options)
  local full = tostring(cmd or "") .. " " .. tostring(launch_options or "")
  
  -- Scan all quoted arguments in reverse
  local quoted = {}
  for q in full:gmatch('"([^"]+)"') do
    table.insert(quoted, q)
  end

  for i = #quoted, 1, -1 do
    local s = quoted[i]:lower()
    if not s:find("%.exe$") and not s:find("%.dll$") and not s:match("^%-") then
      local f = io.open(quoted[i], "rb")
      if f then
        f:close()
        return quoted[i]
      end
    end
  end

  -- Fallback to last unquoted token
  local last_token = full:match("(%S+)$")
  if last_token then
    local cleaned = last_token:gsub('^"', ''):gsub('"$', '')
    if not cleaned:lower():find("%.exe$") and not cleaned:lower():find("%.dll$") then
      local f = io.open(cleaned, "rb")
      if f then
        f:close()
        return cleaned
      end
    end
  end

  return nil
end

local ra_cache = require("ra_cache")
local rom_md5_cache = {}

--- The ROM's RetroAchievements MD5 (rom_hash.lua, in Lua: no Node.js, ADR-0066). Kept on disk while the file is
--- unchanged (ra_cache.lua, ADR-0060), so a ROM is hashed once, not once per Steam start.
function M.compute_rom_md5(rom_path)
  if not rom_path then return nil, "missing rom path" end
  if rom_md5_cache[rom_path] then return rom_md5_cache[rom_path] end
  local stored = ra_cache.md5_for(rom_path)
  if stored then
    rom_md5_cache[rom_path] = stored
    return stored
  end
  
  local ok, data, herr = pcall(function() return require("rom_hash").rom_md5(rom_path) end)
  if not ok then return nil, "hasher failed: " .. tostring(data) end
  if not data then return nil, herr or "hasher failed" end

  if data.error then
    return nil, data.error
  end

  if type(data.md5) == "string" and #data.md5 > 0 then
    rom_md5_cache[rom_path] = data.md5
    ra_cache.put_md5(rom_path, data.md5)
    return data.md5
  end
  -- no hash for this file (a CHD that cannot be read, a disc of another console): the reason, so the caller can log it
  return nil, data.reason or data.format
end

--- Queries RetroAchievements for the GameID corresponding to a ROM MD5. A definite answer (a game, or none) is kept
--- on disk (ra_cache.lua, ADR-0060; a miss for 7 days); a network failure is not.
function M.get_game_id_by_md5(md5)
  if not md5 or #md5 == 0 then return nil, "missing md5" end
  if not M.enabled() then return nil, "RetroAchievements is not a source" end
  local known, known_id = ra_cache.game_for(md5)
  if known then
    if known_id then return known_id end
    return nil, "game not found on RetroAchievements"
  end
  local url = "https://retroachievements.org/dorequest.php?r=gameid&m=" .. tostring(md5)
  
  local ok, res = pcall(net.get, url, {
    source = "retroachievements",
    user_agent = "RetroArch/1.19.0",
    headers = {
      ["User-Agent"] = "RetroArch/1.19.0",
      ["Accept"] = "application/json",
    },
    timeout = 10,
  })

  if not ok or not res or res.status ~= 200 or not res.body then
    note(string.format("gameid lookup for md5 %s failed: %s", md5, ok and (res and ("HTTP " .. tostring(res.status)) or "no response") or ("error " .. tostring(res))))
    return nil, "http request failed"
  end

  local decode_ok, data = pcall(json.decode, res.body)
  if not decode_ok or type(data) ~= "table" then
    note("gameid lookup returned something that is not JSON: " .. tostring(res.body):sub(1, 200))
    return nil, "invalid gameid response"
  end
  if not data.Success or not data.GameID or data.GameID == 0 then
    if data.Success then ra_cache.put_game(md5, nil) end -- a definite "no game"; an API error is asked again
    return nil, "game not found on RetroAchievements"
  end

  local gid_num = tonumber(data.GameID)
  if gid_num and (gid_num == 11621 or gid_num >= 1000000000) then
    ra_cache.put_game(md5, nil)
    return nil, "cheated or graveyard entry on RetroAchievements"
  end

  ra_cache.put_game(md5, gid_num)
  return data.GameID
end

local games_list_cache = {}

--- Detects RetroAchievements console ID from shortcut exe or launch options.
--- The platform verdict first (platforms.lua, ids checked against RetroAchievements 2026-10-22), then the folder and
--- program names below for what it cannot place (a RetroArch core it does not know, a ROM in a /ps2/ folder).
function M.detect_console_id(cmd, launch_options)
  local okv, pv = pcall(require, "platform_verdict")
  if okv then
    local v = pv.verdict("", { exe = cmd, launch_options = launch_options }, nil)
    local p = v.platform and require("platforms").BY_ID[v.platform]
    if p and p.ra then return p.ra end
  end
  local full = (tostring(cmd or "") .. " " .. tostring(launch_options or "")):lower()
  if full:find("pcsx2") or full:find("[/\\]ps2[/\\]") then
    return 21 -- PlayStation 2
  elseif full:find("swanstation") or full:find("duckstation") or full:find("pcsx") or full:find("[/\\]psx[/\\]") or full:find("%.chd") then
    return 12 -- PlayStation
  elseif full:find("snes9x") or full:find("bsnes") or full:find("[/\\]snes[/\\]") or full:find("%.sfc") or full:find("%.smc") then
    return 3  -- SNES
  elseif full:find("mgba") or full:find("vba") or full:find("[/\\]gba[/\\]") or full:find("%.gba") then
    return 5  -- GBA
  elseif full:find("fbneo") or full:find("mame") or full:find("[/\\]fbneo[/\\]") or full:find("[/\\]arcade[/\\]") then
    return 27 -- Arcade
  elseif full:find("genesis") or full:find("picodrive") or full:find("[/\\]genesis[/\\]") or full:find("[/\\]megadrive[/\\]") or full:find("%.smd") or full:find("%.gen") then
    return 1  -- Sega Genesis
  elseif full:find("mupen64") or full:find("parallel_n64") or full:find("[/\\]n64[/\\]") or full:find("%.z64") or full:find("%.v64") or full:find("%.n64") then
    return 2  -- Nintendo 64
  elseif full:find("mesen") or full:find("fceumm") or full:find("nestopia") or full:find("[/\\]nes[/\\]") or full:find("%.nes") then
    return 7  -- NES
  elseif full:find("dolphin") or full:find("primehack") or full:find("[/\\]gc[/\\]") or full:find("[/\\]gamecube[/\\]") then
    return 16 -- GameCube
  elseif full:find("ppsspp") or full:find("[/\\]psp[/\\]") then
    return 41 -- PSP
  elseif full:find("flycast") or full:find("dreamcast") or full:find("[/\\]dreamcast[/\\]") or full:find("%.gdi") or full:find("%.cdi") then
    return 40 -- Dreamcast
  elseif full:find("beetle_saturn") or full:find("yabause") or full:find("kronos") or full:find("[/\\]saturn[/\\]") then
    return 39 -- Saturn
  elseif full:find("gambatte") or full:find("gearboy") or full:find("[/\\]gbc[/\\]") or full:find("[/\\]gb[/\\]") or full:find("%.gbc") or full:find("%.gb") then
    if full:find("[/\\]gbc[/\\]") or full:find("%.gbc") then return 6 end -- Game Boy Color
    return 4  -- Game Boy
  elseif full:find("melonds") or full:find("desmume") or full:find("[/\\]nds[/\\]") or full:find("%.nds") then
    return 18 -- Nintendo DS
  elseif full:find("mednafen_pce") or full:find("[/\\]pce[/\\]") or full:find("%.pce") then
    return 8  -- PC Engine / TurboGrafx-16
  elseif full:find("sms") or full:find("gearsystem") or full:find("[/\\]sms[/\\]") then
    return 11 -- Master System
  end
  return nil
end

local function clean_shortcut_candidates(s)
  local cleaned = tostring(s or ""):gsub("%s*%b()", ""):gsub("%s*%b[]", ""):gsub("^%s+", ""):gsub("%s+$", "")
  local candidates = { cleaned }
  if cleaned:find(" / ", 1, true) then
    for part in cleaned:gmatch("[^/]+") do
      local p = part:gsub("^%s+", ""):gsub("%s+$", "")
      if #p > 0 then
        table.insert(candidates, p)
      end
    end
  end
  if cleaned:find(" - ", 1, true) then
    local before = cleaned:match("^(.-)%s*%-")
    if before then
      local b = before:gsub("^%s+", ""):gsub("%s+$", "")
      if #b > 0 then
        table.insert(candidates, b)
      end
    end
  end
  return candidates
end

local function normalize_title(s)
  if not s then return "" end
  local str = " " .. tostring(s):gsub("\xc2\xa0", " "):gsub("\xe2\x80[\x90-\x95]", "-"):lower():gsub("[^%w]", " ") .. " "
  str = str:gsub("%s+part%s*(%d+)%s+", " %1 ")
  str = str:gsub("%s+part%s*i%s+", " 1 ")
  str = str:gsub("%s+part%s*ii%s+", " 2 ")
  str = str:gsub("%s+part%s*iii%s+", " 3 ")
  str = str:gsub("%s+part%s*iv%s+", " 4 ")
  str = str:gsub("%s+part%s*v%s+", " 5 ")
  str = str:gsub("%s+ii%s+", " 2 ")
  str = str:gsub("%s+iii%s+", " 3 ")
  str = str:gsub("%s+iv%s+", " 4 ")
  str = str:gsub("%s+v%s+", " 5 ")
  str = str:gsub("%s+aliens%s+", " alien ")
  return (str:gsub("%s+", ""))
end

local function extract_number(norm)
  return norm:match("(%d+)")
end

local function extract_entry(k, v)
  if type(v) == "table" then
    return tonumber(v.ID or v.id or k), tostring(v.Title or v.title or "")
  elseif type(v) == "string" then
    return tonumber(k), v
  end
  return nil, ""
end

local function is_collection_title(s)
  local l = tostring(s or ""):lower()
  return l:find("trilogy", 1, true) ~= nil
      or l:find("collection", 1, true) ~= nil
      or l:find("anthology", 1, true) ~= nil
      or l:find("compilation", 1, true) ~= nil
end

local function match_single(cand_title, list)
  local norm_target = normalize_title(cand_title)
  if #norm_target < 3 then return nil end
  local target_num = extract_number(norm_target)
  local lower_cand = cand_title:lower()
  local is_hack_target = lower_cand:find("hack", 1, true) ~= nil or lower_cand:find("edition", 1, true) ~= nil
  local is_col_target = is_collection_title(cand_title)

  local best_match = nil
  local best_score = -1

  for k, v in pairs(list) do
    local gid, gtitle = extract_entry(k, v)
    if gid then
      local lower_g = gtitle:lower()
      if not (lower_g:find("^unsupported game version") or lower_g:find("^~z~") or lower_g:find("cheated rom") or gid == 11621 or gid >= 1000000000) then
        local norm_g = normalize_title(gtitle)
        local g_num = extract_number(norm_g)
        local is_hack_g = gtitle:find("^~Hack~") ~= nil
        local is_col_g = is_collection_title(gtitle)

        if norm_target == norm_g then
          return { id = gid, title = gtitle, score = 100, is_exact = true }
        end

        local number_ok = true
        if target_num ~= nil and g_num ~= nil and target_num ~= g_num then
          number_ok = false
        elseif target_num ~= nil and g_num == nil then
          number_ok = false
        elseif target_num == nil and g_num ~= nil then
          number_ok = false
        end

        if (is_col_target and not is_col_g) or (not is_col_target and is_col_g) then
          number_ok = false
        end

        if number_ok then
          if is_hack_target or not is_hack_g then
            if #norm_g >= 5 and (norm_target:find(norm_g, 1, true) or norm_g:find(norm_target, 1, true)) then
              local len_diff = math.abs(#norm_target - #norm_g)
              local score = 80 - len_diff
              if score > best_score then
                best_score = score
                best_match = { id = gid, title = gtitle, score = score, is_exact = false }
              end
            end
          end
        end
      end
    end
  end

  return best_match
end

local KNOWN_ALIASES = {
  ["fire emblem the binding blade"] = { "Fire Emblem: Fuuin no Tsurugi", "Fire Emblem: Sword of Seals" },
  ["fire emblem fuuin no tsurugi"] = { "Fire Emblem: The Binding Blade", "Fire Emblem: Sword of Seals" },
  ["fire emblem sword of seals"] = { "Fire Emblem: Fuuin no Tsurugi", "Fire Emblem: The Binding Blade" },
  ["fire emblem new mystery of the emblem"] = { "Fire Emblem: Shin Monshou no Nazo" },
  ["fire emblem shin monshou no nazo"] = { "Fire Emblem: New Mystery of the Emblem" },
  ["fire emblem thracia 776"] = { "Fire Emblem: Thracia 776" },
  ["fire emblem genealogy of the holy war"] = { "Fire Emblem: Seisen no Keifu" },
  ["fire emblem seisen no keifu"] = { "Fire Emblem: Genealogy of the Holy War" },
  ["dragon quest v"] = { "Dragon Quest V: Tenkuu no Hanayome", "Dragon Warrior V" },
  ["dragon quest vi"] = { "Dragon Quest VI: Maboroshi no Daichi", "Dragon Warrior VI" },
  ["seiken densetsu 3"] = { "Trials of Mana" },
  ["trials of mana"] = { "Seiken Densetsu 3" },
  ["live a live"] = { "Live A Live" },
  ["mother 3"] = { "Mother 3" },
  ["bahamut lagoon"] = { "Bahamut Lagoon" },
  ["tales of phantasia"] = { "Tales of Phantasia" },
  ["super bomberman 5"] = { "Super Bomberman 5: Gold Cartridge" },
}

local function get_aliases_for(title)
  if not title then return {} end
  local cleaned = tostring(title):lower():gsub("[^%w%s]", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  local results = {}
  for k, list in pairs(KNOWN_ALIASES) do
    if cleaned == k or cleaned:find(k, 1, true) or k:find(cleaned, 1, true) then
      for _, a in ipairs(list) do
        table.insert(results, a)
      end
    end
  end
  return results
end

--- Queries RetroAchievements games list for a console and matches by title
---@param target_title string
---@param cmd string|nil
---@param launch_options string|nil
---@param appid number|nil
--- One console's games list ({ [id] = title }), fetched once per session (no account needed).
local function games_list(console_id)
  if not M.enabled() then return nil end
  local list = games_list_cache[console_id]
  if not list then
    local url = "https://retroachievements.org/dorequest.php?r=gameslist&c=" .. tostring(console_id)
    local ok, res = pcall(net.get, url, {
      source = "retroachievements",
      user_agent = "RetroArch/1.19.0",
      headers = {
        ["User-Agent"] = "RetroArch/1.19.0",
        ["Accept"] = "application/json",
      },
      timeout = 10,
    })
    if ok and res and res.status == 200 and res.body then
      local decode_ok, data = pcall(json.decode, res.body)
      if decode_ok and type(data) == "table" and type(data.Response) == "table" then
        list = data.Response
        games_list_cache[console_id] = list
      end
    end
  end

  return list
end

--- The title of a RetroAchievements game on a console, from the console's games list (Library Setup: what a ROM hash
--- found, shown to the user and given to IGDB as a second name). nil when unknown.
function M.game_title(console_id, game_id)
  if not console_id or not game_id then return nil end
  local list = games_list(console_id)
  if type(list) ~= "table" then return nil end
  local t = list[tostring(game_id)] or list[tonumber(game_id)]
  return type(t) == "string" and t or nil
end

--- A console's game id for a title, fuzzy. Measurement only (tests/live/probes/detect_accuracy.lua): production
--- matching never uses it — unlocking needs a supported hash, so a title match would be visual-only.
function M.find_game_id_by_title(target_title, cmd, launch_options, appid)
  if not target_title or #target_title == 0 then return nil end
  local console_id = M.detect_console_id(cmd, launch_options)
  if not console_id then return nil end

  local list = games_list(console_id)
  if not list or type(list) ~= "table" then return nil end

  local candidates = clean_shortcut_candidates(target_title)
  local seen = {}
  for _, cand in ipairs(candidates) do seen[cand:lower()] = true end

  local function add_cand(c)
    if c and #c > 0 and not seen[c:lower()] then
      seen[c:lower()] = true
      table.insert(candidates, c)
    end
  end

  -- Check metadata_db for alternative names or canonical titles (from IGDB/metadata)
  if appid then
    local ok_m, mdb = pcall(require, "web_metadata_db")
    if ok_m and mdb and mdb.get then
      local meta = mdb.get(appid)
      if meta then
        if meta.matched_title then add_cand(meta.matched_title) end
        if meta.title then add_cand(meta.title) end
        if type(meta.alternative_names) == "table" then
          for _, alt in ipairs(meta.alternative_names) do
            if type(alt) == "string" then add_cand(alt) end
          end
        end
      end
    end
  end

  -- Expand known aliases
  local to_expand = {}
  for _, c in ipairs(candidates) do table.insert(to_expand, c) end
  for _, c in ipairs(to_expand) do
    for _, alias in ipairs(get_aliases_for(c)) do
      add_cand(alias)
    end
  end

  for _, cand in ipairs(candidates) do
    local res = match_single(cand, list)
    if res and res.is_exact then
      return res.id
    end
  end

  local best_res = nil
  for _, cand in ipairs(candidates) do
    local res = match_single(cand, list)
    if res then
      if not best_res or res.score > best_res.score then
        best_res = res
      end
    end
  end

  if best_res then
    return best_res.id
  end

  return nil
end

-- The decoded `patch` answer of a game, kept in memory for the session (5 min): the Detect card (game_info) and the
-- set download (fetch_game_data) used to request the same URL one after the other.
local PATCH_TTL = 300
local patch_cache = {}

local function patch_get(gid)
  local c = patch_cache[gid]
  if c and os.time() - c.at < PATCH_TTL then return c.data end
  patch_cache[gid] = nil
  return nil
end

local function patch_put(gid, data)
  patch_cache[gid] = { at = os.time(), data = data }
end

function M._patch_cache_reset() patch_cache = {} end

local RA_HEADERS = { ["User-Agent"] = "RetroArch/1.19.0", ["Accept"] = "application/json" }

--- Fetches full game schema and user unlocks from RetroAchievements
--- A game's developer, publisher, genre and release year (the `patch` answer of the dorequest endpoint carries them and needs only
--- the emulator's saved login, no Web API key), for the Library Setup card (ADR-0095). Kept in ra_cache; nil when it cannot be read.
---@return table|nil { developer, publisher, genre, year }
function M.game_info(game_id, exe_hint)
  local gid = tonumber(game_id)
  if not gid or gid <= 0 then return nil end
  if not M.enabled() then return nil end
  local cached = ra_cache.info_for(gid)
  if cached then return cached end
  local creds = M.get_credentials(exe_hint) or {}
  local u, t = tostring(creds.username or ""), tostring(creds.token or "")
  local kept = patch_get(gid)
  if type(kept) == "table" then
    local function text(v) return type(v) == "string" and #v > 0 and v or nil end
    local info = { developer = text(kept.Developer), publisher = text(kept.Publisher), genre = text(kept.Genre),
      year = tonumber(tostring(kept.Released or ""):match("(%d%d%d%d)")) }
    ra_cache.put_info(gid, info)
    return info
  end
  local url = "https://retroachievements.org/dorequest.php?r=patch&g=" .. tostring(gid)
  if #u > 0 and #t > 0 then url = url .. "&u=" .. utils.url_encode(u) .. "&t=" .. utils.url_encode(t) end
  local ok, res = pcall(net.get, url, { source = "retroachievements", user_agent = "RetroArch/1.19.0", headers = { ["User-Agent"] = "RetroArch/1.19.0", ["Accept"] = "application/json" }, timeout = 10 })
  if ok and res and res.status == 401 then note_login_refused(u, t, "game info from " .. tostring(creds.emulator or "the saved key")) end
  if not ok or not res or res.status ~= 200 or not res.body then return nil end
  local okj, data = pcall(json.decode, res.body)
  local patch = okj and type(data) == "table" and data.Success and data.PatchData or nil
  if type(patch) ~= "table" then return nil end
  patch_put(gid, patch)
  local function text(v) return type(v) == "string" and #v > 0 and v or nil end
  local info = {
    developer = text(patch.Developer),
    publisher = text(patch.Publisher),
    genre = text(patch.Genre),
    year = tonumber(tostring(patch.Released or ""):match("(%d%d%d%d)")),
  }
  ra_cache.put_info(gid, info)
  return info
end

--- Maximum number of RetroAchievements subsets merged onto one base game (guards against excessive requests).
M.MAX_SUBSETS = 6

--- Finds `[Subset - <Name>]` entries for a base game inside a console's `games_list` ({ [id] = title }). Pure.
function M.find_subsets_in_list(list, base_title, base_gid)
  if type(list) ~= "table" or type(base_title) ~= "string" or #base_title == 0 then return {} end
  -- Never recurse if the base game itself is already a subset.
  if base_title:find("%[Subset", 1, false) then return {} end
  local want_prefix = base_title:lower() .. " [subset"
  local out = {}
  for id_k, title in pairs(list) do
    local sid = tonumber(id_k)
    if sid and sid ~= tonumber(base_gid) and type(title) == "string" then
      local lower = title:lower()
      if lower:sub(1, #want_prefix) == want_prefix and title:sub(-1) == "]" then
        local raw_name = title:sub(#want_prefix + 1, -2):gsub("^%s*%-?%s*", ""):gsub("%s+$", "")
        local name = #raw_name > 0 and raw_name or "Bonus Set"
        local nl = name:lower()
        local kind = nl:find("challenge", 1, true) and "challenge"
          or (nl:find("specialty", 1, true) and "specialty" or "bonus")
        out[#out + 1] = { game_id = sid, name = name, kind = kind }
      end
    end
  end
  table.sort(out, function(a, b) return a.game_id < b.game_id end)
  return out
end

--- Merges RetroAchievements subset schemas & unlocks onto a base game schema as native Achievement Sets (pure).
--- Base achievements get `group_id = 0`; each non-empty subset gets `group_id = 1, 2, ...` with `dlc_appid = 0`.
function M.merge_subsets(base_schema, base_unlocks, subset_results)
  if type(base_schema) ~= "table" or type(subset_results) ~= "table" or #subset_results == 0 then
    return base_schema, base_unlocks or {}
  end
  local achievements = {}
  local seen = {}
  for _, a in ipairs(base_schema.achievements or {}) do
    local id = tostring(a.id)
    if not seen[id] then
      seen[id] = true
      local copy = {}
      for k, v in pairs(a) do copy[k] = v end
      copy.group_id = 0
      achievements[#achievements + 1] = copy
    end
  end
  local unlocks = {}
  for id, info in pairs(base_unlocks or {}) do unlocks[id] = info end

  local groups = { { id = 0, name = "", dlc_appid = 0, order = 0, kind = "base" } }
  local subset_ids = {}
  local next_gid = 1

  for _, sub in ipairs(subset_results) do
    local s_ach = type(sub) == "table" and type(sub.schema) == "table" and sub.schema.achievements or nil
    if type(s_ach) == "table" and #s_ach > 0 then
      local added = 0
      local gid = next_gid
      for _, a in ipairs(s_ach) do
        local id = tostring(a.id)
        if not seen[id] then
          seen[id] = true
          local copy = {}
          for k, v in pairs(a) do copy[k] = v end
          copy.group_id = gid
          achievements[#achievements + 1] = copy
          added = added + 1
        end
      end
      if added > 0 then
        groups[#groups + 1] = {
          id = gid,
          name = tostring(sub.name or ("Subset " .. tostring(sub.game_id or gid))),
          dlc_appid = 0,
          order = gid,
          kind = sub.kind or "bonus",
        }
        if tonumber(sub.game_id) then
          subset_ids[#subset_ids + 1] = { id = tonumber(sub.game_id), name = groups[#groups].name, kind = groups[#groups].kind }
        end
        for id, info in pairs(sub.unlocks or {}) do
          if not unlocks[id] then unlocks[id] = info end
        end
        next_gid = next_gid + 1
      end
    end
  end

  if #groups <= 1 then
    return base_schema, base_unlocks or {}
  end

  base_schema.achievements = achievements
  base_schema.total = #achievements
  base_schema.groups = groups
  base_schema.ra_subset_ids = subset_ids
  return base_schema, unlocks
end

function M.fetch_game_data(game_id, username, token, hardcore, api_key, opts)
  local gid = tonumber(game_id) or 0
  if gid <= 0 then return nil, "invalid game id" end
  local u = tostring(username or "")
  local t = tostring(token or "")
  local k = tostring(api_key or "")
  if #k == 0 then
    local web_cfg = require("web_config")
    local env_creds = web_cfg.get_retroachievements_credentials and web_cfg.get_retroachievements_credentials()
    if env_creds and env_creds.api_key and #env_creds.api_key > 0 then
      k = env_creds.api_key
    elseif env_creds and env_creds.token and #env_creds.token > 0 then
      k = env_creds.token
    end
    if #u == 0 and env_creds and env_creds.username and #env_creds.username > 0 then
      u = env_creds.username
    end
  end

  if #k == 0 or #u == 0 then
    note(string.format("fetch for GameID %d without full credentials: user=%s api_key=%s (the profile request will be skipped or refused)", gid, #u > 0 and "yes" or "NO", #k > 0 and "yes" or "NO"))
  end

  local is_hardcore = (hardcore ~= false)
  local h_val = is_hardcore and 1 or 0

  local achievements = {}
  local unlocks = {}
  local game_title = ""
  local game_console = ""

  local function parse_iso_time(s)
    if not s or type(s) ~= "string" then return nil end
    local yr, mo, da, hr, mn, sc = s:match("^(%d+)-(%d+)-(%d+)%s+(%d+):(%d+):(%d+)")
    if yr and mo and da and hr and mn and sc then
      return os.time({
        year = tonumber(yr),
        month = tonumber(mo),
        day = tonumber(da),
        hour = tonumber(hr),
        min = tonumber(mn),
        sec = tonumber(sc),
      })
    end
    return nil
  end

  -- Strategy A: Official Web API (if api_key available)
  if #k > 0 then
    local url = nil
    if #u > 0 then
      url = string.format(
        "https://retroachievements.org/API/API_GetGameInfoAndUserProgress.php?y=%s&u=%s&g=%d",
        utils.url_encode(k), utils.url_encode(u), gid
      )
    else
      url = string.format(
        "https://retroachievements.org/API/API_GetGameExtended.php?y=%s&i=%d",
        utils.url_encode(k), gid
      )
    end

    local ok, res = pcall(net.get, url, {
      source = "retroachievements",
      user_agent = "RetroArch/1.19.0",
      headers = {
        ["User-Agent"] = "RetroArch/1.19.0",
        ["Accept"] = "application/json",
      },
      timeout = 10,
    })

    if ok and res and res.status == 200 and res.body then
      local decode_ok, data = pcall(json.decode, res.body)
      if decode_ok and type(data) == "table" and data.Title then
        game_title = tostring(data.Title or "")
        game_console = tostring(data.ConsoleName or "")
        local raw_achs = data.Achievements or {}
        local num_players = tonumber(data.NumDistinctPlayers) or tonumber(data.NumDistinctPlayersCasual) or 0

        for ach_k, a in pairs(raw_achs) do
          if type(a) == "table" and (a.ID or a.id) then
            local aid = tostring(a.ID or a.id)
            local badge = tostring(a.BadgeName or "00000")
            local pts = tonumber(a.Points) or 0
            local awarded = tonumber(a.NumAwarded or a.NumAwardedHardcore) or 0
            local pct = 0
            if num_players > 0 and awarded > 0 then
              pct = math.min(100, math.max(0, math.floor(((awarded * 10000) / num_players) + 0.5) / 100))
            end

            table.insert(achievements, {
              id = aid,
              name = tostring(a.Title or a.name or ""),
              description = tostring(a.Description or a.description or ""),
              icon = string.format("https://media.retroachievements.org/Badge/%s.png", badge),
              icon_locked = string.format("https://media.retroachievements.org/Badge/%s_lock.png", badge),
              points = pts,
              global_pct = pct,
            })

            local earned = is_hardcore and (a.DateEarnedHardcore or a.DateEarned) or (a.DateEarned or a.DateEarnedHardcore)
            if earned and type(earned) == "string" and #earned > 0 then
              unlocks[aid] = {
                unlocked_time = parse_iso_time(earned) or os.time(),
              }
            end
          end
        end

        table.sort(achievements, function(x, y) return tonumber(x.id) < tonumber(y.id) end)
        note_once("RetroAchievements: using the Web API, one request per game (list and unlocks together)")

        local schema = {
          ra_game_id = gid,
          native_appid = 0,
          title = game_title,
          console = game_console,
          console_id = tonumber(data.ConsoleID) or nil,
          parent_game_id = tonumber(data.ParentGameID) or nil,
          total = #achievements,
          fetched_at = os.time(),
          hardcore = is_hardcore,
          subsets_checked = not (opts and opts.skip_subsets) or nil,
          achievements = achievements,
        }
        if not (opts and opts.skip_subsets) and not schema.parent_game_id then
          local cands = {}
          if opts and type(opts.subset_ids) == "table" and #opts.subset_ids > 0 then
            for _, s in ipairs(opts.subset_ids) do
              local sid = type(s) == "table" and tonumber(s.id) or tonumber(s)
              if sid and sid > 0 then
                cands[#cands + 1] = { game_id = sid, name = type(s) == "table" and s.name or nil, kind = type(s) == "table" and s.kind or "bonus" }
              end
            end
          elseif schema.console_id and schema.console_id > 0 and #game_title > 0 then
            local gl = games_list(schema.console_id)
            cands = M.find_subsets_in_list(gl, game_title, gid)
          end
          if #cands > 0 then
            local results = {}
            for i, cand in ipairs(cands) do
              if i > M.MAX_SUBSETS then break end
              local sub_schema, sub_unlocks = M.fetch_game_data(cand.game_id, u, t, is_hardcore, k, { skip_subsets = true })
              if sub_schema and (not sub_schema.parent_game_id or sub_schema.parent_game_id == gid) then
                results[#results + 1] = {
                  game_id = cand.game_id,
                  name = cand.name or sub_schema.title,
                  kind = cand.kind,
                  schema = sub_schema,
                  unlocks = sub_unlocks,
                }
              end
            end
            if #results > 0 then
              schema, unlocks = M.merge_subsets(schema, unlocks, results)
              note(string.format("game %d: merged %d subset(s) (%d total achievements)", gid, #results, schema.total))
            end
          end
        end
        return schema, unlocks
      end
    end
    logger:warn(string.format("RetroAchievements Web API failed for game %d; trying legacy patch endpoint", gid))
  end

  -- Strategy B: Legacy dorequest.php endpoint (fallback)
  -- One line per session: why a run costs 3 requests per game instead of 1 (measured 2026-11-11: 638 requests for 218 games).
  note_once(#k == 0 and "RetroAchievements: no Web API key saved, so each game costs up to 3 requests (list + 2 unlock modes); a key (Settings > Add service > RetroAchievements) makes it 1"
    or "RetroAchievements: the Web API answered no usable list; falling back to the legacy endpoints (up to 3 requests per game)")
  local patch_url = "https://retroachievements.org/dorequest.php?r=patch&g=" .. tostring(gid)
  if #u > 0 and #t > 0 then
    patch_url = patch_url .. "&u=" .. utils.url_encode(u) .. "&t=" .. utils.url_encode(t)
  end
  local hs = { h_val, 1 - h_val }
  local patch = patch_get(gid)
  -- The list of a set changes rarely: one stored in the last 7 days (this game's other shortcut, or the last refresh) is reused,
  -- so only the unlocks are asked. Pre-groups schemas (subsets_checked ~= true) fetch patch once to discover subsets.
  -- A fetch the user forces (M.refetch_list) skips this.
  if not patch and not M.refetch_list then
    local stored = store.get_schema("ra_" .. tostring(gid))
    local can_reuse = type(stored) == "table" and type(stored.achievements) == "table" and #stored.achievements > 0
      and os.time() - (tonumber(stored.fetched_at) or 0) < 7 * 86400
      and ((opts and opts.skip_subsets) or stored.subsets_checked == true)
    if can_reuse then
      patch = {
        Title = stored.title,
        ConsoleID = stored.console_id,
        Achievements = {},
        __stored = stored.achievements,
        __stored_groups = stored.groups,
        __stored_subset_ids = stored.ra_subset_ids,
      }
      note(string.format("game %d: stored list reused (%d achievements, no patch request)", gid, #stored.achievements))
    end
  end
  local par = nil

  if not patch then
    local p_ok, p_res
    if par and par.patch then
      p_ok, p_res = true, par.patch
    else
      p_ok, p_res = pcall(net.get, patch_url, { source = "retroachievements", user_agent = "RetroArch/1.19.0", headers = RA_HEADERS, timeout = 10 })
    end
    if not p_ok or not p_res or p_res.status ~= 200 or not p_res.body then
      if p_res and p_res.status == 401 then
        logger:warn("RetroAchievements API returned 401 Unauthorized (token invalid/stale)")
        note_login_refused(u, t, "game patch")
      end
      note(string.format("game %d: patch not fetched (%s)", gid, p_ok and p_res and tostring(p_res.status) or "no response"))
      return nil, "cannot fetch game patch"
    end
    local ok_patch, patch_data = pcall(json.decode, p_res.body)
    if not ok_patch or type(patch_data) ~= "table" or not patch_data.Success or not patch_data.PatchData then
      if type(patch_data) == "table" and patch_data.Error then
        logger:warn(string.format("RetroAchievements API error for game %d: %s", gid, tostring(patch_data.Error)))
      end
      return nil, "invalid patch response"
    end
    patch = patch_data.PatchData
    patch_put(gid, patch)
  end

  local raw_achs = patch.Achievements or {}

  if patch.__stored then for _, a in ipairs(patch.__stored) do table.insert(achievements, a) end end
  for _, a in ipairs(raw_achs) do
    table.insert(achievements, {
      id = tostring(a.ID),
      name = tostring(a.Title or ""),
      description = tostring(a.Description or ""),
      icon = a.BadgeURL or string.format("https://media.retroachievements.org/Badge/%s.png", a.BadgeName or "00000"),
      icon_locked = a.BadgeLockedURL or string.format("https://media.retroachievements.org/Badge/%s_lock.png", a.BadgeName or "00000"),
      points = tonumber(a.Points) or 0,
      global_pct = 0,
    })
  end

  if #u > 0 and #t > 0 then
    -- Both modes, unioned: `h=1` lists hardcore unlocks only, so a softcore unlock (RetroArch's default, and the profile
    -- shows it) never came back. Strategy A already counts either date.
    for i, h in ipairs(hs) do
      local u_ok, u_res
      if par and par.unlocks[i] then
        u_ok, u_res = true, par.unlocks[i]
      else
        u_ok, u_res = pcall(net.get, string.format(
          "https://retroachievements.org/dorequest.php?r=unlocks&g=%d&h=%d&u=%s&t=%s", gid, h, utils.url_encode(u), utils.url_encode(t)),
          { source = "retroachievements", headers = { ["User-Agent"] = "RetroArch/1.19.0" }, timeout = 10 })
      end

      if u_ok and u_res and u_res.status == 200 and u_res.body then
        local ok_unl, u_data = pcall(json.decode, u_res.body)
        if ok_unl and type(u_data) == "table" and type(u_data.UserUnlocks) == "table" then
          for _, ach_id in ipairs(u_data.UserUnlocks) do
            local key = tostring(ach_id)
            if not unlocks[key] then unlocks[key] = { unlocked_time = os.time() } end
          end
        end
      elseif u_res and u_res.status == 401 then
        logger:warn("RetroAchievements unlocks returned 401 Unauthorized")
        note_login_refused(u, t, "unlocks")
        break
      end
    end
  end

  local schema = {
    ra_game_id = gid,
    native_appid = 0,
    title = patch.Title or "",
    console_id = tonumber(patch.ConsoleID) or nil,
    total = #achievements,
    fetched_at = os.time(),
    hardcore = is_hardcore,
    subsets_checked = not (opts and opts.skip_subsets) or nil,
    groups = patch.__stored_groups,
    ra_subset_ids = patch.__stored_subset_ids,
    achievements = achievements,
  }
  if not (opts and opts.skip_subsets) then
    local cands = {}
    local known_subsets = (opts and type(opts.subset_ids) == "table" and #opts.subset_ids > 0) and opts.subset_ids
      or (type(patch.__stored_subset_ids) == "table" and #patch.__stored_subset_ids > 0 and patch.__stored_subset_ids)
      or nil
    if known_subsets then
      for _, s in ipairs(known_subsets) do
        local sid = type(s) == "table" and tonumber(s.id) or tonumber(s)
        if sid and sid > 0 then
          cands[#cands + 1] = { game_id = sid, name = type(s) == "table" and s.name or nil, kind = type(s) == "table" and s.kind or "bonus" }
        end
      end
    elseif not patch.__stored and schema.console_id and schema.console_id > 0 and #schema.title > 0 then
      local gl = games_list(schema.console_id)
      cands = M.find_subsets_in_list(gl, schema.title, gid)
    end
    if #cands > 0 then
      local results = {}
      for i, cand in ipairs(cands) do
        if i > M.MAX_SUBSETS then break end
        local sub_schema, sub_unlocks = M.fetch_game_data(cand.game_id, u, t, is_hardcore, k, { skip_subsets = true })
        if sub_schema then
          results[#results + 1] = {
            game_id = cand.game_id,
            name = cand.name or sub_schema.title,
            kind = cand.kind,
            schema = sub_schema,
            unlocks = sub_unlocks,
          }
        end
      end
      if #results > 0 then
        schema, unlocks = M.merge_subsets(schema, unlocks, results)
        note(string.format("game %d: merged %d subset(s) (%d total achievements)", gid, #results, schema.total))
      end
    end
  end

  return schema, unlocks
end

--- Lightweight live-session unlock check using the Web API (API_GetUserRecentAchievements.php).
--- Returns only unlocks earned in the last `minutes` (default 10) for any GameID in `game_ids` (number or set table).
--- When nothing unlocked recently, the server responds with `[]` (2 bytes) instead of a 30-50 KB full game schema.
function M.fetch_recent_unlocks(game_ids, username, api_key, hardcore, minutes)
  local u = tostring(username or "")
  local k = tostring(api_key or "")
  if #k == 0 or #u == 0 then
    local web_cfg = require("web_config")
    local env_creds = web_cfg.get_retroachievements_credentials and web_cfg.get_retroachievements_credentials()
    if #k == 0 and env_creds then k = tostring(env_creds.api_key or env_creds.token or "") end
    if #u == 0 and env_creds then u = tostring(env_creds.username or "") end
  end
  if #k == 0 or #u == 0 then return nil, "missing web api credentials" end

  local want = {}
  if type(game_ids) == "number" then
    want[game_ids] = true
  elseif type(game_ids) == "table" then
    for k_id, v in pairs(game_ids) do
      local n = tonumber(v == true and k_id or v)
      if n and n > 0 then want[n] = true end
    end
  end

  local m = math.max(1, math.min(1440, math.floor(tonumber(minutes) or 10)))
  local url = string.format(
    "https://retroachievements.org/API/API_GetUserRecentAchievements.php?y=%s&u=%s&m=%d",
    utils.url_encode(k), utils.url_encode(u), m
  )
  local ok, res = pcall(net.get, url, {
    source = "retroachievements",
    user_agent = "RetroArch/1.19.0",
    headers = { ["User-Agent"] = "RetroArch/1.19.0", ["Accept"] = "application/json" },
    timeout = 10,
  })
  if not ok or not res or res.status ~= 200 or not res.body then
    return nil, "http " .. tostring(res and res.status or "error")
  end
  local dec_ok, list = pcall(json.decode, res.body)
  if not dec_ok or type(list) ~= "table" then return nil, "invalid json" end

  local function parse_iso(s)
    if type(s) ~= "string" then return nil end
    local yr, mo, da, hr, mn, sc = s:match("^(%d+)-(%d+)-(%d+)%s+(%d+):(%d+):(%d+)")
    if yr then
      return os.time({ year = tonumber(yr), month = tonumber(mo), day = tonumber(da),
        hour = tonumber(hr), min = tonumber(mn), sec = tonumber(sc) })
    end
    return nil
  end

  local unlocks = {}
  for _, item in ipairs(list) do
    if type(item) == "table" then
      local gid = tonumber(item.GameID)
      local aid = item.AchievementID or item.ID
      if gid and want[gid] and aid then
        local key = tostring(aid)
        local ts = parse_iso(item.Date) or os.time()
        if not unlocks[key] then unlocks[key] = { unlocked_time = ts } end
      end
    end
  end
  return unlocks
end

--- Lightweight keyless live-session unlock check (single dorequest.php?r=unlocks call, no patch download).
function M.fetch_unlocks_keyless(game_id, username, token, hardcore)
  local gid = tonumber(game_id) or 0
  local u = tostring(username or "")
  local t = tostring(token or "")
  if gid <= 0 or #u == 0 or #t == 0 then return nil, "missing emulator credentials" end
  local h = (hardcore ~= false) and 1 or 0
  local url = string.format(
    "https://retroachievements.org/dorequest.php?r=unlocks&g=%d&h=%d&u=%s&t=%s",
    gid, h, utils.url_encode(u), utils.url_encode(t)
  )
  local ok, res = pcall(net.get, url, {
    source = "retroachievements",
    user_agent = "RetroArch/1.19.0",
    headers = { ["User-Agent"] = "RetroArch/1.19.0" },
    timeout = 10,
  })
  if not ok or not res or res.status ~= 200 or not res.body then
    return nil, "http " .. tostring(res and res.status or "error")
  end
  local dec_ok, data = pcall(json.decode, res.body)
  if not dec_ok or type(data) ~= "table" or type(data.UserUnlocks) ~= "table" then
    return nil, "invalid unlocks response"
  end
  local unlocks = {}
  local now = os.time()
  for _, ach_id in ipairs(data.UserUnlocks) do
    unlocks[tostring(ach_id)] = { unlocked_time = now }
  end
  return unlocks
end

--- A known game's unlocks, asked again (ADR-0060 amendment): one RetroAchievements profile is played on several devices,
--- so an unlock earned elsewhere must reach this PC when the page opens. Reached only when the stored part is due
--- (fresh_policy: a few minutes for RetroAchievements). One request by the stored GameID: no ROM hash, no title search.
--- The answer is merged into the stored unlocks (an unlock seen here but not yet on the server is kept); a failed
--- request returns what is stored, so the page keeps working offline.
function M.refresh_unlocks(s_appid, st, is_hardcore)
  local entry = require("registry").shortcut(s_appid)
  local creds = M.get_credentials(entry and entry.exe or "")
  local game_id = st.schema.ra_game_id
  local subset_opts = type(st.schema.ra_subset_ids) == "table" and #st.schema.ra_subset_ids > 0
    and { subset_ids = st.schema.ra_subset_ids } or nil
  local ok, schema, unlocks = pcall(M.fetch_game_data, game_id, creds.username, creds.token, is_hardcore, creds.api_key, subset_opts)
  if not ok or type(schema) ~= "table" or (schema.total or 0) == 0 or type(unlocks) ~= "table" then
    return st
  end
  local merged, added = {}, 0
  for id, info in pairs(st.unlocks or {}) do merged[id] = info end
  for id, info in pairs(unlocks) do
    if not merged[id] then
      merged[id] = info
      added = added + 1
    end
  end
  localize_badges(schema)
  store.save_schema_and_sync(s_appid, "ra_" .. tostring(game_id), schema, merged, "retroachievements")
  if added > 0 then
    logger:info(string.format("RetroAchievements: %d unlock(s) for shortcut %d came from the profile (another device or the website)", added, s_appid))
  end
  local final_state = store.get_state(s_appid)
  final_state.schema = schema
  final_state.unlocks = merged
  return final_state
end

--- Main entry point: gets cached or fetches RetroAchievements data for a shortcut
function M.get_or_fetch(shortcut_appid, hardcore)
  local s_appid = tonumber(shortcut_appid) or 0
  if s_appid == 0 then return nil, "invalid shortcut_appid" end
  if s_appid < 0 then s_appid = s_appid + 0x100000000 end
  local is_hardcore = (hardcore ~= false)
  if not M.enabled() then return nil, "RetroAchievements is not a source" end
  if not M.enabled() then return nil, "RetroAchievements is not a source" end

  local function is_legacy_schema(sch)
    if not sch or not sch.achievements or #sch.achievements == 0 then return false end
    for _, a in ipairs(sch.achievements) do
      local pts = tonumber(a.points) or 0
      local pct = tonumber(a.global_pct) or 0
      if pct ~= pts then -- a patch-endpoint set has no global percentage (0) and real points: it is current, not legacy
        return false
      end
    end
    return true
  end

  -- 1. Check existing state in achievements.json
  local st = store.get_state(s_appid)
  if st and st.schema and st.schema.ra_game_id and st.schema.ra_game_id > 0 and st.schema.ra_game_id < 1000000000 then
    local s_title = tostring(st.schema.title or ""):lower()
    if not s_title:find("^unsupported game version") and (st.schema.total or 0) > 0 then
      if not is_legacy_schema(st.schema) and (st.schema.hardcore == nil or st.schema.hardcore == is_hardcore) then
        return M.refresh_unlocks(s_appid, st, is_hardcore)
      end
    end
  end

  -- 2. Resolve shortcut from shortcuts.vdf
  local paths, p_err = steam_paths.resolve()
  if not paths or not paths.shortcuts then
    note("shortcut " .. s_appid .. ": cannot resolve Steam's shortcuts path: " .. tostring(p_err))
    return nil, "cannot resolve steam shortcuts path"
  end

  local list = shortcuts.parse(paths.shortcuts) or {}
  local sc = nil
  for _, entry in ipairs(list) do
    if entry.appid == s_appid then
      sc = entry
      break
    end
  end

  if not sc then
    note("shortcut " .. s_appid .. " not found in shortcuts.vdf")
    return nil, "shortcut not found in shortcuts.vdf"
  end

  -- 3. Read Emulator credentials (using shortcut exe as hint)
  local creds = M.get_credentials(sc.exe)
  note(string.format("shortcut %d (%q): exe=%s launch=%s; credentials: user=%s token=%s api_key=%s via %s",
    s_appid, tostring(sc.name or sc.appname or ""), tostring(sc.exe), tostring(sc.launch_options),
    creds and creds.username and "yes" or "NO", creds and creds.token and "yes" or "NO",
    creds and creds.api_key and "yes" or "NO", tostring(creds and creds.emulator or "none")))

  -- 4. Extract ROM path
  local rom_path = M.extract_rom_path(sc.exe, sc.launch_options)
  if not rom_path then
    note("shortcut " .. s_appid .. ": no ROM path found in the exe or launch options (title matching is not used when a ROM is expected)")
    return nil, "cannot extract rom path from shortcut"
  end

  -- 5. Compute ROM MD5
  local md5, md5_err = M.compute_rom_md5(rom_path)
  note(string.format("shortcut %d: rom=%s md5=%s%s", s_appid, tostring(rom_path), tostring(md5), md5 and "" or (" (" .. tostring(md5_err) .. ")")))

  -- 6. Query GameID from RetroAchievements
  local game_id = nil
  local has_md5 = type(md5) == "string" and #md5 > 0
  -- A miss already on disk was logged when it was found: stay quiet for it on later starts.
  local known_miss = false
  if has_md5 then
    local known, known_id = ra_cache.game_for(md5)
    known_miss = known and not known_id
    local why
    game_id, why = M.get_game_id_by_md5(md5)
    note(string.format("shortcut %d: gameid for md5 %s = %s%s", s_appid, md5, tostring(game_id), game_id and "" or (" (" .. tostring(why) .. ")")))
  end

  local schema, unlocks = nil, nil
  local fetch_failed = false
  if game_id then
    schema, unlocks = M.fetch_game_data(game_id, creds.username, creds.token, is_hardcore, creds.api_key)
    fetch_failed = not schema
    if not schema or (schema.total or 0) == 0 or (schema.title and (schema.title:match("^~[Zz]~") or schema.title:lower():match("cheated rom"))) then
      if schema then
        -- A placeholder set (no achievements, a "~Z~" or cheated entry) is a definite answer: remember the hash as a
        -- miss (ra_cache.MISS_TTL), so later starts skip the set's request. A failed request (no schema) is not stored.
        ra_cache.put_game(md5, nil)
        logger:info(string.format("RetroAchievements: MD5 %s maps to GameID %s (%q) with no achievements; treated as unsupported", tostring(md5), tostring(game_id), schema.title or ""))
      end
      game_id = nil
      schema, unlocks = nil, nil
    end
  end

  if not game_id then
    -- When a ROM file was extracted and hashed, but the hash is not supported by RetroAchievements,
    -- DO NOT fall back to title matching! An unsupported ROM version (e.g. Caravan Event, bad dump, hack)
    -- will never trigger or unlock achievements in RetroArch or other emulators.
    if fetch_failed then
      -- The hash mapped to a game but the set's request failed (throttled, offline): not an unsupported ROM.
      note(string.format("shortcut %d: set download failed for a hash RetroAchievements knows (retry later)", s_appid))
      return nil, "cannot fetch game data"
    end
    if has_md5 then
      if not known_miss then logger:info(string.format("RetroAchievements: ROM MD5 %s is not supported by RetroAchievements for shortcut %s (%s); skipping automatic achievement attachment", tostring(md5), tostring(s_appid), tostring(sc.name or sc.appname or ""))) end
      return nil, "unsupported rom hash"
    end

    -- Without a hash there is no set either: a title match would attach achievements that can never
    -- unlock, so title matching is never used for RetroAchievements (same rule as Detect's proposals).
    note("shortcut " .. s_appid .. ": no ROM hash available; no RetroAchievements set attached")
    return nil, "cannot verify the ROM hash"
  end

  if not schema or (schema.total or 0) == 0 then
    note("shortcut " .. s_appid .. ": GameID " .. tostring(game_id) .. " gave no achievements (see the request lines above)")
    return nil, "cannot fetch game data"
  end

  -- 8. Save schema & unlocks in achievements_store (atomic sync, ADR-0056)
  local schema_key = "ra_" .. tostring(game_id)
  -- A refetch never drops an unlock already stored (the profile answer can lack one: another mode, a failed request).
  local prior = store.get_state(s_appid)
  if prior and type(prior.unlocks) == "table" and prior.schema_appid == schema_key then
    for id, info in pairs(prior.unlocks) do
      if not unlocks[id] then unlocks[id] = info end
    end
  end
  localize_badges(schema)
  store.save_schema_and_sync(s_appid, schema_key, schema, unlocks, "retroachievements")

  local final_state = store.get_state(s_appid)
  final_state.schema = schema
  final_state.unlocks = unlocks

  logger:info(string.format(
    "RetroAchievements: loaded '%s' (GameID %d, %s) via %s for shortcut %d: %d achievements, %d unlocked",
    schema.title, game_id, is_hardcore and "hardcore" or "softcore", creds.emulator or "public", s_appid, schema.total, count_keys(unlocks)
  ))

  return final_state
end

--- Returns detection and authentication status for all supported retro emulators
function M.get_emulator_status()
  local list = {}
  local plat = require("platform")
  local is_win = M.deps.is_windows ~= nil and M.deps.is_windows() or plat.is_windows()
  local getenv = M.deps.getenv or plat.getenv
  local read_file = M.deps.read_file or utils.read_file
  local appdata = (getenv("APPDATA") or ""):gsub("\\", "/"):gsub("/+$", "")
  local localappdata = (getenv("LOCALAPPDATA") or ""):gsub("\\", "/"):gsub("/+$", "")
  local userprofile = (getenv("USERPROFILE") or ""):gsub("\\", "/"):gsub("/+$", "")

  local emu_dirs = M.emulator_dirs()

  --- Linux: the first of `rels` under any user root (any case, XDG, Flatpak), so an emulator is "detected" by its settings or
  --- data folder (the Windows spellings above are exact and never match there). Nothing on Windows.
  local function linux_find(rels)
    if is_win then return nil end
    return plat.locate(rels, path_exists)[1]
  end

  -- 1. RetroArch
  local ok_els, els = pcall(require, "emu_log_setup")
  local function log_info(name, dir)
    if not (ok_els and els and els.state) then return nil, nil end
    local st = els.state(name, dir)
    return st, els.hint and els.hint(name, st) or nil
  end
  local ra_dir = emu_dirs["retroarch"]
  local ra_conf = M.get_retroarch_config(ra_dir)
  local ra_detected = (ra_conf ~= nil)
    or (ra_dir and has_emu_marker("retroarch", ra_dir))
    or (#appdata > 0 and file_exists(appdata .. "/RetroArch/retroarch.exe"))
    or (#localappdata > 0 and file_exists(localappdata .. "/RetroArch/retroarch.exe"))
    or false
  local ra_auth = (ra_conf and ra_conf.username and #ra_conf.username > 0 and ra_conf.token and #ra_conf.token > 0) or false
  local ra_ls, ra_lh = nil, nil
  if ra_detected then ra_ls, ra_lh = log_info("retroarch", ra_dir or (ra_conf and ra_conf.base_dir)) end
  table.insert(list, {
    name = "RetroArch",
    detected = ra_detected,
    path = ra_conf and ra_conf.cfg_path or (ra_dir),
    username = ra_conf and ra_conf.username or nil,
    authenticated = ra_auth,
    log_state = ra_ls,
    log_hint = ra_lh,
    -- Shown in the emulator list: why a RetroArch that is there reads "not signed in" on this OS.
    note = (ra_conf and not ra_auth and ra_conf.keychain_present and not is_win)
      and "Its login is in RetroArch's encrypted keychain, which this plugin can open on Windows only. Add your RetroAchievements key under Add source." or nil,
  })

  -- 2. DuckStation
  local duck_paths = present(
    emu_dirs["duckstation"] and (emu_dirs["duckstation"] .. "/settings.ini"),
    #userprofile > 0 and (userprofile .. "/Documents/DuckStation/settings.ini"),
    #userprofile > 0 and (userprofile .. "/OneDrive/Documents/DuckStation/settings.ini"),
    #appdata > 0 and (appdata .. "/DuckStation/settings.ini"),
    #localappdata > 0 and (localappdata .. "/DuckStation/settings.ini"),
    linux_find({ "DuckStation/settings.ini" })
  )
  local duck_found, duck_user, duck_auth, duck_p = false, nil, false, nil
  for _, p in ipairs(duck_paths) do
    if p and file_exists(p) then
      duck_found = true
      duck_p = p
      local text = read_file(p)
      if text then
        local ini = M.parse_ini(text)
        local cheevos = ini["cheevos"] or ini["achievements"]
        if cheevos and cheevos["username"] then
          duck_user = cheevos["username"]
          duck_auth = (cheevos["token"] or cheevos["usertoken"]) ~= nil
        end
      end
      break
    end
  end
  table.insert(list, {
    name = "DuckStation",
    detected = duck_found or (emu_dirs["duckstation"] and has_emu_marker("duckstation", emu_dirs["duckstation"])) or false,
    path = duck_p or (emu_dirs["duckstation"]),
    username = duck_user,
    authenticated = duck_auth,
  })

  -- 3. PCSX2
  local pcsx2_paths = present(
    emu_dirs["pcsx2"] and (emu_dirs["pcsx2"] .. "/inis/PCSX2.ini"),
    #userprofile > 0 and (userprofile .. "/Documents/PCSX2/inis/PCSX2.ini"),
    #userprofile > 0 and (userprofile .. "/OneDrive/Documents/PCSX2/inis/PCSX2.ini"),
    #appdata > 0 and (appdata .. "/PCSX2/inis/PCSX2.ini"),
    #localappdata > 0 and (localappdata .. "/PCSX2/inis/PCSX2.ini"),
    linux_find({ "PCSX2/inis/PCSX2.ini" })
  )
  local pcsx2_found, pcsx2_user, pcsx2_auth, pcsx2_p = false, nil, false, nil
  for _, p in ipairs(pcsx2_paths) do
    if p and file_exists(p) then
      pcsx2_found = true
      pcsx2_p = p
      local text = read_file(p)
      if text then
        local ini = M.parse_ini(text)
        local cheevos = ini["achievements"]
        if cheevos and cheevos["username"] then
          pcsx2_user = cheevos["username"]
          pcsx2_auth = cheevos["token"] ~= nil
        end
      end
      break
    end
  end
  table.insert(list, {
    name = "PCSX2",
    detected = pcsx2_found or (emu_dirs["pcsx2"] and has_emu_marker("pcsx2", emu_dirs["pcsx2"])) or false,
    path = pcsx2_p or (emu_dirs["pcsx2"]),
    username = pcsx2_user,
    authenticated = pcsx2_auth,
  })

  -- 4. Dolphin / Primehack
  local dol_paths = present(
    emu_dirs["dolphin"] and (emu_dirs["dolphin"] .. "/User/Config/RetroAchievements.ini"),
    emu_dirs["dolphin"] and (emu_dirs["dolphin"] .. "/User/Config/Dolphin.ini"),
    emu_dirs["primehack"] and (emu_dirs["primehack"] .. "/User/Config/RetroAchievements.ini"),
    emu_dirs["primehack"] and (emu_dirs["primehack"] .. "/User/Config/Dolphin.ini"),
    #appdata > 0 and (appdata .. "/Dolphin Emulator/Config/RetroAchievements.ini"),
    #userprofile > 0 and (userprofile .. "/Documents/Dolphin Emulator/Config/RetroAchievements.ini"),
    #userprofile > 0 and (userprofile .. "/OneDrive/Documents/Dolphin Emulator/Config/RetroAchievements.ini"),
    linux_find({ "Dolphin Emulator/Config/RetroAchievements.ini", "Dolphin Emulator/Config/Dolphin.ini", "dolphin-emu/RetroAchievements.ini", "dolphin-emu/Dolphin.ini" })
  )
  local dol_found, dol_user, dol_auth, dol_p = false, nil, false, nil
  for _, p in ipairs(dol_paths) do
    if p and file_exists(p) then
      dol_found = true
      dol_p = p
      local text = read_file(p)
      if text then
        local ini = M.parse_ini(text)
        local cheevos = ini["achievements"]
        if cheevos and cheevos["username"] then
          dol_user = cheevos["username"]
          dol_auth = cheevos["token"] ~= nil
        end
      end
      break
    end
  end
  local dol_detected = dol_found
    or (emu_dirs["dolphin"] and has_emu_marker("dolphin", emu_dirs["dolphin"]))
    or (emu_dirs["primehack"] and has_emu_marker("primehack", emu_dirs["primehack"]))
    or false
  local dol_ls, dol_lh = nil, nil
  if dol_detected then dol_ls, dol_lh = log_info("dolphin", emu_dirs["dolphin"] or emu_dirs["primehack"]) end
  table.insert(list, {
    name = "Dolphin / Primehack",
    detected = dol_detected,
    path = dol_p or (emu_dirs["dolphin"] or emu_dirs["primehack"]),
    username = dol_user,
    authenticated = dol_auth,
    log_state = dol_ls,
    log_hint = dol_lh,
  })

  -- 5. PPSSPP
  local ppsspp_paths = (ok_els and els and els.settings_paths)
    and els.settings_paths("ppsspp", emu_dirs["ppsspp"])
    or present(
      emu_dirs["ppsspp"] and (emu_dirs["ppsspp"] .. "/memstick/PSP/SYSTEM/ppsspp.ini"),
      #appdata > 0 and (appdata .. "/PPSSPP/PSP/SYSTEM/ppsspp.ini"),
      linux_find({ "PPSSPP/PSP/SYSTEM/ppsspp.ini" })
    )
  local ppsspp_found, ppsspp_user, ppsspp_auth, ppsspp_p = false, nil, false, nil
  for _, p in ipairs(ppsspp_paths) do
    if p and file_exists(p) then
      ppsspp_found = true
      ppsspp_p = p
      local text = read_file(p)
      if text then
        local ini = M.parse_ini(text)
        local cheevos = ini["achievements"]
        if cheevos and (cheevos["achievementsusername"] or cheevos["username"]) then
          ppsspp_user = cheevos["achievementsusername"] or cheevos["username"]
          ppsspp_auth = (cheevos["achievementsusertoken"] or cheevos["token"]) ~= nil
        end
      end
      break
    end
  end
  local ppsspp_detected = ppsspp_found or (emu_dirs["ppsspp"] and has_emu_marker("ppsspp", emu_dirs["ppsspp"])) or false
  local ppsspp_ls, ppsspp_lh = nil, nil
  if ppsspp_detected then ppsspp_ls, ppsspp_lh = log_info("ppsspp", emu_dirs["ppsspp"]) end
  table.insert(list, {
    name = "PPSSPP",
    detected = ppsspp_detected,
    path = ppsspp_p or (emu_dirs["ppsspp"]),
    username = ppsspp_user,
    authenticated = ppsspp_auth,
    log_state = ppsspp_ls,
    log_hint = ppsspp_lh,
  })

  -- 5b. Flycast (only shown when a shortcut runs Flycast)
  if emu_dirs["flycast"] then
    local fly_ls, fly_lh = log_info("flycast", emu_dirs["flycast"])
    table.insert(list, {
      name = "Flycast",
      detected = true,
      path = emu_dirs["flycast"],
      username = nil,
      authenticated = false,
      log_state = fly_ls,
      log_hint = fly_lh,
    })
  end

  -- 6. RPCS3 (PS3)
  local rpcs3_paths = present(
    emu_dirs["rpcs3"] and (emu_dirs["rpcs3"] .. "/dev_hdd0/home/00000001/trophy"),
    #appdata > 0 and (appdata .. "/rpcs3/dev_hdd0/home/00000001/trophy"),
    emu_dirs["rpcs3"] and (emu_dirs["rpcs3"] .. "/rpcs3.exe"),
    emu_dirs["rpcs3"] and (emu_dirs["rpcs3"] .. "/rpcs3"),
    #appdata > 0 and (appdata .. "/rpcs3/rpcs3.exe"),
    #appdata > 0 and (appdata .. "/rpcs3/config.yml"),
    linux_find({ "rpcs3/dev_hdd0/home/00000001/trophy", "rpcs3/config.yml" })
  )
  local rpcs3_found, rpcs3_p = false, nil
  for _, p in ipairs(rpcs3_paths) do
    if p and path_exists(p) then
      rpcs3_found = true
      rpcs3_p = p
      break
    end
  end
  table.insert(list, {
    name = "RPCS3 (PS3)",
    detected = rpcs3_found,
    path = rpcs3_p or (emu_dirs["rpcs3"]),
    username = rpcs3_found and "Local Trophy DB" or nil,
    authenticated = rpcs3_found,
  })

  -- 7. shadPS4 (PS4)
  local shad_paths = present(
    emu_dirs["shadps4"] and (emu_dirs["shadps4"] .. "/user/trophy"),
    emu_dirs["shadps4"] and (emu_dirs["shadps4"] .. "/home/1000/trophy"),
    emu_dirs["shadps4"] and (emu_dirs["shadps4"] .. "/trophy"),
    emu_dirs["shadps4"] and (emu_dirs["shadps4"] .. "/user/config.toml"),
    emu_dirs["shadps4"] and (emu_dirs["shadps4"] .. "/config.toml"),
    #appdata > 0 and (appdata .. "/shadPS4/user/trophy"),
    #appdata > 0 and (appdata .. "/shadPS4/home/1000/trophy"),
    #appdata > 0 and (appdata .. "/shadPS4/trophy"),
    #appdata > 0 and (appdata .. "/shadPS4/config.toml"),
    #appdata > 0 and (appdata .. "/shadPS4/user/config.toml"),
    #localappdata > 0 and (localappdata .. "/shadPS4/user/trophy"),
    #localappdata > 0 and (localappdata .. "/shadPS4/trophy"),
    #localappdata > 0 and (localappdata .. "/shadPS4/config.toml"),
    emu_dirs["shadps4"] and (emu_dirs["shadps4"] .. "/shadps4.exe"),
    emu_dirs["shadps4"] and (emu_dirs["shadps4"] .. "/shadPS4.exe"),
    emu_dirs["shadps4"] and (emu_dirs["shadps4"] .. "/shadps4"),
    #appdata > 0 and (appdata .. "/shadPS4/shadps4.exe"),
    #localappdata > 0 and (localappdata .. "/shadPS4/shadps4.exe"),
    linux_find({ "shadPS4/user/trophy", "shadPS4/home/1000/trophy", "shadPS4/trophy", "shadPS4/user/config.toml", "shadPS4/config.toml" })
  )
  local shad_found, shad_p = false, nil
  for _, p in ipairs(shad_paths) do
    if p and path_exists(p) then
      shad_found = true
      shad_p = p
      break
    end
  end
  table.insert(list, {
    name = "shadPS4 (PS4)",
    detected = shad_found,
    path = shad_p or (emu_dirs["shadps4"]),
    username = shad_found and "Local Trophy DB" or nil,
    authenticated = shad_found,
  })

  -- Sensor: one concise line with booleans only (no paths, names or keys).
  local summary = {}
  local found_count = 0
  for _, e in ipairs(list) do
    if e.detected then found_count = found_count + 1 end
    summary[#summary + 1] = string.format("%s=%s", e.name:lower():gsub("%s+.*", ""), e.detected and "yes" or "no")
  end
  note_once(string.format("emulator status: detected=%d/%d (%s, os=%s)", found_count, #list, table.concat(summary, " "), plat.os_name()))

  -- Check .env fallback
  local web_cfg = require("web_config")
  local env_creds = web_cfg.get_retroachievements_credentials and web_cfg.get_retroachievements_credentials()
  local env_fallback = (env_creds and env_creds.token ~= nil and #env_creds.token > 0) or false
  local env_username = env_creds and env_creds.username or nil

  return {
    emulators = list,
    env_fallback = env_fallback,
    env_username = env_username,
  }
end

--- Is the user + Web API key pair accepted? API_GetUserProfile with the saved account. Returns ok, message.
---@return boolean ok
---@return string message
function M.check()
  local creds = require("web_config").get_retroachievements_credentials()
  if not creds or not creds.api_key then return false, "No RetroAchievements Web API key is saved." end
  if not creds.username then return false, "No RetroAchievements username is saved." end
  local url = string.format("https://retroachievements.org/API/API_GetUserProfile.php?y=%s&u=%s",
    utils.url_encode(creds.api_key), utils.url_encode(creds.username))
  local res, err = net.get(url, { source = "retroachievements", user_agent = "steam-cartridges/1.0",
    headers = { ["Accept"] = "application/json" }, timeout = 15 })
  if not res then return false, "RetroAchievements could not be reached (" .. tostring(err) .. ")." end
  if res.status == 200 then
    local ok, data = pcall(json.decode, res.body or "")
    if ok and type(data) == "table" and (data.User or data.ULID or data.TotalPoints) then
      return true, "RetroAchievements accepted the account (" .. tostring(data.User or creds.username) .. ")."
    end
    return false, "RetroAchievements answered, but not with a profile: check the username."
  end
  if res.status == 401 or res.status == 403 then return false, "RetroAchievements refused the Web API key (HTTP " .. tostring(res.status) .. ")." end
  if res.status == 404 then return false, "RetroAchievements does not know that username." end
  return false, "RetroAchievements answered HTTP " .. tostring(res.status) .. "."
end

return M
