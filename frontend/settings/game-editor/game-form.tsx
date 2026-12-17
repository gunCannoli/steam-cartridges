// One game's editing view, shared by the Game Data editor window (modal.tsx, the chosen game on the right) and a game's
// Properties > Cartridge page (CartridgeBody, surfaces/properties; ADR-0080): the header card (what is missing, Fetch now,
// Ignore issues), the details form, controller support, players, the game data source and achievements cards.
// Reads the app only through usePanelContext(); nothing here writes to Steam.
import { useEffect, useRef, useState } from "react";
import { Field } from "@steambrew/client";
import { setSetting, useSetting } from "../settings";
import { ActionRow, BLOCK_GAP, Blocks, ButtonRow, Card, ItemRow } from "../components";
import { usePanelContext, type EditorSnapshot } from "../context";
import { diff, draftOf, rebaseDraft, validate, type MetadataDraft } from "../../domain/metadata-edit";
import { ISSUE_LABELS } from "../../domain/game-issues";
import { ControllerCard, DetailsCard, PlayersCard } from "./metadata-form";
import { SourceCard } from "./source-card";
import { AchievementsCard } from "./achievements-card";
import { PlaytimeCard } from "./playtime-card";
import { useLibraryIssues, type LibraryIssues } from "./library-issues";
import { tint, type RunAction } from "./styles";
import { Missing } from "./missing";
import { hasGameSource } from "../../domain/game-source";
import { backend as storeBackend } from "../../third-party/backend";
import { backend } from "../../ports/backend";
import type { StoreLink } from "./game-form-state";

/** How long the page may wait for the stored data before it shows what the session holds (the read takes a few ms when the backend is free). */
const OPEN_GRACE_MS = 500;
/** A stored read that failed or timed out is tried again while the page is open, waiting twice as long each time. */
const RETRY_FIRST_MS = 10_000;
const RETRY_MAX_MS = 120_000;

/** The game `appid`: loads its snapshot, edits a draft, runs every action. Mount it with `key={appid}` to switch game. */
export function GameForm({ appid, library, single = false, onUpdated }: { appid: number; library: LibraryIssues; single?: boolean; onUpdated?: () => void }) {
    const ctx = usePanelContext();
    const editor = ctx.editor;
    const [ignoredMap] = useSetting("ignoredIssues");
    // The page never waits for the backend's queue or the network to open: it starts from what the session holds, the stored copy
    // replaces it when it is read, and a web lookup comes last, in the background (2026-12-16: a stuck queue left it loading for ever).
    const [snapshot, setSnapshot] = useState<EditorSnapshot | undefined>(() => {
        try {
            return editor.peek(appid);
        } catch {
            return undefined; // load() says why
        }
    });
    const [draft, setDraft] = useState<MetadataDraft | undefined>(() => snapshot && draftOf(snapshot.metadata));
    const base = useRef(draft);
    const [graceOver, setGraceOver] = useState(false);
    const [lookingUp, setLookingUp] = useState(false);
    /** Bumped when the read after an action did not get everything: the opening reads (with their retries) start again. */
    const [readAgain, setReadAgain] = useState(0);
    /** The form was shown before the stored data came: its cards keep their order, so nothing moves under the mouse. */
    const openedEarly = useRef(false);
    const [busy, setBusy] = useState(false);
    const [message, setMessage] = useState<{ text: string; error: boolean; progress?: boolean; from?: string } | undefined>();
    const loadId = useRef(0);
    const [storeLink, setStoreLink] = useState<StoreLink | undefined>(undefined);
    const [storeLinkRead, setStoreLinkRead] = useState(false);

    /** Reads the stored data (this PC only) into the form; true when all of it was read. `keepEdits`: what the user typed
     *  meanwhile stays; without it (after an action) the form shows exactly what was stored. */
    async function load(id: number, keepEdits = false): Promise<{ read: boolean; hasMetadata: boolean }> {
        const mine = ++loadId.current;
        // The store game linked to the shortcut: the source card shows it, and the page orders its cards by whether a source exists.
        const link = storeBackend.storeShortcutLink(id).then(
            (r) => {
                if (mine !== loadId.current) return true;
                setStoreLink(r?.link && typeof r.link.kind === "string" ? r.link : undefined);
                setStoreLinkRead(true);
                return true;
            },
            () => false,
        );
        const snap = await editor.load(id);
        const linkRead = await link;
        const result = { read: !snap.incomplete && linkRead, hasMetadata: snap.hasMetadata };
        if (mine !== loadId.current) return result; // another load started meanwhile
        const next = draftOf(snap.metadata);
        const from = base.current;
        base.current = next;
        setSnapshot(snap);
        setDraft((d) => (keepEdits && d && from ? rebaseDraft(from, d, next) : next));
        return result;
    }

    useEffect(() => {
        let live = true;
        let timer: ReturnType<typeof setTimeout> | undefined;
        const openedAt = Date.now();
        const grace = setTimeout(() => setGraceOver(true), OPEN_GRACE_MS);
        const attempt = async (n: number, wait: number): Promise<void> => {
            const { read, hasMetadata } = await load(appid, true);
            if (!live) return;
            if (!read) {
                timer = setTimeout(() => void attempt(n + 1, Math.min(wait * 2, RETRY_MAX_MS)).catch(() => undefined), wait);
                return;
            }
            const ms = Date.now() - openedAt;
            if (ms > 2000) backend.logEvent("properties", `game ${appid}: stored data read ${ms} ms after its page opened (attempts=${n}); shown from the session until then`);
            if (hasMetadata) return;
            setLookingUp(true);
            await editor.lookup(appid);
            if (!live) return;
            await load(appid, true);
            if (!live) return;
            setLookingUp(false);
            void library.refresh();
        };
        void attempt(1, RETRY_FIRST_MS).catch((e) => {
            if (!live) return;
            setLookingUp(false);
            setMessage({ text: String(e?.message ?? e), error: true });
        });
        return () => {
            live = false;
            clearTimeout(grace);
            clearTimeout(timer);
        };
        // eslint-disable-next-line react-hooks/exhaustive-deps
    }, [appid, readAgain]);

    /** After an action or a popup (ADR-0122): the achievements are asked again (network) behind the form, which stays usable. */
    const refreshBehind = (id: number, delayMs = 0) => {
        void (async () => {
            await Promise.resolve(ctx.records.refreshAchievements?.(id)).catch(() => undefined);
            if (delayMs > 0) await new Promise((r) => setTimeout(r, delayMs));
            await library.refresh();
            onUpdated?.();
        })().catch(() => undefined);
    };

    const loadStored = async (id: number) => {
        if (!(await load(id)).read) setReadAgain((n) => n + 1);
    };

    const refreshAfterLink = () => {
        void loadStored(appid).catch((e) => setMessage({ text: String(e?.message ?? e), error: true }));
        refreshBehind(appid);
    };

    /** Runs one action: `progress` (with Steam's spinner) in the card `from` while it runs, then `done` or the error
     *  there; then reloads the game and the issues so the form shows what was stored. If `delayUpdate` is set (e.g. manual
     *  linking), delays library refresh and parent update by 5 s so the user can see confirmation. */
    const run: RunAction = (work, done, progress, from) => {
        const id = appid;
        setBusy(true);
        setMessage({ text: progress ?? "Working...", error: false, progress: true, from });
        work()
            .then(async (res) => {
                if (res && res.error) {
                    setMessage({ text: res.error, error: true, from });
                    return;
                }
                const msgText = (res as { message?: string } | undefined)?.message ?? done;
                setMessage({ text: msgText, error: false, from });
                await loadStored(id);
                refreshBehind(id, (res as { delayUpdate?: boolean } | undefined)?.delayUpdate ? 5000 : 0);
            })
            .catch((e) => setMessage({ text: String(e?.message ?? e), error: true, from }))
            .finally(() => setBusy(false));
    };

    /** The status row of card `from` (the game's card when an action names none). */
    const statusFor = (from?: string): string | undefined =>
        message && message.from === from ? (message.error || message.progress ? message.text : `✓ ${message.text}`) : undefined;

    const setIgnored = (id: number, on: boolean) => {
        const next = { ...ignoredMap };
        if (on) next[String(id)] = true;
        else delete next[String(id)];
        void setSetting("ignoredIssues", next);
        setMessage({ text: on ? "Issues ignored: the game left the list." : "Issues shown again.", error: false });
    };

    const errors = draft ? validate(draft) : [];
    const dirty = snapshot && draft ? diff(snapshot.metadata, draft).length > 0 : false;
    const issues = library.issuesOf(appid);
    const missing = new Set(issues);
    const ignored = library.ignored(appid);
    const waiting = library.waiting(appid);

    const summary = ignored
        ? "Issues ignored: this game is not in the issues list."
        : waiting
          ? "Not looked up yet: the background sync has not reached it."
          : issues.length > 0
            ? `Missing: ${issues.map((k) => ISSUE_LABELS[k]).join(", ")}.`
            : "Nothing missing.";

    /** One column of cards, BLOCK_GAP apart (guardrail 18.4): each card is its own child of Blocks (a fragment would be one
     *  block, its cards touching). */
    const column = (cards: React.ReactNode[]) => (
        <div style={{ minWidth: 0 }}>
            <Blocks>{cards}</Blocks>
        </div>
    );
    const name = snapshot?.title ?? library.games.find((g) => g.appid === appid)?.name ?? String(appid);

    // Everything stored was read. Before that the form may be open, but nothing is called missing and an empty form is not saved
    // over Game Info that was not read yet.
    const read = !!snapshot && !snapshot.incomplete && storeLinkRead;
    if (!snapshot || (!read && !graceOver)) {
        return (
            <div style={{ maxWidth: 1600, margin: "0 auto" }}>
                <Card>
                    <ActionRow message={message?.error ? message.text : `Loading ${name}...`} />
                </Card>
            </div>
        );
    }

    if (!read) openedEarly.current = true;
    const unread = snapshot.incomplete === true && !snapshot.hasMetadata;

    return (
        <div style={{ maxWidth: 1600, margin: "0 auto" }}>
            <Blocks>
                {!read && (
                    <Card>
                        <ItemRow>
                            <Field
                                label="Some saved data has not been read yet"
                                description="Steam Cartridges is busy with other work. This page fills in by itself when it is done."
                                bottomSeparator="none"
                            />
                        </ItemRow>
                    </Card>
                )}
                {!single && (
                    <Card style={tint(issues.length > 0)}>
                        <Missing on={issues.length > 0}>
                            <ItemRow>
                                <Field label={<span style={{ fontSize: 18 }}>{name}</span>} description={summary} bottomSeparator="none" />
                            </ItemRow>
                        </Missing>
                        <ButtonRow
                            label="Fetch now"
                            description="Looks the game up again in every source"
                            buttonLabel="Fetch now"
                            disabled={busy}
                            onClick={() => run(() => ctx.ingest.start({ forceAll: true, onlyAppids: [appid], reason: "fetch-now" }), "Looked up again.", "Looking the game up in every source...")}
                        />
                        <ButtonRow
                            label={ignored ? "Stop ignoring" : "Ignore issues"}
                            description={ignored ? "Puts the game back in the issues list" : "Takes the game off the issues list; nothing else changes"}
                            buttonLabel={ignored ? "Stop ignoring" : "Ignore"}
                            disabled={busy || (!ignored && issues.length === 0)}
                            onClick={() => setIgnored(appid, !ignored)}
                        />
                        {statusFor(undefined) && <ActionRow message={statusFor(undefined)} />}
                    </Card>
                )}
                {draft && (() => {
                    const detailsCard = (
                        <DetailsCard
                            key="details"
                            draft={draft}
                            onChange={setDraft}
                            errors={errors}
                            dirty={dirty}
                            custom={snapshot.custom}
                            linked={snapshot.linked ? (snapshot.linked.source === "igdb" ? "IGDB" : snapshot.linked.source === "vndb" ? "VNDB" : "ScreenScraper") : undefined}
                            hasMetadata={snapshot.hasMetadata}
                            busy={busy || unread}
                            onSave={() => run(() => editor.save(snapshot.appid, draft), "Saved.", "Saving...", "details")}
                            onRevert={() => run(() => editor.revert(snapshot.appid), "Reverted to fetched data.", "Fetching the game's data again...", "details")}
                            status={statusFor("details") ?? (lookingUp ? "Looking this game up in the background..." : undefined)}
                            missing={missing}
                        />
                    );
                    const controllerCard = (
                        <ControllerCard
                            key="controller"
                            appid={snapshot.appid}
                            missing={missing.has("controller")}
                            onNotice={(text) => {
                                setMessage({ text, error: false });
                                void library.refresh();
                            }}
                        />
                    );
                    const playersCard = <PlayersCard key="players" draft={draft} onChange={setDraft} />;
                    const achievementsCard = (
                        <AchievementsCard
                            key="achievements"
                            appid={snapshot.appid}
                            state={library.achievementsOf(snapshot.appid)}
                            waiting={waiting}
                            missing={missing.has("achievements")}
                            busy={busy}
                            run={run}
                            status={statusFor("achievements")}
                            onDone={refreshAfterLink}
                        />
                    );
                    // A source is any of: a Steam link, an IGDB / ScreenScraper id (Library Setup's match or a hand link), a store game.
                    // Until everything stored is read, a game that has no other source is not called sourceless (the cards would jump).
                    const noSource = read && !hasGameSource(snapshot, storeLink !== undefined);
                    const sourceLinks = [
                        <SourceCard
                            key="source"
                            snapshot={snapshot}
                            busy={busy}
                            run={run}
                            status={statusFor("source")}
                            onDone={refreshAfterLink}
                            storeLink={storeLink}
                            onStoreLink={setStoreLink}
                            missing={noSource}
                        />,
                    ];

                    if (single) {
                        const noMatch = noSource && !openedEarly.current;
                        const missingAch = missing.has("achievements") && !openedEarly.current;
                        const singleCards = noMatch
                            ? [...sourceLinks, achievementsCard, detailsCard, controllerCard, playersCard]
                            : missingAch
                              ? [achievementsCard, detailsCard, ...sourceLinks, controllerCard, playersCard]
                              : [detailsCard, controllerCard, playersCard, achievementsCard, ...sourceLinks];

                        return (
                            <div style={{ display: "grid", gridTemplateColumns: "minmax(0, 1fr)", gap: BLOCK_GAP, alignItems: "start" }}>
                                {column(singleCards)}
                            </div>
                        );
                    }

                    return (
                        <div style={{ display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(480px, 1fr))", gap: BLOCK_GAP, alignItems: "start" }}>
                            {column([detailsCard, controllerCard, playersCard])}
                            {column([achievementsCard, ...sourceLinks])}
                        </div>
                    );
                })()}
                {/* Playtime: full width at the bottom, just above Delete metadata (2026-11-13, the user). Left out entirely
                    when Track Playtime is off: an empty child of Blocks would still add its gap. */}
                {ctx.playtime?.enabled() && <PlaytimeCard key="playtime" appid={snapshot.appid} />}
                <Card>
                    <ButtonRow
                        label="Delete metadata"
                        description="Deletes everything the plugin fetched or learned about this game: Game Info, achievements, the match you confirmed, downloaded media. It is asked again in Library Setup."
                        buttonLabel="Delete"
                        disabled={busy}
                        onClick={() =>
                            run(
                                () => editor.deleteMetadata(snapshot.appid).then(() => ({})),
                                "Metadata deleted. Restart Steam to refresh the pages already open.",
                                "Deleting the game's metadata...",
                                "delete",
                            )
                        }
                    />
                    {statusFor("delete") && <ActionRow message={statusFor("delete")} />}
                </Card>
            </Blocks>
        </div>
    );
}

/**
 * A game's Properties > Cartridge page body (ADR-0080): the same form as the editor window, on the page itself in one
 * column (the Properties window is narrow). Handed to
 * surfaces/properties by index.tsx as an opaque component (the surface never imports settings/).
 */
export function CartridgeBody({ appid }: { appid: number }) {
    const library = useLibraryIssues(appid);
    return (
        <div style={{ padding: `0 ${BLOCK_GAP}px ${BLOCK_GAP}px 0`, minWidth: 0 }}>
            <GameForm key={appid} appid={appid} library={library} single />
        </div>
    );
}
