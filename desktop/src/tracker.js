'use strict';
// Decides which numbers to show and when to ask the usage endpoint. Clock and I/O are injected so it can be tested.
//
// The endpoint rate-limits hard and publishes no limit, so the widget adapts: it asks only after Claude was used
// (at most once per `interval`, judged by the newest transcript write), plus a slow heartbeat for usage elsewhere.
// A 429 doubles `interval` and starts a wait; steady successes shrink it again.
const core = require('./core');

const BASE_MS = 120_000;
const HEARTBEAT_MS = 900_000;
const MAX_INTERVAL_MS = 1_800_000;
const MIN_WAIT_AFTER_429_MS = 300_000;

class Tracker {
  // io: { now(), readLocal() -> {usage, at}|null, activityAt() -> ms|null, fetchEndpoint() -> Promise<usage>, log(msg) }
  // store: { cache, banUntil, pollInterval } (persisted by the caller through save())
  constructor({ io, store, save }) {
    this.io = io;
    this.store = store;
    this.save = save;
    this.usage = store.cache || null;
    this.stale = !!store.cache; // cached numbers are shown dimmed until fresh data arrives
    this.dataAt = 0;
    this.lastAttempt = 0;
    this.nextFetch = 0; // error back-off and in-flight guard
    this.failures = 0;
    this.successStreak = 0;
    this.lastError = null;
    this.inFlight = false;
    this.interval = Math.min(Math.max(store.pollInterval || BASE_MS, BASE_MS), MAX_INTERVAL_MS);
  }

  lines() {
    return { ...core.lines(this.usage, this.io.now()), stale: this.stale };
  }

  banned() {
    return this.io.now() < (this.store.banUntil || 0);
  }

  setUsage(usage, at) {
    this.usage = usage;
    this.dataAt = at;
    this.stale = false;
    this.store.cache = usage;
    this.save();
  }

  shouldFetch() {
    const now = this.io.now();
    if (this.inFlight || this.banned() || now < this.nextFetch) return false;
    const last = Math.max(this.lastAttempt, this.dataAt);
    if (now - this.lastAttempt >= this.interval) {
      const a = this.io.activityAt();
      if (a != null && a > last + 10_000) return true; // Claude was used since the numbers were measured
    }
    return now - last >= HEARTBEAT_MS;
  }

  async tick() {
    const local = this.io.readLocal();
    if (local && local.at > this.dataAt) {
      this.setUsage(local.usage, local.at);
      return;
    }
    if (this.shouldFetch()) await this.fetchNow();
  }

  async fetchNow() {
    this.inFlight = true;
    this.lastAttempt = this.io.now();
    this.nextFetch = this.lastAttempt + 20_000;
    try {
      const usage = await this.io.fetchEndpoint();
      if (this.failures > 0) this.io.log(`fetch ok again after ${this.failures} failure(s)`);
      this.failures = 0;
      this.lastError = null;
      this.nextFetch = 0;
      this.setUsage(usage, this.io.now());
      this.successStreak += 1;
      if (this.successStreak >= 8 && this.interval > BASE_MS) {
        this.interval = Math.max(BASE_MS, this.interval / 2);
        this.successStreak = 0;
      }
    } catch (e) {
      this.stale = true;
      this.lastError = e;
      this.failures += 1;
      this.successStreak = 0;
      let wait = Math.min(120_000, 30_000 * this.failures); // other errors: retry soon, requests are cheap
      if (e && e.rateLimited) {
        this.interval = Math.min(MAX_INTERVAL_MS, Math.max(BASE_MS, this.interval) * 2);
        wait = Math.max(wait, MIN_WAIT_AFTER_429_MS, (e.retryAfter || 0) * 1000);
        this.store.banUntil = this.io.now() + wait;
      }
      this.nextFetch = this.io.now() + wait;
      this.io.log(`fetch failed (#${this.failures}): ${e && e.message}; next try in ${Math.round(wait / 1000)} s, interval ${Math.round(this.interval / 1000)} s`);
    } finally {
      this.inFlight = false;
      this.store.pollInterval = this.interval;
      this.save();
    }
  }

  // Manual refresh: at most once a minute, never during a rate-limit wait.
  async refreshNow() {
    if (this.inFlight || this.banned() || this.io.now() - this.lastAttempt <= 60_000) return;
    await this.fetchNow();
  }

  // After wake from sleep: look again soon, unless in a rate-limit wait.
  onResume() {
    if (!this.banned()) this.nextFetch = this.io.now() + 5_000;
  }

  // One line for the menu, for people who wonder why the numbers are old.
  statusText() {
    const hhmm = (ms) => new Date(ms).toTimeString().slice(0, 5);
    if (this.lastError && /no Claude Code login/.test(this.lastError.message)) return 'Sign in to Claude Code to see your numbers';
    if (this.banned()) return `Rate limited, trying again at ${hhmm(this.store.banUntil)}`;
    if (this.lastError) return "Can't reach Claude, trying again soon";
    if (this.dataAt > 0) return `Updated ${hhmm(this.dataAt)}`;
    return 'Waiting for data';
  }
}

module.exports = { Tracker, BASE_MS, HEARTBEAT_MS };
