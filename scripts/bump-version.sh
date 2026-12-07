#!/usr/bin/env bash
# Sets the app version and increments the build number in Config/Version.xcconfig.
# Usage: scripts/bump-version.sh 2.1.0
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
file="$root/Config/Version.xcconfig"
version="${1:-}"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Usage: $0 MAJOR.MINOR.PATCH" >&2
  exit 64
fi

build="$(awk -F ' = ' '/^CURRENT_PROJECT_VERSION/ { print $2 }' "$file")"
if [[ ! "$build" =~ ^[0-9]+$ ]]; then
  echo "Could not read CURRENT_PROJECT_VERSION from $file" >&2
  exit 1
fi
next=$((build + 1))

sed -i '' \
  -e "s/^MARKETING_VERSION = .*/MARKETING_VERSION = $version/" \
  -e "s/^CURRENT_PROJECT_VERSION = .*/CURRENT_PROJECT_VERSION = $next/" \
  "$file"

echo "Version $version, build $next."
echo "Next: add a [$version] section to CHANGELOG.md, commit, and after merging to main: git tag -a v$version"
