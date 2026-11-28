// The load watchdog (0.7.6, ADR-0119; guardrail 26). 0.7.4-0.7.5 downloaded 4-5 GB at every start and made Steam lag, and no
// line in the log said so: the backend counts only its own requests. This sensor watches what Steam's main window (where
// every plugin's frontend runs) loads and how long its main thread is blocked, a minute at a time, through the browser's own
// PerformanceObserver. When a minute stays over a limit twice in a row, the plugin's background work is paused for the rest of
// the session (the `onTrip` callbacks) and one line says why. Counts only: never a URL, a host or a name.
//
// The numbers include Steam's own loads (scrolling a big library loads many pictures), so the limits are far above a normal
// minute, and a trip pauses only this plugin's background work: a false trip costs nothing but grey icons for the session.

export interface WatchdogLimits {
    /** Resources (pictures, scripts, fetches) the window loaded in one minute. */
    resourcesPerMin: number;
    /** Bytes those loads moved in one minute, where the browser reports it. */
    bytesPerMin: number;
    /** Milliseconds of main-thread tasks longer than 50 ms, in one minute (Steam's lag). */
    longTaskMsPerMin: number;
    /** Minutes in a row over a limit before it trips. */
    minutesOver: number;
}

// Calibrated 2026-11-28: a normal start here peaks at 250 resources/min; 0.7.4's flood was ~520/min (5 MB pictures at
// ~43 MB/s). Steam reports no size for most cross-origin loads (MB/min=0 here), so the count is what catches a flood.
export const LIMITS: WatchdogLimits = {
    resourcesPerMin: 450,
    bytesPerMin: 200 * 1024 * 1024,
    longTaskMsPerMin: 20_000,
    minutesOver: 2,
};

export interface Minute {
    resources: number;
    bytes: number;
    longTaskMs: number;
}

/** Which limit a minute is over, or undefined (pure). */
export function overLimit(m: Minute, limits: WatchdogLimits = LIMITS): "resources" | "bytes" | "long-tasks" | undefined {
    if (m.bytes > limits.bytesPerMin) return "bytes";
    if (m.resources > limits.resourcesPerMin) return "resources";
    if (m.longTaskMs > limits.longTaskMsPerMin) return "long-tasks";
    return undefined;
}

/** Trip after `minutesOver` minutes in a row over a limit (pure over the last minutes, newest last). */
export function shouldTrip(minutes: Minute[], limits: WatchdogLimits = LIMITS): string | undefined {
    if (minutes.length < limits.minutesOver) return undefined;
    const last = minutes.slice(-limits.minutesOver);
    const reasons = last.map((m) => overLimit(m, limits));
    return reasons.every((r) => r !== undefined) ? reasons[reasons.length - 1] : undefined;
}

export interface WatchdogDeps {
    log(message: string): void;
    /** Pause the plugin's background work for this session. */
    onTrip: Array<() => void>;
    win?: any;
}

const MB = (b: number) => Math.round(b / (1024 * 1024));

/** Start watching. Never throws; on a Steam without PerformanceObserver it says so once and does nothing. */
export function installWatchdog(d: WatchdogDeps, limits: WatchdogLimits = LIMITS): void {
    try {
        const w = d.win ?? (globalThis as any);
        const PO = w.PerformanceObserver;
        if (typeof PO !== "function") {
            d.log("watchdog: no PerformanceObserver in this Steam: not watching");
            return;
        }
        let cur: Minute = { resources: 0, bytes: 0, longTaskMs: 0 };
        const history: Minute[] = [];
        let tripped = false;
        const peak: Minute = { resources: 0, bytes: 0, longTaskMs: 0 };
        let minutes = 0;
        let longTasks = true;

        new PO((list: any) => {
            for (const e of list.getEntries()) {
                cur.resources++;
                cur.bytes += Number(e.transferSize) || Number(e.encodedBodySize) || 0;
            }
        }).observe({ type: "resource", buffered: false });
        try {
            new PO((list: any) => {
                for (const e of list.getEntries()) cur.longTaskMs += Number(e.duration) || 0;
            }).observe({ type: "longtask", buffered: false });
        } catch {
            longTasks = false;
        }

        const timer = setInterval(() => {
            const m = cur;
            cur = { resources: 0, bytes: 0, longTaskMs: 0 };
            history.push(m);
            if (history.length > 10) history.shift();
            minutes++;
            peak.resources = Math.max(peak.resources, m.resources);
            peak.bytes = Math.max(peak.bytes, m.bytes);
            peak.longTaskMs = Math.max(peak.longTaskMs, m.longTaskMs);
            const peaks = `peak resources/min=${peak.resources} MB/min=${MB(peak.bytes)} long-tasks ms/min=${Math.round(peak.longTaskMs)}${longTasks ? "" : " (long tasks not reported)"}`;
            // the sensor: one line after 5 minutes, then one each 30 minutes
            if (minutes === 5 || minutes % 30 === 0) d.log(`watchdog: ${minutes} min, ${peaks}, tripped=${tripped}`);
            if (tripped) return;
            const reason = shouldTrip(history, limits);
            if (!reason) return;
            tripped = true;
            d.log(
                `watchdog: trip reason=${reason} for ${limits.minutesOver} minutes (last minute resources=${m.resources} MB=${MB(m.bytes)} ` +
                    `long-tasks ms=${Math.round(m.longTaskMs)}; Steam's own loads count too): the plugin's background work is paused until Steam restarts`,
            );
            for (const fn of d.onTrip) {
                try {
                    fn();
                } catch {
                    /* the next one still runs */
                }
            }
        }, 60_000);
        (timer as any)?.unref?.();
    } catch {
        // a sensor never breaks the plugin's start
    }
}
