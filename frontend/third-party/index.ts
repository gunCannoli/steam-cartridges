import { toShortcutId, toUnsigned } from "../kernel/appid";
import { backend } from "./backend";
import { logReport, logSettingsChanged, noteLoggedSettings } from "./diagnostics";
import { installEpicLauncher, refreshEpicList } from "./epic-launcher";
import { installLifecycle, onLaunched } from "./lifecycle";
import { logger } from "./logger";
import { installPush, storesChanged } from "./push";
import { installRarityFill } from "./rarity-fill";
import { onSettingChange, onSourcesChanged, storesOn } from "./settings/current";
import { onSettingChange as onCoreSettingChange } from "../settings/settings";
import { backend as coreBackend } from "../ports/backend";
import { installStoreMute } from "./store-mute";
import { installStoreSync, resetTick, runSync } from "./store-sync";

let started = false;

export function initThirdParty(extensionApi: any): void {
    if (started) return;
    started = true;
    (window as any).__STEAM_CARTRIDGES_MERGED_THIRD_PARTY__ = true;

    const loaded = (window as any).PLUGIN_LIST as Record<string, unknown> | undefined;
    const standaloneLoaded = Boolean(loaded && (loaded["steam-cartridges-third-party"] || loaded["steam-cartridges-third-party-dev"]));
    logReport();
    noteLoggedSettings();
    if (standaloneLoaded) {
        // The first start after the update: Millennium loaded the standalone plugin before the backend took it out of
        // enabledPlugins. Two auto-add loops writing two data folders would add the same games twice, so this session
        // leaves the store loops to the standalone copy; the next start runs only these.
        logger.note("[core] standalone steam-cartridges-third-party is loaded in this session: store loops left to it until the next start (it is disabled for future starts)");
        return;
    }
    installLifecycle();
    installStoreMute();
    installEpicLauncher();
    installStoreSync((_appid, kind) => {
        if (kind === "epic") void refreshEpicList();
    });
    onLaunched((appid) => {
        if (!storesOn().rockstar || toShortcutId(appid) === undefined) return;
        setTimeout(() => {
            const running = ((window as any).SteamUIStore?.RunningApps ?? []) as { appid: number }[];
            const underSteam = running.some((a) => toUnsigned(a?.appid) === appid);
            void backend.storeRockstarLaunchCheck(appid, underSteam, 20).catch(() => undefined);
        }, 20_000);
    });
    // A store added as a game source (Settings › Game sources, ADR-0127): look at once, but only after onboarding. During
    // onboarding the games wait for step 4 (Library Setup adds and confirms them); after it they are added and wait in
    // "Games to set up" for the user's confirmation (the user, 2026-12-02).
    const sourceAdded = () => {
        void coreBackend.getSetupState().then((st: any) => {
            if (st?.onboarded === false) return;
            resetTick();
            void runSync();
        }).catch(() => undefined);
    };
    onSourcesChanged(sourceAdded);
    onCoreSettingChange((key) => {
        if (key === "services") sourceAdded();
    });
    onSettingChange((key) => {
        logSettingsChanged();
        if (key === "autoAddInstalled") {
            resetTick();
            void runSync();
        }
        if (key === "skipOnSteam") {
            storesChanged();
        }
    });
    if (extensionApi) {
        installPush(extensionApi);
        installRarityFill(extensionApi);
    }
}
