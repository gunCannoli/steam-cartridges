# VNDB Integration in Steam Cartridges

## Purpose

The VNDB integration adds [VNDB.org](https://vndb.org) (via the public Kana API v2) as a keyless metadata, artwork, and community media provider in Steam Cartridges. It targets non-Steam visual novels that may be missing from Steam Store Mirror, IGDB, or ScreenScraper, or whose canonical title, release date, developers, and descriptions are better represented on VNDB.

## Capabilities

- **Zero credentials required:** Uses `POST https://api.vndb.org/kana/vn` directly with no API key or user account. Disabled by default (`vndbEnabled: false`) until enabled in **Settings > Game sources > Add source** or **Library Setup**.
- **Game Info waterfall & gap filling:** Runs after Steam Store Mirror, IGDB, and ScreenScraper in `metadata_service.lua`, and fills missing metadata gaps (`description`, `developers`, `release_date`, `genres`, `platforms`) across sources.
- **Strict title matching:** Matches against `title`, `alttitle`, localized `titles`, and `aliases` (including non-ASCII / Japanese titles) and rejects unrelated candidates so non-visual-novel games are never falsely matched.
- **SFW artwork & community media:** Filters out sexually explicit (`sexual >= 1.0`) and graphic violence (`violence >= 1.5`) images. Exposes portrait cover and landscape hero/wide artwork as a fallback in `art_service.lua` (when SteamGridDB is disabled, unconfigured, or lacks a slot), and populates Steam's Community Content section via `media_service.lua`.
- **Manual linking:** Supports searching by title or linking directly by numeric ID (`2002`), prefixed ID (`v2002`), or full URL (`https://vndb.org/v2002`) with live preview in **Properties > Cartridge** and **Manual Edit**.
- **Library Setup & Routing Rules:** Integrates with `Detect` / `DetectAll` (parallel HTTP Stage 4), batched `ValidateAll` (`"or"` filter), and Advanced Routing Rules (`service = "vndb"`).

## Architecture

```mermaid
flowchart LR
    UI["Settings & Cartridge UI"] -->|"VndbSearch / VndbLink / EnsureFresh"| RPC["record_rpc.lua & rpc.lua"]
    RPC --> LIB["library_service.lua"]
    RPC --> META["metadata_service.lua"]
    RPC --> MEDIA["media_service.lua"]
    RPC --> ART["art_service.lua"]
    LIB -->|"Stage 4 parallel_http / detect"| VNDB["backend/web_vndb.lua"]
    META -->|"search, id, batch, gap-fill"| VNDB
    MEDIA -->|"fetch_media (SFW)"| VNDB
    ART -->|"vndb_cover & vndb_hero fallback"| DB["web_metadata_db.lua"]
    META --> DB
    VNDB -->|"POST /kana/vn (spaced 0.5s)"| NET["net.lua"]
    UI -->|"fetchImage + wsrv.nl fallback"| IMG["ports/image.ts"]
```

## Components

### Backend (`backend/`)
- `backend/web_vndb.lua`: VNDB Kana API v2 client (`parse_id`, `clean_description`, `parse_released`, `is_safe_image`, `name_match`, `score_candidate`, `pick_best_candidate`, `to_consolidated_metadata`, `fetch_game_metadata`, `search_candidates`, `fetch_by_id`, `fetch_by_ids`, `fetch_media`, `check`).
- `backend/net.lua`: Adds `vndb = 0.5`s request spacing in `M.SPACING` and enforces `pace(source)` in `M.post`.
- `backend/metadata_service.lua`: Waterfall lookup, gap filling, `link_vndb`, `link_vndb_batch`, `linked.source == "vndb"` refresh, and `answer_signature()` tracking.
- `backend/media_service.lua`: Resolves `vndb_id` and appends SFW screenshots/covers to Community Content.
- `backend/art_service.lua`: Uses stored `vndb_cover` / `vndb_hero` for empty portrait/hero/wide slots when SteamGridDB has no art or is off.
- `backend/library_service.lua`: Adds `vndb` to `detect`, `detect_all` (Stage 4), `apply_proposal`, `validate`, and `validate_all` batching.
- `backend/record_rpc.lua`, `backend/main.lua`, `backend/rpc.lua`, `backend/web_rpc.lua`, `backend/settings_summary.lua`: Exposes `VndbLink`, `VndbSearch`, `TestServiceConnection("vndb")`, `has_vndb`, and log summary flags.

### Frontend (`frontend/`)
- `frontend/kernel/record.ts`, `frontend/ports/backend.ts`, `frontend/ports/image.ts`: Types, RPC wrappers (`vndbLink`, `vndbSearch`), and `wsrv.nl` CORS fallback for `t.vndb.org` images.
- `frontend/domain/`: Routing target `'vndb'` (`routing/policy.ts`), `hasGameSource` (`game-source.ts`), `webCanAnswer` (`sync-scope.ts`), `visibleMedia` (`community-media.ts`), and proposal formatting (`library-setup.ts`).
- `frontend/app/`: Wires `allowVndb` across `metadata.ts`, `media.ts`, `artwork.ts`, `ingest.ts`, `game-editor.ts`, `service-check.ts`, and `index.tsx`.
- `frontend/settings/` & `frontend/surfaces/community/`: Adds VNDB to `defaults.ts`, `settings.ts`, `add-service.tsx`, `metadata.tsx`, `community.tsx`, `rule-editor.tsx`, `step-intro.tsx`, `step-games.tsx`, `link-wizard-state.ts`, `link-sources.ts`, `source-card.tsx`, `game-form.tsx`, `icons.ts`, and `core.ts`.

## Dependencies & Installation

All build dependencies are installed locally inside `node_modules/` via `npm install` (no global installations):
- `@steambrew/client`, `pdfjs-dist`, `steambrew-utils` (runtime/plugin dependencies)
- `@steambrew/ttc`, `@types/react`, `@types/react-dom`, `typescript` (dev/build dependencies)

To build from source and install into Millennium:
1. Run `npm install` inside the project root.
2. Run `npm run check` and `npm run build` (outputs bundle into `.millennium/`).
3. Copy the project directory (including `.millennium/`, `backend/`, `plugin.json`) into `<Steam>/millennium/plugins/steam-cartridges` and restart Steam.

## Usage

1. Open Steam's Millennium settings for **Steam Cartridges**.
2. In **Game sources > Add source** (or Step 1 of **Library Setup**), select **VNDB** and click **Add**.
3. Run **Library Setup > Find matches** or link individual shortcuts via **Properties > Cartridge > Game data source > VNDB** using a title, `v2002`, or `https://vndb.org/v2002`.

## Testing & Maintenance

- Run TypeScript type checking: `npm run check`
- Run TypeScript unit tests: `node --experimental-strip-types --test tests/vndb.test.ts` (or `npm run test:ts`)
- Run Lua unit tests (requires Lua 5.1 / LuaJIT in `PATH`, with `backend/` on `LUA_PATH`): `lua tests/test_vndb.lua`

## Uninstallation

- **From Steam / Millennium:** Remove `<Steam>/millennium/plugins/steam-cartridges` (and optionally `<Steam>/millennium/config/steam-cartridges` to erase stored records and settings).
- **From development workspace:** Delete this project folder; all npm packages live solely inside `node_modules/` with no global or system-wide state.
