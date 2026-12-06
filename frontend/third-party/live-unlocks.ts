// GOG's Galaxy unlocks (phase 8), the web stores' unlocks, and Exophase public-profile achievements.
//
// Freshness policy for Exophase (keeps data fresh without hammering Exophase or tripping 429s):
//   - Startup: 1 sweep across Exophase-backed shortcuts.
//   - In-game timed poll: while an Exophase-backed game is running, pull every 3 minutes (only 1 tiny /earned JSON
//     request; the game's award page HTML is cached in memory). Stops on quit or after 3 consecutive errors.
//   - Game quit: stop poll, pull once immediately, then 1 delayed retry 2 minutes later (catches delayed Exophase sync).
//   - Page view: pull once when the game's last pull is older than 15 minutes.
import { toUnsigned } from "../kernel/appid";
import { backend } from "./backend";
import { logger } from "./logger";
import { onLaunched, onQuit } from "./lifecycle";
import { reportSet } from "./ach-icons";
import { storesOn } from "./settings/current";

interface ExophaseLinkedSet {
    appid: number;
    title: string;
    platform?: string;
    exophaseUrl: string;
    slug: string;
}

interface CoreSetApi {
    reportAchievementSet?(appid: number, set: unknown, opts: { providerId: string }): Promise<{ ok: boolean; new: string[] }>;
    listExophaseLinkedSets?(): Promise<ExophaseLinkedSet[]>;
    reportExophaseUnlocks?(
        appid: number,
        unlocks: Record<string, number>,
        opts: { providerId: string; via?: string; items?: Array<{ id: string; name: string }> },
    ): Promise<{ ok: boolean; matched: number; new: string[] }>;
    onAppViewed?(cb: (ctx: { appid: number }) => void): () => void;
}

type AchievementStore = "gog" | "ubisoft" | "ea" | "battlenet";
type ExophaseStore = AchievementStore | "xbox" | "epic";

const EXOPHASE_POLL_MS = 3 * 60 * 1000;
const EXOPHASE_QUIT_RETRY_MS = 2 * 60 * 1000;
const EXOPHASE_VIEW_TTL_MS = 15 * 60 * 1000;
const MAX_POLL_ERRORS = 3;

interface ExophaseEntry {
    store: ExophaseStore;
    lastPulledAt: number;
}

/** Shortcuts currently known to be receiving achievements from Exophase. */
const exophaseApps = new Map<number, ExophaseEntry>();
const linkedExophaseApps = new Map<number, { set: ExophaseLinkedSet; lastPulledAt: number }>();
const activePolls = new Map<number, ReturnType<typeof setInterval>>();
const quitRetries = new Map<number, ReturnType<typeof setTimeout>>();

/** Record that a shortcut's achievements came from Exophase (also called by push.ts for Xbox/Epic fallbacks). */
export function trackExophaseApp(appid: number, store: ExophaseStore): void {
    const id = toUnsigned(appid) ?? 0;
    if (!id) return;
    exophaseApps.set(id, { store, lastPulledAt: Date.now() });
}

/** Remove a shortcut from Exophase tracking (e.g. if it switched back to native store achievements). */
export function untrackExophaseApp(appid: number): void {
    const id = toUnsigned(appid) ?? 0;
    exophaseApps.delete(id);
    stopPoll(id, "native");
}

function stopPoll(appid: number, reason: string): void {
    const t = activePolls.get(appid);
    if (!t) return;
    clearInterval(t);
    activePolls.delete(appid);
    logger.note(`[exophase] poll stop appid=${appid} reason=${reason}`);
}

function cancelQuitRetry(appid: number): void {
    const t = quitRetries.get(appid);
    if (t) {
        clearTimeout(t);
        quitRetries.delete(appid);
    }
}

/** Which more-store achievements to push now: GOG (web -> Exophase -> Galaxy DB), Ubisoft (signed in or Exophase), EA & Battle.net (Exophase). */
async function achievementStores(): Promise<{ stores: AchievementStore[]; exophase: boolean }> {
    const acc = await backend.storeAccounts().catch(() => undefined);
    const exo = acc?.exophase?.configured === true;
    const on = storesOn();
    const stores: AchievementStore[] = [];
    if (on.gog) stores.push("gog");
    if (on.ubisoft && (acc?.ubisoft?.signed_in === true || exo)) stores.push("ubisoft");
    if (on.ea && exo) stores.push("ea");
    if (on.battlenet && exo) stores.push("battlenet");
    return { stores, exophase: exo };
}

function readerFor(store: AchievementStore) {
    if (store === "gog") return backend.storeGogAchievements;
    if (store === "ubisoft") return backend.storeUbisoftAchievements;
    if (store === "ea") return backend.storeEaAchievements;
    return backend.storeBattlenetAchievements;
}

/** Pull and report achievements for one shortcut of a store. Returns { ok, newCount, via }. */
async function pullOne(
    core: CoreSetApi,
    providerId: string,
    store: ExophaseStore,
    appid: number,
): Promise<{ ok: boolean; newCount: number; via?: string; reason?: string }> {
    if (!core.reportAchievementSet) return { ok: false, newCount: 0, reason: "no-core" };
    if (store === "xbox" || store === "epic") {
        const stores = storesOn();
        const data = await backend.storeGameData(appid, stores.epic, stores.xbox, true, false).catch(() => undefined);
        const set = data?.achievements;
        if (!set) return { ok: false, newCount: 0, reason: (data as any)?.achievementsError ?? "no-set" };
        if (set.source === "exophase") trackExophaseApp(appid, store);
        else untrackExophaseApp(appid);
        const res = await reportSet(core, appid, set, providerId);
        return { ok: res?.ok === true, newCount: res?.new?.length ?? 0, via: set.source };
    }
    const read = readerFor(store);
    const r = await read(appid).catch(() => undefined);
    if (!r?.set) return { ok: false, newCount: 0, reason: r?.reason ?? "no-set" };
    const via = (r as any).via ?? (r.set as any)?.source;
    if (via === "exophase") trackExophaseApp(appid, store);
    else untrackExophaseApp(appid);
    const res = await reportSet(core, appid, r.set, providerId);
    return { ok: res?.ok === true, newCount: res?.new?.length ?? 0, via };
}

/** One push per shortcut of a store (start-up, a sign-in), or for one shortcut after its game quits. */
async function pushMore(core: CoreSetApi, providerId: string, store: AchievementStore, only?: number): Promise<void> {
    if (!core.reportAchievementSet) return;
    const list = only !== undefined ? [only] : ((await backend.storeMoreShortcuts(store).catch(() => undefined))?.appids ?? []);
    let pushed = 0;
    let viaExophase = 0;
    let failed = 0;
    for (const appid of Array.isArray(list) ? list : []) {
        const r = await pullOne(core, providerId, store, appid);
        if (r.ok) {
            pushed++;
            if (r.via === "exophase") viaExophase++;
        } else if (r.reason && r.reason !== "no Galaxy database" && r.reason !== "not signed in") {
            failed++;
        }
    }
    if (only === undefined) {
        const line = `[store:${store}] achievements pushed=${pushed} exophase=${viaExophase} failed=${failed}`;
        if (viaExophase > 0 || failed > 0) logger.note(line);
        else logger.info(line);
    }
}

let wired: { core: CoreSetApi; providerId: string } | undefined;

function startPoll(appid: number): void {
    if (!wired) return;
    const entry = exophaseApps.get(appid);
    if (!entry) return;
    cancelQuitRetry(appid);
    if (activePolls.has(appid)) return;
    const { core, providerId } = wired;
    let errors = 0;
    logger.note(`[exophase] poll start appid=${appid} store=${entry.store} interval=${EXOPHASE_POLL_MS / 1000}s`);
    const timer = setInterval(() => {
        const cur = exophaseApps.get(appid);
        if (!cur) {
            stopPoll(appid, "untracked");
            return;
        }
        void pullOne(core, providerId, cur.store, appid).then((r) => {
            if (r.ok) {
                errors = 0;
                if (r.newCount > 0) {
                    logger.note(`[exophase] poll tick appid=${appid} store=${cur.store} new=${r.newCount}`);
                }
            } else {
                errors++;
                logger.note(`[exophase] poll tick appid=${appid} store=${cur.store} ok=false reason=${r.reason ?? "error"} errors=${errors}/${MAX_POLL_ERRORS}`);
                if (errors >= MAX_POLL_ERRORS || r.reason === "paused" || r.reason === "not configured") {
                    stopPoll(appid, r.reason === "paused" ? "rate-limited" : "errors");
                }
            }
        });
    }, EXOPHASE_POLL_MS);
    activePolls.set(appid, timer);
}

/** ADR-0117: a user's own shortcut was just linked to a game of this store: push its achievements now. */
export function pushLinked(store: string, appid: number): void {
    if (!wired || !["gog", "ubisoft", "ea", "battlenet"].includes(store)) return;
    void pushMore(wired.core, wired.providerId, store as AchievementStore, toUnsigned(appid) ?? 0);
}

/** A store sign-in just finished: push that store's achievements now (settings panel). */
export function storeSignedIn(store: AchievementStore): void {
    if (wired) void pushMore(wired.core, wired.providerId, store);
}

/** Pull and push unlocks for hand-linked Exophase shortcuts (via Exophase profile or Xbox Live fallback). */
async function pullLinkedExophase(core: CoreSetApi, providerId: string, onlyAppid?: number): Promise<void> {
    if (typeof core.listExophaseLinkedSets !== "function" || typeof core.reportExophaseUnlocks !== "function") return;
    const raw = await core.listExophaseLinkedSets().catch(() => []);
    const sets = Array.isArray(raw) ? raw : [];
    if (onlyAppid === undefined) {
        linkedExophaseApps.clear();
        for (const s of sets) {
            const id = toUnsigned(s?.appid);
            if (id) linkedExophaseApps.set(id, { set: s, lastPulledAt: 0 });
        }
    }
    const onlyId = onlyAppid !== undefined ? toUnsigned(onlyAppid) : undefined;
    const targets = onlyId !== undefined
        ? sets.filter((s) => toUnsigned(s?.appid) === onlyId)
        : sets;
    if (targets.length === 0) return;

    let okCount = 0;
    let totalMatched = 0;
    let failed = 0;
    let lastReason = "";
    for (const s of targets) {
        const res = await backend.storeExophaseLinkedUnlocks({
            exophase_url: s.exophaseUrl,
            slug: s.slug,
            title: s.title,
            ...(s.platform ? { platform: s.platform } : {}),
        }).catch(() => undefined);
        const sid = toUnsigned(s.appid) ?? 0;
        const existing = linkedExophaseApps.get(sid);
        if (existing) existing.lastPulledAt = Date.now();
        else if (sid) linkedExophaseApps.set(sid, { set: s, lastPulledAt: Date.now() });
        if (res?.ok && res.unlocks) {
            const rep = await core.reportExophaseUnlocks(s.appid, res.unlocks, {
                providerId,
                via: res.via,
                items: Array.isArray(res.achievements) ? res.achievements : undefined,
            }).catch(() => undefined);
            if (rep?.ok) {
                okCount++;
                totalMatched += rep.matched ?? 0;
            } else {
                failed++;
                lastReason = "core-report-failed";
            }
        } else {
            failed++;
            lastReason = res?.reason ?? "unavailable";
        }
    }
    const msg = `[exophase:linked] sets=${targets.length} ok=${okCount} matched=${totalMatched} failed=${failed}${lastReason ? ` last=${lastReason}` : ""}`;
    if (okCount > 0 || failed > 0) logger.note(msg);
    else logger.info(msg);
}

/** Exophase profile was just connected: push all more-store achievements that can use it now. */
export function exophaseConnected(): void {
    if (!wired) return;
    const { core, providerId } = wired;
    void achievementStores().then(async ({ stores }) => {
        for (const store of stores) await pushMore(core, providerId, store);
    });
    void pullLinkedExophase(core, providerId);
}

/** Wire the pushes, in-game Exophase polling, quit retries, and page-view freshness. */
export function installLiveUnlocks(core: CoreSetApi, providerId: string): void {
    wired = { core, providerId };

    onLaunched((appid) => {
        if (exophaseApps.has(appid)) {
            startPoll(appid);
            return;
        }
        // If this shortcut wasn't tracked yet (e.g. newly added), check whether it belongs to an Exophase-eligible store.
        void achievementStores().then(async ({ stores, exophase }) => {
            if (!exophase) return;
            for (const store of stores) {
                const r = await backend.storeMoreShortcuts(store).catch(() => undefined);
                if (Array.isArray(r?.appids) && r.appids.includes(appid)) {
                    const pull = await pullOne(core, providerId, store, appid);
                    if (pull.via === "exophase") startPoll(appid);
                    return;
                }
            }
        });
    });

    onQuit((appid) => {
        stopPoll(appid, "quit");
        const entry = exophaseApps.get(appid);
        if (entry) {
            logger.note(`[exophase] quit refresh appid=${appid} store=${entry.store}`);
            void pullOne(core, providerId, entry.store, appid);
            cancelQuitRetry(appid);
            const retry = setTimeout(() => {
                quitRetries.delete(appid);
                const cur = exophaseApps.get(appid);
                if (!cur) return;
                void pullOne(core, providerId, cur.store, appid).then((r) => {
                    logger.note(`[exophase] quit retry appid=${appid} store=${cur.store} ok=${r.ok} new=${r.newCount}`);
                });
            }, EXOPHASE_QUIT_RETRY_MS);
            quitRetries.set(appid, retry);
            return;
        }
        void achievementStores().then(async ({ stores }) => {
            for (const store of stores) {
                const r = await backend.storeMoreShortcuts(store).catch(() => undefined);
                if (Array.isArray(r?.appids) && r.appids.includes(appid)) await pushMore(core, providerId, store, appid);
            }
        });
        if (linkedExophaseApps.has(appid)) {
            void pullLinkedExophase(core, providerId, appid);
            cancelQuitRetry(appid);
            const retry = setTimeout(() => {
                quitRetries.delete(appid);
                void pullLinkedExophase(core, providerId, appid);
            }, EXOPHASE_QUIT_RETRY_MS);
            quitRetries.set(appid, retry);
        }
    });

    core.onAppViewed?.((ctx) => {
        const appid = toUnsigned(ctx?.appid) ?? 0;
        if (!appid) return;
        const linked = linkedExophaseApps.get(appid);
        if (linked && Date.now() - linked.lastPulledAt >= EXOPHASE_VIEW_TTL_MS) {
            void pullLinkedExophase(core, providerId, appid);
        }
        const entry = exophaseApps.get(appid);
        if (!entry) return;
        if (entry.store === "xbox" || entry.store === "epic") return; // push.ts already handles page-view refresh for xbox/epic
        if (Date.now() - entry.lastPulledAt < EXOPHASE_VIEW_TTL_MS) return;
        void pullOne(core, providerId, entry.store, appid).then((r) => {
            logger.note(`[exophase] page refresh appid=${appid} store=${entry.store} ok=${r.ok} new=${r.newCount}`);
        });
    });

    void achievementStores().then(async ({ stores, exophase }) => {
        const acc = await backend.storeAccounts().catch(() => undefined);
        const svcs = Array.isArray(acc?.exophase?.services) ? acc.exophase.services : [];
        logger.note(`[exophase] startup configured=${exophase} services=${svcs.length > 0 ? svcs.join(",") : "none"} xbox=${acc?.xbox?.signed_in === true}`);
        for (const store of stores) await pushMore(core, providerId, store);
        await pullLinkedExophase(core, providerId);
    });
}
