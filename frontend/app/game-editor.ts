// app/game-editor: the Game Data editor's use cases (features plan F1). The settings popup reaches this
// only through settings/context.ts. Every write goes to the backend (our own files); Steam is updated by
// the existing surfaces, which re-render from record.metadata / record.identity (never from here, D5).
import type { ShortcutId } from "../kernel/appid";
import { toShortcutId } from "../kernel/appid.ts";
import type { GameMetadata, Identity, Part, RecordStore, Route } from "../kernel/record";
import type { backend as Backend, IgdbCandidate, StoreCandidate, StoreMapping, VndbCandidate } from "../ports/backend";
import { applyDraft, type MetadataDraft } from "../domain/metadata-edit.ts";
import { asList } from "../kernel/lists.ts";

/** A game found by id, shown for the user to confirm before it is saved (ADR-0079). */
export interface LinkPreview {
    title: string;
    /** Platforms, year, developers: enough to tell versions apart. */
    details: string;
}

/** The confirmation line of a fetched record. */
export function previewOf(meta: GameMetadata): LinkPreview {
    const list = (v: unknown) => (Array.isArray(v) ? v.filter((x): x is string => typeof x === "string" && x !== "") : []);
    const year = typeof meta.release_date === "number" && meta.release_date > 0 ? String(new Date(meta.release_date * 1000).getUTCFullYear()) : undefined;
    const parts = [list(meta.platforms).slice(0, 2).join(", "), year, list(meta.developers).slice(0, 2).join(", ")].filter((x) => !!x);
    return { title: meta.matched_title || meta.title || "Untitled", details: parts.join(" · ") };
}

export interface EditorSnapshot {
    appid: number;
    title: string;
    /** What Game Info shows now; a bare { appid, title } while the game has no metadata yet. */
    metadata: GameMetadata;
    hasMetadata: boolean;
    /** A manual edit is stored (Revert is available). */
    custom: boolean;
    /** The IGDB, ScreenScraper, or VNDB entry the Game Info is linked to (ADR-0087; Revert unlinks it), or null. */
    linked: { source: "igdb" | "screenscraper" | "vndb"; id: number } | null;
    /** The manual or automatic Steam link, or null. */
    link: StoreMapping | null;
    /** Native appids the user chose "never suggest again" for. */
    rejected: number[];
    /** The stored copy was not read (yet): what is here is only what the session holds. */
    incomplete?: boolean;
}

export interface GameEditor {
    /** What the session already holds, at once: no backend call, no write. */
    peek(appid: number): EditorSnapshot;
    /** What is stored on this PC. Never a web source. `incomplete` when the backend did not answer. */
    load(appid: number): Promise<EditorSnapshot>;
    /** A game with no Game Info: asks its sources (network). The result lands in the record; call load() after. Never throws. */
    lookup(appid: number): Promise<void>;
    /** Validates, stores as a manual edit, updates the record. Throws Error(message) on an invalid draft. */
    save(appid: number, draft: MetadataDraft): Promise<void>;
    /** Drops the manual edit and re-resolves the game from its sources. */
    revert(appid: number): Promise<void>;
    search(term: string): Promise<{ candidates: StoreCandidate[]; error?: string }>;
    link(appid: number, steamAppid: number, name?: string): Promise<{ error?: string }>;
    /** reject = also remember the native app as "never suggest again". */
    unlink(appid: number, reject: boolean): Promise<{ error?: string }>;
    linkIgdb(appid: number, igdbId: number, title?: string): Promise<{ error?: string }>;
    /** The IGDB games a title finds, not saved. */
    searchIgdb(title: string): Promise<{ candidates: IgdbCandidate[]; error?: string }>;
    /** The IGDB game of an id, not saved. */
    previewIgdb(appid: number, igdbId: number): Promise<{ game?: LinkPreview; error?: string }>;
    linkScreenscraper(appid: number, ssId: number, title?: string): Promise<{ error?: string }>;
    /** The ScreenScraper game of an id, not saved. */
    previewScreenscraper(appid: number, ssId: number): Promise<{ game?: LinkPreview; error?: string }>;
    linkVndb(appid: number, vndbId: number, title?: string): Promise<{ error?: string }>;
    /** The VNDB visual novels a title finds, not saved. */
    searchVndb(title: string): Promise<{ candidates: VndbCandidate[]; error?: string }>;
    /** The VNDB visual novel of an id, not saved. */
    previewVndb(appid: number, vndbId: number): Promise<{ game?: LinkPreview; error?: string }>;
    /** Forgets what the plugin fetched or learned about one game; the session's copies go too. Throws on a backend error. */
    deleteMetadata(appid: number): Promise<void>;
}

export interface GameEditorDeps {
    backend: Pick<typeof Backend, "saveCustomMetadata" | "clearCustomMetadata" | "steamStoreSearchCandidates" | "steamStoreGetMapping" | "igdbLink" | "igdbSearch" | "screenscraperLink" | "vndbLink" | "vndbSearch" | "deleteGameMetadata" | "logEvent">;
    records: RecordStore;
    ensureBase(appid: ShortcutId): void;
    titleOf(appid: number): string | undefined;
    routeOf(appid: number): Route;
    metadata: { ensure(appid: ShortcutId, route: Route, identity: Part<Identity> | undefined, opts?: { noNetwork?: boolean; userAction?: boolean }): Promise<Part<GameMetadata>> };
    /** app/identity: a game whose page was not opened this session has no identity in its record yet. */
    identity: { ensure(appid: ShortcutId, route: Route): Promise<Part<Identity>> };
    /** app/media: refresh community content immediately after linking IGDB, ScreenScraper, or VNDB by hand. */
    media?: { ensure(appid: ShortcutId, route: Route, identity: Part<Identity> | undefined): Promise<unknown> };
    /** app/artwork: refresh artwork immediately after linking VNDB by hand. */
    artwork?: { invalidate(appid: ShortcutId): void; ensure(appid: ShortcutId, route: Route, identity: Part<Identity> | undefined): Promise<unknown> };
    /** app/steam-store.ts setSteamStoreMapping / clearSteamStore (they re-run identity, metadata and artwork). */
    steamStore: {
        setMapping(appid: number, steamAppid: number, name?: string): Promise<{ mapping?: unknown; error?: string }>;
        clear(appid: number, reject: boolean): Promise<{ error?: string }>;
    };
}

export function createGameEditor(deps: GameEditorDeps): GameEditor {
    function shortcut(appid: number): ShortcutId {
        const id = toShortcutId(appid);
        if (id === undefined) throw new Error(`Not a non-Steam shortcut: ${appid}`);
        return id;
    }

    /** The stored metadata of a shortcut, or a bare record to edit from scratch. */
    function currentOf(id: ShortcutId): { metadata: GameMetadata; hasMetadata: boolean } {
        const data = deps.records.get(id)?.metadata?.data;
        if (data) return { metadata: data, hasMetadata: true };
        return { metadata: { appid: id, title: deps.titleOf(id) ?? "" }, hasMetadata: false };
    }

    function snapshotOf(id: ShortcutId): EditorSnapshot {
        const { metadata, hasMetadata } = currentOf(id);
        return {
            appid: id,
            title: deps.titleOf(id) ?? metadata.title,
            metadata,
            hasMetadata,
            custom: metadata.custom_override === true,
            linked: metadata.linked ?? null,
            link: null,
            rejected: [],
        };
    }

    return {
        peek(appid) {
            return { ...snapshotOf(shortcut(appid)), incomplete: true };
        },

        async load(appid) {
            const id = shortcut(appid);
            deps.ensureBase(id);
            // Both are small disk reads the open page waits for: the view lane, and never the network (lookup() does that later).
            const mapping = await deps.backend.steamStoreGetMapping(id, { lane: "view" }).catch(() => null);
            let incomplete = mapping === null;
            // A game whose Game Info the backend holds but this session never read (confirmed a moment ago, or matched to Steam before it was
            // filled in on the spot, ADR-0100): read it now, so the form opens with its fields, not empty.
            if (!currentOf(id).hasMetadata) {
                try {
                    await deps.metadata.ensure(id, deps.routeOf(id), deps.records.get(id)?.identity, { noNetwork: true, userAction: true });
                } catch {
                    incomplete = true;
                }
            }
            return {
                ...snapshotOf(id),
                link: mapping?.mapping ?? null,
                rejected: asList<number>(mapping?.rejected), // K1: an empty list arrives as {}
                incomplete,
            };
        },

        async lookup(appid) {
            try {
                const id = shortcut(appid);
                if (currentOf(id).hasMetadata) return;
                const route = deps.routeOf(id);
                const identity = deps.records.get(id)?.identity ?? (route.bucket === "steam-store" ? await deps.identity.ensure(id, route) : undefined);
                await deps.metadata.ensure(id, route, identity, { userAction: true });
            } catch {
                /* the form stays as it is */
            }
        },

        async save(appid, draft) {
            const id = shortcut(appid);
            deps.ensureBase(id);
            const next = applyDraft(currentOf(id).metadata, draft); // throws on an invalid draft
            const res = await deps.backend.saveCustomMetadata(id, next);
            if (res.error || !res.part) throw new Error(res.error ?? "Could not save.");
            deps.records.update(id, { metadata: res.part });
        },

        async revert(appid) {
            const id = shortcut(appid);
            deps.ensureBase(id);
            const res = await deps.backend.clearCustomMetadata(id);
            if (res.error) throw new Error(res.error);
            // A Steam-routed game asks its identity first, as its page does: without one the backend answers from disk
            // only, and the reverted game would stay empty until its page opens (seen live 2026-10-22, ADR-0087).
            const route = deps.routeOf(id);
            const identity = deps.records.get(id)?.identity ?? (route.bucket === "steam-store" ? await deps.identity.ensure(id, route) : undefined);
            await deps.metadata.ensure(id, route, identity, { userAction: true });
        },

        async search(term) {
            // Sensor (0.7.3.2-debug): counts and the error text only, never the title typed.
            const log = (m: string) => deps.backend.logEvent?.("link-search", m);
            log(`search started: term length ${term.trim().length}`);
            try {
                const res = await deps.backend.steamStoreSearchCandidates(term);
                const n = Array.isArray(res?.candidates) ? res.candidates.length : -1;
                log(`search answered: ${n} candidate(s), error=${res?.error ? String(res.error).slice(0, 120) : "none"}`);
                return { candidates: Array.isArray(res?.candidates) ? res.candidates : [], error: res?.error };
            } catch (err) {
                log(`search threw: ${String(err).slice(0, 200)}`);
                return { candidates: [], error: "The search could not run. Try again." };
            }
        },

        async link(appid, steamAppid, name) {
            const id = shortcut(appid);
            deps.ensureBase(id);
            const res = await deps.steamStore.setMapping(id, steamAppid, name);
            return { error: res.error };
        },

        async unlink(appid, reject) {
            const id = shortcut(appid);
            deps.ensureBase(id);
            const res = await deps.steamStore.clear(id, reject);
            return { error: res.error };
        },

        async linkIgdb(appid, igdbId, title) {
            const id = shortcut(appid);
            deps.ensureBase(id);
            const res = await deps.backend.igdbLink(id, igdbId, title);
            if (res.error) return { error: res.error };
            if (res.metadata) {
                deps.records.update(id, { metadata: { status: "ok", data: res.metadata, source: "igdb" } });
                if (deps.media) {
                    void deps.media.ensure(id, deps.routeOf(id), deps.records.get(id)?.identity).catch(() => undefined);
                }
            }
            return {};
        },

        async searchIgdb(title) {
            const res = await deps.backend.igdbSearch(title);
            return { candidates: asList<IgdbCandidate>(res.candidates), error: res.error };
        },

        async previewIgdb(appid, igdbId) {
            const id = shortcut(appid);
            const res = await deps.backend.igdbLink(id, igdbId, deps.titleOf(id), true);
            if (res.error || !res.metadata) return { error: res.error ?? "No IGDB game has this id." };
            return { game: previewOf(res.metadata) };
        },

        async previewScreenscraper(appid, ssId) {
            const id = shortcut(appid);
            const res = await deps.backend.screenscraperLink(id, ssId, deps.titleOf(id), true);
            if (res.error || !res.metadata) return { error: res.error ?? "No ScreenScraper game has this id." };
            return { game: previewOf(res.metadata) };
        },

        async linkVndb(appid, vndbId, title) {
            const id = shortcut(appid);
            deps.ensureBase(id);
            const res = await deps.backend.vndbLink(id, vndbId, title ?? deps.titleOf(id));
            if (res.error) return { error: res.error };
            if (res.metadata) {
                deps.records.update(id, { metadata: { status: "ok", data: res.metadata, source: "vndb" } });
                const route = deps.routeOf(id);
                const identityPart = deps.records.get(id)?.identity;
                if (deps.media) {
                    void deps.media.ensure(id, route, identityPart).catch(() => undefined);
                }
                if (deps.artwork) {
                    deps.artwork.invalidate(id);
                    void deps.artwork.ensure(id, route, identityPart).catch(() => undefined);
                }
            }
            return {};
        },

        async searchVndb(title) {
            const res = await deps.backend.vndbSearch(title);
            return { candidates: asList<VndbCandidate>(res.candidates), error: res.error };
        },

        async previewVndb(appid, vndbId) {
            const id = shortcut(appid);
            const res = await deps.backend.vndbLink(id, vndbId, deps.titleOf(id), true);
            if (res.error || !res.metadata) return { error: res.error ?? "No VNDB entry has this id." };
            return { game: previewOf(res.metadata) };
        },

        async linkScreenscraper(appid, ssId, title) {
            const id = shortcut(appid);
            deps.ensureBase(id);
            const res = await deps.backend.screenscraperLink(id, ssId, title ?? deps.titleOf(id));
            if (res.error) return { error: res.error };
            if (res.metadata) {
                deps.records.update(id, { metadata: { status: "ok", data: res.metadata, source: "screenscraper" } });
                if (deps.media) {
                    void deps.media.ensure(id, deps.routeOf(id), deps.records.get(id)?.identity).catch(() => undefined);
                }
            }
            return {};
        },

        async deleteMetadata(appid) {
            const id = shortcut(appid);
            deps.ensureBase(id);
            const res = await deps.backend.deleteGameMetadata(id);
            if (res.error) throw new Error(res.error);
            // The backend forgot the stored copy: the session's parts go too, so the form, the counts and the setup list agree at once.
            deps.records.update(id, { metadata: undefined, achievements: undefined, media: undefined, identity: undefined, provided: undefined });
        },
    };
}
