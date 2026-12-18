--- The Windows registry read in-process, through advapi32 (LuaJIT FFI): no `cmd.exe` + `reg.exe` per read.
--- Mohamed Hany's log (0.8.7-beta, 2026-12-18): the three `reg query ... /s` of one Uninstall read took 6-8 s every scan, once
--- 16.5 s for a cut-off list (35 of 217 keys), all of it on the backend's single thread; a read here takes milliseconds.
--- Callers (uninstall_entries, reg_read) try this first and fall back to `reg query` when it is not available.
---
--- `M.tree(root)` returns what `reg query "<root>" /s` prints, as the same text (`M.format`), so the callers' parsers stay the
--- only parsers. Strings come out as UTF-8 (reg.exe printed the console code page). The 64-bit view is read (KEY_WOW64_64KEY),
--- as the 64-bit reg.exe does; a WOW6432Node path still names the 32-bit view.
-- Guardrail 23: Windows only (registry). Off Windows, or without FFI / advapi32, `available()` is false and nothing is read.

local M = {}

M.deps = {
  is_windows = nil, -- boolean ; nil = platform.is_windows()
}

local MAX_KEYS = 20000      -- a bound, not a budget: the Uninstall views of a busy PC hold a few hundred keys
local MAX_DEPTH = 12

local ffi_ok, ffi = pcall(require, "ffi")
local advapi, k32, loaded, load_err = nil, nil, false, nil

local function load()
  if loaded then return advapi ~= nil end
  loaded = true
  if not ffi_ok or not ffi or ffi.os ~= "Windows" then load_err = "no-ffi"; return false end
  if not _G.__STEAM_CARTRIDGES_WINREG_CDEF then
    local ok, err = pcall(ffi.cdef, [[
      long RegOpenKeyExW(void* hKey, const uint16_t* lpSubKey, unsigned long ulOptions, unsigned long samDesired, void** phkResult);
      long RegCloseKey(void* hKey);
      long RegQueryInfoKeyW(void* hKey, uint16_t* lpClass, unsigned long* lpcchClass, unsigned long* lpReserved,
        unsigned long* lpcSubKeys, unsigned long* lpcbMaxSubKeyLen, unsigned long* lpcbMaxClassLen, unsigned long* lpcValues,
        unsigned long* lpcbMaxValueNameLen, unsigned long* lpcbMaxValueLen, unsigned long* lpcbSecurityDescriptor, void* lpftLastWriteTime);
      long RegEnumKeyExW(void* hKey, unsigned long dwIndex, uint16_t* lpName, unsigned long* lpcchName, unsigned long* lpReserved,
        uint16_t* lpClass, unsigned long* lpcchClass, void* lpftLastWriteTime);
      long RegEnumValueW(void* hKey, unsigned long dwIndex, uint16_t* lpValueName, unsigned long* lpcchValueName,
        unsigned long* lpReserved, unsigned long* lpType, uint8_t* lpData, unsigned long* lpcbData);
      int MultiByteToWideChar(unsigned int CodePage, unsigned long dwFlags, const char* lpMultiByteStr, int cbMultiByte,
        uint16_t* lpWideCharStr, int cchWideChar);
      int WideCharToMultiByte(unsigned int CodePage, unsigned long dwFlags, const uint16_t* lpWideCharStr, int cchWideChar,
        char* lpMultiByteStr, int cbMultiByte, const char* lpDefaultChar, int* lpUsedDefaultChar);
    ]])
    if not ok then load_err = "cdef"; return false, err end
    _G.__STEAM_CARTRIDGES_WINREG_CDEF = true
  end
  local ok_a, a = pcall(ffi.load, "advapi32")
  local ok_k, k = pcall(ffi.load, "kernel32")
  if not ok_a or not ok_k then load_err = "no-advapi32"; return false end
  advapi, k32 = a, k
  return true
end

local function windows()
  if M.deps.is_windows ~= nil then return M.deps.is_windows end
  local ok, p = pcall(require, "platform")
  return ok and p.is_windows() == true
end

--- Whether this reader can run here (Windows, FFI, advapi32). The reason when not: "not-windows", "no-ffi", "cdef", "no-advapi32".
function M.available()
  if not windows() then return false, "not-windows" end
  if load() then return true end
  return false, load_err
end

local CP_UTF8 = 65001
local KEY_READ = 0x20019
local KEY_WOW64_64KEY = 0x0100
local ERROR_SUCCESS, ERROR_NO_MORE_ITEMS, ERROR_MORE_DATA = 0, 259, 234
local REG_SZ, REG_EXPAND_SZ, REG_BINARY, REG_DWORD, REG_MULTI_SZ, REG_QWORD = 1, 2, 3, 4, 7, 11
local TYPE_NAMES = { [0] = "REG_NONE", "REG_SZ", "REG_EXPAND_SZ", "REG_BINARY", "REG_DWORD", "REG_DWORD_BIG_ENDIAN",
  "REG_LINK", "REG_MULTI_SZ", "REG_RESOURCE_LIST", "REG_FULL_RESOURCE_DESCRIPTOR", "REG_RESOURCE_REQUIREMENTS_LIST", "REG_QWORD" }

-- Predefined keys are sign-extended 32-bit values ((HKEY)(ULONG_PTR)(LONG)0x8000000x).
local HIVES = {
  hkey_current_user = -2147483647, hkcu = -2147483647,   -- 0x80000001
  hkey_local_machine = -2147483646, hklm = -2147483646,  -- 0x80000002
}
local LONG_NAMES = { [-2147483647] = "HKEY_CURRENT_USER", [-2147483646] = "HKEY_LOCAL_MACHINE" }

local function to_w(s)
  s = tostring(s or "")
  local n = k32.MultiByteToWideChar(CP_UTF8, 0, s, #s, nil, 0)
  local buf = ffi.new("uint16_t[?]", n + 1)
  if n > 0 then k32.MultiByteToWideChar(CP_UTF8, 0, s, #s, buf, n) end
  buf[n] = 0
  return buf
end

local function from_w(buf, len)
  if len <= 0 then return "" end
  local n = k32.WideCharToMultiByte(CP_UTF8, 0, buf, len, nil, 0, nil, nil)
  if n <= 0 then return "" end
  local out = ffi.new("char[?]", n)
  k32.WideCharToMultiByte(CP_UTF8, 0, buf, len, out, n, nil, nil)
  return ffi.string(out, n)
end

--- One value's data as reg.exe prints it (strings as text, numbers as 0x.., binary as hex, a multi-string's parts joined by \0).
local function data_text(kind, data, size)
  if kind == REG_SZ or kind == REG_EXPAND_SZ or kind == REG_MULTI_SZ then
    local w = ffi.cast("uint16_t*", data)
    local len = math.floor(size / 2)
    while len > 0 and w[len - 1] == 0 do len = len - 1 end
    local s = from_w(w, len)
    if kind == REG_MULTI_SZ then s = s:gsub("%z", "\\0") end
    return s
  elseif kind == REG_DWORD and size >= 4 then
    return string.format("0x%x", ffi.cast("uint32_t*", data)[0])
  elseif kind == REG_QWORD and size >= 8 then
    local p = ffi.cast("uint32_t*", data)
    if p[1] == 0 then return string.format("0x%x", p[0]) end
    return string.format("0x%x%08x", p[1], p[0])
  end
  local hex = {}
  for i = 0, size - 1 do hex[#hex + 1] = string.format("%02X", data[i]) end
  return table.concat(hex)
end

local function read_values(h, max_name, max_data)
  local values = {}
  local name = ffi.new("uint16_t[?]", max_name + 2)
  local data = ffi.new("uint8_t[?]", max_data + 2)
  local name_len, kind, size = ffi.new("unsigned long[1]"), ffi.new("unsigned long[1]"), ffi.new("unsigned long[1]")
  local i = 0
  while true do
    name_len[0], size[0] = max_name + 1, max_data + 1
    local rc = advapi.RegEnumValueW(h, i, name, name_len, nil, kind, data, size)
    if rc == ERROR_NO_MORE_ITEMS then break end
    if rc == ERROR_SUCCESS then
      local n = from_w(name, tonumber(name_len[0]))
      local k = tonumber(kind[0])
      values[#values + 1] = { name = n == "" and "(Default)" or n, type = TYPE_NAMES[k] or "REG_NONE",
        data = data_text(k, data, tonumber(size[0])) }
    elseif rc ~= ERROR_MORE_DATA then
      break
    end
    i = i + 1
  end
  return values
end

local function info(h)
  local subs, max_sub = ffi.new("unsigned long[1]"), ffi.new("unsigned long[1]")
  local vals, max_vname, max_vdata = ffi.new("unsigned long[1]"), ffi.new("unsigned long[1]"), ffi.new("unsigned long[1]")
  local rc = advapi.RegQueryInfoKeyW(h, nil, nil, nil, subs, max_sub, nil, vals, max_vname, max_vdata, nil, nil)
  if rc ~= ERROR_SUCCESS then return nil end
  return { subs = tonumber(subs[0]), max_sub = tonumber(max_sub[0]), vals = tonumber(vals[0]),
    max_vname = tonumber(max_vname[0]), max_vdata = tonumber(max_vdata[0]) }
end

--- `root` ("HKLM\..." / "HKCU\..." / "HKEY_LOCAL_MACHINE\...") and every key under it: { { path, values = { { name, type, data } } } }
--- in reg.exe's order (a key, then its subkeys depth first), or nil and why ("unavailable", "bad-root", "not-found").
function M.tree(root)
  if not M.available() then return nil, "unavailable" end
  local hive_name, rest = tostring(root or ""):match("^([^\\]+)\\?(.*)$") -- os-ok: registry paths use backslashes
  local hive = hive_name and HIVES[hive_name:lower()]
  if not hive then return nil, "bad-root" end
  local top = ffi.cast("void*", ffi.cast("intptr_t", hive))
  local out, count = {}, 0
  local phk = ffi.new("void*[1]")

  local function walk(parent, sub, path, depth)
    if count >= MAX_KEYS or depth > MAX_DEPTH then return end
    if advapi.RegOpenKeyExW(parent, to_w(sub), 0, KEY_READ + KEY_WOW64_64KEY, phk) ~= ERROR_SUCCESS then
      return depth == 0 and "not-found" or nil
    end
    local h = phk[0]
    local ok, err = pcall(function()
      local inf = info(h) or { subs = 0, max_sub = 0, vals = 0, max_vname = 0, max_vdata = 0 }
      count = count + 1
      out[#out + 1] = { path = path, values = inf.vals > 0 and read_values(h, inf.max_vname, inf.max_vdata) or {} }
      if inf.subs > 0 then
        local name = ffi.new("uint16_t[?]", inf.max_sub + 2)
        local len = ffi.new("unsigned long[1]")
        local names = {}
        for i = 0, inf.subs - 1 do
          len[0] = inf.max_sub + 1
          if advapi.RegEnumKeyExW(h, i, name, len, nil, nil, nil, nil) == ERROR_SUCCESS then
            names[#names + 1] = from_w(name, tonumber(len[0]))
          end
        end
        for _, n in ipairs(names) do walk(h, n, path .. "\\" .. n, depth + 1) end -- a registry path, not a file: os-ok
      end
    end)
    advapi.RegCloseKey(h)
    if not ok then error(err) end
  end

  local long = LONG_NAMES[hive]
  local ok, res = pcall(walk, top, rest, rest ~= "" and (long .. "\\" .. rest) or long, 0) -- a registry path: os-ok
  if not ok then return nil, "error" end
  if res == "not-found" then return nil, "not-found" end
  return out
end

--- A tree as `reg query /s` prints it (pure): a blank line, the key, one "    name    REG_X    data" line per value.
function M.format(tree)
  local lines = {}
  for _, k in ipairs(tree or {}) do
    lines[#lines + 1] = ""
    lines[#lines + 1] = k.path
    for _, v in ipairs(k.values or {}) do
      lines[#lines + 1] = "    " .. v.name .. "    " .. v.type .. "    " .. v.data
    end
  end
  lines[#lines + 1] = ""
  return table.concat(lines, "\r\n")
end

--- `reg query "<root>" /s`'s text, read in-process: text, or nil and why (see M.tree).
function M.query_text(root)
  local t, why = M.tree(root)
  if not t then return nil, why end
  return M.format(t)
end

return M
