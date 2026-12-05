// Game titles as the backend compares them (store_service.norm_title / loose_title). Pure; no imports.

/** A title as the backend compares it (store_service.norm_title): lower case, letters and digits only. Pure. */
export function normTitle(title: unknown): string {
    return String(title ?? "").toLowerCase().replace(/[^a-z0-9]/g, "");
}

const LOOSE_TAILS = ["standard edition", "deluxe edition", "ultimate edition", "premium edition", "gold edition", "complete edition",
    "definitive edition", "game of the year edition", "goty edition", "goty", "anniversary edition", "enhanced edition",
    "windows 10 edition", "for windows 10", "for windows", "windows edition", "pc edition", "windows 10", "windows", "pc", "edition"];
/** store_service.loose_title: the "user already has this game" key (edition and platform words, brackets and signs go). Pure. */
export function looseTitle(title: unknown): string {
    let t = ` ${String(title ?? "").toLowerCase().replace(/\([^)]*\)|\[[^\]]*\]/g, " ").replace(/[^a-z0-9]+/g, " ")} `;
    for (let changed = true; changed; ) {
        changed = false;
        for (const tail of LOOSE_TAILS) {
            const m = new RegExp(`^(.*?)\\s+${tail.replace(/ /g, "\\s+")}\\s*$`).exec(t);
            if (m?.[1] && /[a-z0-9]/.test(m[1])) {
                t = `${m[1]} `;
                changed = true;
                break;
            }
        }
    }
    return t.replace(/[^a-z0-9]/g, "");
}

/** Does `title` name the same game as `other`, strictly or loosely? Pure. */
export function sameGame(title: unknown, other: unknown): boolean {
    const a = normTitle(title);
    if (a && a === normTitle(other)) return true;
    const b = looseTitle(title);
    return b !== "" && b === looseTitle(other);
}

