// Surface `toasts` (migration plan M3.6): Steam's native achievement toast through
// NotificationStore.OnNotification. Moved from features/achievements/dispatcher.ts.
import { logger } from "../../logger";
import { findExports, moduleSystem, sourceOf, webpackModules } from "../../steam/module-table";
import { foundOr, retryLater } from "../../steam/modules";
import { declarePart } from "../../steam/parts";
import { achievementIcon } from "../../steam/achievement-icon";
import { deps } from "./deps";

interface AchievementProtoResolution {
    ProtoClass: any;
    typeId: number;
}

let cachedProto: AchievementProtoResolution | undefined;

/**
 * Resolves the protobuf class for CClientNotificationAchievement and notification type ID (5).
 * Matches by signature, never by minified name or module id (ADR-0005): the module source mentions
 * `achievement_id` and `global_achieved_pct`, and an *instance* of the class has the setters
 * `set_achievement_id` and `set_global_achieved_pct` and `getClassName()` naming it. The setters are
 * not on `Class.prototype` on current Steam builds (K17: checking there found nothing), so the class
 * is instantiated to look. The type id is the `ok` member of the notification-type enum export.
 */
const PROTO = "CClientNotificationAchievement";
function resolveAchievementProto(): AchievementProtoResolution | undefined {
    return (cachedProto ??= retryLater(PROTO, findAchievementProto));
}

function findAchievementProto(): AchievementProtoResolution | undefined {
    const isProto = (v: unknown): boolean => {
        if (typeof v !== "function" || typeof v.prototype?.getClassName !== "function") return false;
        if (!sourceOf(v).includes("achievement_id") && moduleSystem() === "vite") return false; // never construct a class we did not recognise
        const probe = new (v as new () => any)();
        return typeof probe.set_achievement_id === "function" && typeof probe.set_global_achieved_pct === "function";
    };
    const [module] = webpackModules((src) => src.includes("achievement_id") && src.includes("global_achieved_pct"));
    const ProtoClass = findExports((src) => src.includes("achievement_id") && src.includes("global_achieved_pct"), isProto)[0] as any;
    if (ProtoClass) {
        // webpack: the type enum sits in the same module; its `ok` member is the achievement type. Elsewhere it is 5 (read live
        // on 1797451042 from the store's own type table).
        const typeId = Object.values(module ?? {}).map((v) => (v as { ok?: unknown } | null)?.ok).find((n) => typeof n === "number") as number | undefined;
        return { ProtoClass, typeId: typeId ?? 5 };
    }

    return undefined;
}

declarePart("achievement-toast", "Steam's achievement pop-up for non-Steam games", () => foundOr(resolveAchievementProto(), PROTO));

export interface ToastAchievementPayload {
    id: string;
    name: string;
    description: string;
    icon: string;
    global_pct?: number;
    rtime_unlocked?: number;
}

/**
 * Dispatches a native Steam achievement toast popup and chime via NotificationStore.OnNotification.
 */
export function dispatchAchievementToast(
    shortcutAppId: number,
    item: ToastAchievementPayload,
): boolean {
    if (!deps.isEnabled("toasts")) return false;
    const store = (window as any).NotificationStore;
    if (!store || typeof store.OnNotification !== "function") {
        logger.warn("NotificationStore.OnNotification is unavailable.");
        return false;
    }

    const res = resolveAchievementProto();
    if (!res) {
        logger.warn("Could not resolve Steam achievement notification protobuf.");
        return false;
    }

    try {
        const { ProtoClass, typeId } = res;
        const msg = new ProtoClass();
        msg.set_achievement_id(item.id);
        msg.set_appid(shortcutAppId);
        msg.set_name(item.name);
        msg.set_description(item.description);
        msg.set_image_url(achievementIcon(item.icon, shortcutAppId));
        msg.set_achieved(true);
        msg.set_rtime_unlocked(item.rtime_unlocked ?? Math.floor(Date.now() / 1000));
        msg.set_global_achieved_pct(item.global_pct ?? 0);

        const binary = msg.serializeBinary();
        const notifId = typeof store.m_nNextTestNotificationID === "number"
            ? store.m_nNextTestNotificationID++
            : Math.floor(Date.now() % 1000000);

        store.OnNotification(notifId, typeId, binary);
        logger.info(`Dispatched native achievement toast for shortcut ${shortcutAppId}: "${item.name}"`);
        return true;
    } catch (e) {
        logger.error("Failed to dispatch achievement toast:", e);
        return false;
    }
}
