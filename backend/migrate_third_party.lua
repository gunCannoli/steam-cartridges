--- One-time migration from the standalone `steam-cartridges-third-party` plugin into `steam-cartridges`.
--- Guarded by <data_dir>/.migrated-tp-v2 (v1 kept the core's stale copies, see below; v2 runs once more where v1 ran, and
--- every step is safe to repeat).
---
--- Copies JSON data (the newer file wins) and third-party `.env` credentials (keys the core already has win), imports saved
--- third-party settings (`autoAddInstalled`, `muteStoreNotifications`, `skipOnSteam`), and removes
--- `steam-cartridges-third-party` / `steam-cartridges-third-party-dev` from Millennium's `enabledPlugins`
--- so the standalone plugin cannot run duplicate loops or bloat triggers.
---
--- Why the newer file wins and not "the core's copy wins": Third Party <= 0.2.0 kept its files in the core's folder, and
--- 0.3.x moved them into its own folder and left the old copies behind (ADR-0116: "steam-cartridges never reads them").
--- Until the merge the core never wrote these names, so a core copy older than Third Party's is that stale leftover: keeping
--- it forgot the shortcuts auto-add made since (found by tests/test_merge_sim.lua, 2026-12-02). The replaced copy stays
--- beside it as <name>.pre-merge.
---
--- config.json is Millennium's file: only the enabledPlugins array is edited, as text. Decoding and re-encoding the whole
--- file through Lua's json turned every empty array (a user's routingRules, Millennium's own lists) into {} (guardrail 21)
--- and reordered every key.

local fs         = require("fs")
local utils      = require("utils")
local json       = require("json")
local logger     = require("logger")
local millennium = require("millennium")
local data_dir   = require("data_dir")

local M = {}

local MARKER = ".migrated-tp-v2"
local OLD_MARKER = ".migrated-tp-v1"
M.deps = { mtime = nil } -- mtime: fun(path) -> number ; nil = fs.last_write_time
local FILES = {
  "auto_added.json",
  "store_copies.json",
  "rockstar_titles.json",
  "heal_state.json",
  "removed_shortcuts.json",
  "shortcut_links.json",
  "exophase_rarity.json",
}
local KEY_PREFIXES = { "xbox_", "gog_", "ubisoft_", "exophase_", "ea_" }

local function normalize(p)
  return (tostring(p):gsub("\\", "/"):gsub("/+$", ""))
end

local function is_tp_key(key)
  local k = tostring(key or ""):lower()
  for _, p in ipairs(KEY_PREFIXES) do
    if k:sub(1, #p) == p then return true end
  end
  return false
end

local function parse_env_map(path)
  if not fs.is_file(path) then return {} end
  local content = utils.read_file(path)
  if not content or content == "" then return {} end
  local map = {}
  for line in content:gmatch("[^\r\n]+") do
    local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
    if k and v then
      local val = v:gsub("^[\"']", ""):gsub("[\"']$", ""):gsub("%s", "")
      if val ~= "" then map[k:lower()] = val end
    end
  end
  return map
end

local function mtime(path)
  local ok, t = pcall(M.deps.mtime or fs.last_write_time, path)
  return ok and tonumber(t) or 0
end

--- Copy src over dst when dst is missing or older; the replaced dst is kept as <dst>.pre-merge (once). True when copied;
--- false, true when it should have been copied but a read or write failed (the caller counts it and logs it).
local function copy_if_newer(src, dst)
  if not fs.is_file(src) then return false end
  local content = utils.read_file(src)
  if content == nil then return false, true end
  if content == "" then return false end
  if fs.is_file(dst) then
    if mtime(src) <= mtime(dst) then return false end
    local old = utils.read_file(dst)
    if old == content then return false end
    if old and not fs.is_file(dst .. ".pre-merge") then utils.write_file(dst .. ".pre-merge", old) end
  end
  if utils.write_file(dst, content) == false then return false, true end
  return true
end

local DROP = { ["steam-cartridges-third-party"] = true, ["steam-cartridges-third-party-dev"] = true }

--- config.json's text with the standalone plugin's ids taken out of plugins.enabledPlugins, every other byte as it was.
--- Returns the new text, or nil when there is nothing to take out (or the array cannot be found). Pure.
function M.drop_enabled(raw)
  local _, open_end = tostring(raw or ""):find('"enabledPlugins"%s*:%s*%[')
  if not open_end then return nil end
  local close = raw:find("]", open_end + 1, true) -- plugin ids never hold a "]"
  if not close then return nil end
  local kept, dropped = {}, false
  for id in raw:sub(open_end + 1, close - 1):gmatch('"([^"]*)"') do
    if DROP[id] then dropped = true else kept[#kept + 1] = '"' .. id .. '"' end
  end
  if not dropped then return nil end
  return raw:sub(1, open_end) .. table.concat(kept, ", ") .. raw:sub(close)
end

local function steam_root()
  local ok, sp = pcall(millennium.steam_path)
  if not ok or not sp or sp == "" then return nil end
  return normalize(sp)
end

--- Returns disabled, imported, why: why names the step that could not run ("no-config", "config-unreadable",
--- "config-not-json", "config-shape", "config-write-failed", "settings-import-failed"), or nil.
local function disable_and_import_config(root)
  local cfg_path = root .. "/millennium/config/config.json"
  if not fs.is_file(cfg_path) then return false, false, "no-config" end
  local raw = utils.read_file(cfg_path)
  if not raw then return false, false, "config-unreadable" end
  if not raw:find("^%s*{") then return false, false, "config-not-json" end
  local ok, doc = pcall(json.decode, raw)
  if not ok or type(doc) ~= "table" or type(doc.plugins) ~= "table" then return false, false, "config-shape" end
  local why = nil

  -- 1. Import saved third-party settings if present.
  local imported = false
  local ok_ss, ss = pcall(require, "settings_store")
  if ok_ss and ss then
    local patch = {}
    for _, pid in ipairs({ "steam-cartridges-third-party", "steam-cartridges-third-party-dev" }) do
      local pcfg = type(doc.plugins[pid]) == "table" and doc.plugins[pid].config or nil
      if type(pcfg) == "table" then
        for _, key in ipairs({ "autoAddInstalled", "muteStoreNotifications", "skipOnSteam" }) do
          if pcfg[key] ~= nil and patch[key] == nil then
            patch[key] = pcfg[key]
          end
        end
      end
    end
    if next(patch) then
      local cur = ss.get_all() or {}
      local fresh = {}
      for k, v in pairs(patch) do
        if cur[k] == nil then fresh[k] = v end
      end
      if next(fresh) then
        local ok_a, n = pcall(ss.apply, fresh)
        imported = ok_a and (tonumber(n) or 0) > 0
        if not ok_a then why = "settings-import-failed" end
      end
    end
  end

  -- 2. Disable standalone third-party plugin in enabledPlugins.
  local disabled = false
  local edited = M.drop_enabled(raw)
  if edited then
    local ok_back, back = pcall(json.decode, edited)
    if ok_back and type(back) == "table" and type(back.plugins) == "table" then
      disabled = utils.write_file(cfg_path, edited) ~= false
      if not disabled then why = "config-write-failed" end
    end
  end

  return disabled, imported, why
end

---@return boolean ran false when the marker already existed
function M.run()
  local marker = data_dir.file(MARKER)
  if fs.is_file(marker) then
    -- Every later start: Millennium may write back the config it held in memory, or the user may enable the old plugin
    -- again. Two copies would run two auto-add loops, so it is taken out again (written only when it is there).
    local root = steam_root()
    local cfg_path = root and (root .. "/millennium/config/config.json")
    local raw = cfg_path and fs.is_file(cfg_path) and utils.read_file(cfg_path) or nil
    local edited = raw and M.drop_enabled(raw)
    if edited then
      local ok_back, back = pcall(json.decode, edited)
      if ok_back and type(back) == "table" and utils.write_file(cfg_path, edited) ~= false then
        logger:info("[migrate:tp] the standalone plugin was in enabledPlugins again: taken out")
      else
        logger:warn("[migrate:tp] the standalone plugin is in enabledPlugins again and could not be taken out (config not writable or not valid)")
      end
    end
    return false
  end

  local root = steam_root()
  if not root then
    logger:warn("[migrate:tp] v2 not run: Steam's folder is unknown to the backend (millennium.steam_path gave nothing); will retry next start")
    return false
  end

  local old_dir = root .. "/millennium/config/steam-cartridges-third-party"
  local files_copied, icons_copied, keys_copied, failed = 0, 0, 0, 0
  local old_dir_found = fs.is_directory(old_dir)
  local env_state = "no-old-env"

  if fs.is_directory(old_dir) then
    for _, name in ipairs(FILES) do
      local copied, bad = copy_if_newer(old_dir .. "/" .. name, data_dir.file(name))
      if copied then files_copied = files_copied + 1 end
      if bad then failed = failed + 1 end
    end

    local old_icons = old_dir .. "/third_party_icons"
    if fs.is_directory(old_icons) then
      local dst_icons = data_dir.file("third_party_icons")
      pcall(function()
        if not fs.is_directory(dst_icons) then fs.create_directories(dst_icons) end
      end)
      local ok_l, entries = pcall(fs.list, old_icons)
      if ok_l and type(entries) == "table" then
        for _, entry in ipairs(entries) do
          local name = type(entry) == "table" and entry.name or nil
          if type(name) == "string" and name:match("%.json$") then
            local copied, bad = copy_if_newer(old_icons .. "/" .. name, dst_icons .. "/" .. name)
            if copied then icons_copied = icons_copied + 1 end
            if bad then failed = failed + 1 end
          end
        end
      end
    end

    local old_env = parse_env_map(old_dir .. "/.env")
    local wc = require("web_config")
    local to_save = {}
    for k, v in pairs(old_env) do
      if is_tp_key(k) then
        local existing = wc.get_value(k)
        if not existing or existing == "" then
          to_save[k] = v
          keys_copied = keys_copied + 1
        end
      end
    end
    if next(to_save) then
      local ok_save = pcall(wc.save_credentials, to_save)
      env_state = ok_save and "saved" or "save-failed"
      if not ok_save then failed = failed + 1 end
    end
  end

  local disabled, imported, why = disable_and_import_config(root)
  -- "no-config" is not a failure (a fresh install has nothing to take out); a step that failed leaves the marker unwritten,
  -- so the next start tries again (every step is safe to repeat) and the log says why.
  if why and why ~= "no-config" then failed = failed + 1 end
  local marked = failed == 0 and utils.write_file(marker, "1\n") ~= false
  logger:info(string.format(
    "[migrate:tp] v2 old_dir=%s files=%d icons=%d env_keys=%d env=%s config_imported=%s disabled_standalone=%s why=%s failed=%d marker=%s after_v1=%s",
    tostring(old_dir_found), files_copied, icons_copied, keys_copied, env_state, tostring(imported), tostring(disabled),
    tostring(why or "none"), failed, tostring(marked), tostring(fs.is_file(data_dir.file(OLD_MARKER)))
  ))
  if not marked then logger:warn("[migrate:tp] v2 incomplete: it runs again at the next start") end
  return true
end

return M
