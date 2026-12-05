// Self-heal (ADR-0118, 0.3.0). 0.2.x added every Xbox game an account owned as a greyed-out shortcut (a Game Pass account:
// hundreds), and their achievement sets carried full-size Xbox art that Steam Cartridges 0.7.4-0.7.5 downloaded at every
// start (8thhood, 2026-11-28: 4-5 GB in Steam's browser cache, a laggy client). Third Party now manages installed games only,
// so at start it takes out of the library again the shortcuts it made itself for Xbox games that are not installed.
//
// Only those, by every sign there is:
//   - the backend (store_service.heal_plan): recorded as made by this plugin, an Xbox kind, still starts an Xbox package, the
//     package the record names, not installed by a registry read that worked;
//   - here (`healVerdict`): a shortcut, never played, not renamed, not a favourite and in no collection of the user's own.
//     Anything the user touched stays. When the collections cannot be read, nothing is removed.
// Each removed one is written to removed_shortcuts.json first (heal_backup.lua); a backup that fails removes nothing.
import { toUnsigned } from "../kernel/appid";
import { backend, type HealCandidate } from "./backend";
import { logger } from "./logger";
import { PROVIDER_ID } from "./push";
import { forgetReported } from "./install-state";
import { setting } from "./settings/current";
import { healVerdict, isOwnCollection } from "./heal-policy";

export { healVerdict, isOwnCollection, type HealVerdict } from "./heal-policy";

const PACE_MS = 100;
/** Guardrail 26: removals per start (paced); the rest are taken at the next start. */
export const MAX_REMOVALS = 1000;

/** appid -> in a user's own collection (Favorites included, dynamic ones not), or undefined when the collections cannot be read. */
function userCollectionMembers(): Set<number> | undefined {
    try {
        const store = (window as any).collectionStore;
        const all: any[] = Array.isArray(store?.userCollections) ? store.userCollections : [];
        if (all.length === 0) return undefined;
        const ownIds = new Set(Object.values((setting("ownCollections") ?? {}) as Record<string, string>).map(String));
        const out = new Set<number>();
        for (const c of all) {
            if (!c || c.bIsDynamic === true || isOwnCollection(c, ownIds)) continue;
            const apps = Array.isArray(c.allApps) ? c.allApps : undefined;
            if (!apps) return undefined; // a shape we do not know: be careful, remove nothing
            for (const a of apps) if (a && typeof a.appid === "number") out.add(toUnsigned(a.appid) ?? 0);
        }
        return out;
    } catch {
        return undefined;
    }
}

/**
 * Remove shortcuts this plugin made, with every guard (`healVerdict`) and the backup first. The one path for any removal: the
 * start-up heal and the sync's "uninstalled" removal both go through it (ADR-0118). `tag` names the log line. Never throws.
 */
export async function removeGuarded(candidates: HealCandidate[], tag: "heal" | "sync"): Promise<number> {
    return (await removeWithGuards(candidates, tag)).removed;
}

interface Outcome {
    removed: number;
    /** Every candidate was decided (removed, or kept for a reason the user gave): nothing is left for a later start. */
    complete: boolean;
}

async function removeWithGuards(candidates: HealCandidate[], tag: "heal" | "sync"): Promise<Outcome> {
    try {
        if (candidates.length === 0) return { removed: 0, complete: true };
        const apps = (window as any).SteamClient?.Apps;
        if (typeof apps?.RemoveShortcut !== "function") {
            logger.warn(`[${tag}] candidates=${candidates.length} removed=0 reason=no-remove-api`);
            return { removed: 0, complete: false };
        }
        const members = userCollectionMembers();
        if (!members) {
            logger.warn(`[${tag}] candidates=${candidates.length} removed=0 reason=collections-unreadable (nothing is removed without them)`);
            return { removed: 0, complete: false };
        }
        const kept: Record<string, number> = {};
        const go: HealCandidate[] = [];
        for (const c of candidates) {
            const id = toUnsigned(c.appid) ?? 0;
            const overview = (window as any).appStore?.GetAppOverviewByAppID?.(id);
            const v = healVerdict(c, overview, members.has(id));
            if (v === "remove") go.push(c);
            else kept[v] = (kept[v] ?? 0) + 1;
        }
        const keptText = Object.keys(kept).sort().map((k) => `${k}=${kept[k]}`).join(" ") || "none";
        if (go.length === 0) {
            logger.note(`[${tag}] candidates=${candidates.length} removed=0 kept (${keptText})`);
            return { removed: 0, complete: true };
        }
        const later = go.length > MAX_REMOVALS ? go.length - MAX_REMOVALS : 0;
        if (later > 0) go.length = MAX_REMOVALS;
        const backup = await backend.storeHealBackup(go).catch(() => undefined);
        if (backup?.ok !== true) {
            logger.warn(`[${tag}] candidates=${candidates.length} removed=0 reason=backup-failed kept (${keptText})`);
            return { removed: 0, complete: false };
        }
        let removed = 0;
        let failed = 0;
        const core = (window as any).SteamCartridges;
        for (const c of go) {
            const id = toUnsigned(c.appid) ?? 0;
            try {
                apps.RemoveShortcut(id);
                forgetReported(id);
                // awaited: the made list must be written before anything else happens (a restart right after lost it)
                await backend.storeShortcutRemoved(id).catch(() => undefined);
                await core?.forgetGame?.(id, { providerId: PROVIDER_ID })?.catch?.(() => undefined);
                removed++;
            } catch {
                failed++;
            }
            await new Promise((r) => setTimeout(r, PACE_MS));
        }
        logger.note(`[${tag}] candidates=${candidates.length} removed=${removed} failed=${failed} kept (${keptText})${later > 0 ? ` next-start=${later}` : ""} backup=removed_shortcuts.json`);
        return { removed, complete: later === 0 && failed === 0 };
    } catch (err) {
        logger.warn(`[${tag}] removal stopped:`, err);
        return { removed: 0, complete: false };
    }
}

/**
 * The heal's version. It runs once per version: when it finished cleanly, the backend records this number
 * (heal_state.json in the plugin's own folder) and later starts skip it, with no scan at all. A release that needs another
 * pass raises the number. A run that could not finish (the Xbox scan failed, the collections could not be read, the backup
 * failed, the per-start cap) records nothing, so the next start tries again.
 */
export const HEAL_VERSION = 1;

let ran = false;

/** Once per heal version (and at most once per start), after Steam's collections loaded. Never throws. */
export async function runHeal(): Promise<number> {
    if (ran) return 0;
    ran = true;
    try {
        const state = await backend.storeHealState().catch(() => undefined);
        if (!state) {
            logger.warn("[heal] state not read: not run, tried again next start");
            return 0;
        }
        const done = Number(state.version) || 0;
        if (done >= HEAL_VERSION) {
            logger.note(`[heal] done before (version ${done}): not run`);
            return 0;
        }
        const plan = await backend.storeHealPlan().catch(() => undefined);
        if (!plan) {
            logger.warn("[heal] no plan from the backend: tried again next start");
            return 0;
        }
        const candidates = Array.isArray(plan.candidates) ? plan.candidates : [];
        // a failed Xbox read proves nothing: the next start tries again; off Windows there is nothing to heal (recorded)
        let outcome: Outcome;
        if (plan.reason === "xbox-scan-failed") outcome = { removed: 0, complete: false };
        else if (candidates.length === 0) outcome = { removed: 0, complete: true };
        else outcome = await removeWithGuards(candidates, "heal");
        const why = plan.reason ? ` reason=${plan.reason}` : "";
        if (outcome.complete) {
            const ok = (await backend.storeHealDone(HEAL_VERSION, outcome.removed).catch(() => undefined))?.ok === true;
            logger.note(`[heal] version ${HEAL_VERSION} complete removed=${outcome.removed}${why} recorded=${ok}`);
        } else {
            logger.note(`[heal] version ${HEAL_VERSION} not complete${why}: tried again next start`);
        }
        return outcome.removed;
    } catch (err) {
        logger.warn("[heal] stopped:", err);
        return 0;
    }
}
