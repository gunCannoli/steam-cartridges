// Surface `library-home` (migration plan M3.10, ADR-0039): fills in the library grid's
// "last played" fields of shortcuts from capture timestamps, through
// collectionStore.OnAppOverviewChange. The stats come from app/library-stats (M10: this surface calls
// no backend). Registration is async (it waits for the store); install() starts it and ready() lets
// index.tsx keep its start-up order.
import type { Surface, SurfaceDeps } from "../../kernel/surface";
import { deps, register } from "./grid";

export { refresh } from "./grid";

let registration: Promise<unknown> = Promise.resolve();

/** The store is there within moments of a start. One that a Steam build renamed never comes, and the rest of the start must not wait for it. */
export const READY_WAIT_MS = 30_000;

/** Resolves when the grid patch is registered or failed: true. After READY_WAIT_MS: false (it may still land later). Never rejects. */
export function ready(waitMs = READY_WAIT_MS): Promise<boolean> {
    let timer: ReturnType<typeof setTimeout> | undefined;
    const late = new Promise<boolean>((resolve) => (timer = setTimeout(() => resolve(false), waitMs)));
    const done = registration.then(
        () => true,
        () => true,
    );
    return Promise.race([done, late]).finally(() => clearTimeout(timer));
}

export function createLibraryHomeSurface(d: SurfaceDeps & Pick<typeof deps, "stats" | "playtime">): Surface {
    deps.isEnabled = d.isEnabled;
    deps.reportError = d.reportError;
    deps.stats = d.stats;
    deps.playtime = d.playtime;
    return {
        id: "library-home",
        touches: [
            "collectionStore.OnAppOverviewChange",
            "appStore.OnAppOverviewChange",
            "AppOverview.rt_recent_activity_time",
            "AppOverview.rt_last_time_played_or_installed",
            "AppOverview.rt_last_time_played",
            "AppOverview.minutes_playtime_forever",
            "AppOverview.minutes_playtime_last_two_weeks",
        ],
        reads: [],
        install() {
            registration = register().catch((err) => deps.reportError("library-home", err));
        },
        render() {
            /* not record-driven: capture stats are Steam's own data (ADR-0022), read from app/library-stats (M10) */
        },
        clear() {},
        uninstall() {
            /* the patch stays until Steam restarts, as before M3.10 */
        },
    };
}
