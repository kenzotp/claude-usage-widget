'use strict';
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFile } = require('node:child_process');
const core = require('./core');

const LOCAL_FILE = path.join(os.homedir(), '.claude', 'usage-widget', 'rate_limits.json');

// Claude Code writes a transcript on every message, whichever app or editor runs it. The newest write is the
// last time Claude was used.
const PROJECTS_DIR = path.join(os.homedir(), '.claude', 'projects');

// The probe's own working folder, named the way Claude Code names project folders. Never counts as activity.
const PROBE_PROJECT = path.join(os.homedir(), '.claude', 'usage-widget', 'probe').replace(/[^A-Za-z0-9]/g, '-');

function activityAt() {
  let newest = null;
  try {
    for (const dir of fs.readdirSync(PROJECTS_DIR, { withFileTypes: true })) {
      if (!dir.isDirectory() || dir.name === PROBE_PROJECT) continue;
      for (const f of fs.readdirSync(path.join(PROJECTS_DIR, dir.name))) {
        if (!f.endsWith('.jsonl')) continue;
        try {
          const m = fs.statSync(path.join(PROJECTS_DIR, dir.name, f)).mtimeMs;
          if (newest == null || m > newest) newest = m;
        } catch {}
      }
    }
  } catch {}
  return newest;
}

function readLocal() {
  try { return core.parseLocal(fs.readFileSync(LOCAL_FILE, 'utf8')); } catch { return null; }
}

// Probe: ask Claude Code itself. A one-token headless call (about 1,700 input tokens, a fraction of a cent) reports the
// five-hour and seven-day utilization in its rate_limit_event. Claude Code handles and refreshes its own login.
const PROBE_DIR = path.join(os.homedir(), '.claude', 'usage-widget', 'probe');
const PROBE_ARGS = ['-p', '.', '--model', 'haiku', '--output-format', 'stream-json', '--verbose', '--no-session-persistence',
  '--tools', '', '--system-prompt', 'Reply with one character.', '--disable-slash-commands', '--strict-mcp-config',
  '--setting-sources', 'project,local'];

function isExecutable(file) {
  try { return fs.statSync(file).isFile() && (process.platform === 'win32' || (fs.statSync(file).mode & 0o111) !== 0); } catch { return false; }
}

// Search one folder tree (bundled copies live inside version folders) for an executable called claude.
function findIn(root, exeName, depth = 5) {
  if (depth < 0) return null;
  let entries;
  try { entries = fs.readdirSync(root, { withFileTypes: true }); } catch { return null; }
  for (const e of entries) if (e.isFile() && e.name === exeName && isExecutable(path.join(root, e.name))) return path.join(root, e.name);
  for (const e of entries) if (e.isDirectory()) { const hit = findIn(path.join(root, e.name), exeName, depth - 1); if (hit) return hit; }
  return null;
}

// Apps started from a launcher often have no shell PATH, so look in the usual places, including the copies the
// Claude desktop app and the VS Code extension bundle.
function findClaude() {
  const exe = process.platform === 'win32' ? 'claude.exe' : 'claude';
  const home = os.homedir();
  const candidates = [
    path.join(home, '.local', 'bin', exe), path.join(home, '.claude', 'local', exe),
    '/opt/homebrew/bin/claude', '/usr/local/bin/claude',
    ...(process.env.PATH || '').split(path.delimiter).filter(Boolean).map((d) => path.join(d, exe)),
  ];
  const hit = candidates.find(isExecutable);
  if (hit) return hit;
  const newestFirst = (a, b) => b.localeCompare(a, undefined, { numeric: true });
  const appData = process.platform === 'win32' ? process.env.APPDATA : path.join(home, 'Library', 'Application Support');
  const roots = [];
  if (appData) roots.push(path.join(appData, 'Claude', 'claude-code'));
  roots.push(path.join(home, '.vscode', 'extensions'));
  for (const root of roots) {
    let names = [];
    try { names = fs.readdirSync(root).sort(newestFirst); } catch { continue; }
    for (const n of names) {
      if (root.endsWith('extensions') && !n.startsWith('anthropic.claude-code')) continue;
      const found = findIn(path.join(root, n), exe);
      if (found) return found;
    }
  }
  return null;
}

// Pull the usage out of the stream-json output.
function parseProbe(text) {
  for (const line of String(text).split('\n')) {
    let o;
    try { o = JSON.parse(line); } catch { continue; }
    const w = o && o.type === 'rate_limit_event' && o.rate_limit_info && o.rate_limit_info.unifiedWindows;
    if (!w) continue;
    const limit = (key) => {
      const x = w[key];
      if (!x || typeof x.utilization !== 'number') return null;
      return { percent: x.utilization * 100, resetsAt: typeof x.resetsAt === 'number' ? x.resetsAt * 1000 : null };
    };
    const usage = { session: limit('five_hour'), week: limit('seven_day') };
    if (usage.session || usage.week) return usage;
  }
  return null;
}

function probe() {
  return new Promise((resolve, reject) => {
    const bin = findClaude();
    if (!bin) return reject(new Error('Claude Code not found'));
    fs.mkdirSync(PROBE_DIR, { recursive: true });
    execFile(bin, PROBE_ARGS, { cwd: PROBE_DIR, timeout: 60_000, windowsHide: true, maxBuffer: 5_000_000 }, (err, stdout) => {
      const usage = parseProbe(stdout);
      if (usage) return resolve(usage);
      reject(new Error(err ? `could not run Claude Code: ${err.code || err.message}` : 'no usage in the answer, is Claude Code signed in?'));
    });
  });
}

module.exports = { readLocal, probe, parseProbe, findClaude, activityAt, LOCAL_FILE, PROBE_DIR };
