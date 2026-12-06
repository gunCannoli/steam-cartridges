--- Third-party stores (ADR-0056): what the settings panel's Third-party section and the auto-add use.
---   StoreInstalledGames  every installed Epic and Xbox game, and whether the library has a shortcut for it
---   StoreAutoAdded       auto-add (or the panel's Add) made a shortcut for a game: never auto-add it again (ADR-0070)
---   StoreAddedShortcuts  the shortcuts auto-add made for one store that are still in the library (ADR-0109)
---   StoreAccounts        whether an Epic account was found on this PC (and whether its achievements are private),
---                        and whether an Xbox account is signed in (its gamertag). Never a token or an account id.
---   XboxSignInStart / XboxSignInPoll / XboxSignOut   the device-code sign-in (xbox_live.lua)
---   StoreEpicLaunchShortcuts / StoreEpicPrelaunch / StoreEpicReap   the Epic Steam Overlay Workaround (store_launch.lua, ADR-0057)
---   StoreXboxRepairs     U0 Xbox shortcuts to repoint after an app update (ADR-0058)
---   StoreXboxRunning     is this shortcut an Xbox game, and is it running (ADR-0065)
---   StoreRunning         is this shortcut a game of any store (the notification mute)
---   StoreLibraryCopies   every shortcut that is an Epic or Xbox copy (pushed to steam-cartridges at start-up, ADR-0067)
---   StoreGameData        a copy's Game Info, media and achievements, for the frontend to push (ADR-0067)

local core          = require("rpc")
local store_service = require("store_service")
local xbox_live     = require("xbox_live")
local epic_local    = require("store_epic_local")
local copies        = require("store_copies_store")
local store_launch  = require("store_launch")

local method = core.method
local logger = require("logger")

local RPC = {}

--- { allowXbox? }: the installed games (store_service.installed_games).
RPC.StoreInstalledGames = method("StoreInstalledGames", function(data)
  local res = store_service.installed_games({ allowXbox = data.allowXbox ~= false, allowEpic = data.allowEpic ~= false,
    more = type(data.more) == "table" and data.more or {} })
  for _, list in pairs(type(res) == "table" and res or {}) do
    if type(list) == "table" and list[1] ~= nil then store_service.tag_noise(list) end
  end
  return res
end)

--- { kind }: the shortcuts auto-add made for that store, still in the library (ADR-0109: the Epic removal offer).
RPC.StoreAddedShortcuts = method("StoreAddedShortcuts", function(data)
  local list = store_service.added_shortcuts(tostring(data.kind or ""))
  logger:info("[store:" .. tostring(data.kind) .. "] added shortcuts still in the library: " .. #list)
  return { shortcuts = list }
end)

--- { kind, key, appid, title }: remember a game a shortcut was made for (auto_added_store).
RPC.StoreAutoAdded = method("StoreAutoAdded", function(data)
  return { ok = require("auto_added_store").record(data.kind, data.key, data.appid, data.title) }
end)

--- { appid, kind, key, by }: ADR-0117, a user's own shortcut matches a store game (by name or a launch link): link it, so
--- its Game Info, art and achievements come from that store. The shortcut is not changed.
RPC.StoreLinkShortcut = method("StoreLinkShortcut", function(data)
  local ok = require("shortcut_links").link(tonumber(data.appid), tostring(data.kind or ""), tostring(data.key or ""), tostring(data.by or "name"))
  logger:info(string.format("[store:%s] linked a user shortcut appid=%s by=%s ok=%s", tostring(data.kind), tostring(tonumber(data.appid)), tostring(data.by or "name"), tostring(ok)))
  return { ok = ok }
end)

--- { appid }: the store game a shortcut is linked to (ADR-0117; by = "user" from the Cartridge page), { link = { kind, key,
--- by } } or { link = nil }.
RPC.StoreShortcutLink = method("StoreShortcutLink", function(data)
  return { link = require("shortcut_links").of(tonumber(data.appid)) }
end)

--- { appid }: undo a link (the Cartridge page's Unlink). The shortcut itself was never changed. { ok }.
RPC.StoreUnlinkShortcut = method("StoreUnlinkShortcut", function(data)
  local ok = require("shortcut_links").unlink(tonumber(data.appid))
  logger:info(string.format("[store] unlinked a shortcut appid=%s ok=%s", tostring(tonumber(data.appid)), tostring(ok)))
  return { ok = ok }
end, { user_action = true })

--- {}: ADR-0118, the shortcuts this plugin made for Xbox games that are not installed (store_service.heal_plan).
RPC.StoreHealPlan = method("StoreHealPlan", function(_)
  return store_service.heal_plan()
end)

--- { entries }: ADR-0118, the heal's records, written before anything is removed (heal_backup). { ok }.
RPC.StoreHealBackup = method("StoreHealBackup", function(data)
  local ok = require("heal_backup").append(type(data.entries) == "table" and data.entries or {})
  if not ok then logger:warn("[heal] backup write ok=false: nothing is removed this start") end
  return { ok = ok }
end)

--- {}: ADR-0118, the heal version that finished cleanly ({ version = 0 } when never).
RPC.StoreHealState = method("StoreHealState", function(_)
  return require("heal_state").get()
end)

--- { version, removed }: ADR-0118, a heal version finished cleanly; later starts skip it.
RPC.StoreHealDone = method("StoreHealDone", function(data)
  local ok = require("heal_state").set(tonumber(data.version), tonumber(data.removed))
  logger:info(string.format("[heal] recorded version=%s ok=%s", tostring(tonumber(data.version)), tostring(ok)))
  return { ok = ok }
end)

--- { appid }: the plugin removed a shortcut it made ("Installed games only"): it leaves the made-by-this-plugin list.
RPC.StoreShortcutRemoved = method("StoreShortcutRemoved", function(data)
  return { ok = require("auto_added_store").forget_made(tonumber(data.appid)) }
end)

RPC.StoreAccounts = method("StoreAccounts", function(_)
  local epic_seen = copies.lookup("epic:account") or {}
  return {
    epic = { found = epic_local.account_id() ~= nil, private = epic_seen.private == true },
    xbox = xbox_live.status(),
    gog = require("gog_web").status(),
    ubisoft = (function()
      local st = require("ubisoft_web").status()
      -- 0.2.0: whether Ubisoft Connect is on this PC (achievements come only for games installed through it)
      local ok, av = pcall(function() return require("store_more_local").adapters.ubisoft.available() end)
      st.launcher = ok and type(av) == "table" and av.launcher == true
      return st
    end)(),
    exophase = require("exophase_web").status(),
  }
end)

--- Exophase public profile (exophase_web.lua): no sign-in or password, never expires.
--- Serves EA & Battle.net achievements and acts as a fallback for Xbox, Epic, GOG and Ubisoft.
RPC.ExophaseSetUser = method("ExophaseSetUser", function(data)
  return require("exophase_web").set_user(tostring(data.username or ""))
end, { user_action = true })
RPC.ExophaseClearUser = method("ExophaseClearUser", function(_)
  return require("exophase_web").clear_user()
end)
--- ADR-0123: rarity for one of the core's emulator trophy lists from Exophase's public pages (no account). Never an error
--- the frontend must handle: { ok = false, reason } when Exophase has no certain match, is paused or down.
RPC.ExophaseRarity = method("ExophaseRarity", function(data)
  local res, why = require("exophase_rarity").lookup({
    title = data.title, alt_title = data.alt_title, platform = data.platform, achievements = type(data.achievements) == "table" and data.achievements or {},
  })
  if not res then return { ok = false, reason = tostring(why or "none") } end
  return { ok = true, rarity = res.rarity, matched = res.matched, total = res.total, cached = res.cached }
end)
RPC.StoreEaAchievements = method("StoreEaAchievements", function(data)
  return store_service.ea_achievements(tonumber(data.appid))
end)
RPC.StoreBattlenetAchievements = method("StoreBattlenetAchievements", function(data)
  return store_service.battlenet_achievements(tonumber(data.appid))
end)
--- Hand-linked Exophase games: try Exophase public profile first, then fall back to Xbox Live if Xbox-linked.
RPC.StoreExophaseLinkedUnlocks = method("StoreExophaseLinkedUnlocks", function(data)
  local req = {
    exophase_url = tostring(data and data.exophase_url or ""),
    slug = tostring(data and data.slug or ""),
    title = tostring(data and data.title or ""),
    platform = type(data and data.platform) == "string" and data.platform or nil,
  }
  local exo = require("exophase_web")
  local res, err = nil, "not configured"
  if exo.status().configured then
    res, err = exo.unlocks_for_linked(req)
    if res and res.ok then return res end
  end
  local plat = tostring(req.platform or ""):lower()
  local slug = req.slug:lower()
  if plat:find("xbox", 1, true) or slug:find("%-xbox") then
    local xbl = require("xbox_live")
    if xbl.status().signed_in then
      local tid = xbl.find_title_by_name(req.title)
      if tid then
        local xres, xerr = xbl.achievements(tid)
        if xres and type(xres.unlocks) == "table" then
          local unlocks = {}
          for id, at in pairs(xres.unlocks) do unlocks[tostring(id)] = tonumber(at) or 0 end
          return { ok = true, via = "xbox-live", unlocks = unlocks, achievements = xres.achievements }
        end
        err = xerr or err
      else
        err = "not in xbox history"
      end
    end
  end
  return { ok = false, reason = tostring(err or "unavailable") }
end)

--- Phase 11: GOG's sign-in (gog_web.lua). The panel opens `url` in a Steam browser window and sends back the page it lands on.
RPC.GogSignInUrl = method("GogSignInUrl", function(_)
  return { url = require("gog_web").login_url() }
end, { user_action = true })
RPC.GogSignInFinish = method("GogSignInFinish", function(data)
  return require("gog_web").sign_in_finish(tostring(data.url or ""))
end, { user_action = true })
RPC.GogSignOut = method("GogSignOut", function(_)
  return require("gog_web").sign_out()
end)

--- Phase 11: Ubisoft's sign-in (ubisoft_web.lua). The password is passed on once and never kept or logged.
RPC.UbisoftSignIn = method("UbisoftSignIn", function(data)
  return require("ubisoft_web").sign_in(data.email, data.password)
end, { user_action = true })
RPC.UbisoftSignIn2fa = method("UbisoftSignIn2fa", function(data)
  return require("ubisoft_web").sign_in_2fa(data.ticket, data.code)
end, { user_action = true })
RPC.UbisoftSignOut = method("UbisoftSignOut", function(_)
  return require("ubisoft_web").sign_out()
end)
RPC.StoreUbisoftAchievements = method("StoreUbisoftAchievements", function(data)
  return store_service.ubisoft_achievements(tonumber(data.appid))
end)
--- { settings, full }: the [report] block of the log file (store_service.log_report), at start-up and when a setting changes.
RPC.StoreLogReport = method("StoreLogReport", function(data)
  return { lines = store_service.log_report(type(data.settings) == "table" and data.settings or nil, data.full ~= false, data.part) }
end)

--- { level, text }: a warning or error the frontend raised, into the log file (the testers send that file, not Steam's console).
--- Paths are taken out, the text is cut, and only the first 200 lines per session are kept.
local ui_lines = 0
RPC.StoreLogLine = method("StoreLogLine", function(data)
  -- the frontend budgets its own lines (150 notes, 300 warnings, 300 errors); this is the last guard against a runaway loop
  if ui_lines >= 800 then return { ok = false } end
  ui_lines = ui_lines + 1
  if ui_lines == 800 then
    pcall(function() require("plog").event("tp-ui", "WARN 800 lines this session: later ones are dropped") end)
    return { ok = false }
  end
  local level = data.level == "error" and "ERROR" or data.level == "info" and "INFO" or "WARN"
  local text = require("tp_log").scrub(tostring(data.text or ""):sub(1, 300))
  pcall(function() require("plog").event("tp-ui", level .. " " .. text) end)
  return { ok = true }
end)

--- { appid }: the icons already fixed or found square for this shortcut (icon_cache).
RPC.StoreIconCache = method("StoreIconCache", function(data)
  return { entries = require("icon_cache").get(tonumber(data.appid)) }
end)

--- { appid, entries }: remember icons the frontend fixed (icon_cache.put); answers every stored entry (a fixed PNG is
--- now its file address, ADR-0126).
RPC.StoreIconCachePut = method("StoreIconCachePut", function(data)
  local cache = require("icon_cache")
  local kept = cache.put(tonumber(data.appid), data.entries)
  local entries, files = cache.get(tonumber(data.appid)), 0
  for _, v in pairs(entries) do if require("icon_files").is_url(v) then files = files + 1 end end
  logger:info("[store] icon cache appid=" .. tostring(tonumber(data.appid)) .. " entries kept=" .. kept .. " files=" .. files)
  return { kept = kept, entries = entries }
end)

RPC.StoreMoreShortcuts = method("StoreMoreShortcuts", function(data)
  return { appids = store_service.more_shortcuts(tostring(data.id or "")) }
end)

RPC.XboxSignInStart = method("XboxSignInStart", function(_)
  return xbox_live.sign_in_start()
end, { user_action = true })

--- { device_code }: one poll; the frontend waits `interval` seconds between polls.
RPC.XboxSignInPoll = method("XboxSignInPoll", function(data)
  return xbox_live.sign_in_poll(data.device_code)
end, { user_action = true })

RPC.XboxSignOut = method("XboxSignOut", function(_)
  return xbox_live.sign_out()
end)

--- {}: the U0 Xbox shortcuts whose exe is an older version's (ADR-0058), with the current exe and start folder.
RPC.StoreXboxRepairs = method("StoreXboxRepairs", function(_)
  return { repairs = store_service.xbox_repairs() }
end)

--- { appid }: { xbox, running? } for the notification mute (store_service.xbox_running, ADR-0065).
RPC.StoreXboxRunning = method("StoreXboxRunning", function(data)
  return store_service.xbox_running(tonumber(data.appid))
end)

--- { appid }: { store, kind?, running? }: is the shortcut a game of any store (the notification mute, every store).
RPC.StoreRunning = method("StoreRunning", function(data)
  return store_service.store_running(tonumber(data.appid))
end)

--- { allowEpic?, allowXbox? }: { copies = { { appid, kind } } }. Local data only.
RPC.StoreLibraryCopies = method("StoreLibraryCopies", function(data)
  return { copies = store_service.library_copies({ allowEpic = data.allowEpic, allowXbox = data.allowXbox }) }
end)

--- { appid, allowEpic?, allowXbox?, achievements? }: what steam-cartridges needs about a copy (store_service.game_data).
RPC.StoreGameData = method("StoreGameData", function(data)
  return store_service.game_data(tonumber(data.appid), {
    allowEpic = data.allowEpic, allowXbox = data.allowXbox, achievements = data.achievements, metadata = data.metadata,
  })
end)

--- {}: the shortcuts that are an Epic copy started through the launcher link (the ones held at Play).
RPC.StoreEpicLaunchShortcuts = method("StoreEpicLaunchShortcuts", function(_)
  return { appids = store_service.epic_launcher_shortcuts() }
end)

--- { appid, heldAt }: just before Steam launches the shortcut; closes a running Epic launcher for an Epic launcher-link copy.
--- heldAt (ms) is when Steam's Play was held: a request that waited in the queue too long closes nothing.
RPC.StoreEpicPrelaunch = method("StoreEpicPrelaunch", function(data)
  return store_launch.prelaunch(tonumber(data.appid), tonumber(data.heldAt))
end)

--- { appid, act = "start" | "tick" | "stop" }: the reaper that ends the launcher after the game.
RPC.StoreEpicReap = method("StoreEpicReap", function(data)
  return store_launch.reap(tonumber(data.appid), tostring(data.act or "tick"))
end)

--- { appid }: Install for a not-installed store game (ADR-0107): opens the store's page for it. { ok, via, kind? }.
RPC.StoreInstallAction = method("StoreInstallAction", function(data)
  local act = store_service.install_action(tonumber(data.appid))
  if not act then
    logger:info("[store] install-request via=none ok=false (no store game behind the shortcut)")
    return { ok = false, via = "none" }
  end
  local platform = require("platform")
  local windir = platform.is_windows() and (platform.getenv("SystemRoot") or platform.getenv("windir")) or nil
  if not windir or windir == "" then
    logger:info("[store:" .. act.kind .. "] install-request " .. act.key .. " via=uri ok=false (not on this OS)")
    return { ok = false, via = "uri", kind = act.kind }
  end
  local cmd = act.exe and (act.exe .. " " .. act.args) or ('"' .. windir .. '\\explorer.exe" "' .. act.uri .. '"')
  -- No cmd.exe: `run` wrapped this in `cmd /c "explorer.exe" "<uri>" > file`, which cmd mis-parses (Install did nothing, 2026-11-19).
  local started, err = require("silent_exec").spawn(cmd)
  local via = act.exe and "launcher" or "uri"
  logger:info("[store:" .. act.kind .. "] install-request " .. act.key .. " via=" .. via .. " ok=" .. tostring(started == true) .. (err and (" (" .. err .. ")") or ""))
  return { ok = started == true, via = via, kind = act.kind }
end)

-- ADR-0118: nothing reads an account's owned games for auto-add or greyed shortcuts. ADR-0129: one read-only call, on demand,
-- for the Cartridge page's Xbox link popup (it lists what the signed-in account owns but has not installed, to link by hand).
--- {}: the signed-in Xbox account's PC games that are not installed here ({ games = { { key, title, inLibraryAs? } }, signedIn, error? }).
RPC.StoreOwnedXbox = method("StoreOwnedXbox", function(_)
  local res = store_service.owned_xbox({})
  logger:info(string.format("[store:xbox] owned list for the link popup: signed-in=%s games=%d", tostring(res.signedIn == true), #(res.games or {})))
  return res
end)

--- { appid }: Phase 8 (EXPERIMENTAL) GOG unlocks from Galaxy's database (store_service.gog_achievements).
RPC.StoreGogAchievements = method("StoreGogAchievements", function(data)
  return store_service.gog_achievements(tonumber(data.appid))
end)

--- {}: the shortcuts that run a GOG game.
RPC.StoreGogShortcuts = method("StoreGogShortcuts", function(_)
  return { appids = store_service.gog_shortcuts() }
end)

return RPC
