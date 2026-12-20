#!/bin/zsh
# Builds Diskeed for distribution. Run it through make, which runs the tests first:
#
#   make release   # scripts/release.sh release: Developer ID–signed app and zip, not notarized
#                  #   -> build/release/Diskeed.app, Diskeed-<version>-unnotarized.zip
#   make dist      # scripts/release.sh dist: the above, then a notarized DMG to install from, the zip
#                  #   Sparkle updates from, and the appcast that announces it
#                  #   -> build/dist/Diskeed-<version>.dmg, Diskeed-<version>.zip, appcast.xml
#
# Nothing is uploaded; make publish (scripts/publish.sh) puts build/dist on GitHub Releases.
#
# Release notes come from docs/release-notes/<version>: en.md and <lang>.md for each language in
# scripts/languages.py (make bump creates them from a template). The appcast carries all of them and
# Sparkle shows the one in the app's language (scripts/localize_appcast.py). dist warns when any are
# missing or unedited; publish refuses.
#
# Each output folder gets BUILD_INFO (version, commit, Xcode, signing, notarization) and SHA256SUMS.
# Intermediates (archive, export, DerivedData) go to build/intermediates and are rebuilt every run.
# Downloaded packages stay in build/packages, so that a build does not depend on the network once it has them.
#
# Needs, and checks before building:
# - Xcode and XcodeGen
# - a Developer ID Application certificate for the team in Config/Diskeed.local.xcconfig
# - dist: uv (runs dmgbuild, pinned below, for the DMG layout in scripts/dmg_settings.py) and the DMG
#   background and volume icon in design/dmg (make dmg-art)
# - dist: a network connection, for the timestamp of the signature and for notarization
# - dist: a notarytool keychain profile, from NOTARY_PROFILE in the environment, else in
#   Config/Diskeed.local.xcconfig, else "Diskeed":
#     xcrun notarytool store-credentials Diskeed --apple-id <apple-id> --team-id <team-id>
# - the private EdDSA key that signs updates, in the keychain under the account SPARKLE_KEY_ACCOUNT
#   (default "ed25519", Sparkle's own default), matching SPARKLE_PUBLIC_ED_KEY in Config/Diskeed.xcconfig
set -euo pipefail

root=${0:A:h:h}
cd "$root"
mode=${1:-}
case $mode in
  release) notarize=false ;;
  dist) notarize=true ;;
  *) echo "usage: scripts/release.sh release|dist" >&2; exit 2 ;;
esac

fail() { echo "error: $*" >&2; exit 1; }
step() { echo "==> $*"; }
need() { command -v "$1" >/dev/null || fail "$1 is missing; $2"; }

# Same default as the Makefile: Xcode, even when xcode-select points at the Command Line Tools.
if [[ -z ${DEVELOPER_DIR:-} ]]; then
  DEVELOPER_DIR=$(xcode-select -p 2>/dev/null || true)
  [[ -z $DEVELOPER_DIR || $DEVELOPER_DIR == *CommandLineTools* ]] \
    && DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
export DEVELOPER_DIR
[[ -x $DEVELOPER_DIR/usr/bin/xcodebuild ]] \
  || fail "Xcode not found at $DEVELOPER_DIR; install it or set DEVELOPER_DIR."

release_dir=$root/build/release
dist_dir=$root/build/dist
work=$root/build/intermediates
archive=$work/Diskeed.xcarchive
export_dir=$work/export
packages=$root/build/packages
xcodebuild=(xcodebuild -project Diskeed.xcodeproj -scheme Diskeed -configuration Release
  -clonedSourcePackagesDirPath "$packages")
# Updates are downloaded from the GitHub release of their version (see scripts/publish.sh).
repo_url=https://github.com/gicek/diskeed
key_account=${SPARKLE_KEY_ACCOUNT:-ed25519}
dmg_art=$root/design/dmg
dmgbuild=(uvx --quiet --from dmgbuild==1.6.7 --with ds_store==1.3.3 --with mac_alias==2.2.3 dmgbuild)

# --- Preflight: everything that can fail is checked before the slow build. ---

step "Checking prerequisites"
need xcodegen "brew install xcodegen"
xcodegen generate --quiet
settings=$("${xcodebuild[@]}" -showBuildSettings 2>/dev/null)
setting() { awk -v key="$1" '$1 == key { print $3; exit }' <<< "$settings"; }
version=$(setting MARKETING_VERSION)
build=$(setting CURRENT_PROJECT_VERSION)
team=$(setting DEVELOPMENT_TEAM)
profile=${NOTARY_PROFILE:-$(setting NOTARY_PROFILE)}
profile=${profile:-Diskeed}
[[ -n $version && -n $build ]] || fail "Could not read the version from the build settings."
[[ -n $team ]] || fail "Developer ID signing is not configured; see Config/Diskeed.local.xcconfig.example."

# Release notes in every language: present, edited (no TODO line from the template) and not empty.
notes=$root/docs/release-notes/$version/en.md
missing_notes=$(scripts/localize_appcast.py --missing "$version")
if $notarize && [[ -n $missing_notes ]]; then
  echo "warning: Release notes for $version are missing, empty or unedited in: $missing_notes" \
    "(docs/release-notes/$version; make bump creates them). The appcast leaves them out." >&2
fi
english_notes=true
[[ " $missing_notes " == *" en "* ]] && english_notes=false
identities=$(security find-identity -v -p codesigning)
[[ $identities == *"Developer ID Application: "*"($team)"* ]] \
  || fail "No Developer ID Application certificate for team $team in the keychain."
if $notarize; then
  need uvx "brew install uv"
  for f in background.png background@2x.png volume.icns; do
    [[ -f $dmg_art/$f ]] || fail "design/dmg/$f is missing; run make dmg-art."
  done
  "${dmgbuild[@]}" --help >/dev/null || fail "dmgbuild could not be installed through uv."
  xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1 \
    || fail "notarytool profile \"$profile\" is missing or invalid:
  xcrun notarytool store-credentials $profile --apple-id <apple-id> --team-id $team"
fi

# The source state, recorded before building so BUILD_INFO describes what was built.
commit=$(git rev-parse HEAD 2>/dev/null || echo none)
dirty=$([[ -n $(git status --porcelain 2>/dev/null) ]] && echo yes || echo no)
xcode=$(xcodebuild -version | paste -sd ' ' -)
built_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)

# write_info <dir> <notarized> <files...>: BUILD_INFO and SHA256SUMS for one output folder.
write_info() {
  local dir=$1 notarized=$2; shift 2
  cat > "$dir/BUILD_INFO" <<INFO
PRODUCT=Diskeed
VERSION=$version
BUILD=$build
COMMIT=$commit
DIRTY=$dirty
BUILT_AT=$built_at
XCODE=$xcode
ARCHS=$(lipo -archs "$app/Contents/MacOS/Diskeed")
SIGNED_BY=$identity
NOTARIZED=$notarized
INFO
  (cd "$dir" && shasum -a 256 "$@" > SHA256SUMS)
}

# Every copy of the app gets registered with Launch Services, and the diskeed:// scheme and the Finder
# extension follow whichever copy macOS picks. Old copies are unregistered before they are deleted, and
# the intermediates when the script exits.
"$root/scripts/unregister_apps.sh" "$work" "$release_dir" "$dist_dir"
rm -rf "$work" "$release_dir"
mkdir -p "$work" "$release_dir"
trap '"$root/scripts/unregister_apps.sh" "$work"' EXIT

# --- Release: Developer ID–signed app and zip in build/release ---

step "Archiving Diskeed $version ($build)"
"${xcodebuild[@]}" archive -destination "generic/platform=macOS" -archivePath "$archive" \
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
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$export_dir" \
  -exportOptionsPlist "$work/ExportOptions.plist" -quiet
app=$release_dir/Diskeed.app
mv "$export_dir/Diskeed.app" "$app"

step "Checking the signatures"
# Output is captured before matching: with pipefail, `codesign | grep -q` can fail on SIGPIPE.
codesign --verify --deep --strict "$app"
framework=$app/Contents/Frameworks/Sparkle.framework
sparkle=$framework/Versions/B
# Every executable, including Sparkle's helpers, needs the hardened runtime for notarization; the
# framework itself is a library and is only checked for its team and timestamp.
nested=("$app" "$app/Contents/PlugIns/DiskeedFinderExtension.appex" "$app/Contents/MacOS/diskeed-cli"
  "$sparkle/Autoupdate" "$sparkle/Updater.app"
  "$sparkle/XPCServices/Downloader.xpc" "$sparkle/XPCServices/Installer.xpc" "$framework")
for bundle in $nested; do
  [[ -e $bundle ]] || fail "${bundle#$app/} is missing from the app."
  details=$(codesign -dvv "$bundle" 2>&1)
  [[ $bundle == "$framework" || $details == *"flags="*"runtime"* ]] \
    || fail "${bundle:t}: hardened runtime is missing."
  [[ $details == *$'\nTimestamp='* ]] || fail "${bundle:t}: secure timestamp is missing."
  [[ $'\n'$details$'\n' == *$'\nTeamIdentifier='"$team"$'\n'* ]] || fail "${bundle:t} is not signed by team $team."
  entitlements=$(codesign -d --entitlements - --xml "$bundle" 2>/dev/null)
  [[ $entitlements != *get-task-allow* ]] || fail "${bundle:t}: the get-task-allow entitlement must not ship."
done
# Diskeed is built for Apple silicon only.
for binary in "$app/Contents/MacOS/Diskeed" "$app/Contents/MacOS/diskeed-cli" \
  "$app/Contents/PlugIns/DiskeedFinderExtension.appex/Contents/MacOS/DiskeedFinderExtension"; do
  [[ $(lipo -archs "$binary") == arm64 ]] || fail "${binary:t} is not built for arm64 only."
done
details=$(codesign -dvv "$app" 2>&1)
identity=$(sed -n '/^Authority=/{s///p;q;}' <<< "$details")

step "Checking the update signing key"
# An app whose SUPublicEDKey doesn't match the signing key would reject every later update.
sparkle_bin=$packages/artifacts/sparkle/Sparkle/bin
public_key=$("$sparkle_bin/generate_keys" --account "$key_account" -p 2>/dev/null) \
  || fail "No EdDSA key under the keychain account \"$key_account\"; see Sparkle's generate_keys."
[[ $(/usr/libexec/PlistBuddy -c "Print :SUPublicEDKey" "$app/Contents/Info.plist") == "$public_key" ]] \
  || fail "SUPublicEDKey doesn't match the key in the keychain (account \"$key_account\")."

# Named as unnotarized, so it is never mistaken for the zip in build/dist.
ditto -c -k --keepParent "$app" "$release_dir/Diskeed-$version-unnotarized.zip"
write_info "$release_dir" no "Diskeed-$version-unnotarized.zip"

if ! $notarize; then
  step "Diskeed $version ($build): signed, not notarized"
  echo "    $release_dir"
  sed 's/^/    /' "$release_dir/SHA256SUMS"
  exit 0
fi

# --- Dist: notarized DMG and zip, and the appcast, in build/dist ---

rm -rf "$dist_dir"
mkdir -p "$dist_dir"
dmg=$dist_dir/Diskeed-$version.dmg
zip=$dist_dir/Diskeed-$version.zip

step "Packaging the DMG"
# dmgbuild still calls hdiutil verbs that print deprecation warnings; drop only those.
"${dmgbuild[@]}" -s scripts/dmg_settings.py -D app="$app" -D art="$dmg_art" Diskeed "$dmg" \
  >/dev/null 2> >(grep -v 'is deprecated' >&2)
codesign --sign "$identity" --timestamp "$dmg"
codesign --verify --strict "$dmg"
hdiutil verify -quiet "$dmg"
# The app as users will copy it: the DMG layout must not add Finder info or other detritus to the bundle.
mnt=$work/dmg-mount
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mnt" "$dmg"
dmg_app_ok=true
codesign --verify --deep --strict "$mnt/Diskeed.app" || dmg_app_ok=false
hdiutil detach -quiet "$mnt"
$dmg_app_ok || fail "The app inside the DMG fails strict signature verification."

# One submission covers both: notarizing the DMG also records the app inside it, so a copy of the same
# app can be stapled too and zipped for Sparkle. build/release keeps the unstapled app.
step "Notarizing (profile: $profile; this usually takes a few minutes)"
result=$(xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait --output-format json)
submission=$(plutil -extract id raw - <<< "$result")
notary_status=$(plutil -extract status raw - <<< "$result")
if [[ $notary_status != Accepted ]]; then
  xcrun notarytool log "$submission" --keychain-profile "$profile" >&2 || true
  fail "Notarization finished with status \"$notary_status\" (submission $submission)."
fi
stapled=$work/stapled/Diskeed.app
ditto "$app" "$stapled"
xcrun stapler staple -q "$dmg"
xcrun stapler staple -q "$stapled"
spctl -a -t open --context context:primary-signature "$dmg"
spctl -a -t exec "$stapled"
ditto -c -k --keepParent "$stapled" "$zip"
rm -r "${stapled:h}"

step "Signing the update and writing the appcast"
# The appcast lists only this version; its download URL is the GitHub release that publish.sh creates.
# Only the English notes go to generate_appcast, which embeds the .md file named like the archive (it
# would turn Diskeed-<version>.<lang>.md files into links to separately hosted notes); the translations
# are added afterwards.
feed=$work/appcast
mkdir -p "$feed"
cp "$zip" "$feed/"
$english_notes && cp "$notes" "$feed/${zip:t:r}.md"
"$sparkle_bin/generate_appcast" --account "$key_account" --maximum-deltas 0 --embed-release-notes \
  --download-url-prefix "$repo_url/releases/download/v$version/" \
  --full-release-notes-url "$repo_url/releases" --link "$repo_url" \
  -o "$dist_dir/appcast.xml" "$feed"
grep -q 'sparkle:edSignature=' "$dist_dir/appcast.xml" || fail "The appcast is not EdDSA-signed."
$english_notes && scripts/localize_appcast.py "$dist_dir/appcast.xml" "$version"
write_info "$dist_dir" "yes (submission $submission)" "${dmg:t}" "${zip:t}" appcast.xml

step "Diskeed $version ($build): signed and notarized"
echo "    $dist_dir"
sed 's/^/    /' "$dist_dir/SHA256SUMS"
