'use strict';
const test = require('node:test');
const assert = require('node:assert');
const core = require('../src/core');
const { Tracker } = require('../src/tracker');

const H = 3600, D = 86400;

test('session format', () => {
  assert.strictEqual(core.session(2 * H + 600), '2h');
  assert.strictEqual(core.session(H), '1h');
  assert.strictEqual(core.session(59 * 60), '59m');
  assert.strictEqual(core.session(H - 1), '59m');
  assert.strictEqual(core.session(20), '1m');
  assert.strictEqual(core.session(0), '0m');
  assert.strictEqual(core.session(-50), '0m');
});

test('week format', () => {
  assert.strictEqual(core.week(3 * D + 5 * H), '3d');
  assert.strictEqual(core.week(D), '1d');
  assert.strictEqual(core.week(D - 1), '23h');
  assert.strictEqual(core.week(H), '1h');
  assert.strictEqual(core.week(H - 1), '59m');
});

test('line', () => {
  const now = 1_000_000_000_000;
  assert.strictEqual(core.line('S', { percent: 12.6, resetsAt: now + (2 * H + 30) * 1000 }, now, core.session), 'S: 13 % 2h');
  assert.strictEqual(core.line('S', { percent: 40, resetsAt: now - 5000 }, now, core.session), 'S: 0 % –');
  assert.strictEqual(core.line('S', { percent: 40, resetsAt: null }, now, core.session), 'S: 40 % –');
  assert.strictEqual(core.line('W', null, now, core.week), 'W: – % –');
})

test('lines align the time column', () => {
  const now = 1_000_000_000_000;
  const l = core.lines({ session: { percent: 27, resetsAt: now + (2 * H + 30) * 1000 }, week: { percent: 5, resetsAt: now + (6 * D + 30) * 1000 } }, now);
  assert.strictEqual(l.s, 'S: 27 % 2h');
  assert.strictEqual(l.w, 'W:  5 % 6d');
  assert.strictEqual(core.lines({ session: null, week: { percent: 100, resetsAt: null } }, now).s, 'S:   – % –');
});

test('parseEndpoint', () => {
  const u = core.parseEndpoint('{"five_hour":{"utilization":6.0,"resets_at":"2025-11-04T04:59:59.943648+00:00"},"seven_day":{"utilization":35.0,"resets_at":null}}');
  assert.strictEqual(u.session.percent, 6);
  assert.ok(Number.isFinite(u.session.resetsAt));
  assert.strictEqual(u.week.resetsAt, null);
  assert.strictEqual(core.parseEndpoint('{"x":1}'), null);
  assert.strictEqual(core.parseEndpoint('nope'), null);
});

test('parseLocal handles BOM and missing windows', () => {
  const text = '﻿{"t": 1796372710.39, "rate_limits": {"five_hour": {"used_percentage": 27, "resets_at": 1796382600}}}';
  const l = core.parseLocal(text);
  assert.strictEqual(l.usage.session.percent, 27);
  assert.strictEqual(l.usage.session.resetsAt, 1796382600 * 1000);
  assert.deepStrictEqual(l.usage.week, { percent: 0, resetsAt: null });
  assert.strictEqual(core.parseLocal('{"t":1}'), null);
});

function harness({ local = null, activity = null, fetchImpl } = {}) {
  const clock = { t: 1_000_000_000_000 };
  const calls = { fetch: 0, logs: [] };
  const store = { cache: null, banUntil: 0 };
  const h = { clock, calls, store, activity, local };
  const io = {
    now: () => clock.t,
    readLocal: () => h.local,
    activityAt: () => h.activity,
    fetchEndpoint: async () => { calls.fetch++; return fetchImpl(); },
    log: (m) => calls.logs.push(m),
  };
  h.tracker = new Tracker({ io, store, save: () => {} });
  return h;
}

const usage = (p) => ({ session: { percent: p, resetsAt: null }, week: { percent: p, resetsAt: null } });
const limited = () => { const e = new Error('HTTP 429'); e.rateLimited = true; e.retryAfter = 3600; throw e; };

test('tracker: prefers fresh local data and does not call the endpoint', async () => {
  const h = harness({ local: { usage: usage(27), at: 1_000_000_000_000 - 1000 }, fetchImpl: () => usage(99) });
  await h.tracker.tick();
  assert.strictEqual(h.calls.fetch, 0);
  assert.strictEqual(h.tracker.usage.session.percent, 27);
});

test('tracker: first run fetches once (heartbeat), then waits for activity', async () => {
  const h = harness({ fetchImpl: () => usage(10) });
  await h.tracker.tick();
  assert.strictEqual(h.calls.fetch, 1);
  h.clock.t += 300_000;
  await h.tracker.tick(); // no activity
  assert.strictEqual(h.calls.fetch, 1);
});

test('tracker: activity triggers a fetch, at most once per interval', async () => {
  const h = harness({ fetchImpl: () => usage(10) });
  await h.tracker.tick();
  h.clock.t += 30_000; h.activity = h.clock.t - 1000; // used Claude, but interval (120 s) not over
  await h.tracker.tick();
  assert.strictEqual(h.calls.fetch, 1);
  h.clock.t += 100_000; h.activity = h.clock.t - 1000;
  await h.tracker.tick();
  assert.strictEqual(h.calls.fetch, 2);
});

test('tracker: fresh local data suppresses the activity fetch', async () => {
  const h = harness({ fetchImpl: () => usage(10) });
  await h.tracker.tick();
  h.clock.t += 200_000;
  h.local = { usage: usage(30), at: h.clock.t - 5000 };
  h.activity = h.clock.t - 8000;
  await h.tracker.tick();
  await h.tracker.tick();
  assert.strictEqual(h.calls.fetch, 1);
  assert.strictEqual(h.tracker.usage.session.percent, 30);
});

test('tracker: heartbeat after 15 minutes without activity', async () => {
  const h = harness({ fetchImpl: () => usage(10) });
  await h.tracker.tick();
  h.clock.t += 901_000;
  await h.tracker.tick();
  assert.strictEqual(h.calls.fetch, 2);
});

test('tracker: a 429 waits as told, doubles the interval, blocks manual refresh', async () => {
  const h = harness({ fetchImpl: limited });
  await h.tracker.tick();
  assert.strictEqual(h.store.banUntil, h.clock.t + 3_600_000);
  assert.strictEqual(h.tracker.interval, 240_000);
  assert.ok(h.tracker.lines().stale);
  h.clock.t += 400_000; h.activity = h.clock.t - 1000;
  await h.tracker.tick();
  await h.tracker.refreshNow();
  assert.strictEqual(h.calls.fetch, 1);
  assert.match(h.tracker.statusText(), /^Rate limited, trying again at \d\d:\d\d$/);
});

test('tracker: 8 successes shrink the interval again', async () => {
  const h = harness({ fetchImpl: () => usage(10) });
  h.tracker.interval = 480_000;
  for (let i = 0; i < 8; i++) { h.clock.t += 1_000_000; await h.tracker.fetchNow(); }
  assert.strictEqual(h.tracker.interval, 240_000);
});

test('tracker: cached numbers show as stale and a restart during a ban makes no request', async () => {
  const clock = { t: 5_000_000_000_000 };
  const store = { cache: usage(42), banUntil: clock.t + 1_000_000 };
  let fetched = 0;
  const t = new Tracker({ io: { now: () => clock.t, readLocal: () => null, activityAt: () => clock.t, fetchEndpoint: async () => { fetched++; return usage(1); }, log() {} }, store, save() {} });
  assert.ok(t.lines().stale);
  await t.tick();
  assert.strictEqual(fetched, 0);
});

test('tracker: status text', async () => {
  const h = harness({ fetchImpl: () => usage(10) });
  assert.strictEqual(h.tracker.statusText(), 'Waiting for data');
  await h.tracker.tick();
  assert.match(h.tracker.statusText(), /^Updated \d\d:\d\d$/);
  const h2 = harness({ fetchImpl: () => { throw new Error('no Claude Code login found (ENOENT)'); } });
  await h2.tracker.tick();
  assert.strictEqual(h2.tracker.statusText(), 'Sign in to Claude Code to see your numbers');
});
