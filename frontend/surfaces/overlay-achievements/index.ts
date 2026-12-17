// Surface `overlay-achievements`: unhides and enables Steam's native Desktop Overlay
// Achievements button and Game Overview window (Playtime, Screenshots, Recent Achievements, etc.)
// for non-Steam shortcuts. Big Picture Overlay and the Achievements window itself are fed via
// `surfaces/achievements` (`AppDetailsStore.GetAppDetails` + pinned React Query keys).
import { isShortcutAppId, toUnsigned } from "../../kernel/appid";
import type { Surface, SurfaceDeps } from "../../kernel/surface";
import { logger } from "../../logger";
import { keepJsxPatched } from "../../steam/jsx-hook";
import { foundOr, jsxRuntime, resolveClass, resolveOnce } from "../../steam/modules";
import { declarePart } from "../../steam/parts";
import {
    isGameOverviewComponent,
    isOverlayToolbarResolver,
    overlayAchievementCount,
    overlayPlaytimeMinutes,
    shouldDisableOverlayAchievementsButton,
    shouldShowOverlayAchievementsButton,
    shouldShowOverlayGameOverviewButton,
    unshortcutOverview,
    type OverlayToolbarEntry,
    type OverlayToolbarResolver,
} from "./core";

declarePart("overlay-toolbar", "The achievements button in the in-game overlay", () => foundOr(resolveOnce("DesktopOverlayToolbar", isOverlayToolbarResolver), "DesktopOverlayToolbar"));

interface SteamOverlayApp {
    appid?: number;
    BIsShortcut?: () => boolean;
}

export interface OverlayAchievementsDeps extends SurfaceDeps {
    /** Pure read of tracked shortcut playtime (`{ minutes, last_played }`), for Game Overview Playtime. */
    playtimeOf?: (appid: number) => { minutes: number; last_played: number } | undefined;
}

const ACH_HOOKED = Symbol.for("steam-cartridges.overlayAchievementsHooked");
const OVERVIEW_HOOKED = Symbol.for("steam-cartridges.overlayGameOverviewHooked");
const PLAYTIME_HOOKED = Symbol.for("steam-cartridges.overlayPlaytimeHooked");

export function createOverlayAchievementsSurface(deps: OverlayAchievementsDeps): Surface {
    const totalsByAppId = new Map<number, number>();
    let hookedAchEntry: (OverlayToolbarEntry & { [ACH_HOOKED]?: boolean }) | undefined;
    let origAchVisible: OverlayToolbarEntry["buttonVisible"];
    let origAchDisabled: OverlayToolbarEntry["buttonDisabled"];

    let hookedOverviewEntry: (OverlayToolbarEntry & { [OVERVIEW_HOOKED]?: boolean }) | undefined;
    let origOverviewVisible: OverlayToolbarEntry["buttonVisible"];

    let hookedOverlayStoreProto: (Record<string | symbol, unknown>) | undefined;
    let origPlaytimeDesc: PropertyDescriptor | undefined;

    let stopJsxPatch: (() => void) | undefined;
    let retryTimer: ReturnType<typeof setInterval> | undefined;

    const isAchActive = (): boolean => deps.isEnabled("overlay-achievements") && deps.isEnabled("achievements");
    const isOverviewActive = (): boolean => deps.isEnabled("overlay-achievements");

    const appTotal = (app: SteamOverlayApp | undefined): { isShortcut: boolean; total: number } => {
        const rawId = toUnsigned(app?.appid);
        const isShortcut = Boolean(app?.BIsShortcut?.()) || (rawId !== undefined && isShortcutAppId(rawId));
        const total = rawId !== undefined ? (totalsByAppId.get(rawId) ?? 0) : 0;
        return { isShortcut, total };
    };

    const tryHookToolbar = (): boolean => {
        if (hookedAchEntry && hookedOverviewEntry) return true;
        const resolver = resolveOnce<OverlayToolbarResolver>("DesktopOverlayToolbar", isOverlayToolbarResolver);
        if (!resolver) return false;

        if (!hookedAchEntry) {
            let entry: (OverlayToolbarEntry & { [ACH_HOOKED]?: boolean }) | undefined;
            try {
                entry = resolver("Achievements") as (OverlayToolbarEntry & { [ACH_HOOKED]?: boolean }) | undefined;
            } catch (err) {
                deps.reportError("overlay-achievements", err);
                return false;
            }
            if (!entry || typeof entry.buttonVisible !== "function") return false;
            if (entry[ACH_HOOKED]) {
                hookedAchEntry = entry;
            } else {
                origAchVisible = entry.buttonVisible;
                origAchDisabled = entry.buttonDisabled;

                entry.buttonVisible = function (app: unknown, details?: unknown): boolean {
                    const base = origAchVisible ? origAchVisible.call(this, app, details) : true;
                    if (!isAchActive()) return base;
                    try {
                        const { isShortcut, total } = appTotal(app as SteamOverlayApp | undefined);
                        return shouldShowOverlayAchievementsButton({ isShortcut, total, originalVisible: base });
                    } catch (err) {
                        deps.reportError("overlay-achievements", err);
                        return base;
                    }
                };

                if (typeof origAchDisabled === "function") {
                    entry.buttonDisabled = function (app: unknown, details?: unknown): boolean {
                        const base = origAchDisabled!.call(this, app, details);
                        if (!isAchActive()) return base;
                        try {
                            const { isShortcut, total } = appTotal(app as SteamOverlayApp | undefined);
                            return shouldDisableOverlayAchievementsButton({ isShortcut, total, originalDisabled: base });
                        } catch (err) {
                            deps.reportError("overlay-achievements", err);
                            return base;
                        }
                    };
                }

                entry[ACH_HOOKED] = true;
                hookedAchEntry = entry;
                logger.info("[overlay-achievements] Desktop Overlay Achievements toolbar hooked.");
            }
        }

        if (!hookedOverviewEntry) {
            let ov: (OverlayToolbarEntry & { [OVERVIEW_HOOKED]?: boolean }) | undefined;
            try {
                ov = resolver("GameOverview") as (OverlayToolbarEntry & { [OVERVIEW_HOOKED]?: boolean }) | undefined;
            } catch (err) {
                deps.reportError("overlay-achievements", err);
                return false;
            }
            if (ov && typeof ov.buttonVisible === "function") {
                if (ov[OVERVIEW_HOOKED]) {
                    hookedOverviewEntry = ov;
                } else {
                    origOverviewVisible = ov.buttonVisible;
                    ov.buttonVisible = function (app: unknown, details?: unknown): boolean {
                        const base = origOverviewVisible ? origOverviewVisible.call(this, app, details) : true;
                        if (!isOverviewActive()) return base;
                        try {
                            const { isShortcut } = appTotal(app as SteamOverlayApp | undefined);
                            return shouldShowOverlayGameOverviewButton({ isShortcut, originalVisible: base });
                        } catch (err) {
                            deps.reportError("overlay-achievements", err);
                            return base;
                        }
                    };
                    ov[OVERVIEW_HOOKED] = true;
                    hookedOverviewEntry = ov;
                    logger.info("[overlay-achievements] Desktop Overlay Game Overview toolbar hooked.");
                }
            }
        }

        return !!hookedAchEntry;
    };

    const tryHookOverlayPlaytime = (): boolean => {
        if (hookedOverlayStoreProto) return true;
        const StoreClass = resolveClass<{ prototype?: Record<string | symbol, unknown> }>(
            "DesktopUIOverlayStore",
            ["RefreshPlaytime", "LoadSortedGameOverviewSections", "SetWindowVisibility"],
        );
        const proto = StoreClass?.prototype;
        if (!proto) return false;
        if (proto[PLAYTIME_HOOKED]) {
            hookedOverlayStoreProto = proto;
            return true;
        }
        const desc = Object.getOwnPropertyDescriptor(proto, "playtime_forever");
        if (!desc?.configurable || typeof desc.get !== "function") return false;
        origPlaytimeDesc = desc;
        const origGet = desc.get;
        Object.defineProperty(proto, "playtime_forever", {
            configurable: true,
            enumerable: desc.enumerable,
            get(this: { appid?: number }) {
                const base = origGet.call(this) as number | undefined;
                if (!isOverviewActive() || !deps.isEnabled("playtime")) return base;
                try {
                    const rawId = toUnsigned(this?.appid);
                    if (rawId === undefined || !isShortcutAppId(rawId)) return base;
                    const tracked = deps.playtimeOf?.(rawId)?.minutes;
                    return overlayPlaytimeMinutes(base, tracked);
                } catch (err) {
                    deps.reportError("overlay-achievements", err);
                    return base;
                }
            },
        });
        proto[PLAYTIME_HOOKED] = true;
        hookedOverlayStoreProto = proto;
        logger.info("[overlay-achievements] DesktopUIOverlayStore.playtime_forever hooked.");
        return true;
    };

    const installGameOverviewJsxHook = (): boolean => {
        if (stopJsxPatch) return true;
        const rt = jsxRuntime();
        if (!rt) return false;
        let matchedType: unknown;
        const wrappers = new WeakMap<object, unknown>();
        const getWrapper = (origType: object): unknown => {
            const existing = wrappers.get(origType);
            if (existing) return existing;
            const WrappedGameOverview = (props: Record<string, unknown>) => {
                if (!isOverviewActive()) return rt.jsx(origType, props);
                try {
                    const ov = props?.overview as SteamOverlayApp | undefined;
                    if (ov && typeof ov === "object" && ov.BIsShortcut?.()) {
                        return rt.jsx(origType, { ...props, overview: unshortcutOverview(ov) });
                    }
                } catch (err) {
                    deps.reportError("overlay-achievements", err);
                }
                return rt.jsx(origType, props);
            };
            wrappers.set(origType, WrappedGameOverview);
            return WrappedGameOverview;
        };

        const handle = keepJsxPatched(rt, {
            label: "overlay-game-overview",
            replaceType(type: unknown, props: unknown) {
                if (!isOverviewActive() || !type || (typeof type !== "function" && typeof type !== "object")) return undefined;
                const p = props as { appid?: unknown; overview?: SteamOverlayApp } | null | undefined;
                if (!p || typeof p.appid !== "number" || !p.overview || typeof p.overview !== "object") return undefined;
                if (typeof p.overview.BIsShortcut !== "function") return undefined;
                if (type !== matchedType) {
                    if (matchedType !== undefined || !isGameOverviewComponent(type)) return undefined;
                    matchedType = type;
                }
                if (!p.overview.BIsShortcut()) return undefined;
                return getWrapper(type as object);
            },
        });
        stopJsxPatch = () => handle.dispose();
        return true;
    };

    return {
        id: "overlay-achievements",
        touches: [
            "DesktopOverlayToolbar.Achievements.buttonVisible",
            "DesktopOverlayToolbar.Achievements.buttonDisabled",
            "DesktopOverlayToolbar.GameOverview.buttonVisible",
            "DesktopOverlay.GameOverview.render",
            "DesktopUIOverlayStore.playtime_forever",
        ],
        reads: ["achievements"],
        install() {
            const okJsx = installGameOverviewJsxHook();
            const okToolbar = tryHookToolbar();
            const okPlaytime = tryHookOverlayPlaytime();
            if (okJsx && okToolbar && okPlaytime) return;
            let attempts = 0;
            retryTimer = setInterval(() => {
                attempts++;
                const jOk = installGameOverviewJsxHook();
                const tOk = tryHookToolbar();
                const pOk = tryHookOverlayPlaytime();
                if ((jOk && tOk && pOk) || attempts >= 10) {
                    if (retryTimer) clearInterval(retryTimer);
                    retryTimer = undefined;
                    if (!hookedAchEntry) {
                        logger.warn("[overlay-achievements] Desktop Overlay toolbar config not found; desktop overlay achievements button stays hidden.");
                    }
                }
            }, 500);
        },
        render(appid, record) {
            const rawId = toUnsigned(appid);
            if (rawId === undefined) return;
            const total = overlayAchievementCount(record);
            if (total > 0) totalsByAppId.set(rawId, total);
            else totalsByAppId.delete(rawId);
        },
        clear(appid) {
            const rawId = toUnsigned(appid);
            if (rawId !== undefined) totalsByAppId.delete(rawId);
        },
        uninstall() {
            if (retryTimer) {
                clearInterval(retryTimer);
                retryTimer = undefined;
            }
            if (stopJsxPatch) {
                stopJsxPatch();
                stopJsxPatch = undefined;
            }
            if (hookedAchEntry) {
                if (origAchVisible) hookedAchEntry.buttonVisible = origAchVisible;
                if (origAchDisabled) hookedAchEntry.buttonDisabled = origAchDisabled;
                delete hookedAchEntry[ACH_HOOKED];
                hookedAchEntry = undefined;
            }
            if (hookedOverviewEntry) {
                if (origOverviewVisible) hookedOverviewEntry.buttonVisible = origOverviewVisible;
                delete hookedOverviewEntry[OVERVIEW_HOOKED];
                hookedOverviewEntry = undefined;
            }
            if (hookedOverlayStoreProto && origPlaytimeDesc) {
                Object.defineProperty(hookedOverlayStoreProto, "playtime_forever", origPlaytimeDesc);
                delete hookedOverlayStoreProto[PLAYTIME_HOOKED];
                hookedOverlayStoreProto = undefined;
            }
        },
    };
}
