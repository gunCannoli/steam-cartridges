# Changelog

All notable changes to **Steam Cartridges**.

Format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
[Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.8.9.6-beta] - 2026-12-29

### Added

- **Toggle individual achievement sets on or off per game.** In Properties › Cartridge (and the Game Data editor), when
  a game has multiple achievement sets (such as RetroAchievements subsets, Steam DLC sets, or PS3/PS4 DLC trophy sets),
  the Achievements card now lists each detected set with its achievement count and a toggle to disable or re-enable it.
  Disabled sets are persisted per shortcut (`disabled_groups` in `achievements.json`), hidden immediately from the app
  page, full Achievements view, progress bar, and Overlay, and preserved across achievement refreshes.
- **More modern platforms in Library Setup (#15).** Added PlayStation 5 (IGDB 167), Xbox One (IGDB 49), Xbox Series X|S
  (IGDB 169), and Switch 2 (IGDB 508) to the platform list and tag matching so console ports and modern titles can be
  selected manually when linking a game.

### Fixed

- **Playtime no longer flickers or disagrees between Desktop and Big Picture Mode.**
  - Hooked `appDetailsStore.GetAppDetails` with a non-mutating playtime proxy (`nPlaytimeForever`,
    `nPlaytimeLastTwoWeeks`, `rtLastTimePlayed`) and MobX change notifications (`notifyPlaytimeDetailsChanged`) so Big
    Picture Mode's App Details page and every `useAppDetails` consumer show the exact same tracked playtime as Desktop's
    PlayBar and Big Picture Home.
  - Removed the `this.props = { ... }` overwrite inside `PlayBar.prototype.render` (which froze stale playtime proxies
    onto `_nsga_raw_props` and double-wrapped them on later renders), and unwrapped prior playtime proxies in
    `withPlaytime`.
  - Normalized signed vs. unsigned 32-bit shortcut appids across `app/playtime.ts`, `playbar.ts`, and
    `library-home/grid.ts`, preserved loaded playtime totals on transient `undefined` reloads, and also hooked
    `appStore.OnAppOverviewChange` so overview refreshes on Desktop ↔ Big Picture switches keep tracked playtime without
    flickering back to `0`.
- **No unhandled rejections when `EnsureFresh` times out during startup (#16).** Frontend callers (`identity`, `metadata`,
  `achievements`, `artwork`, `media`, `ingest`, and `view`) now catch RPC transport timeouts cleanly instead of leaking
  unhandled rejections, preserving cached disk data on `noNetwork` reads. Background startup store-report scans also run
  one store per call (`store:<id>`) so view-lane `EnsureFresh` calls can interleave between stores.
- **Broader PCSX2, RetroArch, and shadPS4 detection (#17).**
  - **RetroArch:** now checks Steam installations (including secondary `libraryfolders.vdf` libraries), Windows installer
    roots (`<SystemDrive>/RetroArch-Win64`, `RetroArch-Win32`, `RetroArch`), `%LOCALAPPDATA%/RetroArch`, `Program Files`,
    `Downloads`, and sibling folders of other detected emulators.
  - **PCSX2:** now recognizes `pcsx2-qt.exe`, `pcsx2-qtx64-avx2.exe`, `pcsx2.exe`, and `portable.ini`, checks
    `OneDrive/Documents/PCSX2/inis/PCSX2.ini` (and fixes a Lua table hole that skipped `Documents`/`AppData` when no PCSX2
    shortcut existed yet), and scans `Program Files`, `LocalAppData/Programs`, `Downloads`, and sibling emulator folders.
  - **shadPS4 (and RPCS3):** trophy directory checks now use `dir_exists` instead of `file_exists`, shadPS4 also checks
    `config.toml`, `user/config.toml`, and `<user>/trophy` under `%APPDATA%/shadPS4` / `%LOCALAPPDATA%/shadPS4` / Linux
    data roots, and both are discovered in sibling folders of other detected emulators. Added a privacy-safe
    `[retroachievements] emulator status:` sensor log line.

## [0.8.9.2-beta] - 2026-12-20

### Fixed

- **Play bar keeps tracked playtime after Steam refreshes game details.** The play bar props proxy now returns the tracked
  playtime for `details`, preventing MobX instance re-renders from falling back to Steam's own playtime count. Thanks to
  [@ajsem1337](https://github.com/ajsem1337) (#13).
- **Achievement unlock detection reads `unlocked_at` timestamps.** JSON unlock files that store unlock times under
  `"unlocked_at"` now preserve their real unlock timestamps instead of stamping when first seen. Thanks to
  [@ajsem1337](https://github.com/ajsem1337) (#13).

## [0.8.9.1-debug] - 2026-12-18

### Fixed

- **Fixed a multi-minute backend stall during Library Scan on large libraries.** Store scans for GOG, Ubisoft Connect,
  Battle.net, and EA app are now cached for 60 seconds during a scan instead of re-running for every shortcut, preventing
  "The link could not be saved." RPC timeouts when saving a store link while a scan is running.
- **Clearer error when saving a store link times out.** If the backend is busy when you click Confirm, the Link window now
  says Steam Cartridges is busy instead of "The link could not be saved."

## [0.8.9-beta] - 2026-12-18

### Fixed

- **More installed EA app games are found and launchable.** Detection now checks 64-bit EA/PopCap registry keys, EA's
  `__Installer\Cleanup.exe` uninstall entries (even when `InstallLocation` is blank or the publisher is PopCap/EA Sports),
  and existing shortcuts whose folder contains `__Installer\installerdata.xml`. Launcher paths that reference a missing
  registry key now fall back across 32/64-bit views and to the game's install folder instead of being skipped as `no-launcher`.
- **Clearer Link EA App / local-store search feedback.** Searching a local store with no title match now tells you how many
  installed games were found on your PC (and that leaving the box empty lists them all), and linking a store without its own
  Game Info catalog (EA app, Battle.net, GOG, Ubisoft Connect) no longer promises Game Info from that store.
- **Richer privacy-safe EA diagnostic logging.** `[store:ea]` now logs per-source discovery counts (`uninstall`, `reg32`,
  `reg64`, `shortcut`), launcher resolution method (`reg`, `reg-alt-view`, `root-fallback`, `shortcut-exe`), and
  `%ProgramData%\EA Desktop\InstallData` file counts/extensions (no paths or names).

## [0.8.8-beta] - 2026-12-18

### Removed

- **Exophase is turned off.** Exophase's website now blocks automated requests, so the plugin no longer asks it for anything:
  the Exophase achievement source, its sign-in, the Exophase choice when linking a game's achievements, and trophy rarity from
  Exophase are hidden. Achievement lists you already linked from Exophase stay and keep showing. EA and Battle.net games have no
  achievements for now, since Exophase was their only source. It can come back if Exophase offers a way in (ADR-0137).

### Fixed

- **Linking an EA, GOG, Ubisoft, Battle.net or Xbox game no longer fails with "check your connection".** That list is read from
  your PC, never from the store, and on some PCs reading Windows' list of installed programs took 6 to 8 seconds of the plugin's
  time on every scan, so other requests piled up behind it. The plugin now reads the registry directly (milliseconds instead of
  seconds). When it is still busy, the Link window shows the games found on the last read, with a note saying so. A timeout now says the
  plugin is busy, not that your connection is down. Game names keep characters such as ™ and ®.
- **A slow read no longer makes installed games look uninstalled.** A list cut off before it finished is not used; the last
  complete one is kept until the next read finishes.
- **The log names any request that holds the plugin for 3 seconds or more** (`[rpc] <name>: slow, held the backend ... ms`), so
  a report of a stall shows its cause.

## [0.8.7-beta] - 2026-12-16

### Added

- **VNDB (Visual Novel Database) integration via keyless Kana API v2.** Adds VNDB as an opt-in Game Info, artwork fallback, and SFW Community Content source (`vndbEnabled`, off by default, no API key required). Automatic lookups in metadata resolution and Library Setup are deterministically gated by local PC Visual Novel engine/runtime markers (Ren'Py, KiriKiri, NScripter/ONScripter, RealLive/SiglusEngine, BGI/Ethornell, CatSystem2, Artemis, Yu-Ris, Nitroplus, MAGES./5pb., TyranoScript, AdvHD, QLIE, Majiro, LiveMaker) or an existing `"Visual Novel"` genre, preventing false matches or wasted requests on non-VN games. Any game that is not auto-detected (including emulated console VNs or Unity VNs) can be linked manually by title, VNDB ID (`v2002`), or URL in **Properties › Cartridge › Game data source › VNDB** and **Manual Edit**. Inspired by [@h0idp](https://github.com/h0idp) (#12).

### Fixed

- **Works with the new Steam client (build 1797451042, December 2026).** Steam rebuilt its interface with another bundler, which
  switched off: the Steam links, friends, community and news sections on a linked game's page, screenshot and clip cards in the
  Activity feed, the achievement pop-up, the achievements button in the in-game overlay, the achievements page hooks, the size of
  the plugin's own windows, and small layout fixes. They work with the new client and the previous one. Needs Millennium 3.7 or newer
  on the new client.
- **Properties › Cartridge no longer stays on "Loading..." forever.** The page now opens from what is already on your PC, within
  about half a second even when the plugin is busy, and fills in by itself when the rest is read. Looking a game up online happens
  afterwards, in the background, and never replaces what you typed meanwhile.
- **One request that never gets an answer no longer blocks everything after it.** It is given up after 45 seconds, the rest goes on,
  and the log names it (`[rpc] ... no answer in 45 s`).
- **A Steam update can no longer stall the plugin's start.** When a new Steam build renamed something the plugin waits for, the start
  never finished and nothing on a game's page worked. The wait now ends after 30 seconds, a part that fails is skipped alone, and the
  rest goes on.
- **A Steam update that breaks a feature leaves Steam alone.** A part of the plugin that keeps failing, or that becomes slow enough to
  make Steam lag, is switched off until Steam restarts; a screenshot or clip card that can no longer be drawn becomes a plain picture;
  and if the plugin hangs on its first start after a Steam update, the next start is in safe mode.
- **The log says what does not work and why.** After a Steam update it names the old and the new build, each part that was not found
  with the reason, the feature that is off because of it, and where a start that did not finish was waiting.
- **Saving or linking on the Cartridge page finishes sooner.** The achievements are asked for again behind the page instead of holding
  its buttons.

## [0.8.6-beta] - 2026-12-15

### Fixed

- **Big Picture Home & Desktop Library playtime for non-Steam games.** Non-Steam shortcuts with recorded playtime no longer show
  **"Not played"** in Big Picture Mode's Home "Recent Games" carousel, Desktop Library Home / hover cards, Library Grid
  sort/group by Hours Played, or Achievements page headers. Steam Cartridges now reads Steam's `localconfig.vdf` shortcut
  playtime (`Playtime` and `Playtime2wks`) at startup so unvisited shortcuts show their playtime right away (even when Track
  Playtime is off), and updates Steam's library overview live after play sessions, checkpoints, and manual edits in
  Properties › Cartridge.
- **IGDB and ScreenScraper community content after linking a game by hand.** Manually linking a game in Properties › Cartridge
  (IGDB, ScreenScraper, Steam Store, or Achievements) now marks the game as validated in Library Setup and immediately refreshes
  Community Content. Games that were already linked by hand (even if previously skipped in Library Setup) now fetch community
  media automatically on open, fall back to stored `igdb_id`/`ss_id` links on disk when missing from the request context, use
  ScreenScraper's ID lookup first for manually linked games, and invalidate cached media right away when the linked game changes.
- **Link a game to IGDB by its title.** The IGDB window in Properties › Cartridge now takes a title as well as an id, and lists the
  games found with their year and platforms so you can pick the right one; nothing is saved until you confirm. A number that is also
  a title (*1942*) finds both. Thanks to [@Phalk](https://github.com/Phalk) (#11).
- **Community Content stuck loading.** The loading placeholder now ends after 20 seconds instead of 2 minutes, pictures and videos
  that arrive later still appear without reopening the page, a game not confirmed in Library Setup no longer shows a placeholder for
  content that will not be fetched, and a slow ScreenScraper title search stops early and is tried again later. Thanks to
  [@Phalk](https://github.com/Phalk) (#11).
- **Quit check error when `pack_watcher` is absent.** Guarded `CheckUnlocks`'s optional `pack_watcher` cleanup so quitting a game
  without a watcher module no longer logs an RPC error.

## [0.8.5-beta] - 2026-12-09

### Added

- **Native Steam Achievement Sets (groups) for non-Steam games.** Games with expansions, DLC trophy lists, or bonus subsets now
  render Steam's native multi-set UI automatically (multi-segment progress bar, collapsible Base Game / DLC / Bonus set headers,
  completion ribbons, and per-set counts in Desktop, Big Picture, and the In-Game Overlay):
  - **Exophase:** parses `<h3 class="dlc-add-on">` sections into Achievement Sets and enriches Steam-matched games with official
    Steam DLC AppIDs (purple DLC headers and capsule art).
  - **RetroAchievements:** automatically groups associated Bonus / Challenge / Specialty subsets (`[Subset - …]`) alongside the
    Base Game set and refreshes unlocks for both.
  - **RPCS3, shadPS4 & Vita3K:** reads PlayStation `<group>` and trophy `gid` attributes from `TROPCONF.SFM` / `TROP.XML` (with
    localized DLC names from `TROP.SFM`).
  - **Bloodborne PC (built-in port & shipped pack):** splits Base Game (34 trophies) and *The Old Hunters* (6 trophies).
  - **Xbox:** groups achievements when Xbox Live returns distinct `titleAssociations`.
  - **Achievement packs:** supports optional top-level `groups` (`[{ id, name, order? }]`) and per-achievement `group_id` fields
    (documented in `Achievement-Packs.md` and `Achievements.md`).
  - **Automatic next-fetch migration:** existing cached Exophase links (reusing already-downloaded local icons), RetroAchievements
    games, and Xbox/store games covered by Steam automatically upgrade to Achievement Sets on their next refresh, keeping all
    existing unlocks and falling back safely if offline.
- **Live-log setup hints in Settings → Achievements → Emulators.** The Emulator Status popup now shows whether each detected
  emulator (RetroArch, Dolphin, PPSSPP, Flycast) has live unlock logging active and, when off, names the exact emulator settings
  to turn on.

### Changed

- **Faster, lighter RetroAchievements live unlock checks while playing.**
  - When an emulator's local log is not active (such as Flycast, or Dolphin/PPSSPP before logging is enabled), live checks now
    use RetroAchievements' lightweight `API_GetUserRecentAchievements` endpoint (2 bytes when idle instead of re-fetching the
    entire 30–50 KB game schema) every **60 seconds** with a Web API key (down from 120 s), or a single unlocks-only
    `dorequest.php?r=unlocks` call every **3 minutes** without one (down from 5 min).
  - When an emulator's local log *is* active (RetroArch, or Dolphin/PPSSPP with logging on), periodic web polling is skipped
    during play and only runs once at quit as a safety check.
  - Exiting a game no longer fires a duplicate RetroAchievements request right after the observer's final quit check.

### Fixed

- **Achievements and Game Overview now appear in the Steam In-Game Overlay (Desktop and Big Picture).** Both overlays now show
  Steam's native Achievements panel (including Pin-to-Overlay in Desktop mode) for non-Steam games that have achievements,
  and stay hidden for games without any. Desktop Overlay also shows Steam's native Game Overview window (tracked Playtime,
  Your Screenshots, and recent Your Achievements).
- **Portable PPSSPP config and log discovery on Windows.** Now reads `installed.txt` (custom `memstick` paths) and also checks
  `%APPDATA%\PPSSPP`, OneDrive-redirected `Documents`, and `<exe_dir>\PSP\SYSTEM` for `ppsspp.ini` and `DUMP\log.txt`.
- **Dolphin's log settings are read from the folder Dolphin itself uses.** The live-log check now follows Dolphin's own order:
  a `User` folder next to `Dolphin.exe` only when `portable.txt` (or Dolphin's portable registry setting) says so, then the
  user folder set in the registry, then `Documents\Dolphin Emulator`, then `%APPDATA%\Dolphin Emulator` (on Linux:
  `portable.txt`, `$DOLPHIN_EMU_USERPATH`, `~/.dolphin-emu`, then `~/.config/dolphin-emu`). A leftover `User` folder no
  longer hides the real settings, and the log's `[emulators] setup: dolphin:` line names which one was read (`config=`).

## [0.8.3-beta] - 2026-12-08

### Added

- **The log says how each emulator's unlocks will reach Steam.** At every Steam start, one `[emulators] setup:` line per
  emulator your shortcuts use: how many shortcuts and installs, whether its log is set to record unlocks (read from the
  emulator's own settings, naming any setting still off), how many log files were found, and whether unlocks arrive from
  the log as they happen (`live=log`) or from the RetroAchievements profile check (`fallback=profile-check`). Xenia's line
  says whether the shortcuts run Xenia Canary, the only build that saves unlocks. Tool names and counts only, no paths.
- **Xbox 360 unlocks while you play (Xenia Canary).** Canary saves each unlock to the game's `.gpd` at once; that file is now
  read every few seconds during your session, so Steam's unlock notification shows in game instead of when the page next
  opens. The original Xenia build saves no unlocks, so its games stay locked (Achievements.md says so). The session's
  `[observer] ... watching:` line counts the `.gpd` copies in `trophy-files=`.

### Fixed

- **RetroArch with *Timestamp Log Files* on.** RetroArch then writes a new log per run; the log folder is checked on every
  read and its newest file read from the start, so a run that began after the game is still followed. The read positions
  of older runs' files are now dropped, so the plugin's saved positions no longer grow by one entry per RetroArch run.
- **Achievements.md said Vita3K and Xenia unlocks arrive only when the page opens.** Vita3K's progress file was
  already read while you play (Vita3K rewrites it at each unlock); the table and the Vita3K section now say so.
- **Achievements.md and the README matched what the plugin does.** They still said a PC game Steam also sells gets Steam's
  achievement list (it hasn't since 0.6: a list you can't unlock isn't shown). Achievements.md now covers every source in the
  order they're asked: a game linked to its Exophase page, store games (Xbox, GOG, Ubisoft Connect, EA app, Battle.net,
  with or without a sign-in, and when their unlocks arrive), the emulators, RetroAchievements, and achievement packs (the
  Bloodborne PC and Dusklight ports now sit with them). New sections explain connecting your Exophase profile, linking a
  game to its Exophase page, and what to do for a PC game Steam also sells.

## [0.8.2-beta] - 2026-12-08

Tagged but never published as a release; these changes reached users in 0.8.3-beta.

### Fixed

- **RetroAchievements unlocks did not show until you asked for them again by hand** (portable Dolphin, PPSSPP, Flycast or
  RetroArch, games added by Steam ROM Manager). Unlocks were only read from the emulator's log file, and most emulators
  don't write one by default. Now your RetroAchievements profile is checked while you play (every 2 minutes with a Web
  API key, every 5 without) and once more when the game closes. New unlocks reach the game's page and show a
  notification, with no setting to change. A game whose emulator log already reports unlocks is not checked while it
  runs (the log is faster), only when it closes.
- **Unlocks the moment they happen in Dolphin and PPSSPP**, when their log file is on (see Achievements.md for the two
  settings each needs). Their unlock lines weren't recognised before, and PPSSPP's log was looked for under the wrong name.
  RetroArch's log is now also found in the folder set in *Log Directory* when the file has no timestamp.
- **Achievements.md: how unlocks reach Steam while you play.** A new section lists, per emulator, what to turn on for unlocks
  in real time (RetroArch needs *Logging Verbosity* as well as *Log to File*) and how the profile check works when there is no
  log. The sources table now says, for each source, which games it covers, where the list and your unlocks come from, and
  whether unlocks show while you play.
- **Logs that explain missing unlocks.** When a game starts, the log says which emulator runs it, which log files were
  found, whether the emulator is set to log its unlocks (RetroArch, Dolphin, PPSSPP: and which setting is missing), and how
  often the profile is checked. When it closes, the log says how
  many unlocks came from the logs and how many from RetroAchievements. The start-up RetroArch line says whether
  achievements and *Log to File* are on, and a game with no achievement source now names its emulator.

## [0.8.1-beta] - 2026-12-06

### Fixed

- **Games linked to Exophase showed each other's achievements after a restart.** Every list linked from an Exophase page
  (and every Vita3K and Xenia list) was saved in one shared place, so the last one saved showed in all of them. Each now
  has its own. Lists already mixed up are sorted out the first time Steam starts: the right game keeps its list, and the
  others read theirs again from their Exophase page. Nothing to do on your side, and no unlock is lost.
- **A game linked to an Exophase page showed its achievements but none unlocked.** Your unlocks are now read when you
  press Link (the window says how many) and again every 10 minutes while you look at the game. They come from your public
  Exophase profile (Settings › Achievements › Exophase). For an Xbox game Exophase doesn't have yet, they come from Xbox
  Live by achievement name, if you're signed in to Xbox.
- **Logs that explain missing achievements.** The log now says which source answered each game's achievements, with
  how many there are and how many are unlocked. When none answers, it lists every source it tried and why each failed.
  At start-up, one line counts the games, unlocks and missing lists for each source.

## [0.8.0-beta] - 2026-12-05

### Added

- **Cartridge page: Exophase and Store game sources.** Properties › Cartridge can link a game's achievements to an
  Exophase page, and a game to an installed store game (Xbox, Epic and the rest, even with that store's auto-add off),
  with an Unlink button. Exophase icons are written a batch per refresh, so a long list saves in under a second.
- **Link a Steam game by its app ID or store link** (Properties › Cartridge › Steam): besides a title, the field takes
  the number from the game's store address or the link itself (`store.steampowered.com/app/…`, `steamcommunity.com/app/…`,
  SteamDB, `s.team/a/…`), so an unlisted or delisted game Steam's search does not show can be linked. An ID whose store page
  is gone is still offered, with a warning (and the name Steam's library knows, if you own it); an app that is not a game
  (soundtrack, DLC) says so.
- **Battle.net and EA app as game sources** (Game sources › Add source): these
  stores need no sign-in; adding one lets auto-add bring in the games installed from it (their names; Game Info comes from
  your other sources). Removing it stops auto-add for that store and keeps the shortcuts it made.
- **Bloodborne PC (`droogie/bbhost`) achievement support**: recognises `bbhost.exe` (`bbhost` on Linux) as a built-in
  native port (`bloodborne_bbhost`), reads unlocks from `trophies.txt` (via `bbhost.toml` `paths.data`, local `data/`,
  or `%LOCALAPPDATA%/bbhost/data` / `~/.local/share/bbhost/data`), and reads trophy icons from `paths.app0`
  (`sce_sys/trophy/trophy00.trp`); the shipped `bloodborne` achievement pack also includes `bbhost`.
- **Third-party stores in Library Setup & certainty scale**: store games matched by shortcut link/folder rate
  `Certain` (`▮▮▮▮`), title matches rate `Likely`/`Possible`; onboarding Step 3 counts pending store games offline
  without fetching, Step 4 adds them for confirmation (full data fetched only after validation), and timed/launch store
  sync updates `Games to set up`.
- **Third-Party Stores built in** (merged from `steam-cartridges-third-party`): installed games from Xbox, GOG, Ubisoft
  Connect, EA app and Battle.net are detected and optionally auto-added into
  per-store collections, with Steam notification muting while playing and **Skip games already on Steam** (in
  **Third-Party Stores** below General). **Auto-add runs only for stores you added as a source**: Xbox, GOG and Ubisoft once
  signed in under Achievements, the others under Metadata; nothing is added before that. During onboarding the games wait
  for Library Setup (steps 3-4); a store added later has its games added to **Games to set up**, fetched once you confirm
  them. Epic stays with the `steam-epic-games` plugin. Users of `steam-cartridges-third-party` keep the stores they already
  had auto-added (carried over once).
- **Connected Store & Exophase accounts** (`Exophase`, `Xbox`, `GOG`, `Ubisoft`) live under **Achievements › Add source**
  (hidden until added); **External Store Games** in **Library Analytics** opens detected games per store; emulator
  Exophase rarity toggle lives in **Emulator Status**.
- **One-time migration** from `steam-cartridges-third-party` copies credentials, store data, and settings automatically
  and disables the standalone plugin to prevent duplicate background loops.
- **Weak-API resilience for Exophase**: Cloudflare challenges, rate limits, timeouts, or unexpected responses pause
  Exophase lookups cleanly so the rest of the plugin keeps working.
- **RPCS3 games show their trophy list as soon as they are added to Steam.** Before, the list appeared only after RPCS3 had
  run the game once. It is now read from the game's own trophy file (inside the `.iso` or the game folder), every trophy
  locked. Your unlocks still appear only after you play the game in RPCS3: RPCS3 writes them nowhere else.
- **The Game data source dropdown (Properties › Cartridge) lists each store you added**: Steam, IGDB, ScreenScraper, then
  Xbox, GOG, Ubisoft Connect, EA app and Battle.net, whichever you added under Game sources. Each store's Link window
  searches the games installed on this PC from that store; Xbox, when signed in, also searches the PC games your account
  owns but has not installed. The window says what the game's achievements still need, only when it is not set up: a
  sign-in or Exophase for Xbox, GOG and Ubisoft, Exophase for EA and Battle.net. There is no "Store game" entry.
- **Real trophy rarity for emulator games**, read from Exophase (no account needed; Emulator Status › "Trophy rarity from
  Exophase", on by default). With it off, or while Exophase is down, the lists keep their estimated rarity and everything
  else works the same. For extensions: API 1.4.0 adds `listAchievementSetsForRarity` and `reportAchievementRarity`.

### Changed

- **One collection per store.** Auto-add files a store's games into your collection named after the store (for example
  "Xbox") when you have one, and creates it with the plain name when you do not; no "(Third Party)" collection is made any more.
  A "(Third Party)" collection from an earlier version is emptied into the store-named one at the next start and then deleted (ADR-0128).
- **"Metadata" is now "Game sources", and every store is one, with no sign-in** (Settings › Game sources and Library
  Setup step 1): Xbox, GOG and Ubisoft Connect join Battle.net and EA app.
  Adding a store adds the games it installed on this PC; removing it stops that and keeps the shortcuts. Signing in to
  Xbox, GOG or Ubisoft under Achievements is now for their achievements only. If you were signed in to one, its game
  source is added for you once, so nothing stops being added.
- **Exophase is first in Achievements › Add source**: achievements for EA, Battle.net, Xbox, GOG and Ubisoft games from
  your public Exophase profile, with only your username.
- **Sharper achievement icons from Exophase**: lists that come from Exophase (EA, Battle.net, and the fallback for Xbox,
  Epic, GOG and Ubisoft) now take Exophase's large icon (240 px where it has one) instead of its 64 px one. Steam's own
  icons still come first when the game is also on Steam with the same achievements. Every store icon is now cut to its
  exact centre square, and the grey copy of a locked achievement is cut the same way, so no icon is ever stretched or
  squeezed.
- **The Link and Set up popups are now the Add source window's size**, and the field's hint says that Search looks the
  game up before anything is saved (it used to be a separate row with nothing to click).
- **Clearer source descriptions in Add source**: Battle.net and EA app say they
  add each installed game with its name, ready to launch, and that Library Setup fills in Game Info and artwork (EA and
  Battle.net: achievements through Exophase). Xbox, GOG and Ubisoft say that signing in also adds their installed games.
- **The Cartridge page's Game data source and Achievements cards** match Library Setup: the dropdown fills the row, and
  **Link** and **Set up** (no more "…") are one size at the row's right, like Back and Next. Their popups are drawn like
  Library Setup's Add source window: a titled section, and the status with the buttons on the right of the last card
  (Search / Cancel, Back / Confirm / Cancel, Retry / Close), with no empty black area under them.
- **Emulator trophy icons are now picture files** (RPCS3, shadPS4, Vita3K, Xenia): written once next to Steam's own
  interface files and loaded from there, instead of being packed into `achievements.json`. They show at full size, a whole
  set is ready during Library Setup's fetch (38 icons in a few hundredths of a second), and the achievements file shrinks
  (about 1.3 MB less per PS3 game). A picture that is not square is cut to its centre square rather than stretched. If a
  Steam update removes the folder, the icons are written again the next time the game is opened.
- **Every achievement icon is now a picture file**, not only emulator trophies: RetroAchievements badges, achievement
  packs, built-in native ports (Bloodborne) and store icons (Xbox and others) are written once as square PNGs next to
  Steam's interface files, like the emulator ones. Locked achievements show the same picture in grey (made by the page,
  transparency kept), and the achievements file no longer carries pictures. Existing games convert by themselves: a
  native port or pack list is rebuilt once with every unlock kept, old badge caches are reused without downloading again,
  and a large RetroAchievements set finishes over a few views.
- **Games whose platform signals disagree are still looked up.** Library Setup used to stop such a game and ask for a
  manual link; it is now searched by its title alone and proposed at a lower certainty, marked as disputed. Only a game
  nothing was found for asks you to link it.
- **Trophy names follow the emulator's language** (RPCS3's system language, Vita3K's and shadPS4's console language), as
  the emulator itself shows them; the game's default names otherwise.
- **Cartridge page and Game Data editor:** the three game-data source cards (Steam, IGDB, ScreenScraper) are now one
  "Game data source" card and the achievements card uses a dropdown (RetroAchievements, Achievement pack, No
  achievements), each opening a step-by-step popup (`LinkWizard`); the RetroAchievements ROM hash check is shown before
  confirming; searches give up after 30 s and saves after 60 s, with Retry.

### Fixed

- **A game that is already matched no longer keeps the Game data source on top.** The source card is first (in red) only
  when the game has no source of any kind: a Steam link, an IGDB or ScreenScraper id, or a store game.
- **Properties › Cartridge no longer waits behind start-up work.** The count of games that need you, the log's per-store scan
  lines and the stores' start-up reads now run later or behind anything you open, so the first page you open after Steam
  starts shows its data sooner.
- **Opening a RetroAchievements game's Properties › Cartridge page (or its page) no longer waits for its icons.** The set's
  badges were downloaded one after the other inside the page view (76 badges: 10 seconds in which nothing else in the plugin
  answered, so Game data loaded late). They now come together, 48 in about a second, and the log says so
  (`[icons] ra badges together asked= came=`). The same repair makes Library Setup's parallel lookups really run in parallel
  on Windows: they had been falling back to one request at a time because of a clash in how the plugin started curl.
- **A locked achievement's icon no longer flickers (grey, colour, grey) when a game's page opens.** While the grey copy of a
  picture is being made, the achievement keeps the grey picture it showed before instead of the colour one for a second.
- **A game's Properties › Cartridge page reads only that game.** It used to read the whole library's records (5 MB, over half a
  second in which the plugin answered nothing else) to show one game; it now asks for that game's record (21 KB, a few
  milliseconds).
- **A store game's Community Content is no longer blank.** A store game matched to a Steam game (Fortress Merge) shows that
  Steam game's own Community Content first. When Steam has none, or its cards never lay out (seen live: 8 cards, no rows), the
  store's own screenshots (Xbox) and IGDB's take over, and the log says so (`Community: Steam's own content ... did not lay out`).
  Pictures pushed by a store are also served outside the routing rules.
- **A store game's library icon is no longer left as the 32 px exe icon.** When Steam's own icon is missing or not served,
  the store's own icon is used (Xbox: 256 px), then SteamGridDB's. The store icon had been refused with "url not allowed";
  bytes already downloaded are now accepted from any host (they must still be a PNG, JPEG or ICO). The log says which source set it.
- The Third Party migration log line now says what happened: whether the old folder was found, how many steps failed, why the
  config step could not run, and whether the marker was written. A step that failed leaves the marker unwritten, so the
  next start tries again (every step is safe to repeat). Steam's folder unknown now logs a warning instead of nothing.
- A log line the backend could not take in the first seconds of a start (R5's "game sources carried from sign-ins") is tried
  again after 2, 5 and 15 seconds instead of being dropped.
- Steam's collection calls made while moving a store's collection are given 8 seconds, so a call that never answers cannot stall auto-add.
- Exophase icons are real PNG files (the download cut them at the first zero byte) and are found on pages with tooltips.
- Ready for Steam's beta achievement shape (`schema_v2`, full icon addresses); no change on stable.
- **A Steam-linked game's Links, Friends, Community and news sections keep pointing at the Steam game on the next Steam
  beta.** The beta writes its text in a different form, so the plugin no longer recognised those four sections; it now
  recognises both forms.
- **Every trophy of a regional PS3 disc gets its real rarity from Exophase**, not only the ones whose names match
  Exophase's page. The EU Demon's Souls calls five trophies differently ("Master Basher's" for "Master Hitter's"), and
  those kept the estimated 60 %. When the page has as many trophies as the game, in the same order, the rest are now
  matched by position. A list filled only in part before is looked up once more at the next Steam start; you don't
  need to do anything. Exophase is asked with no account, so the game doesn't need to be on your Exophase profile.
- **Community content for console games now includes ScreenScraper**, not only IGDB (Demon's Souls on PS3 showed IGDB's
  screenshots and artwork only): the media search now knows the game's platform (the one confirmed in Library Setup, or
  the emulator's, e.g. RPCS3 for PS3), and a title with an apostrophe is also searched as written. Demon's Souls now gets
  ScreenScraper's screenshots, artwork and manual too.
- **Achievement icons come back if their files are removed** (a Steam update or a cleanup of Steam's `steamui`
  folder): RetroAchievements badges are fetched again and achievement packs and native ports (Bloodborne) are rebuilt
  once, every unlock kept. Emulator sets and store icons already did this.
- **Locked emulator trophies showed in colour**: they now show grey like Steam's own locked achievements.
- **A PS3 game launched by RPCS3 could get another console's Game Info** (Demon's Souls got its PS5 remake): the search
  now uses the platform you confirmed in Library Setup, or the one the emulator runs, and a game already matched to
  another platform's release is searched again once.
- **RPCS3 shortcuts to a disc image listed in RPCS3's games list** (`%RPCS3_GAMEID%:<serial>`) now find the trophy list
  inside the image.
- **Real PS3 trophy lists read as empty**: a real game's trophy pack keeps only ids and types in `TROPCONF.SFM`
  (self-closing `<trophy .../>`) and the names, details and game title in `TROP.SFM`; the list read "no trophy in the
  pack". It is now read from both, for the game's own `TROPHY.TRP`, RPCS3's installed copy, the title match and Vita3K.
- **RPCS3's own shortcuts (`%RPCS3_GAMEID%:<serial>`) found no trophies** when RPCS3's `games.yml` listed the game under
  another serial: the game folder whose `PARAM.SFO` carries the serial is used, and its `TROPHY.TRP` gives the list
  before the first boot.
- **Locked achievements of games matched to Steam show grey again.** Since 0.7.6 every grey picture made from Steam's own
  icons failed: Steam's icon server does not let a page read its pictures' pixels, so those locked achievements stayed in
  colour. The grey picture is now made from the copy Steam serves for that purpose; the picture shown is unchanged.
- **A store game you uninstall and install again gets its shortcut back** (GOG, Ubisoft Connect, Battle.net, EA app). Before, once its shortcut had been removed it was skipped for good. Games caught by this
  come back by themselves at the next start.
- **A store launcher that cannot be read (removed, or its files busy) no longer counts as every game uninstalled**, so its
  shortcuts are not removed.
- **Moving from Steam Cartridges: Third Party keeps your newest data.** An older copy of its files, left in Steam
  Cartridges' folder by Third Party 0.2.0 and earlier, no longer wins over the current one (it forgot shortcuts auto-add had
  made). Already moved: the newer files are put back at the next start; the older ones stay beside them as `.pre-merge`.
- **The move no longer rewrites Millennium's `config.json`**: only the old plugin's name leaves the enabled list (empty
  lists in it stayed lists, not `{}`). Your saved Third Party switches are really kept now, and the old plugin is switched
  off again if it comes back.
- **The first start after updating no longer runs store auto-add twice** while the old Third Party plugin is still
  loaded: that session leaves it to the old plugin.
- **The log's start-up report has its host line again** (OS, Flatpak, home folder), which Linux reports need.
- **A store shortcut the plugin removed is no longer counted as its own again after a restart**, so a shortcut you make
  later with the same name and target is never greyed out or removed by it.
- **Trophy icons now show for RPCS3, shadPS4, Vita3K and Xenia games.** Steam never loaded them (it refuses pictures
  straight from your disk). They are now converted the way Bloodborne's are; a big list fills in over a few visits to the
  game's page. Games you already have are fixed by themselves.
- **Trophy names with an apostrophe** (and other special characters) no longer show `&apos;` in RPCS3, shadPS4 and Vita3K
  lists. Lists you already have are fixed by themselves.
- New log lines for testers: `RPCS3: trophy set ... read from the game's own TROPHY.TRP`, `... icons inlined=N failed=N
  left=N`, `[rarity] exophase wrote N figure(s)`.
- **Stopped scanning Steam's module table at boot** (`scan-evaluated=0`) and retried missed Steam component lookups with
  exponential backoff instead of caching misses forever; added the `[persona]` boot sensor.

## [0.7.8-beta] - 2026-11-30

### Fixed

- **Vita3K achievements are found in more setups.** A game launched from its `.vpk` (the title id is read from the
  package's `param.sfo`, without unpacking it), a game with no title id in its shortcut (matched by title against the
  trophy sets Vita3K installed), and the user Vita3K itself uses when there are several (`config.yml`'s `user-id`, else
  the first by name: another user's progress could be read). Vita3K unlocks now reach Steam while you play, as RPCS3 and
  shadPS4 ones do, instead of the next time the game's page is opened. A `[vita3k] no trophy set for a shortcut` line says
  what was looked at when nothing is found.
- **The start-up check of confirmed emulator games stops once it has its answer.** A game the emulator's files have no
  achievements for was looked up again at every Steam start; it is now asked again only after a plugin update, a change
  to the shortcut's command, or when you confirm it again in Library Setup. A game whose achievements are found is linked
  and never looked up there again. Opening the game's page still checks it.
- **Emulator achievements are found in many more setups.** Games you already confirmed in Library Setup are checked again
  by themselves at the next Steam start; nothing to do.
  - **RPCS3:** a game launched from a disc image (`.iso`), even one whose file system cannot be read (the trophy id is
    read from the image's first bytes); a game launched by its serial (`BLES01039`), found in RPCS3's `dev_hdd0/game` or
    its `games.yml`; a `dev_hdd0` folder moved in RPCS3's `config/vfs.yml`; and, when nothing in the shortcut leads to
    the trophies, a match by title against the sets RPCS3 installed ("LittleBigPlanet - Game of the Year Edition
    (Europe)" is LittleBigPlanet, not LittleBigPlanet 2).
  - **shadPS4:** current builds keep trophies in `trophy/<NPWR…>/Xml` and, for a standard install, in `%APPDATA%/shadPS4`
    itself: both are read now (only `user/trophy/<title id>` was). The game's own `sce_sys/npbind.dat` names its trophy
    set exactly; a title match when it is missing.
  - **Xenia:** region tags in the shortcut's name no longer stop the match ("Halo 3 (USA)" is Halo 3), and the title
    Xenia recorded for the game file (`recent.toml`) is used.
  - Only RPCS3, shadPS4 and Xenia shortcuts are matched this way: a PC game named like an emulator game takes nothing,
    and another emulator's disc image (a GameCube `.iso`) is no longer opened as a PS3 one.
- **shadPS4 unlock dates are right.** Older shadPS4 builds write the PS4 clock (microseconds since 2008), which was read
  as milliseconds; `unlockstate="1"` now counts as unlocked too.
- **Library Setup no longer shows "Achievements missing" for a confirmed emulator game that has achievements.** Its list
  only tried achievement packs and native ports, so an RPCS3, shadPS4, Vita3K or Xenia game read as missing until its
  page was opened, and a game outside your routing rules was never checked at all. It now reads the emulator's own files
  for a confirmed game (never the web).
- **An update that teaches a source something new is used at once.** A game an older version found no achievements for
  was not asked again for up to 24 hours after updating.
- **The log says why a game has no achievements:** `[ach] ... not confirmed in Library Setup` for a game not confirmed
  in its Games step; `RPCS3:`, `shadPS4:` or `[xenia] no ... for a shortcut (...)` with what was looked at (counts only)
  and the title match's answer; `trophy set ... matched by title`; and "no trophy earned in RPCS3 for this game yet" when
  the list is there without an unlock file.

## [0.7.7-beta] - 2026-11-30

### Fixed

- **RPCS3 trophies now reach Steam for games launched from a disc image (`.iso`).** A shortcut that runs
  `rpcs3.exe --no-gui "<game>.iso"` now gets its trophies. Before, only an installed game (`EBOOT.BIN`) or a game folder was recognised, so a disc image
  showed no achievements on Steam even when RPCS3 unlocked them. The game's trophy set is read from the image's
  `PS3_GAME/TROPDIR` (a few sectors, once per session), and the schema and unlocks come from the folder RPCS3 fills on the
  game's first boot. The log says `RPCS3: disc image read, trophy set NPWR…`, or that the set is not installed yet:
  start the game once in RPCS3.
- **A Steam game's Activity feed no longer loses Steam's own news when captured activity is on.** Opening the feed while
  Steam was still loading it made the plugin write a placeholder of its own, and Steam's server fetch then merged into
  that placeholder. Steam's news and friend activity for the game were lost, and the log showed
  `LoadDetails is not a function`. The feed now waits for Steam's own entry and adds the captures to it. Only if Steam
  ends with no entry at all does it write its own. The placeholder also answers every method Steam's store calls. A
  `[captures] a Steam game's activity was still loading` line is logged the first time this happens in a session.
- **Steam no longer asks its servers about a non-Steam game's activity.** A toast or an open page could make Steam
  refresh a shortcut's activity, and it put the appid in a field too small for it (`Assertion failed ...
  writeSignedVarint32` in the log). Those calls are now answered at once without a request, and Steam games are not
  touched. A `[activity] Steam asked its servers for a shortcut's activity ... answered locally` line is logged once a
  session.
- **Achievement Packs without `rarity` give Steam a number.** The percentage went to Steam as `undefined`; it is now 0,
  the default Steam's own components use. The render log line counts a missing percentage as `no-pct=` instead of
  `malformed=`, so a valid pack no longer reads as broken.
- **Stack traces in the log keep their file names.** The privacy filter took `function@file.js` for an email address
  and blanked it, which hid which file threw an error. Real email addresses are still hidden.
- Two more backend lists are read with `asList`, so an empty one can no longer crash its panel: the Achievement Packs
  status (Settings › Achievements) and a game's rejected Steam Store matches (the game editor). Neither was reported;
  both were found in the sweep after a third-party crash (guardrail 21).

## [0.7.6-beta] - 2026-11-28

### Fixed

- **Steam no longer downloads gigabytes at every start** (0.7.4-beta and 0.7.5-beta, reported with a large Xbox library):
  locked achievements were drawn grey by downloading each game's colour icon first, and an Xbox store icon is full-size
  art of about 5 MB. Over a thousand of them filled Steam's web cache with 4-5 GB, which emptied and filled again at the
  next start, and Steam lagged meanwhile. Now only small pictures are greyed: the ones already in memory and Steam's own
  icons. Any other locked icon shows in colour, as in 0.7.3-beta. The space Steam's cache took is freed by Steam itself.
- **Less work while the plugin starts:** a finished grey picture rebuilds only the game it belongs to, not every game;
  Steam's achievement progress file is not rewritten when nothing changed; `achievements.json` is not saved again for a
  store's set that is the same as before (it was rewritten up to 15 times a minute); and the Post-Game Summary's check for
  deleted screenshots no longer downloads every screenshot.
- The log has a `[grey]` line with counts (pictures made, skipped, fetched, rebuilds), so a report shows this work.
- **A safety brake against slowing Steam down:** the plugin watches what Steam's window loads and how long it stalls,
  a minute at a time. If either stays far above normal for two minutes, the plugin pauses its own background work until
  Steam restarts, and the log says why (`[watchdog]`). Saving `achievements.json` many times in a row is also spaced out
  (at most every 3 seconds; nothing is lost).
- **Lighter on Steam all the time:** the plugin's seven hooks into how Steam builds its pages now share one, so every
  element Steam draws passes through one layer of the plugin instead of seven; the library scan that several settings
  sections asked for at the same moment now runs once for all of them; the check for other plugins' shortcuts runs every
  10 minutes instead of every minute; and a page watcher that had nothing left to do now stops.
- **Unlocks show in the Post-Game Summary again on the current Steam client** (1794536281). Steam changed how an unlock
  is handed to the summary, and 0.7.4-beta and 0.7.5-beta logged "Cannot read properties of undefined (reading
  'bAchieved')" and lost the line. Both the old and the new way work now.

## [0.7.5-beta] - 2026-11-27

### Fixed

- **Adding a source no longer hangs on "Checking the account..."** (Settings and onboarding, reported with RetroAchievements):
  the check gives up after 60 seconds and the Add button becomes **Retry**. The status says why in a few words: timed out,
  the plugin is busy, the service is offline or unreachable, or it answered with an HTTP error. A refused account still shows
  the service's own reason. An account that did not pass is never left saved.

## [0.7.4-beta] - 2026-11-21

### Fixed

- **RPCS3 trophies now load when the game's trophy schema is only in RPCS3's user folder**: the game's own `NPWRxxxxx_xx` pack
  name is kept and the schema and unlocks are looked up under it in `dev_hdd0/home/<user>/trophy`, for portable installs too
  (reported with a portable RPCS3 under a folder with a space in its name).
- **RPCS3 portable installs**: the emulator's folder is only taken from the emulator's own file, never from a game that
  happens to sit in a folder called "rpcs3". Linux and Flatpak installs of RPCS3 are found as well.
- **shadPS4 trophies**: a command line with a shadPS4 game no longer fails outright (an internal error stopped every
  lookup), a game stored inside the shadPS4 folder finds its trophy folder, and Linux and Flatpak installs are found.
- When no trophy folder is found for RPCS3 or shadPS4, the log now says so (no paths).

## [0.7.3.8-debug] - 2026-11-21

A debug build for the "There was a problem loading this screenshot" report. Please: launch a non-Steam game the plugin
manages, take a screenshot (F12) and quit; on the game's page click that screenshot's thumbnail in the Post-Game Summary and
note what the window shows; delete the screenshot (in that window, or the file itself), then go back to the game page. Send the
**top** of `steam-cartridges.log` and every line that starts with `[captures]` (counts and yes/no answers only, never a path,
name or id).

### Added

- **The screenshot trail**: log lines that follow one screenshot through the steps a reporter takes, under `[captures]`
  (booleans, counts, states and a per-session `shot=#n`, never a path, name, handle or id):
  - `trail 1/4 taken`: Steam said a screenshot of a shortcut was saved; two seconds later, whether Steam's summary store
    holds it, the summary is shown, the thumbnail is drawn, the viewer cache has it, Steam knows it by handle, and the image
    server answers (`file_http`).
  - `trail 2/4 click`: a click on a thumbnail **inside the Post-Game Summary** (no other click is looked at), whether the
    viewer knew it, and whether it was added before the viewer opened.
  - `trail 3/4 viewer`: the window Steam opened for it (on desktop a separate Media window), found or not, what the viewer
    draws (`shown`, `error`, `loading`, `image-broken`), whether the screenshot is in Steam's own list (what the viewer
    builds its cache from), and on an error its cause (`not-in-steam-list`, `not-in-viewer-cache`, `image`, `query`),
    with `trail 3/4 viewer after repair` when adding it again was tried.
  - `trail 4/4 deleted`: Steam said it was deleted, or the file vanished from Steam's image server (`via=disk`); two
    seconds later, whether the summary store, the page, the viewer cache and Steam's lookup still hold it.
  - `media load failed` now says where the image was (`viewer`, `post-game-summary`, `other`), and it also watches the
    Media window a summary click opens.

### Changed

- The `media click:` and `media viewer showed its load error` lines are replaced by the trail's click and viewer lines: the
  old ones only looked at the library window, while on desktop the viewer opens in its own window, so the error never
  reached the log.

## [0.7.3.7-debug] - 2026-11-20

A debug build for the Linux reports about the Post-Game Summary: clicking a screenshot shows "There was a problem loading this
screenshot", and thumbnails of deleted screenshots stay. If either still happens, please send the **top** of
`steam-cartridges.log` and every line that starts with `[captures]` (counts and yes/no answers only, never a path, name or id).

### Added

- Log lines that say why: `viewer cache:` (did Steam's viewer know the screenshots the summary showed, and how many were added),
  `media click:` (the clicked image, whether the viewer knew it, whether it was repaired before opening),
  `media viewer showed its load error ...` (Steam's own error text appeared after a click, and whether adding the screenshot
  cured it), and in the summary line `http_ok / http_404 / http_other / http_none` plus `drawn_from_cache_only` (an image that
  only the browser's cache could still draw) and, for the screenshot folder, `other_accounts_with_index`.

### Fixed

- **Clicking a screenshot in the Post-Game Summary no longer ends in "There was a problem loading this screenshot".** Steam's
  viewer looks the screenshot up in its own list, which Steam builds once and extends only from its own capture notifications, so
  a screenshot taken later was missing there. The plugin adds the summary's screenshots to that list when the page opens, puts
  them back if Steam rewrites the list without them, adds one just before it opens on a click, and adds it again if the error
  still shows.
- **Thumbnails of screenshots deleted by hand are found by asking Steam's image server directly** (without the browser's cache,
  which could still draw a deleted file), and dropped from the summary.

## [0.7.3.6-debug] - 2026-11-20

A debug build for two Linux reports: thumbnails of deleted screenshots staying in the Post-Game Summary, and "There was a
problem loading this screenshot" after clicking one. If either still happens, please send the **top** of
`steam-cartridges.log` and every line that starts with `[captures]`. They hold counts and yes/no answers only, never a
path, game name or id.

### Added

- **Log lines for screenshots and clips.** `[captures]` lines say what the plugin sees: whether Steam's screenshot index and
  your capture folder agree (`index_file`, `game_in_index`, `game_folder`, `missing_on_disk`), what Steam handed over for the
  Post-Game Summary (`handle_ok`, `gameid_matches`, `loopback_urls`, `not_served`, `api=` for screenshots and clips), when a
  capture image or video fails to load (`media load failed: kind=...`), and what a click on a capture did
  (`media click: ... viewer_opened=...`).
- **Achievement Packs can watch a game while it runs.** A pack may name a save or settings file, and/or values in the running
  game's memory, and unlock achievements from simple JSON rules ("this value is at least 10"). It starts when a game that
  uses such a pack launches and stops, closing everything it opened, when the game exits. Memory is only ever **read**, from
  outside the game: nothing is injected, hooked or written. On Linux a locked-down system (`ptrace_scope`) can refuse the
  read; the log says so once. A pack can turn on `debug` to log the values it watches while its author builds it. Packs
  without a watch block work as before.
- **Vita3K and Xenia achievements.** Two more local sources next to RPCS3 and shadPS4, no sign-in, the same on Windows and
  Linux. Vita3K reads the trophy list and unlocks Vita3K keeps for a game; Xenia reads the game's `.gpd` profile file. Read
  when the page opens. Built from the file formats, not yet tested on a real install.
- **Store games can show as not installed.** An expansion can report a store game's install state; Steam then draws its own
  greyed, not-installed page, and Install opens the store. Shortcuts nobody reports are never touched.
- **Expansions can push a game's art** (portrait, hero, wide capsule and icon) for a game with no Steam match, before any
  SteamGridDB lookup.
- **Fuller Game Info for a store's game:** gaps (genres, franchise) are filled from IGDB or ScreenScraper, whichever you turned
  on, with their trailers and extra screenshots; Steam's own page info comes first for a game on Steam. Needs the new "Fill in
  missing game info" setting of Steam Cartridges: Third Party (on by default).

### Changed

- **Screenshots deleted by hand no longer linger in the Post-Game Summary.** A shot is dropped when its file is missing on disk
  or Steam's own image server cannot serve it. If every image fails while nothing is missing on disk, the check is ignored.
- **"Native ports" is now "Achievement Packs", and applies once you added it.** A port or pack is matched to a detected game by
  itself only after the Achievement Packs source is added and onboarding or Library Setup ran; a pack you gave a game by hand
  always works. A pack that matched a game is shown once (no dropdown).
- **Settings:** each expansion has its own panel in Millennium's plugin list; this panel lists them. Track Playtime is one
  toggle (on, or off when steam-non-steam-playtimes is installed).
- **Steam's achievements are the main source of icons and rarity** for sets an expansion pushes: a matching game takes Steam's
  icon, grey locked icon, rarity and hidden flag. Locked achievements are drawn grey like Steam's. Icons and rarity are also
  filled for stores with their own achievement ids (EA).
- Stands aside for the Epic Games plugin: a shortcut `steam-epic-games` manages is left alone.

### Fixed

- A Steam game whose achievement pictures Steam does not serve keeps the store's own pictures instead of blank boxes.
- Achievement pictures from Steam no longer show blank for a shortcut; a store's game that is also on Steam shows Steam's page
  info.
- A game's Activity feed no longer throws "AddAchievementEvent is not a function".
- Start-up preload works with a big library (a 219-game library passed Millennium's 8 MB answer limit).
- An achievement pack gets its RetroAchievements badges as soon as a key is added, without extra requests.

## [0.7.3.3-debug] - 2026-11-13

A debug build for "Search failed: offline" when linking a game by hand, and for places that can fail the same way. If
anything still fails, please send the top of `steam-cartridges.log` and the lines that mention `[net] steam-store`,
`[link-search]` and `Find matches`.

### Fixed

- Properties > Cartridge: **Search Steam answered "offline" without searching.** One Steam Store request that got no
  reply (for example the 8 second wait during Find matches) switched the store off for 5 minutes, and that also blocked
  the search you press yourself. A search you start now always goes out, and its answer ends the offline state.
- The Steam Store offline state now heals itself: it lasts 1 minute instead of 5, and while it lasts one request is let
  through every 15 seconds to find out whether the store is back.
- Library Setup > Find matches: when the plugin stopped waiting for a batch of games (a slow source), the whole run
  ended and the batch's results were dropped, although they had been found. The batch is now asked again one game at a
  time, and a game that still fails is left for another try instead of ending the run.
- The search error says "Steam's store did not answer. Check your connection and press Search again." instead of
  "offline".

### Added

- Log lines `[net] steam-store offline breaker opened ...` / `closed ...` (how many requests it turned away),
  `[setup] Find matches: a batch of N game(s) took Ns` for slow batches, and `[setup] Find matches: a batch of N
  failed (...); asking one game at a time` with its result.

## [0.7.3.2-debug] - 2026-11-13

A debug build for a crash while searching Steam to link a game by hand (Properties > Cartridge). The window now stays
open if the Cartridge page fails, and the log says why: please send the top of `steam-cartridges.log` and any
`[properties]` and `[link-search]` lines after trying a search (a title with a typo, so the list comes back empty, is
the case that failed).

### Fixed

- Searching Steam to link a game could end with Properties closing or going blank. The Cartridge page now sits inside
  its own safety net: if it fails to draw, you see "The Cartridge page hit a problem" with a Try again button, and
  the rest of the Properties window keeps working.
- A failure elsewhere on that page made React probe our Properties wrapper with no data, which counted as four
  errors of ours and brought the Cartridge page close to being switched off for the session. That probe is ignored now.
- A search that fails to run shows "The search could not run. Try again." instead of an unhandled error.

### Added

- Log lines `[properties] Cartridge page failed to render: ...` (error text and the top of the component stack) and
  `[link-search] search started / answered / threw` (counts and error text only, never the title typed).

## [0.7.3.1-debug] - 2026-11-13

A debug build for the start-up crash some users see with steam-non-steam-playtimes installed. Its log says, step by step,
what the play-time import did; please send the top of `steam-cartridges.log` after two Steam starts.

### Changed

- Track Playtime (Settings > General) is now Automatic, On or Off. Automatic (the default) leaves play time to
  steam-non-steam-playtimes while it is installed, and tracks it itself otherwise; On and Off are your choice whatever is
  installed. The steam-non-steam-playtimes import runs once, the first time our play time is active.
- Properties > Cartridge: the Playtime card is at the bottom, full width, just above Delete metadata.

### Fixed

- Properties > Cartridge showed 0 for a game whose page showed Steam's own play time (e.g. 70 minutes). Steam loads a
  game's play time only when its page opens, after the plugin had looked at start. The plugin now takes Steam's count
  when the game's page or its Properties open, so both show the same total and new sessions add to it.
- With steam-non-steam-playtimes installed, the plugin could stop at every Steam start ("stopped unexpectedly",
  0xC0000005) right after reading that plugin's play times, so the one-time import never finished and ran again at
  the next start. The import now checks each value in that plugin's file before reading it, skips entries it cannot use
  and names that are not valid UTF-8, and logs each step (counts only). If an import is ever interrupted, the next start
  skips it, says so in the log, and play time carries on from Steam's own counts.
- A reply the backend cannot encode is now logged as `[rpc] <call>: reply could not be encoded` and answered as an
  error, instead of stopping the plugin.

## [0.7.3-beta] - 2026-11-13

No 0.7.2-beta was released; this follows 0.7.1-beta.

### Added

- **Captured Activity (Settings > General, off by default).** Your screenshots and recordings show as "{Username} captured" cards in every game's Activity feed, Steam games included. This was the separate Steam Captured Activity plugin; it is now part of Steam Cartridges. It stays off until you turn it on, and while the old plugin is installed Steam Cartridges leaves the job to it so nothing shows twice.
- **Play time for non-Steam games (Settings > General > Track Playtime).** Steam Cartridges counts how long you play each non-Steam game and shows it in Steam's own Play Time and Last Played on the game page. The time is kept in its own file, so refreshing a game's details never resets it, and you can change it in Properties > Cartridge. If you used the Non-Steam Playtimes plugin, its times (including ones you set by hand) are imported once and its own copy on the game page is hidden.
- **Game Info edits save themselves.** In the game editor (Library Setup step 4 and Properties), a changed field is saved when you leave it or press Enter, so adding a missing developer no longer needs a Save click (the button stays). The Description field now says it is stored in full and shown shortened on the game page (Settings > General).

### Fixed

- **Activity feed on the current Steam client (1794424036).** A Steam-linked game's Activity section showed "An error occurred while rendering this content", and every other game's days were empty headings: "Added to library", "Played for the first time", achievements and linked news did not appear. They show again. The feed now uses Steam's own day objects when it can, answers both the old and new questions Steam asks of an event, tells Steam's new store-item lookup that the game is visible, and keeps Steam's background refresh from replacing the feed with an empty one.
- **Achievements section on the current Steam client (1794424036).** The game page's Achievements section (desktop and Big Picture) and "View My Achievements" were empty for non-Steam games: Steam now reads achievements from a new source. The plugin fills it, so your unlocks, locked achievements and global percentages show again.
- **Big Picture achievement counts and other plugins' Reset Achievements after a Steam update.** Steam can throw away its saved achievement progress when it updates; the plugin now waits for Steam to rebuild it and then writes your non-Steam games' progress, and gives other plugins the progress directly.
- **No error page when Steam opens a linked Steam game you do not own.** It now goes to the Library home, as Steam does for an unknown game.
- **The description length setting is a limit.** A description now ends at the last sentence that fits, or at the last word with "...", and never runs past the length you set (it used to take the nearest sentence end, which could be 50 characters longer). Moving the slider updates the open game pages without a restart.
- **Your Steam account is found at start on current Steam clients.** Steam no longer marks the last-used account in its login file, so the plugin guessed from the newest folder until Steam reported who is signed in, and logged a warning about it. It now reads the sign-in time Steam writes, and converts the account number exactly (a rounding error could name an account folder that does not exist).
- **No Steam account number in Millennium's console.** The start-up line now says how the account was found, not which one.

## [0.7.1-beta] - 2026-11-11

Consolidates the withdrawn 0.7.0-beta and the fixes after it.

### Added

- **Certainty tiers in Library Setup step 4.** Every proposed game shows how sure the plugin is: Certain, Likely, Possible or Uncertain. A strip above the list counts each tier, a click filters to it, and the worst-first filter hides tiers with no games. Games whose platform signals disagree (a collection says Wii, the emulator says Wii U) get a conflict badge and a resolution dialog with one-click candidates.
- **Batch confirmation with live progress.** "Confirm all" runs in growing chunks (5, 10, 25) with "Confirming X of N" and a remaining-time estimate, then waits for the fetch so the counts stop moving.
- **Step 3 (Rules) counts are clickable** and show the games in each bucket; Library Analytics counts jump to the matching Step 4 filter.
- **General settings:** "Show Game Info" toggle, a game description length slider, and "Track Local Achievements".
- **The log says what a run cost:** which RetroAchievements path was used, requests and `achievements.json` saves per run, and why a confirmed game was not fully linked.

### Changed

- **A leaner flow.** Detection looks up RetroAchievements, the Steam Store, IGDB and ScreenScraper at the same time; IGDB lookups are batched; confirming no longer downloads the same data twice; Confirm all only links, and the sync that follows downloads the achievement sets in one paced place. The 218-game library that took 638 RetroAchievements requests now takes about 234, finishing in about 3 minutes.
- **Gentler on services.** RetroAchievements requests are paced (0.4 s apart), the sync waits out a rate limit instead of stopping, a stored list is reused for 7 days, and the achievements file is written in batches (30 writes instead of 420). With a RetroAchievements Web API key (Settings > Add service) each game costs one request.
- **RetroAchievements is used only when you added it as a source.** With it off, no ROM is hashed for it and nothing is requested.
- The onboarding and settings screens were polished: no flicker on open, tighter spacing, clearer status rows, a settings banner that no longer shows during first-time onboarding.

### Fixed

- **Better matching.** Titles are checked for word order, penalised for length and compilations and rewarded when the platform agrees; platform signals are weighted (your choice, port, core, program, tag, path); console family names (Cemu and `.wua` in a "Wii" collection) no longer raise a false conflict; FBNeo arcade sets and RPCS3 trophy folders are recognised; Bloodborne PC resolves to PlayStation 4.
- **A ROM with no RetroAchievements set** ends as unsupported ("Missing achievements"), not as a failed game, and a set that merely failed to download is retried.
- **Steam's placeholder `userdata/0` folder** was taken for the account, so no game was found; the signed-in user now decides.
- **Library Setup fixes:** step 4 keeps its spinner, falls back to "All" when a filter empties, and "Missing achievements" agrees with "Games with issues"; clicks on the timeline are no longer eaten by the window drag area; text inputs, the platform dropdown and the Add Source dialog work as expected.
- **A game with no logo on Steam** no longer logs a warning.

## [0.6.12-beta] - 2026-11-08

### Fixed

- **0.6.11-beta crashed at every Steam start with a Dusklight shortcut.** The new startup check of Dusklight's achievement files tried to read the places where no file exists, and Millennium's backend crashes when that happens while the plugin is starting. The plugin then never came up ("plugin not running"). The empty places are now skipped, and the startup checks of achievement files run once Steam's window has loaded.

## [0.6.11-beta] - 2026-11-07

### Added

- **The log says why a part of a game's page is empty.** New lines:
  - each start says how the previous one ended and whether it counts towards safe mode;
  - each native port reports whether its achievement file was found, and how many unlocks were read;
  - the Activity feed reports what it showed for a game, and why "Played for the first time" or the achievements were left out (no play time in Steam, no captures, unlocks with no time);
  - a game with no achievement source lists which sources were checked;
  - a game you open that the routing rules leave out is reported;
  - "nothing to walk" says how many games the rules leave out and whether Steam's collections had loaded.

### Fixed

- **Safe mode no longer turns on after a quick restart.** Starting Steam twice within a minute, or Steam starting its page over on its own, counted as two crashes, and the next start switched most of the plugin off (only captures and sections stayed). A start that got going and ran 10 seconds without an error now counts as fine, even when Steam closes it without notice. An install stuck in safe mode by an older version starts normally.
- **The Activity feed on a Steam beta stopped with `GetNewestActivityTime is not a function`.** The plugin's stand-in activity entry now has that step. Once Steam's own activity entry has been seen, the plugin uses Steam's class for the rest of the session, so a later Steam change can't break the stand-in the same way.
- **A game's achievements are looked up again when a source can answer now.** A game once marked "no achievement source" kept that answer for a day, even after its shortcut was pointed at a native port, an emulator or a ROM. Each start now checks these games again.

## [0.6.10-beta] - 2026-11-07

### Changed

- **The log starts fresh instead of growing for ever.** A start finds a log older than 2 days or bigger than 256 KB and moves it to `steam-cartridges.log.1`; the file you send holds this session and a recent one. A short, recent log is kept, so a restart to retry a bug does not hide the session that showed it. The size cap is now 1 MB (it was 2 MB).

### Fixed

- **A Steam beta showed "An error occurred while rendering this content" on a game's page** (`TypeError: Cannot read properties of undefined (reading 'map')` in the Activity feed). The "Added to library" and "Played for the first time" events were built on Steam's screenshot-event class without its constructor; the newer Steam asks that class `screenshots.length > 0` before drawing, and the list did not exist. The events now carry their own answer and an empty list. Found from the tester's stack trace, checked against the beta's code (build 1794022194).

## [0.6.9-beta] - 2026-11-07

### Added

- **The log now says why a Steam page failed to render.** A report of "An error occurred while rendering this content" (Steam's own error box on a game page) came with a log that said nothing about it:
  the plugin's warnings and errors went to Steam's console only. New `[render]` lines carry: an error that reached the window, React's own report naming the component that failed and its parents,
  every `logger.warn` / `logger.error` of the plugin (for example "Could not feed AchievementsFullStore"), and after the first one a `context:` line with the shape of the game being viewed (achievements listed,
  malformed, without icon; media items; which parts are ok), which features are off and which surfaces had trouble. Numbers and feature names only: no title, path or URL. Repeats are counted, not repeated.
- **The log header names the Steam client build** (`[system] steam client: build=...`), read from Steam's own package manifest, so a UI report can be tied to a Steam version.
- **More disc formats find their RetroAchievements game.** PlayStation, PlayStation 2, PSP and Dreamcast games in `.chd` (CD and DVD CHDs, every compression chdman uses), `.cso`, `.gdi` and `.pbp`
  files are hashed the way RetroAchievements does, next to `.iso`, `.bin` and `.cue`. Only the parts of a big image the hash needs are read.
- **The log says why a game could not be hashed**, for example `hash-fail(.chd:chd_codec_cdzs)` (never a file name).

### Fixed

- **PlayStation and PlayStation 2 games now find their RetroAchievements game.** The plugin hashed the boot file's bytes only; RetroAchievements also hashes its name and, for PlayStation, only the
  size its header gives, so no PlayStation disc ever matched. Now checked against RetroAchievements' own hasher. Hashes remembered from earlier versions are dropped once.
- **A game launched from a `.cue` file is hashed from the disc image the cue names**, not from the cue's own text (first `FILE` line, quoted or not, Windows or Linux separators). A `.m3u` playlist
  that lists `.cue` files works too. A cue with no track, no `FILE` line or a missing image is reported in the log instead of producing a wrong hash.
  Reported in [issue #1](https://github.com/gunCannoli/steam-cartridges/issues/1) by lsalazarm99.

## [0.6.8-beta] - 2026-10-31

### Changed

- **Saved keys and passwords are kept as plain text in the plugin's data folder again.** The plugin only ever stores them on your own computer
  and sends each one to its own service, so the extra layer was not worth what it cost. On Linux the keys file is readable by you only.
- **Keys saved by an earlier version are brought over automatically.** The first time Steam starts after the update, every key the plugin had
  stored in the keyring (Linux) or protected with your Windows account is moved into the new format. Nothing for you to do. A key that cannot be
  opened (another Windows user, another PC) is named in the log; add it again in Settings.

### Removed

- **The desktop keyring (`secret-tool`) is no longer used.** It made some Linux setups ask for the keyring password every time Steam started, and the
  plugin waited for that prompt before it could start. If your keyring is locked, the unlock prompt appears one last time while your keys are brought
  over, and never again. `secret-tool` is no longer needed and no longer shown in the log's `[host]` line.

## [0.6.7-beta] - 2026-10-31

### Added

- **Achievement files are found by name, not only by path.** After the known locations, the plugin looks in your user folders (AppData,
  `~/.config`, `~/.local/share`, Documents, Flatpak apps) and the game's own folder for any folder named like the game (Dusklight:
  "dusklight") and, in it, a file named like its achievements file, a few folders down. Every achievement pack gets this too (its `id`
  and file names), and a pack can steer it with `"discover": { "folders": [...], "files": [...] }`. One `[ports]` line says when the search,
  not a known path, found the file.
- **The log opens with the plugin and its version, then the machine.** The first line of every session is `---- steam-cartridges <version> ----`
  (repeated at the top of a rotated or cut log), and a `[system]` line follows with the OS and its build, CPU architecture and count,
  installed memory, language code and Lua build. No host name, user name, path or serial.

### Fixed

- **Every backend call now takes a signed appid.** The Linux 0.6.6-beta logs showed Fetch now, the start-up sync and Link doing nothing:
  each `[sync]` line read `identity=none, metadata=none, achievements=none`, no SteamGridDB, RetroAchievements or Steam request left,
  and Link answered "not a shortcut". The handlers refuse an appid below 2^31, and a signed one (CEF, some Millennium builds) is
  below it. The RPC wrapper now turns `appid` and `shortcut_appid` unsigned once, for every method.
- **More in the log for the next report.** `[rpc] <Method> answered an error: ...` (once per message per session) for a handler that
  answers `{ error }` instead of throwing, `[rpc] <Method>: appid arrived signed` once per method, `artwork=<status>(<source>)` in the
  `[sync]` line, and `ra=hash-fail(.rvz)` naming the ROM extension (a compressed disc image cannot be hashed).
- **A failed `EnsureFresh` is no longer silent.** The sync reported "no parts" as if nothing was found; the call's own error now
  lands in the plugin log and the window.
- **Dusklight on Linux** is recognised by its versioned AppImage (`Dusklight-v2.0.3-linux-x86_64.AppImage`: `programs` takes a trailing
  `*`, a marker may be `{exe}`) and its save file is also looked for in `~/.local/share/TwilitRealm/Dusklight` (a guess from SDL's
  data folder, not yet confirmed by a Linux log).

## [0.6.6-beta] - 2026-10-30

### Fixed

- **Switch and other consoles without a RetroAchievements id searched ScreenScraper wrongly.** The Linux 0.6.5-beta log showed every
  such game sending a request ScreenScraper always refuses (HTTP 400, "systemeid obligatoire"), then a name search with no console,
  so Pokemon Violet, Sword, Scarlet and Brilliant Diamond found nothing. Detect now passes the decided platform, the name search runs
  on that console's ScreenScraper id (Switch 225), and a game with no ROM hash skips the refused request.

### Added

- **A cut or rotated log keeps its head.** The start-up and `[host]` lines (OS, distro, Flatpak, Steam Deck, curl / secret-tool / libcurl,
  versions, which accounts are set) are kept in memory and written again at the top of a fresh file after a rotation, and put in front
  of a shared tail that no longer holds them. A report with only the middle of a run no longer hides which box it came from.
- **RetroAchievements 401 says why.** One line per session tells whether the stored login looks damaged (a space or quote at an edge, a
  control or non-ASCII character, a token that is not 16 letters and digits, a missing part) or is well formed and was refused by
  RetroAchievements (token reset, password changed, other account), with the matching advice. Lengths and character classes only; no
  user name or token, and the old `%q` user name in the warning is gone.
- **A source that fails is no longer shown as "no match".** When ScreenScraper, RetroAchievements, IGDB or Steam's store fails for a
  game, Find matches shows a warning on that game that names the source and the cause: "ScreenScraper timed out. Its server may be
  busy; try this game again in a minute", "RetroAchievements looks offline (its server answered with an error). Nothing is wrong on
  your side; try again later", or a network, firewall or certificate hint. The `[detect]` line says how many sources did not answer.
- **Find matches ends with a network summary** in the log: per source, requests sent, failed, paused and the kind of the last failure.

## [0.6.5-beta] - 2026-10-30

### Changed

- **Setup messages use green, yellow and red.** "Confirmed 1 game and fetching them." showed in red, the colour of an
  error. A message now starts with a tick (green: done), a warning sign (yellow: done with a catch, or you need to act,
  like "No game is in scope of your rules") or nothing (red: an error). Confirming now reads "✓ Confirmed 1 game;
  fetching it now."
- **The log says more about a fetch.** Each game the sync walks now gets one `[sync] sync game "<name>"` line with its
  route, whether web and ScreenScraper are on for it, and what each part answered (`identity=ok(steam-store)`,
  `metadata=unsupported`, ...). Before, only failures were logged, so "it ran and fetched nothing" left no trace. A game
  with several failed parts now lists all of them, not the first.

### Fixed

- **Find matches on Linux looked up nothing.** Every game answered "not in the library (72 shortcuts read)": Steam hands
  shortcut ids above 0x7FFFFFFF to the plugin as negative numbers, and the Library Setup window (Find matches, Yes / No,
  Confirm all) compared them as they came with the unsigned ids in `shortcuts.vdf`. It now turns them back first.

## [0.6.4-beta] - 2026-10-29

### Added

- **Linux downloads images and manuals.** ScreenScraper media, manuals and RetroAchievements badges used to fail on Linux
  ("WinINet is Windows-only"). They now go through `curl` when it is installed; the address (which carries your ScreenScraper
  account) is sent to curl on its input, never on a command line. Without curl the log names it.
- **The start-up log says how to keep keys encrypted on Linux** when no `secret-tool` is installed.
- **A `[host]` line at start-up** says what this machine offers: distro, Flatpak, Steam Deck, desktop, and whether `curl`, `wget`,
  `secret-tool`, `flatpak-spawn` and libcurl are there (tool names and yes / no only). Send it with a report and the next step is clear.
- **A failed download names its reason.** `curl` failures in the log read `curl exit 6: could not resolve host (dns)` (also refused,
  timeout, TLS), and a missing curl inside Flatpak says so.
- **RetroArch's login source is logged** (`[retroarch] login: source=cfg|keychain|none`, keychain files present or not), and the
  Emulator Status window explains, on Linux, that RetroArch's encrypted keychain cannot be read and to add your RetroAchievements key.
- **On Linux your keys file is private to you** (`chmod 600` on the `.env` after every save) when no keyring is available.

### Removed

- `silent_exec.lua`, an unused Windows-only process launcher (`cmd.exe`, kernel32).

### Fixed

- **Linux: multi-disc `.m3u` playlists with relative entries** now resolve (the entry was joined with a backslash, so the disc was
  never found and its hash never computed).
- **Linux: the emulator list shows what you have installed.** DuckStation, PCSX2, Dolphin, PPSSPP, RPCS3 and shadPS4 were looked
  up only under their Windows spellings, so they read "not detected"; they are now found in any capitalisation under
  `~/.config`, `~/.local/share` and Flatpak folders.
- **Linux: the Windows emulator-log list is no longer probed** (it could only point at paths that do not exist there).

## [0.6.3-beta] - 2026-10-28

### Added

- **Verbose beta logging across the whole new-user flow.** Every step leaves a line in the plugin log: boot
  (`ready` with the installed-surfaces count, plus safe mode, legacy-plugin, sections and preload failures);
  rules added/edited/deleted (shape and match count, never names or patterns); sources added/removed and
  status-read failures; credential saves (key names and the store, never values); every scan (`N games, M in
  scope, W to set up (fresh F, achievements A)`); every Find-matches sweep (looked up / proposed / need a link /
  no sources / errors); every refused answer with its error; settings-plumbing failures (config API, backend
  copy, heal, live subscribe). The log keeps 2 MiB before rotating (was 512 KiB) so beta reports keep their depth.

### Fixed

- **Library Setup step 4 lists only the games your rules put in scope — also after onboarding.** Reopening the
  window used to list every shortcut (72 instead of 30 in the report), because the scope filter only applied
  during onboarding. The header counts the out-of-scope rest (`Games to set up: N (M out of scope)`), and says
  so when no game is in scope. Only **Refresh library** still shows every game.
- **Every Detect now says what each source answered.** One `[detect]` line per game in the plugin log names the
  verdict and each source's outcome — a hit, a miss, skipped and why (`off`, `no-account`, `console`,
  `steam-hit`), a rejection, or the error — instead of failing silently. A "Find matches did nothing" report
  now has evidence for every game.
- **Transport failures name their kind and what to check.** A request with no HTTP response is classified
  (`[dns]`, `[refused]`, `[timeout]`, `[tls]`, `[http-module]`), and the first failure per source logs the
  likely cause — a firewall blocking outbound HTTPS, DNS, a proxy — instead of a bare error. A missing
  `http` module (the prime suspect for the Linux "nothing fetched" report) is an ordinary logged failure,
  never a silent throw; the shutdown summary and `GetDiagnostics` carry per-source failure counts.
- **Steam store search sends its User-Agent the way Millennium's binding reads it** (top-level `user_agent`;
  the header form is ignored by libcurl), and the Linux binary-download error says plainly it is Windows-only.

## [0.6.2-beta] - 2026-10-28

### Added

- **Confirm all proposed in Library Setup**: the games list has a **Confirm all proposed (N)** button that validates every
  proposed match at once (reversing the earlier no-batch decision), then fetches the confirmed games in one run. Answered
  games and games with nothing proposed are skipped, never changed; a game whose link fails is reported and the rest still
  confirm.

### Fixed

- **Library Setup says why nothing was found.** Detect names how many shortcuts it read when an id does not resolve
  (`not in the library (N shortcuts read)`, or no-shorcuts-read with the wrong-user hint), instead of the bare
  string. When no metadata lookup ran at all (no source picked or credentialed), the game is flagged and the window
  says "No source searched it: turn on a source in step 1 (Metadata), then Find matches again" instead of a silent
  "Needs a link".
- **The sync walk reports failures and stops re-walking settled games.** Each game whose parts error is counted in
  the progress bar (`17 / 24 games, 1 failed`) and named once in the plugin log (`sync game "<name>": <error>`); the
  done line says how many failed. Achievements no source could answer ("unsupported") now count as settled like
  metadata fallbacks (ADR-0096): they are re-walked only when achievements gain an answerer mid-session (a source
  turned on, an account saved), so an unchanged library no longer replays the same bar every launch.
- **A setup with no accounts no longer re-fetches its whole library on every sync.** An empty fallback record is asked
  again when a source gains an account (the record stamps what the web tier could answer when it was saved), otherwise on
  the normal 24 h cadence — not every 30 min. The sync walk skips settled fallbacks unless a picked source holds an
  account (ADR-0096). Opening the settings panel never started a fetch itself; it showed the start-up or rule-triggered
  sync re-walking unsettled games.
- **Log pointers for faster reports.** A background sync logs why it started (`startup`, `rules`, `services`,
  `confirmed`, `fetch-now`), how many games it walks (new vs missing) and when it is done; a fallback asked again
  because an account was added says so. Every settings write logs its key (`saved`, `did not stick`, `not saved`),
  the start-up logs how many keys the Configuration API and the backend copy hold, and a heal from the backend copy
  is logged with the key names — values never reach the log.

- **Confirming all proposed games no longer times out on a big library.** Every game was confirmed in a single
  call, and 216 games outgrew Millennium's 30-second answer window (`RPC timeout for child`). The window now confirms
  ten games per call with a `Confirming X of N...` line; a failed chunk keeps the earlier confirmations, and clicking
  again resumes where it stopped.
- **RetroAchievements sets attach by ROM hash only, never by title alone.** A title match (19XX, say) put the set on
  the page, but unlocking needs a supported hash, so its achievements could never unlock. Detect no longer proposes a
  set the hash does not support, and Confirm checks the hash again (a swapped ROM, or a proposal from before this fix,
  skips the set with a warning while the Game Info links still apply).
- **The plugin log names more of what a report needs.** The start-up block carries the plugin name and version, every
  setting (sources on/off, options, routing) as flags and counts, per-part stored health (error vs unsupported), and
  the reason a forced lookup answered from disk; the Library Analytics counts land when the panel opens, and a shutdown
  line totals the session's requests, paused sources and errors. Counts and flags only — no names, keys or paths.

## [0.6.1-beta] - 2026-10-27

### Added

- **The Game Data editor filters by Analytics group**: the **Show** dropdown in Manual Edit lists every Library Analytics
  row with its count (All games, Metadata match, Achievements match, Ignored by your rules, Games with issues) instead of
  the **Only games with issues** toggle, so each group can be worked through where it is counted. **Fix issues** still
  opens the editor on the games with issues.

### Fixed

- **The Library Setup count refreshes without reopening the panel**: changing the rules, or the background fetch they
  start finishing, re-reads **Games to set up** at once. It used to stay stale until the settings panel was closed and
  opened again.

## [0.6.0-beta] - 2026-10-27

### Added

- **Onboarding guide**: [Onboarding.md](Onboarding.md) walks through the first run step by step: sources, achievements,
  rules and confirming each game, plus skipping, the new-onboarding prompt after an update and starting over for one game.
- **Library Setup**: a window opened from the top of the plugin's settings (Library Setup › Start). It walks you through
  your sources, achievements and rules, then lists every non-Steam game. **Find matches** looks each one up and proposes a
  match (a Steam game, an IGDB or ScreenScraper game, a RetroAchievements set found by the ROM); you answer each game:
  **Yes**, **No** (then link it by hand, with its platform), **No achievements**, or **Skip**. Only the games you confirm are
  downloaded, and a game you confirmed is never asked again. After setup, **Review your games** opens the same list and says
  how many new games wait for you, and **Refresh library** looks up the games you have not answered yet and fetches again
  the confirmed games that miss data.

### Changed

- **Onboarding is required, for new and existing installs.** The first time you open the plugin's settings, the Library Setup window
  opens by itself and explains each step: what every source gives and needs, how RetroAchievements finds a game (the hash of its
  ROM), and the two kinds of rules. Until you finish it, or choose **(I know what I'm doing, skip)**, the other settings are greyed
  out and the plugin fetches nothing new on its own, even on an install that already holds data. **Next** needs at least one
  source on; with more than 150 non-Steam games waiting to be set up, the Rules step must bring them to 150 or fewer first, and
  step 4 lists only the games your rules put in scope.
- **The Steam Store Mirror is no longer an achievements source.** Steam's achievements are a list a custom game cannot unlock. Steam
  lists stored by an earlier version are removed when they hold no unlocks (a list with unlocks is kept); a game matched to a Steam
  game now asks for RetroAchievements, an achievement pack, or **No achievements** in Library Setup. It stays a source of Game Info and
  artwork.
- **Auto routing is removed; no rules means the plugin scans nothing.** Routing Rules start with **Scan just these** and
  **Exclude these**; an **Advanced rule** keeps the service, title and regex options. Onboarding needs at least one rule.
- **Routing Rules has one "Add rule"**, which opens a large window: pick a simple rule (Scan just these, Exclude these) or an
  advanced one. The Library Setup steps along the top are clickable. The **Refresh library** row and the Steam achievements note are
  gone from the settings panel. The activity cards and community content start **off** on a first run (downloaded media is still
  kept 7 days); Library Analytics no longer calls every game "excluded" when you have no rule yet.
- **A new onboarding is offered after an update**: the first time you open the settings, a small window asks whether to run it, with
  checkmarks to start from zero and to keep your saved credentials, settings and games metadata. Nothing is deleted: what is cleared is moved
  to a backup folder in the plugin's data folder. Skipping asks no more.

- **The card you confirm shows the RetroAchievements game's developer, genre and release year** (kept, so it is looked up once). "Start from zero" in the new-onboarding window switches the keep options off. A Steam match confirms with facts too: the card shows the store game's platform, release year, developer and genres, and names that Game Info, artwork and community come from Steam.
- **Settings › Delete metadata** (last section): delete one game's metadata from the last block of the Game Data editor (editor window and Properties › Cartridge) when the onboarding or a fetch goes wrong. The game is asked again in Library Setup. The library-wide block (and "Delete everything") is removed.
- **Native ports** are an achievements source next to RetroAchievements and Emulators, with an info window listing the supported ports
  (Bloodborne PC, Dusklight) and where they are found in your library.
- **The log says more** (for the logs you share): the emulators found, the native ports and how many games launch each, the sources
  on and the number of rules, and each onboarding step with its counts. No names, keys, paths or rule text.
- **Games step of onboarding**: one "Games to set up" row, the list waits (greyed out) until you click Find matches, and each proposal
  shows platform, release year, genres, developer and collections so you can confirm the right game. The settings count only the games your
  rules put in scope; "Excluded by rules" is now "Ignored by your rules". The skip link is on the first step only.
- **The 150-game limit is now a warning**: the Rules step says how many games will be scanned and asks if that is what you want, in green (up to 150), yellow (up to 250) or red, and a rule is still required. The first step is named Metadata, the Steam rows are tighter with bold labels, the Achievements step lists the supported emulators and native ports, "Add service" became "Add source", "Scan just these" became "Scan only these", and the Add source windows are smaller.
- **Onboarding polish**: a welcome line and the sources explained as Steam rows; the Rules step shows three counts (non-Steam games
  detected, scoped within your rules, waiting to be set up) and the rule window shows how many games a rule catches; skipping asks
  for a confirmation; no source is pre-selected (the Steam Store Mirror, emulators and RetroAchievements start off); Add service and
  Add source open in their own window; the collections list shows every collection instead of cutting it off; the games list opens on
  the first game it shows; "Detect" is now "Find matches".
- The log says the setup gate at start-up (`[startup] setup gate: ...`) and writes a line per saved setting (the key only), with a
  warning when a value read back differs from the one written.
- **A game you link to IGDB or ScreenScraper keeps refreshing from that game**: a link used to be saved as your own edit,
  so its details never updated. Now the game's Game Info is refreshed from the exact game you linked, by its id, never
  looked up by name again, so a refresh cannot swap it for another game. Revert unlinks it; if you also edited the
  details, Revert first drops your edit and goes back to the linked game. Games linked before this version stay as they
  were (your own edit) until you Revert and link them again.
- **Nothing is downloaded for your games until you run Library Setup**: a new install no longer fetches Game Info,
  artwork or achievements for your whole library at start-up; it waits for you to run Library Setup. If you already use
  the plugin, your library counts as set up and every game you have keeps refreshing as before. A game added after setup
  waits until you confirm it in the list.
- **Data an earlier version stored wrong is repaired once, at the first start after an update**: the first such repair
  marks every game whose Steam achievements were saved with raw ids and no icons, so they are rebuilt when you open them.

### Fixed

- **Onboarding: a confirmed game is done.** The list moves to the next game instead of opening a long editor; tweak a game later in the other menus. The Game Info editor opens with the fields of a game fetched a moment ago instead of empty.
- **A game matched to Steam is no longer reported as missing achievements**: the Steam mirror gives none, so it is marked "no achievements" when you confirm it. Confirming a game now fills in its Game Info on the spot (from the Steam match, or IGDB / ScreenScraper), and the card shows the fields filled in, to check or leave.
- **Passwords and keys are hidden as you type** in Add source, with an eye button at the right of the field to show them (hidden by default).
- **The plugin could stop during onboarding's "Find matches"** on a game RetroAchievements knows (a bug in how its facts were kept, from the previous build). Fixed. A source you did not turn on, or that has no account, is also no longer asked.
- **Confirming a RetroAchievements game failed with "could not fetch game data"** when your RetroAchievements login lives in RetroArch (not in `.env`).
- **Collection rules never matched any game** (every count in the Rules step was zero): Steam's collections were read as empty. Fixed.
- **The Add source windows no longer list a source you already added.**
- **A game's art could stay empty forever after it was confirmed** (seen live: a Steam match with no grid art). When the game's data was first resolved before its page was ever opened, the session remembered the answer but not where it put it, and every later view silently did nothing. The answer is now resolved again when nothing is stored, so the art (and identity) land on the next view.

- **Shortcuts without an `appid` in Steam's shortcuts file were ignored.** Steam itself writes an `appid` for every non-Steam game, but
  Lutris, Heroic, Bottles, Steam ROM Manager and others (common on Linux) often do not; the plugin then read the library as empty
  (`shortcuts=0` in the log) and fetched nothing. Such a game now gets the id Steam derives from its exe and name. The log's
  `[startup]` section says whether the file was found and how many games had no id of their own.
- A shortcut whose id Steam reports as a negative number (every id above 2147483647) no longer fails the Steam Store mapping lookup
  with "persists non-Steam shortcuts only"; the backend turns it back into the unsigned id. Seen on Linux, not Linux-specific.
- **Linux**: emulator and trophy detection no longer reads only Windows folders. `%APPDATA%`, `%LOCALAPPDATA%` and
  `%USERPROFILE%` now map to `~/.config`, `~/.local/share` and `$HOME` (or `XDG_CONFIG_HOME` / `XDG_DATA_HOME`), and the log and
  settings files of RetroArch, DuckStation, PCSX2, Dolphin, PPSSPP, RPCS3 and shadPS4 are looked up under their Linux names.
  The plugin log hides `/home/<user>` and starts with `[startup] os=...`, naming the data folder. Not yet checked on a Linux
  machine; Flatpak and Proton locations are still to do.

- **Revert in the Game Data editor fills the game in again at once**: reverting a game whose page you had not opened since
  Steam started left its Game Info empty until you opened the page; it is now fetched right away.

- **Steam achievements show their real names and icons again**: Steam changed the page the achievement names, descriptions
  and icons are read from, so a game matched to a Steam game (Escape from Tarkov, say) showed raw ids such as
  `WelcomeToTarkov` and no icons. They are now read from the page's own data and matched to each achievement by id, and
  secret achievements are marked. A list saved with the wrong data is rebuilt the next time the game's page opens.
- **Linking a game to another Steam game replaces its achievements**: after unlinking a wrong match and linking the right
  game, the old game's list and icons stayed until the 24-hour refresh, and its unlocks were counted against the new list.
  A link or unlink now moves the achievements at once. Unlocks are kept per Steam game, so linking back brings the earlier
  ones back.
- **Game Info finds the right game more often**: a game's exact name now wins over a sequel that contains it (Final Fight
  no longer gets Final Fight 3's details, Joe & Mac no longer gets Joe & Mac 2's), a game listed under another name is
  found by that name (Out of This World), and a search with no game of that name gives no match instead of a random one.
- **Games with accented names (Ōkami, Pokémon) and Doom source ports are recognized**: an accented name now matches its
  plain spelling, and a Doom `.wad` file no longer marks a shortcut as a Wii game.
- **RetroAchievements finds Dreamcast, Nintendo DS, Master System and Game Boy Color games**: they were looked up as
  another console's games.

### Security

- **Saved keys and passwords are encrypted at rest.** On Windows they are protected with your Windows account (DPAPI), on Linux they go to your desktop keyring (`secret-tool`); only where neither exists do they stay plain text, and the log says so. Keys saved by an earlier version are converted automatically at the first start after the update, and the old SteamGridDB key file is folded in. If a saved value cannot be opened (another Windows user, another PC), add it again in Settings.

## [0.5.3-beta] - 2026-10-20

### Added

- **Achievement packs come with the plugin, ready to use**: the Dusklight and Bloodborne packs work as soon as the plugin
  is installed, with nothing to copy. Dusklight gets its 50 achievements with RetroAchievements badges as icons (with a
  RetroAchievements key). Your own packs still go in `millennium/config/steam-cartridges/packs`; a pack of yours with an
  included pack's `id` replaces it, so to change one, copy it there and edit the copy.
- **Pick a pack for a game in Manual Edit**: a game without achievements (or one that uses a pack) has an **Achievement
  pack** dropdown in its Achievements block, listing every pack. **Use pack** gives the game that pack whatever program it
  starts; **Stop using this pack** goes back to automatic. A pack file added while Steam runs shows in the list.

### Changed

- Packs are simpler: a pack whose `exe` names the program a shortcut starts is used for it, and that is all.
- The example packs moved from `examples/achievement-packs` into the plugin. An included pack replaces a built-in game
  only when it is more complete, so Bloodborne keeps its built-in support (which also follows the launcher's settings and
  player profiles). RetroAchievements badges now count as a detail when packs are compared.

### Removed

- The **Achievement packs** section of the settings, with its Import and Reload buttons. Packs are read when Steam starts
  and each time the Achievement pack dropdown shows; a file that is not a valid pack is named, with why, in the plugin's log.

## [0.5.2-beta] - 2026-10-20

### Changed

- The README no longer carries a beta notice, and its notes now match how artwork works: art you set yourself in Steam
  is never replaced.

## [0.5.1-beta] - 2026-10-20

### Added

- **Achievement packs can use RetroAchievements badges as icons**: an achievement may carry `"ra_icon": "476109"`, the
  badge name from its RetroAchievements page. With a RetroAchievements key in the plugin's `.env`, the plugin fetches the
  badge itself (a few per page view, kept in `ra_badges` in its data folder); without a key, or if the download fails,
  the game's icon is shown as before. Your own icons, the `icons` line and a PS4 dump still come first. The Dusklight
  example pack now names a badge for all 50 achievements.

### Changed

- The achievement packs guide is now called `Achievement-Packs.md` (it was all capitals), like the other guide.

## [0.5.0-beta] - 2026-10-20

### Added

- **Achievement packs**: give a non-Steam game achievements with one short JSON file in
  `millennium/config/steam-cartridges/packs` inside your Steam folder: the program the shortcut starts, where the game
  writes its achievements, and the list (names, descriptions; secret, rarity and platinum if you want them). No plugin
  update is needed for a new port. The plugin finds the achievements in the game's file whatever its layout (JSON, INI,
  logs). Packs are used only when no other source gives the game achievements, except that a pack as complete as a
  built-in port (Bloodborne, Dusklight) replaces it, so a pack can update one. Icons: numbered PNGs in a folder named after
  the pack, the game's own icon folder, or your PS4 dump found beside the game. Settings → **Achievement packs** lists your
  packs and their problems, imports a file and reloads the folder, looking the games up again at once; the game's
  Cartridge page shows which pack it uses and whether its files are found. How to write one:
  [Achievement-Packs.md](Achievement-Packs.md), with two examples.

### Fixed

- **Achievements without an icon show a picture**: the game's own icon, or a trophy badge, in the achievements list, the
  unlock toast and the Activity feed, instead of an empty square (Dusklight's achievements have no icons).
- **Two native ports' games no longer share one achievement list**: Bloodborne and Dusklight were stored under the same
  key, so with both in the library one could show the other's list. Each is now stored under its own key; a game stored
  the old way is built again once, its unlocks kept.
- **An emulated game is never linked to a Steam game by its title alone**: "God of War" in PCSX2 is the PS2 game, not
  Steam's 2018 one. Besides the emulator programs already known, this now covers PPSSPP's Windows build
  (`PPSSPPWindows64`), `mame64`, ePSXe, PCSX, Lime3DS, the Switch forks, bsnes, higan, Cxbx, Stella, Yabause and Kronos,
  and any shortcut whose command line or launch options name a ROM or disc image, whatever starts it (a frontend, or a
  script such as EmuDeck's launchers). A link made earlier stays until you change it in the Game Data editor.

## [0.4.0-beta] - 2026-10-20

### Added

- **Dusklight (Twilight Princess PC port) achievements**: a shortcut that launches `Dusklight.exe` gets the game's 50
  achievements, unlocked from its own `achievements.json` (`%APPDATA%\TwilitRealm\Dusklight`, the older `Dusk` folder, or
  `data` beside the exe). Unlock times are when the plugin first sees them; reset clears the file's unlocked flags. Counters
  show as unlocked only.
- **A log file for bug reports**: `millennium/config/steam-cartridges/steam-cartridges.log` inside your Steam folder
  (512 KB, one older copy as `.log.1`). It holds what the plugin did: the services set up (yes/no, never a value), one
  line per web request (source, status, time, the start of an error body), why a game's Game Info came from IGDB,
  ScreenScraper or the empty fallback, and why RetroAchievements found or missed a game (ROM, hash, GameID, credentials
  present). Passwords, keys, tokens and your Windows user name are removed before anything is written, so the file can be
  shared as it is.
- **Adding an account says whether it connected.** After you add IGDB, ScreenScraper, SteamGridDB or RetroAchievements
  the plugin signs in once to check it. A refused account is not kept and the popup says why; a connected one stays open
  and tells you the library is being fetched in the background (it takes a few minutes).
- **A Cartridge page in a game's Properties window.** Right-click a non-Steam game > Properties > **Cartridge** shows the
  game's data to edit right there (Game Info, controller support, players, achievements, and the Steam, IGDB and
  ScreenScraper links), the same form as the Game Data editor, in one column.
- **The log times every achievements save** (one `[store]` line with its size and milliseconds), so a slow store would show up in a bug report.

### Fixed

- **Games added before IGDB or ScreenScraper was set up now get their Game Info when you add it.** They had been saved
  with an empty record that counted as done, so the new account only worked for games added afterwards (or after
  removing and re-adding the game). Empty records are looked up again as soon as a source is available.
- **The fetch progress bar is at the top of the settings panel**, where a theme that resizes or re-lays out the panel
  can no longer push it out of sight.
- **The log hides every saved account name, key and secret wherever it appears**, plus your Steam account id (also on the very first line of a session) and email
  addresses.
- **The settings panel keeps its layout under custom CSS.** A theme that turns the panel into a grid of narrow columns
  (a "Centred Library Manager" style) split each section's cards into separate columns; every section is now one
  full-width column whatever the container does.

## [0.3.0-beta] - 2026-10-19

### Added

- **Link a game to IGDB or ScreenScraper by its id** in Manual Edit: **Search** shows the game the id belongs to (title,
  platforms, year, developers), **Save** keeps its Game Info as your own edit. ScreenScraper also takes the game page's
  address and is best for console and arcade games.
- **Game Info from both web sources**: when IGDB leaves a field empty (developers, publishers, description, release
  date, genres), ScreenScraper fills it, and the other way round, so one account is enough and two give the most.
- **Loading indicators in Manual Edit**: Steam's spinner and what is running ("Searching ScreenScraper...") while it
  reads your library, loads a game, searches or saves, in the card you used.
- **Removed games are forgotten**: a game removed from your library loses its stored data after a week (your own edits
  and achievement unlocks are kept, in case you add it back).

### Changed

- **Manual Edit opens in its own window, as big as the screen**: your games on the left, with **Only games with
  issues** and a count per game; the game on the right, with its missing Game Info, controller support or achievements
  tinted red. Fix them there, mark a game as having **No achievements** (**Retry achievement detection** undoes it), or
  **Ignore issues** to take it off the list. **Fix issues** in Library Analytics opens the first one.
- **A missing publisher is no longer an issue**: fan games and homebrew often have none.

### Removed

- The **Review** popup of Library Analytics: everything it did is in Manual Edit.

### Fixed

- **The wrong IGDB entry for some games**: re-releases with no data won over the original; entries with developers and
  a summary now win.
- **A game you linked by hand could be matched again by title** at the next refresh; a link is now kept as your own
  edit (Revert undoes it).
- **Manual Edit's list**: a fixed game leaves the "with issues" list, a game removed from the library leaves the list
  while the window is open, and **No achievements** is only offered to a game without any.

## [0.2.0-beta] - 2026-10-19

### Added

- **Bloodborne PC trophies**: a shortcut that runs a Bloodborne PC port (Awakenchan's BloodBorneButPc, or pyL1nx's
  bloodborne_pc) gets its 40 trophies in Steam, with PlayStation's rarity, unlocks from the port's trophy log (player
  profiles too) and icons taken from your own game dump. More native ports can be added as they appear.
- **Secret achievements stay secret**: trophies a game marks as hidden (Bloodborne's endings and bosses, PS3 and PS4
  trophies) are hidden in Steam until you unlock them, as on a Steam game.
- **Full Controller Support for console games**: a game IGDB or ScreenScraper lists on a console, a handheld or arcade
  (PlayStation, Xbox, Nintendo, Sega, ...) gets the Full Controller Support badge, unless you chose otherwise for it.
- **A ready-to-use download** on the Releases page: no build needed.
- **[Achievements.md](Achievements.md)**: what each achievements source needs to link a game.

### Fixed

- **Your own artwork is kept**: a game matched to Steam no longer replaces a portrait, hero, logo or wide capsule you
  set yourself; only empty ones are filled.
- **Linking a game to IGDB by hand failed** every time (Game Data editor); it now fetches the game's data.
- **A shortcut whose achievements were not found stayed that way for a day** after an update that can read them; it is
  checked again right away.
- **A softcore RetroAchievements unlock showed as locked**: the profile lookup asked for hardcore unlocks only; it now takes
  both modes, and a refetch no longer drops an unlock already stored.

## [0.1.0-beta] - 2026-10-19

First public beta, for testing. Expect rough edges; please report what you find.

### Added

- **Steam's own app page for any non-Steam game**, on the desktop and in Big Picture: hero and capsule art, the Play bar
  (last played, play time), the Game Info tab (description, developer, publisher, franchise, release date, category
  badges) and the Post-Game Summary and Recordings and Screenshots built from the captures Steam already took.
- **Game Info from the best source available**: a Steam Store match first, then IGDB or ScreenScraper; your own edits
  (Manual Edit) always win.
- **Artwork**: a Steam match brings the native portrait, hero, logo and wide art; other games get artwork and a library
  icon from SteamGridDB.
- **Achievements for non-Steam games**: RetroAchievements for ROMs (hashed locally, no extra tools), RPCS3 and shadPS4
  trophies and the emulator logs it recognises, shown in Steam's own achievements page with Steam's unlock toasts and
  progress bars. Reset Achievements in the settings.
- **Community tab content**: trailers, artwork and game manuals (with a ScreenScraper account).
- **Collections ("buckets") and routing rules**: choose per collection or per game which sources are used.
- **Extension API** for other plugins to push Game Info, screenshots, achievements and unlocks
  (`steam-cartridges-third-party` and `steam-cartridges-local` use it).

### Notes

- A Steam Store match replaces art you set in the native portrait, hero, logo and wide slots; **Clear** in the settings
  removes the match and only the art this plugin wrote.
- Epic and Xbox games, Steam API emulators and PC-game log reading live in separate plugins, not here.
- The Activity feed's "{Username} captured" cards come from the separate Steam Captured Activity plugin.
