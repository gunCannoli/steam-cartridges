import { asList } from "../../kernel/lists.ts";
import type { AchievementGroupRecord, AchievementSchemaRecord, AchievementSchemaItem, AchievementUnlockRecord } from "../../kernel/record";
import type { SteamAchievementGroup, SteamAchievementItem, SteamAppAchievements, AchievementProgress } from "../../steam/achievement-types";

/**
 * Transforms backend schema and unlocks into Steam's native AppDetailsStore format. `iconOf` turns an item's icon
 * into the one Steam shows (store.ts passes steam/achievement-icon's fallback for an item without one).
 */
export function buildSteamAchievements(
    schema: AchievementSchemaRecord | undefined,
    unlocks: Record<string, AchievementUnlockRecord> = {},
    /** `id` is given for a locked achievement only. */
    iconOf: (icon: string | undefined, needsGrey?: boolean, id?: string) => string = (icon) => icon ?? "",
    /** Group IDs disabled by the user in Properties > Cartridge (asList handles Lua `{}`). */
    disabledGroups?: readonly number[],
): SteamAppAchievements | null {
    // asList: an empty list crosses the backend as `{}` (K1), which is not iterable.
    const allItems = schema ? asList<AchievementSchemaItem>(schema.achievements) : [];
    if (!schema || allItems.length === 0) {
        return null;
    }

    const disabled = new Set(
        asList<number>(disabledGroups).filter((n): n is number => typeof n === "number" && Number.isFinite(n)),
    );
    const items = disabled.size > 0
        ? allItems.filter((item) => {
            const gid = typeof item.group_id === "number" && Number.isFinite(item.group_id) ? item.group_id : 0;
            return !disabled.has(gid);
        })
        : allItems;
    if (items.length === 0) {
        return null;
    }

    const achieved: SteamAchievementItem[] = [];
    const unachieved: SteamAchievementItem[] = [];
    // Steam's shape for secret achievements (692850, 2026-10-19): a locked one is in no list, only in nTotal (and in
    // AchievementsFullStore's `hidden` map); an unlocked one is listed like any other, with bHidden, and in
    // vecAchievedHidden.
    const hidden: SteamAchievementItem[] = [];

    for (const item of items) {
        const unlock = unlocks[item.id];
        const isUnlocked = !!unlock;
        const entry: SteamAchievementItem = {
            strID: item.id,
            strName: item.name,
            strDescription: item.description,
            // Steam draws a locked achievement from its grey picture and an unlocked one from the colour one
            // A source that gives one picture (an emulator's, ADR-0125), or the same one twice, gets its grey one made.
            strImage: iconOf(isUnlocked ? item.icon : item.icon_locked || item.icon, !isUnlocked && (!item.icon_locked || item.icon_locked === item.icon), isUnlocked ? undefined : item.id),
            bAchieved: isUnlocked,
            rtUnlocked: unlock?.unlocked_time ?? 0,
            bHidden: item.hidden === true,
            // A pack's `rarity` is optional, so a percentage can be missing: Steam's own components default it to 0
            // (`percentGlobalUnlocked = 0`) and its sort subtracts it, so it always gets a number (Sparks, 0.7.6-beta).
            flAchieved: typeof item.global_pct === "number" && Number.isFinite(item.global_pct) ? item.global_pct : 0,
            ...(typeof item.group_id === "number" && Number.isFinite(item.group_id) && item.group_id !== 0 ? { nGroupId: item.group_id } : {}),
        };

        if (isUnlocked) {
            achieved.push(entry);
        } else if (entry.bHidden) {
            hidden.push(entry);
        } else {
            unachieved.push(entry);
        }
    }

    // Achieved sorted by most recently unlocked first
    achieved.sort((a, b) => b.rtUnlocked - a.rtUnlocked);

    // Unachieved sorted by global popularity descending (most common first)
    unachieved.sort((a, b) => (b.flAchieved ?? 0) - (a.flAchieved ?? 0));

    // Highlights: up to 5 most recently achieved, or empty array if none unlocked
    const vecHighlight = achieved.slice(0, 5);

    // asList: an empty Lua table `{}` crosses the backend as an object (guardrail 21).
    const rawGroups = asList<AchievementGroupRecord>(schema.groups);
    const seenGroups = new Set<number>();
    const vecGroups: SteamAchievementGroup[] = [];
    for (const g of rawGroups) {
        if (!g || typeof g.id !== "number" || !Number.isFinite(g.id) || seenGroups.has(g.id) || disabled.has(g.id)) continue;
        seenGroups.add(g.id);
        vecGroups.push({
            id: g.id,
            ...(typeof g.name === "string" ? { name: g.name } : {}),
            dlcappid: typeof g.dlc_appid === "number" && Number.isFinite(g.dlc_appid) && g.dlc_appid > 0 ? g.dlc_appid : 0,
            order: typeof g.order === "number" && Number.isFinite(g.order) ? g.order : g.id,
        });
    }
    vecGroups.sort((a, b) => a.order - b.order || a.id - b.id);

    return {
        nTotal: disabled.size > 0 ? items.length : (schema.total || items.length),
        nAchieved: achieved.length,
        vecHighlight,
        vecAchieved: achieved,
        vecUnachieved: unachieved,
        vecAchievedHidden: achieved.filter((a) => a.bHidden),
        vecHidden: hidden,
        ...(vecGroups.length > 0 ? { vecGroups } : {}),
    };
}

function summarizeGroups(a: SteamAppAchievements): {
    groups_completed_base: number;
    groups_total_base: number;
    groups_completed_dlc: number;
    groups_total_dlc: number;
    base_game_total: number;
} {
    const rawGroups = asList<SteamAchievementGroup>(a.vecGroups);
    if (rawGroups.length === 0) {
        return {
            groups_completed_base: a.nTotal > 0 && a.nAchieved === a.nTotal ? 1 : 0,
            groups_total_base: a.nTotal > 0 ? 1 : 0,
            groups_completed_dlc: 0,
            groups_total_dlc: 0,
            base_game_total: a.nTotal,
        };
    }
    const groupDefs = new Map<number, SteamAchievementGroup>();
    for (const g of rawGroups) {
        if (g && typeof g.id === "number" && Number.isFinite(g.id) && !groupDefs.has(g.id)) {
            groupDefs.set(g.id, g);
        }
    }
    const seen = new Set<string>();
    const counts = new Map<number, { total: number; achieved: number }>();
    for (const it of [...(a.vecAchieved ?? []), ...(a.vecUnachieved ?? []), ...(a.vecHidden ?? [])]) {
        if (!it?.strID || seen.has(it.strID)) continue;
        seen.add(it.strID);
        const rawGid = typeof it.nGroupId === "number" && Number.isFinite(it.nGroupId) ? it.nGroupId : BASE_GROUP;
        const gid = groupDefs.has(rawGid) ? rawGid : BASE_GROUP;
        let c = counts.get(gid);
        if (!c) {
            c = { total: 0, achieved: 0 };
            counts.set(gid, c);
        }
        c.total++;
        if (it.bAchieved) c.achieved++;
    }
    let groups_completed_base = 0;
    let groups_total_base = 0;
    let groups_completed_dlc = 0;
    let groups_total_dlc = 0;
    let base_game_total = 0;
    for (const [gid, c] of counts) {
        if (c.total === 0) continue;
        const def = groupDefs.get(gid);
        const isDlc = (def?.dlcappid ?? 0) > 0;
        const completed = c.achieved === c.total;
        if (isDlc) {
            groups_total_dlc++;
            if (completed) groups_completed_dlc++;
        } else {
            groups_total_base++;
            if (completed) groups_completed_base++;
            base_game_total += c.total;
        }
    }
    return {
        groups_completed_base,
        groups_total_base,
        groups_completed_dlc,
        groups_total_dlc,
        base_game_total,
    };
}

/**
 * An entry of Steam's achievement progress cache (the Big Picture play bar; what other plugins read for any
 * game), in the shape Steam writes for an owned game (ADR-0045).
 */
export function buildAchievementProgress(
    achievements: SteamAppAchievements | null,
    appid: number,
    nowSeconds: number,
): AchievementProgress | null {
    if (!achievements) return null;
    const unlocked = achievements.nAchieved;
    const total = achievements.nTotal;
    return {
        appid,
        unlocked,
        total,
        percentage: total > 0 ? (unlocked / total) * 100 : 0,
        all_unlocked: total > 0 && unlocked === total,
        cache_time: nowSeconds,
        vetted: true,
        ...summarizeGroups(achievements),
    };
}

/**
 * Does Steam's progress entry already say what `achievements` says? (pure; 0.7.6) The same counts, vetted, and a `cache_time`
 * not older than the game's last play (else Steam asks its server about the shortcut, ADR-0045): then nothing is written.
 */
export function progressUnchanged(prev: unknown, achievements: SteamAppAchievements | null, lastPlayed: number): boolean {
    if (!achievements || !prev || typeof prev !== "object") return false;
    const p = prev as Partial<AchievementProgress>;
    const total = achievements.nTotal;
    if (
        p.unlocked !== achievements.nAchieved ||
        p.total !== total ||
        p.all_unlocked !== (total > 0 && achievements.nAchieved === total) ||
        p.vetted !== true ||
        typeof p.cache_time !== "number" ||
        p.cache_time < lastPlayed
    ) {
        return false;
    }
    const hasGroups = asList<SteamAchievementGroup>(achievements.vecGroups).length > 0;
    const prevHasGroupFields = p.groups_total_base !== undefined || p.groups_total_dlc !== undefined;
    if (!hasGroups && !prevHasGroupFields) return true;
    const g = summarizeGroups(achievements);
    return (
        p.groups_completed_base === g.groups_completed_base &&
        p.groups_total_base === g.groups_total_base &&
        p.groups_completed_dlc === g.groups_completed_dlc &&
        p.groups_total_dlc === g.groups_total_dlc &&
        p.base_game_total === g.base_game_total
    );
}

/**
 * What `appDetailsStore.GetAchievements(appid)` should do for one call (K19).
 *
 * Steam's own implementation is `t = GetAppData(e); void 0 === t.details?.achievements.vecHighlight &&
 * this.RequestAchievements(e); return t.details?.achievements`. A shortcut's `details` is null (we never
 * write it, plugins.md guardrail 8), so for a shortcut with nothing of ours the original always reaches
 * `RequestAchievements` and throws on the null. It would return `undefined` anyway, so answer that
 * ourselves. A Steam app is never ours: always the original.
 */
export function getAchievementsAction(input: {
    isShortcut: boolean;
    hasLocal: boolean;
    hasDetails: boolean;
}): "local" | "undefined" | "original" {
    if (!input.isShortcut) return "original";
    if (input.hasLocal) return "local";
    return input.hasDetails ? "original" : "undefined";
}

/** Steam's React Query achievement data for one app (Steam 1794424036, module 51848), raw: before the hooks' `select`. */
export interface AchievementQueries {
    schema: {
        appid: number;
        language: string;
        groups: {
            id: number;
            name?: string;
            archived: boolean;
            developeronly: boolean;
            ispublic: boolean;
            dlcappid: number;
            order: number;
            achievements: {
                internal_key: number;
                api_name: string;
                name: string;
                description: string;
                hidden: boolean;
                archived: boolean;
                icon_achieved: string | undefined;
                icon_unachieved: string | undefined;
                groupid: number;
                min_progress?: number;
                max_progress?: number;
            }[];
        }[];
        schema_hash: number;
        schema_version: number;
    };
    percentages: { percentages: Record<number, number> };
    user: {
        appid: number;
        steamid: string;
        achievements: Record<number, { internal_key: number; unlocked: boolean; unlock_time: number; progress?: number }>;
        groups: Record<number, { groupid: number; is_achievable: boolean; completed_achievements: number; is_completed: boolean; time_completed?: number }>;
        schema_hash: number;
    };
}

/**
 * The schema query keys Steam's Achievements section reads: `"schema"` (stable 1794536281) and `"schema_v2"` (beta
 * 1796257707). Both are pinned: the key Steam does not read is never asked for, and the other one shows.
 */
export const SCHEMA_QUERY_KEYS = ["schema", "schema_v2"] as const;

/** A full address (`https:`, `data:`, `file:`, `//host`): Steam must draw it as it is, never inside its own asset path. */
export function isFullIconUrl(icon: unknown): icon is string {
    return typeof icon === "string" && (/^[a-z][a-z0-9+.-]*:/i.test(icon) || icon.startsWith("//"));
}

/**
 * Beta 1796257707: the client draws every achievement icon through `urlStore.BuildCachedAchievementIconURL(appid, icon)`,
 * which answers `/clientassets/achievements/<appid>/<icon>` (an icon name from Steam's own schema). Ours are full
 * addresses, so the builder hands a full address back unchanged and asks Steam's own builder for anything else.
 * Returns false when there is nothing to wrap (stable has no such method) or it is wrapped already.
 */
const WRAPPED = Symbol.for("steam-cartridges.iconUrlPassThrough");
export function passFullIconUrls(store: unknown): boolean {
    const s = store as Record<string | symbol, unknown> | null | undefined;
    const original = s?.BuildCachedAchievementIconURL;
    if (typeof original !== "function" || (original as unknown as Record<symbol, unknown>)[WRAPPED]) return false;
    const wrapped = function (this: unknown, appid: unknown, icon: unknown) {
        if (isFullIconUrl(icon)) return icon;
        return (original as (...a: unknown[]) => unknown).call(this, appid, icon);
    };
    (wrapped as unknown as Record<symbol, unknown>)[WRAPPED] = true;
    s![("BuildCachedAchievementIconURL")] = wrapped;
    return true;
}

/** Steam's base-game achievement group id (module 76045 `o`). */
const BASE_GROUP = 0;

/**
 * Our achievements as the three queries Steam's Achievements section reads: `["achievements", appid, "schema"]`,
 * `[..., "globalpercentages"]` and `[..., "user_achievements", steamid]`. The section shows only when a group is achievable
 * (`user.groups[id].is_achievable`), so the base group is. `internal_key` is Steam's numeric id: ours are numbered in a
 * stable order (by api name), the same in all three. Locked hidden achievements are listed with `hidden` (Steam shows them
 * as secret).
 */
export function buildAchievementQueries(
    appid: number,
    steamid: string,
    a: SteamAppAchievements,
    language = "english",
): AchievementQueries {
    const seen = new Set<string>();
    const all: SteamAchievementItem[] = [];
    for (const it of [...a.vecAchieved, ...a.vecUnachieved, ...a.vecHidden]) {
        if (!it?.strID || seen.has(it.strID)) continue;
        seen.add(it.strID);
        all.push(it);
    }
    all.sort((x, y) => (x.strID < y.strID ? -1 : x.strID > y.strID ? 1 : 0));
    const percentages: Record<number, number> = {};
    const user: AchievementQueries["user"]["achievements"] = {};
    const rawGroups = asList<SteamAchievementGroup>(a.vecGroups);
    const groupDefs = new Map<number, SteamAchievementGroup>();
    for (const g of rawGroups) {
        if (g && typeof g.id === "number" && Number.isFinite(g.id) && !groupDefs.has(g.id)) {
            groupDefs.set(g.id, g);
        }
    }

    if (groupDefs.size === 0 || all.length === 0) {
        let unlocked = 0;
        let lastUnlock = 0;
        const items = all.map((it, i) => {
            const k = i + 1;
            if (typeof it.flAchieved === "number") percentages[k] = it.flAchieved;
            user[k] = { internal_key: k, unlocked: !!it.bAchieved, unlock_time: it.bAchieved ? it.rtUnlocked ?? 0 : 0 };
            if (it.bAchieved) {
                unlocked++;
                lastUnlock = Math.max(lastUnlock, it.rtUnlocked ?? 0);
            }
            return {
                internal_key: k,
                api_name: it.strID,
                name: it.strName ?? "",
                description: it.strDescription ?? "",
                hidden: !!it.bHidden,
                archived: false,
                icon_achieved: it.strImage || undefined,
                icon_unachieved: it.strImage || undefined,
                groupid: BASE_GROUP,
            };
        });
        const completed = items.length > 0 && unlocked === items.length;
        return {
            schema: {
                appid,
                language,
                groups: items.length
                    ? [{ id: BASE_GROUP, archived: false, developeronly: false, ispublic: true, dlcappid: 0, order: -1, achievements: items }]
                    : [],
                schema_hash: 0,
                schema_version: 0,
            },
            percentages: { percentages },
            user: {
                appid,
                steamid,
                achievements: user,
                groups: {
                    [BASE_GROUP]: {
                        groupid: BASE_GROUP,
                        is_achievable: items.length > 0,
                        completed_achievements: unlocked,
                        is_completed: completed,
                        time_completed: completed ? lastUnlock || undefined : undefined,
                    },
                },
                schema_hash: 0,
            },
        };
    }

    const buckets = new Map<number, SteamAchievementItem[]>();
    for (const it of all) {
        const rawGid = typeof it.nGroupId === "number" && Number.isFinite(it.nGroupId) ? it.nGroupId : BASE_GROUP;
        const gid = groupDefs.has(rawGid) ? rawGid : BASE_GROUP;
        let bucket = buckets.get(gid);
        if (!bucket) {
            bucket = [];
            buckets.set(gid, bucket);
        }
        bucket.push(it);
    }
    if (buckets.has(BASE_GROUP) && !groupDefs.has(BASE_GROUP)) {
        groupDefs.set(BASE_GROUP, { id: BASE_GROUP, dlcappid: 0, order: -1 });
    }

    const activeGroups = [...groupDefs.values()]
        .filter((g) => (buckets.get(g.id)?.length ?? 0) > 0)
        .sort((x, y) => x.order - y.order || x.id - y.id);

    const schemaGroups: AchievementQueries["schema"]["groups"] = [];
    const userGroups: AchievementQueries["user"]["groups"] = {};
    let nextKey = 1;

    for (const g of activeGroups) {
        const bucket = buckets.get(g.id)!;
        let groupUnlocked = 0;
        let groupLastUnlock = 0;
        const groupItems = bucket.map((it) => {
            const k = nextKey++;
            if (typeof it.flAchieved === "number") percentages[k] = it.flAchieved;
            user[k] = { internal_key: k, unlocked: !!it.bAchieved, unlock_time: it.bAchieved ? it.rtUnlocked ?? 0 : 0 };
            if (it.bAchieved) {
                groupUnlocked++;
                groupLastUnlock = Math.max(groupLastUnlock, it.rtUnlocked ?? 0);
            }
            return {
                internal_key: k,
                api_name: it.strID,
                name: it.strName ?? "",
                description: it.strDescription ?? "",
                hidden: !!it.bHidden,
                archived: false,
                icon_achieved: it.strImage || undefined,
                icon_unachieved: it.strImage || undefined,
                groupid: g.id,
            };
        });
        const groupCompleted = groupItems.length > 0 && groupUnlocked === groupItems.length;
        schemaGroups.push({
            id: g.id,
            ...(g.id !== BASE_GROUP ? { name: g.name ?? "" } : {}),
            archived: false,
            developeronly: false,
            ispublic: true,
            dlcappid: g.dlcappid,
            order: g.order,
            achievements: groupItems,
        });
        userGroups[g.id] = {
            groupid: g.id,
            is_achievable: true,
            completed_achievements: groupUnlocked,
            is_completed: groupCompleted,
            time_completed: groupCompleted ? groupLastUnlock || undefined : undefined,
        };
    }

    return {
        schema: {
            appid,
            language,
            groups: schemaGroups,
            schema_hash: 0,
            schema_version: 0,
        },
        percentages: { percentages },
        user: {
            appid,
            steamid,
            achievements: user,
            groups: userGroups,
            schema_hash: 0,
        },
    };
}


/**
 * Read-only view over Steam's `AppDetails` object that surfaces our `local` achievements on `.achievements`
 * without creating `details` when null (guardrail 8) or mutating MobX state during an observer read.
 * Used by `AppDetailsStore.GetAppDetails` so Big Picture and Desktop overlay consumers (`useAppDetails`)
 * see `details.achievements.nTotal > 0` even after Steam's `AppDetailsChanged` resets `details`.
 */
export function withLocalAchievements<T extends object>(
    details: T | null | undefined,
    local: SteamAppAchievements | undefined,
): T | null | undefined {
    if (!details || !local) return details;
    if ((details as { achievements?: unknown }).achievements === local) return details;
    return new Proxy(details, {
        get(target, prop, receiver) {
            if (prop === "achievements") return local;
            return Reflect.get(target, prop, receiver);
        },
    });
}
