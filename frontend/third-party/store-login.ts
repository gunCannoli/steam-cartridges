// Store sign-ins that need a web page (store-library plan phase 11): GOG Galaxy's OAuth login. Steam's own browser view
// (SteamClient.BrowserView.CreatePopup + window.open, Steam's popup pattern) shows GOG's login page and reports every page
// it loads (`start-request` / `finished-request`, read from Steam's source 2026-11-18); the one that lands on
// embed.gog.com/on_login_success carries the code, which the backend exchanges. The browser view cannot read a page's
// cookies or storage, so a store whose login lives there (Ubisoft, EA) cannot use this. If the window cannot be made,
// the caller shows a dialog: the user opens the page from its first step and pastes the address it ends on.
// UNVERIFIED: needs the window (the user away, or a tester).
import { backend } from "./backend";
import { logger } from "./logger";

const NAME = "SteamCartridgesStoreLogin";
const W = 540;
const H = 720;

export type LoginResult = { ok: boolean; error?: string; fallback?: boolean };

/** Open GOG's login in a Steam browser window; resolves when the landing page was caught (or the window closed). */
export async function gogSignIn(): Promise<LoginResult> {
    const r = await backend.gogSignInUrl().catch(() => undefined);
    const url = r?.url;
    if (!url) return { ok: false, error: "Could not build GOG's sign-in address." };
    const bv = (window as any).SteamClient?.BrowserView;
    const host: any = (window as any).SteamUIStore?.WindowStore?.MainWindowInstance?.BrowserWindow ?? window;
    if (typeof bv?.CreatePopup !== "function") return openFallback(url);
    let view: any;
    let popup: Window | null = null;
    try {
        const created = bv.CreatePopup({ strName: NAME });
        view = created?.browserView;
        popup = host.open(created?.strCreateURL, NAME, `top=80,left=80,width=${W},height=${H},resizable=yes,status=0,toolbar=0,menubar=0,location=0`);
        if (!view || !popup) throw new Error("no window");
        view.SetBounds(0, 0, W, H);
        view.SetVisible(true);
        view.LoadURL(url);
    } catch (err) {
        logger.info(`[store:gog] sign-in window opened=false (${String(err).slice(0, 60)}): the dialog's steps instead`);
        try { if (view) bv.Destroy(view); } catch {}
        return openFallback(url);
    }
    logger.info("[store:gog] sign-in window opened=true");
    return new Promise<LoginResult>((resolve) => {
        let done = false;
        const finish = (res: LoginResult) => {
            if (done) return;
            done = true;
            clearInterval(closed);
            try { bv.Destroy(view); } catch {}
            try { popup?.close(); } catch {}
            resolve(res);
        };
        const check = (u: unknown) => {
            const s = String(u ?? "");
            if (!s.includes("on_login_success")) return;
            void backend.gogSignInFinish(s).then((r2) => finish({ ok: r2?.ok === true, error: r2?.error }), () => finish({ ok: false, error: "The sign-in could not be finished." }));
        };
        view.on("start-request", check);
        view.on("finished-request", check);
        const closed = setInterval(() => {
            if (popup && popup.closed) finish({ ok: false, error: "The window was closed before signing in." });
        }, 1000);
    });
}

/** No Steam window: nothing is opened here. The caller shows a dialog whose first step opens the page (the user does it). */
function openFallback(_url: string): LoginResult {
    return { ok: false, fallback: true };
}

/** The paste route: the address the login page ended on. */
export async function gogSignInWithAddress(address: string): Promise<LoginResult> {
    const r = await backend.gogSignInFinish(address).catch(() => undefined);
    return { ok: r?.ok === true, error: r?.error };
}
