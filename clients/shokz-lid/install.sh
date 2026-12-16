#!/bin/bash
set -euo pipefail
umask 077

source_dir="$(cd "$(dirname "$0")" && pwd)"
label=local.voice.shokz-lid
domain="gui/$(id -u)"
destination="$HOME/Library/Voice/ShokzLid"
agent_dir="$HOME/Library/LaunchAgents"
agent_plist="$agent_dir/$label.plist"

mkdir -p "$destination" "$agent_dir"
build="$(mktemp -d "$destination/build.XXXXXX")"
trap 'rm -f "$build/shokz-lid" "$build/agent.plist"; rmdir "$build"' EXIT

/usr/bin/xcrun clang -O2 -Wall -Wextra -Wno-unused-parameter -fobjc-arc \
    -framework Foundation -framework CoreGraphics -framework IOKit -framework IOBluetooth \
    -o "$build/shokz-lid" "$source_dir/shokz-lid.m"

/usr/bin/python3 - "$build/agent.plist" "$destination" "$label" <<'PY'
import pathlib
import plistlib
import sys

plist, directory, label = sys.argv[1:]
root = pathlib.Path(directory)
pathlib.Path(plist).write_bytes(plistlib.dumps({
    "Label": label,
    "ProgramArguments": [str(root / "shokz-lid")],
    "RunAtLoad": True,
    "KeepAlive": {"SuccessfulExit": False},
    "ThrottleInterval": 30,
    "StandardOutPath": str(root / "service.log"),
    "StandardErrorPath": str(root / "service.log"),
}))
PY
/usr/bin/plutil -lint "$build/agent.plist"

if /bin/launchctl print "$domain/$label" >/dev/null 2>&1; then
    /bin/launchctl bootout "$domain/$label"
fi
/usr/bin/install -m 700 "$build/shokz-lid" "$destination/shokz-lid"
/usr/bin/install -m 600 "$build/agent.plist" "$agent_plist"
/bin/launchctl bootstrap "$domain" "$agent_plist"

if /bin/launchctl print "$domain/$label" >/dev/null 2>&1; then
    if /bin/launchctl print "$domain/$label-trial" >/dev/null 2>&1; then
        /bin/launchctl bootout "$domain/$label-trial"
    fi
fi
