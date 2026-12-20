#!/bin/zsh
# Unregisters the apps in the given folders from Launch Services, including deleted ones.
# With several registered copies, diskeed:// URLs and the Finder extension could lead to an old one.
# Copies outside the folders stay registered.
#
#   scripts/unregister_apps.sh <folder>...
set -euo pipefail

lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
(( $# )) || exit 0

# Launch Services stores resolved paths (/private/var/... instead of /var/...).
prefixes=()
for dir in "$@"; do
  if [[ -e $dir ]]; then
    prefixes+=("${dir:A}/")
  else
    # A deleted folder cannot be resolved. /var and /tmp lead to /private.
    prefixes+=("${dir:a}/")
    [[ ${dir:a} == /(var|tmp)/* ]] && prefixes+=("/private${dir:a}/")
  fi
done

registered=$("$lsregister" -dump 2>/dev/null | sed -n 's/^path: *\(.*\.app\) (0x[0-9a-f]*)$/\1/p' | sort -u)
for app in ${(f)registered}; do
  for prefix in $prefixes; do
    if [[ $app == "$prefix"* ]]; then
      "$lsregister" -u "$app" 2>/dev/null || true
      break
    fi
  done
done
