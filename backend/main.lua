--- steam-cartridges - backend entry point.
---
--- Supplies the library grid with capture timestamps for non-Steam games.
---
--- The app detail page is not built here. Steam renders it from its own
--- components once the frontend restores the section and feeds Steam's own
--- store (ADR-0022), so the backend only supplies what Steam genuinely does
--- not have: evidence a shortcut was played, from its screenshot index.

-- Stability guardrail (ADR-0058): disable LuaJIT trace compiler to run strictly in the
-- fast handcrafted x86-64 bytecode interpreter.
-- In Millennium's 64-bit LuaVM host bridge (millennium.luavm64.exe), JIT-compiled traces
-- clobber non-volatile registers R14/R15 across the C++ boundary, corrupting the return
-- string buffer pointer and crashing with EXCEPTION_ACCESS_VIOLATION (0xC0000005) at 0x1087C.
if jit and jit.off then
  jit.off()
end

-- The plugin's own log file (plog.lua): installed before any other module, so each `require("logger")` below gets the tee.
require("plog").install()

local logger      = require("logger")
local millennium  = require("millennium")
local steam_paths = require("steam_paths")

local data_dir    = require("data_dir")
local migrate     = require("migrate")
local config      = require("web_config")
local metadata_db = require("web_metadata_db")

local RPC     = require("rpc")
local WEB_RPC = require("web_rpc")
local STORE_RPC = require("steam_store_rpc")
local ACH_RPC   = require("achievements_rpc")
local RECORD_RPC = require("record_rpc")
local PROVIDED_RPC = require("provided_rpc")
local RARITY_RPC = require("rarity_rpc")
local PACKS_RPC = require("packs_rpc")
local SETUP_RPC = require("setup_rpc")
local LIBRARY_RPC = require("library_rpc")
local SETTINGS_RPC = require("settings_rpc")
local RESET_RPC = require("reset_rpc")
local LOG_RPC = require("log_rpc")
local PLAYTIME_RPC = require("playtime_rpc")
local STORE_MODULES_RPC = require("store_rpc")

-- Library Setup gate (ADR-0086): the plugin fetches on its own only after the user ran setup; a call the user started
-- passes anyway (rpc.method's user_action). net knows nothing of setup; this is where the two meet.
require("net").gate = function() return require("setup_store").gate_open() end

-- Millennium exposes globals to the frontend as callable methods.
GetLibraryStats = RPC.GetLibraryStats
GetDiagnostics  = RPC.GetDiagnostics
GetMissingScreenshots = RPC.GetMissingScreenshots
TestServiceConnection = RPC.TestServiceConnection

-- Web metadata + artwork handlers keep their raw payload_json signatures.
GetStatus            = WEB_RPC.GetStatus
GetControllerInference = WEB_RPC.GetControllerInference
GetAutoRoutingProfiles = WEB_RPC.GetAutoRoutingProfiles
SaveServiceCredentials = WEB_RPC.SaveServiceCredentials

-- Steam Store bucket (P3). Flat files, prefixed names.
SteamStoreGetState       = STORE_RPC.SteamStoreGetState
SteamStoreGetMapping     = STORE_RPC.SteamStoreGetMapping
SteamStoreSetMapping     = STORE_RPC.SteamStoreSetMapping
SteamStoreClearMapping   = STORE_RPC.SteamStoreClearMapping
SteamStoreRejectSuggestion = STORE_RPC.SteamStoreRejectSuggestion
SteamStoreSearchCandidates = STORE_RPC.SteamStoreSearchCandidates
SteamStoreRecordArtwork  = STORE_RPC.SteamStoreRecordArtwork
SteamStoreSaveIcon       = STORE_RPC.SteamStoreSaveIcon
SteamStoreSgdbIcon       = STORE_RPC.SteamStoreSgdbIcon
SteamStoreRecordIcon     = STORE_RPC.SteamStoreRecordIcon

-- Native Achievements subsystem (P5).
CartridgesAchievementsUnlock       = ACH_RPC.CartridgesAchievementsUnlock
CartridgesAchievementsReset        = ACH_RPC.CartridgesAchievementsReset
CartridgesAchievementsResetSources = ACH_RPC.CartridgesAchievementsResetSources
CartridgesAchievementsSetDisabledGroups = ACH_RPC.CartridgesAchievementsSetDisabledGroups
CartridgesAchievementsGetRetroStatus = ACH_RPC.CartridgesAchievementsGetRetroStatus
CartridgesAchievementsGetNativePortsStatus = ACH_RPC.CartridgesAchievementsGetNativePortsStatus

-- Record facade (migration M4b; M5a adds GetAllRecords; M10 removed the uncalled GetGameRecord).
EnsureFresh    = RECORD_RPC.EnsureFresh
GetAllRecords  = RECORD_RPC.GetAllRecords
GetPlaytimes       = PLAYTIME_RPC.GetPlaytimes
RecordPlaySession  = PLAYTIME_RPC.RecordPlaySession
SetPlaytime        = PLAYTIME_RPC.SetPlaytime
SeedPlaytimes      = PLAYTIME_RPC.SeedPlaytimes
ReadOtherPlaytimes = PLAYTIME_RPC.ReadOtherPlaytimes
FinishPlaytimeImport = PLAYTIME_RPC.FinishPlaytimeImport
SaveCustomMetadata  = RECORD_RPC.SaveCustomMetadata
ClearCustomMetadata = RECORD_RPC.ClearCustomMetadata
SetAchievementSource = RECORD_RPC.SetAchievementSource
PreviewAchievementSource = RECORD_RPC.PreviewAchievementSource
PreviewExophaseSource    = RECORD_RPC.PreviewExophaseSource
ClearAchievementSource = RECORD_RPC.ClearAchievementSource
IgdbLink       = RECORD_RPC.IgdbLink
IgdbSearch     = RECORD_RPC.IgdbSearch
ScreenscraperLink   = RECORD_RPC.ScreenscraperLink
VndbLink       = RECORD_RPC.VndbLink
VndbSearch     = RECORD_RPC.VndbSearch
CheckUnlocks   = RECORD_RPC.CheckUnlocks
GetNewShortcuts = RECORD_RPC.GetNewShortcuts
MarkKnown      = RECORD_RPC.MarkKnown
-- Community media (features plan F2): ScreenScraper image bytes; the rest of the media part comes through EnsureFresh.
GetMediaImage  = RECORD_RPC.GetMediaImage
-- Manuals (features plan F2c): a ScreenScraper PDF, read in 1 MiB chunks.
GetManualChunk = RECORD_RPC.GetManualChunk
GetManualCover = RECORD_RPC.GetManualCover
SaveManualCover = RECORD_RPC.SaveManualCover
-- Downloaded media on disk (ADR-0051): drop the games not opened within the setting's days.
PruneMediaCache = RECORD_RPC.PruneMediaCache

-- Extensions push a game's data (ADR-0067: Game Info, media, achievements; Epic and Xbox from steam-cartridges-third-party).
ProvideGame         = PROVIDED_RPC.ProvideGame
ForgetProvidedGame  = PROVIDED_RPC.ForgetProvidedGame
FetchProvidedArt    = PROVIDED_RPC.FetchProvidedArt
ProvideAchievements = PROVIDED_RPC.ProvideAchievements
-- Rarity for emulator trophy lists from an extension (ADR-0123, core API 1.4.0: Exophase in steam-cartridges-third-party).
ListRaritySets       = RARITY_RPC.ListRaritySets
SetAchievementRarity = RARITY_RPC.SetAchievementRarity

-- Achievement packs (ADR-0081, ADR-0083): the Game Data editor's achievements block.
AchievementPacksList    = PACKS_RPC.AchievementPacksList
AchievementPacksExplain = PACKS_RPC.AchievementPacksExplain

-- Library Setup (ADR-0086): has the user run it; the setup window marks it done.
GetSetupState = SETUP_RPC.GetSetupState
SetSetupDone  = SETUP_RPC.SetSetupDone
-- Settings mirror (ADR-0090): the second copy the frontend falls back to when the Configuration API gives nothing back.
GetSettings  = SETTINGS_RPC.GetSettings
SaveSettings = SETTINGS_RPC.SaveSettings
ResetPluginData = RESET_RPC.ResetPluginData
DeleteGameMetadata = RESET_RPC.DeleteGameMetadata
ClientLog = LOG_RPC.ClientLog
SetSignedInAccount = LOG_RPC.SetSignedInAccount

LibraryScan   = LIBRARY_RPC.LibraryScan
LibraryDetect = LIBRARY_RPC.LibraryDetect
LibraryDetectAll = LIBRARY_RPC.LibraryDetectAll
ValidateGame  = LIBRARY_RPC.ValidateGame
ValidateAllProposed = LIBRARY_RPC.ValidateAllProposed

-- Third-party stores (merged from steam-cartridges-third-party).
StoreInstalledGames        = STORE_MODULES_RPC.StoreInstalledGames
StoreOwnedXbox             = STORE_MODULES_RPC.StoreOwnedXbox
StoreAccounts              = STORE_MODULES_RPC.StoreAccounts
StoreAutoAdded             = STORE_MODULES_RPC.StoreAutoAdded
StoreShortcutRemoved       = STORE_MODULES_RPC.StoreShortcutRemoved
StoreHealPlan              = STORE_MODULES_RPC.StoreHealPlan
StoreHealBackup            = STORE_MODULES_RPC.StoreHealBackup
StoreHealState             = STORE_MODULES_RPC.StoreHealState
StoreHealDone              = STORE_MODULES_RPC.StoreHealDone
StoreLinkShortcut          = STORE_MODULES_RPC.StoreLinkShortcut
StoreShortcutLink          = STORE_MODULES_RPC.StoreShortcutLink
StoreUnlinkShortcut        = STORE_MODULES_RPC.StoreUnlinkShortcut
StoreAddedShortcuts        = STORE_MODULES_RPC.StoreAddedShortcuts
StoreInstallAction         = STORE_MODULES_RPC.StoreInstallAction
StoreGogAchievements       = STORE_MODULES_RPC.StoreGogAchievements
StoreGogShortcuts          = STORE_MODULES_RPC.StoreGogShortcuts
GogSignInUrl               = STORE_MODULES_RPC.GogSignInUrl
GogSignInFinish            = STORE_MODULES_RPC.GogSignInFinish
GogSignOut                 = STORE_MODULES_RPC.GogSignOut
UbisoftSignIn              = STORE_MODULES_RPC.UbisoftSignIn
UbisoftSignIn2fa           = STORE_MODULES_RPC.UbisoftSignIn2fa
UbisoftSignOut             = STORE_MODULES_RPC.UbisoftSignOut
StoreUbisoftAchievements   = STORE_MODULES_RPC.StoreUbisoftAchievements
ExophaseSetUser            = STORE_MODULES_RPC.ExophaseSetUser
ExophaseClearUser          = STORE_MODULES_RPC.ExophaseClearUser
ExophaseRarity             = STORE_MODULES_RPC.ExophaseRarity
StoreEaAchievements        = STORE_MODULES_RPC.StoreEaAchievements
StoreBattlenetAchievements = STORE_MODULES_RPC.StoreBattlenetAchievements
StoreMoreShortcuts         = STORE_MODULES_RPC.StoreMoreShortcuts
StoreLogReport             = STORE_MODULES_RPC.StoreLogReport
StoreLogLine               = STORE_MODULES_RPC.StoreLogLine
StoreIconCache             = STORE_MODULES_RPC.StoreIconCache
StoreIconCachePut          = STORE_MODULES_RPC.StoreIconCachePut
XboxSignInStart            = STORE_MODULES_RPC.XboxSignInStart
XboxSignInPoll             = STORE_MODULES_RPC.XboxSignInPoll
XboxSignOut                = STORE_MODULES_RPC.XboxSignOut
StoreEpicLaunchShortcuts   = STORE_MODULES_RPC.StoreEpicLaunchShortcuts
StoreXboxRepairs           = STORE_MODULES_RPC.StoreXboxRepairs
StoreXboxRunning           = STORE_MODULES_RPC.StoreXboxRunning
StoreRunning               = STORE_MODULES_RPC.StoreRunning
StoreLibraryCopies         = STORE_MODULES_RPC.StoreLibraryCopies
StoreGameData              = STORE_MODULES_RPC.StoreGameData
StoreEpicPrelaunch         = STORE_MODULES_RPC.StoreEpicPrelaunch
StoreEpicReap              = STORE_MODULES_RPC.StoreEpicReap

local function on_load()
  -- Resolve paths eagerly so a misconfigured install shows up in the log at
  -- startup rather than on the first page view.
  local paths, err = steam_paths.resolve()
  if not paths then
    logger:error("could not resolve Steam paths: " .. tostring(err))
  end

  -- Self-check (P0 T5: dotted require / cwd behaviour is unverified, so the
  -- backend uses a flat layout). Log what the runtime actually resolves.
  logger:info("self-check: package.path=" .. tostring(package.path))
  local ok_cwd, cwd = pcall(function() return require("fs").current_path() end)
  logger:info("self-check: cwd=" .. tostring(ok_cwd and cwd or "unavailable")
    .. ", data_dir=" .. tostring(data_dir.path()))

  -- What a bug report needs first: which plugin this is, where things are and which services are set up (yes/no, never a value).
  local plog = require("plog")
  local function yn(v) return v and "yes" or "no" end
  local ok_v, mver = pcall(function() return millennium.version() end)
  local ok_pv, pv = pcall(function() return require("plugin_version").get() end)
  if not ok_pv or type(pv) ~= "table" then pv = { name = "unknown", version = "unknown" } end
  plog.event("startup", string.format("plugin=%s %s os=%s millennium=%s steam=%s data_dir=%s log=%s",
    tostring(pv.name), tostring(pv.version), require("platform").os_name(),
    tostring(ok_v and mver or "unknown"), tostring(paths and paths.root), data_dir.path(), plog.path()))
  -- The machine (OS build, CPUs, memory, language): pinned with the other header lines, no name of the user or the PC.
  pcall(function() plog.event("system", require("host_tools").system()) end)
  -- The Steam client build: a UI bug (render error, a missing section) follows the build, and the log never said which one ran.
  pcall(function() plog.event("system", require("host_tools").steam_client(paths and paths.root)) end)
  -- RetroAchievements also works through an emulator login, not just .env: the status is read once for both lines.
  local ok_emu, emu_status = pcall(function() return require("retroachievements").get_emulator_status() end)
  if not ok_emu or type(emu_status) ~= "table" then emu_status = {} end
  local emu_list = emu_status.emulators or emu_status
  if type(emu_list) ~= "table" then emu_list = {} end
  local ra_login = yn(config.get_retroachievements_credentials())
  for _, e in ipairs(emu_list) do
    if type(e) == "table" and e.authenticated then ra_login = "yes" end
  end
  plog.event("startup", string.format("credentials: igdb=%s screenscraper=%s steamgriddb=%s retroachievements=%s ra_login=%s; shortcuts=%s",
    yn(config.get_twitch_credentials()), yn(config.get_screenscraper_credentials()), yn(config.get_api_key()),
    yn(config.get_retroachievements_credentials()), ra_login,
    tostring(paths and paths.shortcuts and #(require("shortcuts").parse(paths.shortcuts) or {}) or "unknown")))

  -- Can the data folder be written? Settings, answers and fetched data all live there; the path comes from
  -- millennium.steam_path(), never a hardcoded Steam folder, so a read-only install (Program Files) shows up here.
  do
    local probe = data_dir.file(".write-test")
    local okw = pcall(function() return require("utils").write_file(probe, "ok") end)
    local back = okw and require("utils").read_file(probe)
    pcall(function() os.remove(probe) end)
    plog.event("startup", "data folder writable: " .. ((okw and back == "ok") and "yes" or "NO (settings and fetched data cannot be saved)"))
  end

  -- What a shared log should say about the setup: which emulators and native ports are found, and how the plugin is configured
  -- (booleans and counts only: no name, key, path or rule text).
  pcall(function()
    local parts = {}
    for _, e in ipairs(emu_list) do
      if type(e) == "table" then
        parts[#parts + 1] = string.format("%s=%s", tostring(e.name):gsub("[^%w]+", ""):lower(), e.authenticated and "signed-in" or e.detected and "found" or "not-found")
      end
    end
    plog.event("startup", "emulators: " .. table.concat(parts, ", "))
  end)
  -- Per emulator the shortcuts use: is its log set to record unlocks, which log files exist, and whether unlocks arrive
  -- from the log while you play or only from the RetroAchievements profile check (ADR-0133).
  pcall(function()
    local list = paths and paths.shortcuts and require("shortcuts").parse(paths.shortcuts) or {}
    local ra_on = require("retroachievements").enabled()
    local lines = require("achievements_observer").emulator_setup_lines(list, ra_on)
    if #lines == 0 then plog.event("emulators", "setup: no shortcut runs a known emulator") end
    for _, line in ipairs(lines) do plog.event("emulators", "setup: " .. line) end
  end)
  pcall(function()
    local parts = {}
    for _, p in ipairs(require("native_ports").status(require("registry").entries() or {})) do
      parts[#parts + 1] = string.format("%s=%d", tostring(p.id), p.detected)
    end
    plog.event("startup", "native ports (games launching each): " .. table.concat(parts, ", "))
  end)
  -- Every option in the settings panel, as flags and counts (settings_summary.lua: no pattern, name, key or path).
  pcall(function()
    local lines = require("settings_summary").lines(require("settings_store").get_all())
    for _, line in ipairs(lines) do plog.event("startup", line) end
  end)

  -- What this host is and offers (distro, Flatpak, Steam Deck, curl / libcurl): answers the open Linux questions from a shared log.
  pcall(function()
    plog.event("host", require("host_tools").report())
    local plat = require("platform")
    if not plat.is_windows() then
      local roots = plat.user_roots()
      plog.event("host", string.format("user folders searched for emulator files: %d (config, data, Documents, home, Flatpak apps)", #roots))
    end
  end)

  -- Keys an earlier version protected (ADR-0099) are written back as plain text, once (ADR-0103); the `.env` is private to its owner on Linux.
  pcall(function()
    local r = require("web_config").protect_existing()
    plog.event("startup", string.format("credentials: kept in the .env (%d converted back from a protected store now, %d could not be opened)", r.converted, r.left))
    local okp, perr = require("host_tools").private_file(require("data_dir").file(".env"))
    if not require("platform").is_windows() then
      plog.event("startup", okp and "the .env is readable by its owner only (chmod 600)" or ("could not restrict the .env to its owner: " .. tostring(perr)))
    end
  end)

  -- Why a library can look empty: is the file there, did it read, how many shortcuts, and how many had no appid of their own (Linux tools).
  do
    local sp = paths and paths.shortcuts
    local okf, there = pcall(function() return sp and require("fs").is_file(sp) end)
    local list, read_err = {}, nil
    if okf and there then
      local okp, parsed, perr = pcall(require("shortcuts").parse, sp)
      if okp and type(parsed) == "table" then list = parsed
      elseif not okp then read_err = tostring(parsed)
      else read_err = tostring(perr or "unreadable") end
    end
    local derived = 0
    for _, e in ipairs(list) do if type(e) == "table" and e.appid_derived then derived = derived + 1 end end
    plog.event("startup", string.format("shortcuts file: %s (%s); entries=%d, without an appid of their own=%d%s",
      tostring(sp), okf and there and "found" or "NOT FOUND", #list, derived,
      read_err and ("; READ ERROR: " .. read_err) or ""))
    -- Which of Steam's own files looked wrong (a custom, portable or emulated install): counts and yes/no only. Each odd
    -- finding is its own WARN line so a report shows it without the reporter sending any file.
    pcall(function()
      local line, odd = steam_paths.diagnosis()
      plog.event("startup", line)
      for _, what in ipairs(odd) do logger:warn("[startup] steam folders: " .. what) end
    end)
  end

  -- What the plugin holds from earlier runs (counts only, never a title, id or value): a report answers
  -- "mapped but empty" vs "never fetched" without opening the data files. `new` seeds the known-shortcuts
  -- file on the first run, exactly as its first caller would.
  pcall(function()
    local function count(t) local n = 0 if type(t) == "table" then for _ in pairs(t) do n = n + 1 end end return n end
    local function len(v) return type(v) == "table" and #v or 0 end
    local st = require("steam_store_store").get_state()
    local new = require("registry").new_shortcuts()
    plog.event("startup", string.format("stored: mappings=%d, suggestions=%d, rejected=%d, achievements=%d, proposals=%d, choices=%d; new since last run=%d",
      count(type(st) == "table" and st.mappings), count(type(st) == "table" and st.suggestions),
      count(type(st) == "table" and st.rejected), len(require("achievements_store").shortcut_keys()),
      len(require("proposals_store").keys()), count(require("choices_store").all()), len(new)))
  end)

  -- Achievements by source (0.8.1): per source, games, lists not stored (built again on their next refresh) and unlocks.
  -- A report shows at once which sources this user's games use and whether any lost its list. Counts only.
  pcall(function()
    local sum = require("achievements_store").summary()
    local names = {}
    for src in pairs(sum) do names[#names + 1] = src end
    table.sort(names)
    local cells = {}
    for _, src in ipairs(names) do
      local c = sum[src]
      cells[#cells + 1] = string.format("%s=%d games (%d unlocks%s)", src, c.games, c.unlocks, c.missing > 0 and (", " .. c.missing .. " list(s) missing") or "")
    end
    plog.event("startup", "achievements by source: " .. (#cells > 0 and table.concat(cells, ", ") or "none"))
  end)

  -- Stored health (freshness.json): per part, how many games last ended in error vs unsupported. Counts only.
  pcall(function()
    local parts = { "identity", "metadata", "artwork", "media", "achievements" }
    local counts = require("fresh_policy").error_counts(parts)
    local cells = {}
    for _, part in ipairs(parts) do
      local c = type(counts) == "table" and counts[part] or nil
      cells[#cells + 1] = string.format("%s: %d error, %d unsupported",
        part, type(c) == "table" and c.error or 0, type(c) == "table" and c.unsupported or 0)
    end
    plog.event("startup", "stored health: " .. table.concat(cells, "; "))
  end)

  -- A migration failure logs and continues.
  local ok_m, err_m = pcall(migrate.run)
  if not ok_m then
    logger:error("migration failed: " .. tostring(err_m))
  end
  local ok_m2, err_m2 = pcall(migrate.run_v2)
  if not ok_m2 then
    logger:error("migration v2 failed: " .. tostring(err_m2))
  end
  local ok_mtp, err_mtp = pcall(function() return require("migrate_third_party").run() end)
  if not ok_mtp then
    logger:warn("third-party migration failed: " .. tostring(err_mtp))
  end

  if config.get_twitch_credentials() then
    logger:info("Game Metadata provider loaded (Twitch credentials configured).")
  else
    -- Not a warning: onboarding adds the keys minutes after the first start. The first IGDB lookup says so if they are still missing.
    logger:info("Game Metadata provider loaded (no Twitch credentials yet; IGDB lookups wait for them).")
  end
  logger:info("Metadata database contains " .. tostring(metadata_db.count()) .. " cached game(s).")

  millennium.ready()
  logger:info("Backend loaded.")

  -- Fix what an earlier version stored wrong, once per update (repairs.lua); after ready, so it never delays the backend.
  local ok_r, err_r = pcall(function() return require("repairs").run() end)
  if not ok_r then logger:warn("repair pass failed: " .. tostring(err_r)) end

  -- The gate, so a report answers "did it fetch before onboarding?": none | existing (stored data, onboarding pending) | setup (consent, onboarding pending) | onboarded.
  pcall(function()
    local st = require("setup_store").get()
    local gate = not st.done and "none" or st.onboarded and "onboarded" or st.why == "existing library" and "existing" or "setup"
    require("plog").event("startup", "setup gate: " .. gate .. (st.why and (" (" .. st.why .. ")") or "") .. string.format(", onboarding version %d of %d", st.version or 0, require("setup_store").ONBOARDING_VERSION))
  end)

  -- Forget shortcuts gone from the library for a week (ADR-0078); after ready, so it never delays the backend.
  local ok_p, err_p = pcall(function() return require("prune_removed").run() end)
  if not ok_p then logger:warn("pruning removed shortcuts failed: " .. tostring(err_p)) end
end

-- Startup reports that read the user's files (unlock files, shortcuts' sources). They run on the first frontend load,
-- not in on_load: a Lua error raised inside a C function (cjson's decode of an empty or broken file, a Millennium fs
-- call's argument check) during on_load crashes Millennium's Lua host when it answers the init request, even under
-- pcall (0.6.11-beta: a Dusklight shortcut with no portable data folder crashed every start). The same error in an RPC
-- or in on_frontend_loaded is harmless (checked live on v3.6.2 and v3.6.3-beta.1, 2026-11-07).
local late_reports_done = false
local function late_startup_reports()
  if late_reports_done then return end
  late_reports_done = true
  local plog = require("plog")
  -- Per shortcut that launches a port: were its unlock files found, and how many unlocks were read? A game whose
  -- achievements stay at 0 then shows "present=0" (custom data folder, another OS layout) instead of nothing.
  pcall(function()
    local ports = require("native_ports")
    for _, e in ipairs(require("registry").entries() or {}) do
      local port = ports.find(e.exe, e.launch_options)
      if port then
        local r = ports.unlock_report(port)
        plog.event("startup", string.format(
          "native port %s: unlock files known places=%d present=%d (first at place %d), found by name=%d, read=%d (%d bytes), unlocks=%d",
          tostring(port.def.id), r.known, r.present, r.first, r.found_by_name, r.parsed, r.bytes or 0, r.unlocks))
      end
    end
  end)
  -- A remembered "unsupported" for achievements is asked again when a source supports the shortcut now (its exe was
  -- re-pointed, a port or ROM appeared): the memo would otherwise hide the game's achievements for its whole TTL, and the
  -- background walk treats it as settled. One line per such game: which sources say yes, so a report shows why.
  pcall(function()
    local fresh = require("fresh_policy")
    local ach = require("ach_service")
    local ids = fresh.with_status("achievements", "unsupported")
    local again, gone = 0, 0
    for _, appid in ipairs(ids) do
      local r = ach.supports_report(appid)
      local any = false
      for _, name in ipairs(r.order) do if r[name] then any = true end end
      if not r.shortcut then
        gone = gone + 1
      else
        if any then
          fresh.forget_part(appid, "achievements")
          again = again + 1
        end
        plog.event("startup", string.format("achievements unsupported for game %d: %s (%s)", appid,
          any and "a source supports it now, asked again" or "still no source", ach.supports_text(r)))
      end
    end
    if #ids > 0 then
      plog.event("startup", string.format("achievements unsupported: %d stored, %d asked again, %d not in shortcuts.vdf", #ids, again, gone))
    end
  end)
end

local function on_frontend_loaded()
  logger:info("Frontend loaded.")
  pcall(late_startup_reports)
end

local function on_unload()
  -- The session in one line: how many requests each source answered, which sources are paused, and how many
  -- errors were logged. Counts and source names only.
  pcall(function()
    local stats = require("net").stats()
    local calls, failed, paused = {}, {}, {}
    if type(stats) == "table" and type(stats.http_calls) == "table" then
      for src, n in pairs(stats.http_calls) do calls[#calls + 1] = tostring(src) .. "=" .. tostring(n) end
    end
    table.sort(calls)
    if type(stats) == "table" and type(stats.failed) == "table" then
      for src, n in pairs(stats.failed) do failed[#failed + 1] = tostring(src) .. "=" .. tostring(n) end
    end
    table.sort(failed)
    if type(stats) == "table" and type(stats.paused) == "table" then
      for src in pairs(stats.paused) do paused[#paused + 1] = tostring(src) end
    end
    table.sort(paused)
    require("plog").event("shutdown", string.format("requests: %s; failed: %s; paused: %s; errors logged: %d",
      #calls > 0 and table.concat(calls, ", ") or "none",
      #failed > 0 and table.concat(failed, ", ") or "none",
      #paused > 0 and table.concat(paused, ", ") or "none", require("plog").error_count()))
  end)
  -- Guardrail 26: a write the spacing deferred reaches the disk before Steam closes
  pcall(function() require("achievements_store").flush() end)
  logger:info("Backend unloading.")
end

return {
  on_load = on_load,
  on_frontend_loaded = on_frontend_loaded,
  on_unload = on_unload,
}
