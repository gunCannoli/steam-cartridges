import { definePlugin, IconsModule } from "@steambrew/client";
import { screenSize, showDialog } from "./steam/modal";
import { friendStore } from "./steam/stores";
import { personaScanStats } from "./steam/modules";
import { moduleCount, moduleSystem } from "./steam/module-table";
import { steamBuild } from "./steam/build";
import { onJsxTrouble } from "./steam/jsx-dispatch";
import { partsLines, steamParts as readSteamParts } from "./steam/parts";
import { logger, onLoggerProblem } from "./logger";
import { initThirdParty } from "./third-party";
import {
    createCapturesSurface,
    patch as patchLibraryApp,
    refresh as refreshLibraryApp,
    onSynced as capturesOnSynced,
    onUnlocked as capturesOnUnlocked,
    unpatch as unpatchLibraryApp,
} from "./surfaces/captures";
import {
    createLibraryHomeSurface,
    ready as libraryHomeReady,
    refresh as refreshLibraryHome,
} from "./surfaces/library-home";
import { createView } from "./app/view";
import { createIngest } from "./app/ingest";
import { createLibrarySetup } from "./app/library-setup";
import { checkAccount } from "./app/service-check";
import { createNativeLinksSurface, wrapNavigators } from "./surfaces/native-links";
import { createArtworkSurface } from "./surfaces/artwork";
import { createCommunitySurface } from "./surfaces/community";
import { createPropertiesSurface } from "./surfaces/properties";
import {
    initSettings,
    onSettingChange,
    resetSettings,
    setSetting,
    setting,
} from "./settings/settings";
import { SettingsPanel } from "./settings/panel";
import { createRouting } from "./app/routing";
import { createRecords, sharedRead } from "./app/records";
import { createRenderQueue } from "./app/render-queue";
import { createIdentity } from "./app/identity";
import { createMetadata } from "./app/metadata";
import { createArtwork } from "./app/artwork";
import { createMedia } from "./app/media";
import { createManuals } from "./app/manuals";
import { createLibraryStats } from "./app/library-stats";
import { loopbackStatus } from "./ports/loopback";
import { fetchImage, lastImageFailure, objectUrl, objectUrlToBase64, releaseObjectUrl } from "./ports/image";
import { pdfRenderer } from "./ports/pdf";
import { createAchievements } from "./app/achievements";
import { createProvided } from "./app/provided";
import { ownedCandidates } from "./sensors/owned-apps";
import { loadStoreItem } from "./sensors/store-item";
import { createFeatureSwitches, type FeatureId } from "./safety/features";
import { beginBoot, describePrevious, SURVIVED_MS, UNCLEAN_LIMIT, watchBoot } from "./safety/boot";
import { createRenderDiag, installRenderDiag, summarizeError, summarizeRecord } from "./safety/render-diag";
import { installWatchdog } from "./safety/watchdog";
import { pauseGreyIcons } from "./steam/grey-icon";
import { lookupStored, toShortcutId, type ShortcutId } from "./kernel/appid";
import { isFallbackMetadata, type GameMetadata } from "./kernel/record";
import { achCanAnswer, webCanAnswer } from "./domain/sync-scope";
import { createExtensionRegistry, type SteamCartridgesAPI } from "./kernel/extensions";
import { createInstallState } from "./app/install-state";
import { createInstallStateSurface, type InstallStateSurface } from "./surfaces/install-state";
import { createImageBin } from "./kernel/image-bin";
import { createMediaBin } from "./kernel/media-bin";
import { createManualShelf } from "./kernel/manual-shelf";
import { bus } from "./app/bus";
import { installViewSensor } from "./sensors/view";
import { installLifecycleSensor } from "./sensors/lifecycle";
import { installCapturesSensor } from "./sensors/captures";
import { createCapturedActivitySurface } from "./surfaces/captured-activity";
import { createPublisher as createCapturedActivity, SWEEP_MS as CAPTURES_SWEEP_MS, SWEEP_NO_EVENTS_MS as CAPTURES_SWEEP_NO_EVENTS_MS } from "./app/captured-activity";
import { capturedActivityActive, ownerOf, PLUGIN_OWNERS, playtimeActive, shouldImportOtherPlaytimes } from "./domain/merged-plugins";
import { clipsOf, screenshotsOf } from "./steam/captures";
import { clipGameId, isShortcutAppId } from "./kernel/appid";
import { collectionsSource } from "./sensors/collections";
import { listShortcuts, shortcutTitle, shortcutData } from "./sensors/shortcuts";
import { watchProgressCache } from "./sensors/progress-cache";
import { createSurfaceRunner, type SurfaceDeps } from "./kernel/surface";
import { backend } from "./ports/backend";
import { transportDiagnostics } from "./ports/transport";
import {
    createSectionsSurface,
    onCapturesPublished as sectionsOnCapturesPublished,
    refreshSections,
} from "./surfaces/sections";
import {
    createGameInfoSurface,
    applyGameInfoDefault,
    notifyPlaytimeDetailsChanged,
    reapplyDescriptions,
    refreshGameInfoInstances,
} from "./surfaces/game-info";
import { createPlaytime } from "./app/playtime";
import { steamShortcutPlaytimes } from "./sensors/playtime";
import { createController } from "./app/controller";
import { setPanelContext } from "./settings/context";
import { CartridgeBody } from "./settings/game-editor/game-form";
import { createGameEditor } from "./app/game-editor";
import { createSteamStore } from "./app/steam-store";
import {
    createAchievementsSurface,
    ensureAchievementsStoreHooked,
    getLocalAchievements,
    getLocalSchema,
} from "./surfaces/achievements";
import { createOverlayAchievementsSurface } from "./surfaces/overlay-achievements";
import {
    createToastsSurface,
    dispatchAchievementToast,
    installTestHook as installToastTestHook,
    onUnlocked as toastsOnUnlocked,
} from "./surfaces/toasts";

/**
 * Render diagnostics (safety/render-diag.ts): what the plugin log lacked when a Steam page showed "An error occurred while
 * rendering this content". Plugin errors, window errors and React's boundary reports become `[render]` lines, with the shape
 * of the viewed game's record (numbers only) and which features are off. `records`, `runner` and `features` exist by the
 * time the first error comes, so the context reads them lazily.
 */
let lastViewed: { appid: ShortcutId; mode: string } | undefined;
const renderDiag = createRenderDiag({
    send: (tag, message) => backend.logEvent(tag, message),
    ownMarkers: ["steam-cartridges"],
    context: () => {
        const d = features.diagnostics();
        const off = [...d.disabled, ...d.tripped].filter((x, i, a) => a.indexOf(x) === i);
        const surfaces = runner.status().filter((s) => !s.installed || s.disabled || s.errors > 0);
        return [
            `viewed=${lastViewed ? lastViewed.mode : "none"}`,
            lastViewed ? summarizeRecord(records.store.get(lastViewed.appid)) : "record=none",
            `safe-mode=${d.safeMode ? "yes" : "no"}`,
            `features-off=${off.length ? off.join("|") : "none"}`,
            `surfaces-with-trouble=${surfaces.length ? surfaces.map((s) => `${s.id}:${s.disabled ? "off" : s.installed ? "ok" : "not-installed"}/${s.errors}err`).join("|") : "none"}`,
        ].join("; ");
    },
});

/** The plugin's one FeatureSwitches instance: the kill switches come from the `disabledFeatures` setting (M0b, M9a). */
const features = createFeatureSwitches({
    readDisabled: () => String(setting("disabledFeatures") ?? ""),
    log: (level, message, err) => {
        if (level === "error") logger.error(message, err ?? "");
        else logger.warn(message, err ?? "");
    },
});
onSettingChange((key) => {
    if (key === "disabledFeatures") features.reload();
    if (key === "showGameInfoByDefault") applyGameInfoDefault();
});
/** The description length slider: once it settles, every enriched page gets its description again at the new length. */
let descTimer: ReturnType<typeof setTimeout> | undefined;
onSettingChange((key) => {
    if (key !== "descriptionMaxLength") return;
    clearTimeout(descTimer);
    descTimer = setTimeout(() => {
        const n = reapplyDescriptions();
        backend.logEvent?.("settings", `description length ${String(setting("descriptionMaxLength"))}: ${n} game page(s) updated`);
    }, 500);
});
/** A slider drag sends many values: prune the disk cache once it settles (ADR-0051). */
let pruneTimer: ReturnType<typeof setTimeout> | undefined;
onSettingChange((key) => {
    if (key !== "mediaCacheDays") return;
    clearTimeout(pruneTimer);
    pruneTimer = setTimeout(() => void media.pruneCache(), 2000);
});

/** What every surface gets: the kill switches and error counter of safety/ (plan § 7.0 D6). */
const surfaceDeps: SurfaceDeps = {
    isEnabled: (id) => features.isEnabled(id as FeatureId),
    reportError: (id, err) => features.reportError(id as FeatureId, err),
};

/** One line to the plugin log, for a surface that must not hold a backend call itself (architecture test, ADR-0044). */
const logToPlugin = (tag: string, message: string): void => backend.logEvent(tag, message);

/** The one surface runner (plan § 4.4): installs each surface in isolation, in registration order. */
const runner = createSurfaceRunner({
    isEnabled: surfaceDeps.isEnabled,
    log: (level, message, err) => {
        if (level === "error") logger.error(message, err ?? "");
        else logger.warn(message, err ?? "");
    },
});

/** Records (app/records.ts, plan M4c): the one read model every record-driven surface reads. */
const records = createRecords(bus);

/** Routing (app/routing.ts, plan M4a / ADR-0040), wired to every former buckets caller through D3 setters. */
/** ADR-0109: the plugin that manages this shortcut itself (steam-epic-games' IsEpicApp), by its PLUGIN_LIST id. */
const managedBy = (appid: number): string | undefined => ownerOf(appid, (window as any).PLUGIN_LIST)?.pluginId;

/** ADR-0107: install states extensions report (API 1.3.0); the install-state surface draws them. */
const installState = createInstallState({
    bus,
    ownerOf: managedBy,
    log: (message) => backend.logEvent("install-state", message),
});
let installStateSurface: InstallStateSurface | undefined;
/** Console: PLUGIN_LIST['steam-cartridges-dev'].installStateDiagnostics() */
export const installStateDiagnostics = () => ({ ...installState.counts(), surface: installStateSurface?.diagnostics() ?? null });

const routing = createRouting({
    buckets: () => setting("buckets"),
    rules: () => setting("routingRules"),
    collections: collectionsSource,
    titleOf: shortcutTitle,
    shortcuts: listShortcuts,
    loadProfiles: async () => (await backend.getAutoRoutingProfiles())?.profiles ?? {},
    metadataAppids: () => records.store.all().filter((r) => r.metadata).map((r) => r.appid),
    report: (message) => backend.logEvent("routing", message),
    ownerOf: managedBy,
});

/** Render queue (app/render-queue.ts, plan § 7.0 D5): coalesces record.updated into one
 *  runner.render() per appid per tick, never from inside a Steam render. */
const renderQueue = createRenderQueue((appid, parts) => runner.render(appid, records.store.get(appid), parts));

/** Identity (app/identity.ts, plan M4c): resolves a shortcut's Steam Store match through
 *  one EnsureFresh call instead of up to three round trips. */
const identity = createIdentity({
    backend,
    records: records.store,
    owned: ownedCandidates,
    titleOf: shortcutTitle,
});

/** The start-up preloads share one GetAllRecords (ADR-0060): metadata and achievements get this backend. */
const preloadBackend = { ...backend, getAllRecords: sharedRead(() => backend.getAllRecords({ lane: "view" })) };
/** Resolves once the start-up preloads settled: ingest's needsFetch reads the records they fill (ADR-0060). */
let markPreloaded!: () => void;
const preloaded = new Promise<void>((resolve) => (markPreloaded = resolve));

/** Controller support inferred from each shortcut's emulator (app/controller.ts). */
const controller = createController({
    backend,
    onLoaded: () => {
        for (const r of records.store.all()) {
            if (r.metadata?.data) {
                metadata.rebadge(r.appid);
            }
        }
    },
});
void controller.load();

/** Metadata (app/metadata.ts, plan M5b): selects Game Info for a shortcut through one
 *  EnsureFresh call instead of the old scattered local/store/IGDB pipeline. */
const metadata = createMetadata({
    backend: preloadBackend,
    records: records.store,
    titleOf: (appid) => shortcutTitle(appid),
    ensureBase: (appid) => records.ensureBase(appid, shortcutTitle(appid) ?? ""),
    storeItemFor: (steamAppid) => loadStoreItem(steamAppid),
    allowWeb: (appid, userAction) => setting("services").igdbEnabled !== false && (userAction === true || routing.serviceAllowed("igdb", appid)),
    allowScreenscraper: (appid, userAction) =>
        setting("services").screenscraperEnabled !== false && (userAction === true || routing.serviceAllowed("screenscraper", appid)),
    allowVndb: (appid, userAction) =>
        setting("services").vndbEnabled === true && (userAction === true || routing.serviceAllowed("vndb", appid)),
    controller: (appid) => ({
        inferred: controller.inferredFor(appid),
        defaultFull: setting("defaultFullController"),
        override: lookupStored(setting("controllerOverrides"), appid),
    }),
});

/** Achievements (app/achievements.ts, plan M6b): the record's achievements part and Flow C
 *  (launch toast, in-game unlock polling, unlock announcements). */
const achievements = createAchievements({
    backend: preloadBackend,
    records: records.store,
    bus,
    ensureBase: (appid) => records.ensureBase(appid, shortcutTitle(appid) ?? ""),
    titleOf: (appid) => shortcutTitle(appid),
    routeOf: (appid) => routing.getBucket(appid),
    hardcore: () => setting("raHardcoreMode"),
    observerEnabled: () => features.isEnabled("achievements-observer"),
    providers: () => (window as any).SteamCartridges?.getAchievementProviders?.() ?? [],
    shortcutData: (appid) => shortcutData(appid),
    now: () => Date.now(),
    report: (message) => backend.logEvent("ach", message),
});

/** Artwork (app/artwork.ts, plan M5c): SteamGridDB for shortcuts with no Steam match, the Steam
 *  CDN for mapped ones; the artwork surface executes the plan it puts in the record. */
/** The fetched art waiting for the artwork surface (kernel/image-bin): app/artwork puts, surfaces/artwork reads. */
const images = createImageBin();

const artwork = createArtwork({
    backend,
    records: records.store,
    bus,
    images,
    ensureBase: (appid) => records.ensureBase(appid, shortcutTitle(appid) ?? ""),
    titleOf: (appid) => shortcutTitle(appid),
    storeItemFor: (steamAppid) => loadStoreItem(steamAppid),
    fetchImage,
    imageFailure: lastImageFailure,
    fetchProvided: async (appid, which) => {
        const res = await backend.fetchProvidedArt(appid, which, { lane: "background" });
        return res?.base64 && res.ext ? { base64: res.base64, ext: res.ext } : null;
    },
    allowSgdb: (appid) => setting("services").steamgriddbEnabled !== false && routing.serviceAllowed("steamgriddb", appid),
    allowVndb: (appid) => setting("services").vndbEnabled === true && routing.serviceAllowed("vndb", appid),
    now: () => Date.now(),
});

/** ScreenScraper images as object URLs (kernel/media-bin, features plan F2b): app/media puts, surfaces/community reads. */
const mediaBin = createMediaBin(releaseObjectUrl);

/** Community media (app/media.ts, features plan F2): the cards Steam's Community section shows for a shortcut with no Steam match. */
const media = createMedia({
    backend,
    records: records.store,
    bin: mediaBin,
    titleOf: (appid) => shortcutTitle(appid),
    allowWeb: (appid) => setting("services").igdbEnabled !== false && routing.serviceAllowed("igdb", appid),
    allowScreenscraper: (appid) => setting("services").screenscraperEnabled !== false && routing.mediaServiceAllowed("screenscraper", appid),
    allowVndb: (appid) => setting("services").vndbEnabled === true && routing.serviceAllowed("vndb", appid),
    toggles: () => ({
        trailers: setting("communityShowTrailers") === true,
        artworks: setting("communityShowArtworks") === true,
        manuals: setting("communityShowManuals") === true,
    }),
    cacheDays: () => setting("mediaCacheDays"),
    objectUrl,
    log: (message) => logger.info(message),
});

/** Manual pages as object URLs (kernel/manual-shelf, features plan F2c): app/manuals puts, surfaces/community reads. */
const manualShelf = createManualShelf(releaseObjectUrl);

/** Manuals (app/manuals.ts, features plan F2c): renders a ScreenScraper manual when the community viewer shows its cover. */
const manuals = createManuals({
    backend,
    bus,
    shelf: manualShelf,
    renderer: pdfRenderer,
    coverCache: { objectUrl, toBase64: objectUrlToBase64 },
    cacheDays: () => setting("mediaCacheDays"),
    log: (message) => logger.info(message),
    titleOf: (appid) => shortcutTitle(appid),
    manualKeyOf: (appid) =>
        setting("communityShowManuals") !== true ? undefined : records.store.get(appid as ShortcutId)?.media?.data?.items?.find((item) => item.kind === "manual")?.key,
});

/** The view pipeline (app/view.ts, plan M7b): what happens when a shortcut's page opens. */
const view = createView({ routing, identity, metadata, artwork, achievements, media });

/** What extensions push (app/provided.ts, ADR-0067): a pushed game's Game Info and media are read again at once. */
const provided = createProvided({
    backend: preloadBackend,
    records: records.store,
    ensureBase: (appid) => records.ensureBase(appid, shortcutTitle(appid) ?? ""),
    refresh: (appid) => {
        const route = routing.getBucket(appid);
        const identityPart = records.store.get(appid)?.identity;
        void metadata.ensure(appid, route, identityPart).then(() => media.ensure(appid, route, identityPart)).catch(() => undefined);
    },
    ensureArtwork: (appid, changed) => {
        if (changed) artwork.invalidate(appid);
        void artwork.ensure(appid, routing.getBucket(appid), records.store.get(appid)?.identity).catch(() => undefined);
    },
});

/** Manual Steam Store mapping (app/steam-store.ts): the settings panel and the public API below. */
const steamStore = createSteamStore({ backend, identity, metadata, artwork });

/** Game Data editor (app/game-editor.ts, features plan F1): the settings popup's use cases. */
const gameEditor = createGameEditor({
    backend,
    records: records.store,
    ensureBase: (appid) => records.ensureBase(appid, shortcutTitle(appid) ?? ""),
    titleOf: (appid) => shortcutTitle(appid),
    routeOf: (appid) => routing.getBucket(appid),
    metadata,
    identity,
    media,
    artwork,
    steamStore,
});

/** Capture stats for the library grid (app/library-stats.ts): loaded at start-up and after a game quits. */
const libraryStats = createLibraryStats({ backend });

const fetchedInSession = new Set<ShortcutId>();
// A new or removed service makes every game worth asking again, whatever the session already fetched.
onSettingChange((key) => {
    if (key === "services") fetchedInSession.clear();
});
/** The accounts the backend holds (GetStatus, no network): a fallback record counts as missing in a sync walk
 * only when a source both picked and credentialed can answer it (ADR-0096). Refreshed before every walk. */
let webCreds = { igdb: false, screenscraper: false };
let achCreds = { ra: false };
/** What achievements could answer at the first walk of this session (sync-scope achCanAnswer): a source or account
 *  added later puts settled "unsupported" games back on the list; an unchanged setup leaves them alone. */
let achBaseline: { services: { retroachievementsEnabled?: boolean; emulatorsEnabled?: boolean }; creds: { ra: boolean } } | null = null;
async function refreshWebCreds(): Promise<void> {
    try {
        const st = await backend.getStatus();
        webCreds = { igdb: !!st?.has_twitch, screenscraper: !!st?.has_screenscraper };
        achCreds = { ra: !!st?.has_retroachievements };
        achBaseline ??= {
            services: { retroachievementsEnabled: setting("services").retroachievementsEnabled, emulatorsEnabled: setting("services").emulatorsEnabled },
            creds: { ...achCreds },
        };
    } catch {
        /* keep the last answer; the backend stays the source of truth */
    }
}
/** Did achievements gain an answerer since the session's first walk (a source turned on, an account saved)? */
function achGained(): boolean {
    if (!achBaseline) return false;
    const s = setting("services");
    return (
        achCanAnswer({ retroachievementsEnabled: s.retroachievementsEnabled, emulatorsEnabled: s.emulatorsEnabled }, achCreds) &&
        !achCanAnswer(achBaseline.services, achBaseline.creds)
    );
}
/** The background job (app/ingest.ts, plan M7b): only new shortcuts at start-up; "sync now" from the panel. */
const ingest = createIngest({
    backend,
    shortcuts: () => routing.listShortcuts(),
    ready: async () => {
        await routing.ensureProfiles();
        await routing.waitForCollections();
        await preloaded;
        await refreshWebCreds();
    },
    routeOf: (appid) => routing.getBucket(appid),
    isAllowed: (appid) => routing.serviceAllowed("all", appid),
    owned: ownedCandidates,
    allowWeb: (appid) => setting("services").igdbEnabled !== false && routing.serviceAllowed("igdb", appid),
    allowScreenscraper: (appid) => setting("services").screenscraperEnabled !== false && routing.serviceAllowed("screenscraper", appid),
    allowVndb: (appid) => setting("services").vndbEnabled === true && routing.serviceAllowed("vndb", appid),
    hardcore: () => setting("raHardcoreMode"),
    report: (message) => backend.logEvent("sync", message),
    collectionsOf: (appid) => routing.collectionsOf(appid),
    scopeNote: () => {
        const rules = setting("routingRules").filter((r) => r.enabled !== false).length;
        return `rules enabled=${rules}${rules === 0 ? " (no rule: no game is fetched)" : ""}, collections loaded=${routing.collectionsReady() ? "yes" : "no"}`;
    },
    sleep: (ms) => new Promise((resolve) => setTimeout(resolve, ms)),
    artwork,
    needsFetch: (appid) => {
        if (fetchedInSession.has(appid)) return false;
        const r = records.store.get(appid);
        // A fallback (empty) record counts as missing only when a web source picked and credentialed can look the
        // game up (an account set up after it was saved). Otherwise the walk leaves settled games alone (ADR-0096).
        // Same for achievements no source could answer ("unsupported", ach_service _resolve): settled unless an
        // answerer was added since the session's first walk (then they are asked again, once).
        const hasMeta = !!r?.metadata?.data && !(webCanAnswer(setting("services"), webCreds) && isFallbackMetadata(r.metadata.data as GameMetadata));
        const hasAch =
            ((r?.achievements?.data as any)?.schema?.total ?? 0) > 0 ||
            r?.achievements?.source === "none" ||
            (r?.achievements?.status === "unsupported" && !achGained());
        return !hasMeta || !hasAch;
    },
    onDone: (appid) => {
        fetchedInSession.add(appid);
    },
});

/** The Library Setup window's work (app/library-setup.ts, ADR-0086): a validated game is fetched at once, as "Fetch now". */
const librarySetup = createLibrarySetup({
    backend,
    shortcuts: () => routing.listShortcuts(),
    collectionsOf: (appid) => routing.collectionsOf(appid),
    ownerOf: managedBy,
    // The confirmed game is fetched, then its Game Info is filled in from what matched it (a Steam match reads Steam's own store item) so the
    // onboarding shows every field filled, for the user to check or just confirm (ADR-0100).
    fetchGames: async (appids, onProgress) => {
        // Preload all saved records from disk into memory in one bulk read
        await metadata.preload();

        // For any game with a native Steam store mapping, resolve store item
        for (const appid of appids) {
            const id = toShortcutId(appid);
            if (id !== undefined) {
                const route = routing.getBucket(id);
                if (route.bucket === "steam-store") {
                    const ident = records.store.get(id)?.identity ?? (await identity.ensure(id, route));
                    await metadata.ensure(id, route, ident, { userAction: true });
                }
            }
        }

        // The sync is what fetches every other game (metadata, achievements, artwork). It is awaited, and its progress is the
        // "Fetching n of N" the window shows: returning before it ended told the user "Confirmed" while the issue counts were
        // still falling (80, 40, 22) as the background run filled the records in.
        const off = ingest.onSyncProgress((p) => {
            if (p.isSyncing && p.total > 0) onProgress?.(p.current, p.total, p.currentGame || undefined);
        });
        try {
            await ingest.startSync({ onlyAppids: appids, reason: "confirmed" });
        } finally {
            off();
        }
    },
    resetSettings,
});

export { setSetting, resetSettings, SettingsPanel };
/** Kill switches, error counts and safe mode (migration plan M0b). */
export const safetyDiagnostics = () => features.diagnostics();
/** K6: how often Game Info was re-applied from Steam's overview rebuild (`viaTrigger`) or from a render (`viaRender`, the fallback). */
export { gameInfoRepairDiagnostics } from "./surfaces/game-info";
export const bucketReport = () => routing.bucketReport();
/** How many non-Steam games the routing rules put in scope right now (live checks of the Rules step). */
export const scopeReport = () => {
    const all = routing.listShortcuts();
    return { rules: setting("routingRules").length, games: all.length, inScope: all.filter((s) => routing.serviceAllowed("all", s.appid)).length };
};
export const loadAutoRoutingProfiles = () => routing.loadAutoRoutingProfiles();
export const clearSteamStore = (appid: number, reject: boolean) => steamStore.clear(appid, reject);
export const setSteamStoreMapping = (appid: number, steamAppid: number, name?: string) => steamStore.setMapping(appid, steamAppid, name);
export const steamStoreState = () => steamStore.state();

export { getLocalAchievements, getLocalSchema, dispatchAchievementToast };
/** The Game Data editor (features plan F1), for CDP: tests/live/probes/game_editor.mjs calls it without clicking. */
export const gameData = gameEditor;

/** Public API (D8): the fake-achievement test hook and one store hook attempt (the surface retries on install). */
export function initAchievements(): void {
    installToastTestHook();
    ensureAchievementsStoreHooked();
}

/** Loads a shortcut's achievements into its record (`nativeAppId` overrides the identity when given). */
export async function loadAchievementsForApp(shortcutAppId: number, nativeAppId: number) {
    await achievements.ensure(shortcutAppId as ShortcutId, routing.getBucket(shortcutAppId), { native: nativeAppId || undefined });
    return getLocalAchievements(shortcutAppId) ?? null;
}

/** Unlocks one achievement (the given id, else the next locked one): persists, updates the stores, toasts. */
export const triggerAchievement = (shortcutAppId: number, targetAchievementId?: string) =>
    achievements.trigger(shortcutAppId as ShortcutId, targetAchievementId);

/** Resets all unlocked achievements for a shortcut (the plugin's own; no source files). */
export const resetAchievements = async (shortcutAppId: number) => (await achievements.reset(shortcutAppId as ShortcutId)).ok;

/**
 * Resets a shortcut's achievements and the chosen sources' files (ids from `achievementResetSources`), each backed
 * up first (ADR-0054). Resolves to what happened per source.
 */
export const resetAchievementsWithSources = (shortcutAppId: number, sources: string[]) =>
    achievements.reset(shortcutAppId as ShortcutId, sources);

/** Where a shortcut's unlocks come from besides the plugin's store, and which can be reset. */
export const achievementResetSources = (shortcutAppId: number) => achievements.resetSources(shortcutAppId as ShortcutId);

/**
 * Can a shortcut's achievements be reset at all? false for an Epic or Xbox copy: its unlocks are on the store's account
 * and come back with the next sync, so enhanced-notifications leaves it out of Reset Achievements (ADR-0056). Synchronous.
 */
export const achievementsResettable = (shortcutAppId: number) => achievements.resettable(shortcutAppId);

/**
 * A shortcut's achievement progress, `{ unlocked, total }`, or null when it has none. Synchronous. For other plugins
 * (steam-cheers' Reset Achievements) that used to read Steam's progress cache: Steam 1794424036 discards that cache on a
 * version change and rebuilds it only per game on demand, so it can be empty for a long time.
 */
export const achievementProgress = (shortcutAppId: number): { unlocked: number; total: number } | null => {
    const a = getLocalAchievements(shortcutAppId);
    return a ? { unlocked: a.nAchieved, total: a.nTotal } : null;
};

/** One unlock check against the backend observer; resolves to the number of new unlocks. */
export const checkObserverUnlocks = (shortcutAppId: number, nativeAppId: number, gameTitle?: string) =>
    achievements.checkNow(shortcutAppId as ShortcutId, { native: nativeAppId, title: gameTitle });

/** Starts a polling observer session while a game runs; the returned function stops it. */
export const startAchievementsObserver = (shortcutAppId: number, nativeAppId: number, gameTitle?: string) =>
    achievements.startSession(shortcutAppId as ShortcutId, { native: nativeAppId, title: gameTitle });

export { registerSummaryProvider } from "./surfaces/captures";
export { jsxDiagnostics } from "./steam/gamepad-appid";
export { nativeSectionsDiagnostics } from "./surfaces/native-links";
export { communityDiagnostics } from "./surfaces/community";
/** Which of Steam's components the plugin needs were found in this build (tests/live/compat_state.mjs). */
export function steamParts() {
    return { modules: moduleSystem(), count: moduleCount(), ...readSteamParts() };
}

/** Backend calls: the one running, what waits per lane, the last 200 with queue and run times (ADR-0060, for CDP). */
export { transportDiagnostics as rpcDiagnostics } from "./ports/transport";
export type {
    SummaryContext,
    SummaryContribution,
    SummaryProvider,
} from "./surfaces/captures";
export type { SteamCartridgesAPI };

/** Install API globally on window.SteamCartridges and flush any queued registrations. */
export function initGlobalExtensionAPI(): SteamCartridgesAPI {
    const existing = (window as any).SteamCartridges;
    if (existing && existing.version) return existing as SteamCartridgesAPI;

    const api = createExtensionRegistry({
        reportUnlocks: (appid, unlocks, opts) => achievements.ingestExternal(appid, unlocks, opts),
        reportGame: (appid, game, opts) => provided.reportGame(appid, game, opts),
        reportAchievementSet: (appid, set, opts) => achievements.ingestProvidedSet(appid, set, opts),
        listAchievementSetsForRarity: () => achievements.raritySets(),
        reportAchievementRarity: (appid, rarity, opts) => achievements.ingestRarity(appid, rarity, opts),
        forgetGame: (appid, opts) => {
            installState.forget(appid, opts?.providerId);
            return provided.forgetGame(appid, opts);
        },
        reportInstallState: (appid, state, opts) => installState.report(appid, state, opts),
        registerInstallHandler: (handler) => installState.registerHandler(handler),
    }, { log: (line) => logger.info(line) });
    (api as any).isLocalAchievementsWatchEnabled = () => setting("watchLocalAchievements") !== false;
    (window as any).SteamCartridges = api;

    // Flush any queue from plugins loaded before steam-cartridges
    const queue = (window as any).__STEAM_CARTRIDGES_QUEUE__;
    if (Array.isArray(queue)) {
        for (const item of queue) {
            try {
                if (item.type === "achievement") api.registerAchievementProvider(item.provider);
                else if (item.type === "library") api.registerLibraryProvider(item.provider);
                else if (item.type === "settings") api.registerSettingsPanel(item.panel);
                else if (item.type === "summary") api.registerSummaryProvider(item.provider);
            } catch {
                // Fail-silent isolation (ADR-0014)
            }
        }
        delete (window as any).__STEAM_CARTRIDGES_QUEUE__;
    }
    // Extensions that loaded first wait for this (ADR-0067: steam-cartridges-third-party starts its pushes on it). A window
    // event because it crosses plugins: each plugin's bundle has its own kernel/events bus.
    try {
        window.dispatchEvent(new CustomEvent("steam-cartridges:ready", { detail: api }));
    } catch {
        // Fail-silent isolation (ADR-0014)
    }

    return api;
}

const LEGACY_PLUGINS = [
    "non-steam-games-activity",
    "non-steam-games-activity-dev",
    "steamgriddb-artwork",
    "steamgriddb-artwork-dev",
];

/** The steam-non-steam-playtimes plugin, if it is still loaded next to us (PLUGIN_LIST). */
function oldPlaytimePluginLoaded(): boolean {
    const list = (window as any).PLUGIN_LIST ?? {};
    return !!(list["non-steam-playtimes"] || list["non-steam-playtimes-dev"]);
}
/** Our playtime: the user's "on" / "off", or on "auto" only while steam-non-steam-playtimes is not loaded. */
const playtimeOn = () => features.isEnabled("playtime") && playtimeActive(setting("playtimeMode"), oldPlaytimePluginLoaded());
/** One log line of what decided it (the 0.7.3 crash report: a log must say which plugin keeps play time). */
const playtimeState = () =>
    `mode=${setting("playtimeMode")}, steam-non-steam-playtimes loaded=${oldPlaytimePluginLoaded() ? "yes" : "no"}, ours=${playtimeOn() ? "on" : `off${setting("playtimeMode") === "auto" && oldPlaytimePluginLoaded() ? " (steam-non-steam-playtimes keeps the job)" : ""}`}`;

// ===== Playtime (app/playtime; the steam-non-steam-playtimes plugin's job, taken over 2026-11-12) =====
// Sessions from the lifecycle sensor, totals in the backend's own playtime.json, shown in Steam's own play-bar stats
// (surfaces/game-info) and AppOverview (surfaces/library-home: Big Picture Home, Desktop Library Home & grid).
// Active per the Track Playtime setting (playtimeMode; domain/merged-plugins).
let lastPlaytimesSteam: Record<string, { minutes: number; two_weeks: number }> | undefined;
const playtime = createPlaytime({
    enabled: playtimeOn,
    now: () => Math.floor(Date.now() / 1000),
    every: (ms, fn) => {
        const id = setInterval(fn, ms);
        return () => clearInterval(id);
    },
    load: async () => {
        const res = await backend.getPlaytimes();
        lastPlaytimesSteam = res?.steam;
        return res?.games;
    },
    loadSteam: async () => lastPlaytimesSteam,
    record: async (appid, started, ended) => (await backend.recordPlaySession(appid, started, ended))?.playtime,
    set: async (appid, minutes) => (await backend.setPlaytime(appid, minutes))?.playtime,
    seed: async (items) => (await backend.seedPlaytimes(items))?.added ?? 0,
    steamCounts: () => steamShortcutPlaytimes(),
    changed: (appid) => {
        refreshGameInfoInstances();
        notifyPlaytimeDetailsChanged(appid);
        void refreshLibraryHome(appid);
    },
    log: (message) => logger.info(message),
});
/** For CDP checks: the tracked totals and the running sessions. */
export const playtimeDiagnostics = () => ({ on: playtimeOn(), mode: setting("playtimeMode"), oldPluginLoaded: oldPlaytimePluginLoaded(), running: playtime.running() });
export const playtimeOf = (appid: number) => playtime.of(appid);
/** For CDP checks: seed one game from Steam's own count (what Properties > Cartridge does on open). */
export const playtimeAdopt = (appid: number) => playtime.adopt(appid);

/**
 * The one-time import of steam-non-steam-playtimes' sessions, the first time ours is active. One line per step (counts
 * only): a 0.7.3 report showed the backend dying at every start right after the read, so the log must say how far it got;
 * the backend skips the read next time if this never reaches finishPlaytimeImport (playtime_rpc.lua).
 */
async function importOtherPlaytimesOnce(): Promise<void> {
    if (!shouldImportOtherPlaytimes(playtimeOn(), setting("playtimeMigrated") === true)) return;
    try {
        backend.logEvent("playtime", `import: start; ${playtimeState()}`);
        const other = await backend.readOtherPlaytimes();
        const games = Array.isArray(other?.games) ? other.games : [];
        backend.logEvent("playtime", `import: read answered: found=${other?.found === true ? "yes" : "no"}, skipped=${other?.skipped === true ? "yes" : "no"}, games=${games.length}${other?.error ? ", error" : ""}`);
        if (games.length) {
            // Import before Steam's own count seeds anything: the old plugin's totals include time set by hand.
            backend.logEvent("playtime", `import: matching ${games.length} name(s) to shortcuts`);
            const r = await playtime.importByName(games);
            backend.logEvent("playtime", `imported from steam-non-steam-playtimes: ${r.added} game(s), ${r.unmatched} name(s) not in the library, ${r.ambiguous} name(s) on two or more shortcuts`);
        }
        await setSetting("playtimeMigrated", true);
        await backend.finishPlaytimeImport().catch(() => undefined);
        backend.logEvent("playtime", `import: done${other?.skipped ? " (skipped: the previous attempt did not finish)" : ""}`);
    } catch (err) {
        logger.warn("playtime import failed:", err);
    }
}

/** Start playtime once Steam's stores are up and ours is active: the one-time import, then the totals. */
function startPlaytime(): void {
    bus.on("community.native-fallback", ({ why, cards }) => logToPlugin("community", `Steam's own content for a store game's Steam game ${why}; the store's ${cards} cards are shown`));
    bus.on("shortcut.launched", ({ appid }) => playtime.launched(appid));
    bus.on("shortcut.quit", ({ appid }) => void playtime.quit(appid));
    let started = false;
    // The import runs before start(): start seeds from Steam's own count, and an imported game must not be "tracked" first.
    const begin = async () => {
        if (started || !playtimeOn()) return;
        started = true;
        await importOtherPlaytimesOnce();
        await playtime.start();
        backend.logEvent("playtime", `tracking on${oldPlaytimePluginLoaded() ? "; steam-non-steam-playtimes is also loaded (Track Playtime set to On): its play-bar copy is hidden, ours shows in Steam's own stats" : ""}`);
    };
    onSettingChange((key) => {
        if (key !== "playtimeMode") return;
        void begin();
        refreshGameInfoInstances();
        notifyPlaytimeDetailsChanged();
        void refreshLibraryHome();
        backend.logEvent("playtime", `setting changed: ${playtimeState()}`);
    });
    setTimeout(async () => {
        backend.logEvent("playtime", `start: ${playtimeState()}`);
        await begin();
    }, 9000);
}

/** The steam-captured-activity plugin, if it is still loaded next to us (PLUGIN_LIST). */
const OLD_CAPTURES_PLUGIN = ["steam-captured-activity", "steam-captured-activity-dev"] as const;
function oldCapturesPluginLoaded(): boolean {
    const list = (window as any).PLUGIN_LIST ?? {};
    return OLD_CAPTURES_PLUGIN.some((n) => !!list[n]);
}

/** Wire the captured-activity feature once; its toggle and the old plugin decide, at every read, whether it shows anything. */
function startCapturedActivity(): void {
    const surface = createCapturedActivitySurface(surfaceDeps, (message) => bus.emit("surface.report", { area: "captures", message }));
    runner.register(surface);
    const active = () => features.isEnabled("captured-activity") && capturedActivityActive(setting("capturedActivity") === true, oldCapturesPluginLoaded());
    const publisher = createCapturedActivity({
        scope: () => (active() ? { steamGames: true, nonSteamGames: true } : { steamGames: false, nonSteamGames: false }),
        readCaptures: async (appid) => {
            const [screenshots, clips] = await Promise.all([screenshotsOf(appid), clipsOf(clipGameId(appid))]);
            return { screenshots, clips };
        },
        publish: (appid, days) => surface.publish(appid, days),
        clear: (appid) => surface.clearApp(appid),
        needsRepair: (appid) => surface.needsRepair(appid),
        contentChanged: (appid) => {
            if (isShortcutAppId(appid)) refreshSections();
        },
        // Local midnight in unix seconds: the day Steam's feed groups by (time is the composition root's to inject).
        dayOf: (unixSeconds) => {
            const d = new Date(unixSeconds * 1000);
            d.setHours(0, 0, 0, 0);
            return Math.floor(d.getTime() / 1000);
        },
        every: (ms, fn) => {
            const id = setInterval(fn, ms);
            return () => clearInterval(id);
        },
        after: (ms, fn) => void setTimeout(fn, ms),
        log: (message) => logger.info(message),
    });
    capturedActivityDiagnostics = () => ({ active: active(), oldPluginLoaded: oldCapturesPluginLoaded(), tracked: publisher.tracked(), surface: surface.diagnostics() });
    capturedActivitySweep = () => publisher.sweep();
    capturedActivityView = (appid) => publisher.viewed(appid);

    let started = false;
    const begin = () => {
        if (started || !active()) return;
        started = true;
        // Patches and sensors only once the feature is on: off means nothing of it is installed.
        features.run("captured-activity", () => surface.start());
        bus.on("app.viewed", ({ appid }) => void publisher.viewed(appid));
        bus.on("app.quit", ({ appid }) => void publisher.quit(appid));
        bus.on("capture.changed", ({ appid }) => publisher.changed(appid));
        bus.on("window.opened", (p) => surface.windowOpened(p));
        bus.on("window.closed", (p) => surface.windowClosed(p));
        const live = installCapturesSensor(bus);
        if (live < 3) logger.warn(`captured activity: only ${live} of Steam's 3 capture events are available; the sweep runs every ${CAPTURES_SWEEP_NO_EVENTS_MS / 60000} min.`);
        publisher.start(live === 3 ? CAPTURES_SWEEP_MS : CAPTURES_SWEEP_NO_EVENTS_MS);
        backend.logEvent("captures", `captured activity on: ${live} of 3 Steam capture events live`);
    };
    onSettingChange((key) => {
        if (key !== "capturedActivity") return;
        if (active()) begin();
        void publisher.scopeChanged(); // off: every app loses its capture events; on: the tracked apps get them
        backend.logEvent("captures", `captured activity ${setting("capturedActivity") ? "on" : "off"}${oldCapturesPluginLoaded() ? " (the steam-captured-activity plugin is still loaded: it keeps doing the job)" : ""}`);
    });

    // No migration from the standalone plugin (2026-11-13): the toggle stays off until the user turns it on. Late:
    // PLUGIN_LIST is complete only once every plugin has loaded.
    setTimeout(() => {
        if (setting("capturedActivity") === true && oldCapturesPluginLoaded()) {
            backend.logEvent("captures", "captured activity is on but the steam-captured-activity plugin is still loaded: it keeps doing the job");
        }
        begin();
    }, 8000);
}

/**
 * ADR-0109: one `[coexist]` line per owning plugin whenever the number of shortcuts it manages changes (start-up once every
 * plugin has loaded, a minute later, then every 10 minutes). Counts only.
 */
function watchCoexistence(): void {
    const last = new Map<string, number>();
    const tick = () => {
        try {
            const list = (window as any).PLUGIN_LIST ?? {};
            for (const o of PLUGIN_OWNERS) {
                const loaded = !!list[o.pluginId];
                let n = 0;
                if (loaded) for (const s of routing.listShortcuts()) if (ownerOf(s.appid, list)?.pluginId === o.pluginId) n++;
                if (last.get(o.pluginId) === (loaded ? n : -1)) continue;
                last.set(o.pluginId, loaded ? n : -1);
                backend.logEvent("coexist", `${o.pluginId} loaded=${loaded} manages ${n} shortcut(s)${n > 0 ? ": steam-cartridges leaves them alone" : ""}`);
            }
        } catch (err) {
            logger.warn("[coexist] check failed:", err);
        }
    };
    // Guardrail 26: plugins load at start, so two early looks (8 s, then 1 min) and then one each 10 minutes.
    setTimeout(tick, 8000);
    setTimeout(() => {
        tick();
        setInterval(tick, 10 * 60_000);
    }, 60_000);
}

let capturedActivityDiagnostics: () => unknown = () => ({ active: false });
let capturedActivitySweep: () => Promise<void> = async () => {};
let capturedActivityView: (appid: number) => unknown = () => undefined;
/** For CDP checks: what the captured-activity feature holds, its sweep on demand, and one app's read as a page view does it
 * (tests/live/probes/captured_activity_race.mjs). */
export const capturedActivity = { diagnostics: () => capturedActivityDiagnostics(), sweepNow: () => capturedActivitySweep(), viewed: (appid: number) => capturedActivityView(appid) };

/** A page or an error of this session seen by Steam's window, from the first moment of the start. */
function startDiagnostics(): void {
    try {
        onJsxTrouble(({ handler, err, off }) =>
            logger[off ? "error" : "warn"](`Element hook "${handler.label ?? "?"}" ${off ? `switched off until Steam restarts: ${off}` : "threw"}`, err ?? ""),
        );
        onLoggerProblem((level, args) => renderDiag.reportNote(level, args));
        installRenderDiag(renderDiag, { win: window, con: console });
    } catch (e) {
        backend.logEvent("boot", `render diagnostics unavailable: ${String((e as Error)?.message ?? e).slice(0, 80)}`);
    }
}

/** Where the start is, for a log that ends before "ready". */
let startStep = "settings";
const STUCK_AFTER_MS = 45_000;
let partsReported = false;

/** One step of the start that touches Steam: it fails alone, with its name and reason in the log, and the next one runs. */
function startPart(name: string, fn: () => void): void {
    startStep = name;
    try {
        fn();
    } catch (e) {
        const why = summarizeError(e);
        logger.warn(`Start step "${name}" failed.`, e);
        backend.logEvent("boot", `start step "${name}" failed: ${why.name}: ${why.message}${why.frames.length ? ` @ ${why.frames.join(" < ")}` : ""}`);
    }
}

/** What this Steam build still has of what we use, and why a missing part was not found. Once, also when the start failed or got stuck. */
function reportSteamParts(): void {
    setTimeout(() => {
        if (partsReported) return;
        partsReported = true;
        try {
            const where = `modules=${moduleSystem()} (${moduleCount()}) steam=${steamBuild() ?? "?"} millennium-lib=${String((window as any).MILLENNIUM_FRONTEND_LIB_VERSION ?? "?")}`;
            for (const line of partsLines(readSteamParts(), where)) backend.logEvent("steam-parts", line);
        } catch (e) {
            backend.logEvent("steam-parts", `report failed: ${String((e as Error)?.message ?? e).slice(0, 80)}`);
        }
    }, 5_000);
}

async function init() {
    startDiagnostics();
    const stuck = setTimeout(() => {
        backend.logEvent("boot", `not ready after ${STUCK_AFTER_MS / 1000} s; waiting at: ${startStep}`);
        reportSteamParts();
    }, STUCK_AFTER_MS);
    const extensionApi = initGlobalExtensionAPI();
    watchCoexistence();
    // Panels reach the app only through this context (plan M8b, § 7.0 D3).
    setPanelContext({
        routing: {
            listCollections: () => routing.listCollections(),
            listShortcuts: () => routing.listShortcuts(),
            membersOf: (id) => routing.membersOf(id),
            shortcutName: (appid) => routing.listShortcuts().find((s) => s.appid === appid)?.name ?? String(appid),
            getAutoRoutingProfile: (appid) => routing.getAutoRoutingProfile(appid),
            serviceAllowed: (service, appid) => routing.serviceAllowed(service, appid),
            reloadProfiles: () => routing.loadAutoRoutingProfiles(),
        },
        playtime: {
            enabled: playtimeOn,
            otherLoaded: oldPlaytimePluginLoaded,
            adopt: (appid) => playtime.adopt(appid),
            of: (appid) => playtime.of(appid),
            set: (appid, minutes) => playtime.setMinutes(appid, minutes),
        },
        ingest: {
            progress: ingest.getSyncProgress,
            onProgress: ingest.onSyncProgress,
            trigger: ingest.triggerSync,
            start: ingest.startSync,
            markStale: (reason) => ingest.markStale(reason),
            staleCount: () => ingest.staleCount(),
            onStaleChange: (fn) => ingest.onStaleChange(fn),
            resetStale: () => ingest.resetStale(),
        },
        records: {
            achievementsOf: (appid) => achievements.summary(appid),
            forget: (appid) => {
                // The backend deleted the stored copy; the session's records and the achievement stores go too, so the page and the counts agree.
                const ids = appid === undefined ? records.store.all().map((r) => r.appid) : [toShortcutId(appid)].filter((x): x is ShortcutId => x !== undefined);
                for (const id of ids) {
                    records.store.update(id, { metadata: undefined, achievements: undefined, media: undefined, identity: undefined, provided: undefined });
                }
            },
            refreshAchievements: async (appid) => {
                const id = toShortcutId(appid);
                if (id !== undefined) {
                    await achievements.ensure(id, routing.getBucket(id), { force: true });
                }
            },
        },
        controller: {
            load: controller.load,
            inferredFor: controller.inferredFor,
            refresh: (appid) => {
                const id = toShortcutId(appid);
                if (id !== undefined) metadata.rebadge(id);
            },
        },
        dialog: { open: (element, title, onClose, from, scale) => showDialog(element, { title, ...screenSize(from, scale), onClose, parent: from }) },
        setup: librarySetup,
        editor: gameEditor,
        accounts: { check: (service, label, credentials) => checkAccount({ backend, runningCall: () => transportDiagnostics().running?.name }, service, label, credentials) },
    });

    // The sections surface drops Steam's placeholder once captures has published content (captures.published).
    bus.on("captures.published", sectionsOnCapturesPublished);

    // Record-driven surfaces (sections, native-links, captures; plan § 7.0 D4) render on a
    // timer after record.updated, never from inside a Steam render (plan § 7.0 D5).
    bus.on("record.updated", ({ appid, parts }) => renderQueue.push(appid, parts));
    // When achievements load (or reload) for a shortcut that already has metadata, re-derive the
    // badge_category_ids so the Achievements tag (22) is added/removed in the game-info surface
    // without waiting for a full metadata refresh. Analogous to controller.onLoaded → metadata.rebadge.
    bus.on("record.updated", ({ appid, parts }) => {
        if (parts.includes("achievements") && records.store.get(appid)?.metadata?.data) {
            metadata.rebadge(appid);
        }
    });
    // The record must exist before anything writes a part to it (kernel/record.ts update()
    // is a no-op for an unknown appid); every view ensures its base record first.
    bus.on("shortcut.viewed", ({ appid }) => records.ensureBase(appid, shortcutTitle(appid) ?? ""));
    // Surfaces have no backend (ADR-0044): their diagnostic lines come over the bus.
    bus.on("surface.report", ({ area, message }) => backend.logEvent(area, message));
    // A viewed game the routing rules leave out gets no web source and no background fetch (ADR-0089), which looks like
    // "the feature does not work" in a report: said once per game per session, with the shape of the scope.
    const toldOutOfScope = new Set<number>();
    bus.on("shortcut.viewed", ({ appid }) => {
        try {
            if (toldOutOfScope.has(appid) || routing.serviceAllowed("all", appid)) return;
            toldOutOfScope.add(appid);
            const rules = setting("routingRules").filter((r) => r.enabled !== false).length;
            backend.logEvent(
                "routing",
                `game "${shortcutTitle(appid) ?? appid}" viewed: outside the routing rules (rules enabled=${rules}, collections loaded=${routing.collectionsReady() ? "yes" : "no"}, in ${routing.collectionsOf(appid).length} collection(s)); no web source or background fetch for it`,
            );
        } catch {
            /* diagnostics only */
        }
    });

    // Settings first: the Game Info gate reads them (ADR-0033).
    await initSettings();
    // Whose library to read: the account Steam says is signed in (loginusers.vdf can name nobody). Before the first sync.
    void (async () => {
        for (let i = 0; i < 40; i++) {
            const id = friendStore()?.currentUserSteamID;
            const account = typeof id?.GetAccountID === "function" ? id.GetAccountID() : 0;
            if (account > 0) {
                await backend.setSignedInAccount(account);
                return;
            }
            await new Promise((r) => setTimeout(r, 500));
        }
        backend.logEvent("boot", "the signed-in user was not reported by Steam within 20 s");
    })().catch((e) => logger.warn("Could not read the signed-in user.", e));
    // Downloaded media of games not opened within the setting's days leaves the disk (ADR-0051). Local files only.
    void media.pruneCache();

    // ===== Safety (migration plan M0b) =====
    // Kill switches come from the `disabledFeatures` setting. Two starts in a row that
    // never finished cleanly switch safe mode on (capture tier only, ADR-0012).
    features.reload();
    let bootWatch: { ready(): void } | undefined;
    try {
        const boot = beginBoot(window.localStorage, Date.now(), steamBuild());
        if (boot.updatedFrom) backend.logEvent("boot", `Steam was updated since the last start: ${boot.updatedFrom} -> ${steamBuild()}`);
        // Every start says how the one before it ended, so a report shows why safe mode is on (or why it is not).
        backend.logEvent("boot", `start: ${describePrevious(boot.previous)}; unclean starts in a row=${boot.unclean} (safe mode at ${UNCLEAN_LIMIT})`);
        if (boot.safeMode) {
            features.setSafeMode(true);
            backend.logEvent(
                "boot",
                `safe mode on (${boot.unclean} unclean starts): only sections and captures run; the next start is normal once this one runs ${SURVIVED_MS / 1000} s with no error`,
            );
            logger.error(
                `Safe mode: the last ${boot.unclean} starts did not finish cleanly; only sections and captures are on.`,
            );
        }
        bootWatch = watchBoot(window.localStorage, () => features.errorCount(), window);
    } catch (e) {
        logger.warn("Boot sentinel unavailable.", e);
        backend.logEvent("boot", `boot sentinel unavailable: ${String((e as Error)?.message ?? e).slice(0, 80)}`);
    }

    // ===== Legacy guard =====
    // Log only; never skip init.
    try {
        const list = (window as any).PLUGIN_LIST ?? {};
        for (const name of LEGACY_PLUGINS) {
            if (list[name]) {
                backend.logEvent("boot", `legacy plugin "${name}" loaded alongside; disable it`);
                logger.error(
                    `Legacy plugin "${name}" is still loaded next to steam-cartridges; disable it (sections and hooks would be installed twice).`,
                );
            }
        }
    } catch {
        /* diagnostics only */
    }

    // ===== Native sections =====
    // Steam hides Post-Game Summary from shortcuts with an app-type filter in its
    // section registry. Putting the name back is what makes the native component
    // render at all, so nothing else matters if this fails.
    runner.register(createSectionsSurface(surfaceDeps));
    runner.installAll();
    try {
        initThirdParty(extensionApi);
    } catch (e) {
        logger.warn("Third-party stores init failed.", e);
    }
    if (features.isEnabled("sections") && !runner.status().find((s) => s.id === "sections")?.installed) {
        backend.logEvent("boot", "sections restore failed");
        logger.error(
            "Could not restore Steam's app detail sections; summaries are unavailable.",
        );
    }

    // The surface is given no backend call (ADR-0044): the disk check for screenshots deleted by hand comes in as a function.
    const lookUpMissingScreenshots = async (gameid: string) => {
        const res = await backend.getMissingScreenshots(gameid, { lane: "view" }).catch(() => null);
        if (!res || res.error || typeof res.indexed !== "number") return null;
        // An empty Lua list is encoded as `{}`, not `[]`: only an array carries names.
        return { indexed: res.indexed, missing: Array.isArray(res.missing) ? res.missing : [] };
    };

    // ===== Captures (surfaces/captures, plan M3.2) =====
    // Post-Game Summary, a shortcut's activity feed and StoreItemCache immunity (store-cache). The captures in
    // the feed are the captured-activity surface's (docs/steam-cartridges/captured-activity.md).
    runner.register(
        createCapturesSurface({
            ...surfaceDeps,
            activityOptions: () => ({
                showAdded: setting("activityShowAddedToLibrary") === true,
                showFirstPlayed: setting("activityShowFirstPlayed") === true,
                showAchievements: setting("activityShowAchievements") === true,
            }),
            bus,
            missingScreenshots: lookUpMissingScreenshots,
            probeStatus: loopbackStatus,
            log: (message) => bus.emit("surface.report", { area: "captures", message }),
        }),
    );
    runner.installAll();

    // ===== Captured activity (surfaces/captured-activity; the steam-captured-activity plugin, merged 2026-11-12) =====
    // "{Username} captured" days in every game's Activity feed. Off unless the General toggle is on, and dormant while the
    // old plugin is still loaded (two copies would show every capture twice). sensors/captures -> app -> the surface.
    startPart("captured activity", startCapturedActivity);

    // ===== Native sections for mapped games (parity plan C) =====
    // Steam's own Links / Friends / Community sections read the native appid
    // of a Steam Store match; unmatched shortcuts keep Steam's stock sections.
    runner.register(createNativeLinksSurface(surfaceDeps));
    // Community media in Steam's own Community section for shortcuts with no Steam match (surfaces/community, features plan F2).
    runner.register(
        createCommunitySurface({
            ...surfaceDeps,
            imageOf: (appid, key) => mediaBin.get(appid, key),
            manualOf: (appid, key) => manualShelf.get(appid, key),
            coverOf: (appid, key) => manualShelf.cover(appid, key),
            onManuals: (listener) => manualShelf.subscribe(listener),
            bus,
        }),
    );
    // A Cartridge page in a shortcut's Properties dialog: the game's editable data, in the dialog (surfaces/properties, ADR-0080).
    runner.register(createPropertiesSurface({ ...surfaceDeps, body: CartridgeBody, log: logToPlugin }));
    // Custom artwork slots and logo position for mapped games (surfaces/artwork, plan M3.9).
    runner.register(
        createArtworkSurface({ ...surfaceDeps, images, bus }),
    );
    runner.installAll();
    startPart("artwork", () => artwork.install());
    startPart("manuals", () => manuals.install());

    // ===== Native Achievements Subsystem =====
    // Steam's achievement stores (surfaces/achievements, plan M3.5); the loader below feeds them.
    runner.register(createAchievementsSurface({ ...surfaceDeps, log: (message) => bus.emit("surface.report", { area: "grey", message }) }));
    // Steam's Desktop Overlay toolbar Achievements button and Game Overview window (surfaces/overlay-achievements).
    runner.register(createOverlayAchievementsSurface({ ...surfaceDeps, playtimeOf: (appid) => playtime.of(appid) }));
    // Steam's notification toasts (surfaces/toasts, plan M3.6).
    runner.register(createToastsSurface(surfaceDeps));
    runner.installAll();
    features.run("achievements", () => initAchievements());
    // Flow C (launch toast, unlock polling, quit reload) and the unlock announcements.
    startPart("achievements", () => achievements.install());
    // Each new unlock: a toast and a Post-Game Summary line; a launch with achievements: the launch toast.
    bus.on("achievements.unlocked", toastsOnUnlocked);
    bus.on("achievements.unlocked", capturesOnUnlocked);
    // An extension's pushed unlocks (ADR-0067): the Post-Game Summary only, never a toast.
    bus.on("achievements.synced", capturesOnSynced);

    // ===== Game Info (surfaces/game-info, plan M3.3; record-driven from M5b) =====
    // Steam's Game Info components and AppOverview hooks; app/metadata (below) fills the record.
    runner.register(
        createGameInfoSurface({
            ...surfaceDeps,
            metadataOf: (appid) => records.store.get(appid as ShortcutId)?.metadata?.data,
            showByDefault: () => setting("showGameInfoByDefault") === true,
            descriptionMaxLength: () => (setting("descriptionMaxLength") as number) || 360,
            playtimeOf: (appid) => playtime.of(appid),
            playtimeAdopt: (appid, steam) => void playtime.adopt(appid, steam).catch(() => undefined),
            hideOtherPlaytime: () => playtimeOn() && oldPlaytimePluginLoaded(),
        }),
    );
    startPart("playtime", startPlaytime);
    runner.installAll();

    // ===== Game Info data (ex steamgriddb-artwork) =====
    // Not awaited: a failure here must not affect activity (ADR-0010).
    // Controller support loads once (above); its onLoaded re-derives the badges, so nothing waits for it here.
    features.run("game-info", async () => {
        await routing.ensureProfiles().catch((e) => {
            logger.warn("Loading auto-routing profiles failed:", e);
            backend.logEvent("boot", "auto-routing profiles load failed");
        });
        view.init();
        bus.on("shortcut.viewed", ({ appid }) => void view.onSourceView(appid));
    });

    // ===== Stored Game Info and achievements, from start-up (ADR-0045, ADR-0060) =====
    // Disk only, one shared GetAllRecords in the view lane, before the library grid: what is stored shows at once.
    // Achievements need no library: Steam's appStore is not populated yet at this point.
    const preloads: Promise<unknown>[] = [];
    features.run("game-info", () => {
        preloads.push(metadata.preload().catch((e) => {
            features.reportError("game-info", e);
            backend.logEvent("boot", "game-info preload failed");
            logger.error("Game Info preload failed; activity is unaffected.", e);
        }));
    });
    features.run("achievements", () => {
        preloads.push(achievements.preload().catch((e) => {
            features.reportError("achievements", e);
            backend.logEvent("boot", "achievements preload failed");
            logger.error("Achievements preload failed; a game's page still loads them.", e);
        }));
        // Steam rebuilds its progress cache from its own file after login, which drops what we wrote before
        // it: write again whenever the cache map appears or is replaced (bounded; ADR-0045).
        watchProgressCache(() => achievements.rerenderAll());
        // Which shortcuts an extension reported (ADR-0067): their achievements are pushed, never polled.
        preloads.push(
            provided.preload().catch((e) => {
                logger.warn("Pushed-games preload failed.", e);
                backend.logEvent("boot", "pushed-games preload failed");
            }),
        );
    });
    void Promise.allSettled(preloads).then(() => markPreloaded());

    // ===== Library grid =====
    // Fills in last-played dates and playtime Steam does not populate on AppOverview (Big Picture Home, Desktop shelves & grid).
    if (features.isEnabled("library-home")) {
        await Promise.allSettled([libraryStats.load(), playtime.preload()]);
    }
    runner.register(
        createLibraryHomeSurface({
            ...surfaceDeps,
            stats: libraryStats,
            playtime: { of: (appid) => playtime.overviewOf(appid) },
        }),
    );
    // ===== Install state (ADR-0107) =====
    // Only shortcuts an extension reports: with no expansion, nothing is drawn.
    installStateSurface = createInstallStateSurface({
        ...surfaceDeps,
        bus,
        stateOf: (appid) => installState.stateOf(appid),
        reported: () => installState.reported(),
        hasAny: () => installState.hasAny(),
    });
    bus.on("install-state.requested", ({ appid, kind }) => void installState.request(kind, appid));
    runner.register(installStateSurface);
    runner.installAll();
    startStep = "library stores";
    if (!(await libraryHomeReady())) backend.logEvent("boot", "Steam's collectionStore is not there after 30 s: the library grid gets no last-played or playtime; the rest goes on");

    // ===== App detail pages =====
    // Publishing is keyed on the app, not the window: Steam's store is global, so
    // one publish serves every window showing that game.

    // Views come from the view sensor (sensors/view, migration plan M2), for desktop
    // and Big Picture alike.
    bus.on("shortcut.viewed", ({ appid }) => {
        if (features.isEnabled("native-links")) features.run("native-links", () => wrapNavigators());
        if (features.isEnabled("captures")) void patchLibraryApp(appid);
        void achievements.context(appid).then((ctx) => extensionApi.notifyAppViewed(ctx));
    });
    bus.on("shortcut.left", ({ appid }) => {
        if (features.isEnabled("captures")) unpatchLibraryApp(appid);
    });

    // ===== Refresh after play =====
    // Quitting a game is exactly when new screenshots and clips exist, so
    // invalidate then rather than polling (ADR-0007). Launch and quit come from the
    // lifecycle sensor (sensors/lifecycle, migration plan M2).

    // Achievements (launch toast, unlock polling, reload on quit) run in app/achievements.ts.
    bus.on("shortcut.quit", ({ appid, name }) => {
        logger.info(`${name} closed; refreshing its activity.`);
        void refreshLibraryApp(appid);
        void libraryStats.load().then(() => refreshLibraryHome());
        void achievements.context(appid).then((ctx) => extensionApi.notifyAppQuit({ ...ctx, displayName: name ?? ctx.displayName }));
    });
    bus.on("shortcut.launched", ({ appid }) => {
        void achievements.context(appid).then((ctx) => extensionApi.notifyAppLaunched(ctx));
    });

    // ===== Sensors (migration plan M2) =====
    // Installed after every subscriber above: they report the current page and the
    // windows already open immediately.
    // Render diagnostics: remember the page being viewed, and listen for errors that reach the window or React's boundary.
    bus.on("shortcut.viewed", ({ appid, mode }) => {
        lastViewed = { appid, mode };
    });
    try {
        // Guardrail 26 (ADR-0119): what Steam's window loads and how long it blocks, a minute at a time; a sustained spike
        // pauses the plugin's background work for the session, with one line saying why.
        installWatchdog({
            log: (message) => bus.emit("surface.report", { area: "watchdog", message }),
            onTrip: [pauseGreyIcons],
            win: window,
        });
    } catch (e) {
        backend.logEvent("boot", `load watchdog unavailable: ${String((e as Error)?.message ?? e).slice(0, 80)}`);
    }
    startPart("page sensor", () => installViewSensor(bus));
    startPart("launch sensor", () => installLifecycleSensor(bus));
    clearTimeout(stuck);

    logger.info("Ready. Non-Steam games now use Steam's own detail sections.");
    {
        const st = runner.status();
        const missing = st.filter((s) => !s.installed).map((s) => `${s.id}:${!features.isEnabled(s.id as FeatureId) ? "off" : s.disabled ? "tripped" : "failed"}`);
        backend.logEvent(
            "boot",
            `ready (${st.filter((s) => s.installed).length}/${st.length} surfaces installed)${missing.length ? `; not installed: ${missing.join("|")}` : ""}`,
        );
        for (const s of st) if (!s.installed && s.lastError) backend.logEvent("boot", `surface ${s.id} is not installed: ${s.lastError}`);
    }
    reportSteamParts();
    try {
        bootWatch?.ready();
    } catch {
        /* best-effort */
    }
    // Offline / "?" avatar sensor (30 s after [boot] ready): booleans and counts only, never ids or names.
    setTimeout(() => {
        try {
            const fs = (window as any).friendStore;
            const selfObj = fs?.m_FriendsUIFriendStore?.self;
            const p = selfObj?.persona || selfObj?.m_persona;
            const avatarUrl = typeof p?.avatar_url === "string" ? p.avatar_url : "";
            const hasSelf = Boolean(fs?.currentUserSteamID && p?.m_bInitialized);
            const hasAvatar = avatarUrl.length > 0 && !avatarUrl.includes("fef49e7fa7e1997310d705b2a6158ff8dc1cdfeb");
            const online = typeof p?.m_ePersonaState === "number" ? p.m_ePersonaState : -1;
            const friendsUi = Boolean((window as any).g_FriendsUIApp?.m_bReadyToRender);
            const { scanEvaluated, lookups } = personaScanStats();
            backend.logEvent(
                "persona",
                `self=${hasSelf} avatar=${hasAvatar} online=${online} friends-ui=${friendsUi} scan-evaluated=${scanEvaluated} (lookups: ${lookups})`,
            );
        } catch {
            /* diagnostics only */
        }
    }, 30_000);
    // Automatically start background sync for un-scraped games after startup
    // A minute after start, so it never queues in front of a page the user opens. Its own timer: triggerSync debounces, and any sync
    // asked for in that minute would replace a 60 s one (the count line would never come).
    features.run("background-sync", () => {
        setTimeout(() => ingest.triggerSync(0, "startup"), 60_000);
    });
}

export default definePlugin(() => {
    init().catch((e) => {
        logger.error("Plugin init failed.", e);
        const why = summarizeError(e);
        backend.logEvent("boot", `init failed: ${why.name}: ${why.message}${why.frames.length ? ` @ ${why.frames.join(" < ")}` : ""}`);
        reportSteamParts();
    });

    // Guardrail: Ensure Settings panel and Plugin list are indexed under both "steam-cartridges"
    // and "steam-cartridges-dev" so Millennium can always resolve the settings page.
    setTimeout(() => {
        try {
            const panels = (window as any).MILLENNIUM_SIDEBAR_NAVIGATION_PANELS;
            if (panels) {
                if (panels["steam-cartridges"] && !panels["steam-cartridges-dev"]) {
                    panels["steam-cartridges-dev"] = panels["steam-cartridges"];
                }
                if (panels["steam-cartridges-dev"] && !panels["steam-cartridges"]) {
                    panels["steam-cartridges"] = panels["steam-cartridges-dev"];
                }
            }
            const pl = (window as any).PLUGIN_LIST;
            if (pl) {
                if (pl["steam-cartridges"] && !pl["steam-cartridges-dev"]) {
                    pl["steam-cartridges-dev"] = pl["steam-cartridges"];
                }
                if (pl["steam-cartridges-dev"] && !pl["steam-cartridges"]) {
                    pl["steam-cartridges"] = pl["steam-cartridges-dev"];
                }
            }
        } catch {
            // ignore
        }
    }, 0);

    return {
        title: "Steam Cartridges",
        // A Steam update can take the icon away; an undefined component would break Millennium's plugin list.
        icon: IconsModule?.Settings ? <IconsModule.Settings /> : <span />,
        content: <SettingsPanel />,
    };
});
