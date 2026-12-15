// Pure enrichment rules for the `library-home` surface (no Steam/Millennium imports; unit-tested under Node).

export interface OverviewPlaytime {
  minutes: number;
  two_weeks: number;
  last_played: number;
}

export interface EnrichableOverview {
  rt_recent_activity_time?: number;
  rt_last_time_played_or_installed?: number;
  rt_last_time_played?: number;
  minutes_playtime_forever?: number;
  minutes_playtime_last_two_weeks?: number;
}

function nonNegInt(value: unknown): number {
  const n = Number(value);
  return Number.isFinite(n) && n > 0 ? Math.floor(n) : 0;
}

/**
 * Applies capture timestamps and playtime to one AppOverview.
 * Timestamps only ever move forward so Steam's own newer value always wins.
 *
 * @returns true when at least one field was changed.
 */
export function applyOverviewEnrichment(
  overview: EnrichableOverview,
  statsEntry: { newest: number; screenshots: number } | undefined,
  playtimeEntry: OverviewPlaytime | undefined,
): boolean {
  let changed = false;

  if (statsEntry && statsEntry.newest > 0) {
    if ((overview.rt_recent_activity_time ?? 0) < statsEntry.newest) {
      overview.rt_recent_activity_time = statsEntry.newest;
      changed = true;
    }
    if ((overview.rt_last_time_played_or_installed ?? 0) < statsEntry.newest) {
      overview.rt_last_time_played_or_installed = statsEntry.newest;
      changed = true;
    }
  }

  if (playtimeEntry) {
    const minutes = nonNegInt(playtimeEntry.minutes);
    const twoWeeks = nonNegInt(playtimeEntry.two_weeks);
    if ((overview.minutes_playtime_forever ?? 0) !== minutes) {
      overview.minutes_playtime_forever = minutes;
      changed = true;
    }
    if ((overview.minutes_playtime_last_two_weeks ?? 0) !== twoWeeks) {
      overview.minutes_playtime_last_two_weeks = twoWeeks;
      changed = true;
    }
    const lastPlayed = nonNegInt(playtimeEntry.last_played);
    if (lastPlayed > 0) {
      if ((overview.rt_last_time_played ?? 0) < lastPlayed) {
        overview.rt_last_time_played = lastPlayed;
        changed = true;
      }
      if ((overview.rt_recent_activity_time ?? 0) < lastPlayed) {
        overview.rt_recent_activity_time = lastPlayed;
        changed = true;
      }
      if ((overview.rt_last_time_played_or_installed ?? 0) < lastPlayed) {
        overview.rt_last_time_played_or_installed = lastPlayed;
        changed = true;
      }
    }
  }

  return changed;
}
