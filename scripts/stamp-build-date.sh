#!/bin/bash
# Build phase of the app: writes today's date in UTC (YYYY-MM-DD) into the
# built Info.plist as OcelotBuildDate, where the About box reads it. It runs
# before code signing, so the signature covers the stamp.
set -euo pipefail

plist="$TARGET_BUILD_DIR/$INFOPLIST_PATH"
if [ ! -f "$plist" ]; then
  echo "error: no Info.plist at $plist" >&2
  exit 1
fi
date_utc="$(date -u +%Y-%m-%d)"
/usr/libexec/PlistBuddy -c "Delete :OcelotBuildDate" "$plist" 2>/dev/null || true
/usr/libexec/PlistBuddy -c "Add :OcelotBuildDate string $date_utc" "$plist"
