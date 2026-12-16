/**
 * Does a game have a Game data source? (pure, `import type` only so Node runs its tests.) The Properties > Cartridge page puts
 * the source card first, in red, only when the answer is no. It used to ask only for a hand link (`linked`), so a game matched
 * by Library Setup (an IGDB or ScreenScraper id, no `linked`: Demon's Souls) read as unmatched and kept the source on top.
 */
export interface SourceInputs {
    /** A Steam game the shortcut is linked to (mapping), or null. */
    link?: unknown;
    /** An IGDB or ScreenScraper game linked by hand, or null. */
    linked?: unknown;
    metadata?: { igdb_id?: unknown; ss_id?: unknown; vndb_id?: unknown; steam_appid?: unknown; matched_title?: unknown };
}

function set(v: unknown): boolean {
    return typeof v === "number" ? Number.isFinite(v) && v > 0 : typeof v === "string" ? v.trim() !== "" : !!v;
}

/** `storeLinked`: a store game (Xbox, GOG, ...) is linked to the shortcut. Any one of these is a source. */
export function hasGameSource(i: SourceInputs, storeLinked: boolean): boolean {
    const m = i.metadata ?? {};
    return !!i.link || !!i.linked || storeLinked || set(m.igdb_id) || set(m.ss_id) || set(m.vndb_id) || set(m.steam_appid);
}
