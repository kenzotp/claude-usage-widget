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

// The number part of a line: "27", "0" once the window has reset, "–" without data.
function pctText(limit, nowMs) {
  if (!limit) return '–';
  if (limit.resetsAt != null && limit.resetsAt <= nowMs) return '0';
  return String(Math.round(limit.percent));
}

// limit: { percent, resetsAt (ms epoch or null) } or null.
// `width` right-aligns the number so the time column lines up between the two lines.
function line(tag, limit, nowMs, remaining, width = 0) {
  const num = pctText(limit, nowMs);
  const pct = `${num.padStart(width)} %`;
  if (!limit || limit.resetsAt == null || limit.resetsAt <= nowMs) return `${tag}: ${pct} –`;
  return `${tag}: ${pct} ${remaining((limit.resetsAt - nowMs) / 1000)}`;
}

function lines(usage, nowMs) {
  const s = usage && usage.session;
  const w = usage && usage.week;
  const width = Math.max(pctText(s, nowMs).length, pctText(w, nowMs).length);
  return { s: line('S', s, nowMs, session, width), w: line('W', w, nowMs, week, width) };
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
