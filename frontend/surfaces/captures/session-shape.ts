// The Post-Game Summary session argument (pure, no imports: tests run it directly).

export interface SessionAchievement {
    id: string;
    name: string;
    description: string;
    icon: string;
    unlockedAt: number;
}

/**
 * The argument for `m_session.AddAchievement`, in both of Steam's shapes (pure). Steam 1794536281 (2026-11) takes an
 * achievement notification, `{ unAppID, nCurrentProgress, nMaxProgress, achievement }`, and reads `P.achievement.bAchieved`
 * (0.7.4-0.7.5 passed the bare achievement: "reading 'bAchieved'" in 8thhood's logs, every unlock lost from the summary).
 * Older builds took `(achievement, rtUnlocked)` and spread the first argument; the achievement's fields stay on top for them.
 */
export function sessionAchievementArg(appid: number, item: SessionAchievement): Record<string, unknown> {
    const achievement = {
        strID: item.id,
        strName: item.name,
        strDescription: item.description,
        strImage: item.icon,
        bAchieved: true,
        rtUnlocked: item.unlockedAt,
    };
    return { ...achievement, unAppID: appid, nCurrentProgress: 0, nMaxProgress: 0, achievement };
}

