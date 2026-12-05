// The Exophase row's description. Pure, so tests/test_settings.cjs runs it against the shapes the backend really sends.
// Guardrail 21: Lua's empty table crosses the RPC as `{}`, not `[]`, so a profile with no linked services must not reach `.map`
// (0.3.0-beta: `services: {}` crashed the whole Third-party panel once Exophase was connected).

const EXO_SERVICE_LABELS: Record<string, string> = {
    xbox: "Xbox",
    epic: "Epic",
    gog: "GOG",
    uplay: "Ubisoft",
    ubisoft: "Ubisoft",
    origin: "EA",
    blizzard: "Battle.net",
};

export function exophaseSummary(exo: { username?: unknown; services?: unknown } | null | undefined): string {
    const user = typeof exo?.username === "string" && exo.username !== "" ? exo.username : "Connected";
    const list: unknown[] = Array.isArray(exo?.services) ? exo!.services : [];
    const names = Array.from(new Set(list.map((s) => (typeof s === "string" ? EXO_SERVICE_LABELS[s] : undefined)).filter(Boolean)));
    return names.length > 0 ? `${user} (${names.join(", ")}). Select to disconnect` : `${user}. Select to disconnect`;
}
