// The self-heal's decisions (ADR-0118), pure: which of the plugin's own shortcuts a user touched, and which collections are
// the plugin's. No imports but the title helpers; heal.ts reads Steam, asks the backend and removes.
import { sameGame } from "./titles";
import type { HealCandidate } from "./backend";

export const SHORTCUT_TYPE = 1073741824;

export type HealVerdict = "remove" | "not-in-library" | "not-shortcut" | "played" | "renamed" | "user-collection";

interface OverviewLike {
    app_type?: number;
    display_name?: string;
    minutes_playtime_forever?: number | string;
    rt_last_time_played?: number;
}

/** What to do with one candidate (pure). `inUserCollection`: the shortcut sits in a collection the user made (or Favorites). */
export function healVerdict(c: Pick<HealCandidate, "title" | "recorded_title">, overview: OverviewLike | undefined, inUserCollection: boolean): HealVerdict {
    if (!overview) return "not-in-library";
    if (overview.app_type !== SHORTCUT_TYPE) return "not-shortcut";
    if (Number(overview.minutes_playtime_forever ?? 0) > 0 || Number(overview.rt_last_time_played ?? 0) > 0) return "played";
    const name = overview.display_name ?? c.title;
    const recorded = c.recorded_title || c.title;
    if (recorded && name && !sameGame(name, recorded)) return "renamed";
    if (inUserCollection) return "user-collection";
    return "remove";
}

/** Is this collection one this plugin made? Its recorded id, or the "<store> (Third Party)" name only this plugin uses (pure). */
export function isOwnCollection(c: { id?: string; displayName?: string }, ownIds: Set<string>): boolean {
    return (typeof c?.id === "string" && ownIds.has(c.id)) || (typeof c?.displayName === "string" && / \(Third Party\)$/.test(c.displayName));
}
