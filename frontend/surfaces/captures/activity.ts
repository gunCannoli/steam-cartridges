import { logger } from "../../logger";
import { isShortcutAppId } from "../../kernel/appid";
import type { AchievementSet } from "../../kernel/record";
import { deps } from "./deps";
import { simpleEvent } from "./synthetic-event";
import { canRender, hardenEvent, looksLikeSteamDay, makeDay } from "./activity-shapes";
import { seedShortcutStoreItem } from "../../steam/query-client";
import { achievementDays, type ActivityAchievementDay } from "./achievement-days";
import { achievementIcon } from "../../steam/achievement-icon";
import {
    activityEventBase,
    appActivityStore,
    clipsSince,
    friendStore,
    screenshotsSince,
    screenshotEventClass,
    storeItemCache,
    type AppActivity,
    type AppActivityDay,
    type AppActivityStore,
} from "../../steam/stores";

const ACTIVITY_TIMESTAMPS_KEY = "steam-cartridges:activity-timestamps";

interface AppActivityTimestamps {
    addedToLibrary?: number;
    firstPlayed?: number;
}

function getActivityTimestamps(appid: number): AppActivityTimestamps {
    try {
        const raw = localStorage.getItem(ACTIVITY_TIMESTAMPS_KEY);
        if (raw) {
            const data = JSON.parse(raw);
            return data[appid] || {};
        }
    } catch {
        // ignore
    }
    return {};
}

function saveActivityTimestamps(appid: number, patch: Partial<AppActivityTimestamps>): void {
    try {
        const raw = localStorage.getItem(ACTIVITY_TIMESTAMPS_KEY);
        const data = raw ? JSON.parse(raw) : {};
        data[appid] = { ...data[appid], ...patch };
        localStorage.setItem(ACTIVITY_TIMESTAMPS_KEY, JSON.stringify(data));
    } catch {
        // ignore
    }
}

function getCommunityIconUrl(appid: number, overview: any): string {
    if (overview?.icon_data) {
        const fmt = overview.icon_data_format || "png";
        return overview.icon_data.startsWith("data:")
            ? overview.icon_data
            : `data:image/${fmt};base64,${overview.icon_data}`;
    }
    if (typeof (window as any).SteamClient?.Apps?.RequestIconDataForApp === "function") {
        (window as any).SteamClient.Apps.RequestIconDataForApp(appid);
    }
    return "";
}

/**
 * The Per-Day Activity Feed API.
 *
 * Like the Post-Game Summary, we never hand-roll activity DOM. Steam already has
 * `ActivityFeedContainer`, `AppActivityDay` and `EventHeadline` (module 80478), and renders them in:
 *   - Desktop: via the `activity` section in LeftColumn (surfaces/sections)
 *   - Big Picture: via `ae.W` in the native "ACTIVITY" tab
 *
 * For non-Steam games, Steam hides the section by app type and skips activity
 * queries. Upstream event renderers guard on `StoreItemCache.GetStoreItemWithLegacyVisibilityCheck`,
 * so a lightweight in-memory StoreItem stub (zero network requests) lets Steam's genuine
 * components render a shortcut's feed: its achievements, "Added to library", "Played for the
 * first time" and, for a mapped game, the native app's news and friend events.
 *
 * The screenshots and recordings Steam captured are not published here: the separate
 * `captured-activity` surface adds them to the same feed, for Steam games and shortcuts
 * alike (docs/steam-cartridges/captured-activity.md). Each plugin keeps its own events; this one sets a new
 * entry on change and that plugin merges its captures into it.
 */

/** Apps with fake in-memory StoreItems injected into StoreItemCache. */
const injectedStoreApps = new Set<number>();

/**
 * Shortcut appid -> native appid whose Steam activity (partner events / news,
 * friend events) joins the shortcut's feed (parity plan D). Set by the Steam
 * Store bucket for mapped games only.
 */
const nativeActivitySource = new Map<number, number>();

export function setNativeActivitySource(appid: number, nativeAppid: number | undefined): void {
    if (nativeAppid === undefined) nativeActivitySource.delete(appid);
    else nativeActivitySource.set(appid, nativeAppid);
}

/**
 * Shortcut appid -> its achievements (the record's part, ADR-0056): every unlock with a time becomes Steam's own
 * "achieved" event on its day, whatever the source (emulator saves, trophy files, RetroAchievements, Epic, Xbox).
 */
const achievementSource = new Map<number, AchievementSet>();

export function setAchievementSource(appid: number, set: AchievementSet | undefined): void {
    if (set) achievementSource.set(appid, set);
    else achievementSource.delete(appid);
}

/** Steam's own CAppActivity class, once an entry Steam made has been seen this session. */
let steamActivityClass: (new (appid: number) => AppActivity) | undefined;
/** Steam's own day class (CActivityDay), once a day Steam made has been seen this session (activity-shapes.ts). */
let steamDayClass: (new () => any) | undefined;
/** Remember Steam's day class from any of its days; logs the first sighting. */
function rememberDayClass(days: Iterable<unknown>): void {
    if (steamDayClass) return;
    for (const d of days) {
        if (!looksLikeSteamDay(d)) continue;
        steamDayClass = (d as object).constructor as new () => any;
        deps.report?.("Steam activity day class seen: shortcut feeds use it from now on");
        return;
    }
}
/** The store-item seed's last result, so the log says it once per change (guardrail 17.2). */
let lastSeed: string | undefined;

/** The methods our stand-in (the literal in publishActivity) defines, for the gap sensor. */
const STAND_IN_METHODS = new Set([
    "MergeUserNews",
    "MergeGameActivity",
    "GetNewestActivityTime",
    "GetOldestActivityTime",
    "GetAchievementMapCache",
    "RestoreAchievementMapFromCache",
    "GetUserNewsCache",
    "GetGameActivityCache",
    "GetActivityCache",
    "LoadDetails",
    "SortEvents",
    "BHasEvents",
    "AddUserNewsEvent",
    "AddGameActivityEvent",
    "AddNewsEvents",
    "DeleteEvent",
    "RequestStoreItems",
]);
let standInNoted = false;

/**
 * Remember Steam's class and, the first time, log the methods it has that our stand-in lacks: Steam's store may call any of
 * them on a stand-in entry (MergeLatestActivityFromServer called GetNewestActivityTime on the 2026-11 beta). The line names
 * them before a user meets the TypeError, so the stand-in can be completed from a log.
 */
function rememberActivityClass(cls: new (appid: number) => AppActivity): void {
    if (steamActivityClass === cls) return;
    const first = steamActivityClass === undefined;
    steamActivityClass = cls;
    if (!first) return;
    try {
        const names = new Set<string>();
        for (let p = cls.prototype; p && p !== Object.prototype; p = Object.getPrototypeOf(p)) {
            for (const n of Object.getOwnPropertyNames(p)) {
                if (n === "constructor") continue;
                const d = Object.getOwnPropertyDescriptor(p, n);
                if (d && typeof d.value === "function") names.add(n);
            }
        }
        const lacking = [...names].filter((n) => !STAND_IN_METHODS.has(n)).sort();
        deps.report?.(
            `Steam activity class seen: ${names.size} methods; the stand-in lacks ${lacking.length}${lacking.length ? `: ${lacking.slice(0, 40).join(", ")}` : ""}`,
        );
    } catch {
        /* diagnostics only */
    }
}

function noteStandIn(): void {
    if (standInNoted) return;
    standInNoted = true;
    deps.report?.("stand-in activity entry used: Steam has made no activity entry of its own yet this session");
}

/** The entry we last published per shortcut: Steam's store must not replace it (guardActivityMap). */
const publishedEntry = new Map<number, unknown>();
let guardedMap: unknown;
const replaceBlocked = new Set<number>();

/**
 * Keep a shortcut's published entry in Steam's activity map. Opening the page makes Steam restore and fetch activity for the
 * appid; its MergeLatestActivityFromServer (Steam 1794424036) holds the entry it read before the network call and writes it
 * back afterwards, so Steam's empty entry replaced the feed we published in between ("There's no recent activity"). Only
 * shortcuts we published are kept, and only against a different object; native apps are untouched.
 */
function guardActivityMap(store: AppActivityStore): void {
    const map = store.m_mapAppActivity as any;
    if (!map || guardedMap === map || typeof map.set !== "function") return;
    guardedMap = map;
    const set = map.set;
    map.set = function (key: number, value: unknown) {
        try {
            const ours = publishedEntry.get(key);
            if (ours !== undefined && value !== ours && isShortcutAppId(key)) {
                if (!replaceBlocked.has(key)) {
                    replaceBlocked.add(key);
                    deps.report?.(`feed for game ${key}: Steam tried to replace the published entry, kept ours`);
                }
                return this;
            }
        } catch {
            /* fail open: Steam's own write goes through */
        }
        return set.apply(this, arguments as any);
    };
}

let guardedFetchStore: unknown;
let fetchesSkipped = 0;

/**
 * Steam's activity store must never ask its servers about a shortcut. Its MergeLatestActivityFromServer /
 * MergeActivityHistory put the appid in a protobuf int32 field (`set_filterappid`), and a shortcut's appid is above
 * 2^31: jspb's writeSignedVarint32 throws "Assertion failed" (Sparks, 0.7.6-beta, after a toast or an open page made
 * Steam refresh the app). The server has nothing for a shortcut anyway: the call is answered at once, without a request.
 * Only shortcut appids are touched (one O(1) test per call; Steam's own games go through untouched); fail-open.
 * `m_setAppFetchRequested` keeps the appid, as publish leaves it, so FetchLatestActivity stays a no-op for it.
 */
export function guardServerFetch(store: AppActivityStore | undefined = appActivityStore()): boolean {
    const s = store as any;
    if (!s || guardedFetchStore === s) return !!s;
    let wrappedAny = false;
    for (const name of ["MergeLatestActivityFromServer", "MergeActivityHistory"]) {
        const original = s[name];
        if (typeof original !== "function") continue;
        const wrapper = function (this: unknown, appid: unknown, ...rest: unknown[]) {
            try {
                if (typeof appid === "number" && isShortcutAppId(appid)) {
                    if (fetchesSkipped++ === 0) deps.report?.(`Steam asked its servers for a shortcut's activity (${name}): answered locally, no request (first this session)`);
                    return Promise.resolve();
                }
            } catch {
                /* fail open: Steam's own call goes through */
            }
            return original.call(this, appid, ...rest);
        };
        // A store whose methods cannot be replaced (a frozen or non-writable MobX action) is left as it is, with a line.
        try {
            s[name] = wrapper;
        } catch {
            /* checked below */
        }
        if (s[name] === wrapper) wrappedAny = true;
    }
    if (!wrappedAny) deps.report?.("activity store has no MergeLatestActivityFromServer / MergeActivityHistory: shortcut server fetches are not guarded");
    guardedFetchStore = s;
    return true;
}

/** How many shortcut server fetches the guard answered locally this session (diagnostics). */
export function serverFetchesSkipped(): number {
    return fetchesSkipped;
}

/** What the feed last published per app, so an unchanged feed writes nothing (guardrail 17.2). */
const publishedSignature = new Map<number, string>();

/**
 * One day's unlocks as Steam's achievement event: P's fields (module 12750) on the shared event base. One event per
 * day, as Steam groups a user's unlocks of a day (`AddAchievementEvent`), timed at the day's newest unlock.
 */
function achievementEvent(appid: number, day: ActivityAchievementDay, actor: unknown): any {
    const base = activityEventBase();
    const ev = Object.create(base ?? Object.prototype);
    ev.gameid = appid.toString();
    Object.defineProperty(ev, "appid", { get: () => appid, configurable: true });
    ev.unUniqueID = `ach_${appid}_${day.day}`;
    ev.rtEventTime = day.latest;
    ev.steamIDActor = actor;
    ev.steamIDTarget = actor;
    ev.eEventType = 2; // AchievementUnlocked
    ev.bIsGameActivity = false;
    ev.bIsNonSteam = true;
    ev.commentThreads = [];
    ev.activeThread = 0;
    ev.m_rtOldestAchievement = day.oldest;
    ev.m_rgAchievements = day.items.map((i) => ({
        strID: i.id,
        strName: i.name,
        strDescription: i.description,
        strImage: achievementIcon(i.icon, appid),
        flAchieved: i.globalPct,
        rtUnlocked: i.unlockedAt,
        bAchieved: true,
    }));
    Object.defineProperty(ev, "achievements", { get() { return this.m_rgAchievements; }, configurable: true });
    ev.BIsValid = () => true;
    ev.GetParentalFeature = () => 0;
    ev.BSupportsCommentThreads = () => false;
    ev.BUserCanDelete = () => false;
    ev.GetActiveCommentThread = () => null;
    return hardenEvent(ev);
}

/**
 * Steam's own activity for a native app, as [day key, day] pairs. `GetAppActivity`
 * makes Steam restore its cache and fetch from the server (verified live
 * 2026-09-25: unowned 2820820 returned one partner event, type 1002). A native
 * day's `m_rtDayBegin` is unset, so the key comes from `m_mapActivityByDay`.
 * Polls until Steam stops loading, at most 8 s.
 */
async function nativeActivityDays(nativeAppid: number | undefined): Promise<[number, AppActivityDay][]> {
    const store = appActivityStore() as (AppActivityStore & { m_setAppsLoading?: Set<number>; m_setAppFetchRequested?: Set<number> }) | undefined;
    if (nativeAppid === undefined || !store) return [];
    for (let i = 0; i < 16; i++) {
        const entry = store.GetAppActivity(nativeAppid);
        const busy = store.m_setAppsLoading?.has(nativeAppid) || store.m_setAppFetchRequested?.has(nativeAppid);
        if (entry && !busy) return [...entry.m_mapActivityByDay.entries()];
        await new Promise((r) => setTimeout(r, 500));
    }
    const entry = store.m_mapAppActivity.get(nativeAppid);
    return entry ? [...entry.m_mapActivityByDay.entries()] : [];
}

/** Compute local midnight in unix seconds for a given timestamp. */
function getLocalMidnight(timestamp: number): number {
    const d = new Date(timestamp * 1000);
    d.setHours(0, 0, 0, 0);
    return Math.floor(d.getTime() / 1000);
}

let isStoreCacheHooked = false;

/**
 * Hook StoreItemCache.prototype.BIsAppMissing to ensure non-Steam shortcut appids
 * (>= 0x8000_0000) are never treated as missing/unavailable store items.
 *
 * This provides permanent immunity against negative-cache poisoning
 * (StoreItemCache.m_setUnavailableApps) caused by asynchronous React unmount hooks
 * issuing 404 store requests when navigating between shortcuts and native games.
 */
export function ensureStoreCacheHooked(): boolean {
    if (isStoreCacheHooked) return true;
    const storeCache = storeItemCache();
    if (!storeCache) return false;

    const proto = Object.getPrototypeOf(storeCache);
    if (!proto || typeof proto.BIsAppMissing !== "function") return false;

    isStoreCacheHooked = true;
    const origBIsAppMissing = proto.BIsAppMissing;

    proto.BIsAppMissing = function (appid: number) {
        if (!deps.isEnabled("store-cache")) return origBIsAppMissing.apply(this, arguments);
        try {
            if (typeof appid === "number" && isShortcutAppId(appid)) {
                return false;
            }
        } catch (err) {
            deps.reportError("store-cache", err); // fail-open (plan § 7.0 D6)
        }
        return origBIsAppMissing.apply(this, arguments);
    };
    logger.info("Installed StoreItemCache.BIsAppMissing shortcut immunity hook.");
    return true;
}

/**
 * When the player first had and first played a shortcut, for the synthetic "Added to library" and "Played for the
 * first time" events: remembered once found (localStorage), else estimated from the earliest capture and the play
 * time Steam keeps. Captures are only read for the estimate, the first time.
 */
async function playTimeline(
    appid: number,
    gameid: string,
    overview: any,
    showFirstPlayed: boolean,
): Promise<{ addedTime: number; firstPlayedTime?: number; hasPlayEvidence: boolean; evidence: string }> {
    const stored = getActivityTimestamps(appid);
    const playedSteam = (overview?.minutes_playtime_forever ?? 0) > 0 || (overview?.rt_last_time_played ?? 0) > 0;
    let earliestMedia: number | undefined;
    let captures = -1; // -1: not read (a remembered time made it unnecessary)
    if (!stored.addedToLibrary || (showFirstPlayed && !stored.firstPlayed)) {
        const [screenshots, clips] = await Promise.all([screenshotsSince(appid, 0), clipsSince(gameid, 0)]);
        const times = [...screenshots.map((s) => s.nCreated), ...clips.map((c) => c.date_clipped || c.date_recorded)].filter((t) => t > 0);
        captures = times.length;
        if (times.length > 0) earliestMedia = Math.min(...times);
    }
    const now = Math.floor(Date.now() / 1000);

    let addedTime = stored.addedToLibrary;
    if (!addedTime) {
        if (earliestMedia) addedTime = earliestMedia - 3600;
        else if (overview?.rt_last_time_played > 0) addedTime = overview.rt_last_time_played - 3600;
        else addedTime = now;
        saveActivityTimestamps(appid, { addedToLibrary: addedTime });
    }

    const hasPlayEvidence = playedSteam || earliestMedia !== undefined || !!stored.firstPlayed;
    let firstPlayedTime = stored.firstPlayed;
    if (hasPlayEvidence && !firstPlayedTime) {
        if (overview?.rt_last_time_played > 0) {
            const playtimeSec = (overview.minutes_playtime_forever || 1) * 60;
            firstPlayedTime = overview.rt_last_time_played - playtimeSec;
            if (earliestMedia && earliestMedia < firstPlayedTime) firstPlayedTime = earliestMedia;
        } else if (earliestMedia) {
            firstPlayedTime = earliestMedia;
        } else {
            firstPlayedTime = addedTime + 60;
        }
        if (firstPlayedTime < addedTime) {
            addedTime = firstPlayedTime - 3600;
            saveActivityTimestamps(appid, { addedToLibrary: addedTime });
        }
        saveActivityTimestamps(appid, { firstPlayed: firstPlayedTime });
    }
    // Why "Played for the first time" shows or not, for the [activity] line: Steam's own play time and last-played date,
    // the captures, and a time remembered from an earlier start.
    const evidence = `steam-playtime-min=${overview?.minutes_playtime_forever ?? "none"}, steam-last-played=${(overview?.rt_last_time_played ?? 0) > 0 ? "yes" : "no"}, captures=${captures < 0 ? "not read" : captures}, remembered=${stored.firstPlayed ? "yes" : "no"}`;
    return { addedTime, firstPlayedTime, hasPlayEvidence, evidence };
}

/**
 * Publish a shortcut's Activity Feed: achievements per day, the synthetic "Added to library" and "Played for the
 * first time" events, and a mapped game's native news and friend events. Shortcuts only (publish.ts checks).
 *
 * Returns the number of events published.
 */
export async function publishActivity(appid: number, gameid: string): Promise<number> {
    const { showAdded, showFirstPlayed, showAchievements } = deps.activityOptions();

    const nativeDays = await nativeActivityDays(nativeActivitySource.get(appid));
    const achDays = showAchievements ? achievementDays(achievementSource.get(appid), getLocalMidnight) : [];
    if (nativeDays.length === 0 && achDays.length === 0 && !showAdded && !showFirstPlayed) return 0;

    const actStore = appActivityStore();
    const storeCache = storeItemCache();
    const currentSteamID = friendStore()?.currentUserSteamID;

    if (!actStore || !storeCache || !currentSteamID) {
        logger.warn("Activity feed stores or SteamID not available for", appid);
        deps.report?.(
            `feed for game ${appid} not published: activity-store=${actStore ? "yes" : "no"}, store-item-cache=${storeCache ? "yes" : "no"}, steamid=${currentSteamID ? "yes" : "no"}`,
        );
        return 0;
    }

    const overview = (window as any).appStore?.GetAppOverviewByAppID?.(appid);
    const displayName = overview?.display_name || "";
    const iconUrl = getCommunityIconUrl(appid, overview);

    // Guarantee that any past negative-cache blacklist entry is purged
    if (storeCache.m_setUnavailableApps?.has(appid)) {
        storeCache.m_setUnavailableApps.delete(appid);
    }
    ensureStoreCacheHooked();

    // 1. Ensure fake StoreItem exists in StoreItemCache so dt's visibility guard passes
    let fakeApp = storeCache.m_mapApps.get(appid);
    if (!fakeApp) {
        const sampleApp = storeCache.m_mapApps.values().next().value;
        fakeApp = Object.create(sampleApp ? Object.getPrototypeOf(sampleApp) : Object.prototype);
        fakeApp.m_unID = fakeApp.m_unAppID = appid;
        fakeApp.m_bVisible = true;
        fakeApp.m_strName = displayName;
        fakeApp.m_eItemType = 0;
        fakeApp.m_eAppType = 1;
        fakeApp.m_rgStoreTags = [];
        fakeApp.m_rgStoreTagIDs = [];
        fakeApp.m_DataRequested = {
            include_assets: true,
            include_platforms: true,
            include_release: true,
            include_tag_count: 0,
        };
        fakeApp.BIsVisible = () => true;
        fakeApp.BIsApplicationOrTool = () => false;
        fakeApp.BContainDataRequest = () => true;

        storeCache.m_mapApps.set(appid, fakeApp);
        injectedStoreApps.add(appid);
    }
    fakeApp.GetName = () => displayName;
    fakeApp.GetAssets = () => ({ GetCommunityIconURL: () => iconUrl });

    // 2. Resolve event class constructor
    const V = screenshotEventClass();

    // 3. A new CAppActivity on every publish (ADR-0056): Steam's feed keeps the object it mounted with and re-renders
    // when the store's observable map is given a new object for the app, not when the old one is mutated (verified live
    // 2026-10-02: unlocks that arrive after the page opened showed up within 2 s). It is set at the end, once full.
    // The constructor sample must be Steam's own class: never a plain object (our fallback literal).
    const sampleEntry = [...actStore.m_mapAppActivity.values()].find(
        (e) => e?.m_mapActivityByDay instanceof Map && e.constructor !== Object,
    ) as AppActivity | undefined;
    // Kept for the session once seen: Steam's entries can be gone later, and its own class has every method its store
    // calls (the stand-in below is a copy, which a Steam update outruns: GetNewestActivityTime, 2026-11-07).
    if (sampleEntry?.constructor) rememberActivityClass(sampleEntry.constructor as new (appid: number) => AppActivity);
    const CAppActivity = steamActivityClass;

    let appActivity: AppActivity;
    if (CAppActivity) {
        appActivity = new CAppActivity(appid);
    } else {
        // No Steam-made entry to borrow the class from (common right after start-up). Steam's activity store
        // reads these fields from any entry (FetchLatestActivityFromServer / FetchActivityHistory build protobuf
        // requests from them); without them `undefined + 1` is NaN and jspb's writeUint32 throws "Assertion
        // failed" (found live 2026-10-06). Same initial values as Steam's CAppActivity.
        appActivity = {
            m_unAppID: appid,
            m_rtEarliestUserNewsTime: 4294967295,
            m_rtEarliestGameActivityTime: 4294967295,
            m_rtLatestUserNewsTime: 0,
            m_rtLatestGameActivityTime: 0,
            m_rgCachedUserNewsEvents: [],
            m_rgCachedGameActivityEvents: [],
            get earliest_user_news_time() { return this.m_rtEarliestUserNewsTime; },
            get earliest_game_activity_time() { return this.m_rtEarliestGameActivityTime; },
            get latest_user_news_time() { return this.m_rtLatestUserNewsTime; },
            get latest_game_activity_time() { return this.m_rtLatestGameActivityTime; },
            // A fetch Steam queued before this entry existed (RestoreActivity) still runs against it: the merge and
            // cache steps CAppActivity has, as no-ops (a shortcut has no server news; the next publish rebuilds the feed).
            async MergeUserNews() {},
            MergeGameActivity() {},
            // Steam beta's MergeLatestActivityFromServer calls this on the entry it queued the fetch for (found in a
            // tester's log 2026-11-07: "GetNewestActivityTime is not a function"). Same meaning as CAppActivity's.
            GetNewestActivityTime() { return Math.max(this.m_rtLatestUserNewsTime ?? 0, this.m_rtLatestGameActivityTime ?? 0); },
            GetAchievementMapCache: () => "[]",
            GetUserNewsCache: () => [],
            GetGameActivityCache: () => [],
            m_mapActivityByDay: new Map(),
            get lastAddedEventType() {
                const first = this.appActivityByDay?.[0];
                return first && first.events.length > 0 ? first.events[0].eEventType : 0;
            },
            get lastAddedPartnerEvent() {
                return null;
            },
            BHasEvents() {
                return this.appActivityByDay.length > 0;
            },
            get appActivityByDay() {
                return Array.from(this.m_mapActivityByDay.keys())
                    .sort((a, b) => b - a)
                    .map((k) => this.m_mapActivityByDay.get(k)!)
                    .filter((d) => d && d.BHasEvents());
            },
        };
    }
    if (!CAppActivity) noteStandIn();
    // A shortcut has no activity on Steam's servers: the feed's "show more" must not ask for history (it would send
    // a request for an appid the server does not know).
    appActivity.m_bNoMoreHistoryAvailable = true;
    appActivity.m_mapActivityByDay.clear();
    // Steam must not write a shortcut's feed into its activity cache (SaveActivity -> GetActivityCache, 2026-11): the
    // feed is rebuilt by every publish, and our made-up events have no protobuf cache entries to give.
    (appActivity as any).GetActivityCache = () => [];
    if (!CAppActivity) {
        // The rest of what Steam's 2026-11 CAppActivity has and its store calls (RestoreActivity, LoadDetailsAndSave).
        const a = appActivity as any;
        a.m_rtOldestActivityTime = 4294967295;
        a.m_rtNewestActivityTime = 0;
        a.GetOldestActivityTime = () => a.m_rtOldestActivityTime;
        a.LoadDetails = async () => false;
        a.RestoreAchievementMapFromCache = () => {};
        a.SortEvents = () => {};
        // What Steam's class has beyond that (read live 2026-11-19): a server news event or a store-item request queued
        // for the entry before it was ours reaches these. A shortcut has none; the next publish rebuilds the feed.
        a.m_AchievementMap = new Map();
        a.AddUserNewsEvent = () => {};
        a.AddGameActivityEvent = () => {};
        a.AddNewsEvents = () => {};
        a.DeleteEvent = () => {};
        a.RequestStoreItems = async () => {};
    }

    // 1b. Steam 1794424036 reads the store item from React Query, not StoreItemCache: a shortcut's item must be there and
    // visible, or every event renders nothing and the feed shows empty day headings (query-client.ts).
    const seed = seedShortcutStoreItem(appid, displayName);
    if (seed !== lastSeed) {
        lastSeed = seed;
        deps.report?.(
            seed === "ok"
                ? "store item for shortcut feeds: seeded in Steam's query cache"
                : "store item for shortcut feeds: Steam's query client not found, events may render as empty days",
        );
    }

    // Events per local day, then one day object each (activity-shapes.ts makeDay: Steam's own day class when seen).
    const byDay = new Map<number, any[]>();
    const dayEvents = (dayBegin: number): any[] => {
        let list = byDay.get(dayBegin);
        if (!list) byDay.set(dayBegin, (list = []));
        return list;
    };
    rememberDayClass(nativeDays.map(([, d]) => d));
    if (!steamDayClass) {
        for (const e of actStore.m_mapAppActivity.values()) {
            if (e?.m_mapActivityByDay instanceof Map && e.constructor !== Object) rememberDayClass(e.m_mapActivityByDay.values());
            if (steamDayClass) break;
        }
    }

    // 4. Native news and friend events for a mapped shortcut (parity plan D): Steam's
    // own event objects, added to the same local day as the rest.
    let nativeEvents = 0;
    for (const [nativeKey, nativeDay] of nativeDays) {
        const list = dayEvents(getLocalMidnight(nativeKey));
        for (const event of [...((nativeDay as any).allEvents ?? nativeDay.m_rgEvents ?? [])]) {
            if (!canRender(event)) continue;
            list.push(event);
            nativeEvents++;
        }
    }

    // 5. Achievements (ADR-0056): one "achieved" event per day with unlocks, from the record's part.
    for (const d of achDays) {
        dayEvents(d.day).push(achievementEvent(appid, d, currentSteamID));
    }
    const achievementCount = achDays.reduce((n, d) => n + d.items.length, 0);

    // 6. Synthetic native activity events: Added to Library and Played First Time
    let syntheticCount = 0;
    let firstPlayedWhy = showFirstPlayed ? "" : "option off";
    if (showAdded || showFirstPlayed) {
        const { addedTime, firstPlayedTime, hasPlayEvidence, evidence } = await playTimeline(appid, gameid, overview, showFirstPlayed);
        if (showFirstPlayed) firstPlayedWhy = `${hasPlayEvidence && firstPlayedTime ? "shown" : "left out, no play evidence"} (${evidence})`;
        if (showAdded && addedTime) {
            dayEvents(getLocalMidnight(addedTime)).push(
                hardenEvent(simpleEvent(V, appid, 3, `added_${appid}_${addedTime}`, addedTime, currentSteamID)),
            );
            syntheticCount++;
        }
        if (showFirstPlayed && hasPlayEvidence && firstPlayedTime) {
            dayEvents(getLocalMidnight(firstPlayedTime)).push(
                hardenEvent(simpleEvent(V, appid, 30, `played_${appid}_${firstPlayedTime}`, firstPlayedTime, currentSteamID)),
            );
            syntheticCount++;
        }
    }

    for (const [dayBegin, list] of byDay) appActivity.m_mapActivityByDay.set(dayBegin, makeDay(steamDayClass, dayBegin, list));

    // Hand Steam the new object only when the feed changed (guardrail 17.2): same native events, unlocks and
    // synthetic events -> nothing is written, nothing re-renders.
    const signature = JSON.stringify([
        nativeDays.map(([k, d]) => [k, (d.m_rgEvents ?? []).length]),
        achDays.map((d) => [d.day, d.items.map((i) => `${i.id}:${i.unlockedAt}`)]),
        [...appActivity.m_mapActivityByDay.values()].map((d) => (d.m_rgEvents ?? []).map((e: any) => `${e.eEventType}:${e.rtEventTime}`)),
    ]);
    const previous = actStore.m_mapAppActivity.get(appid);
    if (publishedSignature.get(appid) !== signature || !(previous?.m_mapActivityByDay instanceof Map)) {
        guardActivityMap(actStore);
        guardServerFetch(actStore);
        publishedEntry.set(appid, appActivity);
        actStore.m_mapAppActivity.set(appid, appActivity);
        publishedSignature.set(appid, signature);
        // Only on a change (guardrail 17.2 holds for the log too): what the feed shows, and why a part is missing.
        const set = achievementSource.get(appid);
        const unlocks = set?.unlocks ? Object.keys(set.unlocks).length : 0;
        const achWhy = !showAchievements
            ? "option off"
            : !set
              ? "none loaded for the game (no source answered, or the achievements feature is off)"
              : `schema=${Array.isArray(set.schema?.achievements) ? set.schema.achievements.length : 0}, unlocks=${unlocks}, shown=${achievementCount}${unlocks > achievementCount ? ` (${unlocks - achievementCount} with no time or not in the list)` : ""}`;
        deps.report?.(
            `feed for game ${appid}: ${nativeEvents} native, ${achievementCount} unlocks on ${achDays.length} days, ${syntheticCount} synthetic; entry=${CAppActivity ? "steam-class" : "stand-in"}; added=${showAdded ? "on" : "option off"}; first-played=${firstPlayedWhy}; achievements=${achWhy}`,
        );
    }
    actStore.m_setAppFetchRequested?.add(appid);
    logger.info(
        `Published ${nativeEvents} native event(s), ${achievementCount} unlock(s) on ${achDays.length} day(s), and ${syntheticCount} synthetic activity event(s) across ${appActivity.m_mapActivityByDay.size} day(s) in activity feed for ${appid}.`,
    );
    return nativeEvents + achievementCount + syntheticCount;
}

/** Drop a shortcut's activity feed entry. */
export function clearActivity(appid: number): void {
    publishedSignature.delete(appid);
    const actStore = appActivityStore();
    if (actStore) {
        publishedEntry.delete(appid);
        actStore.m_mapAppActivity.delete(appid);
    }

    // Retain in-memory stub in StoreItemCache.m_mapApps!
    // In-memory stubs consume negligible RAM (~150 bytes) and must persist indefinitely.
    // Deleting them triggers asynchronous 404 store requests from unmounting hooks,
    // permanently blacklisting the appid in StoreItemCache.m_setUnavailableApps.
    injectedStoreApps.delete(appid);
}
