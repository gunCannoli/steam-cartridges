import { findModuleByExport, findModuleExport } from '@steambrew/client';
import { type MissRecord, nextMissRecord, shouldRetryMiss } from '../kernel/module-backoff';
import { nearestByMethods } from '../kernel/nearest';
import { logger } from '../logger';
import { moduleCount, steamExports } from './module-table';
import { declarePart } from './parts';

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
  return (cachedJsxRuntime ??= retryLater('react/jsx-runtime', () => {
    const found = findModuleByExport(
      (moduleExport: unknown, exportName?: unknown) =>
        (exportName === 'jsx' || exportName === 'jsxs') && typeof moduleExport === 'function',
    ) as JsxRuntime | undefined;
    return found && typeof found.jsx === 'function' && typeof found.jsxs === 'function' ? found : undefined;
  }));
}

const missBackoff = new Map<string, MissRecord>();

/** Run a lookup unless it missed a moment ago (ADR-0124): a part a Steam build dropped must not cost a scan on every ask. A throw is a miss. */
export function retryLater<T>(label: string, find: () => T | undefined): T | undefined {
  const now = Date.now();
  const prev = missBackoff.get(label);
  if (!shouldRetryMiss(prev, now)) return undefined;
  let found: T | undefined;
  try {
    found = find();
  } catch (err) {
    thrown.set(label, `the lookup threw ${String((err as Error)?.message ?? err).slice(0, 80)}`);
  }
  if (found === undefined) missBackoff.set(label, nextMissRecord(prev, now));
  else missBackoff.delete(label);
  return found;
}

const thrown = new Map<string, string>();
const signatures = new Map<string, { methods: string[]; shape: 'class' | 'instance' | 'object' }>();

/** For a declared part: `true` when found, else why this build has no match (`label` as given to the resolve call). */
export function foundOr(value: unknown, label: string): true | string {
  if (value !== undefined && value !== null) return true;
  const threw = thrown.get(label);
  if (threw) return `${label}: ${threw}`;
  const sig = signatures.get(label);
  const list = steamExports();
  if (!sig || list.length === 0) return `${label}: no match among ${moduleCount()} modules`;
  return `${label}: ${nearestByMethods(list, sig.methods, sig.shape)}`;
}

// Steam's module table itself (webpack or Vite) is read by steam/module-table.ts; here are the lookups by signature that go through
// `@steambrew/client`'s module map, remembered once found. NOTHING resolves by module id: ids reshuffle between builds (ADR-0005).

declarePart('jsx-runtime', 'Everything the plugin adds to a page, and Properties > Cartridge', () => foundOr(jsxRuntime(), 'react/jsx-runtime'));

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
const warnedMiss = new Set<string>();

/**
 * Find a Steam export by signature via `@steambrew/client`'s module map, without scanning `req.m`, once, and remember the answer.
 * Failed lookups are retried with exponential backoff rather than cached forever (ADR-0124).
 *
 * `label` is both the cache key and what gets logged when resolution fails, so
 * make it descriptive.
 */
export function resolveOnce<T>(label: string, predicate: (value: unknown) => boolean): T | undefined {
  if (resolveCache.has(label)) return resolveCache.get(label) as T | undefined;
  let asked = false;
  const found = retryLater<unknown>(label, () => {
    asked = true;
    const started = performance.now();
    try {
      return findModuleExport((value: unknown) => {
        try {
          return predicate(value);
        } catch {
          return false;
        }
      });
    } finally {
      if (lookupTimings.length < 40) lookupTimings.push(`${label}=${Math.round(performance.now() - started)}`);
    }
  });
  if (found !== undefined) {
    resolveCache.set(label, found);
    return found as T;
  }
  if (asked && !warnedMiss.has(label)) {
    warnedMiss.add(label);
    logger.warn(`Could not resolve ${label}; will retry with backoff.`);
  }
  return undefined;
}

/** Resolve a class by the methods on its prototype. */
export function resolveClass<T>(label: string, methods: string[]): T | undefined {
  signatures.set(label, { methods, shape: 'class' });
  return resolveOnce<T>(label, (v) => hasPrototypeMethods(v, methods));
}

/** A store Steam puts on `window` (appSpotlightStore, workshopStore, ...): found by its methods, whatever its name. */
function globalWith(methods: string[]): unknown {
  for (const name of Object.getOwnPropertyNames(globalThis)) {
    if (!/(store|cache)$/i.test(name)) continue;
    try {
      const value = Reflect.get(globalThis, name);
      if (isSingletonWith(value, methods)) return value;
    } catch {
      /* a global that cannot be read is not ours */
    }
  }
  return undefined;
}

/**
 * Resolve a live singleton (a store) by the methods on its prototype. Steam's globals first: a Vite build (1797451042) exports a
 * store's class but not the store, so the module map alone misses it.
 */
export function resolveSingleton<T>(label: string, methods: string[]): T | undefined {
  if (resolveCache.has(label)) return resolveCache.get(label) as T | undefined;
  signatures.set(label, { methods, shape: 'instance' });
  const onWindow = globalWith(methods);
  if (onWindow !== undefined) {
    resolveCache.set(label, onWindow);
    return onWindow as T;
  }
  return resolveOnce<T>(label, (v) => isSingletonWith(v, methods));
}

/** Resolve a plain object export by the own-property function names it carries. */
export function resolveService<T>(label: string, methods: string[]): T | undefined {
  signatures.set(label, { methods, shape: 'object' });
  return resolveOnce<T>(label, (v) => {
    if (!v || typeof v !== 'object') return false;
    return methods.every((m) => typeof (v as Record<string, unknown>)[m] === 'function');
  });
}

