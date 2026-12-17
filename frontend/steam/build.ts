// The Steam client build, read without waiting for anything: Steam puts it in its windows' user agent
// ("Valve Steam Client/default/1797451042"). No import: tested in Node.

export function steamBuild(userAgent: string | undefined = globalThis.navigator?.userAgent): string | undefined {
    return /Valve Steam [^/]+\/[^/]*\/(\d{6,})/.exec(userAgent ?? "")?.[1];
}
