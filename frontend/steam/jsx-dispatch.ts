// The per-element work of the shared jsx patch (jsx-hook.ts), pure and with no imports, so tests run it directly.
//
// 0.7.6 (guardrail 26): the plugin had seven separate jsx wrappers (native links, community x2, properties, captured
// activity x2, the gamepad appid sensor). Each was its own SDK patch, so every element Steam created went through seven
// call layers and seven argument arrays. Now one patch calls the handlers in a loop. The order is the chain's: the last one
// registered was the outermost wrapper and ran first, so the loop goes from the newest to the oldest, and a replacement type
// is what the next (inner) handler sees, as it was.

export interface JsxHandler {
    observe?: (type: unknown, props: unknown) => void;
    replaceType?: (type: unknown, props: unknown) => unknown;
    /** A handler that threw: counted, never rethrown (one surface must not break every element). */
    errors: number;
}

/**
 * Run every handler for one element. Returns the type to create it with, or `undefined` when no handler replaced it (the
 * caller then lets the original run untouched).
 */
export function dispatchJsx(handlers: readonly JsxHandler[], type: unknown, props: unknown): unknown {
    let current = type;
    let replaced = false;
    for (let i = handlers.length - 1; i >= 0; i--) {
        const h = handlers[i]!;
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
        } catch {
            h.errors++;
        }
    }
    return replaced ? current : undefined;
}
