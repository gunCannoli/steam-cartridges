import { findModuleByExport, findModuleExport } from '@steambrew/client';
import { type MissRecord, nextMissRecord, shouldRetryMiss } from '../kernel/module-backoff';
import { logger } from '../logger';

/** Steam's react/jsx-runtime module: the one every jsx hook patches (steam/jsx-hook.ts, ADR-0041). */
export interface JsxRuntime {
  jsx(type: unknown, props: unknown, key?: unknown): unknown;
  jsxs(type: unknown, props: unknown, key?: unknown): unknown;
}

let cachedJsxRuntime: JsxRuntime | undefined;

/**
 * Steam's jsx runtime, found by its export names (never a module id) and remembered once found.
 * The one lookup for every jsx hook (guardrail 3: one scanner); undefined until Steam has loaded it.
 */
export function jsxRuntime(): JsxRuntime | undefined {
  if (cachedJsxRuntime) return cachedJsxRuntime;
  const found = findModuleByExport(
    (moduleExport: unknown, exportName?: unknown) =>
      (exportName === 'jsx' || exportName === 'jsxs') && typeof moduleExport === 'function',
  ) as JsxRuntime | undefined;
  if (!found || typeof found.jsx !== 'function' || typeof found.jsxs !== 'function') return undefined;
  cachedJsxRuntime = found;
  return found;
}

/**
 * Access to Steam's own webpack module cache.
 *
 * `@steambrew/client` exposes `findModuleExport`, but it only searches modules
 * that have already been *evaluated*. Several things we need - the app-details
 * section registry in particular - may not have been touched yet when the
 * plugin loads. So we take the require function directly and can force-evaluate
 * any factory by id.
 *
 * Steam hands out its require to any chunk that asks: push a chunk whose
 * factory captures the third argument. This is the documented webpack runtime
 * contract, not a private hook, and it is how the research in
 * docs/steam-components.md was done.
 *
 * NOTHING here may resolve by numeric module id. Ids reshuffle between Steam
 * builds (ADR-0005 and the AGENTS.md reuse rule). Every lookup is by signature:
 * real `prototype` method names, which survive minification because they are
 * property names rather than bindings.
 */

interface WebpackRequire {
  (id: string): unknown;
  m: Record<string, unknown>;
  c?: Record<string, unknown>;
}

type ChunkGlobal = Array<[string[], Record<string, unknown>, ((r: WebpackRequire) => void)?]>;

let cachedRequire: WebpackRequire | undefined;
let requireResolved = false;

/** Capture Steam's webpack require. Cached; safe to call repeatedly. */
export function steamRequire(): WebpackRequire | undefined {
  if (requireResolved) return cachedRequire;
  requireResolved = true;

  try {
    const chunks = Reflect.get(globalThis, 'webpackChunksteamui') as ChunkGlobal | undefined;
    if (!Array.isArray(chunks)) {
      logger.warn('webpackChunksteamui is unavailable; native components disabled.');
      return undefined;
    }

    const key = `__nsga_probe_${Date.now()}`;
    let captured: WebpackRequire | undefined;

    chunks.push([
      [key],
      { [key]: (_m: unknown, _e: unknown, r: WebpackRequire) => (captured = r) },
      (r) => {
        r((r as unknown as { s: string }).s = key);
      },
    ]);

    cachedRequire = captured;
    if (!captured) logger.warn('Could not capture Steam\'s module require.');
  } catch (error) {
    logger.warn('Could not capture Steam\'s module require:', error);
  }

  return cachedRequire;
}

let scanEvaluatedCount = 0;
const lookupTimings: string[] = [];

/** Read-only summary of module-table scans and lookup timings for the [persona] boot sensor. */
export function personaScanStats(): { scanEvaluated: number; lookups: string } {
  return {
    scanEvaluated: scanEvaluatedCount,
    lookups: lookupTimings.length ? lookupTimings.join("|") : "none",
  };
}

/** True when `value` is a class whose prototype has every named method. */
function hasPrototypeMethods(value: unknown, methods: string[]): boolean {
  if (typeof value !== 'function') return false;
  const proto = (value as { prototype?: object }).prototype;
  if (!proto) return false;

  try {
    const names = Object.getOwnPropertyNames(proto);
    return methods.every((m) => names.includes(m));
  } catch {
    return false;
  }
}

/** True when `value` is an object/singleton whose prototype has every named method. */
function isSingletonWith(value: unknown, methods: string[]): boolean {
  if (!value || typeof value !== 'object') return false;

  try {
    const proto = Object.getPrototypeOf(value) as object | null;
    if (!proto) return false;
    const names = Object.getOwnPropertyNames(proto);
    return methods.every((m) => names.includes(m));
  } catch {
    return false;
  }
}

const resolveCache = new Map<string, unknown>();
const missBackoff = new Map<string, MissRecord>();
const warnedMiss = new Set<string>();

/**
 * Find a Steam export by signature, once, and remember the answer.
 * Failed lookups are retried with exponential backoff rather than cached forever (ADR-0124).
 *
 * `label` is both the cache key and what gets logged when resolution fails, so
 * make it descriptive.
 */
/**
 * Find a Steam export by signature via `@steambrew/client`'s module map, without scanning `req.m`.
 * Failed lookups are retried with exponential backoff rather than cached forever (ADR-0124).
 */
export function resolveOnce<T>(label: string, predicate: (value: unknown) => boolean): T | undefined {
  if (resolveCache.has(label)) return resolveCache.get(label) as T | undefined;
  const now = Date.now();
  const prevMiss = missBackoff.get(label);
  if (!shouldRetryMiss(prevMiss, now)) return undefined;

  const started = performance.now();
  let found: unknown;
  try {
    found = findModuleExport((value: unknown) => {
      try {
        return predicate(value);
      } catch {
        return false;
      }
    });
  } catch {
    found = undefined;
  }
  lookupTimings.push(`${label}=${Math.round(performance.now() - started)}`);

  if (found !== undefined) {
    missBackoff.delete(label);
    resolveCache.set(label, found);
    return found as T;
  }

  missBackoff.set(label, nextMissRecord(prevMiss, now));
  if (!warnedMiss.has(label)) {
    warnedMiss.add(label);
    logger.warn(`Could not resolve ${label}; will retry with backoff.`);
  }
  return undefined;
}

/** Resolve a class by the methods on its prototype. */
export function resolveClass<T>(label: string, methods: string[]): T | undefined {
  return resolveOnce<T>(label, (v) => hasPrototypeMethods(v, methods));
}

/** Resolve a live singleton (a store) by the methods on its prototype. */
export function resolveSingleton<T>(label: string, methods: string[]): T | undefined {
  return resolveOnce<T>(label, (v) => isSingletonWith(v, methods));
}

/** Resolve a plain object export by the own-property function names it carries. */
export function resolveService<T>(label: string, methods: string[]): T | undefined {
  return resolveOnce<T>(label, (v) => {
    if (!v || typeof v !== 'object') return false;
    return methods.every((m) => typeof (v as Record<string, unknown>)[m] === 'function');
  });
}

