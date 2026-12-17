// The only way settings panels reach the app (migration plan M8b, § 7.0 D3): `index.tsx` calls
// setPanelContext() at the top of init(); panels read it with usePanelContext(). Structural types only,
// never an import of app/, surfaces/ or features/. Backend calls go through ports/backend.ts.
import type { AutoRoutingProfile, ServiceTarget } from '../domain/routing/policy';
import type { MetadataDraft } from '../domain/metadata-edit';
import type { GameMetadata, PlaytimeEntry, SyncProgress } from '../kernel/record';
import type { IgdbCandidate, SetupAnswer, SetupGame, SetupPlatform, StoreCandidate, StoreMapping, VndbCandidate } from '../ports/backend';
import type { ReactElement } from 'react';

/** Structural copy of app/game-editor.ts LinkPreview (settings never import app/). */
export interface LinkPreview {
    title: string;
    details: string;
}

/** Structural copy of app/game-editor.ts EditorSnapshot (settings never import app/; index.tsx checks the match). */
export interface EditorSnapshot {
    appid: number;
    title: string;
    metadata: GameMetadata;
    hasMetadata: boolean;
    custom: boolean;
    linked: { source: 'igdb' | 'screenscraper' | 'vndb'; id: number } | null;
    link: StoreMapping | null;
    rejected: number[];
    incomplete?: boolean;
}

export interface PanelContext {
    /** Track Playtime (app/playtime): a game's tracked total and setting it by hand. Absent on an older composition root. */
    playtime?: {
        enabled(): boolean;
        /** steam-non-steam-playtimes is loaded (Track Playtime's "Automatic" then leaves the job to it). */
        otherLoaded?(): boolean;
        /** Seed the game from Steam's own count when we track nothing for it yet (app/playtime adopt). */
        adopt?(appid: number): Promise<PlaytimeEntry | undefined>;
        of(appid: number): PlaytimeEntry | undefined;
        set(appid: number, minutes: number): Promise<PlaytimeEntry | undefined>;
    };
    routing: {
        listCollections(): { id: string; name: string; dynamic: boolean; shortcutCount: number }[];
        listShortcuts(): { appid: number; name: string }[];
        membersOf(id: string): ReadonlySet<number> | undefined;
        shortcutName(appid: number): string;
        getAutoRoutingProfile(appid: number): AutoRoutingProfile | undefined;
        /** Do the routing rules and Auto Mode allow `service` for this shortcut? (app/routing) */
        serviceAllowed(service: ServiceTarget, appid: number): boolean;
        /** Re-read the auto-routing profiles from the backend (the audit does this before each render). */
        reloadProfiles(): Promise<void>;
    };
    ingest: {
        progress(): SyncProgress;
        onProgress(fn: (p: SyncProgress) => void): () => void;
        trigger(delayMs?: number, reason?: string): void;
        start(opts?: { forceAll?: boolean; onlyAppids?: number[]; reason?: string }): Promise<void>;
        markStale(reason: string): void;
        staleCount(): number;
        onStaleChange(fn: (count: number) => void): () => void;
        resetStale(): void;
    };
    records: {
        achievementsOf(appid: number): { nAchieved: number; nTotal: number } | undefined;
        refreshAchievements?(appid: number): Promise<void>;
        /** Drops what the session holds about one game, or about every game (Delete metadata): Game Info, achievements, media, Steam match. */
        forget?(appid?: number): void;
    };
    controller: {
        load(): Promise<void>;
        inferredFor(appid: number): boolean | undefined;
        /** Re-derive a game's badges after its controller override changed. */
        refresh(appid: number): void;
    };
    /** Opens a dialog in its own window, as big as the screen (steam/modal.ts; ADR-0076): the settings window is narrow. */
    /** `from`: the window the user clicked in (its screen sizes the popup, and the popup opens over it). `scale`: the share
     *  of the screen it takes (the Library Setup window: 0.6, plan Q4); the whole screen when left out. */
    dialog: { open(element: ReactElement, title: string, onClose?: () => void, from?: Window, scale?: number | { width?: number; height?: number }): void };
    /** Library Setup (ADR-0086): structural copy of app/library-setup.ts (settings never import app/). */
    setup: {
        isDone(): Promise<boolean | undefined>;
        isOnboarded(): Promise<boolean | undefined>;
        state(): Promise<{ done: boolean; onboarded: boolean; upgrade: boolean } | undefined>;
        startOver(options: { zero: boolean; keepCredentials: boolean; keepSettings: boolean; keepMetadata: boolean }): Promise<void>;
        skipUpgrade(): Promise<void>;
        forgetConsent(): void;
        finish(info: { skipped: boolean; step?: number; pending?: number }): Promise<void>;
        scan(): Promise<{ games: SetupGame[]; platforms: SetupPlatform[]; error?: string }>;
        detect(appid: number, platform?: string): Promise<SetupGame>;
        detectAll(
            appids: number[],
            onProgress?: (done: number, total: number, name?: string) => void,
            onChunk?: (rows: SetupGame[]) => void,
        ): Promise<SetupGame[]>;
        validate(appid: number, answer: SetupAnswer): Promise<SetupGame & { fetchError?: string }>;
        /** Confirm every proposed game at once; the confirmed games are then fetched. */
        validateAll(
            appids: number[],
            onProgress?: (done: number, total: number, phase?: "confirming" | "fetching", name?: string) => void,
        ): Promise<{ confirmed: number[]; skipped: number; failed: Record<string, string>; fetchError?: string }>;
    };
    editor: {
        /** What the session holds, at once (no backend call). */
        peek(appid: number): EditorSnapshot;
        /** What is stored on this PC, never a web source. */
        load(appid: number): Promise<EditorSnapshot>;
        /** A game with no Game Info: asks its sources, in the background. Never throws. */
        lookup(appid: number): Promise<void>;
        save(appid: number, draft: MetadataDraft): Promise<void>;
        revert(appid: number): Promise<void>;
        search(term: string): Promise<{ candidates: StoreCandidate[]; error?: string }>;
        link(appid: number, steamAppid: number, name?: string): Promise<{ error?: string }>;
        unlink(appid: number, reject: boolean): Promise<{ error?: string }>;
        linkIgdb(appid: number, igdbId: number, title?: string): Promise<{ error?: string }>;
        searchIgdb(title: string): Promise<{ candidates: IgdbCandidate[]; error?: string }>;
        previewIgdb(appid: number, igdbId: number): Promise<{ game?: LinkPreview; error?: string }>;
        linkScreenscraper(appid: number, ssId: number, title?: string): Promise<{ error?: string }>;
        previewScreenscraper(appid: number, ssId: number): Promise<{ game?: LinkPreview; error?: string }>;
        linkVndb(appid: number, vndbId: number, title?: string): Promise<{ error?: string }>;
        searchVndb(title: string): Promise<{ candidates: VndbCandidate[]; error?: string }>;
        previewVndb(appid: number, vndbId: number): Promise<{ game?: LinkPreview; error?: string }>;
        /** Forgets what the plugin fetched or learned about one game; the session's copies go too. */
        deleteMetadata(appid: number): Promise<void>;
    };
    /** Adding an account (app/service-check checkAccount): save, check, give up after 60 s. */
    accounts: {
        check(service: AccountService, label: string, credentials: Record<string, string>): Promise<AccountCheck>;
    };
}

export type AccountService = 'igdb' | 'screenscraper' | 'steamgriddb' | 'retroachievements' | 'vndb';

/** Structural copy of app/service-check.ts CheckResult. `failure`: refused (Retry will not help), or timeout, busy, offline, server, error. */
export interface AccountCheck {
    ok: boolean;
    message: string;
    failure?: 'refused' | 'timeout' | 'busy' | 'offline' | 'server' | 'error';
}

const EMPTY_PROGRESS: SyncProgress = { isSyncing: false, total: 0, current: 0, currentGame: '', phase: 'idle', failed: 0 };

/** Inert until index.tsx wires the real one, so a panel opened early renders empty instead of throwing. */
const INERT: PanelContext = {
    routing: {
        listCollections: () => [],
        listShortcuts: () => [],
        membersOf: () => undefined,
        shortcutName: (appid) => String(appid),
        getAutoRoutingProfile: () => undefined,
        serviceAllowed: () => true,
        reloadProfiles: async () => {},
    },
    ingest: {
        progress: () => EMPTY_PROGRESS,
        onProgress: () => () => {},
        trigger: () => {},
        start: async () => {},
        markStale: () => {},
        staleCount: () => 0,
        onStaleChange: () => () => {},
        resetStale: () => {},
    },
    records: { achievementsOf: () => undefined },
    controller: { load: async () => {}, inferredFor: () => undefined, refresh: () => {} },
    dialog: { open: () => {} },
    setup: {
        isDone: async () => undefined,
        isOnboarded: async () => undefined,
        state: async () => undefined,
        startOver: async () => {},
        skipUpgrade: async () => {},
        forgetConsent: () => {},
        finish: async () => {},
        scan: async () => ({ games: [], platforms: [], error: 'not ready' }),
        detect: async (appid) => ({ appid, name: String(appid), error: 'not ready' }),
        detectAll: async () => [],
        validate: async (appid) => ({ appid, name: String(appid), error: 'not ready' }),
        validateAll: async () => ({ confirmed: [], skipped: 0, failed: {} }),
    },
    editor: {
        peek: (appid) => ({ appid, title: String(appid), metadata: { appid, title: String(appid) }, hasMetadata: false, custom: false, linked: null, link: null, rejected: [], incomplete: true }),
        lookup: async () => {},
        load: async (appid) => ({ appid, title: String(appid), metadata: { appid, title: String(appid) }, hasMetadata: false, custom: false, linked: null, link: null, rejected: [] }),
        save: async () => {},
        revert: async () => {},
        search: async () => ({ candidates: [] }),
        link: async () => ({ error: 'not ready' }),
        unlink: async () => ({ error: 'not ready' }),
        linkIgdb: async () => ({ error: 'not ready' }),
        linkScreenscraper: async () => ({ error: 'not ready' }),
        searchIgdb: async () => ({ candidates: [], error: 'not ready' }),
        previewIgdb: async () => ({ error: 'not ready' }),
        previewScreenscraper: async () => ({ error: 'not ready' }),
        linkVndb: async () => ({ error: 'not ready' }),
        searchVndb: async () => ({ candidates: [], error: 'not ready' }),
        previewVndb: async () => ({ error: 'not ready' }),
        deleteMetadata: async () => {},
    },
    accounts: { check: async () => ({ ok: false, failure: 'error', message: 'Not ready yet, try again.' }) },
};

let context: PanelContext = INERT;

export function setPanelContext(ctx: PanelContext): void {
    context = ctx;
}

export function usePanelContext(): PanelContext {
    return context;
}
