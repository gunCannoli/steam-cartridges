// A boundary around a Steam component that the plugin places itself. Steam can change what such a component expects; a render error
// would then reach Steam's own boundary and take the whole section (or page) with it. Here it costs that one element: the
// fallback is drawn instead, and the error is reported once per mount.
import { Component, type ReactNode } from "react";

interface Props {
    fallback: ReactNode;
    onError: (err: unknown) => void;
    children?: ReactNode;
}

export class SteamPartBoundary extends Component<Props, { failed: boolean }> {
    override state = { failed: false };

    static getDerivedStateFromError(): { failed: boolean } {
        return { failed: true };
    }

    override componentDidCatch(error: unknown): void {
        try {
            this.props.onError(error);
        } catch {
            /* reporting never throws inside a boundary */
        }
    }

    override render(): ReactNode {
        return this.state.failed ? this.props.fallback : this.props.children;
    }
}
