#!/bin/zsh
# Starts the app and measures it idle, first with the Overview window, then with only the menu bar item.
#
#   scripts/perf_idle.sh <app> <label>   # for example scripts/perf_idle.sh build/perf/Diskeed.app after
#
# Quits a running Diskeed first. macOS asks once whether the terminal may control the app.
set -uo pipefail

cd ${0:A:h:h}
app=$1; label=$2
pgrep -xq Diskeed && { osascript -e 'tell application id "com.gicek.diskeed" to quit' >/dev/null 2>&1; sleep 3; }
pgrep -xq Diskeed && { echo "Diskeed is still running" >&2; exit 1; }
open -n $app; sleep 6
osascript -e 'tell application "System Events" to tell process "Diskeed" to click menu item "Overview" of menu 1 of menu bar item "Go" of menu bar 1' >/dev/null 2>&1
sleep 25
scripts/perf_sample.sh "$label window(Overview)" 30
osascript -e 'tell application id "com.gicek.diskeed" to activate' -e 'delay 0.5' \
  -e 'tell application "System Events" to keystroke "w" using command down' >/dev/null 2>&1
sleep 15
if pgrep -xq Diskeed; then scripts/perf_sample.sh "$label menu bar only" 30; else echo "$label: the app quit with its window"; fi
