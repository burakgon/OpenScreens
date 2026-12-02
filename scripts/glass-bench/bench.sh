#!/bin/zsh
# The glass bench. README.md beside this file says what it measures and how.
#
#   bench.sh setup                       build the stimulus, the meter and the colour chart
#   bench.sh build <tree> <label>        build OpenScreens from a source tree, to be measured as <label>
#   bench.sh run <label> <name> <quality> <load> <seconds> [KEY=VALUE …]
#                                        one measured session from this Mac to itself
#   bench.sh startup <label> <name> <quality> [KEY=VALUE …]
#                                        how long until the first picture is on the glass
#   bench.sh apple <name> <load> <seconds>
#                                        Apple's Screen Sharing measured in the app's place
#   bench.sh forward                     the forwarder `apple` needs, until it is stopped
#   bench.sh chart <label> <name> [KEY=VALUE …]
#                                        the colour chart, a session showing it, and a picture of the screen
#
# <quality> is highPerformance, standard or fullQuality. <load> is calm, scroll
# or motion. <name> names the run and has to be new. KEY=VALUE pairs go into
# the app's environment. Everything is kept under ~/glass-bench, or under
# $GLASS_BENCH_HOME. The password of this Mac's user is asked for, or read
# from standard input.
set -u
SCRIPT="${0:A}"
HERE="${SCRIPT:h}"
BENCH="${GLASS_BENCH_HOME:-$HOME/glass-bench}"
APPS="$BENCH/apps"; BUILDS="$BENCH/builds"; RUNS="$BENCH/runs"
ACCOUNT="${GLASS_BENCH_USER:-$USER}"
STIMULUS_SIZE="${GLASS_BENCH_STIMULUS_SIZE:-1000x900}"
CELL="${GLASS_BENCH_CELL:-24}"
WARMUP="${GLASS_BENCH_WARMUP:-8}"
FORWARD_PORT="${GLASS_BENCH_FORWARD_PORT:-5999}"
PASSWORD=""

usage() {
  sed -n '2,21p' "$SCRIPT" | sed 's/^# \{0,1\}//'
  exit 2
}

read_password() {
  if [[ -t 0 ]]; then
    read -rs "PASSWORD?Password of $ACCOUNT on this Mac: "
    print
  else
    IFS= read -r PASSWORD
  fi
}

# A run's directory, which must not be there yet: nothing is ever written
# over, so two runs cannot be taken for one.
new_run() {
  local out="$RUNS/$1"
  if [[ -e "$out" ]]; then
    print -u2 "$out is there already. Give the run a new name."
    exit 1
  fi
  mkdir -p "$out"
  print -r -- "$out"
}

need_app() {
  [[ -d "$APPS/$1.app" ]] && return
  print -u2 "$APPS/$1.app is not built yet: bench.sh setup"
  exit 1
}

# Compiles one Swift file into an app, signed ad hoc, so that it can be
# started in the desktop session with `open` and be given a permission.
make_app() {
  local name="$1" source="$2" app="$APPS/$1.app"
  if [[ -d "$app" && "${GLASS_BENCH_REBUILD:-0}" != 1 ]]; then
    print "$app is there already"
    return
  fi
  mkdir -p "$app/Contents/MacOS"
  swiftc -O -swift-version 5 "$source" -o "$app/Contents/MacOS/$name" || exit 1
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIdentifier</key><string>dev.openscreens.glass-bench.$name</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
  codesign --force -s - "$app" 2>&1 | tail -1
  print "built $app"
}

setup() {
  make_app Stimulus "$HERE/stimulus.swift"
  make_app GlassMeter "$HERE/glassmeter.swift"
  make_app ColorChart "$HERE/colorchart.swift"
  print "GlassMeter reads the screen. The first time it runs, allow it under"
  print "System Settings › Privacy & Security › Screen & System Audio Recording."
}

# The Debug configuration, which has the scripted launches, compiled with
# the optimizer on, so that what is measured is the code people run.
build() {
  local tree="$1" label="$2"
  mkdir -p "$BUILDS/$label"
  ( cd "$tree" && xcodebuild build \
      -project OpenScreens.xcodeproj \
      -scheme "OpenScreens" \
      -configuration Debug \
      -destination "platform=macOS" \
      -derivedDataPath "$BUILDS/$label" \
      CODE_SIGNING_ALLOWED=NO \
      SWIFT_OPTIMIZATION_LEVEL=-O \
      GCC_OPTIMIZATION_LEVEL=s \
      SWIFT_COMPILATION_MODE=wholemodule \
      ENABLE_TESTABILITY=NO \
      ONLY_ACTIVE_ARCH=YES ) > "$BUILDS/$label.log" 2>&1
  local result=$?
  grep -E "BUILD SUCCEEDED|BUILD FAILED|error:" "$BUILDS/$label.log" | tail -5
  return $result
}

start_stimulus() {
  local out="$1" load="$2"
  pkill -x Stimulus 2>/dev/null
  sleep 0.3
  open -n "$APPS/Stimulus.app" --stdout "$out/stimulus.out" --stderr "$out/stimulus.err" \
    --args --origin 0,0 --cell "$CELL" --size "$STIMULUS_SIZE" --load "$load" --log "$out/stimulus.log"
  sleep 1.5
}

# A scripted session from this Mac to itself, which quits after <seconds>.
# It has a library and settings of its own, forgotten before every run, and
# never the ones the app is used with.
session() {
  local label="$1" out="$2" quality="$3" seconds="$4"; shift 4
  local app="$BUILDS/$label/Build/Products/Debug/OpenScreens.app"
  if [[ ! -d "$app" ]]; then
    print -u2 "There is no build called $label: bench.sh build <tree> $label"
    return 1
  fi
  mkdir -p "$out/data"
  defaults delete com.burakgon.openscreens.isolated 2>/dev/null
  local arguments=(--env "OPENSCREENS_CONNECT=vnc://${ACCOUNT}:${PASSWORD}@${GLASS_BENCH_HOST:-127.0.0.1}"
                   --env "OPENSCREENS_QUALITY=$quality"
                   --env "OPENSCREENS_DATA_DIR=$out/data"
                   --env "OPENSCREENS_REPORT=$out/report"
                   --env "OPENSCREENS_REPORT_AFTER=$seconds"
                   --env "OPENSCREENS_EXIT=1")
  local pair
  for pair in "$@"; do arguments+=(--env "$pair"); done
  open -n -W "$app" --stdout "$out/app.out" --stderr "$out/app.err" "${arguments[@]}" &
  local opened=$!
  # Never leave a session behind: the time asked for, and a margin.
  ( sleep $((seconds + 75)); pkill -f "$app/Contents/MacOS/OpenScreens" 2>/dev/null ) &
  local guard=$!
  wait $opened 2>/dev/null
  kill $guard 2>/dev/null
}

# What the machine is doing while it is measured.
watch_processors() {
  top -l $(($2 / 2)) -s 2 -stats pid,command,cpu -n 12 2>/dev/null \
    | grep -E "OpenScreens|screensharingd|WindowServer|Screen Sharing|GlassMeter|Stimulus" > "$1/top.txt"
}

meter() {
  open -n -W "$APPS/GlassMeter.app" --stdout "$1/meter.out" --stderr "$1/meter.err" \
    --args --seconds "$2" --out "$1/meter.jsonl"
}

run() {
  local label="$1" name="$2" quality="$3" load="$4" seconds="$5"; shift 5
  need_app Stimulus; need_app GlassMeter
  local out; out=$(new_run "$name") || exit 1
  read_password
  start_stimulus "$out" "$load"
  session "$label" "$out" "$quality" $((WARMUP + seconds + 3)) "$@" &
  local running=$!
  sleep $((WARMUP + 2))
  watch_processors "$out" "$seconds" &
  meter "$out" "$seconds"
  wait $running 2>/dev/null
  pkill -x Stimulus 2>/dev/null
  python3 "$HERE/analyze.py" "$out/meter.jsonl" --label "$name" --top "$out/top.txt" --report "$out/report.json"
}

# The meter is started first and reads the display the whole time. The
# moment the app is started is written down in the meter's clock.
startup() {
  local label="$1" name="$2" quality="$3"; shift 3
  need_app Stimulus; need_app GlassMeter
  local out; out=$(new_run "$name") || exit 1
  read_password
  start_stimulus "$out" calm
  open -n "$APPS/GlassMeter.app" --stdout "$out/meter.out" --stderr "$out/meter.err" \
    --args --seconds 15 --out "$out/meter.jsonl"
  sleep 3
  local started
  started=$(python3 -c 'import time; print(time.clock_gettime_ns(time.CLOCK_UPTIME_RAW) // 1000)')
  session "$label" "$out" "$quality" 10 "$@"
  sleep 3
  pkill -x Stimulus 2>/dev/null
  python3 "$HERE/analyze.py" --first-picture "$out/meter.jsonl" "$started" --label "$name"
}

# Apple's Screen Sharing will not open the Mac it runs on, so it is given
# the forwarder's port. Its window opens over the stimulus: make it smaller
# and move it beside the stimulus before the meter starts, which is what
# the long warm-up is for.
apple() {
  local name="$1" load="$2" seconds="$3"
  need_app Stimulus; need_app GlassMeter
  local out; out=$(new_run "$name") || exit 1
  read_password
  local warmup="${GLASS_BENCH_WARMUP:-85}"
  start_stimulus "$out" "$load"
  open "vnc://${ACCOUNT}:${PASSWORD}@127.0.0.1:${FORWARD_PORT}"
  print "Screen Sharing is opening. Make its window smaller and move it beside the"
  print "stimulus: the meter starts in $warmup seconds."
  sleep $((warmup + 2))
  watch_processors "$out" "$seconds" &
  meter "$out" "$seconds"
  sleep 1
  osascript -e 'tell application "Screen Sharing" to quit' 2>/dev/null
  pkill -x Stimulus 2>/dev/null
  python3 "$HERE/analyze.py" "$out/meter.jsonl" --label "$name" --top "$out/top.txt"
}

chart() {
  local label="$1" name="$2"; shift 2
  need_app ColorChart
  local out; out=$(new_run "$name") || exit 1
  read_password
  open -n "$APPS/ColorChart.app" --stdout "$out/chart.out" \
    --args --seconds 45 --origin "${GLASS_BENCH_CHART_ORIGIN:-20,40}" --cell 88 --columns 4
  session "$label" "$out" "${GLASS_BENCH_QUALITY:-highPerformance}" 24 "$@" &
  local running=$!
  sleep 17
  screencapture -x "$out/screen.png" 2>/dev/null
  wait $running 2>/dev/null
  pkill -x ColorChart 2>/dev/null
  print "The chart's patches are in $out/chart.out."
  if [[ -s "$out/screen.png" ]]; then
    print "The screen is in $out/screen.png. colours.py compares the two,"
    print "given where the session shows the screen."
  else
    print -u2 "No picture of the screen could be taken: a terminal that is not allowed to"
    print -u2 "record the screen cannot. Run this from one that is."
  fi
}

[[ $# -ge 1 ]] || usage
command="$1"; shift
case "$command" in
  setup)   setup ;;
  build)   [[ $# -eq 2 ]] || usage; build "$@" ;;
  run)     [[ $# -ge 5 ]] || usage; run "$@" ;;
  startup) [[ $# -ge 3 ]] || usage; startup "$@" ;;
  apple)   [[ $# -eq 3 ]] || usage; apple "$@" ;;
  forward) exec python3 "$HERE/forward.py" "$FORWARD_PORT" 127.0.0.1 5900 ;;
  chart)   [[ $# -ge 2 ]] || usage; chart "$@" ;;
  *)       usage ;;
esac
