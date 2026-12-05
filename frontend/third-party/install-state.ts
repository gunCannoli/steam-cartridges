// Store games that are not installed (ADR-0107, store-library plan phase 4). This plugin knows the facts; steam-cartridges
// (extension API 1.3.0) draws Steam's own not-installed state and sends Steam's Install here, which opens the store's page
// (StoreInstallAction). Each tick reports the shortcuts whose store game is gone as not installed, and the ones that came
// back as installed. The core keeps nothing across Steam starts, so the first tick reports everything again.
import { toUnsigned } from "../kernel/appid";
import { backend } from "./backend";
import { logger } from "./logger";
import { PROVIDER_ID } from "./push";

interface CoreInstallApi {
    version?: string;
    reportInstallState?(appid: number, state: { installed: boolean; canInstall?: boolean }, opts: { providerId: string }): Promise<{ ok: boolean }>;
    registerInstallHandler?(handler: { id: string; install(appid: number): Promise<{ ok: boolean }> }): () => void;
}

type Kind = string;

/** appid -> the store and key it was last reported for, and the state. */
const reported = new Map<number, { kind: Kind; key: string; installed: boolean }>();
let handlerOff: (() => void) | undefined;
let warnedOld = false;

/** The core's extension API is older than 1.3.0 (steam-cartridges before 0.7.4-beta): no install state. Pure. */
export function coreTooOld(version: unknown): boolean {
    const m = /^(\d+)\.(\d+)/.exec(String(version ?? ''));
    if (!m) return false;
    const major = Number(m[1]);
    const minor = Number(m[2]);
    return major < 1 || (major === 1 && minor < 3);
}

const core = (): CoreInstallApi | undefined => {
    const api = (window as any).SteamCartridges as CoreInstallApi | undefined;
    if (!api?.reportInstallState || !api?.registerInstallHandler) {
        if (api && !warnedOld) {
            warnedOld = true;
            logger.note(`[install-state] steam-cartridges api=${api.version ?? "?"} cannot draw not-installed games (needs 1.3.0): nothing is greyed out and owned games are not added`);
        }
        return undefined;
    }
    return api;
};

/** Install for our appids opens the store's page. Once per session (the core keeps handlers in memory). */
export function ensureInstallHandler(): boolean {
    if (handlerOff) return true;
    const api = core();
    if (!api) return false;
    handlerOff = api.registerInstallHandler!({
        id: PROVIDER_ID,
        install: async (appid: number) => {
            const r = await backend.storeInstallAction(toUnsigned(appid) ?? 0).catch(() => undefined);
            return { ok: r?.ok === true };
        },
    });
    return true;
}

/** Whether the core can draw it at all (else today's removal stays: guardrail 14). */
export function canGrey(): boolean {
    return core() !== undefined;
}

async function report(appid: number, kind: Kind, key: string, installed: boolean): Promise<void> {
    const api = core();
    if (!api) return;
    const prev = reported.get(appid);
    if (prev && prev.installed === installed && prev.key === key) return;
    const r = await api.reportInstallState!(appid, { installed, canInstall: !installed }, { providerId: PROVIDER_ID }).catch(() => undefined);
    reported.set(appid, { kind, key, installed });
    logger.info(`[store:${kind}] state ${key} installed=${installed} ok=${r?.ok === true}`);
}

/**
 * One tick: `gone` are shortcuts whose store game is not installed (installed_games' `uninstalled`), `present` the
 * shortcuts of installed games. A shortcut we reported not-installed that is present again is reported installed.
 */
export async function reportStates(gone: { kind: Kind; key: string; appid: number }[], present: { kind: Kind; key: string; appid: number }[]): Promise<number> {
    if (!ensureInstallHandler()) return 0;
    let n = 0;
    for (const g of gone) {
        await report(toUnsigned(g.appid) ?? 0, g.kind, g.key, false);
        n++;
    }
    for (const p of present) {
        const prev = reported.get(toUnsigned(p.appid) ?? 0);
        if (prev && prev.installed === false) await report(toUnsigned(p.appid) ?? 0, p.kind, p.key, true);
    }
    return n;
}

/** A shortcut just added for a game that is not installed (Tier 2): report it at once, not a tick later. */
export function reportAdded(appid: number, kind: Kind, key: string): Promise<void> {
    if (!ensureInstallHandler()) return Promise.resolve();
    return report(toUnsigned(appid) ?? 0, kind, key, false);
}

/** Drop an appid from the local reported cache (used when an uninstalled shortcut is removed under `installedOnly`). */
export function forgetReported(appid: number): void {
    reported.delete(toUnsigned(appid) ?? 0);
}

/** Diagnostics for the panel: how many shortcuts are drawn not installed. */
export function notInstalledCount(): number {
    let n = 0;
    for (const r of reported.values()) if (!r.installed) n++;
    return n;
}
