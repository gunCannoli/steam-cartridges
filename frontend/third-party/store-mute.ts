// Mute Steam's notifications while a store game runs (ADR-0065, setting "muteStoreNotifications", off by default; one switch for
// every store since 2026-11-19: each store shows its own toast on its games). Xbox games get no Steam overlay, so Steam's toasts
// pop on the desktop over the game (or behind it in Big Picture); the other stores' games are muted for the time Steam reports
// them running.
//
// Start: Steam reports a shortcut running and the backend says it is a game of a store.
// End:   Steam no longer reports it running and no process runs from the game's package folder. A UWP game (U0,
//        ADR-0058) runs under Steam's tree, so Steam's state alone is right; a GDK game is opened through Explorer
//        and leaves Steam's tree within seconds (launch-tracking plan F18), so the backend checks its folder every
//        POLL_MS, and a launch that never shows a process is given START_GRACE_MS before it counts as over.
import { backend } from "./backend";
import { onLaunched, onQuit } from "./lifecycle";
import { logger } from "./logger";
import { onSettingChange, setting } from "./settings/current";
import { setToastsMuted } from "./toast-mute";

const SETTING = "muteStoreNotifications" as const;
const POLL_MS = 15_000;
const START_GRACE_MS = 90_000;

interface Session {
    steamRunning: boolean;
    startedAt: number;
    seen: boolean;
}

const sessions = new Map<number, Session>();
let enabled = false;
let timer: number | undefined;
let polling = false;

function update(): void {
    const on = enabled && sessions.size > 0;
    setToastsMuted(on);
    if (on && timer === undefined) timer = window.setInterval(() => void poll(), POLL_MS);
    if (!on && timer !== undefined) {
        window.clearInterval(timer);
        timer = undefined;
    }
}

async function poll(): Promise<void> {
    if (polling) return;
    polling = true;
    try {
        for (const [appid, s] of [...sessions]) {
            const r = await backend.storeRunning(appid).catch(() => undefined);
            if (r?.running) {
                s.seen = true;
                continue;
            }
            if (r === undefined || s.steamRunning) continue; // a failed call keeps the mute; Steam still runs it
            if (s.seen || Date.now() - s.startedAt > START_GRACE_MS) sessions.delete(appid);
        }
    } finally {
        polling = false;
        update();
    }
}

async function onLifetime(appid: number, running: boolean): Promise<void> {
    const known = sessions.get(appid);
    if (!running) {
        if (known) {
            known.steamRunning = false;
            void poll();
        }
        return;
    }
    if (!enabled) return;
    if (known) {
        known.steamRunning = true;
        return;
    }
    const r = await backend.storeRunning(appid).catch(() => undefined);
    if (!r?.store) return;
    // Only Xbox leaves Steam's process tree (its "running" is checked by folder); any other store's game is over when Steam says so.
    logger.note(`[mute] store game started kind=${r.kind ?? "?"} appid=${appid}`);
    sessions.set(appid, { steamRunning: true, startedAt: Date.now(), seen: r.kind !== "xbox" || r.running === true });
    update();
}

function setEnabled(on: unknown): void {
    enabled = on === true;
    if (!enabled) sessions.clear();
    update();
}

let installed = false;

/** Needs installLifecycle() and startSettings() (index.tsx). */
export function installStoreMute(): void {
    if (installed) return;
    installed = true;
    setEnabled(setting(SETTING));
    onSettingChange((key) => {
        if (key === SETTING) setEnabled(setting(SETTING));
    });
    onLaunched((appid) => void onLifetime(appid, true));
    onQuit((appid) => void onLifetime(appid, false));
}
