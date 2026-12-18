// ADR-0123: real trophy rarity from Exophase for the core's emulator lists (RPCS3, shadPS4, Vita3K, Xenia). Their files hold
// no rarity, so the core shows a per-grade default until a provider writes the real figure (core API 1.4.0).
//
// Exophase's API is unofficial: everything here is optional. The core works the same without it; the backend caches every
// answer on disk and pauses itself on 429 / 5xx / Cloudflare / a changed reply (exophase_rarity.lua). This job:
//   - starts 90 s after the core is ready (never during Steam's start), once per Steam start;
//   - asks at most MAX_PER_START lists, GAP_MS apart, and stops at the first "paused" (Exophase down or refusing);
//   - is off with the "Trophy rarity for emulator games" setting, and does nothing with a core older than 1.4.0.
import { backend } from "./backend";
import { logger } from "./logger";
import { setting } from "./settings/current";
import { EXOPHASE_ENABLED } from "./exophase-switch";

const START_DELAY_MS = 90_000;
const GAP_MS = 4_000;
const MAX_PER_START = 6;

interface RarityCore {
    version?: string;
    listAchievementSetsForRarity?(): Promise<unknown>;
    reportAchievementRarity?(appid: number, rarity: Record<string, number>, opts: { providerId: string }): Promise<{ ok: boolean; written: number }>;
}

interface WantedSet {
    appid: number;
    title: string;
    setTitle?: string;
    platform: string;
    achievements: { id: string; name: string }[];
}

const wait = (ms: number) => new Promise((r) => setTimeout(r, ms));

/** The core's list, coerced (a Lua empty list reaches the frontend as {}: guardrail 21). */
export function asWanted(raw: unknown): WantedSet[] {
    const out: WantedSet[] = [];
    for (const s of Array.isArray(raw) ? raw : []) {
        const appid = Number((s as any)?.appid);
        const list = Array.isArray((s as any)?.achievements) ? (s as any).achievements : [];
        if (!Number.isFinite(appid) || appid <= 0 || list.length === 0) continue;
        out.push({
            appid,
            title: String((s as any)?.title ?? ""),
            ...(typeof (s as any)?.setTitle === "string" && (s as any).setTitle ? { setTitle: (s as any).setTitle as string } : {}),
            platform: String((s as any)?.platform ?? ""),
            achievements: list.map((a: any) => ({ id: String(a?.id ?? ""), name: String(a?.name ?? "") })).filter((a: any) => a.id !== ""),
        });
    }
    return out;
}

let started = false;

/** Runs the job once for this Steam start. Never throws. */
export async function runRarityFill(core: RarityCore, opts: { delayMs?: number; gapMs?: number } = {}): Promise<{ asked: number; written: number; stopped?: string }> {
    const result = { asked: 0, written: 0 } as { asked: number; written: number; stopped?: string };
    try {
        if (typeof core?.listAchievementSetsForRarity !== "function" || typeof core?.reportAchievementRarity !== "function") {
            logger.note("[exophase:rarity] not run: the core is older than API 1.4.0 (steam-cartridges 0.7.9-beta+)");
            return { ...result, stopped: "core-too-old" };
        }
        if (!EXOPHASE_ENABLED) {
            logger.note("[exophase:rarity] not run: Exophase is off (ADR-0137); lists keep their rarity");
            return { ...result, stopped: "exophase-off" };
        }
        await wait(opts.delayMs ?? START_DELAY_MS);
        if (setting("exophaseRarity") === false) {
            logger.note("[exophase:rarity] not run: the setting is off (lists keep their estimated rarity)");
            return { ...result, stopped: "off" };
        }
        const sets = asWanted(await core.listAchievementSetsForRarity().catch(() => []));
        if (sets.length === 0) {
            logger.note("[exophase:rarity] lists wanted=0 (no emulator list without real rarity)");
            return result;
        }
        const counts: Record<string, number> = {};
        for (const s of sets.slice(0, MAX_PER_START)) {
            if (result.asked > 0) await wait(opts.gapMs ?? GAP_MS);
            result.asked++;
            const res = await backend.exophaseRarity({ title: s.title, alt_title: s.setTitle, platform: s.platform, achievements: s.achievements }).catch(() => undefined);
            if (!res || !res.ok || !res.rarity) {
                const why = res?.reason ?? "no-answer";
                counts[why] = (counts[why] ?? 0) + 1;
                if (why === "paused" || why === "cloudflare" || why === "shape" || why === "network") {
                    result.stopped = why;
                    break;
                }
                continue;
            }
            const w = await core.reportAchievementRarity(s.appid, res.rarity, { providerId: "exophase" }).catch(() => undefined);
            if (w?.ok) result.written += w.written;
            counts[res.cached ? "cached" : "found"] = (counts[res.cached ? "cached" : "found"] ?? 0) + 1;
        }
        const tally = Object.entries(counts).map(([k, v]) => `${k}=${v}`).join(" ");
        logger.note(`[exophase:rarity] lists wanted=${sets.length} asked=${result.asked} figures-written=${result.written}${tally ? " " + tally : ""}${result.stopped ? ` stopped=${result.stopped}` : ""}`);
    } catch (err) {
        logger.warn("[exophase:rarity] fill failed (the lists keep their default rarity):", err);
    }
    return result;
}

/** Called once the core is there (index.tsx withCore). */
export function installRarityFill(core: RarityCore): void {
    if (started) return;
    started = true;
    void runRarityFill(core);
}
