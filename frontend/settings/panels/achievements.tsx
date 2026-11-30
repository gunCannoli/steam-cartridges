// Settings: Achievement sources. The sources in use and "Add source"; the Add popup is its own window (add-service.tsx).
import { useEffect, useState } from "react";
import { DialogButton, Field, PanelSection } from "@steambrew/client";
import { useSetting } from "../settings";
import { backend, type RetroStatusResponse } from "../../ports/backend";
import { usePanelContext } from "../context";
import { asList } from "../../kernel/lists";
import { ActionRow, Blocks, BUTTON_STYLE, ButtonRow, CONTROL_GAP, IconButton, ItemRow, SettingsModal } from "../components";
import { ADD_SERVICE_SCALE, AddServiceWindow, type Addable } from "./add-service";

type AchievementSourceId = "retroachievements" | "console_emulators" | "native_ports";

interface AchievementSourceDef extends Addable {
    id: AchievementSourceId;
}

const ALL_ACHIEVEMENT_SOURCES: AchievementSourceDef[] = [
    { id: "retroachievements", label: "RetroAchievements" },
    { id: "console_emulators", label: "Emulators" },
    { id: "native_ports", label: "Achievement Packs" },
];

/** Module-level cache so reopening settings paints immediately without flicker while async status refreshes. */
let cachedRetroStatus: RetroStatusResponse | null = null;
let cachedPorts: { id: string; name: string; detected: number }[] | null = null;

export function AchievementsSection() {
    const ctx = usePanelContext();
    const [services, setServices] = useSetting("services");
    const [retroStatus, setRetroStatus] = useState<RetroStatusResponse | null>(cachedRetroStatus);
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
    const activeSources = ALL_ACHIEVEMENT_SOURCES.filter((s) =>
        s.id === "retroachievements"
            ? services.retroachievementsEnabled === true && (retroStatus === null || hasUserRaCreds)
            : s.id === "native_ports"
              ? services.nativePortsEnabled === true
              : services.emulatorsEnabled === true && services.rpcs3Enabled !== false,
    );
    const availableToAdd = ALL_ACHIEVEMENT_SOURCES.filter((s) => !activeSources.some((active) => active.id === s.id));

    const handleRemoveSource = (id: AchievementSourceId) => {
        if (id === "retroachievements") setServices({ ...services, retroachievementsEnabled: false });
        else if (id === "native_ports") setServices({ ...services, nativePortsEnabled: false });
        else setServices({ ...services, emulatorsEnabled: false, rpcs3Enabled: false });
        backend.logEvent("sources", `${id} removed`);
        ctx.ingest.markStale("services");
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
                                <Field label={src.label}>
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
                            {retroStatus?.emulators?.map((emu) => (
                                <ItemRow key={emu.name}>
                                    <Field
                                        label={emu.name}
                                        description={emu.authenticated ? `Signed in as ${emu.username}` : emu.detected ? (emu.note ? `Found, not signed in. ${emu.note}` : "Found, not signed in") : "Not found"}
                                    >
                                        <span style={{ color: emu.detected ? "#a4d007" : "#8b929a" }}>{emu.detected ? "✓" : "✗"}</span>
                                    </Field>
                                </ItemRow>
                            ))}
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
