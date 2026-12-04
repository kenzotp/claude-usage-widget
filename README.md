# Claude Usage Widget

![The widget over a desktop wallpaper, showing S: 27 % 2h and W: 5 % 6d](docs/screenshot.png)

A small always-on-top macOS widget for your Claude usage. Two lines on clear glass: `S` is the 5-hour session, `W` is the week. Each shows the percent used and the time until reset, like `2h`, `59m` or `3d`.

Unofficial, not affiliated with Anthropic.

## Install

Needs macOS 14 or newer (the glass look needs 26), the Xcode Command Line Tools, and Claude Code signed in.

```bash
git clone https://github.com/kenzotp/claude-usage-widget.git
cd claude-usage-widget
./install.sh
```

Drag to move it. Right-click for refresh, launch at login and quit.

## Where the numbers come from

Claude Code can pass your usage to a status-line command, which needs no network. Add this to `~/.claude/settings.json`:

```json
"statusLine": { "type": "command", "command": "~/.local/share/usage-widget/statusline-hook.sh" }
```

It updates after each message in a terminal Claude Code session. Anthropic documents the field for Pro, Max and Ultra plans. It also appeared on a Team plan.

When that data is missing or older than 5 minutes, the widget asks Anthropic's usage endpoint instead, using your Claude Code login from the Keychain. It asks at most every 5 minutes, because that endpoint rate-limits hard. The widget waits as long as the server says and dims stale numbers.

## Uninstall

```bash
"$HOME/Applications/Usage Widget.app/Contents/MacOS/UsageWidget" --login off
pkill -x UsageWidget
rm -rf "$HOME/Applications/Usage Widget.app" "$HOME/.local/share/usage-widget" "$HOME/.claude/usage-widget"
```

Then remove the `statusLine` entry from your settings.

MIT license.
