/**
 * Pure retry-backoff state for Steam module lookups (ADR-0124).
 * Failed lookups are retried with exponential backoff instead of being cached as undefined forever.
 */

export interface MissRecord {
  attempts: number;
  nextTryAt: number;
}

const BASE_BACKOFF_MS = 1_000;
const MAX_BACKOFF_MS = 30_000;

/** Exponential backoff in ms for 1-based miss attempt `attempts`, capped at 30 s. */
export function computeBackoffMs(attempts: number): number {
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
