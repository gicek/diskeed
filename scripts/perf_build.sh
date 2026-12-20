#!/bin/zsh
# Builds the optimized app to build/perf/Diskeed.app, for measurements only. It is not registered with macOS.
#
#   scripts/perf_build.sh
set -uo pipefail

cd ${0:A:h:h}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
xcodebuild -project Diskeed.xcodeproj -scheme Diskeed -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath build/perf-dd -quiet build 2>&1 | grep -E ' error|: warning: ' | head
src=build/perf-dd/Build/Products/Release/Diskeed.app
[[ -d $src ]] || { echo "error: the build produced no app" >&2; exit 1; }
rm -rf build/perf/Diskeed.app && mkdir -p build/perf && ditto $src build/perf/Diskeed.app
pluginkit -r $PWD/$src/Contents/PlugIns/DiskeedFinderExtension.appex 2>/dev/null
scripts/unregister_apps.sh build/perf-dd >/dev/null 2>&1
echo "==> build/perf/Diskeed.app"
