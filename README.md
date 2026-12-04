# Claude Usage Widget

![The widget over a desktop wallpaper, showing S: 27 % 2h and W: 5 % 6d](docs/screenshot.png)

A small always-on-top widget for your Claude usage. Two lines on clear glass: `S` is the 5-hour session, `W` is the week. Each shows the percent used and the time until reset, like `2h`, `59m` or `3d`.

Unofficial, not affiliated with Anthropic.

## macOS

Native Swift. Needs macOS 14 or newer (the glass look needs 26), the Xcode Command Line Tools, and Claude Code signed in.

```bash
git clone https://github.com/kenzotp/claude-usage-widget.git
cd claude-usage-widget
./macos/install.sh
```

Drag to move it. Right-click for refresh, launch at login and quit.

## Windows and Linux (experimental)

An Electron app. It is tested only through its unit tests and a demo run on macOS, not on Windows or Linux yet. Needs Node.js 20 or newer and Claude Code signed in.

```bash
cd desktop
npm install
npm start
```

It has a translucent fill instead of glass. Drag to move it, right-click for the menu. It reads your Claude Code login from `~/.claude/.credentials.json`.

## Where the numbers come from

Claude Code in the terminal can pass your usage to a status-line command, which needs no network and is the fastest source. Add this to `~/.claude/settings.json`, using the script for your system from the `hooks` folder (`statusline-hook.sh` on macOS and Linux, `statusline-hook.ps1` on Windows):

```json
"statusLine": { "type": "command", "command": "/path/to/claude-usage-widget/hooks/statusline-hook.sh" }
```

On macOS, `install.sh` also copies the script to `~/.local/share/usage-widget/statusline-hook.sh`. On Windows, start the command with `powershell -NoProfile -File`.

It updates after each message in a terminal session, but not in the desktop app. Anthropic documents the field for Pro, Max and Ultra plans. It also appeared on a Team plan.

Without the hook, the widget asks Anthropic's usage endpoint, using your Claude Code login. It asks right after you used Claude, whether that was the desktop app, VS Code or the terminal, at most every 2 minutes, plus a slow check every 15 minutes. That endpoint rate-limits hard, so the widget slows itself down after a rejection, waits as long as the server says and dims stale numbers.

Right-click the widget to see why the numbers are old.

## Uninstall

On macOS:

```bash
"$HOME/Applications/Usage Widget.app/Contents/MacOS/UsageWidget" --login off
pkill -x UsageWidget
rm -rf "$HOME/Applications/Usage Widget.app" "$HOME/.local/share/usage-widget" "$HOME/.claude/usage-widget"
```

On Windows and Linux, quit the widget and delete the folder. Then remove the `statusLine` entry from your settings.

MIT license.
