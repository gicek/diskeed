#!/bin/zsh
# Builds the release app. Called by make release, which runs the tests first.
# The app is signed with a Developer ID but not notarized.
#
#   build/release/Diskeed.app
#   build/release/Diskeed-<version>-unnotarized.zip
#   build/release/BUILD_INFO, SHA256SUMS
#
# Intermediate files go to build/intermediates and are created anew each time.
# Requires Xcode, XcodeGen and the Developer ID Application certificate of the team in Config/Diskeed.local.xcconfig.
set -euo pipefail

root=${0:A:h:h}
cd "$root"
fail() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }

# As in the Makefile: use Xcode even when xcode-select points to the Command Line Tools.
if [[ -z ${DEVELOPER_DIR:-} ]]; then
  DEVELOPER_DIR=$(xcode-select -p 2>/dev/null || true)
  [[ -z $DEVELOPER_DIR || $DEVELOPER_DIR == *CommandLineTools* ]] \
    && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
export DEVELOPER_DIR

release_dir=$root/build/release
work=$root/build/intermediates
xcodebuild=(xcodebuild -project Diskeed.xcodeproj -scheme Diskeed -configuration Release)

step "Checking the environment"
command -v xcodegen >/dev/null || fail "xcodegen is missing: brew install xcodegen"
xcodegen generate --quiet
settings=$("${xcodebuild[@]}" -showBuildSettings 2>/dev/null)
setting() { awk -v key="$1" '$1 == key { print $3; exit }' <<< "$settings"; }
version=$(setting MARKETING_VERSION)
build=$(setting CURRENT_PROJECT_VERSION)
team=$(setting DEVELOPMENT_TEAM)
[[ -n $version && -n $build ]] || fail "The version could not be read."
[[ -n $team ]] || fail "Developer ID signing is not set up. See Config/Diskeed.local.xcconfig.example."
identities=$(security find-identity -v -p codesigning)
[[ $identities == *"Developer ID Application: "*"($team)"* ]] || fail "The keychain has no Developer ID Application certificate of team $team."

# Record the state of the source before building.
commit=$(git rev-parse HEAD 2>/dev/null || echo none)
dirty=$([[ -n $(git status --porcelain 2>/dev/null) ]] && echo yes || echo no)
built_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)

# Unregister the old app before deleting it, and the intermediate ones when the script ends.
scripts/unregister_apps.sh "$work" "$release_dir"
rm -rf "$work" "$release_dir"
mkdir -p "$work" "$release_dir"
trap '"$root/scripts/unregister_apps.sh" "$work"' EXIT

step "Archiving Diskeed $version ($build)"
"${xcodebuild[@]}" archive -destination "generic/platform=macOS" -archivePath "$work/Diskeed.xcarchive" \
  -derivedDataPath "$work/DerivedData" -quiet

step "Exporting with Developer ID"
cat > "$work/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
  <key>teamID</key><string>$team</string>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath "$work/Diskeed.xcarchive" -exportPath "$work/export" \
  -exportOptionsPlist "$work/ExportOptions.plist" -quiet
app=$release_dir/Diskeed.app
mv "$work/export/Diskeed.app" "$app"

step "Checking the signature"
codesign --verify --deep --strict "$app"
for item in "$app" "$app/Contents/PlugIns/DiskeedFinderExtension.appex" "$app/Contents/MacOS/diskeed-cli"; do
  [[ -e $item ]] || fail "The app does not contain ${item#$app/}."
  details=$(codesign -dvv "$item" 2>&1)
  [[ $details == *"flags="*"runtime"* ]] || fail "${item:t}: the hardened runtime is not enabled."
  [[ $details == *$'\nTimestamp='* ]] || fail "${item:t}: the secure timestamp is missing."
  [[ $'\n'$details$'\n' == *$'\nTeamIdentifier='"$team"$'\n'* ]] || fail "${item:t}: not signed by team $team."
  entitlements=$(codesign -d --entitlements - --xml "$item" 2>/dev/null)
  [[ $entitlements != *get-task-allow* ]] || fail "${item:t}: a release must not have get-task-allow."
done
details=$(codesign -dvv "$app" 2>&1)

zip=Diskeed-$version-unnotarized.zip
ditto -c -k --keepParent "$app" "$release_dir/$zip"
cat > "$release_dir/BUILD_INFO" <<INFO
PRODUCT=Diskeed
VERSION=$version
BUILD=$build
COMMIT=$commit
DIRTY=$dirty
BUILT_AT=$built_at
XCODE=$(xcodebuild -version | paste -sd ' ' -)
ARCHS=$(lipo -archs "$app/Contents/MacOS/Diskeed")
SIGNED_BY=$(sed -n '/^Authority=/{s///p;q;}' <<< "$details")
NOTARIZED=no
INFO
(cd "$release_dir" && shasum -a 256 "$zip" > SHA256SUMS)

step "Diskeed $version ($build): signed, not notarized"
echo "    $release_dir"
