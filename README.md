# Claude Usage Widget

![The widget over a desktop wallpaper, showing S: 27 % 2h and W: 5 % 6d](docs/screenshot.png)

A small always-on-top widget for your Claude usage. Two lines on clear glass: `S` is the 5-hour session, `W` is the week. Each shows the percent used and the time until reset, like `2h`, `59m` or `3d`.

Unofficial, not affiliated with Anthropic.

## macOS

Native Swift. Needs macOS 14 or newer (the glass look needs 26), the Xcode Command Line Tools, and Claude Code signed in. The Claude desktop app includes Claude Code.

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

It has a translucent fill instead of glass. Drag to move it, right-click for the menu.

## Where the numbers come from

The widget asks Claude Code itself. After you used Claude, at most every 5 minutes, it runs one tiny headless request (about 1,700 tokens, a fraction of a cent) and reads the usage Claude Code reports. That works for the desktop app, VS Code and the terminal, and needs no extra login. While Claude is idle it checks every 15 minutes.

Right-click the widget to see when the numbers were last updated, or why they are old.

### Status-line hook (optional)

In a terminal session, Claude Code can pass your usage to a status-line command for free. Add this to `~/.claude/settings.json`, using the script for your system from the `hooks` folder (`statusline-hook.sh` on macOS and Linux, `statusline-hook.ps1` on Windows, started with `powershell -NoProfile -File`):

```json
"statusLine": { "type": "command", "command": "/path/to/claude-usage-widget/hooks/statusline-hook.sh" }
```

On macOS, `install.sh` also copies the script to `~/.local/share/usage-widget/statusline-hook.sh`. The desktop app does not run status lines, so this helps terminal users only.

## Uninstall

On macOS:

```bash
"$HOME/Applications/Usage Widget.app/Contents/MacOS/UsageWidget" --login off
pkill -x UsageWidget
rm -rf "$HOME/Applications/Usage Widget.app" "$HOME/.local/share/usage-widget" "$HOME/.claude/usage-widget"
```

On Windows and Linux, quit the widget and delete the folder. Then remove the `statusLine` entry from your settings.

MIT license.
