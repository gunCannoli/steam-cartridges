import { call } from "../ports/transport";
import { parseInstalledMemo, rememberInstalled, type InstalledMemo, type InstalledMemoEntry } from "../settings/game-editor/store-link";

/** Calls nobody waits for: the host runs one call at a time, so a page the user opens goes first only when these are queued, not running. */
const BACKGROUND_CALLS = new Set(["StoreLogReport", "StoreGameData", "StoreLogLine"]);

/** Small disk reads an open page waits for (Properties > Cartridge): before anything else that is queued. */
const VIEW_CALLS = new Set(["StoreShortcutLink"]);

async function rawCall<R>(name: string, payload: object): Promise<R> {
  return call<R>(name, payload as Record<string, unknown>, BACKGROUND_CALLS.has(name) ? { lane: "background" } : VIEW_CALLS.has(name) ? { lane: "view" } : {});
}

const failedCalls = new Set<string>();

/** One call to the backend. A call that fails (no backend, bad answer) leaves one `[ui]` line per method in the log file. */
/**
 * Guardrail 26 (0.3.0): read-only calls that are already running with the same payload share that answer. The settings panel
 * mounts more than once and the sync ticks too, and each store scan reads the registry and every launcher's files (8thhood's
 * log: two scans at the same second, 533 and 959 ms). Writes are never shared.
 */
const SHARED_READS = new Set(["StoreInstalledGames", "StoreAccounts", "StoreHealPlan"]);
const inFlight = new Map<string, Promise<unknown>>();

export function callBackend<R>(name: string, payload: object = {}): Promise<R> {
  if (!SHARED_READS.has(name)) return callBackendOnce<R>(name, payload);
  const key = name + " " + JSON.stringify(payload);
  const running = inFlight.get(key);
  if (running) return running as Promise<R>;
  const p = callBackendOnce<R>(name, payload).finally(() => inFlight.delete(key));
  inFlight.set(key, p);
  return p;
}

async function callBackendOnce<R>(name: string, payload: object = {}): Promise<R> {
  try {
    return await rawCall<R>(name, payload);
  } catch (err) {
    if (name !== 'StoreLogLine' && !failedCalls.has(name)) {
      failedCalls.add(name);
      const why = String((err as any)?.message ?? err).slice(0, 120);
      void rawCall('StoreLogLine', { level: 'warn', text: `backend call ${name} failed: ${why}` }).catch(() => undefined);
    }
    throw err;
  }
}

/**
 * The last installed-games list each store answered, kept for when the backend is too busy to answer (Mohamed Hany's log,
 * 2026-12-18: an hour of 45 s waits; the Link window said "check your connection" for a list read from this PC). In memory, and
 * in localStorage so it is there after a Steam restart too. Keys and titles only.
 */
const INSTALLED_MEMO_KEY = "steam-cartridges.installed-memo";
let installedMemo: InstalledMemo | undefined;

function memo(): InstalledMemo {
    if (!installedMemo) {
        try { installedMemo = parseInstalledMemo(globalThis.localStorage?.getItem(INSTALLED_MEMO_KEY)); } catch { installedMemo = {}; }
    }
    return installedMemo;
}

function remember(res: unknown, asked: string[]): void {
    const next = rememberInstalled(memo(), res, Date.now(), asked);
    if (next === installedMemo) return;
    installedMemo = next;
    try { globalThis.localStorage?.setItem(INSTALLED_MEMO_KEY, JSON.stringify(next)); } catch { /* storage full or refused: memory still has it */ }
}

/** An installed Epic or Xbox game (backend store_service.installed_games). */
export interface InstalledStoreGame {
  /** Epic AppName or Xbox package family name. */
  key: string;
  title: string;
  /** The shortcut appid when the library already has one for it. */
  inLibrary?: number;
  /** Set when that shortcut matched by name only (one made by hand): its name (ADR-0070). */
  inLibraryAs?: string;
  /** Auto-add (or the panel's Add) made a shortcut for it before: auto-add never adds it again (ADR-0070). */
  autoAdded?: boolean;
  /** How a shortcut for it is set up; absent when it cannot be (no Epic launcher found). */
  launch?: { exe: string; start_dir: string; launch_options: string };
  /** Not a game (demo, tool, launcher, an Xbox app such as Xbox Insider Hub): "Hide demos and software" skips it. */
  noise?: boolean;
  /** Why the backend marked it (Xbox: "catalog-app", "system-package"). */
  noiseWhy?: string;
  /** Owned Xbox games: how the user's own shortcut for it was found ("name" or "title-id"; with inLibraryAs). */
  matchedBy?: string;
}

/** What the push sends to steam-cartridges for one copy (backend store_service.game_data, ADR-0067). */
export interface StoreGameData {
  copy?: { kind: 'epic' | 'xbox'; title?: string } | null;
  metadata?: Record<string, unknown>;
  media?: unknown[];
  achievements?: { source: string; key: string; title?: string; achievements: unknown[]; unlocks: Record<string, number> };
  error?: string;
}

export const backend = {
  storeAccounts: () => callBackend<{ epic: { found: boolean; private: boolean }; xbox: { signed_in: boolean; expired?: boolean; gamertag?: string }; gog?: { signed_in: boolean; expired?: boolean }; ubisoft?: { signed_in: boolean; expired?: boolean; launcher?: boolean }; exophase?: { configured: boolean; username?: string; services?: string[] } }>("StoreAccounts"),
  /** Phase 11: GOG's and Ubisoft's sign-ins, and their achievements. The Ubisoft password is passed on once, never kept. */
  gogSignInUrl: () => callBackend<{ url: string }>("GogSignInUrl"),
  gogSignInFinish: (url: string) => callBackend<{ ok: boolean; error?: string }>("GogSignInFinish", { url }),
  gogSignOut: () => callBackend<{ ok: boolean }>("GogSignOut"),
  ubisoftSignIn: (email: string, password: string) => callBackend<{ ok?: boolean; two_factor?: boolean; ticket?: string; error?: string; reason?: string; launcher?: boolean }>("UbisoftSignIn", { email, password }),
  ubisoftSignIn2fa: (ticket: string, code: string) => callBackend<{ ok?: boolean; error?: string; reason?: string; launcher?: boolean }>("UbisoftSignIn2fa", { ticket, code }),
  ubisoftSignOut: () => callBackend<{ ok: boolean }>("UbisoftSignOut"),
  storeUbisoftAchievements: (appid: number) => callBackend<{ set?: unknown; reason?: string }>("StoreUbisoftAchievements", { appid }),
  /** Exophase public profile: achievements for EA & Battle.net, and fallback for Xbox, Epic, GOG & Ubisoft. */
  exophaseSetUser: (username: string) => callBackend<{ ok: boolean; username?: string; services?: string[]; error?: string }>("ExophaseSetUser", { username }),
  exophaseClearUser: () => callBackend<{ ok: boolean }>("ExophaseClearUser"),
  /** ADR-0123: rarity for one emulator trophy list from Exophase's public pages (no account); ok=false with a reason when none. */
  exophaseRarity: (req: { title: string; alt_title?: string; platform: string; achievements: { id: string; name: string }[] }) =>
    callBackend<{ ok: boolean; rarity?: Record<string, number>; matched?: number; total?: number; cached?: boolean; reason?: string }>("ExophaseRarity", req),
  storeEaAchievements: (appid: number) => callBackend<{ set?: unknown; reason?: string }>("StoreEaAchievements", { appid }),
  storeBattlenetAchievements: (appid: number) => callBackend<{ set?: unknown; reason?: string }>("StoreBattlenetAchievements", { appid }),
  storeMoreShortcuts: (id: string) => callBackend<{ appids: number[] }>("StoreMoreShortcuts", { id }),
  /** Phase 12: the tester report (counts, yes/no, statuses, this session's tagged log lines). */
  /** Writes the [report] block (full: at start-up) or the settings line (a change) into the plugin's log file. */
  storeIconCache: (appid: number) => callBackend<{ entries: Record<string, string> }>("StoreIconCache", { appid }),
  storeIconCachePut: (appid: number, entries: Record<string, string>) => callBackend<{ kept: number; entries?: Record<string, string> }>("StoreIconCachePut", { appid, entries }),
  storeLogLine: (level: "info" | "warn" | "error", text: string) => callBackend<{ ok: boolean }>("StoreLogLine", { level, text }),
  storeLogReport: (settings: Record<string, boolean | number>, full: boolean, part?: "base" | "stores" | `store:${string}`) => callBackend<{ lines: number }>("StoreLogReport", { settings, full, part }),
  /** ADR-0129: the signed-in Xbox account's PC games not installed here, for the Cartridge page's link popup only. */
  storeOwnedXbox: () => callBackend<{ games: { key: string; title: string; inLibraryAs?: string }[]; signedIn: boolean; error?: string }>("StoreOwnedXbox"),
  /** The last installed-games list one store answered this or an earlier session, or undefined. */
  lastInstalled: (kind: string): InstalledMemoEntry | undefined => memo()[kind],
  storeInstalledGames: (allowXbox: boolean = true, allowEpic: boolean = false, more: string[] = []) =>
    callBackend<{
      epic: InstalledStoreGame[];
      xbox: InstalledStoreGame[];
      uninstalled?: { epic: Array<{ key: string; appid: number; title: string }>; xbox: Array<{ key: string; appid: number; title: string }> };
      epicLauncher?: boolean;
      epicOn?: boolean;
    } & Record<string, any>>("StoreInstalledGames", { allowXbox, allowEpic, more }).then((res) => {
        remember(res, [...(allowXbox ? ["xbox"] : []), ...(allowEpic ? ["epic"] : []), ...more]);
        return res;
      }),
  /** ADR-0109: the shortcuts auto-add made for one store that are still in the library. */
  storeAddedShortcuts: (kind: string) => callBackend<{ shortcuts: { appid: number; title: string }[] }>("StoreAddedShortcuts", { kind }),
  xboxSignInStart: () => callBackend<{ ok: boolean; user_code: string; verification_uri: string; device_code: string; interval: number; expires_in: number }>("XboxSignInStart"),
  xboxSignInPoll: (device_code: string) => callBackend<{ status: string; gamertag?: string; error?: string }>("XboxSignInPoll", { device_code }),
  xboxSignOut: () => callBackend<{ ok: boolean }>("XboxSignOut"),
  storeEpicLaunchShortcuts: () => callBackend<{ appids: number[] }>("StoreEpicLaunchShortcuts"),
  storeRunning: (appid: number) => callBackend<{ store: boolean; kind?: string; running?: boolean }>("StoreRunning", { appid }),
  storeXboxRepairs: () => callBackend<{ repairs: { appid: number; title?: string; exe: string; start_dir: string; launch_options?: string }[] }>("StoreXboxRepairs"),
  storeLibraryCopies: (allowEpic: boolean, allowXbox: boolean) => callBackend<{ copies: { appid: number; kind: 'epic' | 'xbox' }[] }>("StoreLibraryCopies", { allowEpic, allowXbox }),
  storeGameData: (appid: number, allowEpic: boolean, allowXbox: boolean, achievements: boolean, metadata: boolean = true) =>
    callBackend<StoreGameData>("StoreGameData", { appid, allowEpic, allowXbox, achievements, metadata }),
  /** Phase 8 (EXPERIMENTAL): the shortcuts that run a GOG game, and one's unlocks from Galaxy's database. */
  storeGogShortcuts: () => callBackend<{ appids: number[] }>("StoreGogShortcuts"),
  storeGogAchievements: (appid: number) => callBackend<{ set?: unknown; reason?: string }>("StoreGogAchievements", { appid }),
  storeEpicPrelaunch: (appid: number, heldAt: number) => callBackend<{ epic?: boolean; closed?: boolean; reason?: string }>("StoreEpicPrelaunch", { appid, heldAt }),
  storeEpicReap: (appid: number, act: "start" | "tick" | "stop") => callBackend<{ active?: boolean; phase?: string; reason?: string }>("StoreEpicReap", { appid, act }),
  storeAutoAdded: (kind: string, key: string, appid: number, title: string) => callBackend<{ ok: boolean }>("StoreAutoAdded", { kind, key, appid, title }),
  /** The plugin removed a shortcut it made: it leaves the made-by-this-plugin list (auto_added_store.forget_made). */
  storeShortcutRemoved: (appid: number) => callBackend<{ ok: boolean }>("StoreShortcutRemoved", { appid }),
  storeHealPlan: () => callBackend<{ candidates?: HealCandidate[]; reason?: string }>("StoreHealPlan", {}),
  storeHealBackup: (entries: HealCandidate[]) => callBackend<{ ok: boolean }>("StoreHealBackup", { entries }),
  storeHealState: () => callBackend<{ version: number; at?: number; removed?: number }>("StoreHealState", {}),
  storeHealDone: (version: number, removed: number) => callBackend<{ ok: boolean }>("StoreHealDone", { version, removed }),
  /** ADR-0117: link a user's own shortcut to the store game it matches (its data then comes from that store). */
  storeLinkShortcut: (appid: number, kind: string, key: string, by: string) => callBackend<{ ok: boolean }>("StoreLinkShortcut", { appid, kind, key, by }),
  /** The store game a shortcut is linked to (ADR-0117; by "user" from the Cartridge page). */
  storeShortcutLink: (appid: number) => callBackend<{ link?: { kind: string; key: string; by?: string } | null }>("StoreShortcutLink", { appid }),
  storeUnlinkShortcut: (appid: number) => callBackend<{ ok: boolean }>("StoreUnlinkShortcut", { appid }),
  /** ADR-0107: Install for a not-installed store game opens the store's page. */
  storeInstallAction: (appid: number) => callBackend<{ ok: boolean; via: string; kind?: string }>("StoreInstallAction", { appid }),
  /** Tier 2: the Xbox PC games the player owns, not installed and not in the library yet. */
};

/** ADR-0118: a shortcut this plugin made for an Xbox game that is not installed (store_service.heal_plan). */
export interface HealCandidate {
  appid: number;
  kind: string;
  key: string;
  title: string;
  recorded_title?: string;
  exe: string;
  start_dir: string;
  launch_options: string;
}
