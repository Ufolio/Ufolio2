#!/bin/bash
# Speed guard: compares this checkout against a known-fast build (default v0.61.0-beta.7) before
# a release, so new work can't quietly slow browsing or Head Start.
#
#   ./scripts/speed-guard.sh [base-tag] [rounds]
#
# Builds a test copy of each, then loads the sites in scripts/speed-guard-urls.txt with each copy
# in turn (alternating, so the network affects both alike): once plainly and once as Head Start
# would (the page loaded ahead while the pointer rests on its link). Prints the median times and
# exits 1 if this checkout is clearly slower (over 25% and 60 ms more on any measure).
set -euo pipefail
cd "$(dirname "$0")/.."
BASE="${1:-v0.61.0-beta.7}"; ROUNDS="${2:-3}"
OUT="${TMPDIR:-/tmp}/ufolio-speed-guard"; rm -rf "$OUT"; mkdir -p "$OUT"
URLS="$PWD/scripts/speed-guard-urls.txt"

make_copy() {   # make_copy <source folder> <name>
  ( cd "$1" && UFOLIO_TESTS=1 bash scripts/build-app.sh --quick >"$OUT/build-$2.log" 2>&1 ) || { tail -20 "$OUT/build-$2.log"; exit 1; }
  local A="$OUT/$2/Ufolio Perf.app"; mkdir -p "$OUT/$2"
  cp -R "$1/build/Ufolio Browser.app" "$A"
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.danxharvard.hushbrowser.perftest" -c "Set :CFBundleDisplayName Ufolio Perf" "$A/Contents/Info.plist"
  codesign --force --deep --sign - "$A" 2>/dev/null
}

echo "→ Building $BASE"
git worktree remove --force "$OUT/src" 2>/dev/null || true
git worktree add --detach "$OUT/src" "$BASE" >/dev/null 2>&1
make_copy "$OUT/src" base
git worktree remove --force "$OUT/src"
echo "→ Building this checkout"
make_copy "$PWD" head

run() {   # run <name> <mode> <n>
  pgrep -f "Ufolio Perf.app" | xargs kill -9 2>/dev/null || true; sleep 1
  local F="$OUT/$1-$2-$3.csv"
  if [ "$2" = headstart ]; then
    UFOLIO_BENCH="$URLS" UFOLIO_BENCH_OUT="$F" UFOLIO_BENCH_PRELOAD=1 "$OUT/$1/Ufolio Perf.app/Contents/MacOS/Hush" >/dev/null 2>&1 &
  else
    UFOLIO_BENCH="$URLS" UFOLIO_BENCH_OUT="$F" "$OUT/$1/Ufolio Perf.app/Contents/MacOS/Hush" >/dev/null 2>&1 &
  fi
  local P=$!; for _ in $(seq 1 240); do kill -0 $P 2>/dev/null || break; sleep 1; done
  kill -9 $P 2>/dev/null || true
}

for n in $(seq 1 "$ROUNDS"); do
  for mode in plain headstart; do
    echo "→ Round $n, $mode"
    run base $mode $n; run head $mode $n
  done
done

python3 - "$OUT" <<'PY'
import csv, glob, os, statistics, sys
out = sys.argv[1]; bad = []
def med(name, mode, rnd, col):
    v = []
    for f in glob.glob(os.path.join(out, f"{name}-{mode}-*.csv")):
        for r in csv.reader(open(f)):
            if len(r) > 4 and r[0] == rnd and r[col].lstrip('-').isdigit() and int(r[col]) >= 0: v.append(int(r[col]))
    return int(statistics.median(v)) if v else None
print(f"{'measure':34} {'base':>7} {'this':>7}")
for mode in ("plain", "headstart"):
    for rnd in ("first", "return"):
        for col, label in ((2, "shows"), (4, "first paint"), (3, "finished")):
            b, h = med("base", mode, rnd, col), med("head", mode, rnd, col)
            if b is None or h is None: continue
            flag = h > b * 1.25 and h - b > 60
            if flag: bad.append(f"{mode} {rnd} {label}")
            print(f"{mode+' '+rnd+' '+label:34} {b:7} {h:7}{'  ← slower' if flag else ''}")
print("\nSLOWER: " + ", ".join(bad) if bad else "\nOK: no slower than the base")
sys.exit(1 if bad else 0)
PY
