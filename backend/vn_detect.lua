--- Deterministic local Visual Novel engine/runtime detector (no network, OS-agnostic).
--- Inspects the shortcut's executable, launch options, and game directory for unmistakable
--- VN engine markers (Ren'Py, KiriKiri, NScripter/ONScripter, RealLive/SiglusEngine, BGI,
--- CatSystem2, Artemis, Yu-Ris, Nitroplus, MAGES./5pb., TyranoScript, AdvHD, QLIE, Majiro, LiveMaker).
--- Never logs raw paths: callers log only booleans and the engine name.

local emulators = require("steam_store_emulators")

local M = {}

--- Injectable for unit tests; nil = real filesystem via fs / io.open.
M.deps = {
  list_dir = nil, -- fun(dir) -> { basename, ... } | nil
  is_dir   = nil, -- fun(path) -> boolean
  exists   = nil, -- fun(path) -> boolean
}

local cache = {}

function M.clear_cache()
  cache = {}
end

local function norm_path(p)
  if type(p) ~= "string" then return "" end
  local s = p:gsub('^%s*"', ""):gsub('"%s*$', ""):gsub("^%s+", ""):gsub("%s+$", "")
  s = s:gsub("\\", "/"):gsub("/+$", "")
  return s
end

local function parent_dir(p)
  local s = norm_path(p)
  if s == "" then return nil end
  return s:match("^(.*)/[^/]+$")
end

--- Extract the executable path from Steam's Exe field (quoted or unquoted).
local function exe_path_of(exe)
  local s = tostring(exe or ""):gsub("^%s+", "")
  if s == "" then return "" end
  local quoted = s:match('^"([^"]+)"')
  if quoted then return norm_path(quoted) end
  -- Unquoted path: strip trailing arguments after a known executable suffix if present
  local before_args = s:match("^(.-%.[eE][xX][eE])%s") or s:match("^(.-%.[sS][hH])%s")
  if before_args then return norm_path(before_args) end
  return norm_path(s:match("^(%S+)") or s)
end

local function is_dir(path)
  if type(path) ~= "string" or path == "" then return false end
  if M.deps.is_dir then return M.deps.is_dir(path) == true end
  local ok_fs, fs = pcall(require, "fs")
  if ok_fs and fs and fs.is_directory then
    local ok, res = pcall(fs.is_directory, path)
    return ok and res == true
  end
  return false
end

local function exists(path)
  if type(path) ~= "string" or path == "" then return false end
  if M.deps.exists then return M.deps.exists(path) == true end
  if is_dir(path) then return true end
  local f = io.open(path, "rb")
  if f then f:close() return true end
  return false
end

--- Basenames of direct children in `dir` (lowercased map: { [lower_name] = original_name }).
local function list_dir_map(dir)
  if type(dir) ~= "string" or dir == "" then return nil end
  local raw
  if M.deps.list_dir then
    raw = M.deps.list_dir(dir)
  else
    local ok_fs, fs = pcall(require, "fs")
    if not ok_fs or not fs or not fs.list or not is_dir(dir) then return nil end
    local ok, entries = pcall(fs.list, dir)
    if not ok or type(entries) ~= "table" then return nil end
    raw = {}
    for _, e in ipairs(entries) do
      local p = type(e) == "table" and (e.name or e.path) or e
      if type(p) == "string" then
        local base = p:gsub("\\", "/"):match("([^/]+)$") or p
        raw[#raw + 1] = base
      end
    end
  end
  if type(raw) ~= "table" then return nil end
  local map = {}
  for _, name in ipairs(raw) do
    if type(name) == "string" and name ~= "" then
      local base = name:gsub("\\", "/"):match("([^/]+)$") or name
      map[base:lower()] = base
    end
  end
  return map
end

local function has_ext(map, ext)
  if not map then return false end
  local suf = "." .. ext
  local slen = #suf
  for k in pairs(map) do
    if #k > slen and k:sub(-slen) == suf then return true end
  end
  return false
end

local function has_prefix(map, prefix, ext)
  if not map then return false end
  local plen = #prefix
  local suf = ext and ("." .. ext) or nil
  local slen = suf and #suf or 0
  for k in pairs(map) do
    if k:sub(1, plen) == prefix and (not suf or (#k > slen and k:sub(-slen) == suf)) then
      return true
    end
  end
  return false
end

--- Standalone VN runner / interpreter executables (basename without extension, lowercased).
local VN_RUNNERS = {
  onscripter = "nscripter",
  ["onscripter-en"] = "nscripter",
  ponscripter = "nscripter",
  rlvm = "reallive",
  xclannad = "reallive",
  siglusengine = "siglus",
  bgi = "bgi",
  cs2 = "catsystem2",
  advhd = "advhd",
  kirikiroid2 = "kirikiri",
  krkr = "kirikiri",
  krkrz = "kirikiri",
}

local ENGINE_LABELS = {
  renpy = "Ren'Py",
  kirikiri = "KiriKiri",
  nscripter = "NScripter",
  siglus = "SiglusEngine",
  reallive = "RealLive",
  bgi = "BGI/Ethornell",
  catsystem2 = "CatSystem2",
  artemis = "Artemis",
  yuris = "Yu-Ris",
  nitroplus = "Nitroplus",
  mages = "MAGES./5pb.",
  tyrano = "TyranoScript",
  advhd = "AdvHD",
  qlie = "QLIE",
  majiro = "Majiro",
  livemaker = "LiveMaker",
}

function M.engine_label(id)
  return ENGINE_LABELS[id] or tostring(id or "")
end

--- Inspect one game directory for deterministic VN engine markers.
local function probe_dir(dir)
  local files = list_dir_map(dir)
  if not files then return nil end

  -- 1. Ren'Py: renpy/ folder + game/*.rpa or game/*.rpyc or lib/py*
  if files["renpy"] and is_dir(dir .. "/" .. files["renpy"]) then
    if files["game"] then
      local game_files = list_dir_map(dir .. "/" .. files["game"])
      if has_ext(game_files, "rpa") or has_ext(game_files, "rpyc") then
        return { is_vn = true, engine = "renpy", marker = "renpy+game" }
      end
    end
    if files["lib"] then
      local lib_files = list_dir_map(dir .. "/" .. files["lib"])
      if has_prefix(lib_files, "py3-") or has_prefix(lib_files, "python") then
        return { is_vn = true, engine = "renpy", marker = "renpy+lib" }
      end
    end
  end

  -- 2. KiriKiri / KiriKiri2 / KiriKiriZ: *.xp3 archives, krkr*.exe, or plugin/krmovie.dll
  if has_ext(files, "xp3") then
    return { is_vn = true, engine = "kirikiri", marker = "xp3" }
  end
  if has_prefix(files, "krkr", "exe") or exists(dir .. "/plugin/krmovie.dll") then
    return { is_vn = true, engine = "kirikiri", marker = "krkr" }
  end

  -- 3. NScripter / ONScripter / Ponscripter
  if files["nscript.dat"] or files["nscr_sec.dat"] or files["arc.nsa"] or files["arc.sar"] or has_ext(files, "nsa") then
    return { is_vn = true, engine = "nscripter", marker = "nscript" }
  end

  -- 4. RealLive / SiglusEngine
  if files["siglusengine.exe"] or files["scene.pck"] then
    return { is_vn = true, engine = "siglus", marker = "siglus" }
  end
  if files["gameexe.dat"] and files["seen.txt"] then
    return { is_vn = true, engine = "reallive", marker = "reallive" }
  end

  -- 5. BGI / Ethornell
  if files["bgi.exe"] or files["bgi.gdb"] or files["sysprg.arc"] then
    return { is_vn = true, engine = "bgi", marker = "bgi" }
  end

  -- 6. CatSystem2
  if files["cs2.exe"] or (has_ext(files, "int") and files["startup.xml"]) then
    return { is_vn = true, engine = "catsystem2", marker = "cs2" }
  end

  -- 7. Artemis Engine: root.pfs or (*.pfs + *.ast)
  if files["root.pfs"] or (has_ext(files, "pfs") and has_ext(files, "ast")) then
    return { is_vn = true, engine = "artemis", marker = "pfs" }
  end

  -- 8. Yu-Ris: *.ypf in root or pac/*.ypf
  if has_ext(files, "ypf") then
    return { is_vn = true, engine = "yuris", marker = "ypf" }
  end
  if files["pac"] then
    local pac_files = list_dir_map(dir .. "/" .. files["pac"])
    if has_ext(pac_files, "ypf") then
      return { is_vn = true, engine = "yuris", marker = "pac/ypf" }
    end
  end

  -- 9. Nitroplus / N2System: *.npa
  if has_ext(files, "npa") then
    return { is_vn = true, engine = "nitroplus", marker = "npa" }
  end

  -- 10. MAGES. / 5pb.: script.mpk or (bg.mpk + chara.mpk)
  if files["script.mpk"] or (files["bg.mpk"] and files["chara.mpk"]) then
    return { is_vn = true, engine = "mages", marker = "mpk" }
  end

  -- 11. TyranoScript / TyranoBuilder
  if exists(dir .. "/resources/app/tyrano") or exists(dir .. "/data/scenario/first.ks") then
    return { is_vn = true, engine = "tyrano", marker = "tyrano" }
  end

  -- 12. AdvHD (WillPlus)
  if files["advhd.exe"] or (files["rio.arc"] and files["chip.arc"]) then
    return { is_vn = true, engine = "advhd", marker = "advhd" }
  end

  -- 13. QLIE
  if files["gamedata"] then
    local gd = list_dir_map(dir .. "/" .. files["gamedata"])
    if gd and (gd["bup.pack"] or (has_prefix(gd, "data", "pack") and has_prefix(gd, "bgm", "pack"))) then
      return { is_vn = true, engine = "qlie", marker = "qlie" }
    end
  end

  -- 14. Majiro
  if has_prefix(files, "majiro", "dll") or has_ext(files, "mjo") then
    return { is_vn = true, engine = "majiro", marker = "majiro" }
  end

  -- 15. LiveMaker
  if has_ext(files, "lsb") then
    return { is_vn = true, engine = "livemaker", marker = "lsb" }
  end

  return nil
end

--- Inspect launch options for explicit VN archive/script targets (e.g. wrapper/runner args).
local function probe_args(cmd)
  local lower = tostring(cmd or ""):lower()
  if lower == "" then return nil end
  if lower:find("%.xp3", 1) then return { is_vn = true, engine = "kirikiri", marker = "arg:xp3" } end
  if lower:find("%.rpa", 1) then return { is_vn = true, engine = "renpy", marker = "arg:rpa" } end
  if lower:find("nscript%.dat", 1) or lower:find("%.nsa", 1) then return { is_vn = true, engine = "nscripter", marker = "arg:nscript" } end
  return nil
end

--- Detect whether a shortcut entry deterministically launches a Visual Novel engine/runtime.
---@param entry table|nil  { exe?, start_dir?, launch_options? }
---@return table           { is_vn = boolean, engine? = string, label? = string, marker? = string }
function M.detect(entry)
  if type(entry) ~= "table" then return { is_vn = false } end
  local exe = tostring(entry.exe or "")
  local start_dir = tostring(entry.start_dir or "")
  local opts = tostring(entry.launch_options or "")
  local key = exe .. "\0" .. start_dir .. "\0" .. opts
  if cache[key] then return cache[key] end

  -- 1. Standalone VN runner executable
  local prog = emulators.program(exe)
  local runner_engine = VN_RUNNERS[prog]
  if runner_engine then
    local res = { is_vn = true, engine = runner_engine, label = M.engine_label(runner_engine), marker = "exe:" .. prog }
    cache[key] = res
    return res
  end

  -- 2. Explicit VN archive in command line / launch options
  local arg_hit = probe_args(exe .. " " .. opts)
  if arg_hit then
    arg_hit.label = M.engine_label(arg_hit.engine)
    cache[key] = arg_hit
    return arg_hit
  end

  -- 3. Local game directory markers (exe folder, then start_dir if different)
  local dirs = {}
  local exe_dir = parent_dir(exe_path_of(exe))
  if exe_dir and exe_dir ~= "" then dirs[#dirs + 1] = exe_dir end
  local sd = norm_path(start_dir)
  if sd ~= "" and sd ~= exe_dir then dirs[#dirs + 1] = sd end

  for _, d in ipairs(dirs) do
    local hit = probe_dir(d)
    if hit then
      hit.label = M.engine_label(hit.engine)
      cache[key] = hit
      return hit
    end
  end

  local miss = { is_vn = false }
  cache[key] = miss
  return miss
end

return M
