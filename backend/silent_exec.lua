-- Guardrail 23: the exec helper (listed in test_portability's EXEC_HELPERS); its os-ok lines are the Windows-only kernel32 branch (temp file, cmd.exe redirect), io.popen elsewhere.
--- Silent process execution helper for Windows GUI environments.
--- Uses Win32 CreateProcessA with CREATE_NO_WINDOW (0x08000000) to ensure
--- NO black console / cmd window pops up on the screen during background tasks.

local ffi = require("ffi")

if not _G.__SILENT_EXEC_CDEF_LOADED then
  ffi.cdef[[
typedef struct _SECURITY_ATTRIBUTES {
  unsigned long  nLength;
  void* lpSecurityDescriptor;
  int   bInheritHandle;
} SECURITY_ATTRIBUTES, *LPSECURITY_ATTRIBUTES;

typedef struct _STARTUPINFOA {
  unsigned long  cb;
  char* lpReserved;
  char* lpDesktop;
  char* lpTitle;
  unsigned long  dwX;
  unsigned long  dwY;
  unsigned long  dwXSize;
  unsigned long  dwYSize;
  unsigned long  dwXCountChars;
  unsigned long  dwYCountChars;
  unsigned long  dwFillAttribute;
  unsigned long  dwFlags;
  unsigned short wShowWindow;
  unsigned short cbReserved2;
  unsigned char* lpReserved2;
  void* hStdInput;
  void* hStdOutput;
  void* hStdError;
} STARTUPINFOA, *LPSTARTUPINFOA;

typedef struct _PROCESS_INFORMATION {
  void* hProcess;
  void* hThread;
  unsigned long  dwProcessId;
  unsigned long  dwThreadId;
} PROCESS_INFORMATION, *PPROCESS_INFORMATION, *LPPROCESS_INFORMATION;

int CreateProcessA(
  const char* lpApplicationName,
  char* lpCommandLine,
  LPSECURITY_ATTRIBUTES lpProcessAttributes,
  LPSECURITY_ATTRIBUTES lpThreadAttributes,
  int bInheritHandles,
  unsigned long dwCreationFlags,
  void* lpEnvironment,
  const char* lpCurrentDirectory,
  LPSTARTUPINFOA lpStartupInfo,
  LPPROCESS_INFORMATION lpProcessInformation
);

unsigned long WaitForSingleObject(void* hHandle, unsigned long dwMilliseconds);
int CloseHandle(void* hObject);
  ]]
  _G.__SILENT_EXEC_CDEF_LOADED = true
end

local M = {}

local kernel32 = nil
pcall(function()
  kernel32 = ffi.load("kernel32")
end)

local CREATE_NO_WINDOW = 0x08000000

--- Runs a command completely silently (no console window) and captures output into a temp file
---@param cmd string Command string (e.g. node "path/to/script.js" "arg")
---@param wait_ms? number How long to wait for it (default 5000)
---@return string|nil output Output text from stdout/stderr, or nil on failure
---@return string|nil error Error message if failed
function M.run(cmd, wait_ms)
  if not kernel32 then
    local pipe = io.popen(cmd)
    if not pipe then return nil, "failed to spawn" end
    local out = pipe:read("*a")
    pipe:close()
    return out
  end

  local temp_dir = os.getenv("TEMP") or os.getenv("TMP") or "." -- os-ok
  local outfile = temp_dir .. "\\ra_hash_" .. tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999)) .. ".tmp" -- os-ok
  local full_cmd = string.format('cmd.exe /c %s > "%s" 2>&1', cmd, outfile) -- os-ok

  local si = ffi.new("STARTUPINFOA")
  si.cb = ffi.sizeof("STARTUPINFOA")
  local pi = ffi.new("PROCESS_INFORMATION")

  local cmd_buf = ffi.new("char[?]", #full_cmd + 1)
  ffi.copy(cmd_buf, full_cmd)

  local ok = 0
  local spawn_err = nil
  pcall(function()
    ok = kernel32.CreateProcessA(
      nil,
      cmd_buf,
      nil,
      nil,
      0,
      CREATE_NO_WINDOW,
      nil,
      nil,
      si,
      pi
    )
  end)

  if ok == 0 then
    -- No io.popen here: it would be refused for the same reason, and when it is not, its read has no time limit and holds
    -- the whole backend (one call at a time) for as long as the program runs.
    return nil, "CreateProcess refused"
  end

  -- Wait up to 5 seconds (or `wait_ms`)
  local waited = kernel32.WaitForSingleObject(pi.hProcess, tonumber(wait_ms) or 5000)
  kernel32.CloseHandle(pi.hProcess)
  kernel32.CloseHandle(pi.hThread)

  local f = io.open(outfile, "r")
  if not f then
    return nil, "cannot read output file"
  end
  local output = f:read("*a")
  f:close()
  os.remove(outfile)

  -- WAIT_TIMEOUT: the program is still running, so `output` is only what it wrote so far. Callers that only read the first value
  -- keep the old behaviour; a reader that must not use half a list checks the second (Mohamed Hany's log: 35 of 217 keys).
  if tonumber(waited) == 0x102 then return output, "timeout" end
  return output
end

--- Starts a program and does not wait for it (Install opening a store page or a launcher). The command line goes to
--- CreateProcess as it is: no cmd.exe, so quotes around the program and its arguments mean what they say (the cmd.exe /c form of
--- `run` mangled `"explorer.exe" "<uri>"`, found 2026-11-19: Install did nothing). true, or nil and why. Windows only.
---@param cmdline string  e.g. "C:\Windows\explorer.exe" "ms-windows-store://pdp/?PFN=..."
function M.spawn(cmdline)
  if not kernel32 then return nil, "not on this OS" end
  local buf = ffi.new("char[?]", #cmdline + 1)
  ffi.copy(buf, cmdline)
  local si = ffi.new("STARTUPINFOA")
  si.cb = ffi.sizeof("STARTUPINFOA")
  local pi = ffi.new("PROCESS_INFORMATION")
  local ok = 0
  local pcall_ok = pcall(function()
    ok = kernel32.CreateProcessA(nil, buf, nil, nil, 0, 0, nil, nil, si, pi)
  end)
  if not pcall_ok or ok == 0 then return nil, "CreateProcess refused" end
  kernel32.CloseHandle(pi.hProcess)
  kernel32.CloseHandle(pi.hThread)
  return true
end

return M
