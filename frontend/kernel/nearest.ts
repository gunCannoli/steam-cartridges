// Why a lookup by method names found nothing: how close the best candidate came. "has 2 of 3, lacks LoadMyAchievements" in a user's
// log says which name Steam changed, without the client at hand. Pure; runs once per missing part, never on a hot path.

function methodNames(value: unknown, shape: "class" | "instance" | "object"): readonly string[] {
    try {
        const holder = shape === "class" ? (typeof value === "function" ? value.prototype : undefined) : value && typeof value === "object" ? (shape === "object" ? value : Object.getPrototypeOf(value)) : undefined;
        return holder && typeof holder === "object" ? Object.getOwnPropertyNames(holder) : [];
    } catch {
        return []; // a value that cannot be read is no candidate
    }
}

export function nearestByMethods(values: readonly unknown[], methods: readonly string[], shape: "class" | "instance" | "object"): string {
    let best: string[] = [];
    let classHasAll = false;
    for (const v of values) {
        const names = methodNames(v, shape);
        const hits = methods.filter((m) => names.includes(m));
        if (hits.length > best.length) best = hits;
        if (shape === "instance" && !classHasAll) {
            const own = methodNames(v, "class");
            classHasAll = methods.every((m) => own.includes(m));
        }
    }
    const lead = `0 of ${values.length} exports match`;
    if (classHasAll) return `${lead}; its class is there but no live instance was reachable`;
    if (best.length === 0) return `${lead}; none has ${methods.join("/")}`;
    return `${lead}; the closest has ${best.length} of ${methods.length} methods, lacks ${methods.filter((m) => !best.includes(m)).join("/")}`;
}
