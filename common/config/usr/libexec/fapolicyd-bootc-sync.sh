#!/bin/bash
# Drop the fapolicyd trust database when the image's RPM database changed
# (bootc upgrade/rollback) so it is rebuilt from the new immutable /usr.
set -euo pipefail

RPMDB=
for candidate in /usr/lib/sysimage/rpm/rpmdb.sqlite /usr/share/rpm/rpmdb.sqlite /var/lib/rpm/rpmdb.sqlite; do
    if [[ -r "$candidate" ]]; then RPMDB=$candidate; break; fi
done
STATE_DIR=/var/lib/fapolicyd
STAMP="${STATE_DIR}/.bootc-rpmdb-sha256"

[[ -n "$RPMDB" ]] || exit 0
mkdir -p "$STATE_DIR"

current=$(sha256sum "$RPMDB" | cut -d' ' -f1)
previous=$(cat "$STAMP" 2>/dev/null || true)

if [[ "$current" != "$previous" ]]; then
    rm -f "$STATE_DIR/data.mdb" "$STATE_DIR/lock.mdb"
    /usr/sbin/fagenrules
    printf '%s\n' "$current" > "$STAMP"
fi
