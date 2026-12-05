// The store icon cache's rules, pure (no backend import: node's test runner loads it). ach-icons.ts does the work.

export interface Item {
    id: string;
    icon?: string;
    hidden?: boolean;
    [k: string]: unknown;
}
export interface AchSet {
    achievements: Item[];
    unlocks?: Record<string, unknown>;
    [k: string]: unknown;
}

/** The cache's mark for an icon that could not be read (backend icon_cache accepts it): never downloaded again. */
export const UNREADABLE = "x";

/** The address of a fixed icon written as a file (backend icon_files, ADR-0126). */
export const ICON_FILE_BASE = "https://steamloopback.host/steam-cartridges/achievements/";

/** A cached value that is a fixed icon to show: its PNG file, or a PNG data: URL (the folder could not be written). Pure. */
export function isFixedIcon(value: string | undefined): value is string {
    return typeof value === "string" && (value.startsWith(ICON_FILE_BASE) || value.startsWith("data:image/png;base64,"));
}

/** Does the cache already answer for this icon? A fixed PNG or "x"; 0.2.x's "ok" and 0.3.0-0.8.0's JPEG are done again. Pure. */
export function cacheAnswers(value: string | undefined): boolean {
    return value === UNREADABLE || isFixedIcon(value);
}

/** The set with every icon the cache fixed swapped in (pure; a copy). */
export function applyCache(set: AchSet, cache: Record<string, string>): AchSet {
    return {
        ...set,
        achievements: set.achievements.map((a) => {
            const fixed = typeof a.icon === "string" ? cache[a.icon] : undefined;
            return isFixedIcon(fixed) ? { ...a, icon: fixed } : a;
        }),
    };
}
