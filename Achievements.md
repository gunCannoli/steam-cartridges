# Achievements in Steam Cartridges

Steam Cartridges shows achievements for non-Steam games in Steam's own places: the achievements section of the game's
page, the full achievements view (desktop and Big Picture), the unlock notifications, the Post-Game Summary and the play
bar's progress. This page explains where those achievements come from, and what a game in your library needs so that
Steam Cartridges can find them.

- [How a game gets its achievements](#how-a-game-gets-its-achievements)
- [Achievement sets (groups)](#achievement-sets-groups)
- [Store games](#store-games) (Xbox, GOG, Ubisoft Connect, EA app, Battle.net)
- [Exophase](#exophase) (your public profile, and any game linked to its Exophase page)
- [RetroAchievements](#retroachievements) (ROMs in emulators)
- [RPCS3](#rpcs3-playstation-3) (PlayStation 3)
- [shadPS4](#shadps4-playstation-4) (PlayStation 4)
- [Vita3K](#vita3k-playstation-vita) (PlayStation Vita)
- [Xenia](#xenia-xbox-360) (Xbox 360)
- [Achievement packs](#achievement-packs) (PC ports such as Bloodborne PC and Dusklight, and any game that keeps its own achievement file)
- [PC games that Steam also sells](#pc-games-that-steam-also-sells)
- [Linking a game by hand](#linking-a-game-by-hand)
- [Troubleshooting](#troubleshooting)

## How a game gets its achievements

Steam Cartridges reads the non-Steam game's shortcut (its **Target** and **Launch Options** in Steam's Properties) and
asks the sources below in this order. The first source that applies to the game answers; a game no source applies to
simply has no achievements section, and nothing is requested for it.

| Order | Source | Games | The list comes from | Your unlocks come from | When unlocks reach Steam |
| --- | --- | --- | --- | --- | --- |
| 1 | [Exophase link](#linking-a-game-to-its-exophase-page) | any game you linked to its exophase.com page | that Exophase page | your public Exophase profile (Xbox Live for an Xbox page, when signed in) | when you link it, then when the page opens (at most every 10 min) |
| 2 | [Store games](#store-games) | Xbox, GOG, Ubisoft Connect, EA app and Battle.net games | the store with your sign-in, else your Exophase profile | the same place | at Steam start and when the game closes; every 3 min while you play when they come from Exophase ([details](#when-unlocks-arrive)) |
| 3 | [Built-in ports](#ported-games-the-plugin-knows) | Bloodborne PC, Dusklight | built into the plugin | the port's own trophy file | while you play |
| 4 | [RPCS3](#rpcs3-playstation-3) | PlayStation 3 | the game's `TROPHY.TRP` | RPCS3's `TROPUSR.DAT` | while you play |
| 5 | [shadPS4](#shadps4-playstation-4) | PlayStation 4 | shadPS4's trophy XML | shadPS4's trophy saves | while you play |
| 6 | [Vita3K](#vita3k-playstation-vita) | PlayStation Vita | Vita3K's copy of the game's trophy data | Vita3K's progress file | while you play |
| 7 | [Xenia](#xenia-xbox-360) | Xbox 360 | the game's Xenia profile (`.gpd`) | the same file, written by Xenia Canary | while you play (Xenia Canary) |
| 8 | [RetroAchievements](#retroachievements) | ROMs in an emulator | retroachievements.org, found by the ROM's hash | your RetroAchievements profile, and the emulator's log | while you play ([how](#unlocks-while-you-play)) |
| 9 | [Achievement packs](#achievement-packs) | any other game that writes its own achievement file | your pack file | the file the pack names | while you play |

What each source needs from the shortcut and your setup is in its own section below. A PC game that Steam also sells gets
no list from Steam: [see why](#pc-games-that-steam-also-sells).

**Every game needs a Yes in Library Setup's Games step first** (Settings › Library Setup). A game added after you ran
it gets no achievements, from any source, until you run Library Setup again and confirm it.

"While you play" means Steam Cartridges watches the source's files or the emulator's log during your session and shows
Steam's own unlock notification. Store games are different: the store's own overlay already tells you in game, so their
unlocks reach Steam's page, the Post-Game Summary and the activity feed without a second notification.

Secret achievements (PlayStation trophies, Bloodborne's endings and bosses) stay hidden in Steam until you unlock them,
as on a Steam game.

## Achievement sets (groups)

When a game has expansions, DLC trophy lists, or bonus subsets, Steam Cartridges feeds Steam's native **Achievement Sets**
UI directly — the multi-segment progress bar in the right column, collapsible per-set sections and completion ribbons on the
full Achievements page (Desktop and Big Picture), the In-Game Overlay, and Steam's library progress cache. Single-set games
stay unchanged as a single Base Game list.

| Source | How sets are grouped |
| --- | --- |
| **Exophase** | Base Game plus each DLC / add-on section on the Exophase page. For Steam-matched games linked to Exophase, matching DLCs also pick up their official Steam DLC AppID (purple DLC header and capsule art). |
| **RetroAchievements** | Base Game plus associated Bonus / Challenge / Specialty subsets (`[Subset - …]` on the same console), with unlocks refreshed for both the base set and its subsets. |
| **RPCS3, shadPS4 & Vita3K** | PlayStation `<group>` and trophy `gid` entries from `TROPCONF.SFM` / `TROP.XML` (with localized DLC names from `TROP.SFM`). |
| **Built-in ports** | Bloodborne PC separates the 34 Base Game trophies from the 6 *The Old Hunters* DLC trophies. |
| **Xbox** | Distinct `titleAssociations` when Xbox Live returns them; for single-title Xbox games with DLCs, link the game's Exophase page for full per-DLC grouping. |
| **Achievement packs** | Optional top-level `groups` and per-achievement `group_id` fields ([Achievement-Packs.md](Achievement-Packs.md#achievement-sets-groups)). |

## Store games

For games installed by a store's launcher: the shortcuts Steam Cartridges adds for them (Settings › Game sources ›
**Add source**), and your own shortcuts once linked to the store game (Properties › **Cartridge** › Game data source).
Epic Games Store games are left to the `steam-epic-games` plugin.

| Store | With your sign-in (Settings › Achievements › Add source) | Without it |
| --- | --- | --- |
| Xbox (PC Game Pass and Microsoft Store) | the list, icons, rarity and your unlocks from Xbox Live | your Exophase profile |
| GOG | the list, icons, rarity and your unlocks from GOG | your Exophase profile, else the unlocks GOG Galaxy keeps on this PC (ids only; names when the game is matched to Steam) |
| Ubisoft Connect | the list and your unlocks from Ubisoft | your Exophase profile |
| EA app | no sign-in exists | your Exophase profile |
| Battle.net | no sign-in exists | your Exophase profile |

### When unlocks arrive

- **From the store itself** (Xbox, GOG, Ubisoft with a sign-in): at every Steam start and when the game closes. An Xbox
  game is asked again 20 seconds after it closes (the store can sync late), and when you open its page if the last check
  is over 15 minutes old.
- **From Exophase**: at every Steam start, **every 3 minutes while the game runs**, when it closes and once more 2 minutes
  later (Exophase picks up your unlocks from the store a little late), and when you open its page if the last check is over
  15 minutes old. The in-game check stops after three failures in a row, until the next launch.

Turn on **Mute Steam notifications while playing** (Settings › Third-Party Stores) to keep Steam's own pop-ups quiet during
a store game.

## Exophase

[Exophase](https://www.exophase.com) gathers your achievements from Xbox, PlayStation, Steam, GOG, Ubisoft, EA,
Battle.net and others on one public profile. Steam Cartridges reads that **public** profile: no password, no sign-in.

### Connecting your profile

1. On exophase.com, link the accounts you play on (Xbox, GOG, EA, Battle.net, ...) and make your profile public.
2. In Steam Cartridges: Settings › Achievements › **Exophase**, enter your Exophase username (or profile address).

From then on, store games without a sign-in take their achievements from it ([above](#store-games)). A store game is
matched to a game on your profile by its title, on the platform the store belongs to: a game you have never played there
is not on your profile yet, and has no unlocks until you play it once.

### Linking a game to its Exophase page

Any game can be linked by hand to its page on exophase.com (Properties › **Cartridge** › Achievements › **Exophase**: a
title, or the page's address). That list comes first, before every other source.

- **The list** (names, descriptions, icons, real rarity, and DLC/add-on achievement sets) is read from the page.
- **Your unlocks** are read from your public Exophase profile when you link it (the window says how many), then when you
  open the game's page, at most every 10 minutes. The game is found on your profile by the page you linked, so link the
  page of the platform you play on (the Steam, Xbox or PlayStation page of the same game are three different pages).
- **An Xbox page you have not synced to Exophase yet** takes your unlocks from Xbox Live by achievement name, if you are
  signed in to Xbox.
- A page for a platform your profile has no account on gives the list with every achievement locked; the log says so
  (`platform-not-on-profile`).

Unlocks only ever get added: a later answer that misses one never takes it back.

## RetroAchievements

For ROMs played in an emulator: RetroArch, DuckStation, PCSX2, Dolphin, PPSSPP and other emulators that RetroAchievements
supports. Steam Cartridges finds the game on [RetroAchievements](https://retroachievements.org) by the ROM itself, then
shows that game's achievements with your unlocks.

### What you need

1. **A RetroAchievements account.**
2. **Your account in one of these places** (the first one found is used):
   - **An emulator you are signed in to.** Steam Cartridges reads the login RetroArch, DuckStation, PCSX2, Dolphin or
     PPSSPP saved in its own settings; the emulator the shortcut runs is tried first.
   - **Steam Cartridges' settings:** **Achievements → Add source → RetroAchievements**, with your **Username** and your
     **Web API Key** (on retroachievements.org, in your account's settings, under *Keys*). Steam Cartridges keeps them in
     its own data folder and sends them only to retroachievements.org.

   With both, the emulator's login and the Web API Key are used together.
3. **A shortcut whose command names the ROM file.** The ROM path must be in the shortcut's Target or Launch Options,
   and the file must exist. Put paths with spaces in quotes. For example:

   ```text
   Target:          "C:\Emulators\RetroArch\retroarch.exe"
   Launch Options:  -L cores\mgba_libretro.dll "D:\ROMs\GBA\Metroid Fusion (USA).gba"
   ```

   Shortcuts made by Steam ROM Manager, EmuDeck or RetroArch's playlist export have this form already.

### How the game is found

- **By the ROM's hash**, the way RetroAchievements itself identifies a game: the plugin computes the ROM's
  RetroAchievements hash locally (no extra tools) and asks which game it belongs to. Cartridges, `.zip` files,
  PlayStation, PlayStation 2, PSP and Dreamcast discs (`.cue`/`.bin`, `.iso`, `.chd`, `.cso`, `.gdi`), PSP `.pbp` files
  and `.m3u` playlists (disc 1) are hashed. A ROM is hashed once and remembered.
- **By title**, only when the ROM cannot be hashed: discs of other consoles, arcade romsets, and files the plugin
  cannot read (a `.chd` made by an old version of chdman, or with zstd compression). The shortcut's
  name is matched against RetroAchievements' list for the console, which is guessed from the emulator, core, folder
  or file extension (PS1, PS2, SNES, NES, Game Boy, Game Boy Advance, N64, GameCube, PSP, DS, Genesis, Master System,
  PC Engine, Dreamcast, Saturn, arcade). Name the shortcut after the game.
- **A ROM that RetroAchievements does not support gets no achievements.** If the hash is known not to match any game
  (a hack, a bad dump, another revision), the title is **not** tried: that ROM would never unlock achievements in the
  emulator either. Use a ROM version RetroAchievements supports, or link the game by hand.

### Unlocks when the page opens

Your unlocks come from your RetroAchievements profile, so an unlock earned on another device or another emulator shows
too. Hardcore and softcore unlocks both count. If the game has RetroAchievements subsets (Bonus / Challenge / Specialty),
they are grouped as additional Achievement Sets under the same game and refreshed alongside the base set. The profile is
asked again at most every 30 minutes while you browse.

### Unlocks while you play

Every emulator with RetroAchievements built in sends each unlock to retroachievements.org the moment you earn it. Steam
Cartridges picks it up in one of two ways, and shows Steam's own unlock notification either way.

**1. In real time, from the emulator's log.** When the emulator writes its unlocks to a log file, Steam Cartridges reads
the new lines every 2 seconds, so an unlock shows within seconds. Most emulators don't write that log until you turn it on:

| Emulator | Real time? | Turn on | The log Steam Cartridges reads |
| --- | --- | --- | --- |
| RetroArch | yes | *Settings → Logging*: **Logging Verbosity** and **Log to File** (keep *Frontend Logging Level* at *1 (Info)*, the default) | `logs/retroarch.log` or the timestamped `retroarch__….log` in RetroArch's folder, or in the folder set in *Log Directory* |
| Dolphin | yes | *View → Show Log Configuration*: **Write to File** (under *Logger Outputs*), *Verbosity* **Info**, and tick **Achievements (RetroAchievements)** under *Log Types* | `Logs/dolphin.log` in the user folder Dolphin uses: `User` next to a portable Dolphin (with `portable.txt`), the folder set in Dolphin's registry key, `Documents/Dolphin Emulator` if it exists, else `%APPDATA%\Dolphin Emulator`; on Linux `~/.local/share/dolphin-emu` |
| PPSSPP | yes | *Settings → Tools → Developer tools*: **Log to file**, and in *Logging channels* set **Achievements** to **Info** | `PSP/SYSTEM/DUMP/log.txt` in PPSSPP's `memstick` folder (portable) or `Documents/PPSSPP` |
| DuckStation, PCSX2 | yes | their log file | `duckstation.log`, PCSX2's `logs/emulog.txt`, in their usual folders or next to the emulator |
| Flycast | no | nothing to turn on: its released builds leave unlock lines out of their log | — |

A log is read from where the last check stopped, so old lines never unlock anything twice, and a game's
achievements are matched by their RetroAchievements id, so another game's lines in the same log are ignored.

**2. While you play, from your profile (the fallback).** When an emulator's local log is not active (such as Flycast, or
Dolphin/PPSSPP before logging is enabled), Steam Cartridges checks your RetroAchievements profile for recent unlocks:

- **every 60 seconds** with a Web API Key saved (a lightweight recent-unlocks check), **every 3 minutes** without one (a single unlocks-only request);
- **once more when the game closes**, even when the log was working, so nothing earned at the end is missed;
- **not at all during play** when the emulator's local log is active (the log is instant and uses zero API calls);
- after a failed request it waits twice as long (up to 15 minutes), and asks at most 120 times in one session.

Nothing to set up: it uses the same account as the page. An unlock found this way keeps the time the server recorded.
Turning RetroAchievements off as a source turns this off too.

**Checking which one you get.** Open **Settings → Achievements → Emulators** (the status icon) to see whether each detected
emulator's live log is active and which settings are still off. Each time Steam starts, the plugin log
(`<your Steam folder>/millennium/config/steam-cartridges/steam-cartridges.log`) has one line per emulator your shortcuts use,
read from the emulator's own settings and log folder:

```text
[emulators] setup: retroarch: shortcuts=40 installs=1 log-setting=on log-files=1 timestamped=5 live=log fallback=profile-check
[emulators] setup: ppsspp: shortcuts=12 installs=1 log-setting=off(Log-to-file) log-files=0 live=no(log setting off) fallback=profile-check
[emulators] setup: flycast: shortcuts=8 installs=1 log-setting=no-unlock-line log-files=0 live=no(release builds log no unlock line) fallback=profile-check
```

`live=log` means unlocks are read from the emulator's log the moment they happen; otherwise the reason is in brackets and
unlocks come from the profile check (`fallback=`). With RetroArch's *Timestamp Log Files* on, RetroArch writes a new log per
run: the whole log folder is checked every few seconds and the newest file is read, so a run that started after the game
did is still picked up (`timestamped=` counts the files found).

Each play session then leaves two lines:

```text
[observer] game 1234567890: watching: source=retroachievements emulator=dolphin logs=0 (none) emulator-log=off(WriteToFile,Verbosity<Info,RetroAchievements-log-type) ... web-check=every 120s (key=yes) and at quit
[observer] game 1234567890: session ended after 34 min: checks=1012, unlocks new from logs=0 (log lines for this game=0), from RetroAchievements=3; web asks=17 failed=0
```

`emulator-log=off(...)` names the settings still to turn on for real-time unlocks; `on` means the log is set up.

## RPCS3 (PlayStation 3)

For PS3 games in [RPCS3](https://rpcs3.net). The trophy list comes from the game's own trophy data, the unlocks from
RPCS3's trophy save (`TROPUSR.DAT`).

### What you need

1. **The game's `EBOOT.BIN` (or its `PS3_GAME` folder) in the shortcut's command**, for example
   `"C:\Emulators\RPCS3\rpcs3.exe" --no-gui "D:\PS3\Game\PS3_GAME\USRDIR\EBOOT.BIN"`.
   **Or a disc image:** `"C:\Emulators\RPCS3\rpcs3.exe" --no-gui "D:\PS3\Game.iso"`. The trophy list is read from inside
   the image.
2. **The game's trophy data:** the game's own `TROPDIR` (in `PS3_GAME`, up to two folders above the `EBOOT.BIN`, or inside
   the `.iso`), or the copy RPCS3 keeps in its `dev_hdd0/home/<user>/trophy` folder. A game RPCS3 has never run shows its
   whole list from the game's `TROPHY.TRP`, every trophy locked: RPCS3 records your unlocks only once you play it there.
3. **RPCS3's own trophy saves**, created when you earn trophies in it. If you moved RPCS3's `dev_hdd0` folder
   (`config/vfs.yml`), it is found there too.

When the shortcut's command does not lead to the game's trophy set, the set is matched by title: the shortcut's name (or
the game file's name) against the titles of the sets RPCS3 installed, only when they name the same game.

RPCS3's log is also read while you play. This source is built from RPCS3's documented formats and is not yet tested on
a real installation; please report what you see.

**Icons and rarity (every emulator source: RPCS3, shadPS4, Vita3K, Xenia).** Icons are read from the emulator's or the
game's files and shrunk for Steam (a long list fills in over a few visits to the game's page). The emulators keep no
rarity, so a list shows an estimate by grade (Platinum 5 %, Gold 15 %, Silver 30 %, Bronze 60 %). The real figures come
from Exophase's public pages (Settings › Achievements › **Trophy rarity from Exophase**, no account needed). When Exophase is unreachable, the estimates stay and nothing else changes.

## shadPS4 (PlayStation 4)

For PS4 games in [shadPS4](https://shadps4.net). The trophy list comes from the game's trophy XML, the unlocks from
shadPS4's trophy save.

### What you need

1. **shadPS4 in the shortcut's command**, and the game: its `eboot.bin` path, or its title id (`CUSA00000`).
2. **The trophy list shadPS4 keeps**: current builds keep it in `trophy\<NPWR…>\Xml\TROP.XML` in shadPS4's user folder
   (`%APPDATA%\shadPS4`, or `user` next to the shadPS4 program), found by the game's title; older builds used
   `user\trophy\<title id>`. A trophy XML in the game folder's `trophy` or `sce_sys\trophy` folder works too.
3. **shadPS4's trophy saves** (`home\1000\trophy\<NPWR…>.xml`), created when you earn trophies in it.

shadPS4's log is also read while you play. Like RPCS3, this source is not yet tested on a real installation.

## Vita3K (PlayStation Vita)

For PS Vita games in [Vita3K](https://vita3k.org). The trophy list and icons come from the copy Vita3K makes of the game's
trophy data on its first boot, the unlocks from Vita3K's own progress file. No sign-in, nothing is sent anywhere; it works
the same on Windows and Linux.

### What you need

1. **The game's title id in the shortcut's command:** Vita3K's own `-r` option, for example
   `"C:\Emulators\Vita3K\Vita3K.exe" -r PCSE00001`.
2. **The game booted once in Vita3K**, so its trophy definitions exist (a game never started says so in the log).
3. **Vita3K's folder:** found next to the program (a `portable` folder, or `pref-path` in `config.yml`), or at Vita3K's
   usual place (`%APPDATA%\Vita3K\Vita3K`; `~/.local/share/Vita3K/Vita3K` on Linux, also inside a Flatpak). With several
   user profiles, the one `config.yml` names, else the first, is read.

Unlocks show while you play: Vita3K rewrites its progress file (`TROPUSR.DAT`) at each unlock, and the file is read every
few seconds during your session. It is built from Vita3K's source
and PlayniteAchievements' reader and not yet tested on a real installation; please report what you see.

## Xenia (Xbox 360)

For Xbox 360 games in [Xenia](https://xenia.jp). The list, texts, icons and gamerscore come from the game's profile file,
which Xenia writes when the game runs; no sign-in, nothing is sent anywhere.

**Unlocks need Xenia Canary.** Canary saves an unlock to the game's `.gpd` the moment it happens, and that file is read every
few seconds while you play. The original Xenia build does not save unlocks at all, so with it the list shows but stays locked.

### What you need

1. **A Xenia command that Steam Cartridges can tie to one game:** the game's `.xex` in the command (its title id is read from
   the file), or a folder or file named after the title id, or, for an `.iso`, a shortcut **name** that matches the game's
   title in Xenia (punctuation and case do not matter).
2. **The game played once in Xenia**, so `content\<profile>\FFFE07D1\00010000\<account>\<TITLEID>.gpd` exists next to the
   account's `Account` file. Every Xenia build's folder named in a command, and the usual `Xenia` folders in your user
   folders, are searched; an achievement unlocked in any build's copy counts, with its earliest time.

Rarity is a tier by gamerscore (Xenia has no global statistics). Like Vita3K this is built from the file format and not yet
tested on a real installation; please report what you see.

## Achievement packs

A pack tells Steam Cartridges where a game writes its achievements and what they are. It is how PC ports of console
games, and any other game that keeps its own achievement file, get achievements in Steam, with unlocks shown while you
play. Some come with the plugin; you can write your own.

### Ported games the plugin knows

PC ports of console games that record trophies in their own file. The trophy list (names, descriptions, grades, secret
trophies and PlayStation rarity) is built in; the unlocks come from the port's own trophy log. These are asked before the
emulators (order 3 in the table above).

| Game | Port | The shortcut runs | Unlocks are read from |
| --- | --- | --- | --- |
| Bloodborne (CUSA03173) | [BloodBorneButPc](https://github.com/Awakenchan/BloodBorneButPc) | `Bloodborne.exe` or `Bloodborne Launcher.exe` | `user\trophies.log` |
| Bloodborne (CUSA03173) | [bloodborne_pc](https://github.com/pyL1nx/bloodborne_pc) | `Bloodborne.exe` or `Play Bloodborne.exe` | `user\trophies.log` |
| Bloodborne (CUSA00900) | [bbhost](https://github.com/droogie/bbhost) | `bbhost.exe` (or `bbhost` on Linux) | `%LOCALAPPDATA%\bbhost\data\trophies.txt`, `data\trophies.txt`, or `paths.data` in `bbhost.toml` |
| The Legend of Zelda: Twilight Princess | [Dusklight](https://github.com/TwilitRealm/dusklight) | `Dusklight.exe` | `%APPDATA%\TwilitRealm\Dusklight\achievements.json`, or `data` beside the exe |

#### What a port needs

1. **The port installed as it ships.** The shortcut's Target must be one of the port's programs above, in the port's own
   folder (Steam Cartridges recognises the port by its engine files next to it).
2. **The port's own trophy log.** Its launcher keeps it in the saves folder: `user` in the port's folder, or the saves
   folder you chose in the launcher. Each player profile has its own log, and the launcher's current profile is used.
3. **For trophy icons, your game dump.** The icons are read from your own dump
   (`sce_sys\trophy\trophy00.trp`, in the game folder you chose in the port's launcher) and shrunk to Steam's
   achievement icon size, once. Without the dump, trophies show without icons, and the icons appear once the dump is
   found. Steam Cartridges ships none of the game's art.

The platinum is added once every base-game trophy is unlocked, as on a PlayStation (The Old Hunters' trophies do not
count, and appear in their own *The Old Hunters* achievement set). Unlocks show while you play: the log is read during your session.

Dusklight has no trophies: its 50 achievements have no grades, rarity or platinum, and no icons of their own (they show the
game's icon). Its unlock times are when Steam Cartridges first sees them.

### Your own packs

A pack is a short JSON file you put in `<Steam>\millennium\config\steam-cartridges\packs\`: the program the shortcut
starts, where the game writes its achievements, and the list. Steam Cartridges reads the game's file by itself, whatever
its layout. Your packs are asked last (order 9), when no other source gives the game achievements, except that a pack as
complete as a built-in port replaces it. Packs for Dusklight and Bloodborne come with the plugin, ready to use and to copy
([backend/packs](backend/packs)). Any other port, or an updated list for one of these, is a pack: no plugin update needed.
How to write one: [Achievement-Packs.md](Achievement-Packs.md).

## PC games that Steam also sells

A non-Steam copy of a game Steam sells (a DRM-free copy, a copy from another store) is matched to the Steam game for its
Game Info and artwork, but **not for its achievements**. Steam's achievement list for a game you do not own on Steam can
never be unlocked, so Steam Cartridges does not show it.

To give such a game achievements:

- **A store game** (Xbox, GOG, Ubisoft, EA, Battle.net) gets them from that store or your Exophase profile
  ([Store games](#store-games)).
- **Any other copy:** link it to its Exophase page ([above](#linking-a-game-to-its-exophase-page)). Pick the page of the
  platform where you earn the achievements; it shows your unlocks when that game is on your public Exophase profile.
- **A game that writes its own achievement file:** an [achievement pack](#achievement-packs).
- Otherwise, mark it as having **No achievements** so it is not looked up again.

## Linking a game by hand

Open the game's **Properties › Cartridge**, or Steam Cartridges settings → **Library Analytics → Manual Edit** (every game
full screen; **Only games with issues** shows the ones missing something, tinted red). The Achievements card links the
game's achievements to:

- **RetroAchievements:** the game's address (`https://retroachievements.org/game/1234`) or its id, when the automatic match
  picked the wrong game or the ROM cannot be hashed.
- **Exophase:** a title or an exophase.com page ([details](#linking-a-game-to-its-exophase-page)).
- **Achievement pack:** one of the packs you have, for a game the pack does not recognise by itself.
- **No achievements:** the game has none; detection stays off for it. **Retry achievement detection** turns it back on.

A store game is linked from the **Game data source** card instead: pick the store, then the game. Its Game Info and
achievements arrive a moment later. **Unlink** on either card undoes the link.

## Troubleshooting

- **No achievements section at all:** no source applies to the shortcut. Check the source's *What you need* above
  (most often: the ROM path is missing from the shortcut's command, or the file was moved). A PC game Steam also sells needs
  a link ([see above](#pc-games-that-steam-also-sells)).
- **A game that was not found is not looked up again for a day.** Use **Fetch now** in Manual Edit to look it up now
  (after fixing the shortcut, for example). An update of Steam Cartridges that adds a source looks again by itself.
- **RetroAchievements shows nothing:** check that you are signed in (an emulator's login, or the Web API Key in
  Achievements → Add source), and that RetroAchievements supports your ROM's version (its game page lists the supported
  hashes).
- **RetroAchievements unlocks appear a few minutes late, or only when the game closes:** that is the profile check (see
  [Unlocks while you play](#unlocks-while-you-play)). For unlocks the moment they happen, turn on the emulator's log (the
  table there says which settings); the `[emulators] setup:` line at Steam start and the `emulator-log=off(...)` line of a session name what is missing.
- **A store or Exophase game shows its list but nothing unlocked:** check that your Exophase profile is public and has
  that platform's account linked, and that Exophase shows the game on your profile (play it once after linking the
  account). With a store sign-in, check that its account still reads **Synced** (**Expired** means sign in again).
- **An Exophase link shows the wrong list:** link the page of the platform you play on; Unlink and link again to change it.
- Report anything else in an [issue](../../issues), with the whole log
  (`<your Steam folder>/millennium/config/steam-cartridges/steam-cartridges.log`).
