export const MORE_STORES = {
    gog: "GOG",
    ubisoft: "Ubisoft Connect",
    ea: "EA app",
    battlenet: "Battle.net",
    humble: "Humble",
    amazon: "Amazon Games",
    itch: "itch.io",
} as const;
export type MoreStoreId = keyof typeof MORE_STORES;
export const MORE_STORE_IDS = Object.keys(MORE_STORES) as MoreStoreId[];

/**
 * Every store auto-add reads, each a game source (services.<flag>): its installed games are read on this PC, no sign-in
 * (ADR-0127, the user 2026-12-05: Xbox, GOG and Ubisoft joined the six of 2026-12-02). Signing in to Xbox, GOG or Ubisoft
 * is an achievement source only.
 */
export const LOCAL_STORE_FLAGS = {
    xbox: "storeXboxEnabled",
    gog: "storeGogEnabled",
    ubisoft: "storeUbisoftEnabled",
    battlenet: "storeBattlenetEnabled",
    ea: "storeEaEnabled",
    humble: "storeHumbleEnabled",
    amazon: "storeAmazonEnabled",
    itch: "storeItchEnabled",
    rockstar: "storeRockstarEnabled",
} as const;
export type LocalStoreId = keyof typeof LOCAL_STORE_FLAGS;

export interface SourceStores {
    epic: boolean; xbox: boolean; rockstar: boolean; gog: boolean; ubisoft: boolean; ea: boolean; battlenet: boolean;
    humble: boolean; amazon: boolean; itch: boolean; more: MoreStoreId[];
}

/**
 * The stores auto-add may add games for, from the game sources the user added (pure): a store is on only when its flag is
 * true (ADR-0127: a sign-in no longer counts), Epic never (ADR-0109: the steam-epic-games plugin).
 */
export function storesFromSources(services: Record<string, unknown> | undefined): SourceStores {
    const local = (id: LocalStoreId) => (services ?? {})[LOCAL_STORE_FLAGS[id]] === true;
    const out: SourceStores = {
        epic: false,
        xbox: local("xbox"),
        gog: local("gog"),
        ubisoft: local("ubisoft"),
        rockstar: local("rockstar"),
        ea: local("ea"),
        battlenet: local("battlenet"),
        humble: local("humble"),
        amazon: local("amazon"),
        itch: local("itch"),
        more: [],
    };
    out.more = MORE_STORE_IDS.filter((id) => out[id as keyof SourceStores] === true);
    return out;
}

/** The stores whose sign-in turned auto-add on before ADR-0127. */
export const SIGN_IN_STORES = ["xbox", "gog", "ubisoft"] as const;

/**
 * ADR-0127 carry-over (pure): the stores signed in (or expired) before the split get their game source, so an updating
 * user's auto-add does not stop. Answers the services to save and the stores added; a store already on is left alone.
 */
export function carrySignIns(
    services: Record<string, unknown> | undefined,
    accounts: Partial<Record<(typeof SIGN_IN_STORES)[number], { signed_in?: boolean; expired?: boolean } | undefined>>,
): { services: Record<string, unknown>; added: string[] } {
    const out = { ...(services ?? {}) };
    const added: string[] = [];
    for (const id of SIGN_IN_STORES) {
        const a = accounts[id];
        if ((a?.signed_in === true || a?.expired === true) && out[LOCAL_STORE_FLAGS[id]] !== true) {
            out[LOCAL_STORE_FLAGS[id]] = true;
            added.push(id);
        }
    }
    return { services: out, added };
}

export interface ThirdPartySettings {
    services: { epicEnabled: boolean; xboxEnabled: boolean; rockstarEnabled?: boolean };
    autoAddInstalled: boolean;
    rockstarLaunchMode: "launcher" | "exe";
    moreStores: Partial<Record<MoreStoreId, { enabled?: boolean; autoAdd?: boolean }>>;
    installedOnly: boolean;
    hideNoise: boolean;
    skipOnSteam: boolean;
    epicOverlayWorkaround: boolean;
    fillFromSources: boolean;
    exophaseRarity: boolean;
    muteStoreNotifications: boolean;
    enhanceOwnShortcuts: boolean;
    ownCollections: Record<string, string>;
    autoAddEpicGames: boolean;
    epicCopiesForgotten: boolean;
}

export const DEFAULTS: ThirdPartySettings = {
    services: { epicEnabled: false, xboxEnabled: true, rockstarEnabled: true },
    autoAddInstalled: true,
    rockstarLaunchMode: "launcher",
    moreStores: {},
    installedOnly: true,
    hideNoise: true,
    skipOnSteam: true,
    epicOverlayWorkaround: false,
    fillFromSources: false,
    exophaseRarity: true,
    muteStoreNotifications: true,
    enhanceOwnShortcuts: true,
    ownCollections: {},
    autoAddEpicGames: false,
    epicCopiesForgotten: true,
};
