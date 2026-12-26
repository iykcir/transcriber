const { app, BrowserWindow, ipcMain, dialog, Menu, shell, net, Notification, safeStorage, session, desktopCapturer, systemPreferences } = require('electron');
const path = require('path');
const fs = require('fs');
const os = require('os');

// Electron GUI apps launch without the user's shell PATH, so tools installed
// via Homebrew (cmake, ffmpeg, etc.) are invisible to child processes.
// Prepend the common Homebrew and system tool paths to fix this.
const EXTRA_PATHS = ['/opt/homebrew/bin', '/opt/homebrew/sbin', '/usr/local/bin', '/usr/local/sbin'];
process.env.PATH = [...EXTRA_PATHS, ...(process.env.PATH || '').split(':').filter(Boolean)].join(':');

let mainWindow;

const { createHistoryStore } = require('./history');
const history = createHistoryStore(path.join(app.getPath('userData'), 'history.json'));
// Newer release found by the launch-time check: { version, url } or null.
let availableUpdate = null;

const CONFIG_PATH = path.join(app.getPath('userData'), 'config.json');

function readConfig() {
  try {
    if (fs.existsSync(CONFIG_PATH)) {
      return JSON.parse(fs.readFileSync(CONFIG_PATH, 'utf8'));
    }
  } catch {}
  return {};
}

function writeConfig(data) {
  const current = readConfig();
  fs.writeFileSync(CONFIG_PATH, JSON.stringify({ ...current, ...data }, null, 2));
}

// Since Electron 43, open/save dialogs without a folder in defaultPath start
// in Downloads and macOS no longer restores the last folder, so remember it.
function lastDialogDir() {
  const dir = readConfig().lastDialogDir;
  return dir && fs.existsSync(dir) ? dir : app.getPath('documents');
}

function rememberDialogDir(filePath) {
  writeConfig({ lastDialogDir: path.dirname(filePath) });
}

const { createKeyStore } = require('./api-key');
const apiKey = createKeyStore({ readConfig, writeConfig, safeStorage });

function createWindow() {
  mainWindow = new BrowserWindow({
    width: 900,
    height: 700,
    minWidth: 700,
    minHeight: 550,
    titleBarStyle: 'hiddenInset',
    vibrancy: 'under-window',
    visualEffectState: 'active',
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
    },
    icon: path.join(__dirname, '..', 'assets', 'icon.png'),
  });

  mainWindow.loadFile(path.join(__dirname, 'index.html'));

  // The app is a single page; never let a stray file drop (or anything else)
  // navigate the window away from it.
  mainWindow.webContents.on('will-navigate', (e) => e.preventDefault());

  // Once per launch, unless turned off in Settings. Failures are silent.
  // Deferred a few seconds so the request doesn't compete with startup (a
  // request fired right at load also breaks automation attaching to main).
  mainWindow.webContents.once('did-finish-load', async () => {
    await new Promise((r) => setTimeout(r, 3000));
    if (readConfig().checkUpdates === false) return;
    // net.fetch uses Chromium's network stack, so system proxy settings apply.
    const update = await require('./update-check').checkForUpdate(app.getVersion(), net.fetch);
    if (!update) return;
    availableUpdate = update;
    mainWindow?.webContents.send('update-available', { version: update.version });
  });
}

function buildMenu() {
  /** @type {Electron.MenuItemConstructorOptions[]} */
  const template = [
    {
      label: 'Transcriber',
      submenu: [
        { label: 'About Transcriber', click: () => showAbout() },
        { type: 'separator' },
        { label: 'Settings...', accelerator: 'CmdOrCtrl+,', click: () => mainWindow.webContents.send('open-settings') },
        { type: 'separator' },
        { role: 'services' },
        { type: 'separator' },
        { role: 'hide' },
        { role: 'hideOthers' },
        { role: 'unhide' },
        { type: 'separator' },
        { role: 'quit' },
      ],
    },
    {
      label: 'File',
      submenu: [
        {
          label: 'Open Audio...',
          accelerator: 'CmdOrCtrl+O',
          click: async () => {
            const result = await dialog.showOpenDialog(mainWindow, {
              title: 'Open Audio File',
              defaultPath: lastDialogDir(),
              filters: [
                { name: 'Audio & Video Files', extensions: ['mp3', 'mp4', 'm4a', 'wav', 'ogg', 'webm', 'flac', 'mov', 'mkv', 'avi', 'm4v', 'wmv', '3gp', 'ts'] },
              ],
              properties: ['openFile'],
            });
            if (!result.canceled && result.filePaths.length > 0) {
              rememberDialogDir(result.filePaths[0]);
              mainWindow.webContents.send('file-selected', result.filePaths[0]);
            }
          },
        },
        { type: 'separator' },
        { role: 'close' },
      ],
    },
    {
      label: 'Edit',
      submenu: [
        { role: 'undo' },
        { role: 'redo' },
        { type: 'separator' },
        { role: 'cut' },
        { role: 'copy' },
        { role: 'paste' },
        { role: 'selectAll' },
      ],
    },
    {
      label: 'View',
      submenu: [
        { role: 'reload' },
        { role: 'toggleDevTools' },
        { type: 'separator' },
        { role: 'resetZoom' },
        { role: 'zoomIn' },
        { role: 'zoomOut' },
        { type: 'separator' },
        { role: 'togglefullscreen' },
      ],
    },
    {
      label: 'Help',
      submenu: [
        { label: 'About Transcriber', click: () => showAbout() },
        {
          label: 'whisper.cpp on GitHub',
          click: () => shell.openExternal('https://github.com/ggerganov/whisper.cpp'),
        },
      ],
    },
  ];

  Menu.setApplicationMenu(Menu.buildFromTemplate(template));
}

function showAbout() {
  dialog.showMessageBox(mainWindow, {
    type: 'info',
    title: 'About Transcriber',
    message: 'Transcriber',
    detail: `Version ${app.getVersion()}\n\nOffline audio transcription powered by whisper.cpp.\n\n© 2024`,
    buttons: ['OK'],
  });
}

// IPC handlers
ipcMain.handle('get-settings', async () => {
  const config = readConfig();
  return {
    language:   config.language   || 'auto',
    timestamps: config.timestamps || false,
    model:      config.model      || 'base',
    translate:  config.translate  || false,
    checkUpdates: config.checkUpdates !== false,
    prompt:     config.prompt     || '',
    keepHistory: config.keepHistory !== false,
    removeFillers: config.removeFillers !== false,
    autoSummarize: config.autoSummarize === true,
    autoSummarizeKind: summaryKind(config.autoSummarizeKind),
    hasApiKey: await apiKey.has(),
  };
});

ipcMain.handle('set-settings', (_, settings) => {
  // The key only changes through set-api-key / remove-api-key.
  const rest = { ...settings };
  delete rest.anthropicKeyEnc;
  writeConfig(rest);
  // Turning history off also forgets what was kept.
  if (settings.keepHistory === false) history.clear();
});

// The API key goes in but never comes back out: the renderer only learns
// whether one is saved (hasApiKey in get-settings).
ipcMain.handle('set-api-key', async (_, key) => {
  try {
    await apiKey.save(key);
    return { ok: true };
  } catch (err) {
    return { ok: false, error: err.message };
  }
});
ipcMain.handle('remove-api-key', () => {
  summaryController?.abort();
  apiKey.remove();
});

/** Anything but 'notes' from the renderer or config is an overview. @param {unknown} kind */
function summaryKind(kind) {
  return kind === 'notes' ? 'notes' : 'overview';
}

// One summary request at a time; starting another (or cancelling) aborts the
// one in flight. Errors reach the renderer already written for people.
/** @type {AbortController | null} */
let summaryController = null;
ipcMain.handle('summarize', async (_, text, kind) => {
  const { summarizeTranscript, summaryErrorMessage } = require('./summarize');
  const key = await apiKey.get();
  if (!key) throw new Error('Add your Anthropic API key in Settings.');
  summaryController?.abort();
  const controller = new AbortController();
  summaryController = controller;
  try {
    return await summarizeTranscript(text, key, summaryKind(kind), controller.signal);
  } catch (err) {
    throw new Error(summaryErrorMessage(err), { cause: err });
  } finally {
    if (summaryController === controller) summaryController = null;
  }
});
ipcMain.handle('cancel-summary', () => summaryController?.abort());

// Spotify / Apple Podcasts episode link → the episode's public audio URL.
// A newer request aborts the previous one; the renderer ignores late results.
/** @type {AbortController | null} */
let podcastController = null;
ipcMain.handle('resolve-podcast-link', async (_, url) => {
  const { resolvePodcastLink, podcastErrorMessage } = require('./podcast-link');
  podcastController?.abort();
  const controller = new AbortController();
  podcastController = controller;
  try {
    return await resolvePodcastLink(String(url), {
      fetch: net.fetch,
      regions: [app.getLocaleCountryCode().toLowerCase(), 'us'].filter(Boolean),
      signal: controller.signal,
    });
  } catch (err) {
    throw new Error(podcastErrorMessage(err), { cause: err });
  } finally {
    if (podcastController === controller) podcastController = null;
  }
});
// spotify.link short link → the open.spotify.com link it stands for.
ipcMain.handle('expand-podcast-link', async (_, url) => {
  const { expandPodcastLink, podcastErrorMessage } = require('./podcast-link');
  try {
    return await expandPodcastLink(String(url), { fetch: net.fetch });
  } catch (err) {
    throw new Error(podcastErrorMessage(err), { cause: err });
  }
});

// Shows progress on the Dock icon and, if the user has switched away, a
// notification when the run ends.
function finishJob(outcome, displayName) {
  mainWindow?.setProgressBar(-1);
  const { jobNotice } = require('./notify');
  const notice = jobNotice({ outcome, name: displayName, focused: !!mainWindow?.isFocused() });
  if (!notice || !Notification.isSupported()) return;
  const n = new Notification(notice);
  n.on('click', () => { mainWindow?.show(); mainWindow?.focus(); });
  n.show();
}

ipcMain.handle('transcribe', async (_, filePath, startSec, endSec, displayName) => {
  const { transcribeAudio } = require('./transcribe');
  const config = readConfig();
  const language  = config.language  || 'auto';
  const timestamps = config.timestamps || false;
  const model     = config.model     || 'base';
  const translate = config.translate  || false;
  const prompt    = config.prompt    || '';
  const removeFillers = config.removeFillers !== false;
  const progress = (channel) => (pct) => {
    mainWindow?.setProgressBar(pct / 100);
    mainWindow?.webContents.send(channel, pct);
  };
  try {
    const text = await transcribeAudio(filePath, language, timestamps, model, translate,
      progress('transcription-progress'),
      progress('model-download-progress'),
      startSec ?? null, endSec ?? null, prompt, removeFillers,
      (seg) => mainWindow?.webContents.send('transcription-segment', seg),
    );
    finishJob('done', displayName);
    return text;
  } catch (err) {
    finishJob(err.message === 'Cancelled' ? 'cancelled' : 'failed', displayName);
    throw err;
  }
});

// Recent transcripts. Adding is skipped while history is turned off.
ipcMain.handle('history-list', () => history.list());
ipcMain.handle('history-get', (_, id) => history.get(id));
ipcMain.handle('history-add', (_, entry) => (readConfig().keepHistory === false ? null : history.add(entry)));
ipcMain.handle('history-update', (_, id, text) => history.update(id, { text }));
ipcMain.handle('history-update-summary', (_, id, kind, summary) => history.updateSummary(id, summaryKind(kind), summary));
ipcMain.handle('history-remove', (_, id) => history.remove(id));

// Opens only the release page main itself found; the renderer can't pass a URL.
ipcMain.handle('open-release-page', () => {
  if (availableUpdate) shell.openExternal(availableUpdate.url);
});

ipcMain.handle('cancel-transcription', () => require('./transcribe').cancelTranscription());

ipcMain.handle('get-waveform-peaks', async (_, filePath) => {
  const { getWaveformPeaks } = require('./transcribe');
  return getWaveformPeaks(filePath);
});

// Each export format shares the same flow: prompt for a destination, then
// write. `write` gets (transcript, filename, outPath, summary); ./export is required
// lazily so pdfkit/docx don't load at app startup.
const EXPORT_FORMATS = {
  'save-txt':  { title: 'Text', name: 'Text File', ext: 'txt',
    write: (t, _f, out, sum) => fs.writeFileSync(out, require('./export').buildTxt(t, sum), 'utf8') },
  'save-md':   { title: 'Markdown', name: 'Markdown', ext: 'md',
    write: (t, f, out, sum) => fs.writeFileSync(out, require('./export').exportMarkdown(t, f, sum), 'utf8') },
  'save-srt':  { title: 'Subtitles', name: 'SubRip Subtitle', ext: 'srt',
    write: (t, _f, out) => fs.writeFileSync(out, require('./export').exportSRT(t), 'utf8') },
  'save-docx': { title: 'Word Document', name: 'Word Document', ext: 'docx',
    write: (t, f, out, sum) => require('./export').exportDOCX(t, f, out, sum) },
  'save-pdf':  { title: 'PDF', name: 'PDF', ext: 'pdf',
    write: (t, f, out, sum) => require('./export').exportPDF(t, f, out, sum) },
};

for (const [channel, fmt] of Object.entries(EXPORT_FORMATS)) {
  ipcMain.handle(channel, async (_, { transcript, filename, summary }) => {
    const result = await dialog.showSaveDialog(mainWindow, {
      title: `Save Transcript as ${fmt.title}`,
      defaultPath: path.join(lastDialogDir(), `${filename}.${fmt.ext}`),
      filters: [{ name: fmt.name, extensions: [fmt.ext] }],
    });
    if (result.canceled) return null;
    rememberDialogDir(result.filePath);
    await fmt.write(transcript, filename, result.filePath, summary ?? null);
    return result.filePath;
  });
}

ipcMain.handle('translate-text', async (_, text) => {
  const { translate } = require('@vitalets/google-translate-api');
  // Chunk large texts to stay within API limits (~5000 chars per request)
  const CHUNK = 4800;
  const chunks = [];
  for (let i = 0; i < text.length; i += CHUNK) chunks.push(text.slice(i, i + CHUNK));
  const results = await Promise.all(chunks.map(c => translate(c, { to: 'en' })));
  return results.map(r => r.text).join('');
});

ipcMain.handle('save-recording', (_, buffer) => {
  const tmpPath = path.join(os.tmpdir(), `recording-${Date.now()}.webm`);
  fs.writeFileSync(tmpPath, Buffer.from(buffer));
  return tmpPath;
});

ipcMain.handle('get-file-info', async (_, filePath) => {
  const stat = fs.statSync(filePath);
  return {
    name: path.basename(filePath),
    size: stat.size,
    ext: path.extname(filePath).slice(1),
  };
});

// macOS Screen Recording permission. When it's denied, getDisplayMedia fails
// with an unhelpful "Invalid capture constraints", so the renderer asks first.
// 'not-determined' is allowed through so macOS can show its prompt.
function screenAccessBlocked() {
  if (process.platform !== 'darwin') return false;
  const status = systemPreferences.getMediaAccessStatus('screen');
  return status === 'denied' || status === 'restricted';
}

ipcMain.handle('screen-access-blocked', () => screenAccessBlocked());

app.whenReady().then(() => {
  // getDisplayMedia (the System audio button) is refused with "Not supported"
  // unless the app grants a source. Grant the main screen plus loopback audio;
  // the renderer drops the video track and keeps only the system audio.
  session.defaultSession.setDisplayMediaRequestHandler((_request, callback) => {
    // Without Screen Recording permission the sources can't be captured.
    if (screenAccessBlocked()) {
      callback(null);
      return;
    }
    desktopCapturer.getSources({ types: ['screen'] })
      .then(sources => callback(sources.length ? { video: sources[0], audio: 'loopback' } : null))
      .catch(() => callback(null));
  });

  buildMenu();
  createWindow();

  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) createWindow();
  });
});

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit();
});
