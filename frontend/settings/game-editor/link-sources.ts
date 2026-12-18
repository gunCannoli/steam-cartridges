/**
 * LinkSource definitions for the Cartridge page and Game Data editor (ADR-0122). Phase 1: Steam, IGDB, ScreenScraper;
 * RetroAchievements, packs, none. Phase 2 (2026-12-05): a store game (ADR-0117 link, both cards) and Exophase (any game's
 * public achievement page). Each source describes its input fields, 30 s search/preview (`find`) and 60 s save (`save`).
 */
import { asList } from "../../kernel/lists";
import { backend, type AchievementPackInfo, type StoreCandidate } from "../../ports/backend";
import type { PanelContext } from "../context";
import { hashLine, igdbChoice, igdbId, igdbQuery, ssId, steamChoice, steamQuery, vndbChoice, vndbId, vndbQuery, type LinkChoice, type LinkSource } from "./link-wizard-state";
import { backend as storeBackend } from "../../third-party/backend";
import { pushGame } from "../../third-party/push";
import { pushLinked } from "../../third-party/live-unlocks";
import { EXOPHASE_ENABLED } from "../../third-party/exophase-switch";
import { LINKABLE_MORE, LINKABLE_STORES, achievementAdvice, memoAge, ownedXboxChoices, parseStoreKey, settleWithin, storeChoices, storeEmptyMessage, storeHasMetadata } from "./store-link";

/**
 * How long the store search waits for a fresh installed-games list: with a list remembered from an earlier read, a short wait
 * then that list; with none, a bit less than the window's own 30 s so the message says what happened.
 */
const LIVE_WAIT_WITH_MEMO_MS = 8_000;
const LIVE_WAIT_MS = 25_000;
const SIDE_CALL_MS = 5_000;

/** `stores`: the linkable store kinds to list after Steam, IGDB and ScreenScraper (store-link.dropdownStores). */
export function gameDataSources(appid: number, editor: PanelContext["editor"], stores: readonly string[] = []): LinkSource[] {
    const steam: LinkSource = {
        id: "steam",
        name: "Steam",
        fields: [{
            label: "Steam game title, app ID or store link",
            description: "A title, or the number in the game's store address (store.steampowered.com/app/…) for a game Steam's search does not list",
        }],
        parse: (v) => steamQuery(v[0] ?? ""),
        async find(query) {
            const res = await editor.search(query);
            if (res.error) {
                return {
                    choices: [],
                    error: res.error === "offline"
                        ? "Steam's store did not answer. Check your connection and press Retry."
                        : res.error,
                };
            }
            const candidates = asList<StoreCandidate>(res.candidates);
            if (candidates.length === 0) return { choices: [], error: "No Steam game has this title or app ID." };
            return { choices: candidates.map((c) => steamChoice(c)) };
        },
        async save(choice) {
            const res = await editor.link(appid, Number(choice.key), choice.label);
            return res.error ? { error: res.error } : { message: `Linked to ${choice.label}.` };
        },
    };

    const igdb: LinkSource = {
        id: "igdb",
        name: "IGDB",
        fields: [{ label: "IGDB game title or id", description: "A title, or the id on the game's igdb.com page" }],
        parse: (v) => igdbQuery(v[0] ?? ""),
        async find(query) {
            const id = igdbId(query);
            const byId: LinkChoice[] = [];
            let idError: string | undefined;
            if (id !== undefined) {
                const res = await editor.previewIgdb(appid, id);
                if (res.game) byId.push({ key: String(id), label: res.game.title, details: [res.game.details, `IGDB #${id}`].filter(Boolean).join(" · ") });
                else idError = res.error;
                if (query.length < 2) return { choices: byId, error: res.game ? undefined : (idError ?? "IGDB did not return a game.") };
            }
            // A number can be a title too ("1942"): the game with that id first, then the games with that name.
            const found = await editor.searchIgdb(query);
            const choices = [...byId, ...found.candidates.map(igdbChoice).filter((c) => c.key !== byId[0]?.key)];
            if (choices.length === 0) return { choices, error: found.error ?? "No IGDB game has this title or id." };
            return { choices };
        },
        async save(choice) {
            const res = await editor.linkIgdb(appid, Number(choice.key), choice.label);
            return res.error ? { error: res.error } : { message: `Linked to IGDB game #${choice.key} (${choice.label}).` };
        },
    };

    const screenscraper: LinkSource = {
        id: "screenscraper",
        name: "ScreenScraper",
        fields: [{ label: "ScreenScraper game id or page address", description: "The id or screenscraper.fr address (…gameid=1234)" }],
        parse: (v) => {
            const id = ssId(v[0] ?? "");
            return id !== undefined ? String(id) : undefined;
        },
        async find(query) {
            const res = await editor.previewScreenscraper(appid, Number(query));
            if (res.error || !res.game) return { choices: [], error: res.error ?? "ScreenScraper did not return a game." };
            return {
                choices: [{ key: query, label: res.game.title, details: res.game.details }],
            };
        },
        async save(choice) {
            const res = await editor.linkScreenscraper(appid, Number(choice.key), choice.label);
            return res.error ? { error: res.error } : { message: `Linked to ScreenScraper game #${choice.key} (${choice.label}).` };
        },
    };

    const vndb: LinkSource = {
        id: "vndb",
        name: "VNDB",
        fields: [{ label: "VNDB title, ID or URL", description: "A title, v2002, or the vndb.org/v… page address" }],
        parse: (v) => vndbQuery(v[0] ?? ""),
        async find(query) {
            const id = vndbId(query);
            const byId: LinkChoice[] = [];
            let idError: string | undefined;
            if (id !== undefined) {
                const res = await editor.previewVndb(appid, id);
                if (res.game) byId.push({ key: String(id), label: res.game.title, details: [res.game.details, `VNDB v${id}`].filter(Boolean).join(" · ") });
                else idError = res.error;
                if (query.length < 2 || /^https?:\/\//i.test(query) || /^v\d+$/i.test(query)) {
                    return { choices: byId, error: res.game ? undefined : (idError ?? "VNDB did not return an entry.") };
                }
            }
            const found = await editor.searchVndb(query);
            const choices = [...byId, ...found.candidates.map(vndbChoice).filter((c) => c.key !== byId[0]?.key)];
            if (choices.length === 0) return { choices, error: found.error ?? "No VNDB entry has this title or id." };
            return { choices };
        },
        async save(choice) {
            const res = await editor.linkVndb(appid, Number(choice.key), choice.label);
            return res.error ? { error: res.error } : { message: `Linked to VNDB v${choice.key} (${choice.label}).` };
        },
    };

    return [steam, igdb, screenscraper, vndb, ...stores.map((k) => storeGameSource(appid, k))];
}

/**
 * One store's game source (ADR-0117 link, ADR-0129): the shortcut is linked to a game of that store by hand, and the store's
 * Game Info, art and achievements are pushed for it; the shortcut itself is not changed. The popup lists the games installed
 * on this PC, and for Xbox also the ones the signed-in account owns but has not installed. It says what the game's achievements
 * need (a sign-in, or Exophase) only when that is not set yet.
 */
export function storeGameSource(appid: number, kind: string): LinkSource {
    const name = LINKABLE_STORES[kind] ?? kind;
    return {
        id: `store:${kind}`,
        name,
        local: true,
        fields: [{
            label: "Game title",
            description: kind === "xbox"
                ? "A game installed on this PC, or one your signed-in Xbox account owns. Leave empty to list them all."
                : `A game installed on this PC from ${name}. Leave empty to list them all.`,
        }],
        parse: (v) => (v[0] ?? "").trim() || "*",
        async find(query) {
            const q = query === "*" ? "" : query;
            // Read from this PC, never from the store's servers: a slow answer means the plugin's backend is busy.
            const remembered = storeBackend.lastInstalled(kind);
            const live = storeBackend.storeInstalledGames(true, false, LINKABLE_MORE)
                .then((r) => (r && !(r as { error?: string }).error ? r : undefined));
            let res: Record<string, unknown> | undefined = await settleWithin(live, remembered ? LIVE_WAIT_WITH_MEMO_MS : LIVE_WAIT_MS);
            let staleNote: string | undefined;
            if (!res && remembered) {
                res = { [kind]: remembered.games };
                staleNote = `Listed from the read of ${memoAge(remembered.at, Date.now())}: Steam Cartridges is busy and did not answer in time. A game installed since then shows after Retry.`;
                void storeBackend.storeLogLine("warn", `[link] ${kind} search: installed-games read slow or failed; used the list remembered (${remembered.games.length} games)`).catch(() => undefined);
            }
            if (!res) {
                void storeBackend.storeLogLine("warn", `[link] ${kind} search: installed-games read slow or failed; nothing remembered`).catch(() => undefined);
                return { choices: [], error: `${name}'s installed games are read from this PC, not from ${name}'s servers, and Steam Cartridges is busy right now. Press Retry in a moment.` };
            }
            const totalInstalled = storeChoices(res, "", appid, 999, kind).length;
            const choices = storeChoices(res, q, appid, 30, kind);
            const accounts = await settleWithin(storeBackend.storeAccounts(), SIDE_CALL_MS);
            let note = [staleNote, achievementAdvice(kind, accounts)].filter(Boolean).join("\n") || undefined;
            if (kind === "xbox") {
                if (accounts?.xbox?.signed_in === true) {
                    const owned = await settleWithin(storeBackend.storeOwnedXbox(), LIVE_WAIT_WITH_MEMO_MS);
                    const taken = new Set(choices.map((c) => c.key));
                    choices.push(...ownedXboxChoices(owned, q, taken));
                    if (owned?.error) note = [`Your Xbox library could not be read (${owned.error}); only installed games are listed.`, note].filter(Boolean).join("\n");
                } else {
                    note = ["Only installed games are listed: sign in to Xbox (Settings › Achievements › Add source) to also search the games your account owns.", note].filter(Boolean).join("\n");
                }
            }
            if (choices.length === 0) {
                void storeBackend.storeLogLine("info", `[link] ${kind} search: 0 matches (installed=${totalInstalled}, query-empty=${q === ""})`).catch(() => undefined);
                const none = storeEmptyMessage(kind, q, totalInstalled);
                return { choices: [], error: [none, note].filter(Boolean).join("\n") };
            }
            return { choices, note };
        },
        async save(choice) {
            const k = parseStoreKey(choice.key);
            if (!k) return { error: "Not a store game." };
            let saveErr: unknown;
            const r = await storeBackend.storeLinkShortcut(appid, k.kind, k.key, "user").catch((e) => {
                saveErr = e;
                return undefined;
            });
            if (!r?.ok) {
                const msg = saveErr ? String((saveErr as Error)?.message ?? saveErr) : "";
                if (/timeout/i.test(msg)) {
                    return { error: "Steam Cartridges was busy and did not answer in time. Press Retry in a moment." };
                }
                return { error: "The link could not be saved." };
            }
            // A list linked by hand before (Exophase, RetroAchievements, a pack) gives way to the store's.
            await backend.clearAchievementSource(appid).catch(() => undefined);
            if (k.kind === "xbox") await pushGame(appid);
            else pushLinked(k.kind, appid);
            const advice = achievementAdvice(k.kind, await storeBackend.storeAccounts().catch(() => undefined));
            if (storeHasMetadata(k.kind)) {
                return { message: [`Linked to ${choice.label} (${LINKABLE_STORES[k.kind]}). Its Game Info and achievements arrive in a moment.`, advice].filter(Boolean).join(" ") };
            }
            const extra = advice
                ? `${advice} For Game Info and artwork, link Steam, IGDB or ScreenScraper.`
                : "Its achievements arrive in a moment. For Game Info and artwork, link Steam, IGDB or ScreenScraper.";
            return { message: `Linked to ${choice.label} (${LINKABLE_STORES[k.kind]}). ${extra}` };
        },
    };
}

export function achievementSources(appid: number, packs: AchievementPackInfo[]): LinkSource[] {
    const safePacks = asList<AchievementPackInfo>(packs);

    const ra: LinkSource = {
        id: "ra",
        name: "RetroAchievements",
        fields: [{ label: "RetroAchievements game: URL or id", description: "The retroachievements.org/game/… address or its number" }],
        parse: (v) => {
            const t = (v[0] ?? "").trim();
            return /\d+/.test(t) ? t : undefined;
        },
        async find(query) {
            const res = await backend.previewAchievementSource(appid, query);
            if (!res.ok || res.error) return { choices: [], error: res.error ?? "Could not look up that RetroAchievements game." };
            const details = [res.console, res.total !== undefined ? `${res.total} achievements` : undefined]
                .filter(Boolean)
                .join(" · ");
            return {
                choices: [{
                    key: String(res.game_id ?? query),
                    label: res.title || `RetroAchievements #${query}`,
                    details,
                    warning: hashLine(res.hash_status),
                }],
            };
        },
        async save(choice) {
            const res = await backend.setAchievementSource(appid, "ra", choice.key);
            if (res.error) return { error: res.error };
            return { message: `Linked to ${res.title ?? "RetroAchievements"} (${res.total ?? 0} achievements).` };
        },
    };

    const exophase: LinkSource = {
        id: "exophase",
        name: "Exophase",
        fields: [{
            label: "Game title, or its exophase.com page address",
            description: "Any platform. Exophase gives the list, icons and rarity; unlocks are not tracked, so every achievement shows locked.",
        }],
        parse: (v) => (v[0] ?? "").trim() || undefined,
        async find(query) {
            const res = await backend.previewExophaseSource(appid, query);
            if (!res.ok || res.error) return { choices: [], error: res.error ?? "Exophase did not answer. Press Retry." };
            return { choices: asList<{ url: string; title: string; details?: string }>(res.choices).map((c) => ({ key: c.url, label: c.title, details: c.details })) };
        },
        async save(choice) {
            const res = await backend.setAchievementSource(appid, "exophase", choice.key);
            if (res.error) return { error: res.error };
            // 0.8.1: the player's unlocks are read on the Link (their Exophase profile, or Xbox Live for an Xbox page).
            const unlocked = typeof res.unlocked === "number" && res.unlocked > 0 ? `, ${res.unlocked} unlocked` : "";
            return { message: `Linked to ${res.title ?? choice.label} on Exophase (${res.total ?? 0} achievements${unlocked}).` };
        },
    };

    const pack: LinkSource = {
        id: "pack",
        name: "Achievement pack",
        fields: [],
        parse: () => "list",
        async find() {
            const choices = safePacks.map((p) => ({
                key: p.id,
                label: `${p.id} (${p.count} achievements)`,
            }));
            return choices.length ? { choices } : { choices: [], error: "No achievement packs found." };
        },
        async save(choice) {
            const res = await backend.setAchievementSource(appid, "pack", choice.key);
            return res.error ? { error: res.error } : { message: `Using achievement pack ${choice.key} (${res.total ?? 0} achievements).` };
        },
    };

    const none: LinkSource = {
        id: "none",
        name: "No achievements",
        fields: [],
        parse: () => "none",
        async find() {
            return {
                choices: [{
                    key: "none",
                    label: "Mark this game as having no achievements",
                    details: "Achievement detection will stay off for this game until you retry it.",
                }],
            };
        },
        async save() {
            const res = await backend.setAchievementSource(appid, "none");
            return res.error ? { error: res.error } : { message: "Marked as having no achievements." };
        },
    };

    // A store game is linked from the Game data source card (one entry per store, ADR-0129), not from here.
    // ADR-0137: Exophase is off, so it is not offered (a list linked before keeps showing).
    const exo = EXOPHASE_ENABLED ? [exophase] : [];
    return safePacks.length > 0 ? [ra, ...exo, pack, none] : [ra, ...exo, none];
}
