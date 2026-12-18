// Settings: Achievement sources. The sources in use and "Add source"; the Add popup is its own window (add-service.tsx).
import { useEffect, useState } from "react";
import { DialogButton, Field, PanelSection } from "@steambrew/client";
import { useSetting } from "../settings";
import { backend, type RetroStatusResponse } from "../../ports/backend";
import { usePanelContext } from "../context";
import { asList } from "../../kernel/lists";
import { ActionRow, Blocks, BUTTON_STYLE, ButtonRow, CONTROL_GAP, IconButton, ItemRow, SettingsModal, ToggleRow } from "../components";
import { ADD_SERVICE_SCALE, AddServiceWindow, type Addable } from "./add-service";
import { backend as tpBackend } from "../../third-party/backend";
import { openExophaseDialog, openGogDialog, openUbisoftDialog, openXboxDialog } from "../../third-party/dialogs";
import { exophaseSummary } from "../../third-party/exophase-summary";
import { EXOPHASE_ENABLED } from "../../third-party/exophase-switch";
import { exophaseConnected, storeSignedIn } from "../../third-party/live-unlocks";
import { storesChanged } from "../../third-party/push";
import { gogSignIn } from "../../third-party/store-login";

type AchievementSourceId = "retroachievements" | "console_emulators" | "native_ports" | "exophase" | "xbox" | "gog" | "ubisoft";

interface AchievementSourceDef extends Addable {
    id: AchievementSourceId;
}

// Exophase first: it needs no sign-in (the user, 2026-12-05, ADR-0127); the store sign-ins last.
// ADR-0137: Exophase is off, so it is neither listed nor offered.
const ALL_ACHIEVEMENT_SOURCES: AchievementSourceDef[] = ([
    { id: "exophase", label: "Exophase" },
    { id: "retroachievements", label: "RetroAchievements" },
    { id: "console_emulators", label: "Emulators" },
    { id: "native_ports", label: "Achievement Packs" },
    { id: "xbox", label: "Xbox" },
    { id: "gog", label: "GOG" },
    { id: "ubisoft", label: "Ubisoft" },
] as AchievementSourceDef[]).filter((s) => EXOPHASE_ENABLED || s.id !== "exophase");

interface StoreAccounts {
    xbox?: { signed_in: boolean; expired?: boolean; gamertag?: string };
    gog?: { signed_in: boolean; expired?: boolean };
    ubisoft?: { signed_in: boolean; expired?: boolean; launcher?: boolean };
    exophase?: { configured: boolean; username?: string; services?: string[] };
}

/** Module-level cache so reopening settings paints immediately without flicker while async status refreshes. */
let cachedRetroStatus: RetroStatusResponse | null = null;
let cachedPorts: { id: string; name: string; detected: number }[] | null = null;
let cachedStoreAccounts: StoreAccounts | null = null;

export function AchievementsSection() {
    const ctx = usePanelContext();
    const [services, setServices] = useSetting("services");
    const [exoRarity, setExoRarity] = useSetting("exophaseRarity");
    const [retroStatus, setRetroStatus] = useState<RetroStatusResponse | null>(cachedRetroStatus);
    const [storeAccounts, setStoreAccounts] = useState<StoreAccounts | null>(cachedStoreAccounts);
    const [showEmuModal, setShowEmuModal] = useState(false);
    const [showPortsModal, setShowPortsModal] = useState(false);
    const [ports, setPorts] = useState<{ id: string; name: string; detected: number }[] | null>(cachedPorts);

    const refreshRetro = () => {
        backend
            .getRetroStatus()
            .then((res) => {
                cachedRetroStatus = res;
                setRetroStatus(res);
            })
            .catch((e) => backend.logEvent("sources", `achievements status read failed: ${String(e?.message ?? e).slice(0, 100)}`));
        tpBackend
            .storeAccounts()
            .then((a) => {
                if (a && typeof a === "object") {
                    cachedStoreAccounts = a as StoreAccounts;
                    setStoreAccounts(a as StoreAccounts);
                }
            })
            .catch(() => undefined);
    };

    useEffect(() => {
        refreshRetro();
        backend
            .getNativePortsStatus()
            .then((res) => {
                const p = asList<{ id: string; name: string; detected: number }>(res?.ports); // K1: an empty list arrives as {}
                cachedPorts = p;
                setPorts(p);
            })
            .catch((e) => backend.logEvent("sources", `achievement packs status read failed: ${String(e?.message ?? e).slice(0, 100)}`));
    }, []);

    // RetroAchievements counts as added only when the user saved their username and Web API key in Settings
    // (never from reading emulator configs; RetroArch's login stays for real-time unlock checks only).
    const hasUserRaCreds = retroStatus?.env_fallback === true && Boolean(retroStatus?.env_username);

    // A source is in use once the user turned it on (nothing is on by default); RetroAchievements also needs user credentials.
    // While retroStatus is loading (null), preserve enabled RetroAchievements so the panel does not flicker on open.
    const activeSources = ALL_ACHIEVEMENT_SOURCES.filter((s) => {
        if (s.id === "retroachievements") return services.retroachievementsEnabled === true && (retroStatus === null || hasUserRaCreds);
        if (s.id === "native_ports") return services.nativePortsEnabled === true;
        if (s.id === "console_emulators") return services.emulatorsEnabled === true && services.rpcs3Enabled !== false;
        if (s.id === "exophase") return storeAccounts?.exophase?.configured === true;
        if (s.id === "xbox") return storeAccounts?.xbox?.signed_in === true || storeAccounts?.xbox?.expired === true;
        if (s.id === "gog") return storeAccounts?.gog?.signed_in === true || storeAccounts?.gog?.expired === true;
        return storeAccounts?.ubisoft?.signed_in === true || storeAccounts?.ubisoft?.expired === true;
    });
    const availableToAdd = ALL_ACHIEVEMENT_SOURCES.filter((s) => !activeSources.some((active) => active.id === s.id));

    const handleRemoveSource = (id: AchievementSourceId) => {
        if (id === "retroachievements") setServices({ ...services, retroachievementsEnabled: false });
        else if (id === "native_ports") setServices({ ...services, nativePortsEnabled: false });
        else if (id === "console_emulators") setServices({ ...services, emulatorsEnabled: false, rpcs3Enabled: false });
        else if (id === "exophase") void tpBackend.exophaseClearUser().then(refreshRetro);
        else if (id === "xbox") void tpBackend.xboxSignOut().then(refreshRetro);
        else if (id === "gog") void tpBackend.gogSignOut().then(refreshRetro);
        else if (id === "ubisoft") void tpBackend.ubisoftSignOut().then(refreshRetro);
        backend.logEvent("sources", `${id} removed`);
        ctx.ingest.markStale("services");
    };

    const storeDescription = (id: AchievementSourceId): string | undefined => {
        if (id === "exophase") return exophaseSummary(storeAccounts?.exophase);
        if (id === "xbox") {
            if (storeAccounts?.xbox?.expired) return "Sign-in expired. Select Reconnect to sign in again.";
            return storeAccounts?.xbox?.gamertag ? `Signed in as ${storeAccounts.xbox.gamertag}` : "Synced";
        }
        if (id === "gog") return storeAccounts?.gog?.expired ? "Sign-in expired. Select Reconnect to sign in again." : "Synced";
        if (id === "ubisoft") {
            if (storeAccounts?.ubisoft?.expired) return "Sign-in expired. Select Reconnect to sign in again.";
            if (storeAccounts?.ubisoft?.launcher === false) return "Ubisoft Connect not found on this PC";
            return "Synced";
        }
        return undefined;
    };

    const isExpired = (id: AchievementSourceId): boolean =>
        (id === "xbox" && storeAccounts?.xbox?.expired === true) ||
        (id === "gog" && storeAccounts?.gog?.expired === true) ||
        (id === "ubisoft" && storeAccounts?.ubisoft?.expired === true);

    const reconnectStore = (id: AchievementSourceId) => {
        if (id === "exophase") openExophaseDialog(() => { exophaseConnected(); storesChanged(); refreshRetro(); });
        else if (id === "xbox") openXboxDialog(() => { storesChanged(); refreshRetro(); });
        else if (id === "gog") void gogSignIn().then((r) => { if (r.fallback) openGogDialog(() => { storeSignedIn("gog"); storesChanged(); refreshRetro(); }); else { if (r.ok) storeSignedIn("gog"); refreshRetro(); } });
        else if (id === "ubisoft") openUbisoftDialog(() => { storeSignedIn("ubisoft"); storesChanged(); refreshRetro(); });
    };

    const openAdd = (e?: { currentTarget?: unknown }) => {
        const from = (e?.currentTarget as Element | undefined)?.ownerDocument?.defaultView ?? undefined;
        ctx.dialog.open(<AddServiceWindow title="Add Achievements Source" options={availableToAdd} onAdded={refreshRetro} />, "Add Achievements Source", refreshRetro, from, ADD_SERVICE_SCALE);
    };

    return (
        <PanelSection title="Achievements">
            <Blocks>
                {activeSources.length > 0 && (
                    <>
                        {activeSources.map((src) => (
                            <ItemRow key={src.id}>
                                <Field label={src.label} description={storeDescription(src.id)}>
                                    <div style={{ display: "flex", alignItems: "center", gap: CONTROL_GAP }}>
                                        {src.id === "console_emulators" && (
                                            <IconButton onClick={() => setShowEmuModal(true)} title="Emulator status">
                                                🛈
                                            </IconButton>
                                        )}
                                        {src.id === "native_ports" && (
                                            <IconButton onClick={() => setShowPortsModal(true)} title="Achievement Packs: native ports and packs">
                                                🛈
                                            </IconButton>
                                        )}
                                        {isExpired(src.id) && (
                                            <IconButton onClick={() => reconnectStore(src.id)} title="Reconnect">
                                                ↻
                                            </IconButton>
                                        )}
                                        <IconButton onClick={() => handleRemoveSource(src.id)} title="Remove">
                                            🗑️
                                        </IconButton>
                                    </div>
                                </Field>
                            </ItemRow>
                        ))}
                    </>
                )}
                {availableToAdd.length > 0 && (
                    <ButtonRow label="Add source" description="Connect a source of achievements" buttonLabel="Add" onClick={openAdd as () => void} />
                )}
            </Blocks>

            {/* Achievement Packs popup: every supported native port and how many shortcuts launch it. */}
            <SettingsModal title="Achievement Packs" isOpen={showPortsModal} onClose={() => setShowPortsModal(false)} width="480px">
                <PanelSection>
                    <Blocks>
                        <>
                            {(ports ?? []).map((p) => (
                                <ItemRow key={p.id}>
                                    <Field label={p.name} description={p.detected > 0 ? `Found in ${p.detected} shortcut${p.detected === 1 ? "" : "s"}` : "Not found in your library"}>
                                        <span style={{ color: p.detected > 0 ? "#a4d007" : "#8b929a" }}>{p.detected > 0 ? "✓" : "✗"}</span>
                                    </Field>
                                </ItemRow>
                            ))}
                        </>
                        <ActionRow>
                            <DialogButton onClick={() => setShowPortsModal(false)} style={BUTTON_STYLE}>
                                Close
                            </DialogButton>
                        </ActionRow>
                    </Blocks>
                </PanelSection>
            </SettingsModal>

            {/* Emulator status popup: one row per emulator. */}
            <SettingsModal title="Emulator Status" isOpen={showEmuModal} onClose={() => setShowEmuModal(false)} width="480px">
                <PanelSection>
                    <Blocks>
                        <>
                            {retroStatus?.emulators?.map((emu) => {
                                const authText = emu.authenticated
                                    ? `Signed in as ${emu.username}`
                                    : emu.detected
                                      ? emu.note
                                          ? `Found, not signed in. ${emu.note}`
                                          : "Found, not signed in"
                                      : "Not found";
                                const desc = emu.detected && emu.log_hint ? `${authText}. ${emu.log_hint}` : authText;
                                return (
                                    <ItemRow key={emu.name}>
                                        <Field label={emu.name} description={desc}>
                                            <span style={{ color: emu.detected ? "#a4d007" : "#8b929a" }}>{emu.detected ? "✓" : "✗"}</span>
                                        </Field>
                                    </ItemRow>
                                );
                            })}
                            {EXOPHASE_ENABLED && <ToggleRow
                                label="Trophy rarity from Exophase"
                                description="Real rarity percentages from Exophase's public pages for RPCS3, shadPS4, Vita3K and Xenia (no account; sends the game's name). Falls back to estimated rarity if Exophase is down"
                                value={exoRarity !== false}
                                onChange={setExoRarity}
                            />}
                        </>
                        <ActionRow>
                            <DialogButton onClick={() => setShowEmuModal(false)} style={BUTTON_STYLE}>
                                Close
                            </DialogButton>
                        </ActionRow>
                    </Blocks>
                </PanelSection>
            </SettingsModal>
        </PanelSection>
    );
}
