--- Read-only SQLite through LuaJIT's FFI (store-library plan § 3.3, phase 5): GOG Galaxy's galaxy-2.0.db, Amazon Games'
--- GameInstallInfo.sqlite, itch's butler.db. Windows ships winsqlite3.dll (Windows 10+); elsewhere libsqlite3.so.0.
---
--- Rules (plan § 8 "FFI into SQLite"): only the functions declared below; a fresh read-only connection per read (the files are
--- live and in WAL mode) with a 250 ms busy timeout; every pointer checked; never called from on_load (a C error there kills
--- the host even under pcall). One `[sqlite] lib=<name|none> open=<bool> busy=<bool> rows=<n>` line per read.

local logger = require("logger")

local M = {}

M.deps = {
  ffi = nil,        -- the ffi module ; nil = require("ffi") (nil off LuaJIT)
  is_windows = nil, -- boolean ; nil = platform.is_windows()
}

local SQLITE_OK, SQLITE_ROW, SQLITE_DONE, SQLITE_BUSY = 0, 100, 101, 5
local OPEN_READONLY, OPEN_READWRITE, OPEN_CREATE = 0x00000001, 0x00000002, 0x00000004
local T_INTEGER, T_FLOAT, T_TEXT, T_BLOB, T_NULL = 1, 2, 3, 4, 5
local BUSY_MS = 250

local lib, lib_name, tried = nil, "none", false
local declared = false

local function ffi()
  if M.deps.ffi ~= nil then return M.deps.ffi or nil end
  local ok, f = pcall(require, "ffi")
  return ok and f or nil
end

local function windows()
  if M.deps.is_windows ~= nil then return M.deps.is_windows end
  return require("platform").is_windows()
end

local function declare(f)
  if declared then return true end
  local ok = pcall(f.cdef, [[
    typedef struct sqlite3 sqlite3;
    typedef struct sqlite3_stmt sqlite3_stmt;
    int sqlite3_open_v2(const char *filename, sqlite3 **ppDb, int flags, const char *zVfs);
    int sqlite3_close_v2(sqlite3 *db);
    int sqlite3_busy_timeout(sqlite3 *db, int ms);
    const char *sqlite3_errmsg(sqlite3 *db);
    int sqlite3_prepare_v2(sqlite3 *db, const char *zSql, int nByte, sqlite3_stmt **ppStmt, const char **pzTail);
    int sqlite3_bind_text(sqlite3_stmt *stmt, int idx, const char *text, int n, void *destructor);
    int sqlite3_bind_int64(sqlite3_stmt *stmt, int idx, long long value);
    int sqlite3_step(sqlite3_stmt *stmt);
    int sqlite3_column_count(sqlite3_stmt *stmt);
    const char *sqlite3_column_name(sqlite3_stmt *stmt, int col);
    int sqlite3_column_type(sqlite3_stmt *stmt, int col);
    long long sqlite3_column_int64(sqlite3_stmt *stmt, int col);
    double sqlite3_column_double(sqlite3_stmt *stmt, int col);
    const unsigned char *sqlite3_column_text(sqlite3_stmt *stmt, int col);
    int sqlite3_column_bytes(sqlite3_stmt *stmt, int col);
    int sqlite3_finalize(sqlite3_stmt *stmt);
    int sqlite3_exec(sqlite3 *db, const char *sql, void *cb, void *arg, char **errmsg);
  ]])
  -- a second cdef of the same names errors; an earlier load in this process already declared them
  declared = true
  return ok or declared
end

--- The library, loaded once: { lib, name } or nil.
local function load()
  if tried then return lib end
  tried = true
  local f = ffi()
  if not f then return nil end
  declare(f)
  local names = windows() and { "winsqlite3", "sqlite3" } or { "libsqlite3.so.0", "sqlite3", "libsqlite3.dylib" }
  for _, n in ipairs(names) do
    local ok, l = pcall(f.load, n)
    if ok and l then
      lib, lib_name = l, n
      break
    end
  end
  return lib
end

function M._reset() lib, lib_name, tried = nil, "none", false end

--- Which library would serve, without reading anything ("winsqlite3", "libsqlite3.so.0", or "none").
function M.available()
  load()
  return lib_name
end

local function bind(f, stmt, params)
  for i, v in ipairs(params or {}) do
    if type(v) == "number" then
      lib.sqlite3_bind_int64(stmt, i, v)
    else
      local s = tostring(v)
      -- SQLITE_TRANSIENT (-1): SQLite copies the text
      lib.sqlite3_bind_text(stmt, i, s, #s, f.cast("void *", -1))
    end
  end
end

local function column(f, stmt, i)
  local t = lib.sqlite3_column_type(stmt, i)
  if t == T_INTEGER then return tonumber(lib.sqlite3_column_int64(stmt, i)) end
  if t == T_FLOAT then return tonumber(lib.sqlite3_column_double(stmt, i)) end
  if t == T_TEXT or t == T_BLOB then
    local p = lib.sqlite3_column_text(stmt, i)
    if p == nil then return nil end
    return f.string(p, lib.sqlite3_column_bytes(stmt, i))
  end
  return nil -- T_NULL
end

local function with_db(path, flags, fn)
  local f = ffi()
  if not f or not load() then return nil, "no sqlite library" end
  local pdb = f.new("sqlite3 *[1]")
  local okc, rc = pcall(lib.sqlite3_open_v2, tostring(path), pdb, flags, nil)
  if not okc then return nil, "open" end
  local db = pdb[0]
  if rc ~= SQLITE_OK or db == nil then
    if db ~= nil then lib.sqlite3_close_v2(db) end
    return nil, "open"
  end
  lib.sqlite3_busy_timeout(db, BUSY_MS)
  local ok, a, b = pcall(fn, f, db)
  lib.sqlite3_close_v2(db)
  if not ok then return nil, tostring(a) end
  return a, b
end

--- Every row of a query, read-only: { { [column] = value } } or nil and the failing step ("open", "prepare", "busy", "step").
--- `params`: values bound to ?1, ?2, ... in order.
function M.rows(path, sql, params)
  local busy = false
  local rows, err = with_db(path, OPEN_READONLY, function(f, db)
    local pst = f.new("sqlite3_stmt *[1]")
    if lib.sqlite3_prepare_v2(db, sql, #sql, pst, nil) ~= SQLITE_OK or pst[0] == nil then return nil, "prepare" end
    local stmt = pst[0]
    bind(f, stmt, params)
    local out, cols = {}, lib.sqlite3_column_count(stmt)
    local names = {}
    for i = 0, cols - 1 do names[i] = f.string(lib.sqlite3_column_name(stmt, i)) end
    while true do
      local rc = lib.sqlite3_step(stmt)
      if rc == SQLITE_ROW then
        local row = {}
        for i = 0, cols - 1 do row[names[i]] = column(f, stmt, i) end
        out[#out + 1] = row
      elseif rc == SQLITE_DONE then
        break
      else
        lib.sqlite3_finalize(stmt)
        if rc == SQLITE_BUSY then busy = true; return nil, "busy" end
        return nil, "step"
      end
    end
    lib.sqlite3_finalize(stmt)
    return out
  end)
  logger:info(string.format("[sqlite] lib=%s open=%s busy=%s rows=%d", lib_name, tostring(err ~= "open" and err ~= "no sqlite library"), tostring(busy), rows and #rows or 0))
  return rows, err
end

--- Tests only: create a database (read-write) and run statements, so a test reads a real file through the same binding.
function M._create_for_tests(path, statements)
  return with_db(path, OPEN_READWRITE + OPEN_CREATE, function(_, db)
    for _, sql in ipairs(statements) do
      if lib.sqlite3_exec(db, sql, nil, nil, nil) ~= SQLITE_OK then return nil, "exec" end
    end
    return true
  end)
end

return M
