// Settings: Game sources (ADR-0127, was "Metadata"): where games, Game Info and artwork come from. The sources in use and
// "Add source"; the Add popup is its own window (add-service.tsx).
import { useEffect, useState } from "react";
import { Field, PanelSection } from "@steambrew/client";
import { useSetting } from "../settings";
import { backend, type ProviderStatus } from "../../ports/backend";
import { usePanelContext } from "../context";
import { Blocks, ButtonRow, IconButton, ItemRow } from "../components";
import { ADD_SERVICE_SCALE, AddServiceWindow, LOCAL_STORE_SOURCES, storeOfSource, type Addable, type GameSourceId } from "./add-service";
import { LOCAL_STORE_FLAGS } from "../../third-party/settings/current";

type MetadataServiceId = "steam_store" | "screenscraper" | "igdb" | "vndb" | "steamgriddb" | GameSourceId;

interface MetadataServiceDef extends Addable {
    id: MetadataServiceId;
}

// The Steam mirror first: it needs no setup.
const ALL_METADATA_SERVICES: MetadataServiceDef[] = [
    { id: "steam_store", label: "Steam Store Mirror" },
    { id: "screenscraper", label: "ScreenScraper" },
    { id: "igdb", label: "IGDB" },
    { id: "vndb", label: "VNDB" },
    { id: "steamgriddb", label: "SteamGridDB" },
    // The stores: their installed games, no sign-in (auto-add runs only for a store added here, ADR-0127).
    ...LOCAL_STORE_SOURCES.map(({ id, label }) => ({ id, label })),
];

/** Module-level cache so reopening settings paints immediately without flicker while async status refreshes. */
let cachedStatus: ProviderStatus | null = null;

export function MetadataSection() {
    const ctx = usePanelContext();
    const [services, setServices] = useSetting("services");
    const [status, setStatus] = useState<ProviderStatus | null>(cachedStatus);

    const refresh = () => {
        backend
            .getStatus()
            .then((res) => {
                cachedStatus = res;
                setStatus(res);
            })
            .catch((e) => backend.logEvent("sources", `status read failed: ${String(e?.message ?? e).slice(0, 100)}`));
    };

    useEffect(() => {
        refresh();
    }, []);

    // A service is in use when it is on and, if it needs a key, has one. Nothing is on until the user adds it.
    // While status is loading (null), preserve enabled services so the panel does not flicker on open.
    const isActive = (id: MetadataServiceId): boolean => {
        const store = storeOfSource(id);
        if (store) return (services as unknown as Record<string, unknown>)[LOCAL_STORE_FLAGS[store]] === true;
        if (id === "steam_store") return services.steamStoreEnabled === true;
        if (id === "screenscraper") return services.screenscraperEnabled === true && (status === null || !!status.has_screenscraper);
        if (id === "igdb") return services.igdbEnabled === true && (status === null || !!status.has_twitch);
        if (id === "vndb") return services.vndbEnabled === true;
        return services.steamgriddbEnabled === true && (status === null || !!status.has_sgdb);
    };
    const activeServices = ALL_METADATA_SERVICES.filter((s) => isActive(s.id));
    const availableToAdd = ALL_METADATA_SERVICES.filter((s) => !isActive(s.id));

    const handleRemoveService = (id: MetadataServiceId) => {
        // A store removed: no more auto-add for it; the shortcuts it added stay as they are.
        const store = storeOfSource(id);
        if (store) setServices({ ...services, [LOCAL_STORE_FLAGS[store]]: false });
        else if (id === "steam_store") setServices({ ...services, steamStoreEnabled: false });
        else if (id === "screenscraper") setServices({ ...services, screenscraperEnabled: false });
        else if (id === "igdb") setServices({ ...services, igdbEnabled: false });
        else if (id === "vndb") setServices({ ...services, vndbEnabled: false });
        else setServices({ ...services, steamgriddbEnabled: false });
        backend.logEvent("sources", `${id} removed`);
        ctx.ingest.markStale("services");
    };

    const openAdd = (e?: { currentTarget?: unknown }) => {
        const from = (e?.currentTarget as Element | undefined)?.ownerDocument?.defaultView ?? undefined;
        ctx.dialog.open(<AddServiceWindow title="Add Game Source" options={availableToAdd} onAdded={refresh} />, "Add Game Source", refresh, from, ADD_SERVICE_SCALE);
    };

    return (
        <PanelSection title="Game sources">
            <Blocks>
                {activeServices.length > 0 && (
                    <>
                        {activeServices.map((svc) => (
                            <ItemRow key={svc.id}>
                                <Field label={svc.label}>
                                    <IconButton onClick={() => handleRemoveService(svc.id)} title="Remove">
                                        🗑️
                                    </IconButton>
                                </Field>
                            </ItemRow>
                        ))}
                    </>
                )}
                {availableToAdd.length > 0 && (
                    <ButtonRow
                        label="Add source"
                        description="Connect a source of games, Game Info and artwork"
                        buttonLabel="Add"
                        onClick={openAdd as () => void}
                    />
                )}
            </Blocks>
        </PanelSection>
    );
}
