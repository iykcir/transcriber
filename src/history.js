// Recent transcripts, persisted as one JSON file in the app's user data
// folder so a transcript isn't lost when the window closes or new media loads.

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const { countWords } = require('./ui-logic');

/**
 * @typedef {{id: string, name: string, fileName: string, source: string,
 *            createdAt: number, text: string,
 *            summaries?: Summaries,
 *            summary?: import('./summarize').Summary | null}} HistoryEntry
 * `summary` is the single summary saved before notes existed: read as the
 * overview, and moved into `summaries` on the entry's next summary write.
 * @typedef {{overview?: import('./summarize').Summary, notes?: import('./summarize').Summary}} Summaries
 */

/** @param {HistoryEntry} entry @returns {Summaries} */
function summariesOf(entry) {
  return entry.summaries ?? (entry.summary ? { overview: entry.summary } : {});
}

/**
 * @param {string} filePath
 * @param {{limit?: number, now?: () => number}} [opts]
 */
function createHistoryStore(filePath, { limit = 25, now = Date.now } = {}) {
  /** @returns {HistoryEntry[]} newest first */
  function read() {
    try {
      const data = JSON.parse(fs.readFileSync(filePath, 'utf8'));
      return Array.isArray(data) ? data : [];
    } catch {
      return [];
    }
  }

  /** @param {HistoryEntry[]} entries */
  function write(entries) {
    fs.mkdirSync(path.dirname(filePath), { recursive: true });
    // Write-then-rename so a crash mid-write can't leave a truncated file.
    const tmp = `${filePath}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify(entries));
    fs.renameSync(tmp, filePath);
  }

  return {
    /** Summaries for the list view (text omitted, length included). */
    list() {
      // eslint-disable-next-line no-unused-vars
      return read().map(({ text, summary, summaries, ...rest }) => ({ ...rest, chars: text.length, words: countWords(text) }));
    },

    /** @param {string} id */
    get(id) {
      const entry = read().find((e) => e.id === id);
      if (!entry) return null;
      // eslint-disable-next-line no-unused-vars
      const { summary, ...rest } = entry;
      return { ...rest, summaries: summariesOf(entry) };
    },

    /** @param {{name: string, fileName: string, source: string, text: string}} entry */
    add({ name, fileName, source, text }) {
      const id = crypto.randomUUID();
      const entries = [{ id, name, fileName, source, createdAt: now(), text }, ...read()];
      write(entries.slice(0, limit));
      return id;
    },

    /** Only the text is editable (transcript edits, translations). */
    update(id, { text }) {
      const entries = read();
      const entry = entries.find((e) => e.id === id);
      if (!entry || typeof text !== 'string') return false;
      entry.text = text;
      write(entries);
      return true;
    },

    /**
     * Sets (or, with null, removes) one kind; the other kind is kept.
     * @param {string} id
     * @param {'overview' | 'notes'} kind
     * @param {import('./summarize').Summary | null} summary
     */
    updateSummary(id, kind, summary) {
      const entries = read();
      const entry = entries.find((e) => e.id === id);
      if (!entry) return false;
      const summaries = { ...summariesOf(entry) };
      if (summary) summaries[kind] = summary;
      else delete summaries[kind];
      entry.summaries = summaries;
      delete entry.summary;
      write(entries);
      return true;
    },

    /** @param {string} id */
    remove(id) {
      write(read().filter((e) => e.id !== id));
    },

    clear() {
      write([]);
    },
  };
}

module.exports = { createHistoryStore };
