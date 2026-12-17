// What the plugin needs from inside Steam, by feature, and whether this Steam build still has it.
//
// Each lookup of a Steam component declares itself here. The entry point reports once per start in the log users send
// (`[steam-parts]`): what is missing, which feature that costs, and WHY the lookup failed, so a Steam change can be fixed from the
// log alone. Log only: users are not shown anything (ADR-0136). No import: kernel-like, tested in Node.

/** `true` when found; otherwise why not, in a few words ("2 matches, need 1"). `false` when there is nothing to add. */
export type PartAnswer = boolean | string;

interface Part {
    feature: string;
    found: () => PartAnswer;
}

const parts = new Map<string, Part>();

/** `id` names the lookup in the log; `feature` is what a user loses without it. `found` must be safe to call at any time. */
export function declarePart(id: string, feature: string, found: () => PartAnswer): void {
    parts.set(id, { feature, found });
}

export interface MissingPart {
    id: string;
    feature: string;
    why: string;
}
export interface PartsReport {
    total: number;
    missing: MissingPart[];
}

export function steamParts(): PartsReport {
    const missing: MissingPart[] = [];
    for (const [id, part] of parts) {
        let answer: PartAnswer;
        try {
            answer = part.found();
        } catch (err) {
            const e = err as { name?: unknown; message?: unknown } | undefined;
            answer = `the lookup threw ${String(e?.name ?? "Error")}: ${String(e?.message ?? err)}`;
        }
        if (answer !== true) missing.push({ id, feature: part.feature, why: (answer || "not found").slice(0, 160) });
    }
    return { total: parts.size, missing };
}

/** The report as log lines: one summary, then one line per missing part. Pure. */
export function partsLines(r: PartsReport, where: string): string[] {
    return [
        `found ${r.total - r.missing.length}/${r.total}; ${where}${r.missing.length ? `; missing: ${r.missing.map((m) => m.id).join("|")}` : ""}`,
        ...r.missing.map((m) => `missing ${m.id}: ${m.why}. Off: ${m.feature}`),
    ];
}
