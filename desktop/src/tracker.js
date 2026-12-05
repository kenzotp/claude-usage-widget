'use strict';
// Decides which numbers to show and when to probe Claude Code. Clock and I/O are injected so it can be tested.
//
// Each probe is a small real request, so ask only after Claude was used (at most every 5 minutes, judged by the
// newest transcript write), plus a slow heartbeat for usage elsewhere (phone, web). Failures back off for a minute,
// then two, up to ten.
const core = require('./core');

const INTERVAL_MS = 300_000;
const HEARTBEAT_MS = 1_800_000;
const LOCAL_MAX_AGE_MS = 1_800_000; // an old status-line file is not fresh data

class Tracker {
  // io: { now(), readLocal() -> {usage, at}|null, activityAt() -> ms|null, probe() -> Promise<usage>, log(msg) }
  // store: { cache } (persisted by the caller through save())
  constructor({ io, store, save }) {
    this.io = io;
    this.store = store;
    this.save = save;
    this.usage = store.cache || null;
    this.stale = !!store.cache; // cached numbers are shown dimmed until fresh data arrives
    this.dataAt = 0;
    this.lastAttempt = 0;
    this.nextFetch = 0; // failure back-off and in-flight guard
    this.failures = 0;
    this.lastError = null;
    this.inFlight = false;
  }

  lines() {
    return { ...core.lines(this.usage, this.io.now()), stale: this.stale };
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
    if (this.inFlight || now < this.nextFetch) return false;
    const last = Math.max(this.lastAttempt, this.dataAt);
    if (now - this.lastAttempt >= INTERVAL_MS) {
      const a = this.io.activityAt();
      if (a != null && a > last + 10_000) return true; // Claude was used since the numbers were measured
    }
    return now - last >= HEARTBEAT_MS;
  }

  async tick() {
    const local = this.io.readLocal();
    if (local && local.at > this.dataAt && this.io.now() - local.at < LOCAL_MAX_AGE_MS) {
      this.setUsage(local.usage, local.at);
      return;
    }
    if (this.shouldFetch()) await this.fetchNow();
  }

  async fetchNow() {
    this.inFlight = true;
    this.lastAttempt = this.io.now();
    this.nextFetch = this.lastAttempt + 90_000; // a probe takes a few seconds, up to 60 s at worst
    try {
      const usage = await this.io.probe();
      if (this.failures > 0) this.io.log(`probe ok again after ${this.failures} failure(s)`);
      this.failures = 0;
      this.lastError = null;
      this.nextFetch = 0;
      this.setUsage(usage, this.io.now());
    } catch (e) {
      this.stale = true;
      this.lastError = e;
      this.failures += 1;
      const wait = Math.min(600_000, 60_000 * this.failures);
      this.nextFetch = this.io.now() + wait;
      this.io.log(`probe failed (#${this.failures}): ${e && e.message}; next try in ${Math.round(wait / 1000)} s`);
    } finally {
      this.inFlight = false;
    }
  }

  // Manual refresh: at most once a minute.
  async refreshNow() {
    if (this.inFlight || this.io.now() - this.lastAttempt <= 60_000) return;
    await this.fetchNow();
  }

  // After wake from sleep: look again soon.
  onResume() {
    this.nextFetch = this.io.now() + 5_000;
  }

  // One line for the menu, for people who wonder why the numbers are old.
  statusText() {
    const hhmm = (ms) => new Date(ms).toTimeString().slice(0, 5);
    if (this.lastError && /not found/.test(this.lastError.message)) return 'Claude Code not found, install it or open the Claude app';
    if (this.lastError) return `Couldn't read usage, trying again at ${hhmm(this.nextFetch)}`;
    if (this.dataAt > 0) return `Updated ${hhmm(this.dataAt)}`;
    return 'Waiting for data';
  }
}

module.exports = { Tracker, INTERVAL_MS, HEARTBEAT_MS };
