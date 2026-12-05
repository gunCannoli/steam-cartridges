// Which Steam collection a store's games are filed in (ADR-0128). Pure, no imports, so a unit test can load it.

/** The name 0.2.0-0.7.x gave a store's collection when the user already had one with the store's name (ADR-0115 4; no longer created). */
export function legacyCollectionName(storeName: string): string {
    return `${storeName} (Third Party)`;
}

/**
 * The collection a store's games are filed in (ADR-0128, supersedes ADR-0115 decision 4): the one whose id this plugin
 * recorded (`ownCollections`); else an existing collection with the store's name (the user's own "Xbox", or a legacy
 * "Xbox (Third Party)"), which is then recorded and reused, never duplicated; else a new collection with the plain store name.
 * A dynamic collection cannot take apps and is never picked. Pure over the list.
 */
export function pickCollection(all: any[], name: string, recordedId: string | undefined): { collection: any; how: "recorded" | "existing" | "legacy" | "none" } {
    const usable = (c: any) => c && c.bIsDynamic !== true;
    const recorded = recordedId ? all.find((c) => c?.id === recordedId && usable(c)) : undefined;
    if (recorded) return { collection: recorded, how: "recorded" };
    const same = all.find((c) => usable(c) && c.displayName === name);
    if (same) return { collection: same, how: "existing" };
    const legacy = all.find((c) => usable(c) && c.displayName === legacyCollectionName(name));
    return legacy ? { collection: legacy, how: "legacy" } : { collection: undefined, how: "none" };
}
