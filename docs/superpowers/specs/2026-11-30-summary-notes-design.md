# Summary notes: an Overview / Notes switch

Builds on [the summaries design](2026-11-22-summaries-design.md), which listed
"several summary styles or lengths" as a non-goal. This changes that for one second kind.

## Intent

Today every summary is a short overview: at most 3 sentences plus 4–6 topic titles,
written for someone deciding whether to listen. That still suits most recordings. But
sometimes Rick wants **more detail, like someone taking notes**: what was actually said
under each topic, not just the topic's name.

Because it's only *sometimes*, the choice is made per transcript, not as a setting.
And because the overview is still useful on the same recording, both kinds can exist
side by side for one transcript.

## Goals

- A second kind of summary, **Notes**: the same overview and topics (with start times),
  plus 3–6 short points under each topic.
- An **Overview | Notes switch** on the Summary card. Each transcript can keep both
  kinds; once both exist, flipping between them is instant and makes no request.
- Notes are saved with recent transcripts, and included in TXT, Markdown, DOCX and PDF
  exports, with the points nested under their topic.
- Auto-summarize can be set to make Overview (the default) or Notes.

## Non-goals

- Free-text instructions for how summaries are written (a "summary instructions" box in
  Settings). Considered and set aside: it's a global setting, which doesn't fit
  "sometimes". It could be added on top of this later.
- Any kinds beyond Overview and Notes, or length sliders.
- Clicking a topic time to jump in the audio.
- Generating both kinds in one request, or making the other kind ahead of time.

## Anti-goals (failure even if it "works")

- **Text sent to Anthropic without an explicit action.** Flipping the switch to a kind
  that doesn't exist yet must not start a request on its own. The user clicks a button
  (or has auto-summarize on).
- **Losing an existing summary.** Making notes never replaces or clears the overview,
  and vice versa. Summaries saved before this change keep showing.
- **Notes that read as invented.** The points must come from the transcript: names,
  numbers, decisions, claims, notable quotes. Not general commentary.
- Notes making the card unskimmable: the overview and topic titles stay on top, with
  points visibly nested under each title.

## Approaches considered

| | Approach | Trade-off |
|---|---|---|
| **1 (chosen)** | Overview / Notes switch on the Summary card; each transcript keeps both kinds | Most new UI, and history stores two summaries per transcript. Flipping back and forth is free once both exist, which fits "sometimes". |
| 2 | A second "Take notes" button; notes replace the overview | Simpler storage, but going back to the overview means another request. |
| 3 | Free-text summary instructions in Settings | Most flexible, but global (doesn't fit "sometimes"), and can't add points to the card without 1 or 2's format change anyway. |

For the shape of notes, Rick picked **points nested under each topic** over free-form
notes, so timestamps, the card's structure and exports keep their shape.

## Design

### What the user sees

```
┌ Summary   [Overview | Notes]              ⟳  ▾ ┐
│ Two founders discuss why their startup pivoted  │
│ from hardware to software…                      │
│ • 00:04 Early hardware struggles                │
│     – First batch of 500 units: 30% failed      │
│     – Shenzhen manufacturer couldn't fix it     │
│ • 00:18 The pivot decision                      │
│     – Customers mostly used the companion app   │
└─────────────────────────────────────────────────┘
```

- **The switch** sits in the card header, between the "Summary ▾" title and ⟳. It's
  shown whenever the card is shown.
- **Viewing a kind that exists:** the card shows it. ⟳ makes that kind again.
- **Viewing a kind that doesn't exist yet:** the card shows "No notes yet" (or "No
  overview yet") and a **Make notes** / **Make overview** button. No request starts until
  that button is clicked. Without an API key the button isn't shown, only the line.
- **Making a kind:** the card shows "Making notes…" / "Summarizing…" with Cancel, on that
  kind's view. Flipping to the other kind while it runs shows the other kind and doesn't
  cancel the request; flipping back shows the progress again.
- **Only one kind is made at a time** (Claude's call). While one kind is being made, the
  other view's **Make …** button and ⟳ are disabled, with the tooltip "Wait for the
  notes to finish" (or "…the overview…"). Nothing is queued, and starting one never
  silently cancels the other. So the renderer keeps a single run counter, and the main
  process keeps one request and the argument-free `cancel-summary`.
- **Starting a run shows it** (Claude's call). Whenever a kind starts being made, whether
  from auto-summarize, the toolbar's Summarize button, Make …, ⟳ or Retry, the card
  switches to that kind's view, so its progress and any error are visible. It stays on
  that view when the run finishes.
- **Errors** show on the view of the kind that failed, with Retry, as today.
- **Which kind the card opens on** (Claude's call), when a transcript is shown (a
  transcription finishing, or a recent transcript reopened):
  1. a kind being made, if there is one (see "Starting a run shows it");
  2. otherwise the kind last chosen on the switch, if it exists for this transcript;
  3. otherwise the kind that does exist;
  4. otherwise (neither exists) the kind last chosen on the switch.

  The "last chosen" kind is remembered across transcripts like the collapsed state is,
  and **only a click on the switch changes it**. Automatic switches (rules 1 and 3) don't.
- **The toolbar's Summarize button** (shown when a transcript has no summary of either
  kind) makes the kind last chosen on the switch, Overview by default. (Claude's call.)
- Notes points are a nested list under each topic, in a slightly smaller or secondary
  style so the topic titles still stand out.

### Settings

- Under **Summarize automatically after transcribing**: a **Make** choice of
  **Overview** or **Notes**, stored as `autoSummarizeKind` (`'overview'` by default).
  Enabled only while the toggle is on and a key is saved, like the toggle itself.

### The request (`src/summarize.js`)

- `buildSummaryRequest(transcript, kind)`, with `kind` either `'overview'` or `'notes'`.
  Model, effort, fallback, `max_tokens` and non-streaming are unchanged.
- **Overview** prompt and schema are unchanged.
- **Notes** uses its own system prompt and schema:
  - The reader wants notes as if someone listened and took them, to know what was said
    without listening.
  - The same overview (at most 3 sentences), then 4–8 topics in order, each with 3–6
    short points: concrete names, numbers, decisions, claims and notable quotes from that
    part. Same timestamp rule and same "transcript's language, invent nothing" rule.
  - The schema adds `points: string[]`, required on each topic.
- `normalizeSummary(raw, kind)`: for notes, keeps up to 8 topics and up to 8 non-empty,
  trimmed points per topic. A notes topic with no points is kept, with an empty list.
  Overview normalizing is unchanged (6 topics, no points).
- The `Summary` type gains `kind: 'overview' | 'notes'`, and topics gain optional
  `points?: string[]`.
- IPC `summarize(text)` becomes `summarize(text, kind)`. Still one request at a time in
  the main process: starting another (of either kind) aborts the one running.
  (Claude's call. The UI only allows one running at a time anyway.)

### Saving

- A history entry's `summary` becomes `summaries: { overview?: Summary, notes?: Summary }`.
- **Old entries:** an entry with the old `summary` field and no `summaries` reads as
  `{ overview: summary }`. It's rewritten in the new shape the next time that entry's
  summaries change. No bulk migration.
- IPC `history-update-summary(id, summary)` becomes `history-update-summary(id, kind, summary)`,
  setting or clearing just that kind.
- `get` returns `summaries` (always an object, possibly empty). `list` still leaves
  summaries out.
- With "Keep recent transcripts" off, both kinds live in renderer memory only, as today.

### Export

- An export includes **the kind showing on the card**. If that kind doesn't exist for the
  transcript, it uses the other one. (Claude's call.)
- The section heading is **Summary** for an overview and **Notes** for notes.
- Points are nested under their topic in every format:
  - **TXT:** the topic line as today (`• 00:04 Title`), then each point indented as
    `    – point`.
  - **Markdown:** a nested list (`  - point`) under each topic item.
  - **DOCX:** bullets one level in from the topic bullets.
  - **PDF:** indented lines under each topic, in the body font.
- SRT is unchanged.

### Flow

- When transcription finishes and `shouldAutoSummarize` says yes, make
  `autoSummarizeKind`.
- New media or closing the file clears both kinds and cancels a running request, as
  `clearSummary` does today.
- Editing or translating the transcript doesn't clear either kind. ⟳ refreshes the kind
  on screen.

### Docs and tests

- README, Summaries section: the Overview / Notes switch, and that notes are longer, so
  they cost a little more and take a little longer.
- Tests:
  - `summarize.js`: the notes request (schema has `points`, prompt asks for notes), the
    overview request unchanged, normalizing points (trim, drop empty, caps), and
    `summaryToText` / `summaryToMarkdown` with and without points, with each heading.
  - `history.js`: an old `summary` entry reads as an overview; updating one kind leaves
    the other alone; clearing a kind.
  - `ui-logic.js`: the card's view for each mix of kind on screen, which kinds exist,
    running/error state and key present or not, and the "which kind to open on" rule.
  - `export.js`: each format with notes, including the nested points.
  - The API call itself stays untested, as before.

## Left to the builder

- Exact styling of the switch and the nested points, following the existing tokens in
  `index.html`. A segmented control matching the app's controls.
- Exact wording of the notes prompt within the rules above.
- How the renderer keeps per-kind status (running/error) internally.
