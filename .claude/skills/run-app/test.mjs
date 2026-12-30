// Smoke test for the native app: builds it with mac/scripts/bundle.sh (the build step of
// mac/scripts/run.sh), then runs mac/scripts/smoke.sh, which launches it on a throwaway data
// dir, fails unless a window shows, saves a screenshot and quits it by pid.
// Pass --frame to also check that the window frame is restored after a relaunch.
import { execFileSync } from 'node:child_process';
import * as path from 'node:path';
import * as fs from 'node:fs';
import { fileURLToPath } from 'node:url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const APP_DIR   = path.resolve(__dirname, '../../..');
const MAC_DIR   = path.join(APP_DIR, 'mac');
const SHOT_DIR  = '/tmp/shots';
fs.mkdirSync(SHOT_DIR, { recursive: true });

console.log('Building Transcriber…');
execFileSync(path.join(MAC_DIR, 'scripts/bundle.sh'), { stdio: 'inherit' });

const args = process.argv.includes('--frame') ? ['--frame'] : [];
const shot = path.join(SHOT_DIR, '01-initial.png');
execFileSync(path.join(MAC_DIR, 'scripts/smoke.sh'), [...args, shot], { stdio: 'inherit' });
console.log('Done.');
