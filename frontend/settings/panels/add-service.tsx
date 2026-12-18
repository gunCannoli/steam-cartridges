// The "Add source" window of the Metadata and Achievements sections. A popup that opens a dropdown is its own
// window (guardrail 18.8): an overlay inside another window ate clicks and the dropdown would not open (seen 2026-10-26).
import { useEffect, useState } from "react";
import { DialogButton, Dropdown, PanelSection } from "@steambrew/client";
import { useSetting } from "../settings";
import { usePanelContext, type AccountCheck } from "../context";
import { ActionRow, Blocks, BUTTON_STYLE, CredentialsNote, FullWidthRows, TextRows, WindowFrame } from "../components";
import { backend } from "../../ports/backend";
import { openExophaseDialog, openGogDialog, openUbisoftDialog, openXboxDialog } from "../../third-party/dialogs";
import { EXOPHASE_ENABLED } from "../../third-party/exophase-switch";
import { exophaseConnected, storeSignedIn } from "../../third-party/live-unlocks";
import { storesChanged } from "../../third-party/push";
import { gogSignIn } from "../../third-party/store-login";
import { LOCAL_STORE_FLAGS, type LocalStoreId } from "../../third-party/settings/current";

/** The popup's share of the screen. */
export const ADD_SERVICE_SCALE = 0.3;

export type AddableId =
    | "steam_store"
    | "screenscraper"
    | "igdb"
    | "vndb"
    | "steamgriddb"
    | "retroachievements"
    | "console_emulators"
    | "native_ports"
    | "exophase"
    | "xbox"
    | "gog"
    | "ubisoft"
    | GameSourceId;

/** A store's game source: the six no-sign-in stores keep their store id; Xbox, GOG and Ubisoft need their own, because
 *  their store id is the sign-in under Achievements (ADR-0127). */
export type GameSourceId = Exclude<LocalStoreId, "xbox" | "gog" | "ubisoft"> | "xbox_games" | "gog_games" | "ubisoft_games";

export interface Addable {
    id: AddableId;
    label: string;
}

/** A store's game source (no sign-in): it gives each installed game's name and how to launch it; Library Setup finds the
 *  rest. `more`: what else the store gives (Game Info, achievements). */
function localStore(launcher: string, more: string): string {
    return `Adds the games ${launcher} installed on this PC to your library, each with its name and ready to launch. Library Setup then fills in Game Info and artwork from your other sources${more}. No sign-in needed.`;
}
const SIGN_IN_OR_EXOPHASE = EXOPHASE_ENABLED ? "; achievements: sign in under Achievements, or add Exophase" : "; achievements: sign in under Achievements";

/** What each service brings, shown under the dropdown. The Steam mirror needs no key, so it is the first of the list. */
export const DESCRIPTIONS: Record<AddableId, string> = {
    steam_store: "Steam's own info for a non-Steam game that has a Steam counterpart. No key needed.",
    screenscraper: "Game Info, screenshots, artwork and manuals for retro games. Sign in with your screenscraper.fr account.",
    igdb: "Game Info, trailers and artwork. Needs a Twitch developer app's Client ID and Secret.",
    vndb: "Game Info, covers, screenshots and tags for visual novels from VNDB.org. Auto-detects PC VN engines; link any other game from Properties > Cartridge. No API key needed.",
    steamgriddb: "Fills empty artwork slots of games with no Steam match; art you set is never replaced. Get a free key in your SteamGridDB profile preferences.",
    retroachievements: "Your RetroAchievements unlocks. Sign in with your username and Web API key.",
    native_ports: "Native PC ports that write their own trophy files: Bloodborne PC and Dusklight. Nothing to set up.",
    console_emulators: "Reads PS3, PS4, Vita and Xbox 360 trophies (RPCS3, shadPS4, Vita3K, Xenia), and live unlocks from RetroArch, DuckStation, PCSX2, Dolphin, PPSSPP and RPCS3 logs.",
    exophase: "Achievements from your public Exophase profile, no sign-in: EA, Battle.net, Xbox, GOG and Ubisoft (where a store sign-in is not added or has none). Only your username.",
    xbox: "Sign in with your Microsoft account for Xbox app achievements and live unlocks while you play. Your games come from the Xbox game source.",
    gog: "Sign in to GOG for GOG Galaxy achievements (names, icons, rarity and unlocks). Your games come from the GOG game source.",
    ubisoft: "Sign in to Ubisoft Connect for Ubisoft achievements. Your games come from the Ubisoft Connect game source.",
    xbox_games: localStore("the Xbox app", "; the Microsoft Store gives Game Info and artwork too" + SIGN_IN_OR_EXOPHASE),
    gog_games: localStore("GOG Galaxy", SIGN_IN_OR_EXOPHASE),
    ubisoft_games: localStore("Ubisoft Connect", SIGN_IN_OR_EXOPHASE),
    battlenet: localStore("Battle.net", EXOPHASE_ENABLED ? "; achievements come through Exophase" : ""),
    ea: localStore("the EA app", EXOPHASE_ENABLED ? "; achievements come through Exophase" : ""),
};

/** The stores' game sources, in the Game sources list (ADR-0127): adding one turns its auto-add on. */
export const LOCAL_STORE_SOURCES: { id: GameSourceId; store: LocalStoreId; label: string }[] = [
    { id: "xbox_games", store: "xbox", label: "Xbox" },
    { id: "gog_games", store: "gog", label: "GOG" },
    { id: "ubisoft_games", store: "ubisoft", label: "Ubisoft Connect" },
    { id: "battlenet", store: "battlenet", label: "Battle.net" },
    { id: "ea", store: "ea", label: "EA app" },
];

/** The store a game source adds games for, or undefined (not a store's game source). */
export function storeOfSource(id: string): LocalStoreId | undefined {
    return LOCAL_STORE_SOURCES.find((x) => x.id === id)?.store;
}

export function AddServiceWindow({ title, options, onAdded, closeModal }: { title: string; options: Addable[]; onAdded?: () => void; closeModal?: () => void }) {
    const ctx = usePanelContext();
    const [services, setServices] = useSetting("services");
    const [available, setAvailable] = useState<Addable[]>(options);
    const [selected, setSelected] = useState<AddableId>(options[0]?.id ?? "steam_store");
    const [ssUser, setSsUser] = useState("");
    const [ssPass, setSsPass] = useState("");
    const [igdbId, setIgdbId] = useState("");
    const [igdbSecret, setIgdbSecret] = useState("");
    const [sgdbKey, setSgdbKey] = useState("");
    const [raUser, setRaUser] = useState("");
    const [raToken, setRaToken] = useState("");
    const [msg, setMsg] = useState("");
    const [saving, setSaving] = useState(false);
    /** The last check failed for a reason a second try may fix (timeout, offline, server error): Add reads Retry. */
    const [retry, setRetry] = useState(false);

    useEffect(() => {
        setAvailable(options);
        if (options.length > 0 && options[0] && !options.some((o) => o.id === selected)) {
            setSelected(options[0].id);
        }
    }, [options]); // eslint-disable-line react-hooks/exhaustive-deps

    const done = (text: string) => {
        backend.logEvent("sources", `${selected} added`);
        setMsg(`✓ ${text}`);
        ctx.ingest.markStale("services");
        const remaining = available.filter((o) => o.id !== selected);
        setAvailable(remaining);
        if (remaining.length > 0 && remaining[0]) {
            setSelected(remaining[0].id);
        }
        setSaving(false);
        setRetry(false);
        onAdded?.(); // the opener re-reads, so the source leaves its list of what can still be added
    };
    const fail = (text: string, kind = "input") => {
        setMsg(text);
        backend.logEvent("sources", `${selected} add failed (${kind}): ${text.slice(0, 120)}`);
        setRetry(kind !== "input" && kind !== "refused");
        setSaving(false);
    };
    const settle = (res: AccountCheck, enable: () => void) => {
        if (!res.ok) return fail(res.message, res.failure ?? "error");
        enable();
        return done(res.message.replace(/^✓\s*/, ""));
    };

    const add = async () => {
        setSaving(true);
        setMsg("Saving...");
        if (selected === "steam_store") {
            setServices({ ...services, steamStoreEnabled: true });
            return done("Steam Store Mirror added");
        }
        if (selected === "vndb") {
            setServices({ ...services, vndbEnabled: true });
            return done("VNDB added");
        }
        if (selected === "console_emulators") {
            setServices({ ...services, emulatorsEnabled: true, rpcs3Enabled: true });
            return done("Emulators added");
        }
        const store = storeOfSource(selected);
        if (store) {
            const flag = LOCAL_STORE_FLAGS[store];
            setServices({ ...services, [flag]: true });
            // After onboarding its installed games are added now and wait in Games to set up for confirmation; during
            // onboarding they wait for Library Setup's Games step (third-party/index.ts sourceAdded).
            return done(`${LOCAL_STORE_SOURCES.find((x) => x.id === selected)?.label ?? selected} added`);
        }
        if (selected === "native_ports") {
            setServices({ ...services, nativePortsEnabled: true });
            return done("Achievement Packs added");
        }
        if (selected === "screenscraper") {
            if (!ssUser.trim() || !ssPass.trim()) return fail("Username and password are required.");
            setMsg("Checking the account...");
            const res = await ctx.accounts.check("screenscraper", "ScreenScraper", { screenscraper_user: ssUser.trim(), screenscraper_pass: ssPass.trim() });
            return settle(res, () => setServices({ ...services, screenscraperEnabled: true }));
        }
        if (selected === "igdb") {
            if (!igdbId.trim() || !igdbSecret.trim()) return fail("Client ID and Secret are required.");
            setMsg("Checking the account...");
            const res = await ctx.accounts.check("igdb", "IGDB", { twitch_client_id: igdbId.trim(), twitch_client_secret: igdbSecret.trim() });
            return settle(res, () => setServices({ ...services, igdbEnabled: true }));
        }
        if (selected === "steamgriddb") {
            if (!sgdbKey.trim()) return fail("An API key is required.");
            setMsg("Checking the account...");
            const res = await ctx.accounts.check("steamgriddb", "SteamGridDB", { steamgriddb_api: sgdbKey.trim() });
            return settle(res, () => setServices({ ...services, steamgriddbEnabled: true }));
        }
        if (selected === "retroachievements") {
            if (!raUser.trim() || !raToken.trim()) return fail("Username and API token are required.");
            setMsg("Checking the account...");
            const res = await ctx.accounts.check("retroachievements", "RetroAchievements", { retroachievements_user: raUser.trim(), retroachievements_api: raToken.trim() });
            return settle(res, () => setServices({ ...services, retroachievementsEnabled: true }));
        }
        if (selected === "exophase") {
            setSaving(false);
            setMsg("");
            openExophaseDialog(() => {
                exophaseConnected();
                storesChanged();
                done("Exophase connected");
            });
            return;
        }
        if (selected === "xbox") {
            setSaving(false);
            setMsg("");
            openXboxDialog(() => {
                storesChanged();
                done("Xbox signed in");
            });
            return;
        }
        if (selected === "gog") {
            setMsg("A GOG sign-in window is open...");
            const r = await gogSignIn();
            if (r.fallback) {
                setSaving(false);
                setMsg("");
                openGogDialog(() => {
                    storeSignedIn("gog");
                    storesChanged();
                    done("GOG signed in");
                });
                return;
            }
            if (r.ok) {
                storeSignedIn("gog");
                storesChanged();
                return done("GOG signed in");
            }
            return fail(r.error ?? "Not signed in.");
        }
        if (selected === "ubisoft") {
            setSaving(false);
            setMsg("");
            openUbisoftDialog(() => {
                storeSignedIn("ubisoft");
                storesChanged();
                done("Ubisoft signed in");
            });
            return;
        }
    };

    return (
        <WindowFrame
            footer={
                <ActionRow message={msg}>
                    {available.length > 0 && (
                        <DialogButton disabled={saving} onClick={() => void add()} style={BUTTON_STYLE}>
                            {retry ? "Retry" : "Add"}
                        </DialogButton>
                    )}
                    <DialogButton onClick={() => closeModal?.()} style={BUTTON_STYLE}>
                        {available.length > 0 ? "Cancel" : "Close"}
                    </DialogButton>
                </ActionRow>
            }
        >
            <PanelSection title={title}>
                <Blocks>
                    <FullWidthRows
                        label="Source"
                        description={available.length > 0 ? DESCRIPTIONS[selected] : "All available sources have been added."}
                    >
                        {available.length > 0 ? (
                            <Dropdown
                                rgOptions={available.map((s) => ({ data: s.id, label: s.label }))}
                                selectedOption={selected}
                                onChange={(o) => {
                                    setSelected(o.data as AddableId);
                                    setMsg("");
                                    setSaving(false);
                                    setRetry(false);
                                }}
                                contextMenuPositionOptions={{ bMatchWidth: true }}
                            />
                        ) : (
                            <div style={{ color: "#8f98a0", fontSize: 13, padding: "8px 0" }}>None left to add</div>
                        )}
                    </FullWidthRows>
                    {selected === "screenscraper" && (
                        <div>
                            <TextRows label="Username" value={ssUser} onChange={setSsUser} />
                            <TextRows label="Password" password value={ssPass} onChange={setSsPass} />
                            <CredentialsNote service="ScreenScraper" />
                        </div>
                    )}
                    {selected === "igdb" && (
                        <div>
                            <TextRows label="Twitch Client ID" value={igdbId} onChange={setIgdbId} />
                            <TextRows label="Twitch Client Secret" password value={igdbSecret} onChange={setIgdbSecret} />
                            <CredentialsNote service="Twitch and IGDB" />
                        </div>
                    )}
                    {selected === "steamgriddb" && (
                        <div>
                            <TextRows label="API Key" password value={sgdbKey} onChange={setSgdbKey} />
                            <CredentialsNote service="SteamGridDB" />
                        </div>
                    )}
                    {selected === "retroachievements" && (
                        <div>
                            <TextRows label="Username" value={raUser} onChange={setRaUser} />
                            <TextRows label="Web API Key" password value={raToken} onChange={setRaToken} />
                            <CredentialsNote service="RetroAchievements" />
                        </div>
                    )}
                </Blocks>
            </PanelSection>
        </WindowFrame>
    );
}
