// Surface `cards`: a capture event's carousel in the feed becomes a row of Steam's own Post-Game Summary cards
// (PostGameSummaryClip, SummaryScreenshot) at 16:9, with inline clip playback. Moved from steam-cartridges'
// surfaces/captures/activity-cards.ts; the components are found by signature once (guardrail 3).
import React from 'react';
import { keepJsxPatched, type JsxHookDiagnostics } from "../../steam/jsx-hook";
import { SteamPartBoundary } from "../../steam/fallback";
import { steamClassMaps } from "../../steam/class-names";
import { findExports, sourceOf, takesProps, webpackModules } from "../../steam/module-table";
import { jsxRuntime } from "../../steam/modules";
import { declarePart } from "../../steam/parts";
import { logger } from "../../logger";
import type { MediaItem } from "../../kernel/captures";
import { safety } from "./context";

interface CardParts {
  Clip?: any;
  Screenshot?: any;
  /** Steam's local screenshot -> the shape its screenshot components take. */
  adapter?: (shot: unknown) => unknown;
  classes: Record<string, string>;
}

let parts: CardParts | undefined;

/** Steam's Post-Game Summary components, found once. A card whose part is missing shows its plain image. */
function cardParts(): CardParts {
  if (parts) return parts;
  const has = (...needles: string[]) => (v: unknown) => needles.every((n) => sourceOf(v).includes(n));
  const first = (found: unknown[]) => found.find((v) => typeof v === 'function') as any;
  parts = {
    Clip: first(findExports(
      (src) => src.includes('Media.Clip') && src.includes('thumbnail_width'),
      has('Media.Clip'),
      (v) => has('Media.Clip', 'thumbnail_width')(v) && takesProps(v, 'clip'),
    )),
    Screenshot: first(findExports(
      (src) => src.includes('ClickableScreenshot') && src.includes('sizeAxis'),
      has('sizeAxis'),
      (v) => takesProps(v, 'screenshot', 'sizeAxis'),
    )),
    adapter: first(findExports(
      (src) => src.includes('strShortcutName') && src.includes('rtCreated') && src.includes('bUploaded'),
      has('strShortcutName'),
      // Only the converter returns such an object straight away; the queries that use it are async or much longer.
      (v) => has('strShortcutName:', 'bUploaded:')(v) && /^function\s*[\w$]*\((\w+)\)\{return\{[^{}]*rtCreated:\1\.nCreated/.test(sourceOf(v)),
    )),
    classes: (webpackModules((src) => src.includes('SummaryContainerChildren') && src.includes('SummaryScreenshot')) as Record<string, string>[])
      .concat(steamClassMaps())
      .find((m) => m.SummaryContainer && m.SummaryContainerChildren) ?? {},
  };
  return parts;
}

declarePart('capture-cards', 'Screenshots and clips as Steam cards in the Activity feed', () => {
  const p = cardParts();
  const gone = [!p.Clip && 'clip card', !p.Screenshot && 'screenshot card', !p.adapter && 'screenshot converter', !p.classes.SummaryContainer && 'card classes'].filter(Boolean);
  return gone.length === 0 || `no match for: ${gone.join(', ')}`;
});

/**
 * Native-style Post-Game Summary cards container rendered inside each Activity Feed day.
 */
function CaptureCards(props: { event: any }): React.ReactElement | null {
  return React.createElement(SteamPartBoundary, { fallback: null, onError: rowFailed }, React.createElement(CardsRow, props));
}

const rowFailed = (err: unknown): void => safety.reportError('cards', err);

/** Steam's cards that failed to draw in this build: the plain image is used from then on, and the feature stays on. */
const unusable = new Set<'clip' | 'screenshot'>();
function cardFailed(kind: 'clip' | 'screenshot', err: unknown): void {
  if (unusable.has(kind)) return;
  unusable.add(kind);
  logger.warn(`Steam's ${kind} card cannot draw our captures in this build; plain images are shown instead.`, err);
}

/** Steam's shape for a local screenshot; undefined (a plain image then) when its converter no longer takes ours. */
function adapted(adapter: (shot: unknown) => unknown, shot: unknown): unknown {
  try {
    return adapter(shot);
  } catch (err) {
    cardFailed('screenshot', err);
    return undefined;
  }
}

function CardsRow(props: { event: any }): React.ReactElement | null {
  const items = props.event?.m_mediaItems as MediaItem[] | undefined;
  if (!items || items.length === 0) return null;

  const { Clip: PostGameSummaryClip, Screenshot: SummaryScreenshot, adapter: adapterBo, classes: s } = cardParts();

  const renderedCards = items.map((item) => {
    const image = React.createElement('img', {
      src: item.url,
      alt: item.caption,
      style: { width: '100%', height: '100%', objectFit: 'cover' },
    });
    const steams = (card: React.ReactNode) =>
      React.createElement(SteamPartBoundary, { fallback: image, onError: (err: unknown) => cardFailed(item.isClip ? 'clip' : 'screenshot', err) }, card);
    const shot = !item.isClip && !unusable.has('screenshot') && item.rawScreenshot && SummaryScreenshot && adapterBo ? adapted(adapterBo, item.rawScreenshot) : undefined;
    let content: React.ReactNode = image;
    if (item.isClip && item.rawClip && PostGameSummaryClip && !unusable.has('clip')) {
      content = steams(React.createElement(PostGameSummaryClip, { clip: item.rawClip }));
    } else if (shot) {
      content = steams(React.createElement(SummaryScreenshot, {
        screenshot: shot,
        sizeAxis: 'height',
        className: s.SummaryScreenshot || '',
      }));
    }

    return React.createElement(
      'div',
      {
        key: item.id,
        role: 'listitem',
        className: `${s.SummaryContainer || 'SummaryContainer'} ${s.NoAnimation || 'NoAnimation'}`,
        style: {
          width: '224px',
          height: '126px',
          flex: '0 0 224px',
          position: 'relative',
        },
      },
      React.createElement(
        'div',
        {
          className: s.SummaryContainerChildren || 'SummaryContainerChildren',
          style: {
            width: '224px',
            height: '126px',
            position: 'relative',
            overflow: 'hidden',
            borderRadius: '4px',
          },
        },
        content,
      ),
    );
  });

  return React.createElement(
    'div',
    {
      'flow-children': 'row',
      className: 'CaptureCardsRow CarouselThumbs',
      style: {
        display: 'flex',
        flexDirection: 'row',
        gap: '16px',
        overflowX: 'auto',
        overflowY: 'hidden',
        padding: '8px 0',
        width: '100%',
        maxWidth: '100%',
      },
    },
    renderedCards,
  );
}

let hook: ReturnType<typeof keepJsxPatched> | undefined;

function handleActivityCardReplace(_type: unknown, props: unknown): unknown {
  const p = props as any;
  if (
    Array.isArray(p?.event?.m_mediaItems) &&
    p.event.m_mediaItems.length > 0 &&
    p.onScreenshotChanged
  ) {
    return CaptureCards;
  }
  return undefined;
}

/**
 * Install the Activity Cards patch to replace Steam's community screenshot carousel
 * with genuine Post-Game Summary cards (PostGameSummaryClip and SummaryScreenshot)
 * for capture events (Steam games and shortcuts). Self-healing and shared safely with the other plugins that hook
 * jsx (steam/jsx-hook.ts).
 */
export function installActivityCardsPatch(): void {
  if (hook) return;

  const runtime = jsxRuntime();
  if (!runtime) {
    logger.warn('Could not find react/jsx-runtime; activity cards patch skipped.');
    return;
  }

  cardParts();

  hook = keepJsxPatched(runtime as unknown as Record<'jsx' | 'jsxs', (type: unknown, props: unknown, key?: unknown) => unknown>, {
    label: 'steam-captured-activity.cards',
    replaceType: (type, props) => {
      if (!safety.isEnabled('cards')) return undefined;
      try {
        return handleActivityCardReplace(type, props);
      } catch (err) {
        safety.reportError('cards', err); // fail-open
        return undefined;
      }
    },
  });
  logger.info('Installed Activity Feed native Post-Game Summary cards patch.');
}

/** Chain health, for tests (window.PLUGIN_LIST[...].cardsJsxDiagnostics()). */
export function cardsJsxDiagnostics(): JsxHookDiagnostics[] {
  return hook?.diagnostics() ?? [];
}
