'use strict';
// Pure logic: formatting and parsing. No Electron, no I/O.

const HOUR = 3600;
const DAY = 86400;

function minutes(s) {
  return `${Math.min(59, Math.max(0, Math.ceil(s / 60)))}m`;
}

// Session: "2h" from one hour up, "59m" below.
function session(s) {
  return s >= HOUR ? `${Math.floor(s / HOUR)}h` : minutes(s);
}

// Week: "3d" from one day up, "5h" from one hour up, "59m" below.
function week(s) {
  if (s >= DAY) return `${Math.floor(s / DAY)}d`;
  if (s >= HOUR) return `${Math.floor(s / HOUR)}h`;
  return minutes(s);
}

// limit: { percent, resetsAt (ms epoch or null) } or null. A window past its reset shows 0 %.
function line(tag, limit, nowMs, remaining) {
  if (!limit) return `${tag}: – % –`;
  const pct = `${Math.round(limit.percent)} %`;
  if (limit.resetsAt == null) return `${tag}: ${pct} –`;
  if (limit.resetsAt <= nowMs) return `${tag}: 0 % –`;
  return `${tag}: ${pct} ${remaining((limit.resetsAt - nowMs) / 1000)}`;
}

function lines(usage, nowMs) {
  return {
    s: line('S', usage && usage.session, nowMs, session),
    w: line('W', usage && usage.week, nowMs, week),
  };
}

// Usage endpoint: { five_hour: { utilization, resets_at: ISO }, seven_day: {...} }
function parseEndpoint(text) {
  let root;
  try { root = JSON.parse(text); } catch { return null; }
  const limit = (key) => {
    const o = root && root[key];
    if (!o || typeof o.utilization !== 'number') return null;
    const ms = typeof o.resets_at === 'string' ? Date.parse(o.resets_at) : NaN;
    return { percent: o.utilization, resetsAt: Number.isNaN(ms) ? null : ms };
  };
  const usage = { session: limit('five_hour'), week: limit('seven_day') };
  return usage.session || usage.week ? usage : null;
}

// Status-line file: { t: epoch seconds, rate_limits: { five_hour: { used_percentage, resets_at: epoch s }, ... } }
// Claude Code drops a window once it has reset, so a missing window means 0 %.
function parseLocal(text) {
  let root;
  try { root = JSON.parse(String(text).replace(/^﻿/, '')); } catch { return null; }
  if (!root || typeof root.t !== 'number' || !root.rate_limits) return null;
  const limit = (key) => {
    const o = root.rate_limits[key];
    if (!o || typeof o.used_percentage !== 'number') return { percent: 0, resetsAt: null };
    return { percent: o.used_percentage, resetsAt: typeof o.resets_at === 'number' ? o.resets_at * 1000 : null };
  };
  return { usage: { session: limit('five_hour'), week: limit('seven_day') }, at: root.t * 1000 };
}

module.exports = { session, week, line, lines, parseEndpoint, parseLocal };
