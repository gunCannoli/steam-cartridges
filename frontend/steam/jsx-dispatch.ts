// The per-element work of the shared jsx patch (jsx-hook.ts), pure and with no imports, so tests run it directly.
//
// 0.7.6 (guardrail 26): the plugin had seven separate jsx wrappers (native links, community x2, properties, captured
// activity x2, the gamepad appid sensor). Each was its own SDK patch, so every element Steam created went through seven
// call layers and seven argument arrays. Now one patch calls the handlers in a loop. The order is the chain's: the last one
// registered was the outermost wrapper and ran first, so the loop goes from the newest to the oldest, and a replacement type
// is what the next (inner) handler sees, as it was.
//
// 0.8.7 (ADR-0136): after a Steam update a handler can meet elements it was not written for. One that keeps throwing, or that turns
// slow, is switched off for the session and says so once, so it can neither freeze Steam nor fail in silence.

export interface JsxHandler {
    label?: string;
    observe?: (type: unknown, props: unknown) => void;
    replaceType?: (type: unknown, props: unknown) => unknown;
    /** A handler that threw: counted, never rethrown (one surface must not break every element). */
    errors: number;
    /** Switched off until Steam restarts, and why. */
    off?: string;
    /** Slow samples in the current window. */
    slow?: number;
    slowSince?: number;
}

/** Throws before a handler is switched off. */
export const ERROR_LIMIT = 20;
/** One element in this many is timed: reading the clock for each would cost more than the handlers. */
export const SAMPLE_EVERY = 32;
/** A handler does a few property reads (microseconds). A sample over this is slow. */
export const SLOW_MS = 4;
/** This many slow samples within SLOW_WINDOW_MS (about 300 slow elements, over a second of Steam's time) switch it off. */
export const SLOW_LIMIT = 10;
export const SLOW_WINDOW_MS = 10_000;

export interface Trouble {
    handler: JsxHandler;
    err?: unknown;
    /** Set when the handler was switched off now. */
    off?: string;
}

let tick = 0;
let onTrouble: ((t: Trouble) => void) | undefined;

/** Told the first error of each handler and every switch-off. */
export function onJsxTrouble(fn: ((t: Trouble) => void) | undefined): void {
    onTrouble = fn;
}

function tell(t: Trouble): void {
    try {
        onTrouble?.(t);
    } catch {
        /* the log never breaks an element */
    }
}

function threw(h: JsxHandler, err: unknown): void {
    h.errors++;
    if (h.errors >= ERROR_LIMIT) {
        h.off = `threw ${h.errors} times`;
        tell({ handler: h, err, off: h.off });
    } else if (h.errors === 1) tell({ handler: h, err });
}

function wasSlow(h: JsxHandler, now: number): void {
    if (h.slowSince === undefined || now - h.slowSince > SLOW_WINDOW_MS) {
        h.slowSince = now;
        h.slow = 0;
    }
    h.slow = (h.slow ?? 0) + 1;
    if (h.slow < SLOW_LIMIT || h.off) return;
    h.off = `too slow (${h.slow} of the timed elements took over ${SLOW_MS} ms within ${SLOW_WINDOW_MS / 1000} s)`;
    tell({ handler: h, off: h.off });
}

/**
 * Run every handler for one element. Returns the type to create it with, or `undefined` when no handler replaced it (the
 * caller then lets the original run untouched).
 */
export function dispatchJsx(handlers: readonly JsxHandler[], type: unknown, props: unknown, clock: () => number = () => performance.now()): unknown {
    let current = type;
    let replaced = false;
    const timed = ++tick % SAMPLE_EVERY === 0;
    for (let i = handlers.length - 1; i >= 0; i--) {
        const h = handlers[i]!;
        if (h.off !== undefined) continue;
        const start = timed ? clock() : 0;
        try {
            if (h.replaceType) {
                const r = h.replaceType(current, props);
                if (r !== undefined) {
                    current = r;
                    replaced = true;
                }
            } else if (h.observe) {
                h.observe(current, props);
            }
        } catch (err) {
            threw(h, err);
        }
        if (timed) {
            const end = clock();
            if (end - start > SLOW_MS) wasSlow(h, end);
        }
    }
    return replaced ? current : undefined;
}
