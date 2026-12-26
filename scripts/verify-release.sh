#!/bin/bash
# Checks that a released version of Bridge has reached every place people get it from. Changes nothing.
#
#   ./scripts/verify-release.sh [version]    the version in build.sh by default
#
# Exits 1 while something is missing. The worker and Vercel can lag by some minutes after a release.
set -uo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-$(sed -n 's/^VERSION="\(.*\)"$/\1/p' build.sh)}"
REPO="${UPDATE_REPO:-OLIKAB/bridge}"
TAP="${HOMEBREW_TAP:-OLIKAB/homebrew-tap}"
FAILED=0

check() { # name, expected, found
    if [[ "$2" == "$3" ]]; then
        echo "ok       $1: $3"
    else
        echo "MISSING  $1: ${3:-nothing}, expected $2"
        FAILED=1
    fi
}

ASSETS=$(gh release view "bridge-v$VERSION" --repo "$REPO" --json assets -q '[.assets[].name] | sort | join(" ")' 2>/dev/null)
check "GitHub release files" "Bridge-$VERSION.dmg Bridge-$VERSION.zip" "$ASSETS"

# What running copies compare themselves with.
check "Newest release" "bridge-v$VERSION" "$(gh api "repos/$REPO/releases/latest" -q .tag_name 2>/dev/null)"

# /latest and not /download, which counts every request as someone downloading Bridge.
check "Website download (cached up to 10 min)" "$VERSION" \
    "$(curl -fsS https://bridge-usage.olikab.workers.dev/latest 2>/dev/null | jq -r .version 2>/dev/null)"

# Fetched first: piped straight on, grep -q hangs up at the first match and curl's error counts as a miss.
PAGE=$(curl -fsSL https://bridge.olikab.com/changelog 2>/dev/null)
if grep -qF "$VERSION" <<< "$PAGE"; then FOUND="$VERSION"; else FOUND=""; fi
check "Changelog page" "$VERSION" "$FOUND"

CASK=$(gh api "repos/$TAP/contents/Casks/bridge.rb" -q .content 2>/dev/null | base64 -d 2>/dev/null)
check "Homebrew version" "$VERSION" "$(sed -n 's/^ *version "\(.*\)"$/\1/p' <<< "$CASK")"
if [[ -f "dist/Bridge-$VERSION.zip" ]]; then
    check "Homebrew checksum" "$(shasum -a 256 "dist/Bridge-$VERSION.zip" | cut -d' ' -f1)" \
        "$(sed -n 's/^ *sha256 "\(.*\)"$/\1/p' <<< "$CASK")"
fi

echo "On this Mac: $(defaults read /Applications/Bridge.app/Contents/Info CFBundleShortVersionString 2>/dev/null || echo "not installed")"
exit "$FAILED"
