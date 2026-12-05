-- Guardrail 23: the two lines marked os-ok are the Windows-only Xbox running check (PowerShell Get-Process); other OSes have no Xbox packages.
--- Store copies (ADR-0056): is this shortcut an Epic Games Store or Xbox copy of a game, and which one?
---
--- Found from files already on the PC, never typed by the user (decision 1): the Epic launcher's install manifests,
--- the Xbox packages and their game config (store_epic_local.lua, store_xbox_local.lua). The store's API then names the
--- game's offer and achievement product (Epic) or Store product and title id (Xbox), once per game (the lookup is kept
--- in store_copies.json). A copy is a fact about the shortcut, like its Steam match (resolve_identity.lua), and a copy
--- can have both: Steam stays first for Game Info, art and community content (decision 2); the store's own data fills
--- a copy with no Steam match, and its achievements are the player's from that store (decision 4).
---
--- The `store` part of a record: Part<StoreCopy> (frontend kernel/record.ts). `unsupported` = not a store copy.

local logger = require("logger")
local store  = require("store_copies_store")
local auto_added = require("auto_added_store")
local links = require("shortcut_links")

local M = {}

--- Injectable for tests. nil = the real dependency.
M.deps = {
  entry = nil,        -- fun(appid) -> shortcuts.vdf entry | nil ; nil = registry.shortcut
  entries = nil,      -- fun() -> every shortcuts.vdf entry       ; nil = registry entries
  epic_local = nil,   -- nil = store_epic_local
  xbox_local = nil,   -- nil = store_xbox_local
  epic = nil,         -- nil = epic_graphql
  xbox_catalog = nil, -- nil = xbox_catalog
  now = function() return os.time() end,
  run = nil,          -- fun(cmd) -> output | nil ; nil = silent_exec.run
}

local function now_ms() return math.floor((M.deps.now or os.time)() * 1000) end
local function epic_local() return M.deps.epic_local or require("store_epic_local") end
local function xbox_local() return M.deps.xbox_local or require("store_xbox_local") end
local function epic() return M.deps.epic or require("epic_graphql") end
local function xbox_catalog() return M.deps.xbox_catalog or require("xbox_catalog") end
local function rockstar_local() return M.deps.rockstar_local or require("store_rockstar_local") end

--- ADR-0110: the Rockstar titles on this PC, with the § 4.9 lines once per session (EXPERIMENTAL). Asked only while the
--- Rockstar store is on; the readers below it cache their registry reads for 5 minutes.
local rockstar_said = false
local function rockstar_installed()
  local ok, games, skipped = pcall(function() return rockstar_local().installed() end)
  games = ok and type(games) == "table" and games or {}
  if not rockstar_said then
    rockstar_said = true
    local parts = {}
    for k, v in pairs(type(skipped) == "table" and skipped or {}) do parts[#parts + 1] = k .. "=" .. v end
    table.sort(parts)
    logger:info(string.format("[store:rockstar] available os=%s launcher=%s", tostring(require("platform").is_windows()),
      tostring(ok and rockstar_local().launcher_exe() ~= nil)))
    logger:info(string.format("[store:rockstar] scan installed=%d read-ok=%s skipped (%s)", #games, tostring(ok), table.concat(parts, ", ")))
    for _, g in ipairs(games) do
      logger:info(string.format("[store:rockstar] game %s via=%s origin=%s exe-known=%s", tostring(g.titleId), tostring(g.via), tostring(g.origin), tostring(g.exe ~= nil and g.exe ~= "")))
    end
    pcall(function() rockstar_local().achievements_probe(#games) end)
  end
  return games
end
M._rockstar_installed = rockstar_installed

local function entry_of(appid)
  if M.deps.entry then return M.deps.entry(appid) end
  return require("registry").shortcut(appid)
end

--- The installed games of both stores. The list is remembered for INSTALLED_TTL seconds (a page view asks for it once per
--- shortcut, and reading it costs a registry query and the manifests), and `installed_games` always reads it afresh: a game
--- installed while Steam runs must be found by the auto-add check and the settings panel (a once-per-session cache hid every
--- game installed after Steam started, found 2026-10-03).
local INSTALLED_TTL = 60
local installed_cache = nil
local installed_at = 0
local announced = {}
function M._reset() installed_cache = nil; announced = {}; rockstar_said = false end

--- The store-library plan § 4.9 start-up lines, once per store per session (counts and booleans only).
local function announce(id, os_ok, n, ok)
  local key = id .. (os_ok and "" or ":os")
  if announced[key] then return end
  announced[key] = true
  logger:info(string.format("[store:%s] available os=%s", id, tostring(os_ok)))
  if os_ok then logger:info(string.format("[store:%s] scan installed=%d read-ok=%s", id, n, tostring(ok))) end
end

local function on_windows()
  if M.deps.is_windows ~= nil then return M.deps.is_windows end
  return require("platform").is_windows()
end

local function installed(fresh)
  local t = (M.deps.now or os.time)()
  if installed_cache and not fresh and t - installed_at < INSTALLED_TTL then return installed_cache end
  -- Guardrail 23: Epic's launcher and Xbox packages exist only on Windows; elsewhere one line says so (never a silent empty list).
  if not on_windows() then
    announce("epic", false); announce("xbox", false)
    installed_cache, installed_at = { epic = {}, xbox = {} }, t
    return installed_cache
  end
  local okE, epic_games = pcall(function() return epic_local().installed() end)
  local okX, xbox_games = pcall(function() return xbox_local().installed() end)
  installed_cache = {
    epic = okE and type(epic_games) == "table" and epic_games or {},
    xbox = okX and type(xbox_games) == "table" and xbox_games or {},
    -- ADR-0118: a read that failed proves nothing is uninstalled (an empty registry answer reads as "no games")
    read_ok = { epic = okE == true, xbox = okX == true and (tonumber(xbox_local().last_packages) or 0) > 0 },
  }
  announce("epic", true, #installed_cache.epic, okE)
  announce("xbox", true, #installed_cache.xbox, okX)
  installed_at = t
  return installed_cache
end

--- The copy a shortcuts.vdf entry is, from local data only: a StoreCopy table without its API fields, or nil.
function M.detect(entry)
  if type(entry) ~= "table" then return nil end
  local games = installed()
  local g, via = epic_local().match(entry, games.epic)
  if g then
    local c = { kind = "epic", title = g.title, namespace = g.namespace, itemId = g.item_id, appName = g.app_name, via = via }
    return c
  end
  local x, xvia = xbox_local().match(entry, games.xbox)
  if x then
    local c = { kind = "xbox", title = x.title, pfn = x.pfn, titleId = x.title_id, storeId = x.store_id, via = xvia }
    return c
  end
  return nil
end

--- Disk only: the saved copy as a part, or nil.
function M.saved(appid)
  local copy = store.get(appid)
  if not copy then return nil end
  return { status = "ok", data = copy, source = copy.kind, checkedAt = now_ms() }
end

--- The store API fields of an Epic game: offer and achievement product, remembered per namespace.
local function fill_epic(copy, ctx)
  local k = "epic:" .. copy.namespace
  local known = store.lookup(k) or {}
  if (not known.offerId or not known.productId) and ctx.allowEpic ~= false and not ctx.noNetwork then
    if not known.offerId then
      local offer = epic().base_offer(copy.namespace)
      if offer then known.offerId, known.title = offer.id, offer.title end
    end
    if not known.productId then
      local schema = epic().achievement_schema(copy.namespace)
      if schema then known.productId = schema.product_id end
    end
    store.remember(k, known)
  end
  copy.offerId, copy.productId = known.offerId, known.productId
  copy.title = (known.title and known.title ~= "") and known.title or copy.title
end

--- The store API fields of an Xbox game: Store product and title, remembered per package family name.
local function fill_xbox(copy, ctx)
  local k = "xbox:" .. copy.pfn
  local known = store.lookup(k) or {}
  if not known.storeId and ctx.allowXbox ~= false and not ctx.noNetwork then
    local product = (copy.storeId and xbox_catalog().by_store_id(copy.storeId)) or xbox_catalog().by_pfn(copy.pfn)
    if product then
      local ids = xbox_catalog().ids(product)
      known.storeId, known.title, known.isGame = ids.store_id, ids.title, ids.is_game
      known.titleId = ids.title_id
      store.remember(k, known)
    end
  end
  copy.storeId = copy.storeId or known.storeId
  copy.titleId = copy.titleId or known.titleId
  copy.title = (known.title and known.title ~= "") and known.title or copy.title
end

--- The `store` part. ctx = { allowEpic?, allowXbox?, noNetwork? }. Local detection always runs (it is the user's own
--- disk); the store APIs are asked only when that store is enabled and not already known.
function M.ensure(appid, ctx)
  ctx = ctx or {}
  local copy = M.copy_of(entry_of(appid))
  if not copy then
    store.set(appid, nil)
    return { status = "unsupported", checkedAt = now_ms() }
  end
  local ok, err = pcall(copy.kind == "epic" and fill_epic or fill_xbox, copy, ctx)
  if not ok then logger:warn("Store copy " .. tostring(appid) .. ": " .. tostring(err)) end -- ADR-0014: the local copy still counts
  store.set(appid, copy)
  return { status = "ok", data = copy, source = copy.kind, checkedAt = now_ms() }
end

local function all_entries()
  if M.deps.entries then return M.deps.entries() end
  local ok, list = pcall(function()
    local paths = require("steam_paths").resolve()
    if not paths or not paths.shortcuts then return {} end
    return require("shortcuts").parse(paths.shortcuts) or {}
  end)
  return ok and list or {}
end

local function unsigned(id)
  local n = tonumber(id) or 0
  if n < 0 then n = n + 4294967296 end
  return n
end

--- U0 shortcuts out of date after an app update (ADR-0058): a shortcut whose exe is inside a WindowsApps package folder
--- of an installed UWP game, but not the current version's exe. { { appid, title, exe, start_dir, launch_options? } } to
--- repoint; the library-shortcuts surface writes them (the appid stays, so playtime and activity stay). Also a shortcut
--- that still runs the retired uwp_presenter.exe wrapper (`--aumid <PFN>!<App>`, ADR-0065): it goes back to the game's
--- normal launch, launch options included. A shortcut that runs anything else (Explorer, another exe) is never listed.
--- Local data only.
function M.xbox_repairs()
  local xbox = xbox_local()
  local games = installed(true).xbox
  local function norm(p) return (tostring(p or ""):gsub('"', ""):gsub("/", "\\"):lower()) end
  local out = {}
  for _, e in ipairs(all_entries()) do
    local pfn = xbox.pfn_from_path(e.exe)
    if norm(e.exe):find("uwp_presenter.exe", 1, true) then
      local wrapped = xbox.pfn_from_target(e.launch_options)
      for _, g in ipairs(wrapped and games or {}) do
        if g.pfn and g.pfn:lower() == wrapped:lower() then
          local want = xbox.launch_spec(g)
          if want then
            out[#out + 1] = { appid = unsigned(e.appid), title = g.title or g.pfn, exe = want.exe, start_dir = want.start_dir, launch_options = want.launch_options }
          end
          break
        end
      end
    elseif pfn then
      for _, g in ipairs(games) do
        if g.pfn and g.pfn:lower() == pfn:lower() then
          local want = xbox.u0_spec(g)
          if want and norm(want.exe) ~= norm(e.exe) then
            out[#out + 1] = { appid = unsigned(e.appid), title = g.title or g.pfn, exe = want.exe, start_dir = want.start_dir }
          end
          break
        end
      end
    end
  end
  return out
end

--- The shortcuts (unsigned appids) that are an Epic copy started through the launcher link: the ones the Epic Steam
--- Overlay Workaround holds at Play (ADR-0057). Local data only.
function M.epic_launcher_shortcuts()
  local out = {}
  for _, e in ipairs(all_entries()) do
    local c = M.detect(e)
    if c and c.kind == "epic" and c.via == "launch-link" then out[#out + 1] = unsigned(e.appid) end
  end
  return out
end

--- Is an Xbox package's display name an identifier, not the game's name? Some publishers put one there
--- ("worldoftanks_blitz" for World of Tanks Blitz, found 2026-10-04); Steam's store search cannot match it.
local guard_logged = nil -- installed_games' "[sync] not-installed shortcuts" line, once per change

local function identifier_title(title, pfn)
  if type(title) ~= "string" or title == "" then return true end
  if title:find("%s") then return false end
  local name = tostring(pfn or ""):match("^([^_]+)_") or ""
  return title:find("_", 1, true) ~= nil or title:lower() == name:lower()
end

--- Titles that are not games a player wants a shortcut for: demos, trials, betas, playtests, soundtracks, tools and a store's own
--- launcher (pure; the "Hide demos and software" setting). Whole words only: "Demon's Souls" is a game, "Demo" is not.
local NOISE_WORDS = { "demo", "trial", "beta", "playtest", "soundtrack", "ost", "artbook", "sdk", "benchmark", "redistributable",
  "redist", "installer", "uninstaller", "launcher", "overlay", "server", "tool", "tools", "editor", "dlc" }
local NOISE_TITLES = { ["ubisoftconnect"] = true, ["eaapp"] = true, ["ea"] = true, ["origin"] = true, ["battlenet"] = true,
  ["epicgameslauncher"] = true, ["xbox"] = true, ["gameinput"] = true, ["amazongames"] = true, ["gogalaxy"] = true,
  ["rockstargameslauncher"] = true, ["itch"] = true, ["humblebundle"] = true, ["steam"] = true,
  -- 0.2.0 (8thhood 2026-11-27): Xbox apps the installed scan finds through their Xbox Live config
  ["xboxinsiderhub"] = true, ["xboxapp"] = true, ["xboxgamebar"] = true, ["xboxconsolecompanion"] = true,
  ["gamingservices"] = true, ["microsoftstore"] = true, ["xboxaccessories"] = true }
function M.is_noise(title)
  local t = tostring(title or ""):lower()
  if t == "" then return false end
  if NOISE_TITLES[t:gsub("[^%w]", "")] then return true end
  local words = {}
  for w in t:gmatch("%a+") do words[w] = true end
  for _, w in ipairs(NOISE_WORDS) do
    if words[w] then return true end
  end
  return false
end

--- `list` with every entry marked `noise` when its title is not a game (mutates, returns it). A mark a store set already
--- (the Xbox catalog's ProductKind) is kept.
function M.tag_noise(list)
  for _, g in ipairs(type(list) == "table" and list or {}) do
    if type(g) == "table" then g.noise = g.noise == true or M.is_noise(g.title) end
  end
  return list
end

--- Xbox packages that are Windows or Xbox system apps, never games (lower case pfn prefixes).
local XBOX_SYSTEM_PREFIXES = { "microsoft.xbox", "microsoft.gamingapp", "microsoft.gamingservices", "microsoft.windowsstore",
  "microsoft.storepurchaseapp", "microsoft.windowsfeedbackhub" }
--- Why an installed Xbox package is not a game ("catalog-app", "system-package"), or nil (pure). `known`: the catalog's
--- remembered answer ({ isGame }), when it was asked.
function M.xbox_noise_reason(pfn, known)
  if type(known) == "table" and known.isGame == false then return "catalog-app" end
  local p = tostring(pfn or ""):lower()
  for _, prefix in ipairs(XBOX_SYSTEM_PREFIXES) do
    if p:sub(1, #prefix) == prefix then return "system-package" end
  end
  return nil
end

--- Every installed game and whether the library already has a shortcut for it (Third-party settings, auto-add).
--- { epic = { { key, title, inLibrary, inLibraryAs?, autoAdded, launch } }, xbox = { ... }, epicLauncher = bool }:
--- `inLibraryAs` names a shortcut matched by title only; `autoAdded`: auto-add made one before (ADR-0070). `launch` = { exe, start_dir,
--- launch_options } for SteamClient.Apps.AddShortcut. Local data, except an Xbox game whose package names a resource or
--- an identifier instead of a title: the catalog is asked once (ctx.allowXbox, remembered like any lookup), so the new
--- shortcut carries the name Steam's store search can match.
--- Build types a PC cannot start (lower case, with the dot): phones, Macs, the web, consoles.
M.NOT_PC_TYPES = { ".apk", ".xapk", ".aab", ".apks", ".ipa", ".app", ".dmg", ".pkg", ".html", ".htm", ".swf", ".xex", ".nsp", ".xci", ".nro" }
--- On Windows, a file a shortcut can start directly.
M.WINDOWS_TYPES = { ".exe", ".bat", ".cmd", ".com", ".lnk" }
local not_pc_logged = nil

local function file_type(path)
  local p = tostring(path or ""):gsub('"', ""):gsub("%s+$", ""):lower()
  return p:match("(%.[%w]+)$")
end

--- Can a PC start this launch spec (pure)? An exe is needed; a phone, Mac, web or console build never passes; on Windows a
--- file target must be a Windows program (explorer.exe with a shell:AppsFolder link, a launcher's exe and its URI pass).
--- Elsewhere (no store here builds for Linux yet) any other file passes: guardrail 23, nothing Windows-only is assumed.
function M.pc_launch(launch)
  if type(launch) ~= "table" then return false end
  local exe = tostring(launch.exe or "")
  if exe:gsub('"', ""):match("^%s*$") then return false end
  local t = file_type(exe)
  for _, bad in ipairs(M.NOT_PC_TYPES) do
    if t == bad then return false end
  end
  local opts = tostring(launch.launch_options or ""):lower()
  for _, bad in ipairs(M.NOT_PC_TYPES) do
    if opts:find(bad .. '"', 1, true) or opts:sub(-#bad) == bad then return false end
  end
  if on_windows() then
    for _, ok in ipairs(M.WINDOWS_TYPES) do
      if t == ok then return true end
    end
    return false
  end
  return true
end

function M.installed_games(ctx)
  ctx = ctx or {}
  local games = installed(true)
  -- ADR-0109: with Epic off (handed over to steam-epic-games) no Epic game is listed, the launcher is not looked up and the
  -- auto-add list keeps its Epic entries (the panel's "Remove the Epic shortcuts Steam Cartridges added" reads them).
  local epic_on = ctx.allowEpic ~= false
  local epic_games = epic_on and games.epic or {}
  local installed_epic = {}
  for _, g in ipairs(epic_games) do installed_epic[g.app_name] = true end
  local installed_xbox = {}
  for _, g in ipairs(games.xbox) do installed_xbox[g.pfn] = true end

  local owned = {}
  local uninstalled = { epic = {}, xbox = {} }
  -- A shortcut that is no store copy, by its name (ADR-0070): a game with no matching copy counts as in the library when a
  -- shortcut carries its title (a shortcut the user made by hand, through a wrapper or a renamed exe).
  local by_title = {}
  -- 0.2.0: a shortcut this plugin did not make (by hand, Playnite, another plugin) is never listed as uninstalled, so it
  -- is never greyed out or removed; it still gets its achievements when it is recognised (ADR-0070, 8thhood 2026-11-27).
  local left_alone = 0

  for _, e in ipairs(all_entries()) do
    local c = M.detect(e) or M.linked_copy(e)
    local name = e.appname or e.AppName or e.name
    if c then
      local key = (c.kind == "epic" and c.appName or c.pfn) or ""
      owned[key] = unsigned(e.appid)
    else
      for _, n in ipairs({ M.norm_title(name), M.loose_title(name) }) do
        if n ~= "" and not by_title[n] then by_title[n] = { appid = unsigned(e.appid), name = name } end
      end
      local mine = auto_added.is_made(unsigned(e.appid))
      local epic_app = epic_on and (epic_local().app_name_from_link(e.launch_options) or epic_local().app_name_from_link(e.exe)) or nil
      if epic_app and not installed_epic[epic_app] then
        if mine then
          local _, rec = auto_added.key_of(unsigned(e.appid))
          uninstalled.epic[#uninstalled.epic + 1] = { key = epic_app, appid = unsigned(e.appid), title = name or "",
            recorded_title = type(rec) == "table" and rec.title or nil, exe = e.exe or "", start_dir = e.start_dir or "",
            launch_options = e.launch_options or "" } -- ADR-0118: for the backup before removal
        else
          left_alone = left_alone + 1
        end
      end
      -- also a not-installed shortcut's Store link (Tier 2, ADR-0107): it stays listed as uninstalled until installed
      local xbox_pfn = M._xbox_pfn_of(e)
      if xbox_pfn and not installed_xbox[xbox_pfn] then
        if mine then
          local _, rec = auto_added.key_of(unsigned(e.appid))
          uninstalled.xbox[#uninstalled.xbox + 1] = { key = xbox_pfn, appid = unsigned(e.appid), title = name or "",
            recorded_title = type(rec) == "table" and rec.title or nil, exe = e.exe or "", start_dir = e.start_dir or "",
            launch_options = e.launch_options or "" } -- ADR-0118: for the backup before removal
        else
          left_alone = left_alone + 1
        end
      end
    end
  end
  -- ADR-0118: uninstalled shortcuts are removed now, so a store whose scan failed lists none (it would list every one of ours)
  local read_ok = type(games.read_ok) == "table" and games.read_ok or {}
  local unread = {}
  for _, k in ipairs({ "epic", "xbox" }) do
    if read_ok[k] ~= true and #uninstalled[k] > 0 then unread[#unread + 1] = k .. "=" .. #uninstalled[k]; uninstalled[k] = {} end
  end
  local guard_line = string.format("[sync] not-installed shortcuts: ours epic=%d xbox=%d; not ours (left alone)=%d%s",
    #uninstalled.epic, #uninstalled.xbox, left_alone, #unread > 0 and ("; scan failed, none listed (" .. table.concat(unread, " ") .. ")") or "")
  if guard_line ~= guard_logged then guard_logged = guard_line; logger:info(guard_line) end
  -- The auto-add list forgets games that are gone, so a reinstall is added again (ADR-0070).
  local present = {}
  for k in pairs(installed_epic) do present["epic:" .. k] = true end
  for k in pairs(installed_xbox) do present["xbox:" .. k] = true end
  -- Named kinds only: `xboxowned` (Tier 2, a game never installed) is never pruned, so a deleted one stays deleted;
  -- `rockstar` neither: its records are how an uninstalled Rockstar game's kept shortcut is known (ADR-0107, ADR-0110).
  local prune_kinds = { xbox = true }
  if epic_on then prune_kinds.epic = true end
  pcall(auto_added.prune, present, prune_kinds)

  --- In the library: a copy of it, else a shortcut with its name (`as` = that shortcut's name).
  local function in_library(key, title)
    if owned[key] then return owned[key], nil end
    for _, n in ipairs({ M.norm_title(title), M.loose_title(title) }) do
      local t = n ~= "" and by_title[n] or nil
      if t then return t.appid, t.name end
    end
    return nil, nil
  end

  local launcher = epic_on and epic_local().launcher_exe() or nil
  local out = { epic = {}, xbox = {}, rockstar = {}, uninstalled = uninstalled, epicLauncher = launcher ~= nil, epicOn = epic_on }
  -- ADR-0111 (EXPERIMENTAL): GOG, Ubisoft, Battle.net, Humble, Amazon, itch; each only while it is on (ctx.more = { ids })
  local more = M.deps.more_local or require("store_more_local")
  -- Phase 12: the EA placeholder logs what it sees once per session (nothing listed)
  pcall(function() (M.deps.ea_local or require("store_ea_local")).scan() end)
  local forget, healed, unread_more = {}, 0, {}
  local removed_by_us = nil -- "<kind>:<key>:<appid>" -> true, from the heal backup (read once, only when needed)
  local function plugin_removed(kind, key, appid)
    if not removed_by_us then
      removed_by_us = {}
      pcall(function()
        for _, r in ipairs(require("heal_backup").load().removed or {}) do
          removed_by_us[tostring(r.kind) .. ":" .. tostring(r.key) .. ":" .. tostring(r.appid)] = true
        end
      end)
    end
    return removed_by_us[kind .. ":" .. key .. ":" .. tostring(appid)] == true
  end
  for _, id in ipairs(type(ctx.more) == "table" and ctx.more or {}) do
    if more.adapters[id] then
      local games_m, read_ok = more.scan(id)
      if read_ok == nil then read_ok = #games_m > 0 end -- an injected scan that does not say: only a non-empty list is a read
      if not read_ok then unread_more[#unread_more + 1] = id end
      local present_m, by_appid = {}, {}
      for _, e in ipairs(all_entries()) do by_appid[unsigned(e.appid)] = e end
      out[id], uninstalled[id] = {}, {}
      for _, g in ipairs(games_m) do
        present_m[g.key] = true
        local inLib, as = nil, nil
        for _, e in ipairs(all_entries()) do
          if M.more_match(id, e, { g }) then inLib = unsigned(e.appid) break end
        end
        if not inLib then inLib, as = in_library(id .. ":" .. g.key, g.title) end
        out[id][#out[id] + 1] = { key = g.key, title = g.title, inLibrary = inLib, inLibraryAs = as,
          autoAdded = auto_added.has(id, g.key), launch = g.launch }
      end
      -- ADR-0070 for these stores too: a game that is gone and whose shortcut is gone is forgotten, so a reinstall is added
      -- again. Only after a real read (ADR-0118): a launcher that could not be read lists nothing as uninstalled.
      -- A shortcut the user deleted while the game is installed stays deleted (its game is present: kept).
      for _, a in ipairs(read_ok and auto_added.list(id) or {}) do
        local has_shortcut = a.appid and by_appid[unsigned(a.appid)]
        if not present_m[a.id] then
          if has_shortcut then
            uninstalled[id][#uninstalled[id] + 1] = { key = a.id, appid = unsigned(a.appid), title = a.title or "" }
          else
            forget[#forget + 1] = id .. ":" .. a.id
          end
        elseif not has_shortcut and a.appid and plugin_removed(id, a.id, unsigned(a.appid)) then
          -- Self-heal (before 0.8.0 these entries were never dropped): installed again after the plugin itself removed
          -- its shortcut (the heal backup says so), so it was not the user's deletion.
          forget[#forget + 1] = id .. ":" .. a.id
          healed = healed + 1
          for _, row in ipairs(out[id]) do if row.key == a.id then row.autoAdded = false end end
        end
      end
    end
  end
  if #forget > 0 then
    local n = 0
    pcall(function() n = auto_added.forget_games(forget) end)
    logger:info(string.format("[sync] auto-add list forgot %d game(s) no longer installed or reinstalled (self-healed=%d)", n, healed))
  end
  if #unread_more > 0 then
    local line = "[sync] stores with no launcher or unreadable data (nothing of theirs treated as uninstalled): " .. table.concat(unread_more, ",")
    if line ~= M._unread_logged then M._unread_logged = line; logger:info(line) end
  end
  -- ADR-0110 (EXPERIMENTAL): Rockstar Games Launcher titles, only while that store is on
  uninstalled.rockstar = {}
  if ctx.allowRockstar == true then
    local rs = rockstar_installed()
    local present_ids, by_appid = {}, {}
    for _, e in ipairs(all_entries()) do by_appid[unsigned(e.appid)] = e end
    for _, g in ipairs(rs) do
      present_ids[g.titleId] = true
      local inLib = nil
      for _, e in ipairs(all_entries()) do
        if rockstar_local().match(e, { g }) then inLib = unsigned(e.appid) break end
      end
      local as = nil
      if not inLib then inLib, as = in_library("rockstar:" .. g.titleId, g.title) end
      out.rockstar[#out.rockstar + 1] = {
        key = g.titleId, title = g.title, inLibrary = inLib, inLibraryAs = as,
        autoAdded = auto_added.has("rockstar", g.titleId),
        launch = rockstar_local().launch_spec(g, ctx.rockstarMode == "exe" and "exe" or "launcher"),
        via = g.via, origin = g.origin,
      }
    end
    -- a shortcut auto-add made for a Rockstar title that is not installed any more
    for _, a in ipairs(auto_added.list("rockstar")) do
      if a.appid and by_appid[unsigned(a.appid)] and not present_ids[a.id] then
        uninstalled.rockstar[#uninstalled.rockstar + 1] = { key = a.id, appid = unsigned(a.appid), title = a.title or "" }
      end
    end
  end
  for _, g in ipairs(epic_games) do
    local inLib, as = in_library(g.app_name, g.title)
    out.epic[#out.epic + 1] = {
      key = g.app_name, title = g.title, inLibrary = inLib, inLibraryAs = as,
      autoAdded = auto_added.has("epic", g.app_name),
      launch = epic_local().launch_spec(g, launcher),
    }
  end
  for _, g in ipairs(games.xbox) do
    local copy = { kind = "xbox", title = g.title, pfn = g.pfn, titleId = g.title_id, storeId = g.store_id }
    if identifier_title(g.title, g.pfn) then pcall(fill_xbox, copy, ctx) end
    local known = store.lookup("xbox:" .. tostring(g.pfn)) or {}
    local title = known.title or g.title or g.pfn
    local inLib, as = in_library(g.pfn, title)
    -- 0.2.0: Xbox Insider Hub and the like carry an Xbox Live config, so the scan finds them; the catalog's ProductKind
    -- ("Application", not "Game") or a known system package says they are not games (tag_noise keeps this mark).
    local why = M.xbox_noise_reason(g.pfn, known)
    out.xbox[#out.xbox + 1] = {
      key = g.pfn, title = title, inLibrary = inLib, inLibraryAs = as,
      autoAdded = auto_added.has("xbox", g.pfn),
      launch = xbox_local().launch_spec(g),
      noise = why ~= nil or nil, noiseWhy = why,
    }
  end
  -- ADR-0118: only games a PC can start reach the sync and the panel (a mobile, Mac or web build is never added)
  local not_pc = 0
  for _, k in ipairs({ "epic", "xbox", "rockstar" }) do
    local kept = {}
    for _, g in ipairs(out[k] or {}) do
      if M.pc_launch(g.launch) then kept[#kept + 1] = g else not_pc = not_pc + 1 end
    end
    out[k] = kept
  end
  for _, id in ipairs(type(ctx.more) == "table" and ctx.more or {}) do
    if type(out[id]) == "table" then
      local kept = {}
      for _, g in ipairs(out[id]) do
        if g.launch == nil or M.pc_launch(g.launch) then kept[#kept + 1] = g else not_pc = not_pc + 1 end
      end
      out[id] = kept
    end
  end
  local xbox_not_pc = tonumber(xbox_local().not_pc) or 0
  if not_pc + xbox_not_pc > 0 then
    local line = string.format("[sync] not a PC game, left out: launch=%d xbox-device-family=%d", not_pc, xbox_not_pc)
    if line ~= not_pc_logged then not_pc_logged = line; logger:info(line) end
  end
  return out
end

--- The Xbox package a shortcut names (its shell:AppsFolder target, a package folder exe, or the Store link a not-installed
--- shortcut runs), or nil. Local data only.
local function xbox_pfn_of(e)
  local xl = xbox_local()
  return xl.pfn_from_target(e.launch_options) or xl.pfn_from_target(e.exe) or xl.pfn_from_path(e.exe)
    or xl.pfn_from_install_uri(e.launch_options)
end
M._xbox_pfn_of = xbox_pfn_of

--- The copy a shortcut is for pushing its Game Info, art and achievements: an installed game (detect), else a game the
--- shortcut only points at through its Microsoft Store link (auto-add's greyed, not installed Xbox games). `detect` itself
--- stays installed-only: installed_games tells uninstalled from installed by it. { kind = "xbox", ..., via = "store-link" } | nil.
function M.copy_of(entry)
  local c = M.detect(entry)
  if c then return c end
  if type(entry) ~= "table" then return nil end
  local linked = M.linked_copy(entry)
  if linked then return linked end
  local pfn = xbox_local().pfn_from_install_uri(entry.launch_options)
  if not pfn then return nil end
  local known = store.lookup("xbox:" .. pfn) or {}
  return { kind = "xbox", title = known.title or entry.appname or entry.AppName or entry.name, pfn = pfn,
    titleId = known.titleId, storeId = known.storeId, via = "store-link" }
end

--- ADR-0117: the Xbox or Epic game a user's own shortcut was linked to (shortcut_links), as a copy for the push, or nil.
--- The shortcut itself is never changed; only its Game Info, art and achievements come from the store.
function M.linked_copy(entry)
  local l = type(entry) == "table" and links.of(unsigned(entry.appid)) or nil
  if not l then return nil end
  local name = entry.appname or entry.AppName or entry.name
  local games = installed()
  if l.kind == "xbox" then
    for _, x in ipairs(games.xbox) do
      if x.pfn == l.key then
        return { kind = "xbox", title = x.title, pfn = x.pfn, titleId = x.title_id, storeId = x.store_id, via = "linked", by = l.by }
      end
    end
    -- owned, not installed: the ids the owned list remembered
    local known = store.lookup("xbox:" .. l.key) or {}
    return { kind = "xbox", title = known.title or name, pfn = l.key, titleId = known.titleId, storeId = known.storeId, via = "linked", by = l.by }
  elseif l.kind == "epic" then
    for _, g in ipairs(games.epic) do
      if g.app_name == l.key then
        return { kind = "epic", title = g.title, namespace = g.namespace, itemId = g.item_id, appName = g.app_name, via = "linked", by = l.by }
      end
    end
  end
  return nil
end

--- ADR-0117: the more-stores game behind a shortcut: the store's own match (its launch link or install folder), else the game
--- a user's own shortcut was linked to. g, via | nil.
function M.more_match(id, entry, games)
  local more = M.deps.more_local or require("store_more_local")
  local a = more.adapters[id]
  if not a or type(entry) ~= "table" then return nil end
  local g, via = a.match(entry, games)
  if g then return g, via end
  local l = links.of(unsigned(entry.appid))
  if l and l.kind == id then
    for _, x in ipairs(games or {}) do
      if x.key == l.key then return x, "linked" end
    end
  end
  return nil
end

--- What Install does for a shortcut whose store game is not installed (ADR-0107): { kind, key, uri } or nil.
--- Xbox only for now (its Store page). Local data only.
function M.install_action(appid)
  local e = entry_of(appid)
  if type(e) ~= "table" then return nil end
  -- ADR-0110: a Rockstar title through its launcher (the record auto-add kept, or a shortcut's own -install= switch)
  local rid = tostring(e.launch_options or ""):match("%-install=([%w_]+)")
  if not rid then
    for _, a in ipairs(auto_added.list("rockstar")) do
      if a.appid and unsigned(a.appid) == unsigned(appid) then rid = a.id break end
    end
  end
  if rid then
    local spec = rockstar_local().install_spec(rid)
    if spec then return { kind = "rockstar", key = rid, exe = spec.exe, args = spec.args } end
  end
  -- ADR-0111: a kept shortcut of another store, by the record auto-add kept for it
  local more = M.deps.more_local or require("store_more_local")
  for _, id in ipairs(more.IDS) do
    for _, a in ipairs(auto_added.list(id)) do
      if a.appid and unsigned(a.appid) == unsigned(appid) then
        local act = more.adapters[id].install_action(a.id)
        if act then return { kind = id, key = a.id, uri = act.uri, exe = act.exe, args = act.args } end
        return nil
      end
    end
  end
  local pfn = xbox_pfn_of(e)
  local uri = pfn and xbox_local().install_uri(pfn)
  if not uri then return nil end
  return { kind = "xbox", key = pfn, uri = uri }
end

--- Tier 2 (store-library plan § 4.2): the Xbox PC games the player owns (titlehub history, after the sign-in) that are not
--- installed and have no shortcut yet, with the not-installed launch spec. { games = { { key, title, titleId, launch,
--- autoAdded } }, signedIn, error? }. A game auto-add made once is offered with autoAdded = true (ADR-0070: never again).
-- The titlehub history is read at most once per OWNED_TTL (the sync asks every minute; one request is plenty). A Game Pass title
-- is offered only when the player used it within GAME_PASS_DAYS: titlehub keeps every title ever played and says nothing about
-- the subscription, so a Game Pass game not played for months is likelier lost than kept (a purchase is never dropped).
local OWNED_TTL = 600
local GAME_PASS_DAYS = 120
local owned_cache = nil -- { at, titles }
local owned_logged = nil
function M._reset_owned() owned_cache = nil; owned_logged = nil end

-- ADR-0118: unreachable since 0.3.0 (no RPC calls it; installed games only). Kept as tested library code, not a feature.
function M.owned_xbox(_ctx)
  local live = M.deps.xbox_live or require("xbox_live")
  local t_now = (M.deps.now or os.time)()
  local titles, err
  if owned_cache and t_now - owned_cache.at < OWNED_TTL then
    titles = owned_cache.titles
  else
    titles, err = live.owned_pc_titles()
    if titles then owned_cache = { at = t_now, titles = titles } end
  end
  if not titles then return { games = {}, signedIn = false, error = err } end
  -- the ids the greyed shortcuts need to get their achievements and art (store_service.copy_of reads them back)
  for _, t in ipairs(titles) do
    local k = "xbox:" .. t.pfn
    local known = store.lookup(k) or {}
    if not known.titleId and t.titleId then
      known.titleId = t.titleId
      if t.name ~= "" and not known.title then known.title = t.name end
      store.remember(k, known)
    end
  end
  local games = installed(false)
  local have = {}
  for _, g in ipairs(games.xbox) do have[tostring(g.pfn):lower()] = true end
  local by_title = {}
  local title_ids = {} -- 0.2.0: shortcuts that start an Xbox game another way (ms-xbl-<hex title id>://, Playnite, a script)
  for _, e in ipairs(all_entries()) do
    local pfn = xbox_pfn_of(e)
    if pfn then have[pfn:lower()] = true end
    local l = links.of(unsigned(e.appid))
    if l and l.kind == "xbox" then have[l.key:lower()] = true end
    local name = e.appname or e.AppName or e.name
    local mine = { appid = unsigned(e.appid), name = tostring(name or "") }
    for _, n in ipairs({ M.norm_title(name), M.loose_title(name) }) do
      if n ~= "" and not by_title[n] then by_title[n] = mine end
    end
    for _, hex in ipairs(M.xbox_title_ids_in(tostring(e.exe or "") .. " " .. tostring(e.launch_options or ""))) do title_ids[hex] = mine end
  end
  local out, skipped = {}, { have = 0, invalid = 0, named = 0, lapsed = 0, linked = 0 }
  local pass, pass_field, played_field = 0, 0, 0
  for _, t in ipairs(titles) do
    if t.hasPassField then pass_field = pass_field + 1 end
    if t.hasPlayedField then played_field = played_field + 1 end
    local spec = xbox_local().not_installed_spec(t.pfn)
    local lapsed = t.gamePass == true and (not t.lastPlayed or t_now - t.lastPlayed > GAME_PASS_DAYS * 86400)
    if t.gamePass then pass = pass + 1 end
    if have[tostring(t.pfn):lower()] then skipped.have = skipped.have + 1
    elseif not spec then skipped.invalid = skipped.invalid + 1
    elseif lapsed then skipped.lapsed = skipped.lapsed + 1
    else
      -- ADR-0117: the user's own shortcut for it (by name, or one that starts it through ms-xbl-) is offered with its appid,
      -- so the frontend links it and adds the game's data to it; no second shortcut is made
      local mine = t.name ~= "" and (by_title[M.norm_title(t.name)] or (M.loose_title(t.name) ~= "" and by_title[M.loose_title(t.name)])) or nil
      local by = mine and "name" or nil
      if not mine then
        mine = title_ids[string.format("%x", tonumber(t.titleId) or -1)]
        by = mine and "title-id" or nil
      end
      if by == "name" then skipped.named = skipped.named + 1 elseif by == "title-id" then skipped.linked = skipped.linked + 1 end
      out[#out + 1] = { key = t.pfn, title = t.name ~= "" and t.name or t.pfn, titleId = t.titleId, launch = spec,
        autoAdded = auto_added.has("xboxowned", t.pfn) or auto_added.has("xbox", t.pfn),
        inLibrary = mine and mine.appid or nil, inLibraryAs = mine and mine.name or nil, matchedBy = by }
    end
  end
  -- pass-field / played-field: how many titles carried titlehub's gamePass and lastTimePlayed (0 would mean the filter has nothing to read)
  local line = string.format("[store:xbox] owned pc=%d game-pass=%d pass-field=%d played-field=%d offered=%d skipped (installed-or-in-library=%d, invalid=%d, game-pass-not-played-in-%dd=%d) user-shortcut (named=%d, title-id-link=%d)",
    #titles, pass, pass_field, played_field, #out, skipped.have, skipped.invalid, GAME_PASS_DAYS, skipped.lapsed, skipped.named, skipped.linked)
  if line ~= owned_logged then owned_logged = line; logger:info(line) end -- once per change, not once per minute
  return { games = out, signedIn = true }
end

--- The shortcuts auto-add (or the panel's Add) made for one store that are still in the library: { { appid, title } }.
--- ADR-0109: the panel offers to remove the Epic ones after the hand-over. shortcuts.vdf and auto_added.json only.
--- 0.3.0 self-heal (ADR-0118): the shortcuts this plugin made for Xbox games that are not installed on this PC: the owned games
--- 0.2.x added greyed out ("xboxowned", up to hundreds with a subscription) and installed ones uninstalled since. Third Party
--- now manages installed games only, so these are taken out of the library again, and only these:
---   1. this plugin recorded making the shortcut (auto_added `made`), as an Xbox kind;
---   2. the shortcut still starts an Xbox package (its Store or shell:AppsFolder link names a package family);
---   3. when a record names the game, it is that same package (a reused appid is never taken for ours);
---   4. that package is not installed, by a registry read that worked (an empty or failed read heals nothing);
---   5. Windows only (no Xbox app elsewhere).
--- The frontend adds the signs of a user's own use (played, renamed, favourite, their own collection) before removing one.
--- { candidates = { { appid, kind, key, title, recorded_title, exe, start_dir, launch_options } }, reason? }. Local data only.
function M.heal_plan()
  if not on_windows() then return { candidates = {}, reason = "not-windows" } end
  local xl = xbox_local()
  local okX, games = pcall(function() return xl.installed() end)
  if not okX or type(games) ~= "table" or (tonumber(xl.last_packages) or 0) == 0 then
    return { candidates = {}, reason = "xbox-scan-failed" }
  end
  local installed_pfn = {}
  for _, g in ipairs(games) do if g.pfn then installed_pfn[g.pfn:lower()] = true end end
  local out, counts = {}, { made = 0, installed = 0, no_link = 0, other_kind = 0, key_mismatch = 0 }
  for _, e in ipairs(all_entries()) do
    local appid = unsigned(e.appid)
    local kind = auto_added.made_kind(appid)
    if kind then
      counts.made = counts.made + 1
      if kind ~= "xbox" and kind ~= "xboxowned" then
        counts.other_kind = counts.other_kind + 1
      else
        local pfn = xbox_pfn_of(e)
        local key, rec = auto_added.key_of(appid)
        local rec_pfn = key and key:match("^xbox%a*:(.+)$") or nil
        if not pfn then
          counts.no_link = counts.no_link + 1
        elseif rec_pfn and rec_pfn:lower() ~= pfn:lower() then
          counts.key_mismatch = counts.key_mismatch + 1
        elseif installed_pfn[pfn:lower()] then
          counts.installed = counts.installed + 1
        else
          out[#out + 1] = { appid = appid, kind = kind, key = pfn, title = e.appname or e.AppName or e.name or "",
            recorded_title = type(rec) == "table" and rec.title or nil,
            exe = e.exe or "", start_dir = e.start_dir or "", launch_options = e.launch_options or "" }
        end
      end
    end
  end
  logger:info(string.format("[heal] plan: made=%d candidates=%d kept (installed=%d, no-xbox-link=%d, record-mismatch=%d, other-store=%d) packages=%d",
    counts.made, #out, counts.installed, counts.no_link, counts.key_mismatch, counts.other_kind, tonumber(xl.last_packages) or 0))
  return { candidates = out }
end

function M.added_shortcuts(kind)
  local present = {}
  for _, e in ipairs(all_entries()) do present[unsigned(e.appid)] = e end
  local out = {}
  for _, a in ipairs(auto_added.list(kind)) do
    local e = a.appid and present[unsigned(a.appid)]
    if e then out[#out + 1] = { appid = unsigned(a.appid), title = a.title or e.appname or e.AppName or e.name or "" } end
  end
  return out
end

--- A title as it is compared for "a shortcut with the game's name" (ADR-0070): lower case, letters and digits only, so
--- "Jotunnslayer: Hordes of Hel" and "jotunnslayer - hordes of hel" are the same. Pure.
function M.norm_title(title)
  return (tostring(title or ""):lower():gsub("[^%w]", ""))
end

--- The Xbox title ids (lower-case hex) a launch line names: `ms-xbl-<hex>://` (a game's own protocol) and
--- `xboxliveapp-<decimal>` (pure). { "6d84e2f1", ... }.
function M.xbox_title_ids_in(text)
  local out = {}
  local s = tostring(text or ""):lower()
  for hex in s:gmatch("ms%-xbl%-(%x+)") do out[#out + 1] = hex end
  for dec in s:gmatch("xboxliveapp%-(%d+)") do out[#out + 1] = string.format("%x", tonumber(dec)) end
  return out
end

--- Edition and platform words a store adds to a title that a user's own shortcut usually leaves out (whole words, at the end).
local LOOSE_TAILS = { "standard edition", "deluxe edition", "ultimate edition", "premium edition", "gold edition",
  "complete edition", "definitive edition", "game of the year edition", "goty edition", "goty", "anniversary edition",
  "enhanced edition", "windows 10 edition", "for windows 10", "for windows", "windows edition", "pc edition", "windows 10",
  "windows", "pc", "edition" }
--- 0.2.0: a looser key than norm_title for "the user already has this game" (never for telling two games apart): trademark
--- signs, brackets and trailing edition or platform words go. "Forza Horizon 4: Standard Edition" and "Forza Horizon 4"
--- are the same; "Gears 5" and "Gears of War" are not. Pure; "" when nothing is left.
function M.loose_title(title)
  local t = tostring(title or ""):lower():gsub("%b()", " "):gsub("%b[]", " "):gsub("[^%w]+", " ")
  t = " " .. t .. " "
  local changed = true
  while changed do
    changed = false
    for _, tail in ipairs(LOOSE_TAILS) do
      local cut = t:match("^(.-)%s+" .. tail:gsub(" ", "%%s+") .. "%s*$")
      if cut and cut:match("%w") then
        t, changed = cut .. " ", true
        break
      end
    end
  end
  return (t:gsub("[^%w]", ""))
end

--- "<pid>" lines of the running-check's output -> true when one process was listed (pure).
function M.parse_running(output)
  return tostring(output or ""):match("%d+") ~= nil
end

--- Is a process running from inside this package folder? One PowerShell call (about 0.5 s), so it is asked only while
--- an Xbox game is played with the notification mute on (ADR-0065). A GDK game relaunches itself outside Steam's tree
--- (plan F18), so Steam's own running state cannot tell when it ends; its exe still lives in its package folder.
local function root_running(root)
  local dir = tostring(root or ""):gsub('"', ""):gsub("\\+$", "")
  if dir == "" then return false end
  local cmd = "powershell -NoProfile -NonInteractive -Command \"Get-Process | Where-Object { $_.Path -and $_.Path.StartsWith('" -- os-ok
    .. dir:gsub("'", "''") .. "\\', 'OrdinalIgnoreCase') } | Select-Object -First 1 -ExpandProperty Id\"" -- os-ok
  local run = M.deps.run or function(c) return require("silent_exec").run(c) end
  local ok, out = pcall(run, cmd)
  return ok and M.parse_running(out) or false
end

--- Every shortcut that is an Epic or Xbox copy: { { appid, kind } }. Local data only (start-up: the frontend pushes each
--- one to steam-cartridges, ADR-0067).
function M.library_copies(ctx)
  ctx = ctx or {}
  local out = {}
  for _, e in ipairs(all_entries()) do
    local c = M.copy_of(e)
    if c and ((c.kind == "epic" and ctx.allowEpic ~= false) or (c.kind == "xbox" and ctx.allowXbox ~= false)) then
      out[#out + 1] = { appid = unsigned(e.appid), kind = c.kind }
    end
  end
  return out
end

--- Everything steam-cartridges needs about a copy, to push (ADR-0067): { copy = { kind, title }, metadata?, media?,
--- achievements? = { source, key, title, achievements, unlocks } }, or { copy = nil } for a shortcut that is not one.
--- ctx = { allowEpic?, allowXbox?, achievements? (default true) }. A store that fails is silent (ADR-0014): its part is
--- left out and the rest still answers.
function M.game_data(appid, ctx)
  ctx = ctx or {}
  local entry = entry_of(appid)
  local part = M.ensure(appid, ctx)
  local copy = part.status == "ok" and part.data or nil
  if not copy then return { copy = nil } end
  -- A game the user linked by hand on the Cartridge page (by = "user") is pushed whatever the game-source switches say: the
  -- switches decide what auto-add and the automatic links do (ADR-0127), not a choice made for one game.
  if copy.by ~= "user" and ((copy.kind == "epic" and ctx.allowEpic == false) or (copy.kind == "xbox" and ctx.allowXbox == false)) then
    return { copy = nil, disabled = copy.kind }
  end
  local title = copy.title or (entry and (entry.appname or entry.name or entry.AppName)) or ""
  local out = { copy = { kind = copy.kind, title = copy.title, via = copy.via } }
  local ok, err = pcall(function()
    -- ADR-0112: the live poll asks for achievements only (no store catalog call every 5 s)
    if ctx.metadata == false then return end
    if copy.kind == "epic" then
      if not (copy.namespace and copy.offerId) then return end
      local g = epic()
      local offer = g.offer(copy.namespace, copy.offerId)
      if offer then
        out.metadata = g.to_metadata(offer, unsigned(appid), title)
        out.media = g.screenshots(offer)
      end
    else
      local catalog = xbox_catalog()
      local product = (copy.storeId and catalog.by_store_id(copy.storeId)) or (copy.pfn and catalog.by_pfn(copy.pfn))
      if product then
        out.metadata = catalog.to_metadata(product, unsigned(appid), title)
        out.media = catalog.screenshots(product)
        -- the game's own art: the core fetches and sets it for a game with no Steam match (reportGame's `artwork`)
        local art = catalog.artwork(product)
        out.artwork = { portrait = art.portrait, hero = art.hero, wide = art.wide, icon = art.icon }
        M._art_logged = M._art_logged or {}
        if not M._art_logged[copy.pfn] then
          local seen = {}
          for p, n in pairs(art.purposes) do seen[#seen + 1] = p .. "=" .. n end
          table.sort(seen)
          M._art_logged[copy.pfn] = true
          logger:info(string.format("[store:xbox] artwork offered portrait=%s hero=%s wide=%s icon=%s purposes: %s", tostring(art.portrait ~= nil),
            tostring(art.hero ~= nil), tostring(art.wide ~= nil), tostring(art.icon ~= nil), table.concat(seen, " ")))
        end
      end
    end
  end)
  if not ok then logger:warn("Store Game Info " .. tostring(appid) .. ": " .. tostring(err)) end
  if ctx.achievements ~= false then
    local okA, set, aerr = pcall(function() return require("store_achievements").fetch(copy) end)
    if okA and set then
      out.achievements = set
    elseif okA then
      out.achievementsError = tostring(aerr)
    else
      logger:warn("Store achievements " .. tostring(appid) .. ": " .. tostring(set))
    end
  end
  return out
end

--- The notification mute (ADR-0065): is this shortcut an Xbox copy, and is its game running? { xbox, running? }.
--- Local data only.
--- ADR-0110 sensor (§ 4.4 item 4): after a Rockstar shortcut's Play, which processes run. Logs
--- `[rockstar] launch <titleId> spec=<a|b> launcher-seen=<bool> game-seen=<bool> under-steam=<bool> after=<s>`; returns the
--- same as a table, or { rockstar = false }. Windows only (tasklist), else { rockstar = false, os = false }.
function M.rockstar_launch_check(appid, under_steam, after)
  if not require("platform").is_windows() then return { rockstar = false, os = false } end
  local e = entry_of(appid)
  local g = e and rockstar_local().match(e, rockstar_installed()) or nil
  if not g then return { rockstar = false } end
  local spec = tostring(e.launch_options or ""):find("-launchTitleInFolder", 1, true) and "a" or "b"
  local list = tostring((M.deps.run or require("silent_exec").run)("tasklist /FO CSV /NH") or ""):lower() -- os-ok
  local exe = tostring(g.exe or ""):match("([^\\/]+)$") or ""
  local out = {
    rockstar = true, titleId = g.titleId, spec = spec,
    launcherSeen = list:find('"launcher.exe"', 1, true) ~= nil,
    gameSeen = exe ~= "" and list:find('"' .. exe:lower() .. '"', 1, true) ~= nil,
    underSteam = under_steam == true, after = tonumber(after) or 0,
  }
  logger:info(string.format("[rockstar] launch %s spec=%s launcher-seen=%s game-seen=%s under-steam=%s after=%d",
    g.titleId, spec, tostring(out.launcherSeen), tostring(out.gameSeen), tostring(out.underSteam), out.after))
  return out
end

--- Phase 8 (EXPERIMENTAL): a GOG shortcut's unlocks from Galaxy's database, as a set for reportAchievementSet. The
--- names come from the core's Steam match (it keeps Steam's own list when it covers every id); until then the id is the name.
--- { set = { source, key, title, achievements, unlocks } } or { set = nil, reason }.
function M.gog_achievements(appid)
  local more = M.deps.more_local or require("store_more_local")
  local e = entry_of(appid)
  if not e then return { reason = "no shortcut" } end
  local games = more.scan("gog")
  local g = M.more_match("gog", e, games)
  if not g then return { reason = "not a GOG game" } end
  -- Phase 11: signed in to GOG, the web API gives names, icons, rarity and unlocks; else Exophase if configured, else Galaxy's database (ids only)
  local web = M.deps.gog_web or require("gog_web")
  if web.status().signed_in then
    local set, why = web.achievements(g.key, g.clientId, g.title)
    if set then return { set = set, via = "web" } end
    logger:info("[store:gog] web achievements unavailable (" .. tostring(why) .. "): trying fallback")
  end
  local exo = M.deps.exophase_web or require("exophase_web")
  if exo.status().configured then
    local set, why = exo.achievements("gog", g.title)
    if set then return { set = set, via = "exophase" } end
    logger:info("[store:gog] exophase achievements unavailable (" .. tostring(why) .. "): Galaxy's database instead")
  end
  local unlocks = more.adapters.gog.unlocks(g.key)
  if not unlocks then return { reason = "no Galaxy database" } end
  local list = {}
  for id in pairs(unlocks) do list[#list + 1] = { id = id, name = id, description = "", icon = "" } end
  table.sort(list, function(a, b) return a.id < b.id end)
  return { set = { source = "gog", key = g.key, title = g.title, achievements = list, unlocks = unlocks } }
end

--- The report block at the top of every Steam start in steam-cartridges.log (the store part, merged from steam-cartridges-third-party) (there is no copy button: the file is
--- what a tester sends). `full` (start-up): the build, the OS, every store scanned (their own `[store:<id>]` lines follow), the
--- sign-ins as yes/no; always: the settings the frontend sends (yes/no and numbers only). Every part is already free of names,
--- paths, tokens and ids (AGENTS rule 7). Returns the number of lines it wrote.
function M.log_report(settings, full)
  local n = 0
  local function say(s) n = n + 1 logger:info("[report] " .. s) end
  if full ~= false then
    local pv = { name = "?", version = "?" }
    pcall(function() pv = require("plugin_version").get() end)
    say("steam-cartridges stores " .. tostring(pv.version) .. " os=" .. tostring(require("platform").os_name()) .. " lua=" .. tostring(jit and jit.version or "plain"))
    -- Linux reports: what decides whether folders are found (booleans and counts only, guardrail 23 / plugins.md 8.2)
    pcall(function()
      local h = (M.deps.host or require("platform").host_summary)()
      local w = require("tp_log").where()
      say(string.format("host os=%s flatpak=%s home=%s xdg-config=%s xdg-data=%s user-roots=%d logdir=%s log-writable=%s", tostring(h.os),
        tostring(h.flatpak), tostring(h.home), tostring(h.xdg_config), tostring(h.xdg_data), h.roots or 0, tostring(w.via), tostring(w.writable)))
    end)
    local more = M.deps.more_local or require("store_more_local")
    for _, id in ipairs(more.IDS) do
      local c = 0
      pcall(function() c = #more.scan(id) end)
      say(string.format("store %s installed=%d", id, c))
    end
    pcall(function() say("store rockstar installed=" .. #rockstar_installed()) end)
    pcall(function() (M.deps.ea_local or require("store_ea_local")).scan() end)
    local acc, exo_svcs = {}, {}
    pcall(function() acc.xbox = require("xbox_live").status().signed_in == true end)
    pcall(function() acc.gog = require("gog_web").status().signed_in == true end)
    pcall(function() acc.ubisoft = require("ubisoft_web").status().signed_in == true end)
    pcall(function()
      local st = require("exophase_web").status()
      acc.exophase = st.configured == true
      if type(st.services) == "table" then exo_svcs = st.services end
    end)
    say(string.format("signed in: xbox=%s gog=%s ubisoft=%s exophase=%s", tostring(acc.xbox), tostring(acc.gog), tostring(acc.ubisoft), tostring(acc.exophase)))
    if acc.exophase then
      say(string.format("exophase services=%d (%s)", #exo_svcs, #exo_svcs > 0 and table.concat(exo_svcs, ",") or "none"))
    end
  end
  if type(settings) == "table" then
    local keys = {}
    for k, v in pairs(settings) do
      if (type(v) == "boolean" or type(v) == "number") and tostring(k):match("^[%w_%.%-]+$") then keys[#keys + 1] = k .. "=" .. tostring(v) end
    end
    table.sort(keys)
    say((full ~= false and "settings: " or "settings changed: ") .. table.concat(keys, " "))
  end
  return n
end

--- Phase 11 (EXPERIMENTAL): a Ubisoft shortcut's achievements after the Ubisoft sign-in, or via Exophase fallback. { set } or { reason }.
function M.ubisoft_achievements(appid)
  local more = M.deps.more_local or require("store_more_local")
  local e = entry_of(appid)
  if not e then return { reason = "no shortcut" } end
  local g = M.more_match("ubisoft", e, more.scan("ubisoft"))
  if not g then return { reason = "not a Ubisoft game" } end
  local web = M.deps.ubisoft_web or require("ubisoft_web")
  if web.status().signed_in then
    local set, why = web.achievements(g.key, g.title)
    if set then return { set = set, via = "web" } end
    local exo = M.deps.exophase_web or require("exophase_web")
    if exo.status().configured then
      local eset = exo.achievements("ubisoft", g.title)
      if eset then return { set = eset, via = "exophase" } end
    end
    return { reason = tostring(why) }
  end
  local exo = M.deps.exophase_web or require("exophase_web")
  if exo.status().configured then
    local set, why = exo.achievements("ubisoft", g.title)
    if set then return { set = set, via = "exophase" } end
    return { reason = tostring(why) }
  end
  return { reason = "not signed in" }
end

--- An EA shortcut's achievements via the player's public Exophase profile. { set } or { reason }.
function M.ea_achievements(appid)
  local more = M.deps.more_local or require("store_more_local")
  local e = entry_of(appid)
  if not e then return { reason = "no shortcut" } end
  local g = M.more_match("ea", e, more.scan("ea"))
  if not g then return { reason = "not an EA game" } end
  local exo = M.deps.exophase_web or require("exophase_web")
  if not exo.status().configured then return { reason = "exophase not configured" } end
  local set, why = exo.achievements("ea", g.title)
  if not set then return { reason = tostring(why) } end
  return { set = set, via = "exophase" }
end

--- A Battle.net shortcut's achievements via the player's public Exophase profile. { set } or { reason }.
function M.battlenet_achievements(appid)
  local more = M.deps.more_local or require("store_more_local")
  local e = entry_of(appid)
  if not e then return { reason = "no shortcut" } end
  local g = M.more_match("battlenet", e, more.scan("battlenet"))
  if not g then return { reason = "not a Battle.net game" } end
  local exo = M.deps.exophase_web or require("exophase_web")
  if not exo.status().configured then return { reason = "exophase not configured" } end
  local set, why = exo.achievements("battlenet", g.title)
  if not set then return { reason = tostring(why) } end
  return { set = set, via = "exophase" }
end

--- The shortcuts that run a game of one of the more stores: { appids }.
function M.more_shortcuts(id)
  local more = M.deps.more_local or require("store_more_local")
  if not more.adapters[id] then return {} end
  local games = more.scan(id)
  local out = {}
  if #games == 0 then return out end
  for _, e in ipairs(all_entries()) do
    if M.more_match(id, e, games) then out[#out + 1] = unsigned(e.appid) end
  end
  return out
end

--- The shortcuts that run a GOG game (Phase 8 push list): { appids }.
function M.gog_shortcuts()
  local more = M.deps.more_local or require("store_more_local")
  local games = more.scan("gog")
  local out = {}
  if #games == 0 then return out end
  for _, e in ipairs(all_entries()) do
    if M.more_match("gog", e, games) then out[#out + 1] = unsigned(e.appid) end
  end
  return out
end

function M.xbox_running(appid)
  local entry = entry_of(appid)
  local copy = entry and M.detect(entry)
  if not copy or copy.kind ~= "xbox" then return { xbox = false } end
  for _, g in ipairs(installed().xbox) do
    if g.pfn and copy.pfn and g.pfn:lower() == copy.pfn:lower() then
      return { xbox = true, running = root_running(g.root) }
    end
  end
  return { xbox = true, running = false }
end

--- Is this shortcut a game of any store (Epic, Xbox, Rockstar, GOG, Ubisoft, EA ...), and for Xbox whether its process runs
--- (the notification mute, ADR-0065 and its general form: one switch for every store). Local data only.
--- { store = false } | { store = true, kind, running? } (`running` only for Xbox, whose games leave Steam's process tree).
function M.store_running(appid)
  local entry = entry_of(appid)
  if not entry then return { store = false } end
  local x = M.xbox_running(appid)
  if x.xbox then return { store = true, kind = "xbox", running = x.running } end
  if M.detect(entry) then return { store = true, kind = "epic" } end
  local ok_rs, rs = pcall(function()
    local games = rockstar_installed()
    return #games > 0 and rockstar_local().match(entry, games)
  end)
  if ok_rs and rs then return { store = true, kind = "rockstar" } end
  local more = M.deps.more_local or require("store_more_local")
  for _, id in ipairs(more.IDS) do
    local ok, hit = pcall(function()
      local games = more.scan(id)
      return #games > 0 and more.adapters[id].match(entry, games)
    end)
    if ok and hit then return { store = true, kind = id } end
  end
  return { store = false }
end

--- Offline store match for one shortcut entry (used by Library Setup certainty & detect).
--- Returns { kind, key, title, by } or nil.
function M.match_entry(entry)
  if type(entry) ~= "table" then return nil end
  local ok_c, c = pcall(M.copy_of, entry)
  if ok_c and type(c) == "table" and c.kind then
    return {
      kind = c.kind,
      key = tostring(c.pfn or c.appName or c.titleId or ""),
      title = tostring(c.title or entry.name or ""),
      by = tostring(c.via or "shortcut"),
    }
  end
  local ok_rs, rs = pcall(function()
    local games = rockstar_installed()
    return #games > 0 and rockstar_local().match(entry, games)
  end)
  if ok_rs and type(rs) == "table" then
    return { kind = "rockstar", key = tostring(rs.key or rs.titleId or ""), title = tostring(rs.title or entry.name or ""), by = "folder" }
  end
  local more = M.deps.more_local or require("store_more_local")
  for _, id in ipairs(more.IDS) do
    local ok, hit, via = pcall(function()
      local games = more.scan(id)
      if #games == 0 then return nil end
      return M.more_match(id, entry, games)
    end)
    if ok and type(hit) == "table" then
      return { kind = id, key = tostring(hit.key or ""), title = tostring(hit.title or entry.name or ""), by = tostring(via or "shortcut") }
    end
  end
  local l = entry.appid and links.of(unsigned(entry.appid)) or nil
  if l and l.kind then
    return { kind = l.kind, key = tostring(l.key or ""), title = tostring(entry.name or ""), by = tostring(l.by or "linked") }
  end
  return nil
end

return M
