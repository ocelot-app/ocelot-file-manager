#!/bin/sh
# Syncs the String Catalogs with the strings the compiler found in the last
# build (`make strings`; `make build` must have run with the same Pro setting).
#   scripts/sync-strings.sh [--check] OBJECTS_DIR [PRO_CATALOG]
# --check stops after the Pro check below (`make strings-check`).
# OBJECTS_DIR is the app target's Objects-normal/<arch> folder. Each table goes
# to the catalog of its name: Localizable to the core's, Pro to the module's.
# A Pro source that writes into any other table would carry Pro text into the
# public catalog, so the script stops before syncing anything.
set -eu
cd "$(dirname "$0")/.."
check_only=0
if [ "${1:-}" = "--check" ]; then check_only=1; shift; fi
objects="$1"
pro_catalog="${2:-}"

[ -d "$objects" ] || { echo "sync-strings: no build output in $objects (run make build)"; exit 1; }

# The compiler and xcstringstool format the JSON differently ("a": vs
# "a" :, / vs \/), so the match allows both.
leaks=$(perl -0 -ne '
  next unless m{"source"\s*:\s*"[^"]*\\?/(?:Pro|ocelot-pro)\\?/Sources\\?/};
  while (/"([^"]+)"\s*:\s*\[/g) { print "$ARGV: table $1\n" unless $1 eq "Pro" }
' "$objects"/*.stringsdata)
if [ -n "$leaks" ]; then
  echo "sync-strings: Pro sources must use the table \"Pro\" (String(localized: …, table: \"Pro\")):"
  echo "$leaks"
  exit 1
fi

[ "$check_only" = 1 ] && exit 0

set -- Resources/Localizable.xcstrings
[ -n "$pro_catalog" ] && set -- "$@" "$pro_catalog"
for f in "$objects"/*.stringsdata; do set -- "$@" --stringsdata "$f"; done
xcrun xcstringstool sync "$@"
