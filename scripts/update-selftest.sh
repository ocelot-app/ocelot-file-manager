#!/bin/bash
# Tries the updater on this Mac, without a server, the release key or a
# developer certificate: a development build is copied as "installed", a
# second copy is given a higher version and published into a local feed
# signed with a throw-away key, and the installed copy is pointed at it.
#
#   scripts/update-selftest.sh             opens the installed copy: choose
#                                          Ocelot ▸ Check for Updates…, then
#                                          Install and Relaunch
#   scripts/update-selftest.sh --admin     the same, with the copy in a folder
#                                          this account may not write to, so the
#                                          update asks for an administrator's
#                                          password
#   scripts/update-selftest.sh --headless  the copy checks, downloads, verifies
#                                          and installs by itself, without a
#                                          window or a relaunch, and reports
#   scripts/update-selftest.sh --relaunch  the copy goes the user's way by
#                                          itself (Check for Updates…, the
#                                          window, Install and Relaunch); the
#                                          script waits for the new version to
#                                          come up, checks it and quits it
#
# Everything lives in /tmp/ocelot-update-test, which each run starts by removing.
# Only development (Debug) builds read the feed from the environment; a
# released build asks the site and nothing else.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

readonly ROOT=/tmp/ocelot-update-test
readonly NEW_VERSION=99.0.0
readonly EXECUTABLE=OcelotFM

mode=manual
case "${1:-}" in
  "") ;;
  --admin) mode=admin ;;
  --headless) mode=headless ;;
  --relaunch) mode=relaunch ;;
  *) echo "usage: scripts/update-selftest.sh [--admin | --headless | --relaunch]" >&2; exit 2 ;;
esac
# How long the relaunch may take: a local feed and a small archive need a
# few seconds; the app's own probe gives up after a minute.
readonly RELAUNCH_LIMIT=90

die() { echo "update-selftest: $*" >&2; exit 1; }

feed_tool() { xcrun swift -suppress-warnings scripts/update-feed.swift "$@"; }

# Copies started from the test folder, by their path: other copies of
# Ocelot may be running and are left alone.
test_copies() { pgrep -f "ocelot-update-test/installed/.*/$EXECUTABLE" || true; }

# Only this account's copies: another account's cannot be quit from here.
if [[ "$mode" = manual || "$mode" = admin ]] && pgrep -U "$(id -u)" -x "$EXECUTABLE" >/dev/null; then
  die "quit Ocelot first: the copy under test must be the only one running"
fi
[ -z "$(test_copies)" ] || die "a copy from $ROOT is still running: quit it first"

make build
built="$(make --no-print-directory -s print-app)"
[ -d "$built" ] || die "no built app at $built"
name="$(basename "$built")"

target="$(realpath -q "$ROOT" || true)"
case "$target" in
  "") ;;
  /tmp/ocelot* | /private/tmp/ocelot*)
    # An --admin run leaves this folder closed to writing.
    [ ! -d "$target/installed" ] || chmod u+w "$target/installed"
    rm -rf "$target"
    ;;
  *) die "refused: $target is not the test folder" ;;
esac
mkdir -p "$ROOT/installed" "$ROOT/next" "$ROOT/feed"

installed="$ROOT/installed/$name"
next="$ROOT/next/$name"
ditto "$built" "$installed"
ditto "$built" "$next"
plutil -replace CFBundleShortVersionString -string "$NEW_VERSION" "$next/Contents/Info.plist"
# The version is part of what the signature seals: sign the changed copy again.
codesign --force --deep --sign - --timestamp=none "$next"

archive="$ROOT/feed/update-$NEW_VERSION.zip"
ditto -c -k --keepParent "$next" "$archive"
printf -- '- A trial update from `scripts/update-selftest.sh`.\n- Nothing here was published.\n' \
  >"$ROOT/notes.md"
public_key="$(feed_tool new-key-file "$ROOT/trial-key")"
bundle_id="$(plutil -extract CFBundleIdentifier raw "$installed/Contents/Info.plist")"
# The edition's feed: the Pro module's name is in the binary when the module is.
channel=open
if grep -aq OcelotProModule "$installed/Contents/MacOS/$EXECUTABLE"*; then channel=direct; fi
feed_tool make --version "$NEW_VERSION" --minimum-system 14.4 --channel "$channel" \
  --bundle-id "$bundle_id" --archive "$archive" --url "file://$archive" \
  --notes "$ROOT/notes.md" --key-file "$ROOT/trial-key" --output "$ROOT/feed/feed.json"

version_of() { plutil -extract CFBundleShortVersionString raw "$1/Contents/Info.plist"; }
before="$(version_of "$installed")"

if [ "$mode" = headless ]; then
  OCELOT_UPDATE_FEED="$ROOT/feed/feed.json" OCELOT_UPDATE_KEY="$public_key" \
    "$installed/Contents/MacOS/$EXECUTABLE" -OcelotTryUpdate YES
  after="$(version_of "$installed")"
  [ "$after" = "$NEW_VERSION" ] || die "the installed copy is still $after"
  codesign --verify --deep --strict "$installed" || die "the installed copy's signature is broken"
  echo "update-selftest: $installed went from $before to $after"
  exit 0
fi

if [ "$mode" = relaunch ]; then
  log="$ROOT/first-run.log"
  open -n --stderr "$log" --env "OCELOT_UPDATE_FEED=$ROOT/feed/feed.json" \
    --env "OCELOT_UPDATE_KEY=$public_key" "$installed" \
    --args -OcelotTryUpdate relaunch -OcelotStartPath "$ROOT"
  first="" second="" waited=0
  while [ "$waited" -lt "$RELAUNCH_LIMIT" ]; do
    running="$(test_copies)"
    [ -z "$first" ] && first="$(echo "$running" | head -1)"
    if [ -n "$first" ] && ! echo "$running" | grep -qx "$first"; then
      second="$(echo "$running" | grep -vx "$first" | head -1)"
      [ -n "$second" ] && break
    fi
    sleep 1
    waited=$((waited + 1))
  done
  cat "$log" >&2 || true
  [ -n "$first" ] || die "the installed copy did not start"
  [ -n "$second" ] || die "no new copy came up within $RELAUNCH_LIMIT s"
  after="$(version_of "$installed")"
  leftovers="$(sed -n 's/.*leftovers //p' "$log")"
  kill "$second"
  [ "$after" = "$NEW_VERSION" ] || die "the relaunched copy is still $after"
  codesign --verify --deep --strict "$installed" || die "the installed copy's signature is broken"
  [ -n "$leftovers" ] || die "the copy did not say where the previous version was kept"
  [ ! -e "$leftovers" ] || die "the previous version was left behind in $leftovers"
  echo "update-selftest: process $first quit, process $second came up as $after;" \
    "the previous version is gone; $second was asked to quit"
  exit 0
fi

[ "$mode" != admin ] || chmod a-w "$ROOT/installed"
open -n --env "OCELOT_UPDATE_FEED=$ROOT/feed/feed.json" --env "OCELOT_UPDATE_KEY=$public_key" \
  "$installed"
if [ "$mode" = admin ]; then
  cat <<STEPS

The copy at $installed (version $before) is running, in a folder
this account may not write to.
  1. Ocelot ▸ Check for Updates…  → the offer says macOS will ask for an
     administrator's name and password.
  2. Install and Relaunch, then Cancel in the password dialog → the offer
     is back and nothing changed.
  3. Install and Relaunch again, give the password → the app quits and opens again.
  4. Ocelot ▸ About Ocelot        → version $NEW_VERSION.
  5. ls -la $ROOT/installed → only the app, its owner still $(id -un),
     no .ocelot-previous folder.
Quit it when done; the next run removes $ROOT.
STEPS
  exit 0
fi
cat <<STEPS

The copy at $installed (version $before) is running.
  1. Ocelot ▸ Check for Updates…  → "Ocelot $NEW_VERSION is available" with two notes.
  2. Install and Relaunch         → the app quits and opens again.
  3. Ocelot ▸ About Ocelot        → version $NEW_VERSION.
Quit it when done; the next run removes $ROOT.
STEPS
