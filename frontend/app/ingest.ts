// app/ingest: the background job that fetches data for shortcuts (migration plan M7b; replaces
// features/scraper/sync-manager.ts). User decision 2: at start-up only **new** shortcuts are fetched;
// everything else refreshes when its page is opened and its data is stale (the backend's TTLs decide,
// `fresh_policy.lua`). "Sync now" from the settings panel walks every shortcut (with `force` for a full
// refresh), and the backend never refreshes a manual edit.
//
// It writes nothing to records: the backend persists what it fetches, and a record picks it up on the
// shortcut's next view. (Writing records for every shortcut at start-up makes every record-driven surface
// render for all of them at once; see knowledgebase Part 7.)
import { logger } from "../logger.ts";
import type { ShortcutId } from "../kernel/appid";
import type { Identity, OwnedCandidate, Part, Route, SyncProgress } from "../kernel/record";
import type { backend as Backend, SetupGame } from "../ports/backend";
import { asList } from "../kernel/lists.ts";
import { askOf } from "../domain/library-setup.ts";

export interface IngestDeps {
    backend: Pick<typeof Backend, "getNewShortcuts" | "markKnown" | "ensureFresh" | "getSetupState"> & {
        logEvent?(tag: string, message: string): void;
        endBatch?(opts?: { lane?: "background" }): Promise<unknown>;
        libraryScan?(collections: Record<string, string[]>, opts?: { lane?: "background" }): Promise<{ games?: unknown; platforms?: unknown; error?: string }>;
    };
    /** Every shortcut in the library (the full-sync source). */
    shortcuts(): { appid: number; name: string }[];
    /** The names of the Steam collections a shortcut is in (app/routing). */
    collectionsOf?(appid: number): string[];
    /** Routing inputs are loaded (auto-routing profiles, collections). */
    ready(): Promise<void>;
    routeOf(appid: ShortcutId): Route;
    /** Routing rules and Auto Mode allow the plugin to touch this shortcut at all. */
    isAllowed(appid: ShortcutId): boolean;
    owned(): OwnedCandidate[];
    allowWeb(appid: ShortcutId): boolean;
    allowScreenscraper(appid: ShortcutId): boolean;
    allowVndb?(appid: ShortcutId): boolean;
    hardcore(): boolean;
    /** Polite pause between shortcuts (300 ms). */
    sleep(ms: number): Promise<void>;
    /** Re-run a start-up sync that was requested while one was running (tests pass a no-op). */
    schedule?(fn: () => void, ms: number): void;
    /** Check if an existing shortcut is missing achievements or metadata. */
    needsFetch?(appid: ShortcutId): boolean;
    /** One line per sync in the plugin log users share (ClientLog): why it started, what it walked, when it is done. */
    report?: (message: string) => void;
    /** What the routing scope looks like now, for the sync lines (rules enabled, collections loaded): no names. */
    scopeNote?(): string;
    /** Called when a shortcut has been successfully fetched. */
    onDone?(appid: ShortcutId): void;
    /** Artwork resolver: writes cover-arts and icon to Steam native components when data is fetched. */
    artwork?: {
        ensure(appid: ShortcutId, route: Route, identity: Part<Identity> | undefined, opts?: { lane?: "background" | "normal" }): Promise<unknown>;
    };
}

export interface Ingest {
    /** `reason` names the trigger in the log (startup, rules, services, confirmed, fetch-now): the first thing a "why is it fetching" report needs. */
    startSync(options?: { forceAll?: boolean; onlyAppids?: number[]; reason?: string }): Promise<void>;
    /** Debounced startSync(): queued whenever settings or rules change. */
    triggerSync(delayMs?: number, reason?: string): void;
    markStale(reason: string): void;
    staleCount(): number;
    onStaleChange(fn: (count: number) => void): () => void;
    resetStale(): void;
    getSyncProgress(): SyncProgress;
    onSyncProgress(fn: (p: SyncProgress) => void): () => void;
}

/** Pause between shortcuts that sent a request. Each service paces itself (net.SPACING, steam_store_throttle), so this is only a breather for the Lua host. */
const PAUSE_MS = 100;

/** Every ingest call waits behind what the user is looking at (ADR-0060). */
const BACKGROUND = { lane: "background" } as const;

/** Sources whose pause should stop a run (sgdb is not used here). */
const RELEVANT_SOURCES = ["steam-store", "igdb", "screenscraper", "vndb", "steam-web", "retroachievements"];

/** Seconds (epoch) until which a relevant source stays paused, or 0. */
function pausedUntil(res: { paused?: Record<string, number> } | undefined): number {
    const p = res?.paused ?? {};
    return Math.max(0, ...RELEVANT_SOURCES.filter((s) => s in p).map((s) => p[s] ?? 0));
}

function pausedIn(res: { paused?: Record<string, number> } | undefined): boolean {
    return !!res?.paused && RELEVANT_SOURCES.some((s) => s in (res.paused as Record<string, number>));
}

export function createIngest(deps: IngestDeps): Ingest {
    let progress: SyncProgress = { isSyncing: false, total: 0, current: 0, currentGame: "", phase: "idle", failed: 0 };
    const listeners = new Set<(p: SyncProgress) => void>();
    let running = false;
    let staleCounter = 0;
    const staleListeners = new Set<(count: number) => void>();
    /** Runs requested while one was running, merged into one follow-up (scope is kept, not dropped). */
    let pending: { forceAll: boolean; only: Set<number> | null; waiters: (() => void)[]; reason: string } | null = null;
    let debounce: ReturnType<typeof setTimeout> | null = null;

    function markStale(reason: string): void {
        staleCounter++;
        deps.backend.logEvent?.("ingest", `trigger suppressed (${reason})`);
        deps.report?.(`trigger suppressed (${reason})`);
        for (const l of staleListeners) {
            try {
                l(staleCounter);
            } catch (e) {
                logger.warn("stale listener threw:", e);
            }
        }
    }

    function resetStale(): void {
        staleCounter = 0;
        for (const l of staleListeners) {
            try {
                l(staleCounter);
            } catch (e) {
                logger.warn("stale listener threw:", e);
            }
        }
    }

    function setProgress(update: Partial<SyncProgress>): void {
        progress = { ...progress, ...update };
        for (const l of listeners) {
            try {
                l(progress);
            } catch (e) {
                logger.warn("SyncProgress listener threw:", e);
            }
        }
    }

    /** One shortcut. `stop` = a source is paused: end the run and leave this one for later. `errors` names the
     *  parts that failed, so the run reports them to the plugin log instead of swallowing them (logger.warn is
     *  stripped from prod builds). */
    async function ingestOne(item: { appid: number; name: string }, force: boolean): Promise<{ stop: boolean; done: boolean; errors: string[]; requests: number; until?: number }> {
        const appid = item.appid as ShortcutId;
        const route = deps.routeOf(appid);
        if (route.via === "pending") return { stop: false, done: false, errors: [], requests: 0 }; // collections not ready: try next run
        if (route.bucket === "none") {
            deps.report?.(`sync skip "${item.name}" (bucket none)`);
            return { stop: false, done: true, errors: [], requests: 0 }; // ADR-0035: no network for it
        }

        const base = {
            title: item.name,
            route,
            owned: deps.owned(),
            allowWeb: deps.allowWeb(appid),
            allowScreenscraper: deps.allowScreenscraper(appid),
            allowVndb: deps.allowVndb?.(appid) ?? false,
            hardcore: deps.hardcore(),
            force,
            deferSave: true,
        };
        let requests = 0; // network requests the backend sent for this game: a game served from disk needs no pause

        let identity: Part<Identity> | undefined;
        const errors: string[] = [];
        // What each part answered (ok | empty | unsupported | error | skipped ...), for the one [sync] line per game: a part that
        // answers "nothing" is not an error, so without this a Linux report of "nothing fetched" has no evidence.
        const seen: string[] = [];
        const note = (part: string, res: { parts?: Record<string, { status?: string; source?: string }> }) => {
            const p = res?.parts?.[part];
            seen.push(`${part}=${p?.status ?? "none"}${p?.source ? `(${p.source})` : ""}`);
        };
        const noteError = (part: string, res: { parts?: Record<string, { status?: string; message?: string }> }) => {
            const p = res?.parts?.[part];
            if (p?.status === "error" && p?.message) errors.push(`${part}: ${p.message}`);
        };
        if (route.bucket === "steam-store") {
            let res: { error?: string; requests?: number; parts?: Record<string, any> };
            try {
                res = await deps.backend.ensureFresh(appid, ["identity"], base, BACKGROUND);
            } catch (e) {
                errors.push(`identity: ${String((e as Error)?.message ?? e)}`);
                res = {};
            }
            requests += res.requests ?? (res.parts ? 1 : 0); // an older backend does not say: assume it asked
            if (pausedIn(res as never)) return { stop: true, done: false, errors, requests, until: pausedUntil(res as never) };
            if (res.error) errors.push(`identity: ${res.error}`);
            identity = res.parts?.identity as Part<Identity> | undefined;
            noteError("identity", res as never);
            note("identity", res as never);
        }

        // A Steam match's own metadata is read from Steam when its page is opened (never persisted), so
        // only a shortcut without one needs the IGDB / ScreenScraper tier. One part per call: the Lua host
        // serves one call at a time, so shorter calls let a page's call in between (ADR-0060).
        const native = identity?.data?.native;
        const parts: ("metadata" | "achievements")[] = native ? ["achievements"] : ["metadata", "achievements"];
        for (const part of parts) {
            let res: { error?: string; requests?: number; parts?: Record<string, any> };
            try {
                res = await deps.backend.ensureFresh(appid, [part], { ...base, identity }, BACKGROUND);
            } catch (e) {
                errors.push(`${part}: ${String((e as Error)?.message ?? e)}`);
                res = {};
            }
            requests += res.requests ?? (res.parts ? 1 : 0); // an older backend does not say: assume it asked
            if (pausedIn(res as never)) return { stop: true, done: false, errors, requests, until: pausedUntil(res as never) };
            if (res.error) errors.push(`${part}: ${res.error}`);
            noteError(part, res as never);
            note(part, res as never);
        }
        if (deps.artwork) {
            try {
                const art = (await deps.artwork.ensure(appid, route, identity, BACKGROUND)) as { status?: string; data?: { source?: string } } | undefined;
                seen.push(`artwork=${art?.status ?? "none"}${art?.data?.source ? `(${art.data.source})` : ""}`);
            } catch (e) {
                errors.push(`artwork: ${String((e as Error)?.message ?? e)}`);
            }
        }
        if (errors.length === 0) {
            deps.report?.(
                `sync game "${item.name}": bucket=${route.bucket}, web=${base.allowWeb ? "on" : "off"}, screenscraper=${base.allowScreenscraper ? "on" : "off"}, ${seen.join(", ") || "no parts"}${requests === 0 ? ", served from disk" : ""}`,
            );
        }
        return { stop: false, done: true, errors, requests };
    }

    async function startSync(options?: { forceAll?: boolean; onlyAppids?: number[]; reason?: string }): Promise<void> {
        const reason = options?.reason ?? "sync";
        if (running) {
            const only = options?.onlyAppids ? new Set(options.onlyAppids) : null;
            if (!pending) pending = { forceAll: options?.forceAll === true, only, waiters: [], reason };
            else {
                pending.forceAll ||= options?.forceAll === true;
                pending.only = pending.only && only ? new Set([...pending.only, ...only]) : null;
                pending.reason = reason;
            }
            // A per-game scan (audit panel) resolves when its follow-up run ends; plain requests are debounced re-runs.
            if (!only) return;
            return new Promise<void>((resolve) => pending!.waiters.push(resolve));
        }
        running = true;
        const force = options?.forceAll === true;
        try {
            await deps.ready();

            // Startup is strictly count-only (ADR-0086, plan § 1 decision 6): reads shortcuts, applies rules, reports counts, fetches nothing.
            if (reason === "startup") {
                const all = deps.shortcuts();
                const inScope = all.filter((s) => deps.isAllowed(s.appid as ShortcutId));
                const n = all.length;
                const a = inScope.length;
                const b = n - a;
                let c = 0;
                let d = 0;
                if (deps.backend.libraryScan) {
                    const collections: Record<string, string[]> = {};
                    if (deps.collectionsOf) {
                        for (const s of all) {
                            const names = deps.collectionsOf(s.appid);
                            if (names?.length) collections[String(s.appid)] = names;
                        }
                    }
                    const scan = await deps.backend.libraryScan(collections, { lane: "background" }).catch(() => undefined);
                    const gamesMap = new Map((scan?.games ? asList<SetupGame>(scan.games) : []).map((g) => [g.appid, g]));
                    for (const s of inScope) {
                        const g = gamesMap.get(s.appid);
                        if (g && askOf(g) === "done") d++;
                        else c++;
                    }
                } else if (deps.needsFetch) {
                    for (const s of inScope) {
                        if (deps.needsFetch(s.appid as ShortcutId)) c++;
                        else d++;
                    }
                } else {
                    c = a;
                }
                deps.report?.(`startup: ${n} detected, ${a} in scope, ${b} out, ${c} need you, ${d} set up`);
                setProgress({ isSyncing: false, phase: "idle", total: 0, current: 0, failed: 0 });
                return;
            }

            // Library Setup (ADR-0086): until the user has run it nothing is fetched, and no game is marked known (it
            // would drop out of the "new games" count unfetched). An answer we cannot read is no gate (fail open).
            const setup = await deps.backend.getSetupState(BACKGROUND).catch(() => undefined);
            // A run over the whole library also waits for onboarding (finished or skipped), even for an install that held data
            // before Library Setup existed; a per-game run (the setup window, the audit panel) only needs the consent.
            if (setup?.done === false || (setup?.onboarded === false && !options?.onlyAppids)) {
                logger.info("Ingest: Library Setup has not run yet; nothing is fetched.");
                deps.report?.(`sync skip (${reason}): setup not run`);
                setProgress({ isSyncing: false, phase: "idle", total: 0, current: 0, failed: 0 });
                return;
            }

            let items: { appid: number; name: string }[];
            let newCount = 0,
                missingCount = 0;
            if (force || options?.onlyAppids) {
                const only = options?.onlyAppids ? new Set(options.onlyAppids) : null;
                items = deps.shortcuts().filter((s) => (!only || only.has(s.appid)) && deps.isAllowed(s.appid as ShortcutId));
            } else {
                const res = await deps.backend.getNewShortcuts(BACKGROUND);
                const newItems = asList<{ appid: number; name: string }>(res?.shortcuts).filter(
                    (s) => s && typeof s.appid === "number" && deps.isAllowed(s.appid as ShortcutId),
                );
                const newIds = new Set(newItems.map((i) => i.appid));
                const missingItems = deps.needsFetch
                    ? deps.shortcuts().filter(
                          (s) =>
                              !newIds.has(s.appid) &&
                              deps.isAllowed(s.appid as ShortcutId) &&
                              deps.needsFetch!(s.appid as ShortcutId),
                      )
                    : [];
                newCount = newItems.length;
                missingCount = missingItems.length;
                items = [...newItems, ...missingItems];
            }

            if (items.length === 0) {
                setProgress({ isSyncing: false, phase: "idle", total: 0, current: 0, failed: 0 });
                // Why nothing: games the routing rules leave out are never fetched (ADR-0089) and used to vanish from the log.
                const all = deps.shortcuts();
                const out = all.filter((s) => !deps.isAllowed(s.appid as ShortcutId));
                const names = out.slice(0, 5).map((s) => `"${s.name}"`).join(", ");
                deps.report?.(
                    `sync idle (${reason}): nothing to walk (${all.length} shortcuts: ${out.length} outside the routing rules${out.length ? ` [${names}${out.length > 5 ? ", ..." : ""}]` : ""}, ${all.length - out.length} already fetched; ${deps.scopeNote?.() ?? "scope unknown"})`,
                );
                return;
            }

            logger.info(`Ingest: ${items.length} shortcut(s)${force ? " (forced)" : ""}...`);
            deps.report?.(
                force || options?.onlyAppids
                    ? `sync start (${reason}, forced): ${items.length} games`
                    : `sync start (${reason}): ${items.length} to walk (${newCount} new, ${missingCount} missing)`,
            );
            setProgress({ isSyncing: true, total: items.length, current: 0, currentGame: items[0]?.name ?? "", phase: "scraping", failed: 0 });

            let walked = 0;
            let failed = 0;
            let skipped = 0;
            for (const [i, item] of items.entries()) {
                walked++;
                setProgress({ current: i + 1, currentGame: item.name, failed });
                let outcome: Awaited<ReturnType<typeof ingestOne>> = { stop: false, done: false, errors: [] as string[], requests: 1 };
                try {
                    outcome = await ingestOne(item, force);
                    // A rate limit (429) is a pause of about a minute: wait it out and ask again, instead of ending the run
                    // with most games unfetched (the 218-game run stopped at game 1 and left 159 without achievements).
                    for (let waits = 0; outcome.stop && outcome.until && waits < 15; waits++) {
                        const wait = Math.min(120, Math.max(1, Math.ceil(outcome.until - Date.now() / 1000) + 1));
                        deps.report?.(`sync waiting ${wait}s for a rate limit to end (${walked - 1} of ${items.length} walked)`);
                        setProgress({ currentGame: `${item.name} (waiting for a rate limit to end)` });
                        await deps.sleep(wait * 1000);
                        outcome = await ingestOne(item, force);
                    }
                } catch (e) {
                    outcome = { stop: false, done: false, errors: [String((e as Error)?.message ?? e)], requests: 1 };
                }
                if (outcome.errors.length > 0) {
                    failed++;
                    setProgress({ failed });
                    deps.report?.(`sync game "${item.name}": ${outcome.errors.join("; ")}`);
                }
                if (outcome.stop) {
                    deps.report?.(`sync paused (${reason}): a source is rate-limited; stops at ${item.name}, resumes next run`);
                    logger.warn("A source is paused (rate limit or repeated errors); ingest stops and resumes next run.");
                    break;
                }
                if (outcome.done) {
                    deps.onDone?.(item.appid as ShortcutId);
                    await deps.backend.markKnown([item.appid], BACKGROUND).catch(() => undefined);
                }

                // Polite pause only after a game that sent requests; one served from disk costs nothing.
                if (outcome.requests > 0) await deps.sleep(PAUSE_MS);
                else skipped++;
            }
            // Close the backend's batched achievements file (also after a pause or a stop).
            await deps.backend.endBatch?.(BACKGROUND)?.catch(() => undefined);

            setProgress({ isSyncing: false, phase: "complete", failed });
            deps.report?.(`sync done (${reason}): walked ${walked} of ${items.length}${skipped > 0 ? ` (${skipped} needed no request)` : ""}${failed > 0 ? `, ${failed} failed` : ""}`);
            // Back to idle after a few seconds.
            const idle = setTimeout(() => {
                if (!running) setProgress({ phase: "idle" });
            }, 5000) as unknown as { unref?: () => void };
            idle.unref?.(); // never hold a Node test process open
        } catch (e) {
            logger.error("Ingest failed:", e);
            deps.report?.(`sync error (${reason}): ${String((e as Error)?.message ?? e)}`);
            setProgress({ isSyncing: false, phase: "idle", failed: 0 });
        } finally {
            running = false;
            if (pending) {
                const next = pending;
                pending = null;
                const again = { forceAll: next.forceAll, onlyAppids: next.only ? [...next.only] : undefined, reason: next.reason };
                (deps.schedule ?? ((fn, ms) => void setTimeout(fn, ms)))(() => void startSync(again).finally(() => next.waiters.forEach((w) => w())), 1000);
            }
        }
    }

    return {
        startSync,
        triggerSync(delayMs = 500, reason = "sync") {
            if (debounce) clearTimeout(debounce);
            debounce = setTimeout(() => {
                debounce = null;
                void startSync({ reason });
            }, delayMs);
        },
        markStale,
        staleCount: () => staleCounter,
        onStaleChange(fn) {
            staleListeners.add(fn);
            return () => staleListeners.delete(fn);
        },
        resetStale,
        getSyncProgress: () => progress,
        onSyncProgress(fn) {
            listeners.add(fn);
            return () => listeners.delete(fn);
        },
    };
}
