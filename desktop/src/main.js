'use strict';
const { app, BrowserWindow, Menu, ipcMain, screen, powerMonitor } = require('electron');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const core = require('./core');
const sources = require('./sources');
const { Tracker } = require('./tracker');

const DEMO = process.argv.includes('--demo');
const stateFile = path.join(app.getPath('userData'), 'state.json');
const logFile = path.join(app.getPath('userData'), 'usage-widget.log');

function loadState() {
  try { return JSON.parse(fs.readFileSync(stateFile, 'utf8')); } catch { return {}; }
}
const state = loadState(); // { cache, banUntil, pos: {x, y} }
function saveState() {
  try { fs.mkdirSync(path.dirname(stateFile), { recursive: true }); fs.writeFileSync(stateFile, JSON.stringify(state)); } catch {}
}
function log(msg) {
  try {
    if (fs.existsSync(logFile) && fs.statSync(logFile).size > 100_000) fs.rmSync(logFile);
    fs.appendFileSync(logFile, `${new Date().toISOString()} ${msg}\n`);
  } catch {}
}

// Linux has no login-item API in Electron: use an XDG autostart entry.
const autostartFile = path.join(os.homedir(), '.config', 'autostart', 'usage-widget.desktop');
function launchAtLogin() {
  return process.platform === 'linux' ? fs.existsSync(autostartFile) : app.getLoginItemSettings().openAtLogin;
}
function setLaunchAtLogin(on) {
  if (process.platform === 'linux') {
    if (!on) return fs.rmSync(autostartFile, { force: true });
    fs.mkdirSync(path.dirname(autostartFile), { recursive: true });
    // An AppImage runs from a temporary mount, so autostart must point at the AppImage file itself.
    const exec = process.env.APPIMAGE ? `"${process.env.APPIMAGE}"` : app.isPackaged ? `"${process.execPath}"` : `"${process.execPath}" "${app.getAppPath()}"`;
    fs.writeFileSync(autostartFile, `[Desktop Entry]\nType=Application\nName=Claude Usage Widget\nExec=${exec}\n`);
  } else {
    app.setLoginItemSettings({ openAtLogin: on });
  }
}

let win;
let tracker;

const demoUsage = () => {
  const now = Date.now();
  return { session: { percent: 13, resetsAt: now + (2 * 3600 + 1800) * 1000 }, week: { percent: 20, resetsAt: now + (3 * 86400 + 7200) * 1000 } };
};

function push() {
  if (!win || win.isDestroyed()) return;
  const l = DEMO ? { ...core.lines(demoUsage(), Date.now()), stale: false } : tracker.lines();
  win.webContents.send('lines', l);
}

function placeDefault() {
  const wa = screen.getPrimaryDisplay().workArea;
  const [w] = win.getSize();
  win.setPosition(wa.x + wa.width - w - 16 - 20, wa.y + 16);
}

function createWindow() {
  win = new BrowserWindow({
    width: 110, height: 46,
    frame: false, transparent: true, resizable: false, hasShadow: false,
    alwaysOnTop: true, skipTaskbar: true, show: false,
    // macOS only, so the widget looks right when run from source on a Mac. Windows and Linux get a translucent fill.
    ...(process.platform === 'darwin' ? { vibrancy: 'hud', visualEffectState: 'active' } : {}),
    webPreferences: { preload: path.join(__dirname, 'preload.js'), contextIsolation: true, sandbox: true },
  });
  win.setAlwaysOnTop(true, 'screen-saver');
  win.setVisibleOnAllWorkspaces(true, { visibleOnFullScreen: true });
  win.loadFile(path.join(__dirname, 'index.html'));
  win.once('ready-to-show', () => {
    const p = state.pos;
    const onScreen = p && screen.getAllDisplays().some((d) => p.x >= d.bounds.x && p.x < d.bounds.x + d.bounds.width && p.y >= d.bounds.y && p.y < d.bounds.y + d.bounds.height);
    if (onScreen) win.setPosition(p.x, p.y); else placeDefault();
    win.showInactive();
    push();
  });
  win.on('moved', () => { const [x, y] = win.getPosition(); state.pos = { x, y }; saveState(); });
}

// Manual drag: a CSS drag region would swallow right-clicks on Windows.
let dragOffset = null;
ipcMain.on('drag-start', (_e, { x, y }) => { const [wx, wy] = win.getPosition(); dragOffset = { x: x - wx, y: y - wy }; });
ipcMain.on('drag-move', (_e, { x, y }) => { if (dragOffset) win.setPosition(Math.round(x - dragOffset.x), Math.round(y - dragOffset.y)); });
ipcMain.on('drag-end', () => { dragOffset = null; const [x, y] = win.getPosition(); state.pos = { x, y }; saveState(); });
ipcMain.on('resize', (_e, { w, h }) => { if (w > 0 && h > 0) win.setContentSize(Math.ceil(w), Math.ceil(h)); });
ipcMain.on('context-menu', () => {
  Menu.buildFromTemplate([
    { label: DEMO ? 'Demo numbers' : tracker.statusText(), enabled: false },
    { type: 'separator' },
    { label: 'Refresh now', enabled: !DEMO, click: () => tracker.refreshNow().then(push) },
    { label: 'Launch at login', type: 'checkbox', checked: launchAtLogin(), click: (i) => setLaunchAtLogin(i.checked) },
    { type: 'separator' },
    { label: 'Quit', click: () => app.quit() },
  ]).popup({ window: win });
});

app.whenReady().then(() => {
  if (process.platform === 'darwin') app.dock.hide();
  if (!DEMO) {
    tracker = new Tracker({
      io: { now: Date.now, readLocal: sources.readLocal, activityAt: sources.activityAt, fetchEndpoint: sources.fetchEndpoint, log },
      store: state,
      save: saveState,
    });
    log('started');
    powerMonitor.on('resume', () => tracker.onResume());
  }
  createWindow();
  const loop = async () => { if (tracker) await tracker.tick(); push(); };
  setInterval(loop, 15_000);
  loop();
});

app.on('window-all-closed', () => app.quit());
