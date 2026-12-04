#!/usr/bin/env bash
# Build, install to ~/Applications (a stable path, so autostart survives deleting the checkout), enable launch at login, start it.
set -euo pipefail
cd "$(dirname "$0")"
./build.sh >/dev/null
dest="$HOME/Applications/Usage Widget.app"
pkill -x UsageWidget 2>/dev/null || true
sleep 1
mkdir -p "$HOME/Applications"
rm -rf "$dest"
cp -R "build/Usage Widget.app" "$dest"
mkdir -p "$HOME/.local/share/usage-widget"
cp ../hooks/statusline-hook.sh "$HOME/.local/share/usage-widget/statusline-hook.sh"
"$dest/Contents/MacOS/UsageWidget" --login on
open "$dest"
echo "Installed: $dest"
