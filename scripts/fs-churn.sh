#!/bin/bash
# Changes a fixture folder on disk while Ocelot shows it, and samples Ocelot's
# CPU. Answers: does the view keep up, does it flicker, what does a reload cost.
# Writes only under /tmp/ocelot*; its own files are removed on exit (Ctrl+C too).
#
#   scripts/fs-churn.sh                                  # mixed, every 0.5 s, 120 s
#   scripts/fs-churn.sh --mode burst --duration 60
#   scripts/fs-churn.sh --dir /tmp/ocelot-grid --interval 0.2 --mode append
#
# Modes:
#   mixed   each tick: create a file, grow an existing file in place, rename one,
#           delete the oldest once 20 exist (the default)
#   create  each tick: one new file (watch the item count and the scroll position)
#   append  each tick: grow one existing fixture file IN PLACE (size/date change
#           without any entry added or removed — the case a plain kqueue watcher misses)
#   burst   every 5 s: 500 files appear, 2 s later they vanish (a build or an unzip)
set -euo pipefail

DIR=/tmp/ocelot-grid
INTERVAL=0.5
DURATION=120
MODE=mixed
# Ocelot's process name; never "Ocelot" (an unrelated App Store app).
PROCESS=OcelotFM
BURST_SIZE=500
BURST_EVERY=5
BURST_LIFETIME=2
MIXED_KEEP=20

while (( $# > 0 )); do
  case "$1" in
    --dir) DIR="$2"; shift 2 ;;
    --interval) INTERVAL="$2"; shift 2 ;;
    --duration) DURATION="$2"; shift 2 ;;
    --mode) MODE="$2"; shift 2 ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

case "$DIR" in
  /tmp/ocelot*) ;;
  *) echo "refused: --dir must be under /tmp/ocelot* ($DIR)" >&2; exit 1 ;;
esac
[[ -d "$DIR" ]] || { echo "no such folder: $DIR (run scripts/grid-fixture.sh first)" >&2; exit 1; }
case "$MODE" in mixed|create|append|burst) ;; *) echo "unknown mode: $MODE" >&2; exit 2 ;; esac

cpuLog="$(mktemp -t ocelot-churn-cpu)"
samplerPID=""

cleanup() {
  [[ -n "$samplerPID" ]] && kill "$samplerPID" 2>/dev/null || true
  # Only names this script creates; the fixture itself stays (appended files keep their growth).
  find "$DIR" -maxdepth 1 \( -name 'churn-*' -o -name 'burst-*' \) -delete 2>/dev/null || true
  if [[ -s "$cpuLog" ]]; then
    awk '{ s += $1; if (NR == 1 || $1 > mx) mx = $1; if (NR == 1 || $1 < mn) mn = $1 }
         END { printf "%s CPU over %d samples: min %.1f%%  avg %.1f%%  max %.1f%%\n", p, NR, mn, s / NR, mx }' \
      p="$PROCESS" "$cpuLog"
  else
    echo "no CPU samples: $PROCESS was not running"
  fi
  rm -f "$cpuLog"
  echo "churn files removed"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

# CPU sampler: one line per second while Ocelot runs.
(
  while true; do
    pid="$(pgrep -x "$PROCESS" | head -1 || true)"
    if [[ -n "$pid" ]]; then
      cpu="$(ps -o %cpu= -p "$pid" | tr -d ' ')"
      [[ -n "$cpu" ]] && echo "$cpu" >> "$cpuLog" && printf '\r  %s CPU %5s%%   ' "$PROCESS" "$cpu" >&2
    fi
    sleep 1
  done
) &
samplerPID=$!

victims=()
while IFS= read -r f; do victims+=("$f"); done < <(find "$DIR" -maxdepth 1 -type f -name 'file*.txt' | head -200)
if [[ "$MODE" == append || "$MODE" == mixed ]] && (( ${#victims[@]} == 0 )); then
  echo "no file*.txt in $DIR to grow" >&2; exit 1
fi

if [[ "$MODE" == burst ]]; then rhythm="$BURST_SIZE files every ${BURST_EVERY}s"; else rhythm="every ${INTERVAL}s"; fi
echo "churning $DIR — mode $MODE, $rhythm, for ${DURATION}s (Ctrl+C stops)"
tick=0
created=()
end=$((SECONDS + DURATION))
while (( SECONDS < end )); do
  tick=$((tick + 1))
  case "$MODE" in
    create)
      touch "$DIR/churn-$(printf '%06d' "$tick").txt"
      ;;
    append)
      echo "line $tick $(date +%T)" >> "${victims[$((tick % ${#victims[@]}))]}"
      ;;
    mixed)
      new="$DIR/churn-$(printf '%06d' "$tick").txt"
      echo "tick $tick" > "$new"
      created+=("$new")
      echo "line $tick" >> "${victims[$((tick % ${#victims[@]}))]}"
      if (( tick % 3 == 0 )); then
        mv "$new" "$DIR/churn-$(printf '%06d' "$tick")-renamed.txt"
        created[${#created[@]}-1]="$DIR/churn-$(printf '%06d' "$tick")-renamed.txt"
      fi
      if (( ${#created[@]} > MIXED_KEEP )); then
        rm -f "${created[0]}"
        created=("${created[@]:1}")
      fi
      ;;
    burst)
      if (( tick % BURST_EVERY == 1 )); then
        ( cd "$DIR" && seq -f "burst-$tick-%04g.tmp" 1 "$BURST_SIZE" | xargs touch )
        sleep "$BURST_LIFETIME"
        find "$DIR" -maxdepth 1 -name "burst-$tick-*" -delete
      fi
      ;;
  esac
  # Burst counts whole seconds (BURST_EVERY ticks apart); the others tick at --interval.
  if [[ "$MODE" == burst ]]; then sleep 1; else sleep "$INTERVAL"; fi
done
echo
