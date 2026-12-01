# Summary Notes (Overview / Notes switch) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add a second kind of summary, Notes (points under each topic), with an Overview | Notes switch on the Summary card; both kinds are kept per transcript.

**Architecture:** `summarize.js` gains a `kind` parameter with a second prompt and schema. History entries store `summaries: {overview?, notes?}` (old `summary` read as overview). All card decisions live in pure functions in `ui-logic.js` (`pickSummaryKind`, `summaryView`, `exportSummary`) so the renderer only wires state to DOM.

**Tech Stack:** Electron 45, plain JS (CommonJS in main, classic scripts in renderer), `node:test`, `@anthropic-ai/sdk`, pdfkit, docx.

**Spec:** `docs/superpowers/specs/2026-11-30-summary-notes-design.md`

## Global Constraints

- Kinds are exactly the strings `'overview'` and `'notes'`. Anything else from IPC or config is treated as `'overview'`.
- No request to Anthropic without an explicit click (Summarize, Make …, ⟳, Retry) or auto-summarize. Flipping the switch never sends.
- Only one summary request at a time. While one kind runs, the other view's Make … and ⟳ are disabled with tooltip `Wait for the notes to finish` / `Wait for the overview to finish`.
- Making one kind never clears or replaces the other kind.
- Overview prompt, schema and normalizing (6 topics, no points) stay exactly as today.
- Notes: overview ≤ 3 sentences, 4–8 topics, 3–6 points each; normalize keeps ≤ 8 topics and ≤ 8 points per topic.
- The remembered switch choice changes only when the user clicks the switch. Stored in `localStorage` key `summaryKind`, default `'overview'`.
- Config key `autoSummarizeKind`, default `'overview'`.
- Export heading: `Summary` for overview, `Notes` for notes. A summary object without `kind` is an overview.
- Card copy: `No notes yet` / `No overview yet`; buttons `Make notes` / `Make overview`; running text `Making notes…` / `Summarizing…`.

## Review Focus

1. **Saved transcripts from before this change** (`summary` field, objects with no `kind`) must still show, export with the `Summary` heading, and keep their overview when notes are added. Tests: Task 2 (history), Task 1 (`summaryToText` without `kind`).
2. **Points containing line breaks or tabs** from the model must render as one line each in the card and every export. Test: Task 1 (`normalizeSummary` collapses whitespace in points).
3. **Removing the API key while a kind is being made** must leave no disabled "wait" buttons and no Make buttons. Test: Task 4 (`summaryView` with `hasKey: false`, `running` set).
4. **Reopening a recent transcript that only has an overview while the switch was last on Notes** opens on Overview and leaves the remembered choice on Notes. Test: Task 4 (`pickSummaryKind`), and Task 6 must not write `summaryKind` on automatic switches.
5. **A long notes summary** (8 topics × 8 points) must not push the transcript out of reach. Check in Task 6: the card body gets a max height and scrolls.

---

### Task 1: Notes request, normalizing and text formats in `summarize.js`

**Files:**
- Modify: `src/summarize.js`
- Test: `test/summarize.test.js`

**Interfaces:**
- Produces:
  - `NOTES_SCHEMA` (exported): like `SUMMARY_SCHEMA`, but each topic also has `points: { type: 'array', items: { type: 'string' } }`, and `points` is in that topic's `required`.
  - `buildSummaryRequest(transcript: string, kind?: 'overview'|'notes' = 'overview')`: notes uses `NOTES_SCHEMA` and `NOTES_PROMPT`. All other fields unchanged.
  - `normalizeSummary(raw, kind?: 'overview'|'notes' = 'overview', now?) -> Summary`: **note the parameter order changes** (`now` moves to third). Update existing callers and tests.
  - Typedefs: `SummaryTopic = {title, startSec, points?: string[]}`, `Summary = {kind?: 'overview'|'notes', overview, topics, createdAt}`. Normalized summaries always carry `kind`.
  - `summaryToText(s)` / `summaryToMarkdown(s)`: heading `Notes` when `s.kind === 'notes'`, else `Summary`. Points nested under their topic.
  - `summarizeTranscript(transcript, apiKey, kind = 'overview', signal?, client?)`: **`kind` is inserted before `signal`.**

- [ ] **Step 1: Write the failing tests**

```js
test('buildSummaryRequest notes uses the notes schema and prompt', () => {
  const r = buildSummaryRequest('Hi.', 'notes');
  assert.deepEqual(r.output_config.format.schema, NOTES_SCHEMA);
  assert.deepEqual(NOTES_SCHEMA.properties.topics.items.required, ['title', 'startSec', 'points']);
  assert.match(r.system, /notes/i);
  assert.match(r.system, /4 to 8/);
  assert.match(r.system, /3 to 6/);
  assert.equal(r.model, 'claude-opus-5-5');
  assert.equal(r.output_config.effort, 'low');
});

test('buildSummaryRequest defaults to the unchanged overview request', () => {
  assert.deepEqual(buildSummaryRequest('Hi.'), buildSummaryRequest('Hi.', 'overview'));
  assert.deepEqual(buildSummaryRequest('Hi.').output_config.format.schema, SUMMARY_SCHEMA);
});

test('normalizeSummary notes keeps 8 topics, 8 points each, trimmed and one-line', () => {
  const topics = Array.from({ length: 10 }, (_, i) => ({
    title: `t${i}`, startSec: null,
    points: [' a\n b\t c ', '', '  ', ...Array.from({ length: 10 }, (_, j) => `p${j}`)],
  }));
  const s = normalizeSummary({ overview: 'O.', topics }, 'notes', () => 7);
  assert.equal(s.kind, 'notes');
  assert.equal(s.topics.length, 8);
  assert.equal(s.topics[0].points.length, 8);
  assert.equal(s.topics[0].points[0], 'a b c');
  assert.equal(s.createdAt, 7);
});

test('normalizeSummary notes keeps a topic with missing points as an empty list', () => {
  const s = normalizeSummary({ overview: 'O.', topics: [{ title: 'T', startSec: 3 }] }, 'notes');
  assert.deepEqual(s.topics[0], { title: 'T', startSec: 3, points: [] });
});

test('normalizeSummary overview ignores points and marks the kind', () => {
  const s = normalizeSummary({ overview: 'O.', topics: [{ title: 'T', startSec: null, points: ['x'] }] });
  assert.equal(s.kind, 'overview');
  assert.deepEqual(s.topics[0], { title: 'T', startSec: null });
});

test('summaryToText and summaryToMarkdown nest notes points under topics', () => {
  const n = { kind: 'notes', overview: 'O.', createdAt: 0,
    topics: [{ title: 'A', startSec: 65, points: ['p1', 'p2'] }, { title: 'B', startSec: null, points: [] }] };
  assert.equal(summaryToText(n), 'Notes\n\nO.\n\n• 1:05 A\n    – p1\n    – p2\n• B\n');
  assert.equal(summaryToMarkdown(n), '## Notes\n\nO.\n\n- **1:05** A\n  - p1\n  - p2\n- B\n');
});

test('a summary without kind (saved before notes existed) is headed Summary', () => {
  const old = { overview: 'O.', topics: [{ title: 'A', startSec: null }], createdAt: 0 };
  assert.equal(summaryToText(old), 'Summary\n\nO.\n\n• A\n');
});
```

Update existing `normalizeSummary(..., () => 42)` calls to `normalizeSummary(..., 'overview', () => 42)`, and any `summarizeTranscript` test calls to pass `'overview'` before the signal.

- [ ] **Step 2: Run to verify they fail**

Run: `node --test test/summarize.test.js`
Expected: FAIL (`NOTES_SCHEMA` undefined, wrong heading, etc.)

- [ ] **Step 3: Implement in `src/summarize.js`**

- `NOTES_PROMPT`: the reader wants notes as if someone listened and took them, to know what was said without listening. Ask for an overview of at most 3 sentences, then 4 to 8 topics in order, each with 3 to 6 short points of concrete names, numbers, decisions, claims and notable quotes from that part. Use the same timestamp sentence and the same "same language, do not invent" sentence as `SYSTEM_PROMPT`; share those two sentences as constants rather than copying them.
- In `normalizeSummary`, points: keep strings only, collapse each run of whitespace to one space (`/\s+/g`), trim, drop empties, keep the first 8. `MAX_TOPICS` is 6 for overview and 8 for notes.
- The `summaryToText` / `summaryToMarkdown` point lines are exactly as in the test.
- `summarizeTranscript` passes `kind` to `buildSummaryRequest` and `normalizeSummary`.

- [ ] **Step 4: Run to verify they pass**

Run: `node --test test/summarize.test.js && npm run typecheck`
Expected: all pass, no type errors

- [ ] **Step 5: Commit**

```bash
git add src/summarize.js test/summarize.test.js
git commit -m "Add the notes kind to summary requests and text formats"
```

---

### Task 2: Store both kinds per history entry

**Files:**
- Modify: `src/history.js`
- Test: `test/history.test.js`

**Interfaces:**
- Consumes: `Summary` typedef (Task 1).
- Produces:
  - `HistoryEntry.summaries?: {overview?: Summary, notes?: Summary}`. The legacy `summary?` stays in the typedef, marked as read-only.
  - `get(id)` returns the entry with `summaries` always set (an object, possibly `{}`) and **no** `summary` field.
  - `updateSummary(id, kind: 'overview'|'notes', summary: Summary | null) -> boolean`: sets or deletes that kind. The first write to a legacy entry moves `summary` into `summaries.overview` and deletes `summary`.
  - `list()` omits both `summary` and `summaries`.

- [ ] **Step 1: Write the failing tests**

```js
const ov = { kind: 'overview', overview: 'O.', topics: [], createdAt: 1 };
const notes = { kind: 'notes', overview: 'N.', topics: [{ title: 'T', startSec: null, points: ['p'] }], createdAt: 2 };

test('get returns an empty summaries object for a new entry', () => {
  const store = createHistoryStore(tmpFile());
  const id = store.add(entry(1));
  assert.deepEqual(store.get(id).summaries, {});
  assert.equal('summary' in store.get(id), false);
});

test('updateSummary sets one kind and leaves the other alone', () => {
  const store = createHistoryStore(tmpFile());
  const id = store.add(entry(1));
  assert.equal(store.updateSummary(id, 'overview', ov), true);
  store.updateSummary(id, 'notes', notes);
  assert.deepEqual(store.get(id).summaries, { overview: ov, notes });
  store.updateSummary(id, 'notes', null);
  assert.deepEqual(store.get(id).summaries, { overview: ov });
});

test('a legacy summary reads as the overview and survives adding notes', () => {
  const file = tmpFile();
  const legacy = { overview: 'Old.', topics: [], createdAt: 0 };
  fs.writeFileSync(file, JSON.stringify([{ id: 'x', name: 'n', fileName: 'n', source: 's', createdAt: 0, text: 't', summary: legacy }]));
  const store = createHistoryStore(file);
  assert.deepEqual(store.get('x').summaries, { overview: legacy });
  store.updateSummary('x', 'notes', notes);
  assert.deepEqual(store.get('x').summaries, { overview: legacy, notes });
  assert.equal('summary' in JSON.parse(fs.readFileSync(file, 'utf8'))[0], false);
});

test('list omits summaries', () => {
  const store = createHistoryStore(tmpFile());
  const id = store.add(entry(1));
  store.updateSummary(id, 'notes', notes);
  assert.equal(store.list()[0].summaries, undefined);
});

test('updateSummary on a missing id returns false', () => {
  assert.equal(createHistoryStore(tmpFile()).updateSummary('nope', 'overview', ov), false);
});
```

Replace the existing tests that use `updateSummary(id, summary)` and `get(id).summary` with the ones above.

- [ ] **Step 2: Run to verify they fail**

Run: `node --test test/history.test.js`
Expected: FAIL

- [ ] **Step 3: Implement in `src/history.js`**

Use one private `summariesOf(entry)` helper that returns `entry.summaries ?? (entry.summary ? { overview: entry.summary } : {})`, and use it in both `get` and `updateSummary`.

- [ ] **Step 4: Run to verify they pass**

Run: `node --test test/history.test.js && npm run typecheck`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add src/history.js test/history.test.js
git commit -m "Keep overview and notes summaries per recent transcript"
```

---

### Task 3: Notes in Word and PDF exports

**Files:**
- Modify: `src/export.js` (PDF summary block ~lines 51–59, DOCX `summaryParagraphs` ~lines 124–139)
- Test: `test/export.test.js`

**Interfaces:**
- Consumes: `Summary` with `kind` and `points` (Task 1). `exportMarkdown` and `buildTxt` already use `summaryToMarkdown` / `summaryToText`, so they pick up notes from Task 1.
- Produces: no signature changes.

- [ ] **Step 1: Write the failing tests**

```js
const notesSummary = { kind: 'notes', overview: 'O.', createdAt: 0, topics: [{ title: 'A', startSec: 65, points: ['p1'] }] };

test('exportMarkdown with notes uses the Notes heading and nested points', () => {
  const md = exportMarkdown('Body.', 'Ep', notesSummary);
  assert.match(md, /## Notes\n\nO\.\n\n- \*\*1:05\*\* A\n  - p1\n/);
});

test('buildTxt with notes nests the points', () => {
  assert.equal(buildTxt('Body.', notesSummary), 'Notes\n\nO.\n\n• 1:05 A\n    – p1\n\nBody.');
});

test('exportDOCX with notes writes the Notes heading and each point', async () => {
  const out = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'exp-')), 'n.docx');
  await exportDOCX('Body.', 'Ep', out, notesSummary);
  const xml = require('node:child_process').execFileSync('unzip', ['-p', out, 'word/document.xml'], { encoding: 'utf8' });
  assert.match(xml, />Notes</);
  assert.match(xml, />p1</);
});
```

(Add `fs`, `os`, `path` and `exportDOCX` to the test file's requires if they're missing.)

- [ ] **Step 2: Run to verify they fail**

Run: `node --test test/export.test.js`
Expected: the DOCX test fails (`Summary` heading, no points). The MD and TXT tests pass already, via Task 1.

- [ ] **Step 3: Implement**

- Heading text: `summary.kind === 'notes' ? 'Notes' : 'Summary'` in both PDF and DOCX.
- DOCX: after each topic paragraph, one paragraph per point: `run('–  ' + point)`, `indent: { left: 720 }`, `spacing: { after: 40 }`.
- PDF: after each topic line, each point as `doc.text('–  ' + point, { indent: 18, lineGap: 2 })`, same font and size as the topics.

- [ ] **Step 4: Run to verify they pass, and check the PDF by eye**

Run: `node --test test/export.test.js`
Expected: PASS

Then export a notes PDF from a scratch script (`exportPDF('Body.', 'Ep', '/tmp/…/n.pdf', notesSummary)`), render it with `sips -s format png n.pdf --out n.png`, and check that the points sit indented under their topic.

- [ ] **Step 5: Commit**

```bash
git add src/export.js test/export.test.js
git commit -m "Include notes points in Word and PDF exports"
```

---

### Task 4: Card decisions in `ui-logic.js`

**Files:**
- Modify: `src/ui-logic.js` (`summaryView` ~lines 85–101, exports ~line 198)
- Test: `test/ui-logic.test.js`

**Interfaces:**
- Produces (all on `UiLogic`, usable by the renderer):
  - `otherKind(kind) -> 'overview'|'notes'`
  - `pickSummaryKind({summaries, running, lastChosen}) -> kind`: the spec's rules 1–4 (running kind; else `lastChosen` if it exists; else the existing kind; else `lastChosen`).
  - `summaryView({hasKey, summaries, shown, running, errorKind})`. `running` and `errorKind` are a kind or `null`. Returns `{card, showSummarizeButton, summarizeEnabled, canRegenerate, canMake, blockedBy, showError}`:
    - `card`: `'hidden'` when neither kind exists and `running` and `errorKind` are both null. Otherwise, for the `shown` kind: `'running'` if `running === shown`, else `'summary'` if it exists, else `'error'` if `errorKind === shown`, else `'empty'`.
    - `showSummarizeButton`: `card === 'hidden'`. `summarizeEnabled`: `hasKey`.
    - `canRegenerate`: `card === 'summary' && hasKey`. `canMake`: `card === 'empty' && hasKey`.
    - `blockedBy`: `hasKey && running && running !== shown ? running : null`. When set, the renderer disables ⟳ / Make and shows the wait tooltip.
    - `showError`: `hasKey && errorKind === shown`.
  - `exportSummary(summaries, shown) -> Summary | null`: the `shown` kind, else the other kind, else `null`.

- [ ] **Step 1: Write the failing tests** (replace the existing `summaryView` tests)

```js
const ov = { kind: 'overview', overview: 'O.', topics: [], createdAt: 0 };
const nt = { kind: 'notes', overview: 'N.', topics: [], createdAt: 0 };
const v = (o) => summaryView({ hasKey: true, summaries: {}, shown: 'overview', running: null, errorKind: null, ...o });

test('pickSummaryKind follows the open rules', () => {
  assert.equal(pickSummaryKind({ summaries: { overview: ov }, running: 'notes', lastChosen: 'overview' }), 'notes');
  assert.equal(pickSummaryKind({ summaries: { overview: ov, notes: nt }, running: null, lastChosen: 'notes' }), 'notes');
  assert.equal(pickSummaryKind({ summaries: { overview: ov }, running: null, lastChosen: 'notes' }), 'overview');
  assert.equal(pickSummaryKind({ summaries: {}, running: null, lastChosen: 'notes' }), 'notes');
});

test('summaryView: nothing yet hides the card and offers Summarize', () => {
  assert.deepEqual(v({}), { card: 'hidden', showSummarizeButton: true, summarizeEnabled: true,
    canRegenerate: false, canMake: false, blockedBy: null, showError: false });
  assert.equal(v({ hasKey: false }).summarizeEnabled, false);
});

test('summaryView: the shown kind exists', () => {
  const r = v({ summaries: { overview: ov } });
  assert.equal(r.card, 'summary');
  assert.equal(r.canRegenerate, true);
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
});

test('summaryView: removing the key while running leaves nothing blocked or makeable', () => {
  const r = summaryView({ hasKey: false, summaries: { overview: ov }, shown: 'notes', running: 'notes', errorKind: null });
  assert.equal(r.blockedBy, null);
  assert.equal(r.canMake, false);
});

test('summaryView: an error shows on the failed kind only', () => {
  assert.equal(v({ errorKind: 'notes', shown: 'notes' }).card, 'error');
  assert.equal(v({ errorKind: 'notes', shown: 'notes', summaries: { notes: nt } }).showError, true);
  assert.equal(v({ errorKind: 'notes', shown: 'overview', summaries: { overview: ov } }).showError, false);
});

test('exportSummary prefers the shown kind, then the other, then null', () => {
  assert.equal(exportSummary({ overview: ov, notes: nt }, 'notes'), nt);
  assert.equal(exportSummary({ overview: ov }, 'notes'), ov);
  assert.equal(exportSummary({}, 'overview'), null);
});
```

`card` doesn't depend on `hasKey`. Only the action flags (`canRegenerate`, `canMake`, `blockedBy`, `showError`) do.

- [ ] **Step 2: Run to verify they fail**

Run: `node --test test/ui-logic.test.js`
Expected: FAIL (`pickSummaryKind` is not a function)

- [ ] **Step 3: Implement the four functions in `src/ui-logic.js` and add them to `UiLogic`**

`ui-logic.js` is loaded as a classic script in the renderer, so use no `require` and no ES syntax beyond what the file already uses.

- [ ] **Step 4: Run to verify they pass**

Run: `node --test test/ui-logic.test.js && npm run typecheck`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add src/ui-logic.js test/ui-logic.test.js
git commit -m "Decide the summary card's view per kind in ui-logic"
```

---

### Task 5: IPC and settings in main and preload

**Files:**
- Modify: `src/main.js` (`summarize` handler ~line 225, `history-update-summary` ~line 318, `get-settings` ~line 181)
- Modify: `src/preload.js`

**Interfaces:**
- Consumes: `summarizeTranscript(text, key, kind, signal)` (Task 1). `history.updateSummary(id, kind, summary)` (Task 2).
- Produces (for the renderer):
  - `api.summarize(text: string, kind: 'overview'|'notes') -> Promise<Summary>`
  - `api.updateHistorySummary(id: string, kind, summary) -> Promise<boolean>`
  - `api.getHistory(id)` now returns `summaries` (from Task 2) instead of `summary`.
  - `get-settings` gains `autoSummarizeKind: 'overview'|'notes'` (`config.autoSummarizeKind === 'notes' ? 'notes' : 'overview'`). `set-settings` already passes it through to the config.

- [ ] **Step 1: Update the handlers**

Normalize `kind` once, in main: `const k = kind === 'notes' ? 'notes' : 'overview'`, applied to both `summarize` and `history-update-summary`. Keep the single `summaryController` and the argument-free `cancel-summary`.

- [ ] **Step 2: Update `preload.js`**

`summarize: (text, kind) => ipcRenderer.invoke('summarize', text, kind)` and `updateHistorySummary: (id, kind, summary) => ipcRenderer.invoke('history-update-summary', id, kind, summary)`.

- [ ] **Step 3: Verify**

Run: `npm test && npm run lint && npm run typecheck`
Expected: all pass. Typecheck will now flag the renderer's old calls; those are fixed in Task 6, so if it fails only on `renderer.js`, do Tasks 5 and 6 as one commit.

- [ ] **Step 4: Commit** (together with Task 6 if typecheck requires it)

```bash
git add src/main.js src/preload.js
git commit -m "Pass the summary kind through IPC and settings"
```

---

### Task 6: The card switch, nested points and auto-summarize kind in the renderer

**Files:**
- Modify: `src/index.html` (summary card ~line 1222, card CSS ~lines 883–930, Settings after `#auto-summarize-toggle` ~line 1281)
- Modify: `src/renderer.js` (summary section ~lines 958–1100, auto-summarize ~line 694, opening a recent ~line 945, exports ~lines 846–866, settings ~lines 1065–1150)

**Interfaces:**
- Consumes: `UiLogic.pickSummaryKind`, `UiLogic.summaryView`, `UiLogic.exportSummary`, `UiLogic.otherKind` (Task 4). `api.summarize(text, kind)`, `api.updateHistorySummary(id, kind, s)`, `settings.autoSummarizeKind` (Task 5).

- [ ] **Step 1: Markup and CSS**

- In `.summary-head`, after `#summary-toggle`: a segmented control `<div id="summary-kind" role="radiogroup" aria-label="Summary kind">` with two buttons, `data-kind="overview"` (Overview) and `data-kind="notes"` (Notes), using `aria-checked`. Style it with the existing tokens.
- In `#summary-body`: `<p id="summary-empty"><span id="summary-empty-text"></span><button id="summary-make"></button></p>`.
- Nested points: `#summary-topics li ul` in secondary text colour, slightly smaller.
- Give `#summary-body` `max-height: 40vh; overflow-y: auto` (Review Focus 5).
- Settings: after the auto-summarize toggle, a `form-group` with label `Make` and `<select id="auto-summarize-kind">` with Overview and Notes options.

- [ ] **Step 2: Renderer state**

Replace `currentSummary` / `summaryStatus` with:

```js
/** @type {{overview?: Summary, notes?: Summary}} */ let currentSummaries = {};
/** @type {'overview'|'notes'} */ let shownKind = 'overview';
/** @type {'overview'|'notes'|null} */ let runningKind = null;
/** @type {'overview'|'notes'|null} */ let errorKind = null;
let autoSummarizeKind = 'overview';
```

Keep `summaryErrorText`, `summaryRun` and the collapsed-state code. Add `readLastChosen()` and `writeLastChosen(kind)` for the `localStorage` key `summaryKind`, mirroring `readCollapsed` / `setCollapsed`.

- [ ] **Step 3: Behaviour**

- `renderSummary()` calls `summaryView({hasKey: hasApiKey, summaries: currentSummaries, shown: shownKind, running: runningKind, errorKind})`. It then:
  - sets the switch's `aria-checked` and renders `currentSummaries[shownKind]`, with a nested `<ul>` of points when there are any;
  - shows `#summary-empty` for `card === 'empty'`, with `No notes yet` / `No overview yet` and a `Make notes` / `Make overview` button when `canMake`;
  - disables ⟳ and Make with the wait tooltip when `blockedBy` is set;
  - shows `Making notes…` / `Summarizing…` with Cancel when `card === 'running'`.
- `runSummary(kind)`: if no key, or `runningKind` is already set, do nothing. Otherwise set `runningKind = kind`, `shownKind = kind` (not written to `localStorage`), and clear `errorKind` if it equals `kind`. Call `api.summarize(transcriptEl.value, kind)` with the existing `summaryRun` / `mediaGeneration` guards. On success, set `currentSummaries = {...currentSummaries, [kind]: s}` and `api.updateHistorySummary(historyId, kind, s)`. On a non-cancel error, set `errorKind = kind`. Always clear `runningKind` at the end.
- Clicking a switch button: `shownKind = kind; writeLastChosen(kind); renderSummary()`. No request.
- Toolbar Summarize: `runSummary(readLastChosen())`. ⟳ and Retry: `runSummary(shownKind)`. Make: `runSummary(shownKind)`. Cancel works as today, plus `runningKind = null`.
- Auto-summarize (~line 694): `runSummary(autoSummarizeKind)`.
- Opening a recent (~line 945): `currentSummaries = entry.summaries ?? {}`, then `shownKind = UiLogic.pickSummaryKind({summaries: currentSummaries, running: null, lastChosen: readLastChosen()})`.
- After a transcription finishes and before any auto run: `shownKind = readLastChosen()`.
- `clearSummary()` resets `currentSummaries = {}`, `runningKind = null` and `errorKind = null`, keeping the cancel and `summaryRun++` it already does.
- API key removed: `runningKind = null` (main already aborted).
- Exports (all five calls): `summary: UiLogic.exportSummary(currentSummaries, shownKind)`.
- Settings: load `autoSummarizeKind` from `getSettings`, and save it with `autoSummarize` (only when a key exists). In `applyKeySettings`, disable `#auto-summarize-kind` unless a key is saved and the toggle is on; re-evaluate when the toggle changes.

- [ ] **Step 4: Verify with the real app, summarize stubbed**

Run `npm test && npm run lint && npm run typecheck`: everything should pass.

Then drive the app with Playwright (pattern: `.claude/skills/run-app/test.mjs`, launched with a throwaway `--user-data-dir`). Replace the summarize handler in main so no API call is made:

```js
await app.evaluate(({ ipcMain }) => {
  ipcMain.removeHandler('summarize');
  ipcMain.handle('summarize', async (_, text, kind) => {
    await new Promise((r) => setTimeout(r, 1500));
    return { kind, overview: `${kind} overview`, createdAt: Date.now(),
      topics: Array.from({ length: kind === 'notes' ? 8 : 4 }, (_, i) => ({ title: `T${i}`, startSec: i * 60,
        ...(kind === 'notes' ? { points: Array.from({ length: 8 }, (_, j) => `point ${j}`) } : {}) })) };
  });
});
```

Also set a fake key state with `ipcMain.removeHandler('get-settings')`, returning `hasApiKey: true`. Then check and screenshot:
1. Transcribe the JFK sample, then click Summarize: the Overview appears.
2. Switch to Notes: `No notes yet` and `Make notes` appear, and no request is made (count calls in the stub).
3. Click Make notes, then switch to Overview while it runs: ⟳ is disabled with the tooltip `Wait for the notes to finish`. Switch back: `Making notes…` shows.
4. When it finishes: 8 topics with points, the card body scrolls, and the transcript is still visible.
5. Export Markdown with Notes showing (stub `dialog.showSaveDialog` as in earlier smoke tests): the file has `## Notes` and nested points.
6. Reopen the transcript from Recents with the switch last on Notes: it opens on Notes. Then remove `notes` from that entry via `api.updateHistorySummary(id, 'notes', null)`, reopen it, check it opens on Overview, and check `localStorage.summaryKind` is still `'notes'`.

- [ ] **Step 5: Commit**

```bash
git add src/index.html src/renderer.js
git commit -m "Add the Overview / Notes switch to the summary card"
```

---

### Task 7: README

**Files:**
- Modify: `README.md` (Summaries section and the Settings line)

- [ ] **Step 1: Document it**

- The Overview | Notes switch, what notes are (points under each topic), and that switching to a kind you haven't made yet asks before sending anything.
- Notes are longer, so they cost a little more and take a little longer.
- In the Settings line: auto-summarize can make Overview or Notes.

- [ ] **Step 2: Commit**

```bash
git add README.md
git commit -m "Document summary notes"
```
