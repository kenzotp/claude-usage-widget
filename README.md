# Claude Usage Widget

A small macOS widget that stays on top of your windows and shows how much of your Claude limits you have used. Two lines of text on clear glass. No bars, rings or buttons.

![The widget over a desktop wallpaper, showing S: 27 % 2h and W: 5 % 6d](docs/screenshot.png)

The two lines look like this:

```
S: 13 % 2h
W: 20 % 3d
```

`S` is the 5-hour session, `W` is the week. Each line shows the percent used and the time until it resets. Session time reads `2h`, then `59m` under an hour. Week time reads `3d`, then `5h` under a day, then `59m` under an hour.

This is an unofficial hobby project, not affiliated with Anthropic. The data sources below are not guaranteed to stay the same.

## Requirements

- macOS 14 or newer. The glass look needs macOS 26. Older versions get a blurred background.
- Xcode Command Line Tools: `xcode-select --install`. Full Xcode is not needed.
- Claude Code, signed in with a claude.ai account.

## Install

```bash
git clone https://github.com/kenzotp/claude-usage-widget.git
cd claude-usage-widget
./install.sh
```

This builds the app, copies it to `~/Applications`, starts it and turns on launch at login.

Drag the widget to move it. Right-click for Refresh now, Launch at login and Quit.

## Where the numbers come from

Claude Code can hand your usage to a status-line command. The widget uses that first, because it needs no network. If that data is missing or older than 5 minutes, it asks Anthropic's usage endpoint instead.

### Status-line hook (recommended)

`install.sh` copies `statusline-hook.sh` to `~/.local/share/usage-widget/`. Add this to `~/.claude/settings.json`:

```json
"statusLine": { "type": "command", "command": "~/.local/share/usage-widget/statusline-hook.sh" }
```

The script prints nothing and saves the usage to `~/.claude/usage-widget/rate_limits.json`. If you already have a status line, call the script from yours.

It updates after each message in a terminal Claude Code session. It does not run in `claude -p`, and sessions in the Claude desktop app may not run it. The field is documented for Pro, Max and Ultra plans. It was also present on a Team plan.

### Usage endpoint (fallback)

The widget calls `api.anthropic.com/api/oauth/usage` with your Claude Code login from the Keychain, read through `/usr/bin/security`. It never stores or logs the token. It asks at most every 5 minutes.

This endpoint limits requests hard. Polling every 30 seconds got a 1-hour HTTP 429 ban. The widget waits as long as the server says, keeps that wait across restarts, and dims the last numbers until it works again. Errors go to `~/Library/Logs/UsageWidget.log`.

## Commands

```bash
BIN="$HOME/Applications/Usage Widget.app/Contents/MacOS/UsageWidget"
"$BIN" --demo           # fake numbers, no Keychain, no network
"$BIN" --selftest       # formatting and parsing tests
"$BIN" --probe          # one live endpoint call, counts against the limit
"$BIN" --login on       # or off, or status
```

## Uninstall

```bash
"$HOME/Applications/Usage Widget.app/Contents/MacOS/UsageWidget" --login off
pkill -x UsageWidget
rm -rf "$HOME/Applications/Usage Widget.app" "$HOME/.local/share/usage-widget" "$HOME/.claude/usage-widget"
```

Then remove the `statusLine` entry from `~/.claude/settings.json`.

## License

MIT
