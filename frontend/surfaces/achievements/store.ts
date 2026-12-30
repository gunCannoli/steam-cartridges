// Surface `achievements` (migration plan M3.5, ADR-0039): the only code that feeds Steam's
// achievement stores for shortcuts. Moved from features/achievements/store.ts.
import { logger } from "../../logger";
import { isShortcutAppId, toUnsigned } from "../../kernel/appid";
import type { AchievementSchemaRecord, AchievementUnlockRecord } from "../../kernel/record";
import type { SurfaceDeps } from "../../kernel/surface";
import type { SteamAppAchievements } from "../../steam/achievement-types";
import { buildAchievementProgress, buildAchievementQueries, buildSteamAchievements, getAchievementsAction, passFullIconUrls, SCHEMA_QUERY_KEYS, withLocalAchievements } from "./core";
import { onPinGivenUp, pinQueryData } from "../../steam/query-client";
import { foundOr, resolveClass, resolveSingleton } from "../../steam/modules";
import { declarePart } from "../../steam/parts";
import { achievementIcon, steamIconUrl } from "../../steam/achievement-icon";
import { greyIconOf, greyStats, whenGreyReady } from "../../steam/grey-icon";
import { progressUnchanged } from "./core";

/** Set by createAchievementsSurface (plan § 7.0 D6); open defaults until then. */
export const deps: SurfaceDeps & { log?: (message: string) => void } = { isEnabled: () => true, reportError: () => {} };

/**
 * Fail-open (plan § 7.0 D6): wrap an installed hook so a switched-off surface, a throw or a
 * rejected promise falls back to Steam's original method.
 */
function failOpen(target: any, name: string, original: (...args: any[]) => any): void {
    const hook = target[name];
    target[name] = function (this: any, ...args: any[]) {
        if (!deps.isEnabled("achievements")) return original.apply(this, args);
        try {
            const result = hook.apply(this, args);
            if (result && typeof result.then === "function") {
                return result.catch((err: unknown) => {
                    deps.reportError("achievements", err);
                    return original.apply(this, args);
                });
            }
            return result;
        } catch (err) {
            deps.reportError("achievements", err);
            return original.apply(this, args);
        }
    };
}

const achievementsMap = new Map<number, SteamAppAchievements>();
const schemasMap = new Map<number, AchievementSchemaRecord>();
const unlocksMap = new Map<number, Record<string, AchievementUnlockRecord>>();

let storeHooked = false;
let fullStoreHooked = false;

interface AchievementsFullStore {
    m_mapMyAchievements: Map<number, any>;
    m_mapGlobalAchievements: Map<number, any>;
    m_mapPlayerAchievements: Map<string, any>;
    m_mapInflightMyAchievementsRequests?: Map<number, boolean>;
    m_mapInflightAchievementsRequests?: Map<string, boolean>;
    GetMyAchievements: (appid: number) => any;
    GetGlobalAchievements: (appid: number) => any;
    GetPlayerAchievements: (appid: number, accountid: any) => any;
    LoadMyAchievements: (appid: number) => Promise<void>;
    LoadFriendAchievements?: (appid: number, accountid: any) => Promise<void>;
}

let cachedFullStore: AchievementsFullStore | undefined;

const FULL_STORE_METHODS = ["GetMyAchievements", "GetGlobalAchievements", "LoadMyAchievements"];

/** The store's prototype, which carries every hook. A Vite build exports the class but not the store: the hooks then learn the store
 *  from `this`, on the first question Steam asks it (nothing is fed before: nothing reads it before). */
function fullStoreProto(): any {
    if (cachedFullStore) return Object.getPrototypeOf(cachedFullStore);
    const cls = resolveClass<{ prototype: object }>("AchievementsFullStore", FULL_STORE_METHODS);
    if (cls) return cls.prototype;
    cachedFullStore = resolveSingleton<AchievementsFullStore>("AchievementsFullStore instance", FULL_STORE_METHODS);
    return cachedFullStore && Object.getPrototypeOf(cachedFullStore);
}

function noteFullStore(self: unknown): void {
    // MobX wraps the map: asked for its method, not its class.
    if (!cachedFullStore && typeof (self as AchievementsFullStore | undefined)?.m_mapMyAchievements?.set === "function") cachedFullStore = self as AchievementsFullStore;
}

declarePart("achievements-store", "Achievements pages", () => foundOr(fullStoreProto(), "AchievementsFullStore"));

/**
 * Feeds Steam's full achievements singleton store (module 32179 / p6)
 * so that full-page views (Big Picture Mode and desktop individual views)
 * render native achievements instead of "Failed to load achievement data".
 */
export function feedAchievementsFullStore(
    shortcutAppId: number,
    achievements: SteamAppAchievements,
): void {
    const store = cachedFullStore;
    if (!store) return;

    const achieved: Record<string, any> = {};
    const unachieved: Record<string, any> = {};
    const globalPcts: Record<string, number> = {};

    for (const a of achievements.vecAchieved) {
        achieved[a.strID] = {
            strID: a.strID,
            strName: a.strName,
            strDescription: a.strDescription,
            strImage: a.strImage,
            bAchieved: true,
            bHidden: a.bHidden === true,
            rtUnlocked: a.rtUnlocked,
            flAchieved: a.flAchieved ?? 0,
            flCurrentProgress: 0,
        };
        globalPcts[a.strID] = a.flAchieved ?? 0;
    }

    for (const a of achievements.vecUnachieved) {
        unachieved[a.strID] = {
            strID: a.strID,
            strName: a.strName,
            strDescription: a.strDescription,
            strImage: a.strImage,
            bAchieved: false,
            bHidden: false,
            rtUnlocked: 0,
            flAchieved: a.flAchieved ?? 0,
            flCurrentProgress: 0,
        };
        globalPcts[a.strID] = a.flAchieved ?? 0;
    }

    // Locked secret achievements: Steam's own `hidden` map (bHidden true), never in `unachieved`.
    const hidden: Record<string, any> = {};
    for (const a of achievements.vecHidden ?? []) {
        hidden[a.strID] = {
            strID: a.strID,
            strName: a.strName,
            strDescription: a.strDescription,
            strImage: a.strImage,
            bAchieved: false,
            bHidden: true,
            rtUnlocked: 0,
            flAchieved: a.flAchieved ?? 0,
            flCurrentProgress: 0,
        };
        globalPcts[a.strID] = a.flAchieved ?? 0;
    }

    store.m_mapMyAchievements.set(shortcutAppId, {
        data: {
            achieved,
            unachieved,
            hidden,
        },
    });

    store.m_mapGlobalAchievements.set(shortcutAppId, {
        data: globalPcts,
    });
}

/**
 * Monkey-patches AchievementsFullStore methods so that full-screen views
 * never send failing GetMyAchievementsForApp requests to Steam for shortcuts.
 */
export function ensureAchievementsFullStoreHooked(): boolean {
    if (fullStoreHooked) return true;

    const proto = fullStoreProto();
    if (!proto) return false;

    const origLoadMy = proto.LoadMyAchievements;
    if (typeof origLoadMy === "function") {
        proto.LoadMyAchievements = async function (appId: number) {
            noteFullStore(this);
            const rawId = appId >>> 0;
            if (isShortcutAppId(rawId)) {
                const local = achievementsMap.get(rawId) || achievementsMap.get(appId);
                if (local) {
                    feedAchievementsFullStore(rawId, local);
                    this.m_mapInflightMyAchievementsRequests?.delete(appId);
                    this.m_mapInflightMyAchievementsRequests?.delete(rawId);
                    return;
                }
            }
            return origLoadMy.call(this, appId);
        };
    }

    const origGetMy = proto.GetMyAchievements;
    if (typeof origGetMy === "function") {
        proto.GetMyAchievements = function (appId: number) {
            noteFullStore(this);
            const rawId = appId >>> 0;
            if (isShortcutAppId(rawId)) {
                const local = achievementsMap.get(rawId) || achievementsMap.get(appId);
                if (local && !this.m_mapMyAchievements.has(rawId) && !this.m_mapMyAchievements.has(appId)) {
                    feedAchievementsFullStore(rawId, local);
                }
            }
            return origGetMy.call(this, appId);
        };
    }

    const origGetGlobal = proto.GetGlobalAchievements;
    if (typeof origGetGlobal === "function") {
        proto.GetGlobalAchievements = function (appId: number) {
            noteFullStore(this);
            const rawId = appId >>> 0;
            if (isShortcutAppId(rawId)) {
                const local = achievementsMap.get(rawId) || achievementsMap.get(appId);
                if (local && !this.m_mapGlobalAchievements.has(rawId) && !this.m_mapGlobalAchievements.has(appId)) {
                    feedAchievementsFullStore(rawId, local);
                }
            }
            return origGetGlobal.call(this, appId);
        };
    }

    const origGetPlayer = proto.GetPlayerAchievements;
    if (typeof origGetPlayer === "function") {
        proto.GetPlayerAchievements = function (appId: number, accountId: any) {
            const rawId = appId >>> 0;
            if (isShortcutAppId(rawId)) {
                const local = achievementsMap.get(rawId) || achievementsMap.get(appId);
                if (local) {
                    const achieved: Record<string, any> = {};
                    const unachieved: Record<string, any> = {};
                    const hidden: Record<string, any> = {};
                    for (const a of local.vecAchieved) achieved[a.strID] = a;
                    for (const a of local.vecUnachieved) unachieved[a.strID] = a;
                    for (const a of local.vecHidden ?? []) hidden[a.strID] = a;
                    return { data: { achieved, unachieved, hidden } };
                }
            }
            return origGetPlayer.call(this, appId, accountId);
        };
    }

    const origLoadFriend = proto.LoadFriendAchievements;
    if (typeof origLoadFriend === "function") {
        proto.LoadFriendAchievements = async function (appId: number, accountId: any) {
            const rawId = appId >>> 0;
            if (isShortcutAppId(rawId)) {
                const key1 = `${appId}_${accountId}`;
                const key2 = `${rawId}_${accountId}`;
                this.m_mapInflightAchievementsRequests?.delete(key1);
                this.m_mapInflightAchievementsRequests?.delete(key2);
                return;
            }
            return origLoadFriend.call(this, appId, accountId);
        };
    }

    if (typeof origLoadMy === "function") failOpen(proto, "LoadMyAchievements", origLoadMy);
    if (typeof origGetMy === "function") failOpen(proto, "GetMyAchievements", origGetMy);
    if (typeof origGetGlobal === "function") failOpen(proto, "GetGlobalAchievements", origGetGlobal);
    if (typeof origGetPlayer === "function") failOpen(proto, "GetPlayerAchievements", origGetPlayer);
    if (typeof origLoadFriend === "function") failOpen(proto, "LoadFriendAchievements", origLoadFriend);

    fullStoreHooked = true;
    logger.info("Successfully hooked AchievementsFullStore for non-Steam individual achievements page.");
    return true;
}

/**
 * Monkey-patches AppDetailsStore.GetAchievements to serve mirrored non-Steam achievements.
 */
export function ensureAchievementsStoreHooked(): boolean {
    ensureAchievementsFullStoreHooked();

    if (storeHooked) return true;

    const store = (window as any).appDetailsStore;
    if (!store || typeof store.GetAchievements !== "function") {
        return false;
    }

    const origGetAchievements = store.GetAchievements.bind(store);
    store.GetAchievements = function (appId: number) {
        const rawId = appId >>> 0;
        const shortcut = isShortcutAppId(rawId);
        const local = shortcut ? achievementsMap.get(rawId) || achievementsMap.get(appId) : undefined;
        // K19: Steam's original throws for a shortcut with null `details`; see getAchievementsAction.
        const action = getAchievementsAction({
            isShortcut: shortcut,
            hasLocal: !!local,
            hasDetails: !!store.GetAppData?.(appId)?.details,
        });
        if (action === "local") return local;
        if (action === "undefined") return undefined;
        return origGetAchievements(appId);
    };

    failOpen(store, "GetAchievements", origGetAchievements);

    // Steam's in-game overlay (both Big Picture menu/panel and Desktop toolbar disabled check) reads
    // `useAppDetails(appid)` -> `appDetailsStore.GetAppDetails(appid)?.achievements?.nTotal`.
    // `AppDetailsChanged` (non-writable @bind on the instance) resets `details.achievements.nTotal` to 0
    // whenever Steam delivers fresh details for a shortcut. Wrapping `GetAppDetails` on the prototype
    // surfaces our achievements without fabricating null `details` (guardrail 8) or mutating during reads.
    const proto = Object.getPrototypeOf(store);
    const origGetAppDetails = proto?.GetAppDetails;
    if (typeof origGetAppDetails === "function") {
        proto.GetAppDetails = function (this: any, appId: number) {
            let details = origGetAppDetails.call(this, appId);
            const rawId = appId >>> 0;
            if (!isShortcutAppId(rawId)) return details;
            if (!details) {
                const altId = rawId !== appId ? rawId : (appId | 0);
                details = this.m_mapAppData?.get?.(altId)?.details ?? null;
            }
            if (!details) return details;
            const local = achievementsMap.get(rawId) || achievementsMap.get(appId);
            // Touch MobX observable `details.achievements` inside the observer read so a later
            // write in `setShortcutAchievements` re-triggers `useAppDetails(appid)` reactively.
            void details.achievements;
            return withLocalAchievements(details, local);
        };
        failOpen(proto, "GetAppDetails", origGetAppDetails);
        logger.info("Successfully hooked appDetailsStore.GetAppDetails for overlay/app-details achievements.");
    }

    storeHooked = true;
    logger.info("Successfully hooked appDetailsStore.GetAchievements for non-Steam games.");
    return true;
}

/**
 * Steam's progress cache (`appAchievementProgressCache.m_achievementProgress.mapCache`). Steam 1794424036 discards it when its
 * file version changes and builds a new one only on the first game whose progress something asks for, so for a while (a
 * whole session, seen 2026-11-12) there is no map to write to. Entries wait here and go in once Steam has built it.
 */
const pendingProgress = new Map<number, [number, SteamAppAchievements]>();
let progressTimer: ReturnType<typeof setTimeout> | undefined;
let progressWaitNoted = false;

function progressMap(): Map<number, unknown> | undefined {
    const m = (window as any).appAchievementProgressCache?.m_achievementProgress?.mapCache;
    return m && typeof m.set === "function" ? m : undefined;
}

let progressWritten = 0;
let progressSkipped = 0;

function writeProgress(rawId: number, signedId: number, achievements: SteamAppAchievements): void {
    const cache = progressMap();
    if (!cache) {
        pendingProgress.set(rawId, [signedId, achievements]);
        if (!progressWaitNoted) {
            progressWaitNoted = true;
            logger.info("Steam's achievement progress cache is not built yet; shortcut progress waits for it.");
        }
        if (!progressTimer) {
            const retry = () => {
                progressTimer = undefined;
                if (!progressMap()) {
                    progressTimer = setTimeout(retry, 10_000);
                    return;
                }
                const waiting = [...pendingProgress.entries()];
                pendingProgress.clear();
                for (const [raw, [signed, a]] of waiting) writeProgress(raw, signed, a);
                logger.info(`Steam built its achievement progress cache: ${waiting.length} shortcut entr${waiting.length === 1 ? "y" : "ies"} written.`);
            };
            progressTimer = setTimeout(retry, 10_000);
        }
        return;
    }
    const now = Math.floor(Date.now() / 1000);
    // 0.7.6: an entry that says the same as the one Steam holds is not written again. Each write dirties Steam's cache, and
    // Steam saves the whole map back to achievement_progress.json; a rebuild loop rewrote it every second (8thhood, 0.7.4).
    // It is still written when Steam would ask its server (cache_time older than the game's last play, ADR-0045).
    const lastPlayed = Number((window as any).appStore?.GetAppOverviewByAppID?.(rawId)?.rt_last_time_played) || 0;
    if (progressUnchanged(cache.get(rawId), achievements, lastPlayed) && progressUnchanged(cache.get(signedId), achievements, lastPlayed)) {
        progressSkipped++;
        return;
    }
    progressWritten++;
    const unsignedEntry = buildAchievementProgress(achievements, rawId, now);
    const signedEntry = buildAchievementProgress(achievements, signedId, now);
    if (unsignedEntry && signedEntry) {
        cache.set(rawId, unsignedEntry);
        cache.set(signedId, signedEntry);
    }
}

let querySeedState: string | undefined;
// The query pins' loop brake reports here (a [render] warn line; the steamid in a key is masked).
onPinGivenUp((key) =>
    logger.warn(`query ${key.replace(/\d{15,}/g, "<steamid>")}: Steam kept replacing our data, stopped re-pinning it (loop brake)`),
);
/** Shortcuts waiting for the signed-in user (the start-up preload runs before login): pinned once a steamid exists. */
const pendingQueries = new Map<number, [number, SteamAppAchievements]>();
let pendingTimer: ReturnType<typeof setTimeout> | undefined;

/** The signed-in user's 64-bit id as Steam's achievement queries key it, once logged in. */
function currentSteamId(): string | undefined {
    try {
        const id = (window as any).friendStore?.currentUserSteamID?.ConvertTo64BitString?.();
        return typeof id === "string" && id !== "0" && id !== "" ? id : undefined;
    } catch {
        return undefined;
    }
}

/** Write a shortcut's achievements into Steam's achievement queries, for the unsigned and the signed appid. */
function pinAchievementQueries(rawId: number, signedId: number, achievements: SteamAppAchievements): void {
    const steamid = currentSteamId();
    let clients = 0;
    if (!steamid) {
        pendingQueries.set(rawId, [signedId, achievements]);
        // Retry until login (every 2 s, at most 5 minutes), then pin every waiting shortcut at once.
        if (!pendingTimer) {
            let tries = 0;
            const retry = () => {
                pendingTimer = undefined;
                if (!currentSteamId()) {
                    if (++tries < 150) pendingTimer = setTimeout(retry, 2000);
                    return;
                }
                const waiting = [...pendingQueries.entries()];
                pendingQueries.clear();
                for (const [raw, [signed, a]] of waiting) pinAchievementQueries(raw, signed, a);
            };
            pendingTimer = setTimeout(retry, 2000);
        }
    } else {
        for (const id of rawId === signedId ? [rawId] : [rawId, signedId]) {
            const q = buildAchievementQueries(id, steamid, achievements);
            for (const key of SCHEMA_QUERY_KEYS) clients = pinQueryData(["achievements", id, key], q.schema, ["achievements", id]);
            pinQueryData(["achievements", id, "globalpercentages"], q.percentages);
            pinQueryData(["achievements", id, "user_achievements", steamid], q.user);
        }
    }
    // Once per change of state (guardrail 17.2): a Steam build that moves the queries or the client shows up in the log.
    if (!steamid) return; // waiting for login: not a state worth a line
    const state = clients === 0 ? "no-client" : "ok";
    if (state !== querySeedState) {
        querySeedState = state;
        if (state === "ok") logger.info(`Achievement queries seeded in ${clients} Steam query client(s).`);
        else logger.warn("achievement queries not seeded (no Steam query client found): the app page's Achievements section stays hidden for shortcuts");
    }
}

/**
 * Updates achievements state for a shortcut and synchronizes with Steam's internal caches.
 */
export function setShortcutAchievements(
    shortcutAppId: number,
    achievements: SteamAppAchievements,
): void {
    const rawId = shortcutAppId >>> 0;
    const signedId = shortcutAppId | 0;
    achievementsMap.set(rawId, achievements);

    // Synchronize full individual achievements store (Big Picture and desktop)
    try {
        feedAchievementsFullStore(rawId, achievements);
    } catch (e) {
        logger.warn("Could not feed AchievementsFullStore:", e);
    }

    // Steam's progress cache (Big Picture play bar; what other plugins read for any game), one entry in Steam's
    // own shape per key. cache_time = now: Steam's GetAchievementProgress asks its server again for an entry
    // older than the game's rt_last_time_played (ADR-0045).
    try {
        writeProgress(rawId, signedId, achievements);
    } catch (e) {
        logger.warn("Could not update Big Picture achievement progress cache:", e);
    }

    // Synchronize appDetailsStore appData.details.achievements for MobX reactivity, only where Steam
    // created `details` itself: guardrail 8 (never create or overwrite appData.details; M10 fix).
    // m_mapAppData.get, not GetAppData: GetAppData creates an entry for an id it does not know (verified live
    // 2026-09-30), and the start-up preload renders every shortcut with stored achievements (ADR-0045).
    try {
        const appDataMap = (window as any).appDetailsStore?.m_mapAppData;
        if (appDataMap && typeof appDataMap.get === "function") {
            for (const id of [rawId, signedId, shortcutAppId]) {
                const appData = appDataMap.get(id);
                if (appData?.details) appData.details.achievements = achievements;
            }
        }
    } catch (e) {
        logger.warn("Could not update appDetailsStore appData:", e);
    }

    // Steam 1794424036 (stable 2026-11): the app page's Achievements section (desktop and Big Picture) reads React Query
    // (`["achievements", appid, "schema" | "globalpercentages" | "user_achievements", steamid]`), not the stores above, and
    // hides itself with nothing achievable. Pin ours there (query-client.ts keeps it against Steam's own empty answers).
    try {
        pinAchievementQueries(rawId, signedId, achievements);
    } catch (e) {
        logger.warn("Could not seed Steam's achievement queries:", e);
    }

}

/** Per shortcut and achievement: the last grey picture a locked achievement showed (see updateShortcutState). */
const lockedShown = new Map<number, Map<string, string>>();
/** The last state given per shortcut: the list is built again when a grey picture becomes ready. */
const lastState = new Map<number, { nativeAppId: number; schema: AchievementSchemaRecord | undefined; unlocks: Record<string, AchievementUnlockRecord>; disabledGroups?: readonly number[] }>();
/** Which shortcuts wait for which grey picture: a ready picture rebuilds only those (0.7.6; it used to rebuild every game). */
const waitingOn = new Map<string, Set<number>>();
let gamesRebuilt = 0;
const rebuild = (urls: Set<string>) => {
    const ids = new Set<number>();
    for (const url of urls) {
        for (const id of waitingOn.get(url) ?? []) ids.add(id);
        waitingOn.delete(url);
    }
    for (const id of ids) {
        const st = lastState.get(id);
        if (!st) continue;
        gamesRebuilt++;
        updateShortcutState(id, st.nativeAppId, st.schema, st.unlocks, st.disabledGroups);
    }
    greySensor();
};
whenGreyReady(rebuild);

/**
 * The `[grey]` line (guardrail: new background work ships with its sensor): what the grey pictures and the progress cache
 * cost, counts only. At most one line a minute, and only when a count moved, so a loop shows up as a run of lines.
 */
let greyLine = "";
let greyAt = 0;
function greySensor(force = false): void {
    const now = Date.now();
    if (!force && now - greyAt < 60_000) return;
    const g = greyStats;
    const line =
        `made=${g.made} failed=${g.failed} fetched=${g.fetched} skipped-remote=${g.skippedRemote} skipped-budget=${g.skippedBudget} ` +
        `rebuilds=${g.rebuilds} games-rebuilt=${gamesRebuilt} progress-written=${progressWritten} progress-unchanged=${progressSkipped}`;
    if (line === greyLine) return;
    greyLine = line;
    greyAt = now;
    try {
        deps.log?.(line);
    } catch {
        /* a sensor never breaks a caller */
    }
}
let sensorStarted = false;
/** The first `[grey]` line once start-up settled, whether or not a picture was made. From the surface's install, not at import. */
export function startGreySensor(): void {
    if (sensorStarted) return;
    sensorStarted = true;
    setTimeout(() => greySensor(true), 90_000);
}

/**
 * Updates full state from backend schema & unlocks.
 */
export function updateShortcutState(
    shortcutAppId: number,
    nativeAppId: number,
    schema: AchievementSchemaRecord | undefined,
    unlocks: Record<string, AchievementUnlockRecord> = {},
    disabledGroups?: readonly number[],
): SteamAppAchievements | null {
    const rawId = shortcutAppId >>> 0;
    if (schema) {
        if (nativeAppId > 0) {
            schemasMap.set(nativeAppId, schema);
        }
        schemasMap.set(rawId, schema);
    }
    unlocksMap.set(rawId, unlocks);

    const iconOwner = Number(schema?.native_appid) > 0 ? Number(schema?.native_appid) : nativeAppId;
    const shown = lockedShown.get(rawId) ?? new Map<string, string>();
    lockedShown.set(rawId, shown);
    const built = buildSteamAchievements(schema, unlocks, (icon, needsGrey, id) => {
        const url = steamIconUrl(icon, iconOwner);
        // A locked achievement with no grey picture of its own: Steam draws it grey, so a colour one is greyed here.
        if (!(needsGrey && url)) {
            const own = achievementIcon(url, rawId);
            if (id) shown.set(id, own); // a locked picture that is grey in itself (its source's own)
            return own;
        }
        const grey = greyIconOf(url);
        if (!grey) {
            let ids = waitingOn.get(url);
            if (!ids) waitingOn.set(url, (ids = new Set()));
            ids.add(rawId);
            // Until the grey one is made, keep the grey picture this achievement showed last (RetroAchievements' own lock
            // picture before its badge became a file): showing the colour one for a second was a grey, colour, grey flicker.
            const before = id ? shown.get(id) : undefined;
            if (before) return before;
            return achievementIcon(url, rawId);
        }
        const made = achievementIcon(grey, rawId);
        if (id) shown.set(id, made);
        return made;
    }, disabledGroups);
    lastState.set(rawId, { nativeAppId, schema, unlocks, disabledGroups });
    if (built) {
        setShortcutAchievements(rawId, built);
    } else if (achievementsMap.has(rawId)) {
        // Every set was disabled by the user: publish an empty achievements object so Steam hides the section immediately.
        setShortcutAchievements(rawId, {
            nTotal: 0,
            nAchieved: 0,
            vecHighlight: [],
            vecAchieved: [],
            vecUnachieved: [],
            vecAchievedHidden: [],
            vecHidden: [],
        });
    }
    return built;
}

/** Our three maps hold one key per app: the unsigned appid (kernel/appid.ts, M10). */
const key = (appid: unknown): number => toUnsigned(appid) ?? -1;

export function getLocalAchievements(shortcutAppId: number): SteamAppAchievements | undefined {
    return achievementsMap.get(key(shortcutAppId));
}

export function getLocalSchema(nativeAppId: number): AchievementSchemaRecord | undefined {
    return schemasMap.get(key(nativeAppId));
}

export function getLocalUnlocks(shortcutAppId: number): Record<string, AchievementUnlockRecord> | undefined {
    return unlocksMap.get(key(shortcutAppId));
}

/**
 * Beta 1796257707 draws achievement icons through `window.urlStore.BuildCachedAchievementIconURL`; ours are full addresses
 * (passFullIconUrls). Stable has no such method: nothing is wrapped and nothing is logged. One line when wrapped (sensor).
 */
export function passIconUrlsThroughSteam(): void {
    try {
        if (passFullIconUrls((window as any).urlStore)) logger.info("[achievements] urlStore.BuildCachedAchievementIconURL wrapped: full icon addresses pass through");
    } catch (e) {
        logger.warn("[achievements] could not wrap urlStore.BuildCachedAchievementIconURL:", e);
    }
}
