# Steam Cartridges

A [Millennium](https://steambrew.app) plugin that makes non-Steam games feel like native Steam games.

If you use Steam as a gaming-console style hub (living in Big Picture, with your emulators, PC games and launchers all
in one library), a non-Steam game normally looks like a second-class citizen: a bare page with a grey "information is
unavailable" box. Steam Cartridges gives every non-Steam game the same rich app page a Steam game has, using Steam's
own components, on the desktop **and** in Big Picture.

## Features

- **Steam's own app page for any non-Steam game:** hero and capsule art, the Play bar with last played and play time,
  the Game Info tab (description, developer, publisher, franchise, release date, category badges), and the
  Post-Game Summary and Recordings and Screenshots built from the captures Steam already took.
- **Game Info from the best source available:** a Steam Store match first, then IGDB, ScreenScraper, or VNDB (for visual novels), and your own
  edits always win. Edit any game by hand with Manual Edit.
- **Artwork:** a Steam match brings the native portrait, hero, logo and wide art; games without one get artwork and a
  proper library icon from SteamGridDB, with VNDB covers and screenshots as a fallback for visual novels.
- **Your store games in Steam:** the games Xbox, GOG, Ubisoft Connect, Battle.net and the EA app
  installed are added as ready-to-launch shortcuts, with no sign-in.
- **Achievements for non-Steam games:** RetroAchievements for ROMs (hashed locally, no extra tools); RPCS3, shadPS4,
  Vita3K and Xenia trophies, with real rarity from Exophase; the Bloodborne PC (with icons from your own dump) and
  Dusklight ports' achievements; Xbox, GOG and Ubisoft achievements with a sign-in, or EA, Battle.net and the others from
  your public Exophase profile. They show in Steam's own achievements page, with Steam's own unlock toasts and progress
  bars. What each source adds: [Sources](#sources); what each needs: [Achievements.md](Achievements.md).
- **Achievement packs:** give any other game achievements with one short file: the program, where the game writes its
  achievements, and the list. No plugin update needed; the plugin reads the game's file whatever its layout. Some packs
  come included and work as they are (Dusklight), and Manual Edit can give any game a pack. How: [Achievement-Packs.md](Achievement-Packs.md).
- **Community tab content:** trailers, artwork and game manuals (with IGDB, ScreenScraper and VNDB) as cards in the
  Community section.
- **Nothing is rebuilt:** the plugin restores the sections Steam hides from shortcuts and feeds Steam's own stores, so
  it looks, navigates and feels like the real thing, controller included.

[![A Game Boy Advance game's page with Steam's native hero, achievements, Game Info and Post-Game Summary](.github/example.png)](.github/example.png)

## Sources

Every source is optional. With none, your games still get Steam's page and Post-Game Summary from your captures.
Add the ones you want in Settings › Steam Cartridges › **Add source**.

**Game sources: Game Info and artwork**

| Source | What it adds | What you need |
| --- | --- | --- |
| Steam Store Mirror | For a PC game that is also on Steam: Steam's own Game Info and artwork | Nothing |
| IGDB | Game Info, trailers, artwork | A free Twitch developer app (Client ID and Secret) |
| ScreenScraper | Game Info, screenshots, artwork and manuals for console and retro games | A screenscraper.fr account |
| VNDB | Game Info, covers, screenshots and tags for visual novels ([details](VNDB.md)) | Nothing (no API key needed) |
| SteamGridDB | Artwork and an icon for games with no Steam match (empty slots only) | A free API key |

**Store game sources: your installed games, added to Steam**

| Source | What it adds | What you need |
| --- | --- | --- |
| Xbox, GOG, Ubisoft Connect, Battle.net, EA app | The games that launcher installed, as ready-to-launch shortcuts | The launcher installed. No sign-in |

**Achievements**

| Source | What it adds | What you need |
| --- | --- | --- |
| RetroAchievements | Achievements and unlocks for ROMs | An account and its Web API key |
| Emulators | Trophies for PS3 (RPCS3), PS4 (shadPS4), Vita (Vita3K) and Xbox 360 (Xenia) games | The emulator |
| Achievement Packs | Achievements for Bloodborne PC and Dusklight, and for any other game from one short file | The port, or a pack file ([how](Achievement-Packs.md)) |
| Xbox, GOG, Ubisoft | That store's achievements, icons, rarity and unlocks | Your account |
| Exophase | Achievements for EA, Battle.net, Xbox, GOG and Ubisoft games from your public profile, and real trophy rarity for emulator games | Your username (rarity needs nothing) |

RetroAchievements unlocks show as you play: within seconds from the emulator's own log (RetroArch, DuckStation, PCSX2,
Dolphin, PPSSPP, once its log is on), else from your profile every few minutes and when the game closes
([details](Achievements.md#unlocks-while-you-play)). Which source answers which game, and what each needs, is in
[Achievements.md](Achievements.md).
More on each achievements source: [Achievements.md](Achievements.md).

## Install

Requires [Millennium](https://steambrew.app).

1. Download `steam-cartridges-<version>.zip` from the [latest release](../../releases).
2. Extract it into `<Steam>/millennium/plugins/`, so the plugin is in `<Steam>/millennium/plugins/steam-cartridges`.
3. Restart Steam and enable **Steam Cartridges** in the Millennium settings.

To update, replace that folder with the new release's. Your settings and data are kept (they live in Steam's
`millennium/config` folder, not in the plugin's).

<details>
<summary>Build from source instead</summary>

Node.js 20+:

```bash
npm install
npm run build
```

Then copy the folder (with the generated `.millennium` folder inside it) to `<Steam>/millennium/plugins/steam-cartridges`.

</details>

## Setup

It works on its own with no setup: install it and your non-Steam games get Steam's page and Post-Game Summary from the
captures Steam already has. The rest is in Steam's Millennium settings under **Steam Cartridges**:

- **Onboarding:** the first time you open the plugin's settings, a window walks you through your sources,
  achievements and rules before anything is downloaded. Until you finish it, or choose
  **(I know what I'm doing, skip)**, the other settings wait and the plugin fetches nothing new (what it already stored
  keeps showing). You need at least one source on and at least one rule (**Scan only these** or **Exclude these**; with
  no rule the plugin scans nothing). Full walkthrough: [Onboarding.md](Onboarding.md).
- **Game sources and achievements:** add them with **Add source** (what each one adds: [Sources](#sources)). Game
  Info and artwork from the web need at least one of IGDB, ScreenScraper, VNDB or SteamGridDB.
- **Achievements:** RetroAchievements finds a game by the hash of its ROM or disc, so the shortcut has to launch a file
  RetroAchievements knows. Steam's own achievements are a list only and cannot be unlocked in a custom game, so the Steam
  Store Mirror is not an achievements source.
- **Rules decide everything:** with no rule the plugin scans nothing. Routing Rules start simple: **Scan only these** or
  **Exclude these**, by collection or game; an **Advanced rule** covers a specific case (one service, a title, a regex). All of
  them start from **Add rule**.
  Once a game is in scope it is looked up by what its shortcut runs:
  - **Emulators and ROMs** (RetroArch, DuckStation, PCSX2, ...): Game Info from IGDB, then ScreenScraper, then VNDB.
  - **PC games:** a match to the same game on Steam first (Steam's own Game Info and artwork), else IGDB, ScreenScraper, or VNDB.
- **Advanced rules** include or exclude games from a
  service (Steam Store Mirror, IGDB, ScreenScraper, VNDB, SteamGridDB, RetroAchievements, Console Emulators) by **collection**,
  **game title** or a **regex pattern**. **Scan only these** leaves out every game it does not match.
- **Manual Edit** (Library Analytics): every game full screen. **Show** lists any Analytics group (metadata, achievements, ignored, issues), with counts, so you can work through each group; the games missing
  Game Info, controller support or achievements, with what they miss tinted red; fill it in, link the right Steam, IGDB,
  ScreenScraper, VNDB or RetroAchievements entry, mark a game as having **No achievements**, or **Ignore issues**. Your own Game Info for a
  game always wins.

**Your artwork stays yours.** A portrait, hero, logo, wide capsule or icon you set yourself in Steam is never replaced:
Steam Cartridges only fills the empty ones (and replaces only art it put there itself).

First run: [Onboarding.md](Onboarding.md). Achievements and what each source needs: [Achievements.md](Achievements.md).

For your screenshots and recordings as "{Username} captured" cards in the Activity feed, turn on
Settings › General › Captured Activity. It replaces the old Steam Captured Activity plugin: while that one is still
installed, it keeps doing the job and this one stays off, so you can uninstall it.

## Notes

- **Requests are rare and polite:** web requests only happen for games in the Steam Store and Web Scraping buckets, at
  most one per second (plus the achievement icons of a pack that names RetroAchievements badges, only if you have set up a
  RetroAchievements key), and downloaded media stays on disk (the "Keep downloaded media" setting).
- **Your data stays local:** the plugin stores its records (Game Info, matches, credentials) in
  `millennium/config/steam-cartridges` inside your Steam folder; nothing is sent anywhere except the lookups above. Your keys are saved there as plain text in the `.env` file (readable by your user only on Linux), so do not share that folder.

## Linux and Steam Deck

The plugin runs on Linux (native Steam, Flatpak, Steam Deck). One small system tool unlocks the part that needs it; the plugin
does not crash without it, and the log names what is missing:

- **`curl`** (on every mainstream distro and SteamOS): downloads the images and manuals ScreenScraper serves and the
  RetroAchievements badges. Without it those images are skipped.

Emulator settings and logs are looked up in the usual Linux places (`~/.config`, `~/.local/share`, Flatpak's `~/.var/app/*`),
whatever the capitalisation. Linux support is new and still being verified on real machines: please send the log if something is off. Its `[host]` line names your distro, whether Steam runs in Flatpak, and which of the tools above are present.

## Reporting a problem

Send the log file: `<your Steam folder>\millennium\config\steam-cartridges\steam-cartridges.log`.
On Linux that is `<your Steam folder>/millennium/config/steam-cartridges/steam-cartridges.log`, usually
`~/.local/share/Steam/millennium/config/steam-cartridges/steam-cartridges.log` (or under `~/.steam/steam/`). It is **not** in
Millennium's own folders (`~/.config/millennium`, `~/.local/share/millennium`); Millennium keeps no log folder there. Its first
line `[startup]` names your OS and this exact folder.
It lists what the plugin did and what each service (IGDB, ScreenScraper, VNDB, RetroAchievements, SteamGridDB) answered.
Passwords, keys, tokens and your user name (Windows or Linux) are removed before anything is written.

## Support

If this plugin is useful to you, you can support its development on [Ko-fi](https://ko-fi.com/cannoligun).

## About

Makes non-Steam games feel native: Steam's own app page from your captures, plus optional metadata, artwork and
achievements.

## License

MIT
