/**
 * Pure state machine, types and helpers for the Cartridge page's LinkWizard popup (ADR-0122).
 * No React or Steam imports so unit tests run in Node without mocks.
 */

export const FIND_TIMEOUT_MS = 30_000;
export const SAVE_TIMEOUT_MS = 60_000;

export interface LinkChoice {
    key: string;
    label: string;
    details?: string;
    warning?: string;
}

/** A Steam store search result (ports/backend StoreCandidate, repeated here to keep this file import-free). */
export interface SteamCandidate {
    steam_appid: number;
    name: string;
    by_id?: boolean;
    kind?: string;
    unverified?: boolean;
}

/** One Steam search result as a popup choice: an id with no store page takes the name Steam's own library knows, if any. */
export function steamChoice(c: SteamCandidate, libraryName: (appid: number) => string | undefined = ownedName): LinkChoice {
    const owned = c.unverified ? libraryName(c.steam_appid) : undefined;
    const warning = c.unverified
        ? "Steam's store has no page for this app (unlisted, removed or region-locked). Linking still works if the ID is right: check the game's page after."
        : c.kind && c.kind !== "game"
            ? `This Steam app is a ${c.kind}, not a game.`
            : undefined;
    return {
        key: String(c.steam_appid),
        label: owned ?? c.name,
        details: `Steam app ${c.steam_appid}${c.by_id ? " · found by its ID" : ""}`,
        ...(warning ? { warning } : {}),
    };
}
/** The name Steam's library shows for an app the user owns (a game bought before it was unlisted). */
function ownedName(appid: number): string | undefined {
    try {
        const n = (globalThis as any).appStore?.GetAppOverviewByAppID?.(appid)?.display_name;
        return typeof n === "string" && n.trim() !== "" ? n : undefined;
    } catch {
        return undefined;
    }
}

/** An IGDB search result (ports/backend IgdbCandidate, repeated here to keep this file import-free). */
export interface IgdbGame {
    igdb_id: number;
    name: string;
    year?: number;
    platforms?: unknown;
}

/** One IGDB title search result as a popup choice: the year and platforms tell same-named games apart. */
export function igdbChoice(c: IgdbGame): LinkChoice {
    const platforms = Array.isArray(c.platforms) ? c.platforms.join(", ") : "";
    return { key: String(c.igdb_id), label: c.name, details: [c.year, platforms, `IGDB #${c.igdb_id}`].filter(Boolean).join(" · ") };
}

/** A VNDB search result (ports/backend VndbCandidate, repeated here to keep this file import-free). */
export interface VndbGame {
    vndb_id: number;
    name: string;
    year?: number;
    platforms?: unknown;
}

/** One VNDB title search result as a popup choice: the year and platforms tell entries apart. */
export function vndbChoice(c: VndbGame): LinkChoice {
    const platforms = Array.isArray(c.platforms) ? c.platforms.join(", ") : "";
    return { key: String(c.vndb_id), label: c.name, details: [c.year, platforms, `VNDB v${c.vndb_id}`].filter(Boolean).join(" · ") };
}

export interface LinkSource {
    id: string; // "steam" | "igdb" | "screenscraper" | "ra" | "pack" | "none"
    name: string;
    fields: { label: string; description: string; placeholder?: string }[];
    parse(values: string[]): string | undefined;
    /** Its search reads this PC only (a store's installed games): a timeout is the plugin being busy, not the connection. */
    local?: boolean;
    find(query: string): Promise<{ choices: LinkChoice[]; error?: string; note?: string }>;
    save(choice: LinkChoice): Promise<{ message?: string; error?: string }>;
}

export type WizardStep =
    | { at: "input" }
    | { at: "finding" }
    | { at: "confirm"; choices: LinkChoice[]; picked: number; note?: string }
    | { at: "saving"; choice: LinkChoice }
    | { at: "result"; ok: boolean; text: string; failedAt?: "find" | "save"; choice?: LinkChoice };

/** Resolves with `work`'s answer, or rejects with Error("timeout") after `ms`. Never cancels `work`. */
export function withTimeout<T>(
    work: Promise<T>,
    ms: number,
    timer: (fn: () => void, delay: number) => unknown = setTimeout,
): Promise<T> {
    return new Promise<T>((resolve, reject) => {
        let settled = false;
        timer(() => {
            if (settled) return;
            settled = true;
            reject(new Error("timeout"));
        }, ms);
        work.then(
            (val) => {
                if (settled) return;
                settled = true;
                resolve(val);
            },
            (err) => {
                if (settled) return;
                settled = true;
                reject(err);
            },
        );
    });
}

const HASH_LINES: Record<string, string> = {
    verified: "✓ Your ROM's hash matches this game: unlocks will be detected.",
    mismatch: "⚠ Your ROM's hash belongs to another RetroAchievements game. The list will show, but unlocks may not be detected.",
    unmapped: "⚠ RetroAchievements does not know your ROM's hash. The list will show, but unlocks may not be detected.",
    hash_failed: "⚠ Your ROM could not be hashed.",
    no_rom: "⚠ No ROM found in this shortcut's command.",
};

/** Line shown under a RetroAchievements match in the Confirm step (D1). */
export function hashLine(status: string | undefined): string | undefined {
    if (!status || status === "none") return undefined;
    return HASH_LINES[status];
}

/**
 * Human-readable timeout message for `ms` (30 s for search/preview, 60 s for save). `local`: the source reads this PC only, so
 * the connection is not the cause (testers read "check your connection" as "the EA app is down", 2026-12-18).
 */
export function timeoutText(ms: number, local = false): string {
    const secs = Math.round(ms / 1000);
    if (local) return `Steam Cartridges did not answer in ${secs} s: it is busy with other work (this list is read from this PC, not online). Press Retry in a moment`;
    return `did not answer in ${secs} s; check your connection and press Retry`;
}

/** A bare positive integer, else undefined. */
export function igdbId(input: string): number | undefined {
    const cleaned = input.trim();
    const num = parseInt(cleaned, 10);
    return !isNaN(num) && num > 0 && String(num) === cleaned ? num : undefined;
}

/** What the IGDB field accepts: an id, or a title of at least 2 characters. */
export function igdbQuery(input: string): string | undefined {
    const t = input.trim();
    return t.length >= 2 || igdbId(t) !== undefined ? t : undefined;
}

/** A bare positive integer, or the id in a screenscraper.fr game page address (`gameid=1234`), else undefined. */
export function ssId(input: string): number | undefined {
    const cleaned = input.trim();
    const fromUrl = cleaned.match(/gameid=(\d+)/i)?.[1];
    const num = parseInt(fromUrl ?? cleaned, 10);
    return !isNaN(num) && num > 0 && (fromUrl !== undefined || String(num) === cleaned) ? num : undefined;
}

/** Steam title search requires at least 2 non-whitespace characters. */
export function steamQuery(input: string): string | undefined {
    const t = input.trim();
    return t.length >= 2 ? t : undefined;
}

/** Extract a positive VNDB id from "v2002", "2002", or "https://vndb.org/v2002", else undefined. */
export function vndbId(input: string): number | undefined {
    const cleaned = input.trim();
    const fromUrl = cleaned.match(/vndb\.org\/v(\d+)/i)?.[1];
    const fromPrefix = cleaned.match(/^v(\d+)$/i)?.[1];
    const raw = fromUrl ?? fromPrefix ?? (/^\d+$/.test(cleaned) ? cleaned : undefined);
    if (!raw) return undefined;
    const n = Number(raw);
    return Number.isInteger(n) && n > 0 ? n : undefined;
}

/** A VNDB search or direct id/URL input: accepts any valid VNDB id, or a title of 2+ characters. */
export function vndbQuery(input: string): string | undefined {
    const t = input.trim();
    if (vndbId(t) !== undefined) return t;
    return t.length >= 2 ? t : undefined;
}
