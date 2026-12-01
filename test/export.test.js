const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { exportSRT, exportMarkdown, exportDOCX, buildTxt } = require('../src/export');

test('plain transcript with paragraphs becomes one valid SRT cue (no blank lines inside)', () => {
  const srt = exportSRT('First paragraph here.\n\nSecond paragraph.\n\n\nThird.');
  const cues = srt.trim().split(/\n\s*\n/);
  assert.equal(cues.length, 1);
  assert.match(cues[0], /^1\n00:00:00,000 --> /);
  assert.match(cues[0], /First paragraph here\.\nSecond paragraph\.\nThird\.$/);
});

test('timestamped transcript keeps one cue per segment', () => {
  const srt = exportSRT('[00:00:00.000 --> 00:00:02.500]   Hello there.\n[00:00:02.500 --> 00:00:04.000]   General Kenobi.');
  assert.equal(srt, '1\n00:00:00,000 --> 00:00:02,500\nHello there.\n\n2\n00:00:02,500 --> 00:00:04,000\nGeneral Kenobi.\n');
});

const summary = { overview: 'O.', topics: [{ title: 'A', startSec: 65 }], createdAt: 0 };

test('exportMarkdown puts the summary before the divider and transcript', () => {
  const md = exportMarkdown('Body text.', 'Ep', summary);
  const iSummary = md.indexOf('## Summary');
  assert.ok(iSummary > 0);
  assert.ok(iSummary < md.indexOf('---'));
  assert.ok(md.indexOf('---') < md.indexOf('Body text.'));
  assert.match(md, /- \*\*1:05\*\* A/);
});

test('exportMarkdown without a summary is unchanged', () => {
  assert.equal(exportMarkdown('Body text.', 'Ep', null), exportMarkdown('Body text.', 'Ep'));
  assert.doesNotMatch(exportMarkdown('Body text.', 'Ep', null), /Summary/);
});

test('buildTxt prepends the summary only when there is one', () => {
  assert.equal(buildTxt('Body.', null), 'Body.');
  assert.equal(buildTxt('Body.', summary), 'Summary\n\nO.\n\n• 1:05 A\n\nBody.');
});

const notesSummary = { kind: 'notes', overview: 'O.', createdAt: 0, topics: [{ title: 'A', startSec: 65, points: ['p1'] }] };
const docxText = async (s) => {
  const out = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'exp-')), 'n.docx');
  await exportDOCX('Body.', 'Ep', out, s);
  return execFileSync('unzip', ['-p', out, 'word/document.xml'], { encoding: 'utf8' });
};

test('exportMarkdown with notes uses the Notes heading and nested points', () => {
  const md = exportMarkdown('Body.', 'Ep', notesSummary);
  assert.match(md, /## Notes\n\nO\.\n\n- \*\*1:05\*\* A\n {2}- p1\n/);
});

test('buildTxt with notes nests the points', () => {
  assert.equal(buildTxt('Body.', notesSummary), 'Notes\n\nO.\n\n• 1:05 A\n    – p1\n\nBody.');
});

test('exportDOCX with notes writes the Notes heading and each point', async () => {
  const xml = await docxText(notesSummary);
  assert.match(xml, />Notes</);
  assert.doesNotMatch(xml, />Summary</);
  assert.match(xml, />– {2}p1</);
});

test('exportDOCX with an overview keeps the Summary heading', async () => {
  assert.match(await docxText(summary), />Summary</);
});
