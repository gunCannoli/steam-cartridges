// Achievement pushes, in one place: every set this plugin gives steam-cartridges goes through `reportSet`.
//
// 1. Steam first: steam-cartridges matches the game to its Steam app (by the saved match, else by the exact title when the
//    achievement names agree) and takes Steam's icons, grey locked icons, rarity and hidden flag. Its answer lists the ids that
//    kept the store's own icon (`kept`).
// 2. Those icons are fixed here: Steam draws an achievement in a square (184 px), a store's may be wider (Xbox sends many at
//    1920x1080), which Steam would stretch or squeeze. Every icon is cut to its centre square (what does not
//    fit is cut away, nothing stretched); every icon, square or not, is made 128 px (0.3.0: a square 1080 px Xbox picture is
//    still megabytes, and Steam and Steam Cartridges would fetch it at every start; 8thhood 2026-11-28). It is a PNG, like
//    every other achievement icon (ADR-0126): the backend writes it as a file under Steam's steamui and remembers its
//    steamloopback.host address (icon_cache), an icon that cannot be read too ("x"), so an image is downloaded once, ever;
//    the set is pushed once more with the fixed icons.
import { backend } from "./backend";
import { logger } from "./logger";
import { type AchSet, ICON_FILE_BASE, UNREADABLE, applyCache, cacheAnswers } from "./ach-icon-cache";

export { type AchSet, ICON_FILE_BASE, UNREADABLE, applyCache, cacheAnswers, isFixedIcon } from "./ach-icon-cache";

export interface CoreSetApi {
    reportAchievementSet?(appid: number, set: unknown, opts: { providerId: string }): Promise<{ ok: boolean; new: string[]; kept?: string[] }>;
}

const SIZE = 128;

const POOL = 4;
/** Guardrail 26: icon downloads per session (each is once ever, kept in icon_cache); the rest wait for the next start. */
export const MAX_DOWNLOADS = 300;
let downloads = 0;
let budgetTold = false;

/** The centre square of a w x h picture: { sx, sy, side } (pure). */
export function centreSquare(w: number, h: number): { sx: number; sy: number; side: number } {
    const side = Math.min(w, h);
    return { sx: Math.floor((w - side) / 2), sy: Math.floor((h - side) / 2), side };
}

/** One icon: a 128 px PNG data: URL (its centre square), "x" (could not be read: left as it is, never asked again), or undefined (timed out). */
async function fix(url: string): Promise<string | undefined> {
    try {
        const img = await new Promise<HTMLImageElement>((resolve, reject) => {
            const i = new Image();
            i.crossOrigin = "anonymous";
            i.onload = () => resolve(i);
            i.onerror = () => reject(new Error("load"));
            window.setTimeout(() => reject(new Error("timeout")), 20_000);
            i.src = url;
        });
        const w = img.naturalWidth;
        const h = img.naturalHeight;
        if (!(w > 0 && h > 0)) return UNREADABLE;
        // Always the centre square (a square picture is the whole picture): never stretched, never off-centre.
        const { sx, sy, side } = centreSquare(w, h);
        const canvas = document.createElement("canvas");
        canvas.width = SIZE;
        canvas.height = SIZE;
        const ctx = canvas.getContext("2d");
        if (!ctx) return UNREADABLE;
        ctx.drawImage(img, sx, sy, side, side, 0, 0, SIZE, SIZE);
        const data = canvas.toDataURL("image/png");
        return data.startsWith("data:image/png;base64,") ? data : UNREADABLE;
    } catch (err) {
        // a tainted canvas (no CORS), a dead link: the original icon stays, never asked again; a timeout is asked next start
        return (err as Error)?.message === "timeout" ? undefined : UNREADABLE;
    }
}

let background: Promise<unknown> = Promise.resolve();

/** The fixing runs behind the pushes, one game at a time (images are large; the pushes must not wait for them). */
async function fixIcons(core: CoreSetApi, providerId: string, appid: number, set: AchSet, kept: string[]): Promise<void> {
    const cache = (await backend.storeIconCache(appid).catch(() => undefined))?.entries ?? {};
    const todo = new Set<string>();
    let fromCache = 0;
    for (const a of set.achievements) {
        if (!kept.includes(String(a.id)) || typeof a.icon !== "string" || !a.icon.startsWith("https://")) continue;
        if (cacheAnswers(cache[a.icon])) fromCache++;
        else todo.add(a.icon);
    }
    let urls = [...todo];
    const room = Math.max(0, MAX_DOWNLOADS - downloads);
    if (urls.length > room) {
        if (!budgetTold) {
            budgetTold = true;
            logger.note(`[icons] session budget reached (${MAX_DOWNLOADS} downloads): the remaining icons are fixed at the next start`);
        }
        urls = urls.slice(0, room);
    }
    downloads += urls.length;
    if (urls.length === 0) return;
    const fresh: Record<string, string> = {};
    let next = 0;
    await Promise.all(
        Array.from({ length: Math.min(POOL, urls.length) }, async () => {
            while (next < urls.length) {
                const url = urls[next++]!;
                const out = await fix(url);
                if (out) fresh[url] = out;
            }
        }),
    );
    const cropped = Object.values(fresh).filter((v) => v.startsWith("data:")).length;
    const unreadable = Object.values(fresh).filter((v) => v === UNREADABLE).length;
    // The backend answers what it stored: a fixed PNG is now its file's address (a data: URL only when it could not write).
    const stored = Object.keys(fresh).length > 0 ? await backend.storeIconCachePut(appid, fresh).catch(() => undefined) : undefined;
    const answer = stored?.entries && typeof stored.entries === "object" && !Array.isArray(stored.entries) ? stored.entries : {};
    const all = { ...cache, ...fresh, ...answer };
    const asFiles = Object.keys(fresh).filter((u) => all[u]?.startsWith(ICON_FILE_BASE)).length;
    logger.note(`[icons] ${appid}: store icons kept=${kept.length} checked=${urls.length} made-128px=${cropped} files=${asFiles} unreadable=${unreadable} timed-out=${urls.length - cropped - unreadable} cached=${fromCache}`);
    if (cropped > 0) await core.reportAchievementSet?.(appid, applyCache(set, all), { providerId }).catch(() => undefined);
}

/** Push a player's achievement set (see the top of this file). Resolves to the core's answer for the first push. */
export async function reportSet(core: CoreSetApi, appid: number, rawSet: unknown, providerId: string): Promise<{ ok: boolean; new: string[] } | undefined> {
    if (!core.reportAchievementSet || !rawSet || !Array.isArray((rawSet as AchSet).achievements)) return undefined;
    const set = rawSet as AchSet; // a secret achievement stays `hidden`: Steam hides its picture and text until it is unlocked
    const cache = (await backend.storeIconCache(appid).catch(() => undefined))?.entries ?? {};
    const res = await core.reportAchievementSet(appid, applyCache(set, cache), { providerId }).catch(() => undefined);
    const kept = Array.isArray(res?.kept) ? res!.kept!.map(String) : [];
    if (kept.length > 0) {
        background = background.then(() => fixIcons(core, providerId, appid, set, kept)).catch((err) => logger.warn("icon fix failed:", err));
    }
    return res;
}
