// Steam's CSS class names by their readable name, on every build.
//
// Up to Steam 1794536281 an element's class carried both ("_1Rcrr7lch16 FocusedScreenshotError"). From 1797451042 only the hash is
// left ("qjMUPedk6-s-") and the readable name lives in the CSS module objects, which Millennium lists (`MILLENNIUM_API.classMapList`).
// Every lookup here accepts both. Imports only parts.ts, so the pure surface files that use it run in Node's tests.
import { declarePart } from "./parts.ts";

const PART = new Map<string, ReadonlySet<string>>();
const EXACT = new Map<string, ReadonlySet<string>>();

/** Every class map Steam ships: readable name -> class. Empty before Millennium has built it, and on an old Millennium. */
export function steamClassMaps(): Record<string, string>[] {
    const maps = (Reflect.get(globalThis, "MILLENNIUM_API") as { classMapList?: unknown } | undefined)?.classMapList;
    return Array.isArray(maps) ? maps.filter((m) => !!m && typeof m === "object") : [];
}

function tokens(name: string, exact: boolean): ReadonlySet<string> {
    const cache = exact ? EXACT : PART;
    const known = cache.get(name);
    if (known) return known;
    const maps = steamClassMaps();
    const out = new Set<string>();
    for (const map of maps) {
        for (const key of Object.keys(map)) {
            if (exact ? key !== name : !key.includes(name)) continue;
            for (const t of typeof map[key] === "string" ? map[key].split(/\s+/) : []) if (t) out.add(t);
        }
    }
    if (maps.length > 0) cache.set(name, out);
    return out;
}

/** Does `className` hold a class whose readable name contains `part`? */
export function hasSteamClass(className: string, part: string): boolean {
    if (className.includes(part)) return true;
    for (const t of tokens(part, false)) if (className.includes(t)) return true;
    return false;
}

const anyOf = (first: string, hashes: ReadonlySet<string>) =>
    hashes.size === 0 ? first : `:is(${[first, ...[...hashes].map((t) => `[class~="${t}"]`)].join(", ")})`;

/** A selector for elements with a class whose readable name contains `part`. */
export function classPartSelector(part: string): string {
    return anyOf(`[class*="${part}"]`, tokens(part, false));
}

/** A selector for elements with the class named exactly `name`. */
export function classSelector(name: string): string {
    return anyOf(`.${name}`, tokens(name, true));
}

/** The readable name is on the element (webpack builds) or in a class map; `SummaryContainer` is in every build's maps. */
declarePart("class-names", "Small fixes to Steam's own layout", () => {
    const maps = steamClassMaps().length;
    if (maps > 0) return tokens("SummaryContainer", true).size > 0 || `SummaryContainer is in none of ${maps} class maps`;
    return typeof Reflect.get(globalThis, "webpackChunksteamui") !== "undefined" || "Millennium lists no class maps (MILLENNIUM_API.classMapList)";
});

/** Tests only. */
export function forgetSteamClasses(): void {
    PART.clear();
    EXACT.clear();
}
