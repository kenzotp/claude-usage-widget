'use strict';
// Decides which numbers to show and when to ask the endpoint. Clock and I/O are injected so it can be tested.
const core = require('./core');

const POLL_MS = 300_000; // the endpoint rate-limits hard: ask at most every 5 minutes
const MIN_WAIT_AFTER_429_MS = 300_000;

class Tracker {
  // io: { now(), readLocal() -> {usage, at}|null, fetchEndpoint() -> Promise<usage>, log(msg) }
  // store: { cache, banUntil } (persisted by the caller through save())
  constructor({ io, store, save }) {
    this.io = io;
    this.store = store;
    this.save = save;
    this.usage = store.cache || null;
    this.stale = !!store.cache; // cached numbers are shown dimmed until fresh data arrives
    this.dataAt = 0;
    this.failures = 0;
    this.nextFetch = Math.max(io.now(), store.banUntil || 0);
    this.lastAttempt = 0;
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

  async tick() {
    const now = this.io.now();
    const local = this.io.readLocal();
    if (local && local.at > this.dataAt) {
      this.setUsage(local.usage, local.at);
      return;
    }
    const banned = now < (this.store.banUntil || 0);
    if (this.inFlight || banned || now < this.nextFetch || now - this.dataAt < POLL_MS) return;
    await this.fetchNow();
  }

  async fetchNow() {
    this.inFlight = true;
    this.lastAttempt = this.io.now();
    this.nextFetch = this.lastAttempt + 20_000; // guard against a double fetch
    try {
      const usage = await this.io.fetchEndpoint();
      if (this.failures > 0) this.io.log(`fetch ok again after ${this.failures} failure(s)`);
      this.failures = 0;
      this.setUsage(usage, this.io.now());
      this.nextFetch = this.io.now() + POLL_MS;
    } catch (e) {
      this.stale = true;
      this.failures += 1;
      let wait = Math.min(120_000, 30_000 * this.failures);
      if (e && e.rateLimited) {
        wait = Math.max(wait, MIN_WAIT_AFTER_429_MS, (e.retryAfter || 0) * 1000);
        this.store.banUntil = this.io.now() + wait;
        this.save();
      }
      this.nextFetch = this.io.now() + wait;
      this.io.log(`fetch failed (#${this.failures}): ${e && e.message}; next try in ${Math.round(wait / 1000)} s`);
    } finally {
      this.inFlight = false;
    }
  }

  // Manual refresh: at most once a minute, never during a rate-limit wait.
  async refreshNow() {
    const now = this.io.now();
    if (now < (this.store.banUntil || 0) || now - this.lastAttempt <= 60_000) return;
    await this.fetchNow();
  }

  // After wake from sleep: look again soon, unless banned.
  onResume() {
    if (this.io.now() >= (this.store.banUntil || 0)) this.nextFetch = this.io.now() + 5_000;
  }
}

module.exports = { Tracker, POLL_MS };
