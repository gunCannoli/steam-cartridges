// Steam's own achievement shapes (AppDetailsStore, AchievementsFullStore, NotificationStore).
// Moved from features/achievements/types.ts in M3.5 so surfaces can use them.
/**
 * Types for Steam's native achievements system and internal stores.
 */

export interface SteamAchievementItem {
    strID: string;
    strName: string;
    strDescription: string;
    strImage: string;
    bAchieved: boolean;
    rtUnlocked: number;
    /** A secret achievement (Steam: AchievementsFullStore keeps it in `hidden` while locked). */
    bHidden?: boolean;
    flMinProgress?: number;
    flCurrentProgress?: number;
    flMaxProgress?: number;
    flAchieved?: number; // Global unlock percentage
    /** Achievement set / group id (0 = Base Game; >= 1 = additional / DLC / bonus set). Ours, fed into React Query schema. */
    nGroupId?: number;
}

export interface SteamAchievementGroup {
    id: number;
    name?: string;
    dlcappid: number;
    order: number;
}

export interface SteamAppAchievements {
    nTotal: number;
    nAchieved: number;
    vecHighlight: SteamAchievementItem[];
    vecAchieved: SteamAchievementItem[];
    /** Visible locked achievements only: Steam lists no locked hidden one here (verified on 692850, 2026-10-19). */
    vecUnachieved: SteamAchievementItem[];
    /** Unlocked hidden achievements (Steam's own field; they are in vecAchieved too). */
    vecAchievedHidden: SteamAchievementItem[];
    /** Locked hidden achievements: counted in nTotal, fed to AchievementsFullStore's `hidden` map. Ours, not Steam's. */
    vecHidden: SteamAchievementItem[];
    /** Optional achievement sets/groups; absent or empty means a single Base Game group (id 0). Ours, fed into React Query. */
    vecGroups?: SteamAchievementGroup[];
}

/** One entry of Steam's `appAchievementProgressCache.m_achievementProgress.mapCache`, in Steam's own shape (ADR-0045). */
export interface AchievementProgress {
    appid: number;
    unlocked: number;
    total: number;
    /** 0-100: what Steam's GetAchievementProgress(appid) returns. */
    percentage: number;
    all_unlocked: boolean;
    /** Unix seconds. Steam asks its server again for an entry older than the game's rt_last_time_played. */
    cache_time: number;
    vetted: boolean;
    /** Steam 1794424036+ (nVersion 4) per-set completion counts read by GetCompletedGroups(appid). */
    groups_completed_base?: number;
    groups_total_base?: number;
    groups_completed_dlc?: number;
    groups_total_dlc?: number;
    base_game_total?: number;
}

