# Achievement packs

An achievement pack gives a non-Steam game achievements from one short file you write or download. It is for PC ports
and fan projects that keep their own achievement file (a native port of a console game, a decompilation, a remake) and
that no other source knows. You need no update of Steam Cartridges: drop the file in a folder. If the file names the
program your shortcut starts, the game uses it; for any other game, pick the pack in **Manual Edit**.

- [Packs included with the plugin](#packs-included-with-the-plugin)
- [The folder](#the-folder)
- [Giving a game a pack by hand](#giving-a-game-a-pack-by-hand)
- [Writing a pack](#writing-a-pack)
- [Where the achievements file is: `files`](#where-the-achievements-file-is-files)
- [Icons](#icons)
- [Achievement sets (groups)](#achievement-sets-groups)
- [The platinum](#the-platinum)
- [Which pack is used](#which-pack-is-used)
- [Checking a pack](#checking-a-pack)
- [Finding where a game writes its achievements](#finding-where-a-game-writes-its-achievements)

## Packs included with the plugin

Some packs come with Steam Cartridges and work as soon as it is installed: nothing to copy. Add the game as a non-Steam
shortcut and its achievements show.

| Pack | Game | Gives |
| --- | --- | --- |
| `dusklight` | Dusklight | Its 50 achievements, with RetroAchievements badges as icons when you have a RetroAchievements key. |
| `bloodborne` | Bloodborne PC ports | Its trophies with rarity, secret trophies and the platinum. The built-in Bloodborne support stays in use (it also follows the launcher's settings and player profiles); this pack is a starting point to copy and edit. |

They are in the plugin's own `backend\packs` folder, which an update replaces: never edit them there. To change one, copy it
into your folder (below) and edit the copy, keeping its `id`: your pack replaces the included one. Both are also good
examples to start your own from.

## The folder

```
<Steam>\millennium\config\steam-cartridges\packs\
```

Every `.json` file there is read as a pack, besides the included ones. The folder survives updates of the plugin.
Packs are read when Steam starts, and again each time the **Achievement pack** list shows (below). A file that is not a valid pack
is skipped, and the plugin's log (`steam-cartridges.log` in `millennium\config\steam-cartridges`) says why in plain
words (`files[0] is not a full path`, `achievements[3] has no name`).

## Giving a game a pack by hand

A pack is used by itself for the shortcuts whose program it names in `exe`. For a game it does not name, or one with no
achievements yet: open **Manual Edit** (or the game's **Properties → Cartridge**), and in the **Achievements** block pick
the pack in **Achievement pack**, then press **Use pack**. The list shows every pack, the included ones and yours. The game
keeps that pack whatever program it starts; **Stop using this pack** goes back to finding its achievements by itself.
The dropdown shows for a game without achievements, and for a game that already uses a pack.

## Writing a pack

A pack has four fields:

```json
{
  "id": "dusklight",
  "exe": ["Dusklight.exe"],
  "files": [
    "{game}/data/achievements.json",
    "%APPDATA%/TwilitRealm/Dusklight/achievements.json"
  ],
  "achievements": [
    { "id": "hero_of_twilight", "name": "Hero of Twilight", "description": "Deliver the finishing blow to Ganondorf." },
    { "id": "three_heart_clear", "name": "Hero Mode", "description": "Defeat Ganondorf with only 3 heart containers." }
  ]
}
```

| Field | What to write |
| --- | --- |
| `id` | The pack's name: lower case letters, digits, `-` and `_`. Your stored achievements are filed under it, so keep it. |
| `exe` | The program your Steam shortcut starts, as in its **Target** (`"Dusklight.exe"`, any case). For a common name such as `game.exe`, add its folder: `"Dusklight/game.exe"`. |
| `files` | Where the game writes its achievements (below). |
| `achievements` | The list, **in the game's own order**. Each has a `name` and a `description`. |
| `groups` | Optional: splits the list into Steam's native **Achievement Sets** (e.g. Base Game + DLC or Bonus sets; [see below](#achievement-sets-groups)). |

Each achievement may also have:

| Field | Meaning |
| --- | --- |
| `hidden` | `true` for a secret achievement: Steam hides it until you unlock it. |
| `rarity` | The percent of players who have it (`22.5`): Steam's "x% of players" line. |
| `platinum` | `true` on the one achievement that unlocks itself when all the others are (below). |
| `ra_icon` | A RetroAchievements badge name (`"476109"`) used as this achievement's icon, when you have a RetroAchievements key (see Icons). Letters and digits only. |
| `group_id` | Which entry in `groups` owns this achievement (`0` = Base Game, `1+` = an extra set). Requires top-level `groups`. |
| `id` | Only when the game's file names achievements by its own keys (`"hero_of_twilight"`). Without it, an achievement's id is **its position in the list, starting at 0**: the first is 0, the second 1. Games that number their achievements (`trophy 5 unlocked`) need no `id` at all. |

A pack never says how the game's file is laid out: Steam Cartridges finds your achievements' ids and names in it by
itself. It reads JSON files, INI files, and logs and text files with one unlock per line (`5 1760000000`,
`hero_of_twilight=1`, `Runtime: trophy 5 unlocked`, `Achievement unlocked: Hero Mode`). A line that only reports
progress but names an achievement after a word like "achievement" can be misread as an unlock.

Full examples: the [included packs](backend/packs) (Dusklight names its achievements by key, Bloodborne numbers them and
has secret trophies, rarity and the platinum).

## Where the achievements file is: `files`

| Write | Means |
| --- | --- |
| `{game}` | The folder of the shortcut's program. `..` goes one folder up: `{game}/../saves/trophies.log`. |
| `%APPDATA%`, `%LOCALAPPDATA%`, `%USERPROFILE%`, any `%NAME%`; `~` | Windows' own folders, as in Explorer's address bar. |
| `*` as a whole folder name | Any folder there, for a folder per account: `%APPDATA%/Game/*/achievements.json`. |

**Not sure where it is? The plugin also searches.** After the paths above, it looks in your user folders (AppData, `~/.config`,
`~/.local/share`, Documents, Flatpak apps) and in the game's own folder for any folder whose name contains the pack's `id`, then for a
file in it (up to three folders down) named like one of your `files`. So a pack `"id": "dusklight"` with
`"files": ["{game}/data/achievements.json"]` also finds `~/.local/share/AnyStudio/Dusklight-beta/profile/Achievements.json`. To steer it,
add `"discover": { "folders": ["dusklight", "twilitrealm"], "files": ["achievements"] }`: a folder name part (4 letters or more), and file
names; a file name with a dot must match whole, one without matches any file name containing it.

List every place the game may use (a portable install, the AppData folder, an older version's folder): all are read, and
an unlock in any of them counts. A file that does not exist yet is fine; most games create it on the first unlock.

## Icons

No field is needed. Each achievement takes the first icon it finds:

1. **Your own icons:** PNG files named by the achievement's position, in a folder named after the pack's id:
   `packs\dusklight\0.png`, `1.png`, ... A folder with only some of them is fine. This works for an
   included pack too, and comes before any icons it ships with.
2. **The `icons` line**, when the game ships its own icons: `"icons": "{game}/assets/achievements"` (PNG files; files
   named by a number go to that position, otherwise they are taken in name order), or a PS4 trophy file
   (`"icons": "D:/PS4/CUSA01623/sce_sys/trophy/trophy00.trp"`).
3. **Your PS4 game dump, found by itself:** for a PS4 port, Steam Cartridges looks for `sce_sys\trophy\trophy00.trp` in the
   game's folder, the folders inside it and the folders beside it, and uses the one with as many trophy icons as the pack
   has achievements.
4. **A RetroAchievements badge**, when the achievement has an `ra_icon` and you have a RetroAchievements key (the
   `retroachievements_api` line of the plugin's `.env`, the same one RetroAchievements support uses). Find the badge name
   in the achievement's RetroAchievements page (the number in its image address,
   `media.retroachievements.org/Badge/476109.png`). The plugin fetches the 64x64 badge itself, a few per page view, and
   keeps it in `ra_badges` in its data folder (add the key to `.env`, then restart Steam); without a key, or if the download fails, the next source is used and a
   failed badge is tried again later. The pack only lists names: no RetroAchievements art is in the pack or the plugin.
5. Otherwise the game's own icon, or a trophy badge.

Icons are PNG only, up to 512 KB each, shrunk to Steam's achievement icon size. After adding some, press **Fetch now** in
the game's Manual Edit page (or restart Steam).

## Achievement sets (groups)

A pack can split its achievements into Steam's native **Achievement Sets** (collapsible Base Game / DLC / Bonus sections, multi-segment progress bar, and per-set completion counts in Desktop, Big Picture, and the In-Game Overlay).

Add a top-level `groups` array and set `group_id` on each achievement:

```json
{
  "id": "my_game",
  "exe": ["MyGame.exe"],
  "files": ["{game}/saves/achievements.json"],
  "groups": [
    { "id": 0, "name": "", "order": 0 },
    { "id": 1, "name": "The Old Hunters", "order": 1 },
    { "id": 2, "name": "Bonus Challenges", "order": 2 }
  ],
  "achievements": [
    { "name": "First Victory", "description": "Finish the main story.", "group_id": 0 },
    { "name": "Old Hunter's Essence", "description": "Collect every expansion weapon.", "group_id": 1 },
    { "name": "No-Hit Run", "description": "Clear the boss rush without taking damage.", "group_id": 2 }
  ]
}
```

- `id: 0` is always Steam's **Base Game** set (`name` may be `""`; Steam fills in its localized "Base Game" label). Any achievement without `group_id` defaults to `0`.
- `id: 1, 2, ...` are additional named sets (`name` is required; optional `order` controls display order, defaulting to `id`).
- Empty groups (groups with no achievements pointing to them) are omitted automatically.

## The platinum

On a PlayStation the console awards the platinum, never the game, so a port's file never says it. Mark it with
`"platinum": true`: it unlocks once every other achievement in the pack is unlocked. A game without a platinum needs none:
Enhanced Notifications shows its own "all achievements" celebration for every game.

## Which pack is used

- **A pack is the last source:** if Steam, RetroAchievements, an emulator's trophies or another plugin already give the
  game achievements, the pack is not used.
- **A pack can update a built-in port** (Bloodborne PC, Dusklight): when it is at least as complete as the built-in list,
  the pack is used instead. An included pack must be more complete than the built-in one, so a tie keeps the built-in.
- **Your pack with an included pack's `id`** replaces the included one.
- **Several packs for one game:** the one with the most achievements, then the one with the most details (descriptions,
  rarity, secret flags, a platinum, RetroAchievements badges), then yours before an included one. A more complete pack
  takes over the next time the game is looked up, and your unlocks move to it.
- **A pack you picked by hand** (Manual Edit) is the game's pack, whatever its program and whatever other packs match.
- **A game you marked "No achievements"** (Manual Edit) stays that way. Its Cartridge page says a pack matches; press
  **Retry achievement detection**, or pick the pack, to use it.

## Checking a pack

- **The game's Properties → Cartridge** (or Manual Edit) shows the pack the game uses and each of its files: `found, 3
  unlocked`, `not created yet`, or `can't read this file`. A pack missing from the **Achievement pack** list is not valid:
  the plugin's log says why.
- **Reset achievements** (Enhanced Notifications) can also clear the game's own file: only what unlocked something is
  removed or turned off, after a backup copy.

## Finding where a game writes its achievements

- Read the port's README or source: search it for "achievement" or "trophy".
- Look in the game's folder, `%APPDATA%` and `%LOCALAPPDATA%` for a folder named after the game or its team, and for a
  file that changes when you unlock something.
- Some ports only print unlocks to their console. If their launcher saves that output to a log file (SpartanPort saves
  it to `user\last_run.log`), the log works as the file.


## Watching games without built-in achievements (`watch`, `when`, `debug`)

For games that do not write an achievement file at all, a pack can declare a pure-JSON `watch` block (`file` and/or read-only `memory`) instead of `files`, and a pure-JSON `when` condition on each achievement. When the game launches, Steam Cartridges starts the watcher in the background; when the game exits, the watcher closes its handles and stops completely.

```json
{
  "id": "am2r",
  "exe": ["AM2R.exe"],
  "debug": true,
  "watch": {
    "poll_ms": 500,
    "memory": {
      "process": "AM2R.exe",
      "vars": {
        "metroids_left": { "base": "AM2R.exe+0x004A12C0", "offsets": ["0x10", "0x24"], "type": "u32" }
      }
    },
    "file": {
      "paths": ["%LOCALAPPDATA%/AM2R/save1", "~/.config/AM2R/save1"],
      "format": "binary",
      "vars": {
        "bombs": { "offset": "0x004C", "type": "u8" }
      }
    }
  },
  "achievements": [
    {
      "id": "first_down",
      "name": "First Down",
      "description": "Take down your first Metroid.",
      "ra_icon": "242157",
      "when": {
        "all": [
          { "var": "metroids_left", "op": "decreased" },
          { "var": "metroids_left", "op": "gt", "value": 0 }
        ]
      }
    }
  ]
}
```

- **Memory types:** `u8`, `i8`, `bool`, `u16`/`u16le`/`u16be`, `i16`/`i16le`/`i16be`, `u32`/`u32le`/`u32be`, `i32`/`i32le`/`i32be`, `u64`/`u64le`/`u64be`, `f32`/`f32le`/`f32be`, `f64`/`f64le`/`f64be`, `string`, `bytes`.
- **File formats:** `binary` (hex `offset`, optional `magic` hex bytes), `json` (`path`), `ini` (`section`, `key`), `text` (`line`, `pattern`), `gms1_ds_list` (`index`). Optional `transforms`: `base64`, `xor:0xNN`, `xor_stride:N:0xNN`, `line:N`, `hex_to_bytes`.
- **`when` operators:** `eq`, `ne`, `gt`, `gte`, `lt`, `lte`, `bit_set`, `bit_clear`, `mask_eq` (with `mask`), `contains`, `in`, `changed`, `increased`, `decreased`, plus `ref: "prev"` (or another var name) and combinators `all`, `any`, `not`. The first read seeds `prev` so delta rules never false-fire on load.
- **Live debugging (`"debug": true`):** logs `[watch:<id>] seed: ...`, `[watch:<id>] <var>: <old> -> <new>`, and `[watch:<id>] unlock <ach_id>` to `steam-cartridges.log` while the game runs.
- **Starter packs from RetroAchievements:** run `node tools/ra-pack-skeleton.mjs <ra_game_id> --id <pack_id> --exe <Game.exe> --out <path>` from the repository root to generate a starter pack with every achievement's name, description, rarity, and `ra_icon` pre-filled.
