// The settings, flattened to yes/no and numbers only (never a key, a name or a path), written into the plugin's own log file
// (<Steam>/millennium/config/steam-cartridges-third-party/steam-cartridges-third-party.log) at start-up and after each change,
// so a tester sends that one file and nothing else. There is no button: the settings panel stays clean.
import { backend } from "./backend";
import { setting } from "./settings/current";
import { MORE_STORE_IDS } from "./settings/defaults";

/** The settings as `name=yes/no|number` pairs (pure over `setting`). */
export function settingsSummary(get: (k: any) => any = setting): Record<string, boolean | number> {
    const out: Record<string, boolean | number> = {};
    const services = get("services") ?? {};
    out["services.epic"] = services.epicEnabled === true;
    for (const k of ["autoAddInstalled", "autoAddEpicGames", "muteStoreNotifications", "installedOnly", "hideNoise", "skipOnSteam", "fillFromSources", "epicOverlayWorkaround", "epicHandedOver", "enhanceOwnShortcuts"]) {
        out[k] = get(k) === true;
    }
    return out;
}

/** Start-up: the backend writes its [report] block (build, OS, every store, sign-ins) and these settings. */
export function logReport(): void {
    void backend.storeLogReport(settingsSummary(), true, "base").catch(() => undefined);
    // The per-store scans read every launcher's files (seconds on a cold start): a minute later, one store per background call
    // so view-lane EnsureFresh calls can always interleave between stores (ADR-0060 / Issue #16).
    setTimeout(() => {
        const summary = settingsSummary();
        for (const id of MORE_STORE_IDS) {
            void backend.storeLogReport(summary, true, `store:${id}`).catch(() => undefined);
        }
    }, 60_000);
}

let lastLogged = "";
let timer: ReturnType<typeof setTimeout> | undefined;
/** A setting changed: one "settings changed:" line a moment later, only when the yes/no summary really differs. */
export function logSettingsChanged(): void {
    if (timer) clearTimeout(timer);
    timer = setTimeout(() => {
        const summary = settingsSummary();
        const text = JSON.stringify(summary);
        if (text === lastLogged) return;
        lastLogged = text;
        void backend.storeLogReport(summary, false).catch(() => undefined);
    }, 2000);
}

/** Remember the start-up summary so the first change is compared with it. */
export function noteLoggedSettings(): void {
    lastLogged = JSON.stringify(settingsSummary());
}
