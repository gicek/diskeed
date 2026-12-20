#!/bin/zsh
# Starts the app with only the menu bar item and measures it quiet, then while files are written (scripts/churn_files.py).
#
#   scripts/perf_load.sh <app> <label>
#
# Quits a running Diskeed first. macOS asks once whether the terminal may control the app.
set -uo pipefail

cd ${0:A:h:h}
app=$1; label=$2
pgrep -xq Diskeed && { osascript -e 'tell application id "com.gicek.diskeed" to quit' >/dev/null 2>&1; sleep 3; }
pgrep -xq Diskeed && { echo "Diskeed is still running" >&2; exit 1; }
open -n $app; sleep 8
osascript -e 'tell application id "com.gicek.diskeed" to activate' -e 'delay 0.5' \
  -e 'tell application "System Events" to keystroke "w" using command down' >/dev/null 2>&1
sleep 20
pgrep -xq Diskeed || { echo "$label: the app quit with its window" >&2; exit 1; }
scripts/perf_sample.sh "$label menu bar, quiet" 60
python3 -I scripts/churn_files.py 75 & sleep 10
scripts/perf_sample.sh "$label menu bar, files written" 60
wait
