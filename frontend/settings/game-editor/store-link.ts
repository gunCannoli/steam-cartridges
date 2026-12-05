/**
 * The Cartridge page's "Store game" source (ADR-0122 phase 2, ADR-0117 links): a shortcut linked by hand to a game
 * installed from a store gets that store's Game Info, art and achievements; the shortcut itself never changes. Pure.
 */
import { toUnsigned } from "../../kernel/appid.ts";
import { looseTitle, normTitle } from "../../third-party/titles.ts";
import type { LinkChoice } from "./link-wizard-state.ts";

/** The stores a shortcut can be linked to (shortcut_links.KINDS), with their names. */
export const LINKABLE_STORES: Record<string, string> = {
    xbox: "Xbox",
    epic: "Epic Games",
    gog: "GOG",
    ubisoft: "Ubisoft Connect",
    ea: "EA app",
    battlenet: "Battle.net",
};

/** The more-stores ids the installed-games read is asked for (the rest are read through allowXbox / allowEpic). */
export const LINKABLE_MORE = ["gog", "ubisoft", "ea", "battlenet"];

interface InstalledGame {
    key?: unknown;
    title?: unknown;
    inLibrary?: unknown;
    noise?: unknown;
}

/** "xbox:9NBLGGH4R315" -> { kind, key }, or undefined. */
export function parseStoreKey(choiceKey: string): { kind: string; key: string } | undefined {
    const i = choiceKey.indexOf(":");
    if (i <= 0) return undefined;
    const kind = choiceKey.slice(0, i);
    const key = choiceKey.slice(i + 1);
    return LINKABLE_STORES[kind] && key ? { kind, key } : undefined;
}

/**
 * The installed store games whose title contains what was typed (letters and digits only, edition words ignored), as
 * choices; an empty query lists them all. A game already in the library as another shortcut is marked, not hidden.
 * Software (noise) is left out. At most `max`, best matches first (same title, then starts with, then contains).
 */
export function storeChoices(installed: Record<string, unknown> | undefined, query: string, appid: number, max = 30): LinkChoice[] {
    const want = normTitle(query);
    const wantLoose = looseTitle(query);
    const scored: { score: number; choice: LinkChoice }[] = [];
    for (const kind of Object.keys(LINKABLE_STORES)) {
        const list = installed?.[kind];
        if (!Array.isArray(list)) continue;
        for (const g of list as InstalledGame[]) {
            if (!g || typeof g !== "object" || g.noise === true) continue;
            const key = typeof g.key === "string" ? g.key : "";
            const title = typeof g.title === "string" ? g.title : "";
            if (!key || !title) continue;
            const t = normTitle(title);
            let score: number;
            if (!want) score = 3;
            else if (t === want || (wantLoose !== "" && looseTitle(title) === wantLoose)) score = 0;
            else if (t.startsWith(want)) score = 1;
            else if (t.includes(want)) score = 2;
            else continue;
            const other = typeof g.inLibrary === "number" && toUnsigned(g.inLibrary) !== toUnsigned(appid);
            scored.push({
                score,
                choice: {
                    key: `${kind}:${key}`,
                    label: title,
                    details: `${LINKABLE_STORES[kind]}, installed on this PC${other ? " · another shortcut already starts this game" : ""}`,
                },
            });
        }
    }
    scored.sort((a, b) => a.score - b.score || a.choice.label.localeCompare(b.choice.label));
    return scored.slice(0, max).map((s) => s.choice);
}
