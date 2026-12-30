// Surface `library-home` (migration plan M3.10): moved from renderers/library-home.tsx.
import { afterPatch } from '@steambrew/client';
import { Steam, waitFor } from 'steambrew-utils';
import { logger } from '../../logger';
import type { SurfaceDeps } from '../../kernel/surface';
import { isShortcutAppId, toUnsigned } from '../../kernel/appid';
import { applyOverviewEnrichment, type OverviewPlaytime } from './core';

export { applyOverviewEnrichment, type OverviewPlaytime };

/** Set by createLibraryHomeSurface (plan § 7.0 D3/D6); open defaults until then. */
export const deps: SurfaceDeps & {
  /** Capture stats per shortcut (app/library-stats, loaded before install and after a quit); O(1) reads. */
  stats: { get(appid: number): { newest: number; screenshots: number } | undefined; size(): number };
  /** Playtime per shortcut (app/playtime: tracked when on, else Steam's localconfig.vdf); O(1) reads. */
  playtime: { of(appid: number): OverviewPlaytime | undefined };
} = {
  isEnabled: () => true,
  reportError: () => {},
  stats: { get: () => undefined, size: () => 0 },
  playtime: { of: () => undefined },
};

/**
 * Fills in recent-activity timestamps and playtime for non-Steam games on `AppOverview`.
 *
 * Steam stores shortcut playtimes in `localconfig.vdf` (and `AppDetails` reads them once a game's
 * detail page opens), but leaves `AppOverview.minutes_playtime_forever` and
 * `minutes_playtime_last_two_weeks` at `0`. Big Picture Mode Home ("Recent Games" carousel ->
 * "NOT PLAYED"), Desktop Library Home / Portrait Hover, Sort/Group by Hours Played, and the
 * Achievements page header all read those fields directly from `AppOverview`.
 *
 * We patch the *data* rather than the grid's markup (ADR-0009), so Steam's own
 * sorting, labels and Big Picture carousel work natively and there is no DOM to keep in sync.
 *
 * ## Which fields can actually be written
 *
 * `AppOverview` (`V extends K` in `sp.js`) declares `mru_index`, `rt_recent_activity_time`,
 * `minutes_playtime_forever`, `minutes_playtime_last_two_weeks`, and `rt_last_time_played` as
 * MobX observables; `K` (initial load before Steam upgrades an overview to `V`) holds them as
 * plain properties, so after mutating an existing overview outside `OnAppOverviewChange` we also
 * notify `appStore.m_mapApps.data_.get(appid).reportChanged()` so MobX observers re-render.
 *
 * Capture and last-played timestamps only ever move forward, so nothing we do can make a game look
 * less recently played than Steam already believes.
 */

interface AppStoreShape {
  allApps?: Steam.AppOverview[];
  m_mapApps?: Map<number, Steam.AppOverview> & {
    data_?: Map<number, { reportChanged?: () => void }>;
  };
}

/**
 * Read Steam's app store from the global scope on every access.
 *
 * `steambrew-utils` captures `Steam.AppStore` once at module load
 * (`Reflect.get(globalThis, "appStore")`). Plugins load before Steam creates
 * that global, so the captured value is `undefined` forever and every lookup
 * through it silently yields nothing. Reading the global each time is the only
 * reliable route.
 */
function appStore(): AppStoreShape | undefined {
  return Reflect.get(globalThis, 'appStore') as AppStoreShape | undefined;
}

/** Same problem, same fix. */
function collectionStore(): Record<PropertyKey, unknown> | undefined {
  return Reflect.get(globalThis, 'collectionStore') as
    | Record<PropertyKey, unknown>
    | undefined;
}

/** Notify MobX observers of `appStore.m_mapApps.get(appid)` (covers non-observable `K` instances at boot and signed/unsigned keys). */
function notifyOverviewChanged(appid: number): void {
  try {
    const dataMap = appStore()?.m_mapApps?.data_;
    if (!dataMap || typeof dataMap.get !== 'function') return;
    const u = toUnsigned(appid) ?? appid;
    dataMap.get(u)?.reportChanged?.();
    const signed = u | 0;
    if (signed !== u) dataMap.get(signed)?.reportChanged?.();
  } catch {
    /* ignore: MobX internals are best-effort */
  }
}

/**
 * Apply our data to one app overview, if we can improve on what Steam has.
 *
 * @returns true when a value was actually changed.
 */
function enrich(overview: Steam.AppOverview): boolean {
  const id = toUnsigned(overview.appid);
  if (id === undefined) return false;
  return applyOverviewEnrichment(
    overview,
    deps.stats.get(id),
    deps.playtime.of(id),
  );
}

/**
 * Patch the store method Steam calls whenever app overviews change.
 *
 * `afterPatch` runs once Steam has populated the overviews, so our values are
 * written last and survive into the render.
 */
export async function register(): Promise<VoidFunction | undefined> {
  // Created during startup; patching before it exists silently does nothing.
  const store = (await waitFor(collectionStore))!;

  // `collectionStore` is a class instance, so OnAppOverviewChange lives on its
  // PROTOTYPE, not the instance. Patching the instance appears to succeed and
  // then never fires - the only symptom is that nothing happens. Patch whichever
  // object actually owns the method.
  const owner = Object.prototype.hasOwnProperty.call(store, 'OnAppOverviewChange')
    ? store
    : (Object.getPrototypeOf(store) as Record<PropertyKey, unknown>);

  if (typeof owner?.['OnAppOverviewChange'] !== 'function') {
    logger.warn('CollectionStore.OnAppOverviewChange not found; grid will not update live.');
    void enrichLoadedApps();
    return undefined;
  }

  const patch = afterPatch(
    owner,
    'OnAppOverviewChange',
    (args: unknown[], ret: unknown) => {
      if (!deps.isEnabled('library-home')) return ret;
      try {
        const apps = args[0];
        if (!Array.isArray(apps)) return ret;

        for (const app of apps as Steam.AppOverview[]) {
          // Cheap early-out: this runs on every overview change, including
          // large batches during startup.
          if (app?.appid && isShortcutAppId(app.appid)) enrich(app);
        }
      } catch (err) {
        deps.reportError('library-home', err); // fail-open (plan § 7.0 D6)
      }

      return ret;
    },
  );

  // Also patch appStore.OnAppOverviewChange (when present) so overview refreshes on Desktop <-> Big Picture
  // switches or game exit re-apply playtime immediately before React paints (no 0 -> X flicker).
  let appStoreUnpatch: VoidFunction | undefined;
  try {
    const aStore = appStore() as Record<PropertyKey, unknown> | undefined;
    if (aStore) {
      const aOwner = Object.prototype.hasOwnProperty.call(aStore, 'OnAppOverviewChange')
        ? aStore
        : (Object.getPrototypeOf(aStore) as Record<PropertyKey, unknown>);
      if (aOwner && aOwner !== owner && typeof aOwner['OnAppOverviewChange'] === 'function') {
        const aPatch = afterPatch(
          aOwner,
          'OnAppOverviewChange',
          (args: unknown[], ret: unknown) => {
            if (!deps.isEnabled('library-home')) return ret;
            try {
              const apps = args[0];
              if (Array.isArray(apps)) {
                for (const app of apps as Steam.AppOverview[]) {
                  const id = toUnsigned(app?.appid);
                  if (id !== undefined && isShortcutAppId(id)) enrich(app);
                }
              }
            } catch (err) {
              deps.reportError('library-home', err);
            }
            return ret;
          },
        );
        appStoreUnpatch = aPatch.unpatch;
      }
    }
  } catch {
    /* best-effort: collectionStore.OnAppOverviewChange still covers overview updates */
  }

  // OnAppOverviewChange only fires on subsequent changes, so apply to whatever
  // is already loaded. The app list fills in asynchronously during startup, so
  // this waits on it - deliberately NOT awaited, or plugin startup would block
  // until the library finishes loading.
  void enrichLoadedApps();

  logger.info('Library grid patch registered.');
  return () => {
    patch.unpatch();
    appStoreUnpatch?.();
  };
}

/**
 * Apply our values to every non-Steam app currently in the store.
 *
 * Reports what it did: a silent no-op here is indistinguishable from the patch
 * working, which cost real debugging time.
 */
async function enrichLoadedApps(): Promise<void> {
  if (!deps.isEnabled('library-home')) return;
  try {
    // Wait for the list to be POPULATED, not merely present. At plugin-load
    // time `appStore` already exists but `allApps` is still empty, so waiting
    // on the object alone silently enriches nothing.
    const apps =
      (await waitFor(() => {
        const list = appStore()?.allApps;
        return Array.isArray(list) && list.length > 0 ? list : undefined;
      })) ?? [];

    let updated = 0;
    for (const app of apps) {
      if (app?.appid && isShortcutAppId(app.appid) && enrich(app)) {
        notifyOverviewChanged(app.appid);
        updated++;
      }
    }

    logger.info(`Library home enriched ${updated} shortcut(s) (captures=${deps.stats.size()}).`);
  } catch (error) {
    logger.warn('Could not enrich already-loaded apps:', error);
  }
}

/**
 * Apply capture stats and playtime again (after a game quit, playtime checkpoint, or manual edit).
 * When `appid` is given, updates that shortcut synchronously and notifies MobX observers.
 */
export async function refresh(appid?: number): Promise<void> {
  if (!deps.isEnabled('library-home')) return;
  if (typeof appid === 'number') {
    const id = toUnsigned(appid);
    if (id === undefined || !isShortcutAppId(id)) return;
    try {
      const store = appStore();
      const signed = id | 0;
      const app =
        store?.m_mapApps?.get?.(id) ??
        (signed !== id ? store?.m_mapApps?.get?.(signed) : undefined) ??
        store?.allApps?.find((a) => toUnsigned(a?.appid) === id);
      if (app && enrich(app)) notifyOverviewChanged(id);
    } catch (err) {
      deps.reportError('library-home', err);
    }
    return;
  }
  await enrichLoadedApps();
}
