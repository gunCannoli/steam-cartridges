/**
 * LinkSource definitions for the Cartridge page and Game Data editor (ADR-0122). Phase 1: Steam, IGDB, ScreenScraper;
 * RetroAchievements, packs, none. Phase 2 (2026-12-05): a store game (ADR-0117 link, both cards) and Exophase (any game's
 * public achievement page). Each source describes its input fields, 30 s search/preview (`find`) and 60 s save (`save`).
 */
import { asList } from "../../kernel/lists";
import { backend, type AchievementPackInfo, type StoreCandidate } from "../../ports/backend";
import type { PanelContext } from "../context";
import { hashLine, igdbId, ssId, steamChoice, steamQuery, type LinkSource } from "./link-wizard-state";
import { backend as storeBackend } from "../../third-party/backend";
import { pushGame } from "../../third-party/push";
import { pushLinked } from "../../third-party/live-unlocks";
import { LINKABLE_MORE, LINKABLE_STORES, parseStoreKey, storeChoices } from "./store-link";

export function gameDataSources(appid: number, editor: PanelContext["editor"]): LinkSource[] {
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
        fields: [{ label: "IGDB game id", description: "The id on the game's igdb.com page" }],
        parse: (v) => {
            const id = igdbId(v[0] ?? "");
            return id !== undefined ? String(id) : undefined;
        },
        async find(query) {
            const res = await editor.previewIgdb(appid, Number(query));
            if (res.error || !res.game) return { choices: [], error: res.error ?? "IGDB did not return a game." };
            return {
                choices: [{ key: query, label: res.game.title, details: res.game.details }],
            };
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

    return [steam, igdb, screenscraper, storeGameSource(appid)];
}

/**
 * A game installed from a store (Xbox, Epic, GOG, Ubisoft, EA, Battle.net): the shortcut is linked to it (ADR-0117,
 * by "user"), and the store's Game Info, art and achievements are pushed for it. The shortcut itself is not changed.
 */
export function storeGameSource(appid: number): LinkSource {
    return {
        id: "store",
        name: "Store game",
        fields: [{
            label: "Game title",
            description: "A game installed on this PC from Xbox, Epic Games, GOG, Ubisoft Connect, EA app or Battle.net. Leave empty to list them all.",
        }],
        parse: (v) => (v[0] ?? "").trim() || "*",
        async find(query) {
            const res = await storeBackend.storeInstalledGames(true, true, false, "launcher", LINKABLE_MORE).catch(() => undefined);
            if (!res || (res as { error?: string }).error) return { choices: [], error: "The installed games could not be read. Press Retry." };
            const choices = storeChoices(res as Record<string, unknown>, query === "*" ? "" : query, appid);
            if (choices.length === 0) {
                return { choices: [], error: query === "*" ? "No game installed from these stores was found on this PC." : "No installed store game has this title." };
            }
            return { choices };
        },
        async save(choice) {
            const k = parseStoreKey(choice.key);
            if (!k) return { error: "Not a store game." };
            const r = await storeBackend.storeLinkShortcut(appid, k.kind, k.key, "user").catch(() => undefined);
            if (!r?.ok) return { error: "The link could not be saved." };
            // A list linked by hand before (Exophase, RetroAchievements, a pack) gives way to the store's.
            await backend.clearAchievementSource(appid).catch(() => undefined);
            if (k.kind === "xbox" || k.kind === "epic") await pushGame(appid);
            else pushLinked(k.kind, appid);
            return { message: `Linked to ${choice.label} (${LINKABLE_STORES[k.kind]}). Its Game Info and achievements arrive in a moment.` };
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
            return { message: `Linked to ${res.title ?? choice.label} on Exophase (${res.total ?? 0} achievements).` };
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

    const store = storeGameSource(appid);
    return safePacks.length > 0 ? [ra, exophase, store, pack, none] : [ra, exophase, store, none];
}
