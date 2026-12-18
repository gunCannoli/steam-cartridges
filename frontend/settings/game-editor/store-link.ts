/**
 * The Cartridge page's "Store game" source (ADR-0122 phase 2, ADR-0117 links): a shortcut linked by hand to a game
 * installed from a store gets that store's Game Info, art and achievements; the shortcut itself never changes. Pure.
 */
import { toUnsigned } from "../../kernel/appid.ts";
import { looseTitle, normTitle } from "../../third-party/titles.ts";
import { EXOPHASE_ENABLED } from "../../third-party/exophase-switch.ts";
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

/** The stores the Game data source dropdown can offer (Epic stays with its own plugin, the user 2026-12-05). */
export const GAME_SOURCE_STORES = ["xbox", "gog", "ubisoft", "ea", "battlenet"] as const;

/** The services flag that adds each store as a game source (Settings › Game sources). */
const STORE_FLAG: Record<string, string> = { xbox: "storeXboxEnabled", gog: "storeGogEnabled", ubisoft: "storeUbisoftEnabled", ea: "storeEaEnabled", battlenet: "storeBattlenetEnabled" };

/**
 * The stores that get an entry in the dropdown: the linkable ones the user added as a game source, plus the one the game
 * is linked to now (so its state shows even when that store was removed since). In GAME_SOURCE_STORES order. Pure.
 */
export function dropdownStores(services: Record<string, unknown> | undefined, linkedKind?: string): string[] {
    return GAME_SOURCE_STORES.filter((k) => services?.[STORE_FLAG[k]!] === true || k === linkedKind);
}

/** What a store's account can do, from StoreAccounts (booleans only). */
export interface AccountState {
    xbox?: { signed_in?: boolean };
    gog?: { signed_in?: boolean };
    ubisoft?: { signed_in?: boolean };
    exophase?: { configured?: boolean };
}

/**
 * The advice for a store game's achievements, or undefined when nothing is missing (pure): Xbox, GOG and Ubisoft have their own
 * achievements once signed in; EA and Battle.net have them only through Exophase. Exophase is recommended only when it is not
 * added yet, and the sign-in only when the account is not signed in.
 */
export function achievementAdvice(kind: string, a: AccountState | undefined, exophaseOn: boolean = EXOPHASE_ENABLED): string | undefined {
    const exophase = exophaseOn && a?.exophase?.configured === true;
    const own = kind === "xbox" || kind === "gog" || kind === "ubisoft";
    if (own) {
        if ((a as Record<string, { signed_in?: boolean } | undefined> | undefined)?.[kind]?.signed_in === true) return undefined;
        const name = LINKABLE_STORES[kind] ?? kind;
        // ADR-0137: Exophase off, so the sign-in is the only way.
        if (!exophaseOn) return `For its achievements, sign in to ${name} (Settings › Achievements › Add source).`;
        return exophase
            ? `Its achievements need a ${name} sign-in (Settings › Achievements › Add source); until then Exophase gives them.`
            : `For its achievements, sign in to ${name} or add Exophase (Settings › Achievements › Add source).`;
    }
    if (!exophaseOn) return `${LINKABLE_STORES[kind] ?? kind} achievements are not available: they came only through Exophase, which is turned off.`;
    return exophase ? undefined : `${LINKABLE_STORES[kind] ?? kind} achievements come through Exophase: add it under Settings › Achievements › Add source.`;
}

/** Whether linking a shortcut to this store supplies Game Info / artwork (Xbox, Epic) or only a store link / achievements. */
export function storeHasMetadata(kind: string): boolean {
    return kind === "xbox" || kind === "epic";
}

/**
 * Clear message when a local store search returns 0 matches (pure): tells the user how many games of that store were
 * found on this PC and reminds them they can leave the box empty to list them all.
 */
export function storeEmptyMessage(kind: string, query: string, totalInstalled: number): string {
    const name = LINKABLE_STORES[kind] ?? kind;
    if (query && totalInstalled > 0) {
        return `No ${name} game matches "${query}" (${totalInstalled} installed on this PC — leave the box empty and press Search to list them all).`;
    }
    return `No ${name} game was found on this PC.`;
}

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
export function storeChoices(installed: Record<string, unknown> | undefined, query: string, appid: number, max = 30, only?: string): LinkChoice[] {
    const want = normTitle(query);
    const wantLoose = looseTitle(query);
    const scored: { score: number; choice: LinkChoice }[] = [];
    for (const kind of Object.keys(LINKABLE_STORES)) {
        if (only && kind !== only) continue;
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

/**
 * Xbox games the signed-in account owns but has not installed (StoreOwnedXbox), whose title contains what was typed, as choices.
 * `taken` holds the keys already offered as installed. Pure.
 */
export function ownedXboxChoices(owned: { games?: unknown } | undefined, query: string, taken: Set<string>, max = 30): LinkChoice[] {
    const want = normTitle(query);
    const wantLoose = looseTitle(query);
    const out: LinkChoice[] = [];
    for (const g of Array.isArray(owned?.games) ? (owned!.games as InstalledGame[]) : []) {
        const key = typeof g?.key === "string" ? g.key : "";
        const title = typeof g?.title === "string" ? g.title : "";
        if (!key || !title || taken.has(`xbox:${key}`)) continue;
        const t = normTitle(title);
        if (want && !(t.includes(want) || (wantLoose !== "" && looseTitle(title).includes(wantLoose)))) continue;
        out.push({ key: `xbox:${key}`, label: title, details: "Xbox, owned by your account, not installed on this PC" });
    }
    out.sort((a, b) => a.label.localeCompare(b.label));
    return out.slice(0, max);
}

/** One store's installed games as last read (kept small: what storeChoices reads). */
export interface InstalledMemoEntry {
    at: number;
    games: { key: string; title: string; inLibrary?: number; noise?: boolean }[];
}
export type InstalledMemo = Record<string, InstalledMemoEntry>;

/**
 * The memo after a StoreInstalledGames answer (pure): each linkable store the call asked for (`asked`; all when omitted) and
 * the answer lists replaces its entry, the rest stay (a store not asked for answers empty). An answer with an error, or that
 * is not an object, changes nothing. An empty Lua list arrives as `{}` (guardrail 21): an
 * empty object is an empty list here; any other non-array leaves that store's entry as it was.
 */
export function rememberInstalled(memo: InstalledMemo, res: unknown, now: number, asked?: readonly string[]): InstalledMemo {
    if (!res || typeof res !== "object" || typeof (res as { error?: unknown }).error === "string") return memo;
    const next: InstalledMemo = { ...memo };
    for (const kind of Object.keys(LINKABLE_STORES)) {
        if (asked && !asked.includes(kind)) continue;
        const raw = (res as Record<string, unknown>)[kind];
        const list = Array.isArray(raw) ? raw : raw && typeof raw === "object" && Object.keys(raw).length === 0 ? [] : undefined;
        if (!list) continue;
        const games: InstalledMemoEntry["games"] = [];
        for (const g of list as InstalledGame[]) {
            if (!g || typeof g !== "object" || typeof g.key !== "string" || typeof g.title !== "string") continue;
            games.push({
                key: g.key,
                title: g.title,
                ...(typeof g.inLibrary === "number" ? { inLibrary: g.inLibrary } : {}),
                ...(g.noise === true ? { noise: true } : {}),
            });
        }
        next[kind] = { at: now, games };
    }
    return next;
}

/** A memo read back from storage (pure): only well-formed entries of linkable stores; anything else is dropped. */
export function parseInstalledMemo(text: string | null | undefined): InstalledMemo {
    if (!text) return {};
    let raw: unknown;
    try { raw = JSON.parse(text); } catch { return {}; }
    if (!raw || typeof raw !== "object") return {};
    const out: InstalledMemo = {};
    for (const kind of Object.keys(LINKABLE_STORES)) {
        const e = (raw as Record<string, unknown>)[kind] as Partial<InstalledMemoEntry> | undefined;
        if (e && typeof e.at === "number" && Array.isArray(e.games)) out[kind] = rememberInstalled({}, { [kind]: e.games }, e.at)[kind]!;
    }
    return out;
}

/** `work`'s answer, or undefined after `ms` (or when it fails). Never cancels `work`. */
export function settleWithin<T>(work: Promise<T>, ms: number, timer: (fn: () => void, delay: number) => unknown = setTimeout): Promise<T | undefined> {
    return new Promise((resolve) => {
        let done = false;
        timer(() => { if (!done) { done = true; resolve(undefined); } }, ms);
        work.then(
            (v) => { if (!done) { done = true; resolve(v); } },
            () => { if (!done) { done = true; resolve(undefined); } },
        );
    });
}

/** "3 min ago" style age of a memo entry (pure). */
export function memoAge(at: number, now: number): string {
    const mins = Math.max(0, Math.round((now - at) / 60_000));
    if (mins < 1) return "less than a minute ago";
    if (mins < 60) return `${mins} min ago`;
    const hours = Math.round(mins / 60);
    if (hours < 48) return `${hours} h ago`;
    return `${Math.round(hours / 24)} days ago`;
}
