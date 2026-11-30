// Surface `captures` (migration plan M3.2, ADR-0039): the only code that writes Steam's
// spotlight, activity and StoreItemCache stores, from Steam's own captures (ADR-0022) and the
// record. Takes over the kill switches `captures` and `store-cache` (plan § 7.0 D6). The
// captures in the Activity feed (the "{Username} captured" cards) are the separate
// captured-activity surface's (docs/steam-cartridges/captured-activity.md).
import type { Surface, SurfaceDeps } from "../../kernel/surface";
import { ensureStoreCacheHooked, guardServerFetch, setAchievementSource, setNativeActivitySource } from "./activity";
import { deps } from "./deps";
import { attachMediaSensors } from "./media-sensor";
import { onRecordChanged, unpatch } from "./publish";
import { installTrail } from "./trail";

export { patch, refresh, unpatch } from "./publish";
export { setNativeActivitySource } from "./activity";
export { addSessionAchievement, onSynced, onUnlocked } from "./session";
export { registerSummaryProvider } from "./summary";
export type { SummaryContext, SummaryContribution, SummaryProvider } from "./summary";

/** Install one part under its own kill switch; a failure counts against that switch only. */
function part(id: string, install: () => unknown): void {
    if (!deps.isEnabled(id)) return;
    try {
        install();
    } catch (err) {
        deps.reportError(id, err);
    }
}

export function createCapturesSurface(d: SurfaceDeps & Pick<typeof deps, "activityOptions" | "bus" | "missingScreenshots" | "log" | "probeStatus">): Surface {
    deps.probeStatus = d.probeStatus;
    deps.log = d.log;
    deps.missingScreenshots = d.missingScreenshots;
    deps.isEnabled = d.isEnabled;
    deps.reportError = d.reportError;
    deps.activityOptions = d.activityOptions;
    deps.bus = d.bus;
    return {
        id: "captures",
        touches: [
            "AppSpotlightStore.GetOrCreateAppData",
            "AppSpotlightStore.m_session.AddAchievement",
            "AppActivityStore.m_mapAppActivity",
            "StoreItemCache.m_mapApps",
            "StoreItemCache.m_setUnavailableApps",
            "StoreItemCache.BIsAppMissing",
        ],
        reads: ["identity", "achievements"],
        install() {
            part("store-cache", ensureStoreCacheHooked);
            part("captures", attachMediaSensors);
            part("captures", installTrail);
            // Before any page or toast makes Steam refresh a shortcut's activity; Steam's store can come later than
            // start-up, so a few tries (at most 10, 3 s apart), then every publish installs it too.
            part("captures", () => {
                let tries = 0;
                const tryGuard = () => {
                    if (!deps.isEnabled("captures")) return;
                    try {
                        if (guardServerFetch()) return;
                    } catch (err) {
                        deps.reportError("captures", err);
                        return;
                    }
                    if (++tries < 10) setTimeout(tryGuard, 3000);
                };
                tryGuard();
            });
        },
        render(appid, record) {
            // Captures are Steam's own data, read live (ADR-0022); the native activity source (a mapped shortcut's
            // Steam Store match) and the unlocks (ADR-0056) are record-driven.
            setNativeActivitySource(appid, record?.identity?.data?.native?.appid);
            const ach = record?.achievements;
            setAchievementSource(appid, ach?.status === "ok" ? ach.data : undefined);
            // Only an open page: a render for every shortcut at start-up flooded Steam's recording service (publish.ts).
            onRecordChanged(appid);
        },
        clear: (appid) => unpatch(appid),
        uninstall() {
            /* the patches stay until Steam restarts, as before M3.2 */
        },
    };
}
