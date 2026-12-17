/**
 * Pure retry-backoff state for Steam module lookups (ADR-0124, ADR-0136).
 * Failed lookups are retried with exponential backoff instead of being cached as undefined forever. Steam loads its code within
 * the first minutes: something still missing after SETTLED_ATTEMPTS is gone from this build, and each retry walks every export
 * on Steam's main thread, so from then on it is asked rarely.
 */

export interface MissRecord {
  attempts: number;
  nextTryAt: number;
}

const BASE_BACKOFF_MS = 1_000;
const MAX_BACKOFF_MS = 30_000;
/** About two and a half minutes of misses. */
export const SETTLED_ATTEMPTS = 9;
export const SETTLED_BACKOFF_MS = 15 * 60_000;

/** Exponential backoff in ms for 1-based miss attempt `attempts`: up to 30 s, then every 15 minutes. */
export function computeBackoffMs(attempts: number): number {
  if (attempts >= SETTLED_ATTEMPTS) return SETTLED_BACKOFF_MS;
  const exp = Math.max(0, attempts - 1);
  return Math.min(MAX_BACKOFF_MS, BASE_BACKOFF_MS * Math.pow(2, exp));
}

/** True when no prior miss exists or its backoff window has elapsed. */
export function shouldRetryMiss(miss: MissRecord | undefined, now: number): boolean {
  return !miss || now >= miss.nextTryAt;
}

/** Record a miss and return the updated backoff entry. */
export function nextMissRecord(prev: MissRecord | undefined, now: number): MissRecord {
  const attempts = (prev?.attempts ?? 0) + 1;
  return { attempts, nextTryAt: now + computeBackoffMs(attempts) };
}
