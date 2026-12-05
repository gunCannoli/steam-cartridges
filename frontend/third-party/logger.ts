// One prefix for every line this plugin writes to Steam's JS console (SharedJSContext). Warnings and errors also go to the
// plugin's log file through the backend (`[ui]` lines): testers send that file, not Steam's console. Never throws.
import { backend } from "./backend";

const PREFIX = "[steam-cartridges:tp]";
/** The same message is sent once (a poll that fails every tick must not fill the file). Events and problems have their own
 *  budgets, so a busy session of notes never hides a later error; the file says once when a budget runs out. */
const sent = new Set<string>();
const LIMIT = { info: 150, warn: 300, error: 300 } as const;
const used = { info: 0, warn: 0, error: 0 };
const told = { info: false, warn: false, error: false };

function text(args: unknown[]): string {
    return args
        .map((a) => (a instanceof Error ? `${a.name}: ${a.message}` : typeof a === "string" ? a : (() => { try { return JSON.stringify(a); } catch { return String(a); } })()))
        .join(" ")
        .slice(0, 300);
}

/** A line the backend could not take yet (it answers late in the first seconds of a start: R5's "carried from sign-ins" line was lost
 *  that way) is tried again after 2, 5 and 15 s; the session's lost count is told once, at the end of the last try. */
const RETRY_MS = [2000, 5000, 15000];
let lost = 0;
function send(level: "info" | "warn" | "error", line: string, attempt: number): void {
    const failed = () => {
        if (attempt < RETRY_MS.length) {
            setTimeout(() => send(level, line, attempt + 1), RETRY_MS[attempt]);
            return;
        }
        lost++;
        console.warn(PREFIX, `log line not written after ${attempt + 1} tries (${lost} lost this session):`, line.slice(0, 120));
    };
    void backend.storeLogLine(level, line).then(() => undefined, failed); // ok:false is the backend's own 800-line cap: not retried
}

function toFile(level: "info" | "warn" | "error", args: unknown[]): void {
    try {
        const line = text(args);
        if (!line || sent.has(line)) return;
        if (used[level] >= LIMIT[level]) {
            if (!told[level]) {
                told[level] = true;
                void backend.storeLogLine("warn", `[log] ${LIMIT[level]} ${level} lines this session: later ones only in Steam's console`).catch(() => undefined);
            }
            return;
        }
        sent.add(line);
        used[level]++;
        void send(level, line, 0);
    } catch {
        // logging never breaks the caller
    }
}

export const logger = {
    /** An event for the log file as well as the console. Counts, booleans and ids only: never a title, a path or a name. */
    note: (...args: unknown[]) => {
        console.log(PREFIX, ...args);
        toFile("info", args);
    },
    info: (...args: unknown[]) => console.log(PREFIX, ...args),
    warn: (...args: unknown[]) => {
        console.warn(PREFIX, ...args);
        toFile("warn", args);
    },
    error: (...args: unknown[]) => {
        console.error(PREFIX, ...args);
        toFile("error", args);
    },
};
