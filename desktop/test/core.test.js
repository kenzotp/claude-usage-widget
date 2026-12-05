'use strict';
const test = require('node:test');
const assert = require('node:assert');
const core = require('../src/core');
const { Tracker } = require('../src/tracker');
const sources = require('../src/sources');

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

test('parseLocal handles BOM and missing windows', () => {
  const text = '﻿{"t": 1796372710.39, "rate_limits": {"five_hour": {"used_percentage": 27, "resets_at": 1796382600}}}';
  const l = core.parseLocal(text);
  assert.strictEqual(l.usage.session.percent, 27);
  assert.strictEqual(l.usage.session.resetsAt, 1796382600 * 1000);
  assert.deepStrictEqual(l.usage.week, { percent: 0, resetsAt: null });
  assert.strictEqual(core.parseLocal('{"t":1}'), null);
});

test('parseProbe reads the rate_limit_event and converts to percent and ms', () => {
  const out = [
    '{"type":"system"}',
    '{"type":"rate_limit_event","rate_limit_info":{"status":"allowed","unifiedWindows":{"five_hour":{"utilization":0.13,"resetsAt":1796519400},"seven_day":{"utilization":0.36,"resetsAt":1796932800}}}}',
    '{"type":"result"}',
  ].join('\n');
  const u = sources.parseProbe(out);
  assert.strictEqual(Math.round(u.session.percent), 13);
  assert.strictEqual(Math.round(u.week.percent), 36);
  assert.strictEqual(u.week.resetsAt, 1796932800 * 1000);
  assert.strictEqual(sources.parseProbe('{"type":"result","is_error":true}'), null);
  assert.strictEqual(sources.parseProbe(''), null);
});

function harness({ local = null, activity = null, probeImpl } = {}) {
  const clock = { t: 1_000_000_000_000 };
  const calls = { probe: 0, logs: [] };
  const store = { cache: null };
  const h = { clock, calls, store, activity, local };
  const io = {
    now: () => clock.t,
    readLocal: () => h.local,
    activityAt: () => h.activity,
    probe: async () => { calls.probe++; return probeImpl(); },
    log: (m) => calls.logs.push(m),
  };
  h.tracker = new Tracker({ io, store, save: () => {} });
  return h;
}

const usage = (p) => ({ session: { percent: p, resetsAt: null }, week: { percent: p, resetsAt: null } });

test('tracker: fresh local data is used and no probe runs', async () => {
  const h = harness({ local: { usage: usage(27), at: 1_000_000_000_000 - 1000 }, probeImpl: () => usage(99) });
  await h.tracker.tick();
  assert.strictEqual(h.calls.probe, 0);
  assert.strictEqual(h.tracker.usage.session.percent, 27);
});

test('tracker: an old status-line file is ignored', async () => {
  const h = harness({ local: { usage: usage(27), at: 1_000_000_000_000 - 3_600_000 }, probeImpl: () => usage(40) });
  await h.tracker.tick();
  assert.strictEqual(h.tracker.usage.session.percent, 40);
});

test('tracker: first run probes once (heartbeat), then waits for activity', async () => {
  const h = harness({ probeImpl: () => usage(10) });
  await h.tracker.tick();
  assert.strictEqual(h.calls.probe, 1);
  h.clock.t += 600_000;
  await h.tracker.tick(); // no activity
  assert.strictEqual(h.calls.probe, 1);
});

test('tracker: activity triggers a probe, at most once per 5 minutes', async () => {
  const h = harness({ probeImpl: () => usage(10) });
  await h.tracker.tick();
  h.clock.t += 100_000; h.activity = h.clock.t - 1000; // used Claude, but the interval is not over
  await h.tracker.tick();
  assert.strictEqual(h.calls.probe, 1);
  h.clock.t += 250_000; h.activity = h.clock.t - 1000;
  await h.tracker.tick();
  assert.strictEqual(h.calls.probe, 2);
});

test('tracker: heartbeat after 30 minutes without activity', async () => {
  const h = harness({ probeImpl: () => usage(10) });
  await h.tracker.tick();
  h.clock.t += 1_801_000;
  await h.tracker.tick();
  assert.strictEqual(h.calls.probe, 2);
});

test('tracker: a failure dims the numbers, waits, and reports status', async () => {
  const h = harness({ probeImpl: () => { throw new Error('Claude Code not found'); } });
  await h.tracker.tick();
  assert.ok(h.tracker.lines().stale);
  assert.strictEqual(h.tracker.statusText(), 'Claude Code not found, install it or open the Claude app');
  h.clock.t += 30_000; h.activity = h.clock.t;
  await h.tracker.tick();
  assert.strictEqual(h.calls.probe, 1); // still in the back-off
  await h.tracker.refreshNow();
  assert.strictEqual(h.calls.probe, 1); // manual refresh is limited to once a minute
});

test('tracker: cached numbers show as stale until a probe works', async () => {
  const clock = { t: 5_000_000_000_000 };
  const store = { cache: usage(42) };
  const t = new Tracker({ io: { now: () => clock.t, readLocal: () => null, activityAt: () => clock.t, probe: async () => usage(1), log() {} }, store, save() {} });
  assert.ok(t.lines().stale);
  await t.tick();
  assert.ok(!t.lines().stale);
  assert.strictEqual(t.usage.session.percent, 1);
});

test('tracker: status text', async () => {
  const h = harness({ probeImpl: () => usage(10) });
  assert.strictEqual(h.tracker.statusText(), 'Waiting for data');
  await h.tracker.tick();
  assert.match(h.tracker.statusText(), /^Updated \d\d:\d\d$/);
  const h2 = harness({ probeImpl: () => { throw new Error('no usage in the answer, is Claude Code signed in?'); } });
  await h2.tracker.tick();
  assert.match(h2.tracker.statusText(), /^Couldn't read usage, trying again at \d\d:\d\d$/);
});
