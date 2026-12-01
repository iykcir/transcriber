const test = require('node:test');
const assert = require('node:assert/strict');
const { shortcutAction, isCancelledError, progressText, canLoadMedia, errorMessage, relativeTime, summaryView, pickSummaryKind, exportSummary, otherKind, formatTopicTime, shouldAutoSummarize, hasSpokenText } = require('../src/ui-logic');
const UiLogic = require('../src/ui-logic');

const ctx = (state, o = {}) => ({ state, exportMenuOpen: false, settingsOpen: false, ...o });
const key = (k, o = {}) => ({ key: k, metaKey: false, shiftKey: false, ...o });

test('cmd+enter transcribes only when loaded', () => {
  assert.equal(shortcutAction(key('Enter', { metaKey: true }), ctx('loaded')), 'transcribe');
  for (const s of ['empty', 'recording', 'transcribing', 'transcribed'])
    assert.equal(shortcutAction(key('Enter', { metaKey: true }), ctx(s)), null);
  assert.equal(shortcutAction(key('Enter'), ctx('loaded')), null);
});

test('cmd+s opens export and cmd+shift+c copies only when transcribed', () => {
  assert.equal(shortcutAction(key('s', { metaKey: true }), ctx('transcribed')), 'export');
  assert.equal(shortcutAction(key('S', { metaKey: true, shiftKey: true }), ctx('transcribed')), null);
  assert.equal(shortcutAction(key('c', { metaKey: true, shiftKey: true }), ctx('transcribed')), 'copy');
  assert.equal(shortcutAction(key('C', { metaKey: true, shiftKey: true }), ctx('transcribed')), 'copy');
  assert.equal(shortcutAction(key('c', { metaKey: true }), ctx('transcribed')), null); // plain ⌘C stays native copy
  assert.equal(shortcutAction(key('s', { metaKey: true }), ctx('loaded')), null);
});

test('escape closes export menu first, then settings', () => {
  assert.equal(shortcutAction(key('Escape'), ctx('transcribed', { exportMenuOpen: true, settingsOpen: true })), 'close-export');
  assert.equal(shortcutAction(key('Escape'), ctx('loaded', { settingsOpen: true })), 'close-settings');
  assert.equal(shortcutAction(key('Escape'), ctx('loaded')), null);
});

test('only escape acts while settings is open', () => {
  assert.equal(shortcutAction(key('Enter', { metaKey: true }), ctx('loaded', { settingsOpen: true })), null);
  assert.equal(shortcutAction(key('s', { metaKey: true }), ctx('transcribed', { settingsOpen: true })), null);
  assert.equal(shortcutAction(key('c', { metaKey: true, shiftKey: true }), ctx('transcribed', { settingsOpen: true })), null);
});

test('isCancelledError matches raw and IPC-wrapped messages only', () => {
  assert.equal(isCancelledError(new Error('Cancelled')), true);
  assert.equal(isCancelledError(new Error("Error invoking remote method 'transcribe': Error: Cancelled")), true);
  assert.equal(isCancelledError(new Error('Transcription failed: whisper exited')), false);
  assert.equal(isCancelledError(new Error('User Cancelled the save dialog?')), false);
  assert.equal(isCancelledError(null), false);
  assert.equal(isCancelledError('Cancelled'), false);
});

test('progressText', () => {
  assert.equal(progressText('download', 30, false), 'Downloading model… 30%');
  assert.equal(progressText('transcribe', 2, false), 'Preparing audio…');
  assert.equal(progressText('transcribe', 2, true), 'Fetching audio…');
  assert.equal(progressText('transcribe', 42, false), 'Transcribing… 42%');
});

test('canLoadMedia is false only while recording or transcribing', () => {
  for (const s of ['empty', 'loaded', 'transcribed']) assert.equal(canLoadMedia(s), true);
  for (const s of ['recording', 'transcribing']) assert.equal(canLoadMedia(s), false);
});

test('errorMessage strips Electron IPC wrapping', () => {
  assert.equal(errorMessage(new Error("Error invoking remote method 'transcribe': Error: Transcription failed: boom")), 'Transcription failed: boom');
  assert.equal(errorMessage(new Error("Error invoking remote method 'translate-text': TypeError: fetch failed")), 'fetch failed');
  assert.equal(errorMessage(new Error('Invalid URL.')), 'Invalid URL.');
  assert.equal(errorMessage(new Error('')), '');
  assert.equal(errorMessage('nope'), '');
});

test('relativeTime', () => {
  const now = new Date(2026, 9, 21, 15, 0).getTime();
  const min = 60_000;
  assert.equal(relativeTime(now - 20_000, now), 'Just now');
  assert.equal(relativeTime(now - 5 * min, now), '5 min ago');
  assert.equal(relativeTime(now - 3 * 60 * min, now), '3 hr ago');
  assert.equal(relativeTime(new Date(2026, 9, 20, 9, 0).getTime(), now), 'Yesterday');
  assert.equal(relativeTime(new Date(2026, 9, 3, 9, 0).getTime(), now), 'Oct 3');
  assert.equal(relativeTime(new Date(2025, 11, 30, 9, 0).getTime(), now), 'Dec 30, 2025');
});

test('formatTopicTime is shared with the renderer', () => {
  assert.equal(formatTopicTime(245), '4:05');
});

const auto = (o = {}) => shouldAutoSummarize({ autoSummarize: true, hasKey: true, text: 'Hello.', sameMedia: true, ...o });

test('shouldAutoSummarize: runs when on, keyed, with text, on the same media', () => {
  assert.equal(auto(), true);
});

test('shouldAutoSummarize: skips a silent or blank transcript', () => {
  assert.equal(auto({ text: '' }), false);
  assert.equal(auto({ text: '  \n ' }), false);
});

test('shouldAutoSummarize: skips when the media changed meanwhile', () => {
  assert.equal(auto({ sameMedia: false }), false);
});

test('shouldAutoSummarize: skips when off or without a key', () => {
  assert.equal(auto({ autoSummarize: false }), false);
  assert.equal(auto({ hasKey: false }), false);
});

test('hasSpokenText: whisper silence markers are not speech', () => {
  assert.equal(hasSpokenText('[00:00:00.000 --> 00:00:10.000]   [BLANK_AUDIO]'), false);
  assert.equal(hasSpokenText('[BLANK_AUDIO]\n[MUSIC]\n(silence)\n[ Silence ]'), false);
  assert.equal(hasSpokenText('  \n '), false);
});

test('hasSpokenText: real words count, with or without timestamps', () => {
  assert.equal(hasSpokenText('[00:00:00.000 --> 00:00:02.000]   Hello there.'), true);
  assert.equal(hasSpokenText('Hello [MUSIC] there.'), true);
});

test('shouldAutoSummarize: skips a transcript that is only silence markers', () => {
  assert.equal(auto({ text: '[00:00:00.000 --> 00:00:10.000]   [BLANK_AUDIO]' }), false);
});

const k = UiLogic.podcastLinkKind;
test('podcastLinkKind: spotify episode forms', () => {
  const want = { service: 'spotify', episodeId: '4ZDqaBObIEQr68g4oXT15u' };
  assert.deepEqual(k('https://open.spotify.com/episode/4ZDqaBObIEQr68g4oXT15u'), want);
  assert.deepEqual(k('https://open.spotify.com/episode/4ZDqaBObIEQr68g4oXT15u?si=abc123'), want);
  assert.deepEqual(k('https://open.spotify.com/intl-de/episode/4ZDqaBObIEQr68g4oXT15u'), want);
  assert.deepEqual(k('spotify:episode:4ZDqaBObIEQr68g4oXT15u'), want);
});
test('podcastLinkKind: apple episode forms', () => {
  assert.deepEqual(k('https://podcasts.apple.com/us/podcast/the-daily/id1200361736?i=1000803574143'),
    { service: 'apple', showId: '1200361736', episodeId: '1000803574143', country: 'us' });
  assert.deepEqual(k('https://podcasts.apple.com/GB/podcast/id1200361736?i=1000803574143'),
    { service: 'apple', showId: '1200361736', episodeId: '1000803574143', country: 'gb' });
  assert.deepEqual(k('https://podcasts.apple.com/podcast/id1200361736?i=1000803574143'),
    { service: 'apple', showId: '1200361736', episodeId: '1000803574143', country: 'us' });
});
test('podcastLinkKind: show and short links', () => {
  assert.deepEqual(k('https://open.spotify.com/show/3IM0lmZxpFAY7CwMuv9H4g'), { service: 'spotify-show' });
  assert.deepEqual(k('https://podcasts.apple.com/us/podcast/the-daily/id1200361736'), { service: 'apple-show' });
  assert.deepEqual(k('https://spotify.link/AbCdEf123'), { service: 'spotify-short' });
});
test('podcastLinkKind: everything else is null', () => {
  for (const u of ['https://www.youtube.com/watch?v=x', 'https://example.com/a.mp3',
    'https://open.spotify.com/track/4ZDqaBObIEQr68g4oXT15u', 'not a url', '']) assert.equal(k(u), null);
});

test('countWords counts words and ignores timestamps', () => {
  assert.equal(UiLogic.countWords(''), 0);
  assert.equal(UiLogic.countWords('Hello, world. It’s 2026 — well-known!'), 5);
  assert.equal(UiLogic.countWords('[00:00:00.000 --> 00:00:02.000]   Welcome back.\n[00:00:02.000 --> 00:00:04.500]   Hi'), 3);
});

test('statsLabel shows words and, when known, the audio length', () => {
  assert.equal(UiLogic.statsLabel(0, 30), '');
  assert.equal(UiLogic.statsLabel(1), '1 word');
  assert.equal(UiLogic.statsLabel(1204, 725), '1,204 words · 12:05');
  assert.equal(UiLogic.statsLabel(9000, 3725), '9,000 words · 1:02:05');
});

const ov = { kind: 'overview', overview: 'O.', topics: [], createdAt: 0 };
const nt = { kind: 'notes', overview: 'N.', topics: [], createdAt: 0 };
const v = (o) => summaryView({ hasKey: true, summaries: {}, shown: 'overview', running: null, errors: {}, ...o });

test('otherKind flips between the two kinds', () => {
  assert.equal(otherKind('overview'), 'notes');
  assert.equal(otherKind('notes'), 'overview');
});

test('pickSummaryKind follows the open rules', () => {
  assert.equal(pickSummaryKind({ summaries: { overview: ov }, running: 'notes', lastChosen: 'overview' }), 'notes');
  assert.equal(pickSummaryKind({ summaries: { overview: ov, notes: nt }, running: null, lastChosen: 'notes' }), 'notes');
  assert.equal(pickSummaryKind({ summaries: { overview: ov }, running: null, lastChosen: 'notes' }), 'overview');
  assert.equal(pickSummaryKind({ summaries: {}, running: null, lastChosen: 'notes' }), 'notes');
});

test('summaryView: nothing yet hides the card and offers Summarize', () => {
  assert.deepEqual(v({}), { card: 'hidden', showSummarizeButton: true, summarizeEnabled: true,
    canRegenerate: false, canMake: false, blockedBy: null, showError: false, errorText: '' });
  assert.equal(v({ hasKey: false }).summarizeEnabled, false);
});

test('summaryView: the shown kind exists', () => {
  const r = v({ summaries: { overview: ov } });
  assert.equal(r.card, 'summary');
  assert.equal(r.showSummarizeButton, false);
  assert.equal(r.canRegenerate, true);
  assert.equal(v({ hasKey: false, summaries: { overview: ov } }).card, 'summary');
  assert.equal(v({ hasKey: false, summaries: { overview: ov } }).canRegenerate, false);
});

test('summaryView: the shown kind is missing offers Make only with a key', () => {
  const r = v({ summaries: { overview: ov }, shown: 'notes' });
  assert.equal(r.card, 'empty');
  assert.equal(r.canMake, true);
  assert.equal(v({ hasKey: false, summaries: { overview: ov }, shown: 'notes' }).canMake, false);
});

test('summaryView: running shows on its own view and blocks the other', () => {
  assert.equal(v({ running: 'notes', shown: 'notes' }).card, 'running');
  const other = v({ running: 'notes', shown: 'overview', summaries: { overview: ov } });
  assert.equal(other.card, 'summary');
  assert.equal(other.blockedBy, 'notes');
  assert.equal(v({ running: 'notes', shown: 'overview' }).card, 'empty');
  assert.equal(v({ running: 'notes', shown: 'notes' }).blockedBy, null);
});

test('summaryView: removing the key while running leaves nothing blocked or makeable', () => {
  const r = summaryView({ hasKey: false, summaries: { overview: ov }, shown: 'notes', running: 'notes', errors: {} });
  assert.equal(r.card, 'empty');
  assert.equal(r.blockedBy, null);
  assert.equal(r.canMake, false);
});

test('summaryView: an error shows on the failed kind only, with its own message', () => {
  const errors = { notes: 'Rate limited.' };
  assert.equal(v({ errors, shown: 'notes' }).card, 'error');
  assert.equal(v({ errors, shown: 'notes' }).showError, true);
  assert.equal(v({ errors, shown: 'notes' }).errorText, 'Rate limited.');
  assert.equal(v({ errors, shown: 'notes', summaries: { notes: nt } }).showError, true);
  assert.equal(v({ errors, shown: 'overview', summaries: { overview: ov } }).showError, false);
  assert.equal(v({ errors, shown: 'overview', summaries: { overview: ov } }).errorText, '');
});

test('summaryView: one kind failing keeps its message while the other kind is made', () => {
  const r = v({ errors: { overview: 'Rate limited.' }, running: 'notes', shown: 'overview' });
  assert.equal(r.card, 'error');
  assert.equal(r.showError, true);
  assert.equal(r.errorText, 'Rate limited.');
  assert.equal(r.blockedBy, 'notes');
});

test('summaryView: a stale error without a key falls back to the Summarize button', () => {
  const r = summaryView({ hasKey: false, summaries: {}, shown: 'overview', running: null, errors: { overview: 'Failed.' } });
  assert.equal(r.card, 'hidden');
  assert.equal(r.showError, false);
});

test('exportSummary prefers the shown kind, then the other, then null', () => {
  assert.equal(exportSummary({ overview: ov, notes: nt }, 'notes'), nt);
  assert.equal(exportSummary({ overview: ov }, 'notes'), ov);
  assert.equal(exportSummary({}, 'overview'), null);
});
