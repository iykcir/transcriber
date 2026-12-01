// Pure UI decisions shared by the renderer (loaded as a classic <script>,
// exposed on globalThis.UiLogic) and the node:test suite (via module.exports).

/** @typedef {'empty'|'recording'|'loaded'|'transcribing'|'transcribed'} AppState */

/**
 * Maps a keydown to the app action it triggers, or null when it should be
 * left alone (including every shortcut while it doesn't apply).
 * @param {{key: string, metaKey: boolean, shiftKey: boolean}} e
 * @param {{state: AppState, exportMenuOpen: boolean, settingsOpen: boolean}} ctx
 * @returns {'transcribe'|'export'|'copy'|'close-export'|'close-settings'|null}
 */
function shortcutAction(e, ctx) {
  if (e.key === 'Escape') {
    if (ctx.exportMenuOpen) return 'close-export';
    if (ctx.settingsOpen) return 'close-settings';
    return null;
  }
  if (ctx.settingsOpen || !e.metaKey) return null;

  const k = e.key.toLowerCase();
  if (k === 'enter' && !e.shiftKey && ctx.state === 'loaded') return 'transcribe';
  if (k === 's' && !e.shiftKey && ctx.state === 'transcribed') return 'export';
  if (k === 'c' && e.shiftKey && ctx.state === 'transcribed') return 'copy';
  return null;
}

// Electron wraps errors from ipcMain handlers as
// "Error invoking remote method '<channel>': Error: <message>".
/** @param {unknown} err */
function isCancelledError(err) {
  return err instanceof Error && /(^|: )Cancelled$/.test(err.message);
}

// The user-facing part of an error, without Electron's IPC wrapping
// ("Error invoking remote method '<channel>': <Name>: ").
/** @param {unknown} err */
function errorMessage(err) {
  if (!(err instanceof Error)) return '';
  return err.message.replace(/^Error invoking remote method '[^']*': (\w*Error: )?/, '');
}

/**
 * @param {'download'|'transcribe'} phase
 * @param {number} pct
 * @param {boolean} isStream
 */
function progressText(phase, pct, isStream) {
  if (phase === 'download') return `Downloading model… ${pct}%`;
  if (pct < 5) return isStream ? 'Fetching audio…' : 'Preparing audio…';
  return `Transcribing… ${pct}%`;
}

/**
 * Short label for when a saved transcript was made: "Just now", "5 min ago",
 * "3 hr ago" (today), "Yesterday", "Oct 3", or "Dec 30, 2025" (other years).
 * @param {number} ts
 * @param {number} [now]
 */
function relativeTime(ts, now = Date.now()) {
  const mins = Math.floor((now - ts) / 60_000);
  const then = new Date(ts);
  const today = new Date(now);
  const sameDay = then.toDateString() === today.toDateString();
  if (sameDay && mins < 1) return 'Just now';
  if (sameDay && mins < 60) return `${mins} min ago`;
  if (sameDay) return `${Math.floor(mins / 60)} hr ago`;
  const yesterday = new Date(now);
  yesterday.setDate(yesterday.getDate() - 1);
  if (then.toDateString() === yesterday.toDateString()) return 'Yesterday';
  const opts = /** @type {Intl.DateTimeFormatOptions} */ ({ month: 'short', day: 'numeric' });
  if (then.getFullYear() !== today.getFullYear()) opts.year = 'numeric';
  return then.toLocaleDateString('en-US', opts);
}

/** @param {AppState} state */
function canLoadMedia(state) {
  return state !== 'recording' && state !== 'transcribing';
}

/** @typedef {'overview' | 'notes'} SummaryKind */

/** @param {SummaryKind} kind @returns {SummaryKind} */
function otherKind(kind) {
  return kind === 'notes' ? 'overview' : 'notes';
}

/**
 * Which kind the Summary card opens on: a kind being made; else the kind the
 * user last chose on the switch, if this transcript has it; else the kind it
 * has; else the last chosen kind.
 * @param {{summaries: {overview?: object, notes?: object}, running: SummaryKind | null, lastChosen: SummaryKind}} s
 * @returns {SummaryKind}
 */
function pickSummaryKind({ summaries, running, lastChosen }) {
  if (running) return running;
  if (summaries[lastChosen]) return lastChosen;
  const other = otherKind(lastChosen);
  return summaries[other] ? other : lastChosen;
}

/**
 * What the Summary card and Summarize button show, for the kind on screen.
 * Saved summaries stay visible without a key (read-only); making new ones
 * needs a key, and a running or failed request only counts while a key is
 * saved (removing the key aborts it). A failed remake keeps the previous
 * summary on screen with an error line, so what you see matches the export.
 * Only one kind is made at a time: while one runs, `blockedBy` names it on
 * the other kind's view so its Make and ⟳ can be disabled.
 * Each kind keeps its own error message, so one kind's failure still reads
 * right while the other kind is made.
 * @param {{hasKey: boolean, summaries: {overview?: object, notes?: object}, shown: SummaryKind,
 *          running: SummaryKind | null, errors: {overview?: string, notes?: string}}} s
 * @returns {{card: 'hidden'|'running'|'error'|'summary'|'empty', showSummarizeButton: boolean,
 *            summarizeEnabled: boolean, canRegenerate: boolean, canMake: boolean,
 *            blockedBy: SummaryKind | null, showError: boolean, errorText: string}}
 */
function summaryView({ hasKey, summaries, shown, running, errors }) {
  const run = hasKey ? running : null;
  const failedOverview = hasKey && !!errors.overview;
  const failedNotes = hasKey && !!errors.notes;
  const failed = { overview: failedOverview, notes: failedNotes };
  /** @type {'hidden'|'running'|'error'|'summary'|'empty'} */
  let card;
  if (!summaries.overview && !summaries.notes && !run && !failedOverview && !failedNotes) card = 'hidden';
  else if (run === shown) card = 'running';
  else if (summaries[shown]) card = 'summary';
  else if (failed[shown]) card = 'error';
  else card = 'empty';
  return {
    card,
    showSummarizeButton: card === 'hidden',
    summarizeEnabled: hasKey,
    canRegenerate: card === 'summary' && hasKey,
    canMake: card === 'empty' && hasKey,
    blockedBy: run && run !== shown ? run : null,
    showError: failed[shown],
    errorText: failed[shown] ? errors[shown] : '',
  };
}

/**
 * The summary an export includes: the kind on screen, else the other kind.
 * @param {{overview?: object, notes?: object}} summaries @param {SummaryKind} shown
 */
function exportSummary(summaries, shown) {
  return summaries[shown] ?? summaries[otherKind(shown)] ?? null;
}

/**
 * Whether to start a summary on its own once a transcription is saved:
 * only when it's turned on and a key is saved, the transcript isn't blank
 * (silence), and the user hasn't loaded other media in the meantime.
 * @param {{autoSummarize: boolean, hasKey: boolean, text: string, sameMedia: boolean}} s
 */
function shouldAutoSummarize({ autoSummarize, hasKey, text, sameMedia }) {
  return autoSummarize && hasKey && sameMedia && hasSpokenText(text);
}

/**
 * Whether a transcript has any spoken words. Whisper writes silence as
 * markers rather than nothing ("[00:00:00.000 --> 00:00:10.000] [BLANK_AUDIO]"),
 * so timestamps and bracketed or parenthesised tags don't count.
 * @param {string} text
 */
function hasSpokenText(text) {
  const words = text.replace(/\[[^\]]*\]|\([^)]*\)/g, ' ');
  return /[\p{L}\p{N}]/u.test(words);
}

/**
 * A topic's start time as M:SS, or H:MM:SS from an hour up; '' when unknown.
 * @param {number | null} sec
 */
function formatTopicTime(sec) {
  if (sec == null) return '';
  const total = Math.floor(sec);
  const h = Math.floor(total / 3600);
  const m = Math.floor((total % 3600) / 60);
  const s = String(total % 60).padStart(2, '0');
  return h > 0 ? `${h}:${String(m).padStart(2, '0')}:${s}` : `${m}:${s}`;
}

/**
 * Classifies Spotify and Apple Podcasts links; null for anything else.
 * @param {string} url
 * @returns {{service: 'spotify', episodeId: string}
 *   | {service: 'apple', showId: string, episodeId: string, country: string}
 *   | {service: 'spotify-short' | 'spotify-show' | 'apple-show'} | null}
 */
function podcastLinkKind(url) {
  const uri = /^spotify:episode:([A-Za-z0-9]{22})$/.exec(String(url ?? '').trim());
  if (uri) return { service: 'spotify', episodeId: uri[1] };
  let u;
  try { u = new URL(url); } catch { return null; }
  if (!/^https?:$/.test(u.protocol)) return null;
  const host = u.hostname.toLowerCase();
  if (host === 'spotify.link') return { service: 'spotify-short' };
  if (host === 'open.spotify.com') {
    const m = /^(?:\/intl-[a-z-]+)?\/(episode|show)\/([A-Za-z0-9]{22})\/?$/i.exec(u.pathname);
    if (!m) return null;
    return m[1].toLowerCase() === 'episode' ? { service: 'spotify', episodeId: m[2] } : { service: 'spotify-show' };
  }
  if (host === 'podcasts.apple.com') {
    const show = /\/id(\d+)\/?$/.exec(u.pathname);
    if (!show) return null;
    const episodeId = u.searchParams.get('i');
    if (!episodeId || !/^\d+$/.test(episodeId)) return { service: 'apple-show' };
    const first = u.pathname.split('/').filter(Boolean)[0] ?? '';
    const country = /^[a-z]{2}$/i.test(first) ? first.toLowerCase() : 'us';
    return { service: 'apple', showId: show[1], episodeId, country };
  }
  return null;
}

// Timestamp prefixes ("[00:00:01.000 --> 00:00:04.000]") aren't words.
const TIMESTAMP_RE = /\[[^\]]*-->[^\]]*\]/g;

/**
 * Words in a transcript, ignoring timestamps.
 * @param {string} text
 */
function countWords(text) {
  const m = text.replace(TIMESTAMP_RE, ' ').match(/[\p{L}\p{N}][\p{L}\p{N}'’-]*/gu);
  return m ? m.length : 0;
}

/**
 * "1 word", "1,204 words", with the audio length when known:
 * "1,204 words · 12:05".
 * @param {number} words
 * @param {number} [durationSec]
 */
function statsLabel(words, durationSec = 0) {
  if (!words) return '';
  const w = `${words.toLocaleString('en-US')} ${words === 1 ? 'word' : 'words'}`;
  if (!durationSec || durationSec < 1) return w;
  const s = Math.round(durationSec);
  const h = Math.floor(s / 3600), m = Math.floor(s / 60) % 60, sec = s % 60;
  const time = h ? `${h}:${String(m).padStart(2, '0')}:${String(sec).padStart(2, '0')}` : `${m}:${String(sec).padStart(2, '0')}`;
  return `${w} · ${time}`;
}

const UiLogic = { countWords, statsLabel, shortcutAction, isCancelledError, errorMessage, progressText, canLoadMedia, relativeTime,
  summaryView, otherKind, pickSummaryKind, exportSummary, shouldAutoSummarize, hasSpokenText, formatTopicTime, podcastLinkKind };
if (typeof module !== 'undefined') module.exports = UiLogic;
else globalThis.UiLogic = UiLogic;
