/**
 * Game data source card (ADR-0122): one dropdown (Steam, IGDB, ScreenScraper, Store game) + Link opening LinkWizard,
 * plus Unlink / Unlink for good when linked to a Steam app, and Unlink when linked by hand to a store game.
 */
import { useEffect, useState } from "react";
import { DialogButton, Dropdown, Field } from "@steambrew/client";
import { ActionRow, ButtonRow, Card, ItemRow } from "../components";
import { usePanelContext, type EditorSnapshot } from "../context";
import { gameDataSources } from "./link-sources";
import { LINKABLE_STORES } from "./store-link";
import { backend as storeBackend } from "../../third-party/backend";
import { forgetPushed } from "../../third-party/push";
import { backend } from "../../ports/backend";

type StoreLink = { kind: string; key: string; by?: string };
import { LinkWizard, WIZARD_SCALE } from "./link-wizard";
import { SOURCE_BUTTON_STYLE, SOURCE_ROW_STYLE, type RunAction } from "./styles";

function currentSourceId(snapshot: EditorSnapshot, storeLink?: StoreLink): string {
    if (snapshot.link) return "steam";
    if (storeLink) return "store";
    if (snapshot.metadata.igdb_id) return "igdb";
    if (snapshot.metadata.ss_id) return "screenscraper";
    return "steam";
}

function sourceStatusLine(snapshot: EditorSnapshot): string {
    if (snapshot.link) {
        return `Linked to ${snapshot.link.name || "app"} (${snapshot.link.steam_appid}, ${snapshot.link.source})${snapshot.custom ? ". Your own Game Info edit is kept: Revert shows Steam's." : ""}`;
    }
    if (snapshot.metadata.igdb_id) {
        return `Linked to IGDB game #${snapshot.metadata.igdb_id}${snapshot.metadata.matched_title ? ` (${snapshot.metadata.matched_title})` : ""}`;
    }
    if (snapshot.metadata.ss_id) {
        return `Game Info from ScreenScraper game #${snapshot.metadata.ss_id}${snapshot.metadata.matched_title ? ` (${snapshot.metadata.matched_title})` : ""}`;
    }
    return "Not linked to a source.";
}

export function SourceCard({
    snapshot,
    busy,
    run,
    status,
    onDone,
}: {
    snapshot: EditorSnapshot;
    busy: boolean;
    run: RunAction;
    status?: string;
    onDone: () => void;
}) {
    const ctx = usePanelContext();
    const sources = gameDataSources(snapshot.appid, ctx.editor);
    const [storeLink, setStoreLink] = useState<StoreLink | undefined>(undefined);
    const [chosenId, setChosenId] = useState<string>(() => currentSourceId(snapshot));

    useEffect(() => {
        let live = true;
        storeBackend.storeShortcutLink(snapshot.appid)
            .then((r) => live && setStoreLink(r?.link && typeof r.link.kind === "string" ? r.link : undefined))
            .catch(() => live && setStoreLink(undefined));
        return () => {
            live = false;
        };
    }, [snapshot.appid, status]);

    useEffect(() => {
        setChosenId(currentSourceId(snapshot, storeLink));
    }, [snapshot.appid, snapshot.link?.steam_appid, snapshot.metadata.igdb_id, snapshot.metadata.ss_id, storeLink?.kind, storeLink?.key]);

    const unlinkStore = () =>
        run(async () => {
            const r = await storeBackend.storeUnlinkShortcut(snapshot.appid);
            if (!r?.ok) return { error: "The link could not be removed." };
            await forgetPushed(snapshot.appid);
            await backend.clearAchievementSource(snapshot.appid).catch(() => undefined);
            setStoreLink(undefined);
            return {};
        }, "Unlinked from the store game.", "Unlinking...", "source");

    const chosen = sources.find((s) => s.id === chosenId) ?? sources[0]!;
    const options = sources.map((s) => ({ data: s.id, label: s.name }));

    const openWizard = (e?: { currentTarget?: unknown }) => {
        const from = (e?.currentTarget as Element | undefined)?.ownerDocument?.defaultView ?? undefined;
        ctx.dialog.open(
            <LinkWizard source={chosen} title={`Link ${chosen.name}`} onDone={onDone} />,
            `Link ${chosen.name}`,
            onDone,
            from,
            WIZARD_SCALE,
        );
    };

    return (
        <Card>
            <ItemRow>
                <Field
                    label="Game data source"
                    description={
                        sourceStatusLine(snapshot) +
                        (storeLink
                            ? ` ${LINKABLE_STORES[storeLink.kind] ?? storeLink.kind} game linked${storeLink.by === "user" ? " by you" : " (it starts the same game)"}: its Game Info, art and achievements are used.`
                            : "")
                    }
                    bottomSeparator="none"
                />
            </ItemRow>
            <ItemRow>
                <Field childrenContainerWidth="max">
                    <div style={SOURCE_ROW_STYLE}>
                        <div style={{ flex: 1, minWidth: 0 }}>
                            <Dropdown
                                rgOptions={options}
                                selectedOption={chosen.id}
                                contextMenuPositionOptions={{ bMatchWidth: true }}
                                onChange={(o) => setChosenId(String(o.data))}
                            />
                        </div>
                        <DialogButton disabled={busy} style={SOURCE_BUTTON_STYLE} onClick={openWizard as () => void}>
                            Link
                        </DialogButton>
                    </div>
                </Field>
            </ItemRow>
            {snapshot.link && (
                <>
                    <ButtonRow
                        label="Unlink"
                        description="Lets the title match again"
                        buttonLabel="Unlink"
                        disabled={busy}
                        onClick={() => run(() => ctx.editor.unlink(snapshot.appid, false), "Unlinked.", "Unlinking...", "source")}
                    />
                    <ButtonRow
                        label="Unlink for good"
                        description="Unlinks and never suggests this Steam game again"
                        buttonLabel="Unlink"
                        disabled={busy}
                        onClick={() => run(() => ctx.editor.unlink(snapshot.appid, true), "Unlinked; this game will not be suggested again.", "Unlinking...", "source")}
                    />
                </>
            )}
            {storeLink?.by === "user" && (
                <ButtonRow
                    label="Unlink the store game"
                    description="Its Game Info and achievements are dropped; the shortcut stays as it is"
                    buttonLabel="Unlink"
                    disabled={busy}
                    onClick={unlinkStore}
                />
            )}
            {status && <ActionRow message={status} />}
        </Card>
    );
}
