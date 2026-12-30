// app/artwork: decides which art a shortcut gets and puts the plan in its record; the artwork
// surface only executes it (migration plan M5c, D4). One EnsureFresh(["artwork"]) per shortcut per
// session; the pure plan comes from domain/art-plan. M10: this also fetches the slot bytes (into the
// kernel image bin), stores the icon file through the backend before the plan reaches the record,
// and records what the surface reports it wrote (`artwork.applied`); no surface does I/O.
import { logger } from "../logger.ts";
import type { ShortcutId } from "../kernel/appid";
import type { EventBus, Events } from "../kernel/events";
import type { ImageBin } from "../kernel/image-bin";
import { SLOT_KEYS } from "../kernel/image-bin.ts";
import type { ArtworkPlan, ArtworkUrls, Identity, Part, RecordStore, Route } from "../kernel/record";
import type { backend as Backend } from "../ports/backend";
import { assetUrlsFromItem } from "../domain/store-item.ts";
import { buildPlan, recordedSlots, type RawArtwork } from "../domain/art-plan.ts";
import { createSessionMemo } from "./session-memo.ts";

export interface ArtworkDeps {
    backend: Pick<typeof Backend, "ensureFresh" | "logEvent" | "steamStoreSgdbIcon" | "steamStoreSaveIcon" | "steamStoreRecordArtwork" | "steamStoreRecordIcon">;
    records: RecordStore;
    bus: Pick<EventBus, "on">;
    /** Where the fetched slot bytes wait for the artwork surface (kernel/image-bin). */
    images: ImageBin;
    /** Creates the base record if the appid has none yet (app/records.ts ensureBase). */
    ensureBase(appid: ShortcutId): void;
    titleOf(appid: number): string | undefined;
    /** The mapped native's StoreItemCache item (sensors/store-item), for its hashed art URLs. */
    storeItemFor(steamAppid: number): Promise<any | null>;
    /** The image bytes (ports/image); `forcePng` for the logo. */
    fetchImage(url: string, forcePng?: boolean): Promise<{ base64: string; ext: string } | null>;
    /** The backend fetches a picture a store pushed for the shortcut, when the page's own fetch of it failed. */
    fetchProvided?(appid: number, which: { url?: string; slot?: string }): Promise<{ base64: string; ext: string } | null>;
    /** Why the last fetch failed (ports/image), for the warning. */
    imageFailure?(): string;
    /** services.steamgriddbEnabled and the routing rules for "steamgriddb". */
    allowSgdb(appid: ShortcutId): boolean;
    /** services.vndbEnabled and the routing rules for "vndb". */
    allowVndb?(appid: ShortcutId): boolean;
    now(): number;
}

export interface ArtworkResolver {
    /** Subscribe to `artwork.applied`: record what the surface wrote, undo it when the backend refuses. */
    install(): void;
    ensure(appid: ShortcutId, route: Route, identity: Part<Identity> | undefined, opts?: { lane?: "background" | "normal" }): Promise<Part<ArtworkPlan>>;
    /** Drop this session's memory so the next ensure asks the backend again. */
    invalidate(appid: ShortcutId): void;
    /**
     * Ask the surface to clear these slots (Clear / re-map), and to put the library icon back
     * when `iconRestore` is given (icon plan); the backend already forgot them.
     */
    clearSlots(appid: ShortcutId, slots: number[], iconRestore?: string): void;
}

export function createArtwork(deps: ArtworkDeps): ArtworkResolver {
    /** One lookup per appid per session (app/session-memo.ts); only ok and unsupported are final. */
    const memo = createSessionMemo<ArtworkPlan>();

    /** The bytes of every slot the plan writes, into the bin (a slot that fails is left out: the surface reports it failed). */
    async function fetchSlots(appid: ShortcutId, plan: ArtworkPlan): Promise<void> {
        deps.images.discard(appid);
        await Promise.all(
            plan.write.map(async (slot) => {
                const key = SLOT_KEYS[slot];
                const url = key ? plan.urls[key as keyof ArtworkUrls] : undefined;
                if (!key || !url) return;
                const image = (await deps.fetchImage(url, slot === 2).catch(() => null)) ?? (await deps.fetchProvided?.(appid, { slot: key }).catch(() => null)) ?? null;
                if (image) deps.images.put(appid, key, image);
                // A logo is optional: many Steam apps (a store page with no logo asset, e.g. an unreleased game) have none,
                // so its 404 is an answer, not a fault. Any other slot missing is still a warning.
                else if (slot === 2) logger.info(`Artwork ${appid}: no logo on the source (the other slots are unaffected)`);
                else logger.warn(`Artwork ${appid}: ${key} image not fetched (${deps.imageFailure?.() || "no reason"})`);
            }),
        );
    }

    /** Store the icon file through the backend (refused unless still eligible); the plan gets its path. The 32 px
     *  `fallback` is fetched when the 184 px `url` is not served (a 404 on Steam's CDN for some apps). */
    async function storeIcon(appid: ShortcutId, first: string, plan: ArtworkPlan, fallback?: string): Promise<ArtworkPlan["icon"]> {
        let url = first;
        let from = "steam";
        let image = url ? await deps.fetchImage(url).catch(() => null) : null;
        if (!image) {
            // the store's own icon an extension pushed (Xbox: 256 px), better than Steam's 32 px small one and than the exe's
            image = (await deps.fetchProvided?.(appid, { slot: "icon" }).catch(() => null)) ?? null;
            if (image) from = "store";
        }
        if (!image && fallback) {
            url = fallback;
            image = await deps.fetchImage(url).catch(() => null);
            from = "steam-small";
        }
        let source: "steam-cdn" | "steamgriddb" = plan.source === "steamgriddb" ? "steamgriddb" : "steam-cdn";
        if (!image && deps.backend.steamStoreSgdbIcon) {
            const sg = await deps.backend.steamStoreSgdbIcon(appid, deps.titleOf(appid) ?? "").catch(() => undefined);
            if (sg?.url) {
                url = sg.url;
                image = await deps.fetchImage(url).catch(() => null);
                if (image) {
                    from = "steamgriddb";
                    source = "steamgriddb";
                }
            }
            if (!image) deps.backend.logEvent?.("icons", `no SteamGridDB icon: ${sg?.url ? "not fetched" : sg?.why ?? sg?.error ?? "no answer"}`);
        }
        if (!image) {
            logger.warn(`Artwork ${appid}: library icon not fetched (Steam, the store's own and SteamGridDB all gave none)`);
            return undefined;
        }
        const saved = await deps.backend.steamStoreSaveIcon(appid, url, source, plan.steamAppid, image.base64).catch(() => null);
        if (!saved?.path || saved.error) {
            logger.warn(`Artwork ${appid}: library icon not stored (from ${from}): ${saved?.error ?? "no response"}`);
            return undefined;
        }
        logger.info(`Artwork ${appid}: library icon set from ${from}`);
        deps.backend.logEvent?.("icons", `library icon set from ${from}`);
        return { path: saved.path, previous: saved.previous ?? "" };
    }

    async function resolve(appid: ShortcutId, route: Route, identity: Part<Identity> | undefined, opts?: { lane?: "background" | "normal" }): Promise<Part<ArtworkPlan>> {
        // A "none" route fetches nothing from the web (ADR-0035), but art an extension pushed is fetched by the frontend: it goes on.
        if (route.bucket === "none" && deps.records.get(appid)?.provided?.status !== "ok") {
            const part: Part<ArtworkPlan> = { status: "unsupported" };
            deps.records.update(appid, { artwork: part });
            return part;
        }
        // steam-store: wait until identity is known (the backend would say pending too).
        const pushed = deps.records.get(appid)?.provided?.status === "ok";
        if (route.bucket === "steam-store" && !pushed && (!identity || identity.status === "pending" || identity.status === "error")) {
            return { status: "pending" };
        }

        const native = identity?.data?.native?.appid;
        let artUrls: ArtworkUrls | undefined;
        if (native !== undefined) {
            const item = await deps.storeItemFor(native);
            if (item) artUrls = assetUrlsFromItem(item);
        }

        let res: { error?: string; parts?: Record<string, unknown> };
        try {
            res = await deps.backend.ensureFresh(appid, ["artwork"], {
                title: deps.titleOf(appid) ?? "",
                route,
                identity,
                artUrls,
                allowSgdb: deps.allowSgdb(appid),
                allowVndb: deps.allowVndb?.(appid) ?? false,
            }, opts);
        } catch (err) {
            res = { error: String((err as Error)?.message ?? err) };
        }
        const raw = res.error ? undefined : (res.parts?.artwork as Part<RawArtwork> | undefined);

        let part: Part<ArtworkPlan>;
        if (raw?.status === "ok" && raw.data) {
            const { plan, iconUrl, iconFallback } = buildPlan(raw.data, deps.now());
            // The bytes and the icon file exist before the plan reaches the record (and the surface).
            await fetchSlots(appid, plan);
            // eligible with no Steam icon address (or a bad one): the store's own icon, then SteamGridDB's, are still tried
            if (iconUrl || raw.data.iconEligible === true) {
                const icon = await storeIcon(appid, iconUrl ?? "", plan, iconFallback);
                if (icon) plan.icon = icon;
            }
            part = { status: "ok", source: raw.source, checkedAt: raw.checkedAt, data: plan };
        } else if (raw) {
            const { data: _drop, ...rest } = raw;
            part = rest as Part<ArtworkPlan>;
        } else {
            part = { status: "error", message: res.error ?? "no artwork part" };
        }
        logger.info(`Artwork ${appid}: ${part.status} ${part.data ? `${part.data.source} write=[${part.data.write}]` : "-"}`);
        deps.records.update(appid, { artwork: part });
        return part;
    }

    function clearSlots(appid: ShortcutId, slots: number[], iconRestore?: string): void {
        if (slots.length === 0 && iconRestore === undefined) return;
        deps.ensureBase(appid);
        const plan: ArtworkPlan = { source: "cleared", urls: {}, write: [], clear: slots, tried: [], kept: [], at: deps.now() };
        if (iconRestore !== undefined) plan.icon = { restore: iconRestore };
        deps.records.update(appid, { artwork: { status: "ok", data: plan } });
    }

    /** Tell the backend what was written (steam_store.json); `{ error }` = the match changed meanwhile: undo (P4 H5). */
    async function record(e: Events["artwork.applied"]): Promise<void> {
        if (e.attempted.length > 0) {
            const { slots, failed } = recordedSlots(e.source, e.kept, e.attempted, e.written);
            const res = await deps.backend
                .steamStoreRecordArtwork(e.appid, e.steamAppid, slots, failed, e.source === "steamgriddb" ? { source: "steamgriddb", tried: e.tried } : undefined)
                .catch((err) => {
                    logger.warn(`Artwork ${e.appid}: could not record the written slots`, err);
                    return undefined;
                });
            if (res?.error) {
                clearSlots(e.appid, e.written, e.icon?.previous);
                return;
            }
        }
        if (e.icon) {
            const res = await deps.backend
                .steamStoreRecordIcon(e.appid, { path: e.icon.path, previous: e.icon.previous, source: e.source, steamAppid: e.steamAppid })
                .catch(() => undefined);
            if (res?.error) clearSlots(e.appid, [], e.icon.previous);
        }
    }

    return {
        install() {
            deps.bus.on("artwork.applied", (e) => void record(e));
        },
        async ensure(appid, route, identity, opts) {
            return memo.run(appid, () => resolve(appid, route, identity, opts), () => deps.records.get(appid)?.artwork);
        },
        invalidate(appid) {
            memo.forget(appid);
        },
        clearSlots,
    };
}
