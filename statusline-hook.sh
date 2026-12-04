#!/usr/bin/env bash
# Claude Code statusLine command: stores the rate_limits it receives so the Usage Widget can read them without
# any network request. Prints nothing. Fires only in sessions that run a status line (terminal CLI).
python3 -c '
import json, os, sys, time
d = json.load(sys.stdin)
rl = d.get("rate_limits")
if rl:
    base = os.path.expanduser("~/.claude/usage-widget")
    os.makedirs(base, exist_ok=True)
    tmp = base + "/rate_limits.json.tmp"
    open(tmp, "w").write(json.dumps({"t": time.time(), "rate_limits": rl}))
    os.replace(tmp, base + "/rate_limits.json")
' 2>/dev/null
exit 0
