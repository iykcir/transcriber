// Interactive driver for the native app. `build` runs the build step of mac/scripts/run.sh
// (mac/scripts/bundle.sh); `launch` starts the built app on a throwaway data dir
// (TRANSCRIBER_DATA_DIR) so your own history and settings are never touched; `run` is
// mac/scripts/run.sh itself, which builds and opens the app normally, on your own data.
// Only the pid this driver started is ever signalled, never the bundle id.
import { spawn, execFileSync } from 'node:child_process';
import * as readline from 'node:readline';
import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const APP_DIR = path.resolve(__dirname, '../../..');
const MAC_DIR = path.join(APP_DIR, 'mac');
const SHOT_DIR = process.env.SCREENSHOT_DIR || '/tmp/shots';
fs.mkdirSync(SHOT_DIR, { recursive: true });

const appBin = path.join(MAC_DIR, 'dist/Transcriber.app/Contents/MacOS/Transcriber');
const WORK = fs.mkdtempSync(path.join(os.tmpdir(), 'transcriber-driver-'));

// Prints "number width height x y" for each on-screen layer-0 window of a pid.
const WIN_SWIFT = `
import CoreGraphics
let pid = Int32(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
for w in list where (w[kCGWindowOwnerPID as String] as? Int32) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
    let b = w[kCGWindowBounds as String] as? [String: Double] ?? [:]
    if (b["Width"] ?? 0) > 0 && (b["Height"] ?? 0) > 0 {
        print(w[kCGWindowNumber as String] as? Int ?? 0, Int(b["Width"]!), Int(b["Height"]!), Int(b["X"] ?? 0), Int(b["Y"] ?? 0))
    }
}
`;
let winTool = null;
function windows(pid) {
  if (!winTool) {
    fs.writeFileSync(path.join(WORK, 'win.swift'), WIN_SWIFT);
    winTool = path.join(WORK, 'win');
    execFileSync('swiftc', ['-O', path.join(WORK, 'win.swift'), '-o', winTool], { stdio: 'ignore' });
  }
  return execFileSync(winTool, [String(pid)]).toString().trim().split('\n').filter(Boolean);
}

let app = null;

const COMMANDS = {
  build() {
    execFileSync(path.join(MAC_DIR, 'scripts/bundle.sh'), { stdio: 'inherit' });
  },

  async launch() {
    if (app) return console.log('already launched, pid', app.pid);
    if (!fs.existsSync(appBin)) COMMANDS.build();
    const dataDir = process.env.TRANSCRIBER_DATA_DIR || fs.mkdtempSync(path.join(WORK, 'data-'));
    app = spawn(appBin, [], { env: { ...process.env, TRANSCRIBER_DATA_DIR: dataDir }, stdio: 'ignore' });
    app.on('exit', () => { app = null; });
    for (let i = 0; i < 40; i++) {
      await new Promise(r => setTimeout(r, 500));
      if (!app) return console.log('ERROR: the app exited');
      if (windows(app.pid).length) return console.log('launched. pid', app.pid, 'data', dataDir);
    }
    console.log('ERROR: no window after 20 s, pid', app.pid);
  },

  run() {
    execFileSync(path.join(MAC_DIR, 'scripts/run.sh'), { stdio: 'inherit' });
  },

  ss(name) {
    if (!app) return console.log('ERROR: launch first');
    const [win] = windows(app.pid);
    if (!win) return console.log('ERROR: no window');
    const f = path.join(SHOT_DIR, (name || `ss-${Date.now()}`) + '.png');
    execFileSync('screencapture', ['-x', '-o', '-l', win.split(' ')[0], f]);
    console.log('screenshot:', f);
  },

  windows() {
    if (!app) return console.log('ERROR: launch first');
    for (const w of windows(app.pid)) console.log(' ', w);
  },

  async quit() {
    if (!app) return;
    const proc = app;
    proc.kill('SIGTERM');
    await new Promise(r => { proc.once('exit', r); setTimeout(r, 5_000); });
    app = null;
  },
  help() { console.log('commands:', Object.keys(COMMANDS).join(', ')); },
};

const stdin = fs.createReadStream(null, { fd: fs.openSync('/dev/stdin', 'r') });
const rl = readline.createInterface({ input: stdin, output: process.stdout, prompt: 'driver> ' });

rl.on('line', async line => {
  const [cmd, ...rest] = line.trim().split(/\s+/);
  if (!cmd) return rl.prompt();
  const fn = COMMANDS[cmd];
  if (!fn) { console.log('unknown:', cmd, '— try: help'); return rl.prompt(); }
  try { await fn(rest.join(' ')); } catch (e) { console.log('ERROR:', e.message); }
  if (cmd === 'quit') { rl.close(); }
  rl.prompt();
});
rl.on('close', async () => { await COMMANDS.quit(); fs.rmSync(WORK, { recursive: true, force: true }); process.exit(0); });

console.log('Transcriber driver — "launch" to start, "help" for commands');
rl.prompt();
