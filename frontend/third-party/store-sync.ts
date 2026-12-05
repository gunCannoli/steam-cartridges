// Auto-add (ADR-0056 decision 6, moved here from steam-cartridges by ADR-0067). With the general "Auto add games" toggle on,
// every installed game of every store with no shortcut yet gets one, in a collection named after the store, so routing rules
// can treat the store's games together (ADR-0036). ADR-0118 (0.3.0): installed games only, always. Owned games that are not
// installed are never read from an account or added, and a shortcut this plugin made whose game was uninstalled is removed
// (only one it made: auto_added `made`). The shortcuts 0.2.x added greyed out are taken out once by heal.ts. ADR-0070: a game
// auto-add added once is never added again (the backend's list, so a deleted shortcut stays deleted; a reinstall counts as
// new), a shortcut carrying the game's name counts as that game, and the live library is checked once more just before
// AddShortcut. The settings panel adds a game by hand (`addGame`). The Xbox repair (ADR-0058, ADR-0065) repoints a shortcut
// that runs an older version's exe, or the retired uwp_presenter wrapper, keeping its appid. A slow tick (TICK_MS) notices
// games installed while Steam runs: neither store tells Steam.
//
// Steam's calls (verified live 2026-10-02, plan § 4.8): SteamClient.Apps.AddShortcut(name, exe, startDir, launchOptions)
// resolves to the new appid but ignores the name and the launch options, so both are set right after with
// SetShortcutName and SetShortcutLaunchOptions (the appid stays). SetShortcutExe / SetShortcutStartDir keep the appid
// too (2026-10-03). Collections: Steam's collectionStore (NewUnsavedCollection, Save, AsDragDropCollection().AddApps),
// read only once its storage map exists and the user's collections loaded (guardrail 13); fail-open.
import { toShortcutId, toUnsigned } from "../kernel/appid";
import { backend as coreBackend } from "../ports/backend";
import { libraryChanged } from "../settings/library-events";
import { backend, type HealCandidate, type InstalledStoreGame } from "./backend";
import { logger } from "./logger";
import { pushGame } from "./push";
import { pushLinked } from "./live-unlocks";
import { removeGuarded, runHeal } from "./heal";
import { legacyCollectionName, pickCollection } from "./collection-pick";
import { looseTitle, normTitle, sameGame } from "./titles";

export { looseTitle, normTitle, sameGame };
import { autoAddStores, carryStoreSignIns, seedStoreSources, setSetting, setting, storesOn } from "./settings/current";
import { MORE_STORES, MORE_STORE_IDS } from "./settings/defaults";

export const STORE_COLLECTIONS = { epic: "Epic Games", xbox: "Xbox", rockstar: "Rockstar Games", ...MORE_STORES } as const;
/** ADR-0117: the stores whose data a user's own shortcut can get once linked (backend shortcut_links.KINDS). */
const LINKABLE = new Set<string>(["xbox", "epic", "gog", "ubisoft", "ea", "battlenet"]);
const ALL_KINDS = Object.keys(STORE_COLLECTIONS) as (keyof typeof STORE_COLLECTIONS)[];
type Kind = keyof typeof STORE_COLLECTIONS;

const TICK_MS = 60_000;
/** Guardrail 26: the longest wait between two looks when nothing changes. */
export const MAX_TICK_MS = 10 * 60_000;
const SLOW_SCAN_MS = 5_000;
let wait = TICK_MS;
let lastRemoved = 0;
/** The wait before the next look (pure over the current one): back to TICK_MS on a change, else double, capped. */
export function nextTickMs(changed: boolean, current = wait): number {
    return changed ? TICK_MS : Math.min(MAX_TICK_MS, Math.max(TICK_MS, current * 2));
}
/** A settings change or a user action: the next look comes at the normal pace again. */
export function resetTick(): void {
    wait = TICK_MS;
}
const COLLECTION_TRIES = 8;

/** Games requested this session: a game whose add/remove failed is not asked again until the next start. */
const requested = new Set<string>();
/** Repairs requested this session (appid -> exe). */
const repaired = new Map<number, string>();
let running: Promise<number> | undefined;
let ranOnce = false;
let added: ((appid: number, kind: Kind) => void) | undefined;

const steamApps = (): any => (window as any).SteamClient?.Apps;

function collectionStoreReady(store: any): boolean {
    const m = store?.m_mapCollectionsFromStorage;
    if (!m || typeof m.values !== "function") return false;
    try {
        return Array.isArray(store.userCollections) && store.userCollections.length > 0;
    } catch {
        return false;
    }
}

/**
 * ADR-0128: the games of a legacy "<store> (Third Party)" collection move into the store-named one (found, or created), then the
 * legacy collection is deleted when it is empty. Never throws; undefined leaves the legacy collection in use.
 */
/** A Steam call that may never answer must not stall the sync: it gives up after ms (and says so in the log through the caller). */
function within<T>(p: Promise<T> | T, ms = 8000): Promise<T> {
    return Promise.race([Promise.resolve(p), new Promise<T>((_, rej) => setTimeout(() => rej(new Error("no answer in time")), ms))]);
}

async function migrateLegacyCollection(store: any, legacy: any, name: string): Promise<{ collection: any; created: boolean; moved: number } | undefined> {
    try {
        const list = () => (Array.isArray(store.userCollections) ? store.userCollections : []) as any[];
        let plain = list().find((c) => c?.displayName === name && c.bIsDynamic !== true && c.id !== legacy.id);
        let created = false;
        if (!plain && typeof store.NewUnsavedCollection === "function") {
            plain = store.NewUnsavedCollection(name, undefined, []);
            await within(plain?.Save?.());
            created = true;
            if (!plain?.id) plain = list().find((c) => c?.displayName === name && c.bIsDynamic !== true);
        }
        const apps: any[] = Array.isArray(legacy.allApps) ? [...legacy.allApps] : [];
        const to = plain?.AsDragDropCollection?.();
        const from = legacy.AsDragDropCollection?.();
        if (!plain?.id || typeof to?.AddApps !== "function" || typeof from?.RemoveApps !== "function") {
            logger.note(`[sync] collection migrate store-name=${name} ok=false (plain collection=${Boolean(plain?.id)}, add=${typeof to?.AddApps}, remove=${typeof from?.RemoveApps})`);
            return undefined;
        }
        if (apps.length) {
            to.AddApps(apps);
            from.RemoveApps(apps);
        }
        let deleted = false;
        if (typeof legacy.Delete === "function") {
            await within(legacy.Delete());
            deleted = true;
        }
        logger.note(`[sync] collection migrate store-name=${name} ok=true moved=${apps.length} created-plain=${created} legacy-deleted=${deleted}`);
        return { collection: plain, created, moved: apps.length };
    } catch (e) {
        logger.note(`[sync] collection migrate store-name=${name} ok=false (${String((e as Error)?.message ?? e).slice(0, 80)})`);
        return undefined;
    }
}

async function addToCollection(appid: number, kind: Kind): Promise<boolean> {
    const store = (window as any).collectionStore;
    const name = STORE_COLLECTIONS[kind];
    if (!name || !collectionStoreReady(store)) return false;
    const overview = (window as any).appStore?.GetAppOverviewByAppID?.(appid);
    if (!overview) return false;
    const all: any[] = Array.isArray(store.userCollections) ? store.userCollections : [];
    const own = { ...(setting("ownCollections") ?? {}) } as Record<string, string>;
    const picked = pickCollection(all, name, own[kind]);
    let collection = picked.collection;
    let created = false;
    let how: string = picked.how;
    if (collection && collection.displayName === legacyCollectionName(name)) {
        // ADR-0128: a "<store> (Third Party)" collection of an earlier version moves into the plain-named one, once
        const plain = await migrateLegacyCollection(store, collection, name);
        if (plain) {
            collection = plain.collection;
            created = plain.created;
            how = `${plain.created ? "created" : "existing"}+migrated-${plain.moved}-from-legacy`;
        }
    }
    if (!collection) {
        if (typeof store.NewUnsavedCollection === "function") {
            collection = store.NewUnsavedCollection(name, undefined, []);
            await within(collection?.Save?.()).catch((e) => logger.note(`[sync] collection save store=${kind} ok=false (${String(e?.message ?? e).slice(0, 60)})`));
            created = true;
            if (!collection?.id) collection = (Array.isArray(store.userCollections) ? store.userCollections : []).find((c: any) => c?.displayName === name && c.bIsDynamic !== true);
        }
    }
    if (collection?.id && own[kind] !== String(collection.id)) {
        own[kind] = String(collection.id);
        await setSetting("ownCollections", own).catch(() => undefined);
    }
    const target = collection?.AsDragDropCollection?.();
    const ok = typeof target?.AddApps === "function";
    if (ok) target.AddApps([overview]);
    logger.note(`[sync] collection store=${kind} filed=${ok} how=${created && how === picked.how ? "created" : how} recorded=${Boolean(own[kind])}${ok ? "" : " (no usable collection: the store's games stay out of it)"}`);
    return ok;
}

async function overviewReady(appid: number, tries = 20): Promise<boolean> {
    for (let i = 0; i < tries; i++) {
        if ((window as any).appStore?.GetAppOverviewByAppID?.(appid)) return true;
        await new Promise((r) => setTimeout(r, 250));
    }
    return false;
}

/** A game of the player's own Steam library (not a shortcut) with this title, or undefined. */
function steamGameNamed(title: string): number | undefined {
    if (!normTitle(title)) return undefined;
    const all = ((window as any).appStore?.allApps ?? []) as { appid: number; app_type?: number; display_name?: string }[];
    return all.find((a) => a && a.app_type === 1 && a.appid > 0 && toShortcutId(a.appid) === undefined && sameGame(title, a.display_name))?.appid;
}

/** A shortcut in the live library with this title (one added since the backend last looked), or undefined. */
function liveShortcutNamed(title: string): number | undefined {
    if (!normTitle(title)) return undefined;
    const all = ((window as any).appStore?.allApps ?? []) as { appid: number; app_type?: number; display_name?: string }[];
    return all.find((a) => a?.app_type === 1073741824 && sameGame(title, a.display_name))?.appid;
}

/** Why the runs skipped games (counts only; one log line when they change). */
const skips: Record<string, number> = {};
let skipsLogged = "";
function skip(reason: string): void {
    skips[reason] = (skips[reason] ?? 0) + 1;
}

/**
 * ADR-0117: the user already has their own shortcut for this store game (it carries the game's name, or starts it through
 * a launch link such as ms-xbl-). No second shortcut: theirs is linked to the game and gets its achievements, Game Info and
 * artwork. Its name, target, collection and install state are never changed. Once per shortcut per session.
 */
async function enhanceOwn(kind: Kind, game: InstalledStoreGame, by: string): Promise<boolean> {
    const appid = toUnsigned(game.inLibrary) ?? 0;
    const id = `link:${kind}:${appid}`;
    if (!appid || requested.has(id)) return false;
    requested.add(id);
    if (!LINKABLE.has(kind)) {
        skip(`user-shortcut-${kind}-nothing-to-add`);
        return false;
    }
    const r = await backend.storeLinkShortcut(appid, kind, String(game.key ?? ""), by).catch(() => undefined);
    logger.note(`[sync] enhanced a user shortcut store=${kind} appid=${appid} by=${by} ok=${r?.ok === true}`);
    if (!r?.ok) return false;
    skip("user-shortcut-enhanced");
    if (kind === "xbox" || kind === "epic") void pushGame(appid);
    else void pushLinked(kind, appid);
    return true;
}

async function addShortcut(kind: Kind, game: InstalledStoreGame & { key?: string; launch?: { exe: string; start_dir: string; launch_options: string } }): Promise<boolean> {
    const apps = steamApps();
    if (typeof apps?.AddShortcut !== "function" || !game.launch) return false;
    const name = game.title;
    // "Skip games already on Steam": an installed store game the player also has on Steam is not added.
    if (setting("skipOnSteam") === true) {
        const onSteam = steamGameNamed(game.title);
        if (onSteam !== undefined) {
            logger.info(`Auto-add: ${kind} game ${game.key} is already on Steam (${onSteam}); nothing added.`);
            skip("installed-on-steam");
            return false;
        }
    }
    const already = liveShortcutNamed(game.title);
    if (already !== undefined) {
        logger.info(`Auto-add: ${kind} game ${game.key} already has a shortcut named "${name}" (${already}); nothing added.`);
        skip("shortcut-with-its-name");
        return false;
    }
    try {
        const appid = await apps.AddShortcut(name, game.launch.exe, game.launch.start_dir, game.launch.launch_options);
        if (typeof appid !== "number") {
            logger.warn(`[sync] add store=${kind} ok=false step=AddShortcut answer=${typeof appid}`);
            return false;
        }
        void backend.storeAutoAdded(kind, String(game.key ?? ""), toUnsigned(appid) ?? 0, name).catch(() => undefined);
        apps.SetShortcutName?.(appid, name);
        apps.SetShortcutLaunchOptions?.(appid, game.launch.launch_options);
        let filed = false;
        if (await overviewReady(appid)) {
            for (let i = 0; i < COLLECTION_TRIES && !filed; i++) {
                try {
                    filed = await addToCollection(appid, kind);
                } catch (err) {
                    logger.warn("Auto-add: collection failed:", err);
                    break;
                }
                if (!filed) await new Promise((r) => setTimeout(r, 1000));
            }
        }
        logger.info(`Auto-add: ${kind} game ${game.key} is shortcut ${appid}${filed ? " (filed)" : " (not filed in a collection)"}.`);
        const uAppid = toUnsigned(appid) ?? 0;
        logger.note(`[sync] add store=${kind} appid=${uAppid} ok=true filed=${filed}`);
        void pushGame(uAppid);
        // Steam writes shortcuts.vdf a moment after AddShortcut: the first push may find no shortcut yet, so ask once more
        setTimeout(() => void pushGame(uAppid), 8000);
        added?.(uAppid, kind);
        return true;
    } catch (err) {
        logger.warn(`[sync] add store=${kind} ok=false step=AddShortcut:`, err);
        return false;
    }
}

/** The settings panel's Add: a shortcut for this game now, whatever auto-add's list says (a deleted one comes back). */
export function addGame(kind: Kind, game: InstalledStoreGame): Promise<boolean> {
    return addShortcut(kind, game);
}

let noStoreLogged = false;

async function runOnce(): Promise<number> {
    // Only the stores added as game sources (ADR-0127); never Epic (ADR-0109).
    const stores = autoAddStores();
    const auto = setting("autoAddInstalled") === true;
    // ADR-0118: installed games only, always (the `installedOnly` setting is no longer read). Uninstalled shortcuts this plugin
    // made are removed; nothing is greyed out and no account's owned games are read.
    const onlyInstalled = true;
    const want: Record<Kind, boolean> = {
        epic: setting("autoAddEpicGames") === true && stores.epic,
        xbox: auto && stores.xbox,
        rockstar: auto && stores.rockstar,
    } as Record<Kind, boolean>;
    for (const id of MORE_STORE_IDS) want[id] = auto && stores[id];
    const moreOn = MORE_STORE_IDS.filter((id) => stores[id]);
    const anyStore = ALL_KINDS.some((k) => stores[k]);
    const noNoise = setting("hideNoise") !== false;
    const enhance = setting("enhanceOwnShortcuts") !== false;
    if (!ALL_KINDS.some((k) => want[k]) && !anyStore) {
        if (!noStoreLogged) {
            noStoreLogged = true;
            logger.note("[sync] auto-add: no store added as a game source yet (Settings › Game sources): nothing added");
        }
        return 0;
    }
    noStoreLogged = false;
    const res = await backend.storeInstalledGames(stores.xbox, stores.epic, stores.rockstar, "launcher", moreOn).catch(() => undefined);
    if (!res) {
        logger.warn("[sync] the installed-games read failed; nothing added or greyed this run");
        return 0;
    }
    let n = 0;
    for (const kind of ALL_KINDS) {
        // enhancing the user's own shortcuts adds no shortcut: it runs for every store that is on, auto-add or not
        if (!stores[kind]) continue;
        for (const game of Array.isArray((res as any)[kind]) ? ((res as any)[kind] as any[]) : []) {
            const id = `add:${kind}:${game.key ?? game.id}`;
            // matched by its name only: the user's own shortcut (ADR-0117: it gets the game's data, nothing is added)
            const userOwn = typeof game.inLibrary === "number" && typeof game.inLibraryAs === "string";
            if (userOwn) {
                if (enhance) await enhanceOwn(kind, game, "name");
                else skip("user-shortcut-left-as-is");
                continue;
            }
            if (!want[kind]) continue;
            if (game.inLibrary) { skip("in-library"); continue; }
            // Added once before: the user may have deleted it on purpose (ADR-0070).
            if (game.autoAdded) { skip("added-before"); continue; }
            if (!game.launch) { skip("no-launch-spec"); continue; }
            if (noNoise && game.noise === true) { skip(`noise${game.noiseWhy ? `-${game.noiseWhy}` : ""}`); continue; }
            if (requested.has(id)) continue;
            requested.add(id);
            if (await addShortcut(kind, game)) n++;
        }
    }
    // ADR-0118: an uninstalled shortcut this plugin made leaves the library through the heal's one guarded path (never
    // played, renamed, a favourite or in a collection of the user's own; backed up first)
    const gone: HealCandidate[] = [];
    for (const kind of ALL_KINDS) {
        if (!stores[kind]) continue;
        for (const u of Array.isArray((res.uninstalled as any)?.[kind]) ? (res.uninstalled as any)[kind] : []) {
            const appid = toUnsigned(u.appid) ?? 0;
            const rid = `rm:${kind}:${appid}`;
            if (!appid || requested.has(rid)) continue;
            requested.add(rid);
            gone.push({ appid, kind, key: String(u.key ?? ""), title: String(u.title ?? ""), recorded_title: u.recorded_title,
                exe: String(u.exe ?? ""), start_dir: String(u.start_dir ?? ""), launch_options: String(u.launch_options ?? "") });
        }
    }
    const removed = await removeGuarded(gone, "sync");
    lastRemoved = removed;
    if (n > 0 || removed > 0 || !ranOnce) {
        logger.note(`[sync] auto-add run: added=${n} removed=${removed} installed-only=${onlyInstalled} stores=${ALL_KINDS.filter((k) => stores[k]).join(",")}`);
    }
    if (n > 0 || removed > 0) {
        libraryChanged();
    }
    const why = Object.keys(skips).sort().map((k) => `${k}=${skips[k]}`).join(" ");
    if (why && why !== skipsLogged) {
        skipsLogged = why;
        logger.note(`[sync] skipped so far this session: ${why}`);
    }
    ranOnce = true;
    return n;
}

/** Add what is missing and remove what this plugin added and was uninstalled; one run at a time. */
export function runSync(): Promise<number> {
    if (!running) {
        running = runOnce().catch((err) => {
            logger.warn("Auto-add failed:", err);
            return 0;
        }).finally(() => (running = undefined));
    }
    return running;
}

/** The Xbox repairs (ADR-0058, ADR-0065). */
export async function runRepairs(): Promise<number> {
    if (!storesOn().xbox) return 0;
    const res = await backend.storeXboxRepairs().catch(() => undefined);
    const apps = steamApps();
    if (typeof apps?.SetShortcutExe !== "function" || typeof apps?.SetShortcutStartDir !== "function") return 0;
    let n = 0;
    for (const r of Array.isArray(res?.repairs) ? res!.repairs : []) {
        if (repaired.get(r.appid) === r.exe) continue;
        repaired.set(r.appid, r.exe);
        try {
            apps.SetShortcutExe(r.appid, r.exe);
            apps.SetShortcutStartDir(r.appid, r.start_dir);
            if (typeof r.launch_options === "string") apps.SetShortcutLaunchOptions?.(r.appid, r.launch_options);
            logger.info(`Xbox shortcut "${(r as any).title ?? r.appid}" (${r.appid}) now runs ${r.exe}.`);
            n++;
        } catch (err) {
            logger.warn(`Xbox shortcut ${r.appid} could not be repointed:`, err);
        }
    }
    return n;
}

/** Offline count of installed third-party store games that `runSync()` will add on Step 4 (no shortcuts created, no network). */
export async function countPendingStoreGames(): Promise<number> {
    if (!setting("autoAddInstalled")) return 0;
    const stores = autoAddStores();
    const res = await backend.storeInstalledGames(stores.xbox, stores.epic, stores.rockstar, setting("rockstarLaunchMode"), stores.more).catch(() => undefined);
    if (!res) return 0;
    const noNoise = setting("hideNoise") !== false;
    const skipSteam = setting("skipOnSteam") !== false;
    let count = 0;
    for (const kind of ALL_KINDS) {
        if (!stores[kind]) continue;
        for (const game of Array.isArray((res as any)[kind]) ? ((res as any)[kind] as any[]) : []) {
            const userOwn = typeof game.inLibrary === "number" && typeof game.inLibraryAs === "string";
            if (userOwn || game.inLibrary || game.autoAdded || !game.launch) continue;
            if (noNoise && game.noise === true) continue;
            if (skipSteam && game.title && steamGameNamed(game.title) !== undefined) continue;
            count++;
        }
    }
    return count;
}

/** ADR-0128, once per start before the first run: every recorded or leftover "<store> (Third Party)" collection moves into the store-named one. */
async function migrateLegacyCollections(): Promise<void> {
    try {
        const store = (window as any).collectionStore;
        if (!collectionStoreReady(store)) return;
        const own = { ...(setting("ownCollections") ?? {}) } as Record<string, string>;
        let changed = false;
        for (const kind of ALL_KINDS) {
            const name = STORE_COLLECTIONS[kind];
            const all: any[] = Array.isArray(store.userCollections) ? store.userCollections : [];
            const legacy = all.find((c) => c?.displayName === legacyCollectionName(name) && c.bIsDynamic !== true);
            if (!legacy) continue;
            const plain = await migrateLegacyCollection(store, legacy, name);
            if (!plain) continue;
            changed = true;
            if (plain.collection?.id) own[kind] = String(plain.collection.id);
        }
        if (changed) await setSetting("ownCollections", own).catch(() => undefined);
    } catch (e) {
        logger.note(`[sync] collection migrate failed (${String((e as Error)?.message ?? e).slice(0, 80)})`);
    }
}

/** Start: a first look once Steam's collections are loaded and onboarding is done, then one every TICK_MS. `onAdded`: a new shortcut. */
export function installStoreSync(onAdded?: (appid: number, kind: Kind) => void): void {
    added = onAdded;
    const start = async () => {
        for (let i = 0; i < 60 && !collectionStoreReady((window as any).collectionStore); i++) {
            await new Promise((r) => setTimeout(r, 1000));
        }
        const setup = await coreBackend.getSetupState().catch(() => undefined);
        await seedStoreSources().catch(() => undefined);
        await carryStoreSignIns().catch(() => undefined);
        if (setup?.onboarded !== false) {
            await migrateLegacyCollections();
            await runHeal(); // ADR-0118: once, before the first run (the 0.2.x greyed-out shortcuts)
            await runSync();
            await runRepairs();
        } else {
            logger.note("[sync] waiting for onboarding before auto-adding store games");
        }
        // Guardrail 26: each look scans every store (the registry's app packages, launcher files): a tick that changed nothing
        // doubles the wait, up to MAX_TICK_MS; one that added or removed a game, or a settings change, starts again at TICK_MS.
        const tick = async () => {
            const st = await coreBackend.getSetupState().catch(() => undefined);
            if (st?.onboarded === false) {
                setTimeout(() => void tick(), wait);
                return;
            }
            const t0 = Date.now();
            const changed = (await runSync()) > 0 || lastRemoved > 0;
            await runRepairs();
            const ms = Date.now() - t0;
            if (ms > SLOW_SCAN_MS) logger.note(`[sync] a store scan took ms=${ms} (next look in ${Math.round(nextTickMs(changed) / 1000)} s)`);
            wait = nextTickMs(changed);
            setTimeout(() => void tick(), wait);
        };
        setTimeout(() => void tick(), wait);
    };
    void start();
}
