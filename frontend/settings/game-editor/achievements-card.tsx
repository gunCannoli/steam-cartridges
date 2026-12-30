/**
 * Game Data editor: the game's achievements card (ADR-0076, ADR-0122): status line, PackLines,
 * a dropdown (RetroAchievements, Exophase, Store game, Achievement pack, No achievements) + Set up opening LinkWizard,
 * and Retry achievement detection / Stop using this pack when applicable.
 */
import { useEffect, useState } from "react";
import { DialogButton, Dropdown, Field } from "@steambrew/client";
import { asList } from "../../kernel/lists";
import { backend, type AchievementPackExplain, type AchievementPackInfo } from "../../ports/backend";
import { ActionRow, ButtonRow, Card, ItemRow, ToggleRow } from "../components";
import { usePanelContext } from "../context";
import type { AchievementState } from "./library-issues";
import { achievementSources } from "./link-sources";
import { LinkWizard, WIZARD_SCALE } from "./link-wizard";
import { Missing } from "./missing";
import { tint, SOURCE_BUTTON_STYLE, SOURCE_ROW_STYLE, SUCCESS_TINT_BORDER, type RunAction } from "./styles";

const SOURCE_NAMES: Record<string, string> = {
    retroachievements: "RetroAchievements",
    steam: "Steam",
    native_port: "the port's trophies",
    pack: "an achievement pack",
    rpcs3: "RPCS3",
    shadps4: "shadPS4",
    vita3k: "Vita3K",
    xenia: "Xenia",
    epic: "Epic Games",
    xbox: "Xbox",
    exophase: "Exophase (linked by you)",
    gog: "GOG",
    ubisoft: "Ubisoft Connect",
    ea: "EA app (through Exophase)",
    battlenet: "Battle.net (through Exophase)",
};

function statusLine(state: AchievementState | undefined, waiting: boolean, disabledIds?: readonly number[]): string {
    if (state?.source === "none") return "Marked as having no achievements: achievement detection is off for it.";
    if (state?.status === "ok" && state.total > 0) {
        const src = SOURCE_NAMES[state.source ?? ""] ?? state.source ?? "a source";
        const groups = state.groups ?? [];
        const disabled = new Set(disabledIds ?? state.disabledGroups ?? []);
        if (groups.length > 1 && disabled.size > 0) {
            const active = groups.filter((g) => !disabled.has(g.id)).reduce((sum, g) => sum + g.count, 0);
            const offCount = groups.filter((g) => disabled.has(g.id)).length;
            if (offCount > 0) {
                return `${active} of ${state.total} achievements active from ${src} (${offCount} ${offCount === 1 ? "set" : "sets"} disabled).`;
            }
        }
        return `${state.total} achievements from ${src}.`;
    }
    if (waiting) return "Achievement detection has not run for it yet.";
    return "No achievements found. Link the right game, or mark it as having none.";
}

const FILE_STATES: Record<string, string> = {
    found: "found",
    missing: "not created yet (the game writes it on its first unlock)",
    unreadable: "can't read this file",
};

/** Which achievement pack the game uses, what it reads, and the packs not chosen (ADR-0081): how a pack's author
 *  checks the paths. Nothing for a game no pack matches. */
function PackLines({ appid, ask, marked }: { appid: number; ask: boolean; marked: boolean }) {
    const [info, setInfo] = useState<AchievementPackExplain | null>(null);
    useEffect(() => {
        let live = true;
        setInfo(null);
        if (ask) backend.achievementPacksExplain(appid).then((r) => live && setInfo(r)).catch(() => {});
        return () => {
            live = false;
        };
    }, [appid, ask]);
    if (!info) return null;
    const others = asList<{ id: string; why: string }>(info.others);
    const files = asList<{ path: string; state: string; unlocks: number }>(info.files);
    if (!info.pack && others.length === 0) return null;
    if (marked) {
        const id = info.pack ?? others[0]?.id;
        return (
            <ItemRow>
                <Field
                    label="An achievement pack matches this game"
                    description={`"${id}". Use Retry achievement detection below to let it give the game its achievements.`}
                    bottomSeparator="none"
                />
            </ItemRow>
        );
    }
    return (
        <>
            {info.pack && (
                <ItemRow>
                    <Field
                        label={`Achievement pack: ${info.pack}`}
                        description={`${info.assigned ? "Chosen by you. " : ""}Reads the game's achievements from:`}
                        bottomSeparator="none"
                    />
                </ItemRow>
            )}
            {files.map((f) => (
                <ItemRow key={f.path}>
                    <Field
                        label={<span style={{ fontWeight: 400, wordBreak: "break-all" }}>{f.path}</span>}
                        description={f.state === "found" ? `found, ${f.unlocks} unlocked` : FILE_STATES[f.state] ?? f.state}
                        bottomSeparator="none"
                    />
                </ItemRow>
            ))}
            {others.map((o) => (
                <ItemRow key={o.id}>
                    <Field label={`Also matches: ${o.id}`} description={`Not used: ${o.why}.`} bottomSeparator="none" />
                </ItemRow>
            ))}
        </>
    );
}

export function AchievementsCard({
    appid,
    state,
    waiting,
    missing,
    busy,
    run,
    status,
    onDone,
}: {
    appid: number;
    state: AchievementState | undefined;
    waiting: boolean;
    missing: boolean;
    busy: boolean;
    run: RunAction;
    status?: string;
    onDone: () => void;
}) {
    const ctx = usePanelContext();
    const [packs, setPacks] = useState<AchievementPackInfo[]>([]);
    const [assignedPack, setAssignedPack] = useState(false);
    const [chosenId, setChosenId] = useState("ra");
    const [justLinked, setJustLinked] = useState(false);
    const [disabledGroups, setDisabledGroups] = useState<number[]>(() => state?.disabledGroups ?? []);
    const [savingGroups, setSavingGroups] = useState(false);
    const marked = state?.source === "none";
    const found = state?.status === "ok" && state.total > 0;
    const sets = state?.groups && state.groups.length > 1 ? state.groups : [];

    useEffect(() => {
        setDisabledGroups(state?.disabledGroups ?? []);
    }, [appid, state?.disabledGroups]);

    const toggleSet = (groupId: number, enabled: boolean) => {
        const nextSet = new Set(disabledGroups);
        if (enabled) nextSet.delete(groupId);
        else nextSet.add(groupId);
        const next = [...nextSet].sort((a, b) => a - b);
        setDisabledGroups(next);
        setSavingGroups(true);
        void backend
            .setDisabledAchievementGroups(appid, next)
            .then(async (res) => {
                if (res?.ok === false) {
                    setDisabledGroups(state?.disabledGroups ?? []);
                    return;
                }
                await Promise.resolve(ctx.records.refreshAchievements?.(appid)).catch(() => undefined);
                onDone();
            })
            .catch(() => {
                setDisabledGroups(state?.disabledGroups ?? []);
            })
            .finally(() => setSavingGroups(false));
    };

    useEffect(() => {
        let live = true;
        setPacks([]);
        setAssignedPack(false);
        Promise.all([backend.achievementPacksList(), backend.achievementPacksExplain(appid)])
            .then(([list, explain]) => {
                if (!live) return;
                setPacks(asList<AchievementPackInfo>(list.packs));
                setAssignedPack(Boolean(explain?.assigned));
            })
            .catch(() => {});
        return () => {
            live = false;
        };
    }, [appid, state?.source, state?.total]);

    useEffect(() => {
        if (!justLinked) return;
        const timer = setTimeout(() => setJustLinked(false), 5000);
        return () => clearTimeout(timer);
    }, [justLinked]);

    const sources = achievementSources(appid, packs);
    const chosen = sources.find((s) => s.id === chosenId) ?? sources[0]!;
    const options = sources.map((s) => ({ data: s.id, label: s.name }));
    const cardStyle = justLinked ? { borderColor: SUCCESS_TINT_BORDER } : tint(missing);

    const handleWizardDone = () => {
        setJustLinked(true);
        onDone();
    };

    const openWizard = (e?: { currentTarget?: unknown }) => {
        const from = (e?.currentTarget as Element | undefined)?.ownerDocument?.defaultView ?? undefined;
        ctx.dialog.open(
            <LinkWizard source={chosen} title={`Set up ${chosen.name}`} onDone={handleWizardDone} />,
            `Set up ${chosen.name}`,
            handleWizardDone,
            from,
            WIZARD_SCALE,
        );
    };

    return (
        <Card style={cardStyle}>
            <Missing on={missing || justLinked} variant={justLinked ? "success" : "error"}>
                <ItemRow>
                    <Field label="Achievements" description={statusLine(state, waiting, disabledGroups)} bottomSeparator="none" />
                </ItemRow>
            </Missing>
            {found && sets.length > 1 && (
                <>
                    <ItemRow>
                        <Field
                            label="Achievement sets"
                            description="Toggle individual sets on or off for this game"
                            bottomSeparator="none"
                        />
                    </ItemRow>
                    {sets.map((g) => (
                        <ToggleRow
                            key={g.id}
                            label={g.name}
                            description={`${g.count} ${g.count === 1 ? "achievement" : "achievements"}`}
                            value={!disabledGroups.includes(g.id)}
                            disabled={busy || savingGroups}
                            onChange={(val) => toggleSet(g.id, val)}
                        />
                    ))}
                </>
            )}
            <PackLines
                key={`${state?.source}:${state?.total}`}
                appid={appid}
                ask={!found || marked || state?.source === "pack" || state?.source === "native_port"}
                marked={marked}
            />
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
                            Set up
                        </DialogButton>
                    </div>
                </Field>
            </ItemRow>
            {assignedPack && (
                <ButtonRow
                    label="Stop using this pack"
                    description="Go back to finding the game's achievements by itself"
                    buttonLabel="Stop using"
                    disabled={busy}
                    onClick={() =>
                        run(async () => {
                            const res = await backend.clearAchievementSource(appid);
                            if (!res.ok) return { error: res.error ?? "Could not clear." };
                            setAssignedPack(false);
                            return {};
                        }, "Achievement detection will run again for this game.", "Clearing...", "achievements")
                    }
                />
            )}
            {marked && (
                <ButtonRow
                    label="Retry achievement detection"
                    description="Allow achievement detection for this game to run again"
                    buttonLabel="Retry"
                    disabled={busy}
                    onClick={() =>
                        run(async () => {
                            const res = await backend.clearAchievementSource(appid);
                            if (!res.ok) return { error: res.error ?? "Could not clear." };
                            return {};
                        }, "Achievement detection will run again for this game.", "Retrying achievement detection...", "achievements")
                    }
                />
            )}
            {status && <ActionRow message={status} />}
        </Card>
    );
}
