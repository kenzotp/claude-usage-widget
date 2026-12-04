'use strict';
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const core = require('./core');

const LOCAL_FILE = path.join(os.homedir(), '.claude', 'usage-widget', 'rate_limits.json');

// Claude Code writes a transcript on every message, whichever app or editor runs it. The newest write is the
// last time Claude was used.
const PROJECTS_DIR = path.join(os.homedir(), '.claude', 'projects');

function activityAt() {
  let newest = null;
  try {
    for (const dir of fs.readdirSync(PROJECTS_DIR, { withFileTypes: true })) {
      if (!dir.isDirectory()) continue;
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

// Claude Code login. macOS keeps it in the Keychain; Windows and Linux in ~/.claude/.credentials.json.
// The token is read per request and never stored or logged.
function readToken() {
  let raw;
  if (process.platform === 'darwin') {
    raw = execFileSync('/usr/bin/security', ['find-generic-password', '-s', 'Claude Code-credentials', '-w'],
      { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
  } else {
    raw = fs.readFileSync(path.join(os.homedir(), '.claude', '.credentials.json'), 'utf8');
  }
  const token = JSON.parse(raw).claudeAiOauth?.accessToken;
  if (!token) throw new Error('no Claude Code login found');
  return token;
}

async function fetchEndpoint() {
  let token;
  try { token = readToken(); } catch (e) { throw new Error(`no Claude Code login found (${e.code || e.message})`); }
  const res = await fetch('https://api.anthropic.com/api/oauth/usage', {
    headers: { Authorization: `Bearer ${token}`, 'anthropic-beta': 'oauth-2025-04-20', 'User-Agent': 'usage-widget/1.0' },
    signal: AbortSignal.timeout(15_000),
  });
  if (res.status === 429) {
    const err = new Error('HTTP 429');
    err.rateLimited = true;
    err.retryAfter = Number(res.headers.get('retry-after')) || 0;
    throw err;
  }
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  const usage = core.parseEndpoint(await res.text());
  if (!usage) throw new Error('unexpected response');
  return usage;
}

module.exports = { readLocal, fetchEndpoint, activityAt, LOCAL_FILE };
