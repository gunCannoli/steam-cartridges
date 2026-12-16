import { describe, it } from "node:test";
import assert from "node:assert/strict";

import { vndbChoice, vndbId, vndbQuery } from "../frontend/settings/game-editor/link-wizard-state.ts";
import { isFallbackMetadata } from "../frontend/kernel/record.ts";
import { hasGameSource } from "../frontend/domain/game-source.ts";
import { isServiceAllowed, isServiceAllowedByAutoMode } from "../frontend/domain/routing/policy.ts";
import { webCanAnswer } from "../frontend/domain/sync-scope.ts";
import { visibleMedia } from "../frontend/domain/community-media.ts";
import { matchesFilter, proposalLines } from "../frontend/domain/library-setup.ts";

describe("VNDB frontend integration", () => {
    it("parses numeric, prefixed, and URL VNDB IDs", () => {
        assert.equal(vndbId("2002"), 2002);
        assert.equal(vndbId("v2002"), 2002);
        assert.equal(vndbId("V97"), 97);
        assert.equal(vndbId("https://vndb.org/v2002"), 2002);
        assert.equal(vndbId("https://vndb.org/v2002/chars"), 2002);
        assert.equal(vndbId("0"), undefined);
        assert.equal(vndbId("-5"), undefined);
        assert.equal(vndbId("Steins;Gate"), undefined);

        assert.equal(vndbQuery("v1"), "v1");
        assert.equal(vndbQuery("S"), undefined);
        assert.equal(vndbQuery("Clannad"), "Clannad");
    });

    it("formats VNDB LinkChoice entries", () => {
        const choice = vndbChoice({
            vndb_id: 2002,
            name: "STEINS;GATE",
            year: 2009,
            platforms: ["Windows", "Nintendo Switch"],
        });
        assert.equal(choice.key, "2002");
        assert.equal(choice.label, "STEINS;GATE");
        assert.equal(choice.details, "2009 · Windows, Nintendo Switch · VNDB v2002");
    });

    it("recognizes vndb_id as non-fallback metadata and a valid game source", () => {
        assert.equal(isFallbackMetadata({ appid: 1, title: "Steins;Gate", vndb_id: 2002 }), false);
        assert.equal(hasGameSource({ metadata: { vndb_id: 2002 } }, false), true);
        assert.equal(hasGameSource({ linked: { source: "vndb", id: 2002 }, metadata: {} }, false), true);
    });

    it("allows vndb across Auto Mode categories and respects routing rules", () => {
        assert.equal(isServiceAllowedByAutoMode("vndb", "pc"), true);
        assert.equal(isServiceAllowedByAutoMode("vndb", "retroarch"), true);
        assert.equal(isServiceAllowedByAutoMode("vndb", "console_emulator"), true);

        const rules = [
            { id: "r1", name: "Exclude VNDB", service: "vndb", action: "exclude" as const, conditionType: "game_name" as const, pattern: "Hollow" },
        ];
        assert.equal(isServiceAllowed("vndb", 3000000001, "Hollow Knight", [], rules, true, { category: "pc" }), false);
        assert.equal(isServiceAllowed("vndb", 3000000002, "Steins;Gate", [], rules, true, { category: "pc" }), true);
    });

    it("tracks vndbEnabled in webCanAnswer", () => {
        assert.equal(webCanAnswer({ igdbEnabled: false, screenscraperEnabled: false, vndbEnabled: false }, { igdb: false, screenscraper: false }), false);
        assert.equal(webCanAnswer({ igdbEnabled: false, screenscraperEnabled: false, vndbEnabled: true }, { igdb: false, screenscraper: false }), true);
    });

    it("renders VNDB screenshots and artworks in visibleMedia", () => {
        const items = visibleMedia(
            {
                vndb_id: 2002,
                items: [
                    { kind: "screenshot", source: "vndb", url: "https://t.vndb.org/sf/31/251231.jpg", width: 1920, height: 1080 },
                    { kind: "artwork", source: "vndb", url: "https://t.vndb.org/cv/19/77819.jpg", width: 786, height: 1125 },
                    { kind: "screenshot", source: "epic", url: "https://example.com/epic.jpg" },
                ],
            },
            { trailers: true, artworks: true, manuals: true },
        );
        assert.equal(items.length, 3);
        assert.equal(items[0]?.source, "epic");
        assert.equal(items[1]?.source, "vndb");
    });

    it("formats VNDB setup proposals and matches metadata filter", () => {
        const lines = proposalLines({ vndb_id: 97, vndb_name: "Saya no Uta", year: 2003 });
        assert.deepEqual(lines, ["VNDB: Saya no Uta (2003)"]);
        assert.equal(matchesFilter({ status: "proposed", proposal: { vndb_id: 97, vndb_name: "Saya no Uta" } }, "metadata"), true);
    });
});
