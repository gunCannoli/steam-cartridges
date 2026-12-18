// ADR-0137 (2026-12-17): Exophase is turned off. www.exophase.com now answers plain requests with a Cloudflare challenge, so
// sign-in and the award lists cannot be read; nothing asks Exophase for anything. Lists the user already linked stay and
// keep showing. The backend's twin is backend/exophase_switch.lua: turn both on together, never one alone.
export const EXOPHASE_ENABLED = false;
