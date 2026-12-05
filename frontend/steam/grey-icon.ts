// A locked achievement's grey picture. Steam draws a locked achievement from a grey icon and an unlocked one from the colour
// one; most sources (a store's, a pack's) give only the colour one, which Steam would draw in colour while locked. The grey
// one is made here, once per picture, in memory only (stored, it would double the achievements file). Until it is ready the
// colour picture shows and `onReady` runs with the pictures that became ready, so the caller builds those games again.
//
// 0.7.6 (8thhood's report, 2026-11-28): 0.7.4 and 0.7.5 downloaded every locked colour icon of every game at each start,
// and an Xbox store "icon" is 1920x1080 art of about 5 MB: ~1,000 of them filled Steam's browser cache (htmlcache) with
// 4-5 GB, evicted and fetched again at the next start, while every finished picture rebuilt every game. Now only a picture
// that costs nothing to read is greyed: a `data:` URL (already in memory; Third Party sends its icons cropped to 128 px)
// or one on Steam's own image hosts (small icons). Any other address stays in colour, as in 0.7.3, and is never fetched
// here. A session budget caps the fetches on top, and `greyStats` counts everything for the log line.
//
// 2026-12-03: every Steam-hosted picture had failed since 0.7.6 (`[grey] failed=` equal to `fetched=` in every session):
// `cdn.cloudflare.steamstatic.com` sends no CORS header, so the `crossOrigin` load errors. The pixels are now read from
// Steam's CORS host (`steamIconCorsAddress`); the picture keeps its own address as the key and in the list Steam draws.
//
// 2026-12-04 (ADR-0126): this plugin's own icons are PNG files under Steam's steamui (steamloopback.host, same origin: read
// without a fetch from the network), and the grey picture is a PNG too (a JPEG lost a badge's transparency).

import { steamIconCorsAddress } from "./steam-icon-url.ts";

const SIZE = 128;
/** Network fetches allowed per session, on Steam's own small-icon hosts only (a brake, not an expected count). */
export const MAX_FETCHES = 400;
const ready = new Map<string, string>();
const failed = new Set<string>();
const pending = new Set<string>();
const waiting = new Set<(urls: Set<string>) => void>();
const justReady = new Set<string>();
// Pictures are made a few at a time and not while Steam is starting: hundreds at once starved the plugin's other image
// requests (a store's art failed to fetch at every start).
const MAX_AT_ONCE = 3;
const START_AFTER_MS = 10_000;
const loadedAt = Date.now();
const queue: string[] = [];
let running = 0;
let pumpTimer: ReturnType<typeof setTimeout> | undefined;
let timer: ReturnType<typeof setTimeout> | undefined;

/** Counts since start (booleans and counts only, for the `[grey]` log line). */
export const greyStats = { made: 0, failed: 0, fetched: 0, skippedRemote: 0, skippedBudget: 0, rebuilds: 0 };

/** Steam's own image hosts: achievement icons there are small (64 px JPEGs). */
const STEAM_HOSTS = /^https:\/\/([a-z0-9-]+\.)*(steamstatic\.com|steamcdn-a\.akamaihd\.net|steampowered\.com|steamcommunity\.com|steamloopback\.host)\//i;

/**
 * May this picture be greyed here? (pure)
 * - "memory": a data: URL or a file on Steam's own origin (steamloopback.host), no network;
 * - "steam": Steam's own small-icon host, one fetch;
 * - "remote": anything else (a store's CDN, possibly full-size art): never fetched for greying.
 */
export function greySourceKind(url: string): "memory" | "steam" | "remote" {
    if (/^data:image\//i.test(url)) return "memory";
    // A file Steam serves from its own steamui folder (emulator trophy icons, ADR-0125): same origin, no network.
    if (/^https:\/\/steamloopback\.host\//i.test(url)) return "memory";
    if (STEAM_HOSTS.test(url)) return "steam";
    return "remote";
}

const skippedRemote = new Set<string>();

let paused = false;
/** The load watchdog tripped (safety/watchdog.ts): no new picture is made this session; the ones made stay. */
export function pauseGreyIcons(): void {
    paused = true;
    queue.length = 0;
}

/** The grey picture, or undefined (not made yet, or it will not be: a remote store picture, a canvas it may not read). */
export function greyIconOf(url: string): string | undefined {
    const hit = ready.get(url);
    if (hit) return hit;
    if (paused) return undefined;
    if (failed.has(url) || pending.has(url)) return undefined;
    const kind = greySourceKind(url);
    if (kind === "remote") {
        if (!skippedRemote.has(url)) {
            skippedRemote.add(url);
            greyStats.skippedRemote++;
        }
        return undefined;
    }
    if (typeof document === "undefined") return undefined;
    if (kind === "steam" && greyStats.fetched >= MAX_FETCHES) {
        failed.add(url);
        greyStats.skippedBudget++;
        return undefined;
    }
    if (kind === "steam") greyStats.fetched++;
    pending.add(url);
    queue.push(url);
    pump();
    return undefined;
}

function pump(): void {
    const wait = START_AFTER_MS - (Date.now() - loadedAt);
    if (wait > 0) {
        if (pumpTimer === undefined) pumpTimer = setTimeout(() => ((pumpTimer = undefined), pump()), wait);
        return;
    }
    while (running < MAX_AT_ONCE && queue.length > 0) {
        running++;
        make(queue.shift()!);
    }
}

/** Run `fn` (shortly after) with the pictures that became ready since its last run. */
export function whenGreyReady(fn: (urls: Set<string>) => void): void {
    waiting.add(fn);
}

function done(url: string): void {
    justReady.add(url);
    if (timer !== undefined) return;
    timer = setTimeout(() => {
        timer = undefined;
        const urls = new Set(justReady);
        justReady.clear();
        greyStats.rebuilds++;
        for (const fn of [...waiting]) {
            try {
                fn(urls);
            } catch {
                /* the list is built again next time */
            }
        }
    }, 1000);
}

function make(url: string): void {
    const img = new Image();
    img.crossOrigin = "anonymous";
    const give = (value?: string) => {
        pending.delete(url);
        running--;
        pump();
        if (value) {
            ready.set(url, value);
            greyStats.made++;
            done(url);
        } else {
            failed.add(url);
            greyStats.failed++;
        }
    };
    img.onload = () => {
        try {
            const canvas = document.createElement("canvas");
            canvas.width = SIZE;
            canvas.height = SIZE;
            const ctx = canvas.getContext("2d");
            if (!ctx) return give();
            // The centre square, like every achievement icon: a picture that is not square is cut, never stretched.
            const w = img.naturalWidth || SIZE;
            const h = img.naturalHeight || SIZE;
            const side = Math.min(w, h);
            ctx.drawImage(img, Math.floor((w - side) / 2), Math.floor((h - side) / 2), side, side, 0, 0, SIZE, SIZE);
            const px = ctx.getImageData(0, 0, SIZE, SIZE);
            const d = px.data;
            for (let i = 0; i < d.length; i += 4) {
                const g = Math.round(d[i]! * 0.299 + d[i + 1]! * 0.587 + d[i + 2]! * 0.114);
                d[i] = d[i + 1] = d[i + 2] = g;
            }
            ctx.putImageData(px, 0, 0);
            // PNG like every achievement icon (ADR-0126): a JPEG turned a transparent badge's background black.
            const out = canvas.toDataURL("image/png");
            give(out.startsWith("data:image/png;base64,") ? out : undefined);
        } catch {
            give(); // a tainted canvas (no CORS): the colour picture stays
        }
    };
    img.onerror = () => give();
    img.src = steamIconCorsAddress(url);
}
