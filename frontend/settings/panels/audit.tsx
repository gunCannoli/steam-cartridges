// Settings: Library Analytics (migration plan M8c). The counts link directly to Library Setup steps and filters.
import { useEffect, useRef, useState } from "react";
import { DialogButton, PanelSection } from "@steambrew/client";
import { ActionRow, Blocks, BUTTON_STYLE, SettingsModal, StatRow } from "../components";
import type { SetupFilter } from "../../domain/library-setup";
import { LibrarySetupWindow } from "../setup/setup-window";
import { useLibraryIssues } from "../game-editor/library-issues";
import { useSyncProgress } from "../sync-progress";
import { usePanelContext } from "../context";
import { backend } from "../../ports/backend";
import { backend as tpBackend, type InstalledStoreGame } from "../../third-party/backend";
import { openDetectedGamesDialog, type DetectedGameEntry } from "../../third-party/dialogs";
import { MORE_STORES, MORE_STORE_IDS } from "../../third-party/settings/defaults";

const STORE_ROWS: ReadonlyArray<{ id: string; label: string }> = [
    { id: "xbox", label: "Xbox" },
    { id: "rockstar", label: "Rockstar Games Launcher" },
    ...MORE_STORE_IDS.map((id) => ({ id, label: MORE_STORES[id] })),
];

interface DetectedStoreRow {
    id: string;
    label: string;
    games: DetectedGameEntry[];
}

let cachedStores: DetectedStoreRow[] | null = null;

/** The setup window's share of the screen: 60% width, 80% height. */
const SETUP_SCALE = { width: 0.6, height: 0.8 };

export function RevisionSection() {
    const ctx = usePanelContext();
    const library = useLibraryIssues();
    const syncProgress = useSyncProgress();
    const { stats } = library;
    const [stores, setStores] = useState<DetectedStoreRow[] | null>(cachedStores);
    const [showStoresModal, setShowStoresModal] = useState(false);

    useEffect(() => {
        tpBackend
            .storeInstalledGames(true, false, true, "launcher", [...MORE_STORE_IDS])
            .then((r) => {
                const rows: DetectedStoreRow[] = STORE_ROWS.map(({ id, label }) => {
                    const list = Array.isArray((r as any)?.[id]) ? ((r as any)[id] as InstalledStoreGame[]) : [];
                    return {
                        id,
                        label,
                        games: list
                            .filter((g) => Boolean(g?.title))
                            .map((g) => ({ title: g.title, state: g.inLibrary ? "In library" : "Installed" })),
                    };
                });
                cachedStores = rows;
                setStores(rows);
            })
            .catch(() => undefined);
    }, []);

    const totalStoreGames = stores ? stores.reduce((sum, s) => sum + s.games.length, 0) : null;

    // The counts in the shared log, once per panel open (counts only, never a name): a report answers
    // "empty library or empty results" without a screenshot.
    const reported = useRef(false);
    useEffect(() => {
        if (reported.current || library.loading) return;
        reported.current = true;
        const s = library.stats;
        backend.logEvent(
            "analytics",
            `games=${s.games}, metadata=${s.metadata}, achievements=${s.achievements}, excluded=${s.excluded}, issues=${s.issues}`,
        );
    }, [library]);

    // Opens Library Setup at step 3 (Rules) or step 4 (Games) with a filter applied.
    const openSetup = (step: number, filter?: SetupFilter, e?: { currentTarget?: unknown }) => {
        const from =
            (e?.currentTarget as Element | undefined)?.ownerDocument
                ?.defaultView ?? undefined;
        ctx.dialog.open(
            <LibrarySetupWindow startStep={step} initialFilter={filter} />,
            "Library Setup",
            () => void library.refresh(),
            from,
            SETUP_SCALE,
        );
    };

    return (
        <div style={{ display: syncProgress.isSyncing ? "none" : "block" }}>
            <PanelSection title="Library Analytics">
                <Blocks>
                    <>
                        <StatRow
                            label="Non-Steam Games"
                            value={stats.games}
                            onClick={() => openSetup(2)}
                        />
                        <StatRow
                            label="Metadata Match"
                            value={stats.metadata}
                            onClick={() => openSetup(3, "metadata")}
                        />
                        <StatRow
                            label="Achievements Detected"
                            value={stats.achievements}
                            onClick={() => openSetup(3, "achievements")}
                        />
                        <StatRow
                            label="Games Ignored"
                            value={stats.excluded}
                            onClick={() => openSetup(2)}
                        />
                        <StatRow
                            label="Games with issues"
                            value={stats.issues}
                            warn
                            onClick={() => openSetup(3, "issues")}
                        />
                        <StatRow
                            label="External Store Games"
                            value={totalStoreGames ?? 0}
                            onClick={stores ? () => setShowStoresModal(true) : undefined}
                        />
                    </>
                </Blocks>
            </PanelSection>
            <SettingsModal title="Detected Store Games" isOpen={showStoresModal} onClose={() => setShowStoresModal(false)} width="480px">
                <PanelSection>
                    <Blocks>
                        <>
                            {(stores ?? []).map((row) => (
                                <StatRow
                                    key={row.id}
                                    label={row.label}
                                    value={row.games.length}
                                    onClick={() => openDetectedGamesDialog(row.label, row.games)}
                                />
                            ))}
                        </>
                        <ActionRow>
                            <DialogButton onClick={() => setShowStoresModal(false)} style={BUTTON_STYLE}>
                                Close
                            </DialogButton>
                        </ActionRow>
                    </Blocks>
                </PanelSection>
            </SettingsModal>
        </div>
    );
}
