# Achievements in Steam Cartridges

Steam Cartridges shows achievements for non-Steam games in Steam's own places: the achievements section of the game's
page, the full achievements view (desktop and Big Picture), the unlock toasts, the Post-Game Summary and the play bar's
progress. This page explains where those achievements come from, and what a game in your library needs so that
Steam Cartridges can link it to a source.

- [How a game gets its achievements](#how-a-game-gets-its-achievements)
- [RetroAchievements](#retroachievements) (ROMs in emulators)
- [Steam](#steam) (a non-Steam copy of a game Steam sells)
- [Native PC ports](#native-pc-ports) (Bloodborne PC, Dusklight)
- [RPCS3](#rpcs3-playstation-3) (PlayStation 3)
- [shadPS4](#shadps4-playstation-4) (PlayStation 4)
- [Vita3K](#vita3k-playstation-vita) (PlayStation Vita)
- [Xenia](#xenia-xbox-360) (Xbox 360)
- [Achievement packs](#achievement-packs) (any other game that keeps its own achievement file)
- [Linking a game by hand](#linking-a-game-by-hand)
- [Troubleshooting](#troubleshooting)

## How a game gets its achievements

Steam Cartridges reads the non-Steam game's shortcut (its **Target** and **Launch Options** in Steam's Properties) and
asks the sources below in this order. The first source that applies to the game answers; a game no source applies to
simply has no achievements section, and nothing is requested for it.

| Order | Source | Games | The list comes from | Your unlocks come from | Unlocks while you play |
| --- | --- | --- | --- | --- | --- |
| 1 | [Steam](#steam) | a PC game Steam also sells | Steam's public store pages | nowhere: the list shows all locked | no |
| 2 | [Native PC ports](#native-pc-ports) | Bloodborne PC, Dusklight | built into the plugin | the port's trophy log | yes |
| 3 | [RPCS3](#rpcs3-playstation-3) | PlayStation 3 | the game's `TROPHY.TRP` | RPCS3's `TROPUSR.DAT` | yes |
| 4 | [shadPS4](#shadps4-playstation-4) | PlayStation 4 | shadPS4's trophy XML | shadPS4's trophy saves | yes |
| 5 | [Vita3K](#vita3k-playstation-vita) | PlayStation Vita | Vita3K's copy of the game's trophy data | Vita3K's progress file | when the page opens |
| 6 | [Xenia](#xenia-xbox-360) | Xbox 360 | the game's Xenia profile (`.gpd`) | the same file | when the page opens |
| 7 | [RetroAchievements](#retroachievements) | ROMs in an emulator | retroachievements.org, found by the ROM's hash | your RetroAchievements profile, and the emulator's log | yes ([how](#unlocks-while-you-play)) |
| 8 | [Achievement packs](#achievement-packs) | any other game that writes its own achievement file | your pack file | the file the pack names | yes |

What each source needs from the shortcut and your setup is in its own section below.

**Every game needs a Yes in Library Setup's Games step first** (Settings › Library Setup). A game added after you ran
it gets no achievements, from any source, until you run Library Setup again and confirm it.

Unlocks reach Steam two ways: when you open the game's page (what the source has now), and **while you play**, when
Steam Cartridges watches the source's files or the emulator's log and shows Steam's own unlock toast.

Secret achievements (PlayStation trophies, Bloodborne's endings and bosses) stay hidden in Steam until you unlock them,
as on a Steam game.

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
too. Hardcore and softcore unlocks both count. The profile is asked again at most every 30 minutes while you browse.

### Unlocks while you play

Every emulator with RetroAchievements built in sends each unlock to retroachievements.org the moment you earn it. Steam
Cartridges picks it up in one of two ways, and shows Steam's own unlock notification either way.

**1. In real time, from the emulator's log.** When the emulator writes its unlocks to a log file, Steam Cartridges reads
the new lines every 2 seconds, so an unlock shows within seconds. Most emulators don't write that log until you turn it on:

| Emulator | Real time? | Turn on | The log Steam Cartridges reads |
| --- | --- | --- | --- |
| RetroArch | yes | *Settings → Logging*: **Logging Verbosity** and **Log to File** (keep *Frontend Logging Level* at *1 (Info)*, the default) | `logs/retroarch.log` or the timestamped `retroarch__….log` in RetroArch's folder, or in the folder set in *Log Directory* |
| Dolphin | yes | *View → Show Log Configuration*: **Write to File**, *Verbosity* **Info**, and the **RetroAchievements** (Achievements) log type | `User/Logs/dolphin.log` (next to a portable Dolphin, else in `Documents/Dolphin Emulator` or `%APPDATA%\Dolphin Emulator`) |
| PPSSPP | yes | *Settings → Tools → Developer tools*: **Log to file**, and in *Logging channels* set **Achievements** to **Info** | `PSP/SYSTEM/DUMP/log.txt` in PPSSPP's `memstick` folder (portable) or `Documents/PPSSPP` |
| DuckStation, PCSX2 | yes | their log file | `duckstation.log`, PCSX2's `logs/emulog.txt`, in their usual folders or next to the emulator |
| Flycast | no | nothing to turn on: its released builds leave unlock lines out of their log | — |

A log is read from where the last check stopped, so old lines never unlock anything twice, and a game's
achievements are matched by their RetroAchievements id, so another game's lines in the same log are ignored.

**2. A few minutes later, from your profile (the fallback).** While a game with a RetroAchievements set runs, and its
emulator's log has reported none of its unlocks this session, Steam Cartridges asks your RetroAchievements profile for new
unlocks:

- **every 2 minutes** with a Web API Key saved (one request), **every 5 minutes** without one (two requests);
- **once more when the game closes**, even when the log was working, so nothing earned at the end is missed;
- not at all for a game whose log is already reporting unlocks while it runs (the log is faster);
- after a failed request it waits twice as long (up to 15 minutes), and asks at most 60 times in one session.

Nothing to set up: it uses the same account as the page. An unlock found this way keeps the time the server recorded.
Turning RetroAchievements off as a source turns this off too.

**Checking which one you get.** Each play session leaves two lines in the plugin log
(`<your Steam folder>/millennium/config/steam-cartridges/steam-cartridges.log`):

```text
[observer] game 1234567890: watching: source=retroachievements emulator=dolphin logs=0 (none) emulator-log=off(WriteToFile,Verbosity<Info,RetroAchievements-log-type) ... web-check=every 120s (key=yes) and at quit
[observer] game 1234567890: session ended after 34 min: checks=1012, unlocks new from logs=0 (log lines for this game=0), from RetroAchievements=3; web asks=17 failed=0
```

`emulator-log=off(...)` names the settings still to turn on for real-time unlocks; `on` means the log is set up.

## Steam

For a non-Steam copy of a game that Steam also sells (a DRM-free copy, a copy from another store). The game uses the
Steam game's own achievement list, icons and global rarity, read from Steam's public pages.

### What you need

1. **A PC game.** With Auto Mode (on by default), every shortcut that does not run an emulator is matched to a Steam
   game. A routing rule can include or exclude games from the **Steam Store Mirror** service.
2. **A match to the right Steam game.** The shortcut's title is matched against the games Steam already knows about,
   then against Steam's store search; near matches are suggestions you accept. You can also link it by hand
   ([below](#linking-a-game-by-hand)).

Emulators and native PC ports are never matched to a Steam game automatically: their shortcut's title is a ROM or a
console game, not a Steam product.

### Unlocks

The Steam source gives the **list**: names, descriptions, icons and global rarity. It does not read your Steam account
(you do not own the game on Steam), so the game shows its full list, all locked.

## Native PC ports

PC ports of console games that record trophies in their own file. The trophy list (names, descriptions, grades,
secret trophies and PlayStation rarity) is built in; the unlocks come from the port's own trophy log.

### Supported ports

| Game | Port | The shortcut runs | Unlocks are read from |
| --- | --- | --- | --- |
| Bloodborne (CUSA03173) | [BloodBorneButPc](https://github.com/Awakenchan/BloodBorneButPc) | `Bloodborne.exe` or `Bloodborne Launcher.exe` | `user\trophies.log` |
| Bloodborne (CUSA03173) | [bloodborne_pc](https://github.com/pyL1nx/bloodborne_pc) | `Bloodborne.exe` or `Play Bloodborne.exe` | `user\trophies.log` |
| Bloodborne (CUSA00900) | [bbhost](https://github.com/droogie/bbhost) | `bbhost.exe` (or `bbhost` on Linux) | `%LOCALAPPDATA%\bbhost\data\trophies.txt`, `data\trophies.txt`, or `paths.data` in `bbhost.toml` |
| The Legend of Zelda: Twilight Princess | [Dusklight](https://github.com/TwilitRealm/dusklight) | `Dusklight.exe` | `%APPDATA%\TwilitRealm\Dusklight\achievements.json`, or `data` beside the exe |

### What you need

1. **The port installed as it ships.** The shortcut's Target must be one of the port's programs above, in the port's own
   folder (Steam Cartridges recognises the port by its engine files next to it).
2. **The port's own trophy log.** Its launcher keeps it in the saves folder: `user` in the port's folder, or the saves
   folder you chose in the launcher. Each player profile has its own log, and the launcher's current profile is used.
3. **For trophy icons, your game dump.** The icons are read from your own dump
   (`sce_sys\trophy\trophy00.trp`, in the game folder you chose in the port's launcher) and shrunk to Steam's
   achievement icon size, once. Without the dump, trophies show without icons, and the icons appear once the dump is
   found. Steam Cartridges ships none of the game's art.

The platinum is added once every base-game trophy is unlocked, as on a PlayStation (The Old Hunters' trophies do not
count). Unlocks show while you play: the log is read during your session.

Dusklight has no trophies: its 50 achievements have no grades, rarity or platinum, and no icons of their own (they show the
game's icon). Its unlock times are when Steam Cartridges first sees them.

Any other port, or an updated list for these, is an [achievement pack](#achievement-packs): no plugin update needed.

## Achievement packs

A pack is a short JSON file you put in `<Steam>\millennium\config\steam-cartridges\packs\`: the program the shortcut
starts, where the game writes its achievements, and the list. Steam Cartridges reads the game's file by itself, whatever its
layout. Packs are used only when no other source gives the game achievements, except that a pack as complete as a
built-in port (Bloodborne, Dusklight) replaces it. Some packs come with the plugin, ready to use (Dusklight, Bloodborne:
[backend/packs](backend/packs)). How to write one: [Achievement-Packs.md](Achievement-Packs.md).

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
rarity, so a list shows an estimate by grade (Platinum 5 %, Gold 15 %, Silver 30 %, Bronze 60 %). With **Steam
Cartridges: Third Party** installed, the real figures come from Exophase's public pages (setting "Trophy rarity for
emulator games", no account). When Exophase is unreachable, the estimates stay and nothing else changes.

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

Unlocks are read when the game's page opens; this source has no live in-game watcher yet. It is built from Vita3K's source
and PlayniteAchievements' reader and not yet tested on a real installation; please report what you see.

## Xenia (Xbox 360)

For Xbox 360 games in [Xenia](https://xenia.jp) (Canary included). The list, texts, icons and gamerscore come from the
game's profile file, which Xenia writes when the game runs; no sign-in, nothing is sent anywhere.

### What you need

1. **A Xenia command that Steam Cartridges can tie to one game:** the game's `.xex` in the command (its title id is read from
   the file), or a folder or file named after the title id, or, for an `.iso`, a shortcut **name** that matches the game's
   title in Xenia (punctuation and case do not matter).
2. **The game played once in Xenia**, so `content\<profile>\FFFE07D1\00010000\<account>\<TITLEID>.gpd` exists next to the
   account's `Account` file. Every Xenia build's folder named in a command, and the usual `Xenia` folders in your user
   folders, are searched; an achievement unlocked in any build's copy counts, with its earliest time.

Rarity is a tier by gamerscore (Xenia has no global statistics). Like Vita3K this is built from the file format and not yet
tested on a real installation; please report what you see.

## Linking a game by hand

Steam Cartridges settings → **Library Analytics → Manual Edit** opens every game full screen. Turn on **Only games
with issues** (or use **Fix issues**) to see the games missing something; what they miss is tinted red. For a game you
can:

- **Link RetroAchievements:** paste the game's RetroAchievements URL (`https://retroachievements.org/game/1234`) or its
  id. Use this when the automatic match picked the wrong game.
- **Steam link:** search Steam and link the same game, for its achievement list.
- **No achievements:** the game has none; turn achievement detection off for it. **Retry achievement detection** turns
  it back on.
- **Fetch now:** look the game up again now.
- **Ignore issues:** take the game off the issues list without changing anything.

## Troubleshooting

- **No achievements section at all:** no source applies to the shortcut. Check the source's *What you need* above
  (most often: the ROM path is missing from the shortcut's command, or the file was moved).
- **A game that was not found is not looked up again for a day.** Use **Fetch now** in Manual Edit to look it
  up now (after fixing the shortcut, for example). An update of Steam Cartridges that adds a source looks again by itself.
- **RetroAchievements shows nothing:** check that you are signed in (an emulator's login, or the Web API Key in
  Achievements → Add source), and that RetroAchievements supports your ROM's version (its game page lists the supported
  hashes).
- **RetroAchievements unlocks appear a few minutes late, or only when the game closes:** that is the profile check (see
  [Unlocks while you play](#unlocks-while-you-play)). For unlocks the moment they happen, turn on the emulator's log (the
  table there says which settings); the log line `emulator-log=off(...)` names what is missing.
- Report anything else in an [issue](../../issues), with the Steam log lines around it.
