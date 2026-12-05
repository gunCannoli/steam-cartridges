// Bridge from third-party modules to steam-cartridges' own settings store.
import { onSettingChange as onCoreChange, setSetting as setCoreSetting, setting as coreSetting } from "../../settings/settings";
import type { SettingKey } from "../../settings/defaults";
import { backend } from "../backend";
import { logger } from "../logger";
import { DEFAULTS, LOCAL_STORE_FLAGS, MORE_STORE_IDS, carrySignIns, storesFromSources, type LocalStoreId, type MoreStoreId, type SourceStores, type ThirdPartySettings } from "./defaults";

type Key = keyof ThirdPartySettings;

const CORE_KEYS = new Set<Key>([
    "autoAddInstalled",
    "muteStoreNotifications",
    "skipOnSteam",
    "exophaseRarity",
    "rockstarLaunchMode",
    "ownCollections",
]);

export function setting<K extends Key>(key: K): ThirdPartySettings[K] {
    if (CORE_KEYS.has(key)) {
        return coreSetting(key as SettingKey) as unknown as ThirdPartySettings[K];
    }
    return DEFAULTS[key];
}

export async function setSetting<K extends Key>(key: K, value: ThirdPartySettings[K]): Promise<void> {
    if (CORE_KEYS.has(key)) {
        await setCoreSetting(key as SettingKey, value as never);
    }
}

export function onSettingChange(cb: (key: Key) => void): () => void {
    return onCoreChange((key) => {
        if (CORE_KEYS.has(key as Key)) cb(key as Key);
    });
}

export { LOCAL_STORE_FLAGS, type LocalStoreId } from "./defaults";

/**
 * The stores auto-add (and Library Setup's store steps) may add games for: only the game sources added under Game sources
 * (ADR-0127, the user 2026-12-05). A sign-in under Achievements is for achievements only. Epic never (ADR-0109: the
 * steam-epic-games plugin). A store not added keeps its games detected (Library Analytics) and its shortcuts as they are:
 * nothing is added, linked or removed for it.
 */
export function autoAddStores(): SourceStores {
    return storesFromSources(coreSetting("services" as SettingKey) as unknown as Record<string, unknown>);
}

/**
 * Once, at the first start with ADR-0127: a store signed in (or expired) under Achievements gets its game source, so an
 * updating user's auto-add keeps running for it. A failed account read decides nothing (asked again at the next start).
 */
export async function carryStoreSignIns(): Promise<void> {
    if (coreSetting("storeSignInsCarried" as SettingKey) === true) return;
    const accounts = await backend.storeAccounts().catch(() => undefined);
    if (!accounts || typeof accounts !== "object") return;
    const services = (coreSetting("services" as SettingKey) ?? {}) as Record<string, unknown>;
    const res = carrySignIns(services, accounts as Parameters<typeof carrySignIns>[1]);
    if (res.added.length > 0) await setCoreSetting("services" as SettingKey, res.services as never);
    await setCoreSetting("storeSignInsCarried" as SettingKey, true as never);
    logger.note(`[settings] game sources carried from sign-ins: ${res.added.length > 0 ? res.added.join(",") : "none"}`);
}

const sourceListeners = new Set<() => void>();
/** A store source was added or signed in (the panels call it through push.storesChanged; Metadata through the setting). */
export function sourcesChanged(): void {
    for (const fn of [...sourceListeners]) {
        try { fn(); } catch { /* a listener never breaks the panel */ }
    }
}
export function onSourcesChanged(fn: () => void): () => void {
    sourceListeners.add(fn);
    return () => sourceListeners.delete(fn);
}

/** The names of the stores auto-add runs for, for the log ("none" when no store is added). */
export function autoAddStoreNames(): string {
    const s = autoAddStores() as unknown as Record<string, unknown>;
    const names = ["xbox", "rockstar", ...MORE_STORE_IDS].filter((id) => s[id] === true);
    return names.length > 0 ? names.join(",") : "none";
}

/**
 * Once, at the first start of 0.8.0: a no-sign-in store whose games auto-add already made (Third Party before the merge)
 * is added as a source, so an updating user's auto-add keeps working for it. A store with none stays off until added.
 */
export async function seedStoreSources(): Promise<void> {
    if (coreSetting("storeSourcesSeeded" as SettingKey) === true) return;
    const seeded: string[] = [];
    const services = { ...((coreSetting("services" as SettingKey) ?? {}) as Record<string, unknown>) };
    for (const id of Object.keys(LOCAL_STORE_FLAGS) as LocalStoreId[]) {
        const res = await backend.storeAddedShortcuts(id).catch(() => undefined);
        if (!res) return; // try again next start: never decide from a failed read
        const list = Array.isArray(res.shortcuts) ? res.shortcuts : [];
        if (list.length > 0 && services[LOCAL_STORE_FLAGS[id]] !== true) {
            services[LOCAL_STORE_FLAGS[id]] = true;
            seeded.push(id);
        }
    }
    if (seeded.length > 0) await setCoreSetting("services" as SettingKey, services as never);
    await setCoreSetting("storeSourcesSeeded" as SettingKey, true as never);
    logger.info(`[settings] store sources: added from earlier auto-adds=${seeded.length > 0 ? seeded.join(",") : "none"}`);
}

export function storesOn(): Record<string, unknown> & { epic: boolean; xbox: boolean; rockstar: boolean; gog: boolean; ubisoft: boolean; ea: boolean; battlenet: boolean; humble: boolean; amazon: boolean; itch: boolean; more: MoreStoreId[] } {
    return {
        epic: false,
        xbox: true,
        rockstar: true,
        gog: true,
        ubisoft: true,
        ea: true,
        battlenet: true,
        humble: true,
        amazon: true,
        itch: true,
        more: [...MORE_STORE_IDS],
    };
}
