// Transcript summaries via the Claude API. Runs in the main process only:
// the API key never reaches the renderer. The helpers at the top are pure so
// they can be unit-tested without a network.

const MODEL = 'claude-opus-5-5';
const MAX_TOPICS = { overview: 6, notes: 8 };
const MAX_POINTS = 8;

const SUMMARY_SCHEMA = {
  type: 'object',
  properties: {
    overview: { type: 'string' },
    topics: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          title: { type: 'string' },
          startSec: { anyOf: [{ type: 'number' }, { type: 'null' }] },
        },
        required: ['title', 'startSec'],
        additionalProperties: false,
      },
    },
  },
  required: ['overview', 'topics'],
  additionalProperties: false,
};

const NOTES_SCHEMA = {
  ...SUMMARY_SCHEMA,
  properties: {
    ...SUMMARY_SCHEMA.properties,
    topics: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          ...SUMMARY_SCHEMA.properties.topics.items.properties,
          points: { type: 'array', items: { type: 'string' } },
        },
        required: ['title', 'startSec', 'points'],
        additionalProperties: false,
      },
    },
  },
};

// Shared by both prompts.
const TIMESTAMP_RULE = [
  'If the transcript has timestamp markers like [HH:MM:SS.mmm --> HH:MM:SS.mmm], set each topic\'s startSec to the',
  'number of seconds where that topic begins; otherwise set startSec to null.',
].join(' ');
const FAITHFUL_RULE = 'Write in the same language as the transcript. Do not invent details that are not in the transcript.';

const SYSTEM_PROMPT = [
  'You summarize podcast and audio transcripts for a listener who is deciding whether to listen.',
  'Write an overview of at most 3 sentences saying what the recording is about and who is talking, if that is clear.',
  'Then list the 4 to 6 main topics in the order they come up, each as a short title of a few words.',
  TIMESTAMP_RULE,
  FAITHFUL_RULE,
].join(' ');

const NOTES_PROMPT = [
  'You take notes on podcast and audio transcripts, as if you had listened and written down what was said,',
  'for a reader who wants to know what was said without listening.',
  'Write an overview of at most 3 sentences saying what the recording is about and who is talking, if that is clear.',
  'Then list the 4 to 8 main topics in the order they come up, each as a short title of a few words,',
  'with 3 to 6 short points under each: the concrete names, numbers, decisions, claims and notable quotes from that part.',
  'Each point is one short line, not a full paragraph.',
  TIMESTAMP_RULE,
  FAITHFUL_RULE,
].join(' ');

/**
 * @typedef {'overview' | 'notes'} SummaryKind
 * @typedef {{title: string, startSec: number | null, points?: string[]}} SummaryTopic
 * @typedef {{kind?: SummaryKind, overview: string, topics: SummaryTopic[], createdAt: number}} Summary
 *   `kind` is missing on summaries saved before notes existed; those are overviews.
 */

/** @param {string} transcript @param {SummaryKind} [kind] */
function buildSummaryRequest(transcript, kind = 'overview') {
  const notes = kind === 'notes';
  return {
    model: MODEL,
    max_tokens: 16000,
    betas: ['server-side-fallback-2026-07-01'],
    fallbacks: 'default',
    output_config: {
      effort: 'low',
      format: { type: 'json_schema', schema: notes ? NOTES_SCHEMA : SUMMARY_SCHEMA },
    },
    system: notes ? NOTES_PROMPT : SYSTEM_PROMPT,
    messages: [{ role: 'user', content: transcript }],
  };
}

/**
 * Validates the model's JSON and trims it to what the card shows.
 * @param {unknown} raw
 * @param {SummaryKind} [kind]
 * @param {() => number} [now]
 * @returns {Summary}
 */
function normalizeSummary(raw, kind = 'overview', now = Date.now) {
  const notes = kind === 'notes';
  const obj = /** @type {any} */ (raw);
  const overview = typeof obj?.overview === 'string' ? obj.overview.trim() : '';
  if (!overview) throw new Error('Invalid summary');
  const topics = (Array.isArray(obj.topics) ? obj.topics : [])
    .filter((t) => typeof t?.title === 'string' && t.title.trim())
    .slice(0, MAX_TOPICS[notes ? 'notes' : 'overview'])
    .map((t) => ({
      title: t.title.trim(),
      startSec: typeof t.startSec === 'number' && Number.isFinite(t.startSec) && t.startSec >= 0
        ? t.startSec : null,
      ...(notes ? { points: normalizePoints(t.points) } : {}),
    }));
  return { kind: notes ? 'notes' : 'overview', overview, topics, createdAt: now() };
}

// A bullet the model typed itself ("- point", "• point"); the card and
// exports add their own. Needs a following space so "-5%" survives.
const LEADING_BULLET = /^[-–•*·](?:\s+|$)/;

/** Each point on one line: model output can carry line breaks or tabs. @param {unknown} points */
function normalizePoints(points) {
  return (Array.isArray(points) ? points : [])
    .filter((p) => typeof p === 'string')
    .map((p) => p.replace(/\s+/g, ' ').trim().replace(LEADING_BULLET, ''))
    .filter(Boolean)
    .slice(0, MAX_POINTS);
}

// Shared with the renderer, which loads ui-logic.js as a classic script.
const { formatTopicTime, hasSpokenText } = require('./ui-logic');

/** @param {SummaryTopic} t @param {(time: string) => string} wrap */
function topicLine(t, wrap) {
  const time = formatTopicTime(t.startSec);
  return time ? `${wrap(time)} ${t.title}` : t.title;
}

/** The export heading for a summary. @param {Summary} s */
function summaryHeading(s) {
  return s.kind === 'notes' ? 'Notes' : 'Summary';
}

/** @param {Summary} s */
function summaryToText(s) {
  const lines = s.topics.flatMap((t) => [`• ${topicLine(t, (x) => x)}`, ...(t.points ?? []).map((p) => `    – ${p}`)]);
  return `${summaryHeading(s)}\n\n${s.overview}\n\n${lines.join('\n')}\n`;
}

/** @param {Summary} s */
function summaryToMarkdown(s) {
  const lines = s.topics.flatMap((t) => [`- ${topicLine(t, (x) => `**${x}**`)}`, ...(t.points ?? []).map((p) => `  - ${p}`)]);
  return `## ${summaryHeading(s)}\n\n${s.overview}\n\n${lines.join('\n')}\n`;
}

/** Thrown for outcomes whose message is already written for people. */
class SummaryError extends Error {}

/**
 * @param {string} transcript
 * @param {string} apiKey
 * @param {SummaryKind} [kind]
 * @param {AbortSignal} [signal]
 * @param {any} [client] injectable for tests; defaults to a real SDK client
 * @returns {Promise<Summary>}
 */
async function summarizeTranscript(transcript, apiKey, kind = 'overview', signal, client) {
  if (!transcript || !hasSpokenText(transcript)) throw new SummaryError('Nothing to summarize.');
  if (!client) {
    const Anthropic = require('@anthropic-ai/sdk').default;
    client = new Anthropic({ apiKey });
  }
  const response = await client.beta.messages.create(buildSummaryRequest(transcript, kind), { signal });
  if (response.stop_reason === 'refusal') {
    throw new SummaryError('Claude declined to summarize this transcript.');
  }
  if (response.stop_reason === 'max_tokens') {
    throw new SummaryError('The summary was cut off. Try again.');
  }
  // With a refusal fallback, content can hold the declining model's partial
  // output, then a `fallback` block, then the fallback model's answer. Only
  // what comes after the last fallback block is the real reply.
  const lastFallback = response.content.map((b) => b.type).lastIndexOf('fallback');
  const text = response.content.slice(lastFallback + 1).filter((b) => b.type === 'text').pop()?.text;
  try {
    return normalizeSummary(JSON.parse(text), kind);
  } catch {
    throw new SummaryError('Claude returned a summary the app couldn\'t read. Try again.');
  }
}

/**
 * Turns any failure from summarizeTranscript into one line for the card.
 * Never includes the API key: SDK messages don't contain it, and we don't
 * pass raw request details through.
 * @param {unknown} err
 */
function summaryErrorMessage(err) {
  const Anthropic = require('@anthropic-ai/sdk').default;
  if (err instanceof Anthropic.APIUserAbortError || /** @type {any} */ (err)?.name === 'AbortError') {
    return 'Cancelled';
  }
  if (err instanceof SummaryError) return err.message;
  if (err instanceof Anthropic.AuthenticationError || err instanceof Anthropic.PermissionDeniedError) {
    return 'Your API key was rejected. Check it in Settings.';
  }
  if (err instanceof Anthropic.RateLimitError) {
    return 'Hit the API rate limit. Wait a minute and try again.';
  }
  // A subclass of APIConnectionError, so it has to be checked first.
  if (err instanceof Anthropic.APIConnectionTimeoutError) {
    return 'Claude took too long to respond. Try again.';
  }
  if (err instanceof Anthropic.APIConnectionError) {
    return 'Couldn\'t connect to Claude. Check your internet connection.';
  }
  // A rejected request fails the same way every time, so don't invite a retry.
  // The likeliest cause for a transcript is length.
  if (err instanceof Anthropic.BadRequestError || (err instanceof Anthropic.APIError && err.status === 413)) {
    return 'Claude couldn\'t summarize this transcript. It may be too long.';
  }
  if (err instanceof Anthropic.APIError && (err.status ?? 0) >= 500) {
    return 'Claude is unavailable right now. Try again in a moment.';
  }
  if (err instanceof Error && err.message === 'Nothing to summarize.') return err.message;
  return 'Summarizing failed. Try again.';
}

module.exports = {
  SUMMARY_SCHEMA, NOTES_SCHEMA, buildSummaryRequest, normalizeSummary,
  formatTopicTime, summaryHeading, summaryToText, summaryToMarkdown,
  summarizeTranscript, summaryErrorMessage,
};
