// The sign-in & profile dialogs (Exophase, Ubisoft, Xbox, GOG). Steam's own dialog windows, opened with Steam's `showModal` (steam/modal.ts, the way
// steam-cheers' Reset Achievements opens its dialog) instead of an overlay drawn inside the settings panel: Steam sizes, themes
// and scrolls them, so a custom theme's CSS applies and they do not inherit the panel's narrow column. Content wraps whatever the
// width (no fixed widths, long text and addresses break), and every dialog keeps its own state: the panel only hears "signed in".
import { useEffect, useRef, useState, type ReactNode } from "react";
import { ConfirmModal, DialogButton, TextField } from "@steambrew/client";
import { backend } from "./backend";
import { showDialog } from "../steam/modal";
import { gogSignInWithAddress } from "./store-login";
import { CopyCode } from "../settings/components";
import { logger } from "./logger";

function openInBrowser(url: string): void {
    (Reflect.get(globalThis, "SteamClient") as { System?: { OpenInSystemBrowser?: (u: string) => void } } | undefined)?.System?.OpenInSystemBrowser?.(url);
}

/** A column that shrinks and wraps with the window (themes may change the dialog's width and font). */
function Column({ children }: { children: ReactNode }) {
    return <div style={{ display: "flex", flexDirection: "column", gap: "14px", minWidth: 0, maxWidth: "100%", overflowWrap: "anywhere", textAlign: "left" }}>{children}</div>;
}

function Step({ n, text, children }: { n: number; text: string; children?: ReactNode }) {
    return (
        <div style={{ display: "flex", flexDirection: "column", gap: "8px", minWidth: 0 }}>
            <div>
                <b>{n}.</b> {text}
            </div>
            {children}
        </div>
    );
}

function Note({ children }: { children: ReactNode }) {
    return <div style={{ fontSize: "0.85em", opacity: 0.7 }}>{children}</div>;
}

/** Message line under the fields; reserves no height when empty. */
function Message({ text }: { text: string }) {
    return text ? <div style={{ opacity: 0.9 }}>{text}</div> : null;
}

// ---------------------------------------------------------------------------------------------------------------- Exophase

function ExophaseDialog({ onDone, closeModal }: { onDone: () => void; closeModal?: () => void }) {
    const [username, setUsername] = useState("");
    const [msg, setMsg] = useState("");
    const [busy, setBusy] = useState(false);
    const hold = useRef(false);
    const close = () => {
        if (!hold.current) closeModal?.();
    };
    const submit = async () => {
        hold.current = true;
        setBusy(true);
        setMsg("Checking your Exophase profile...");
        const r = await backend.exophaseSetUser(username.trim()).catch(() => undefined);
        hold.current = false;
        setBusy(false);
        logger.note(`[signin] exophase ok=${r?.ok === true} services=${Array.isArray(r?.services) ? r!.services!.length : 0}${r?.ok ? "" : ` error=${String(r?.error ?? "no-answer").slice(0, 60)}`}`);
        if (r?.ok) {
            onDone();
            closeModal?.();
            return;
        }
        setMsg(r?.error ?? "Could not connect that Exophase profile.");
    };
    return (
        <ConfirmModal
            strTitle="Connect Exophase"
            strDescription={
                <Column>
                    <Step n={1} text="Link your accounts on Exophase and make sure your profile is public.">
                        <DialogButton onClick={() => openInBrowser("https://www.exophase.com/")}>Open Exophase</DialogButton>
                    </Step>
                    <Step n={2} text="Enter your Exophase username (or profile URL).">
                        <TextField value={username} onChange={(e: any) => setUsername(e?.target?.value ?? "")} />
                    </Step>
                    <Message text={msg} />
                    <Note>Uses your public Exophase profile only — no password or sign-in, and it never expires. Exophase only adds achievements: it never adds games. Games come from the stores installed on this PC (EA app, Battle.net, itch.io app and the rest); Exophase fills their achievements, and is the fallback for Xbox, Epic, GOG and Ubisoft when you are not signed in.</Note>
                </Column>
            }
            strOKButtonText={busy ? "Checking..." : "Connect"}
            bOKDisabled={busy || username.trim() === ""}
            onOK={() => void submit()}
            closeModal={close}
        />
    );
}

export function openExophaseDialog(onDone: () => void): void {
    showDialog(<ExophaseDialog onDone={onDone} />, { title: "Connect Exophase", width: 460, height: 420 });
}

// ---------------------------------------------------------------------------------------------------------------- Ubisoft

function UbisoftDialog({ onDone, closeModal }: { onDone: () => void; closeModal?: () => void }) {
    const [email, setEmail] = useState("");
    const [password, setPassword] = useState("");
    const [ticket, setTicket] = useState<string | null>(null);
    const [code, setCode] = useState("");
    const [msg, setMsg] = useState("");
    const [busy, setBusy] = useState(false);
    const hold = useRef(false);
    const close = () => {
        if (!hold.current) closeModal?.();
    };
    const submit = async () => {
        hold.current = true;
        setBusy(true);
        setMsg("Signing in...");
        const r: any = ticket
            ? await backend.ubisoftSignIn2fa(ticket, code.trim()).catch(() => undefined)
            : await backend.ubisoftSignIn(email.trim(), password).catch(() => undefined);
        setPassword("");
        hold.current = false;
        setBusy(false);
        // what the dialog showed, into the log (the backend logs each step's status and reason as well)
        logger.note(`[signin] ubisoft step=${ticket ? "two-step-code" : "password"} ok=${r?.ok === true} two-step-asked=${r?.two_factor === true} reason=${r?.reason ?? (r ? "none" : "no-answer")} launcher=${r?.launcher ?? "unknown"}`);
        if (r?.two_factor && r?.ticket) {
            setTicket(r.ticket);
            setMsg("Ubisoft asks for your 2-step code: enter the code from your authenticator app or email.");
            return;
        }
        if (r?.ok) {
            onDone();
            if (r.launcher === false) {
                setMsg("Signed in. Ubisoft Connect is not installed on this PC, so there are no Ubisoft games to show achievements for yet.");
                setTimeout(() => closeModal?.(), 4000);
                return;
            }
            closeModal?.();
            return;
        }
        setMsg(r?.error ?? "Not signed in.");
    };
    const ready = ticket ? code.trim() !== "" : email.trim() !== "" && password !== "";
    return (
        <ConfirmModal
            strTitle="Sign in to Ubisoft"
            strDescription={
                <Column>
                    {!ticket ? (
                        <>
                            <Step n={1} text="Email">
                                <TextField value={email} onChange={(e: any) => setEmail(e?.target?.value ?? "")} />
                            </Step>
                            <Step n={2} text="Password">
                                <TextField bIsPassword={true} value={password} onChange={(e: any) => setPassword(e?.target?.value ?? "")} />
                            </Step>
                        </>
                    ) : (
                        <Step n={3} text="Code">
                            <TextField value={code} onChange={(e: any) => setCode(e?.target?.value ?? "")} />
                        </Step>
                    )}
                    <Message text={msg} />
                    <Note>Sent only to Ubisoft, once, never stored or logged. You stay signed in through Ubisoft's ticket.</Note>
                </Column>
            }
            strOKButtonText={busy ? "Signing in..." : ticket ? "Send code" : "Sign in"}
            bOKDisabled={busy || !ready}
            onOK={() => void submit()}
            closeModal={close}
        />
    );
}

export function openUbisoftDialog(onDone: () => void): void {
    showDialog(<UbisoftDialog onDone={onDone} />, { title: "Sign in to Ubisoft", width: 440, height: 380 });
}

// ---------------------------------------------------------------------------------------------------------------- Xbox

type DeviceStart = { device_code?: string; user_code?: string; verification_uri?: string; expires_in?: number; interval?: number; error?: string };

function XboxDialog({ onDone, closeModal }: { onDone: () => void; closeModal?: () => void }) {
    const [code, setCode] = useState<{ user_code: string; verification_uri: string } | null>(null);
    const [msg, setMsg] = useState("Asking Microsoft for a code...");
    useEffect(() => {
        let alive = true;
        void (async () => {
            const start = (await backend.xboxSignInStart().catch(() => ({ error: "Could not reach Microsoft's sign-in." }))) as DeviceStart;
            if (!alive) return;
            if (!start.device_code || !start.user_code || !start.verification_uri) {
                logger.note(`[signin] xbox step=device-code ok=false error=${String(start.error ?? "none").slice(0, 80)}`);
                setMsg(start.error ?? "Could not start the sign-in.");
                return;
            }
            setCode({ user_code: start.user_code, verification_uri: start.verification_uri });
            setMsg("Waiting for you to sign in...");
            const deadline = Date.now() + (start.expires_in ?? 900) * 1000;
            while (alive && Date.now() < deadline) {
                await new Promise((r) => setTimeout(r, Math.max(5, start.interval ?? 5) * 1000));
                if (!alive) return;
                const res: any = await backend.xboxSignInPoll(start.device_code).catch(() => ({ pending: true }));
                if (res.ok) {
                    logger.note("[signin] xbox ok=true");
                    setMsg(`Signed in as ${res.gamertag ?? "your Xbox account"}`);
                    onDone();
                    setTimeout(() => closeModal?.(), 1200);
                    return;
                }
                if (res.error) {
                    logger.note(`[signin] xbox ok=false error=${String(res.error).slice(0, 80)}`);
                    setMsg(res.error);
                    return;
                }
            }
            if (alive) {
                logger.note("[signin] xbox ok=false error=code-expired-in-dialog");
                setMsg("The code expired. Close this and sign in again.");
            }
        })();
        return () => {
            alive = false; // a closed dialog stops its poll
        };
    }, []);
    return (
        <ConfirmModal
            strTitle="Sign in to Xbox"
            strDescription={
                <Column>
                    <Step n={1} text="Open Microsoft's sign-in page in your browser.">
                        <DialogButton disabled={!code} onClick={() => code && openInBrowser(code.verification_uri)}>
                            Open Microsoft sign-in
                        </DialogButton>
                    </Step>
                    <Step n={2} text="Enter this code and sign in with your Xbox account.">
                        <div style={{ fontSize: "1.4em" }}>{code ? <CopyCode text={code.user_code} /> : "..."}</div>
                    </Step>
                    <Message text={msg} />
                    <Note>Sent only to Microsoft and Xbox Live. Only the sign-in token is kept on this PC, never logged or shared.</Note>
                </Column>
            }
            strOKButtonText="Close"
            bAlertDialog
            closeModal={closeModal}
        />
    );
}

export function openXboxDialog(onDone: () => void): void {
    showDialog(<XboxDialog onDone={onDone} />, { title: "Sign in to Xbox", width: 440, height: 420 });
}

// ---------------------------------------------------------------------------------------------------------------- GOG

/** The paste route: Steam's own sign-in window could not be made, so GOG's page is in the user's browser. */
function GogDialog({ url, onDone, closeModal }: { url: string; onDone: () => void; closeModal?: () => void }) {
    const [text, setText] = useState("");
    const [msg, setMsg] = useState("");
    const [busy, setBusy] = useState(false);
    const hold = useRef(false);
    const close = () => {
        if (!hold.current) closeModal?.();
    };
    const submit = async () => {
        hold.current = true;
        setBusy(true);
        setMsg("Checking the address...");
        const r = await gogSignInWithAddress(text.trim());
        hold.current = false;
        setBusy(false);
        logger.note(`[signin] gog route=paste ok=${r.ok === true}${r.ok ? "" : ` error=${String(r.error ?? "none").slice(0, 60)}`}`);
        if (r.ok) {
            onDone();
            closeModal?.();
            return;
        }
        setMsg(r.error ?? "Not signed in.");
    };
    return (
        <ConfirmModal
            strTitle="Sign in to GOG"
            strDescription={
                <Column>
                    <Step n={1} text="Sign in to GOG in your browser.">
                        <DialogButton onClick={() => openInBrowser(url)}>Open GOG sign-in</DialogButton>
                    </Step>
                    <Step n={2} text="When the page that opens afterwards loads, copy its address from the address bar. It starts with https://embed.gog.com/on_login_success." />
                    <Step n={3} text="Paste the address here.">
                        <TextField value={text} onChange={(e: any) => setText(e?.target?.value ?? "")} />
                    </Step>
                    <Message text={msg} />
                    <Note>Sent only to GOG. Nothing is stored except GOG's sign-in token on this PC.</Note>
                </Column>
            }
            strOKButtonText={busy ? "Checking..." : "Sign in"}
            bOKDisabled={busy || text.trim() === ""}
            onOK={() => void submit()}
            closeModal={close}
        />
    );
}

export function openGogDialog(onDone: () => void): void {
    void backend.gogSignInUrl().then(
        (r) => r?.url && showDialog(<GogDialog url={r.url} onDone={onDone} />, { title: "Sign in to GOG", width: 460, height: 480 }),
        () => undefined,
    );
}

// ---------------------------------------------------------------------------------------------------------------- Detected Games

export interface DetectedGameEntry {
    title: string;
    state: "In library" | "Installed" | "Not installed";
}

function DetectedGamesDialog({ storeName, games, closeModal }: { storeName: string; games: DetectedGameEntry[]; closeModal?: () => void }) {
    const sorted = [...games].sort((a, b) => a.title.localeCompare(b.title));
    return (
        <ConfirmModal
            strTitle={`${storeName} — Detected Games (${sorted.length})`}
            strDescription={
                <Column>
                    {sorted.length === 0 ? (
                        <Note>No games detected for {storeName}.</Note>
                    ) : (
                        <div style={{ display: "flex", flexDirection: "column", gap: "6px", maxHeight: "340px", overflowY: "auto", paddingRight: "4px" }}>
                            {sorted.map((g, i) => (
                                <div
                                    key={`${g.title}-${i}`}
                                    style={{
                                        display: "flex",
                                        justifyContent: "space-between",
                                        alignItems: "center",
                                        gap: "12px",
                                        padding: "6px 10px",
                                        borderRadius: "4px",
                                        background: "rgba(255, 255, 255, 0.05)",
                                    }}
                                >
                                    <span style={{ overflow: "hidden", textOverflow: "ellipsis", whiteSpace: "nowrap" }}>{g.title}</span>
                                    <span
                                        style={{
                                            fontSize: "0.8em",
                                            opacity: g.state === "Not installed" ? 0.55 : 0.85,
                                            color: g.state === "In library" ? "#1a9fff" : undefined,
                                            flexShrink: 0,
                                        }}
                                    >
                                        {g.state}
                                    </span>
                                </div>
                            ))}
                        </div>
                    )}
                </Column>
            }
            strOKButtonText="Close"
            bAlertDialog
            closeModal={closeModal}
        />
    );
}

export function openDetectedGamesDialog(storeName: string, games: DetectedGameEntry[]): void {
    showDialog(<DetectedGamesDialog storeName={storeName} games={games} />, {
        title: `${storeName} — Detected Games`,
        width: 460,
        height: 460,
    });
}
