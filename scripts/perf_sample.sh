#!/bin/zsh
# Measures the running Diskeed: CPU time and wakeups over an interval, and the memory footprint at its end.
#
#   scripts/perf_sample.sh <label> [seconds]   # 30 seconds by default
#
# Compare like with like: the same build, the same window state and the same interval.
set -uo pipefail

pid=$(pgrep -x Diskeed) || { echo "Diskeed is not running" >&2; exit 1; }
secs=${2:-30}
cputime() { ps -o time= -p $pid | awk -F: '{print ($1*60+$2)}'; }
a=$(cputime)
line=$(top -l 2 -s $secs -pid $pid -stats cpu,idlew,th,mem | tail -1)
b=$(cputime)
fp=$(footprint -p $pid 2>/dev/null | awk '/phys_footprint:/ {print $2, $3; exit}')
[[ -z $fp ]] && fp=$(footprint $pid 2>/dev/null | grep -m1 -i 'footprint' | sed 's/.*Footprint: //')
printf '%-28s cpu %.2f%% (cputime %+.2fs/%ss)  top[cpu idlew th mem]: %s  footprint: %s\n' \
  "$1" $(( (b-a)*100.0/secs )) $((b-a)) $secs "$line" "$fp"
