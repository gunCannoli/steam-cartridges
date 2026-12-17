// Pure policy for the `overlay-achievements` surface (Steam-free, node-testable).
import { asList } from "../../kernel/lists.ts";
import type { AchievementSchemaItem, GameRecord } from "../../kernel/record";

export interface OverlayToolbarEntry {
    tooltipToken?: string;
    buttonVisible?: (app: unknown, details?: unknown) => boolean;
    buttonDisabled?: (app: unknown, details?: unknown) => boolean;
}

export type OverlayToolbarResolver = (windowType: string) => OverlayToolbarEntry | undefined;

/**
 * Total achievements for a shortcut from its record, or 0 when absent/unready.
 * Coerces empty Lua tables (`{}`) safely via `asList` (guardrail 21).
 */
export function overlayAchievementCount(record: GameRecord | undefined): number {
    const part = record?.achievements;
    if (part?.status !== "ok" || !part.data?.schema) return 0;
    const schema = part.data.schema;
    const items = asList<AchievementSchemaItem>(schema.achievements);
    if (items.length === 0) return 0;
    return typeof schema.total === "number" && schema.total > 0 ? schema.total : items.length;
}

/**
 * Narrow, side-effect-safe predicate for Steam's Desktop Overlay toolbar config resolver
 * (`function u(B){const d=l[B];return typeof d=="function"?d():d}`).
 * Pre-filters by arity and source shape before calling with `"Achievements"` so arbitrary
 * 1-arg webpack exports are never invoked.
 */
const RESOLVER_SHAPE = /typeof\s+[A-Za-z0-9_$]+\s*==\s*["'`]function["'`]/;

export function isOverlayToolbarResolver(value: unknown): value is OverlayToolbarResolver {
    if (typeof value !== "function" || value.length !== 1) return false;
    let src: string;
    try {
        src = Function.prototype.toString.call(value);
    } catch {
        return false;
    }
    if (!RESOLVER_SHAPE.test(src)) return false;
    try {
        const entry = (value as OverlayToolbarResolver)("Achievements");
        return (
            !!entry &&
            typeof entry === "object" &&
            entry.tooltipToken === "#AppOverlay_Toolbar_Achievements" &&
            typeof entry.buttonVisible === "function"
        );
    } catch {
        return false;
    }
}

/** Whether the Desktop Overlay toolbar Achievements button should be shown. */
export function shouldShowOverlayAchievementsButton(input: {
    isShortcut: boolean;
    total: number;
    originalVisible: boolean;
}): boolean {
    if (!input.isShortcut) return input.originalVisible;
    return input.originalVisible || input.total > 0;
}

/** Whether the Desktop Overlay toolbar Achievements button should be disabled. */
export function shouldDisableOverlayAchievementsButton(input: {
    isShortcut: boolean;
    total: number;
    originalDisabled: boolean;
}): boolean {
    if (!input.isShortcut) return input.originalDisabled;
    if (input.total > 0) return false;
    return input.originalDisabled;
}

/** Whether the Desktop Overlay toolbar Game Overview (Info) button should be shown. */
export function shouldShowOverlayGameOverviewButton(input: {
    isShortcut: boolean;
    originalVisible: boolean;
}): boolean {
    if (!input.isShortcut) return input.originalVisible;
    return true;
}

const unshortcutCache = new WeakMap<object, object>();

/**
 * Scoped, WeakMap-cached Proxy over a shortcut's `AppOverview` that answers `BIsShortcut() === false`
 * exclusively for Desktop Overlay's `GameOverview` component (`Vi`) without touching `AppOverview.prototype`
 * (guardrail 1).
 */
export function unshortcutOverview<T extends object>(overview: T): T {
    const cached = unshortcutCache.get(overview);
    if (cached) return cached as T;
    const proxy = new Proxy(overview, {
        get(target, prop, receiver) {
            if (prop === "BIsShortcut") return () => false;
            const value = Reflect.get(target, prop, receiver === proxy ? target : receiver);
            return typeof value === "function" ? value.bind(target) : value;
        },
    });
    unshortcutCache.set(overview, proxy);
    return proxy;
}

/** Identifies Desktop Overlay's MobX-wrapped `GameOverview` component (`Vi`) by its stable source markers. */
export function isGameOverviewComponent(type: unknown): boolean {
    const fn = (type as { render?: unknown } | null)?.render ?? type;
    if (typeof fn !== "function") return false;
    try {
        const src = Function.prototype.toString.call(fn);
        return /["'`]GameOverview["'`]/.test(src) && src.includes("SetSortedGameOverviewSections");
    } catch {
        return false;
    }
}

/** Merges Steam's overlay playtime with our tracked shortcut playtime (minutes). */
export function overlayPlaytimeMinutes(
    steamMinutes: number | undefined,
    trackedMinutes: number | undefined,
): number | undefined {
    if (typeof trackedMinutes === "number" && Number.isFinite(trackedMinutes) && trackedMinutes > 0) {
        return Math.max(steamMinutes ?? 0, trackedMinutes);
    }
    return steamMinutes;
}
