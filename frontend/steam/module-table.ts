// Steam's own code, reachable on both of its bundlers. The one file that touches a bundler's internals.
//
// - webpack (Steam up to 1794536281): a module table; every module's source can be read before it is evaluated.
// - Vite (Steam 1797451042, 2026-12-16): no table and no `webpackChunksteamui`. Millennium (3.7+) serves Steam's chunks with their
//   top-level functions and classes exported under `__millennium_x_<name>` and keeps every chunk's namespace in
//   `MILLENNIUM_API.modules`. A chunk is megabytes, so a whole-module text match means nothing there: match the function itself.
//   Plain instances (`var store = new Store`) are not exported; their class is, and Steam puts most stores on `window`.
//
// NOTHING here resolves by module id, chunk name or minified name: they change with every build (ADR-0005). Match what survives
// minification: method names, the names of a component's props (propNames), localisation tokens. No import, so Node tests it.

export type ModuleSystem = "webpack" | "vite" | "none";

interface WebpackRequire {
    (id: string): unknown;
    m: Record<string, unknown>;
}

const HIDDEN = /^__millennium_(internal|classmap|compat)_/;
/** A lookup walks this list; several run in a row at start-up, so it is kept for a moment (Steam's bindings fill in later). */
const LIST_TTL_MS = 2_000;

let captured: WebpackRequire | undefined;
let list: { at: number; values: unknown[] } | undefined;

function webpackRequire(): WebpackRequire | undefined {
    if (captured) return captured;
    try {
        const chunks = Reflect.get(globalThis, "webpackChunksteamui") as unknown[] | undefined;
        if (!Array.isArray(chunks)) return undefined;
        const key = `__sc_probe_${Date.now()}`;
        chunks.push([[key], { [key]: (_m: unknown, _e: unknown, r: WebpackRequire) => (captured = r) }, (r: (id: string) => void) => r(key)]);
    } catch {
        /* no table: the caller sees "none" */
    }
    return captured;
}

function viteNamespaces(): Map<string, Record<string, unknown>> | undefined {
    const modules = (Reflect.get(globalThis, "MILLENNIUM_API") as { modules?: unknown } | undefined)?.modules;
    return modules instanceof Map && modules.size > 0 ? modules : undefined;
}

export function moduleSystem(): ModuleSystem {
    if (webpackRequire()?.m) return "webpack";
    return viteNamespaces() ? "vite" : "none";
}

/** Every function and object Steam's chunks export (Vite), each once. */
function viteExports(): unknown[] {
    const now = Date.now();
    if (list && now - list.at < LIST_TTL_MS) return list.values;
    const seen = new Set<unknown>();
    for (const ns of viteNamespaces()?.values() ?? []) {
        if (!ns || typeof ns !== "object") continue;
        for (const key of Object.keys(ns)) {
            if (HIDDEN.test(key)) continue;
            try {
                const v = ns[key];
                if (v !== null && (typeof v === "function" || typeof v === "object")) seen.add(v);
            } catch {
                /* a binding Steam has not filled in yet */
            }
        }
    }
    list = { at: now, values: [...seen] };
    return list.values;
}

/** Every export a lookup can see on Vite; empty on webpack, where listing them would evaluate every module. */
export function steamExports(): readonly unknown[] {
    return moduleSystem() === "vite" ? viteExports() : [];
}

/** How many exports a lookup can see (Vite), or how many modules (webpack): 0 means Steam's code is out of reach. */
export function moduleCount(): number {
    const req = webpackRequire();
    return req?.m ? Object.keys(req.m).length : viteExports().length;
}

/** webpack only: the modules whose source passes `filter` (evaluated). Empty on Vite. */
export function webpackModules(filter: (src: string) => boolean): Record<string, unknown>[] {
    const req = webpackRequire();
    if (!req?.m) return [];
    const out: Record<string, unknown>[] = [];
    for (const id of Object.keys(req.m)) {
        try {
            if (!filter(Function.prototype.toString.call(req.m[id]))) continue;
            const mod = req(id);
            if (mod && typeof mod === "object") out.push(mod as Record<string, unknown>);
        } catch {
            /* not readable, or its evaluation threw: not a match */
        }
    }
    return out;
}

/**
 * The exports that satisfy `predicate`. `moduleFilter` narrows webpack's modules by their source and is not applied on Vite, so
 * `predicate` must be specific on its own; `onVite` replaces it there when a build needs a narrower one.
 */
export function findExports(moduleFilter: (src: string) => boolean, predicate: (value: unknown) => boolean, onVite: (value: unknown) => boolean = predicate): unknown[] {
    const webpack = moduleSystem() === "webpack";
    const values = webpack ? webpackModules(moduleFilter).flatMap((m) => Object.values(m)) : viteExports();
    const test = webpack ? predicate : onVite;
    return values.filter((v) => {
        try {
            return test(v);
        } catch {
            return false; // a throwing getter is just not a match
        }
    });
}

/** The function under React's wrappers (memo, forwardRef), or undefined. */
export function functionOf(value: unknown): ((...args: never[]) => unknown) | undefined {
    let v = value as { $$typeof?: unknown; type?: unknown; render?: unknown } | undefined;
    for (let depth = 0; v && typeof v === "object" && v.$$typeof && depth < 4; depth++) v = (v.type ?? v.render) as typeof v;
    return typeof v === "function" ? v : undefined;
}

/** A component's or function's source, with every string quote written as `"` (Vite's minifier writes backticks). "" for anything else. */
export function sourceOf(value: unknown): string {
    const fn = functionOf(value);
    if (!fn) return "";
    try {
        return Function.prototype.toString.call(fn).replace(/[`']/g, '"');
    } catch {
        return "";
    }
}

/** The props a component takes apart first (`let {overview: t, details: n} = e`): names that minification keeps. */
export function propNames(value: unknown): ReadonlySet<string> {
    const m = /^[^{]*\{\s*(?:let|const|var)\s*\{([^{}]*)\}\s*=/.exec(sourceOf(value));
    return new Set((m?.[1] ?? "").split(",").map((p) => p.split(/[:=]/)[0]!.trim()).filter((p) => p !== "" && !p.startsWith("...")));
}

/** Does the component take every one of these props? */
export function takesProps(value: unknown, ...names: string[]): boolean {
    const props = propNames(value);
    return names.every((n) => props.has(n));
}
