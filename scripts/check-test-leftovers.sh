#!/bin/sh
# Fails when a test run left preference files behind (`make test` runs it).
#   scripts/check-test-leftovers.sh STAMP
# STAMP is a file touched before the tests started. A test's defaults domain
# must be a file inside its own temp folder: a named suite makes cfprefsd
# write ~/Library/Preferences/<name>.plist, and removing the domain later
# leaves that file in place. Reads only.
set -eu
stamp="$1"
[ -f "$stamp" ] || { echo "check-test-leftovers: no stamp file $stamp"; exit 1; }
# Test domains carry "Tests"/"tests" or a run's UUID in their name; the app's
# own domain (a debug run during the tests) has neither.
leftovers=$(find "$HOME/Library/Preferences" -maxdepth 1 -name '*.plist' -newer "$stamp" \
  | grep -E '[Tt]ests|[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}' || true)
if [ -n "$leftovers" ]; then
  echo "check-test-leftovers: the tests left preference files (use a domain file in the test's temp folder):"
  echo "$leftovers"
  exit 1
fi
