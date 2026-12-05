// Settings: Third-Party Stores (below General). Three core toggles, all default on:
// autoAddInstalled, muteStoreNotifications, skipOnSteam.
// enhanceOwnShortcuts and hideNoise are always on by default without cluttering the panel.
import { PanelSection } from "@steambrew/client";
import { useSetting } from "../settings";
import { Blocks, ToggleRow } from "../components";

export function ThirdPartyStoresSection() {
    const [autoAdd, setAutoAdd] = useSetting("autoAddInstalled");
    const [muteStores, setMuteStores] = useSetting("muteStoreNotifications");
    const [skipOnSteam, setSkipOnSteam] = useSetting("skipOnSteam");

    return (
        <PanelSection title="Third-Party Stores">
            <Blocks>
                <>
                    <ToggleRow
                        label="Auto add games"
                        description="Installed store games join a collection per store; uninstalled games leave the library"
                        value={autoAdd !== false}
                        onChange={setAutoAdd}
                    />
                    <ToggleRow
                        label="Mute Steam notifications while playing"
                        description="Store games show their own toast, not Steam's"
                        value={muteStores !== false}
                        onChange={setMuteStores}
                    />
                    <ToggleRow
                        label="Skip games already on Steam"
                        description="Do not auto-add a store game you already have in your Steam library"
                        value={skipOnSteam !== false}
                        onChange={setSkipOnSteam}
                    />
                </>
            </Blocks>
        </PanelSection>
    );
}
