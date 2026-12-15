#!/usr/bin/env bash
#
# build-local.sh — Build AgentsUsageBar for LOCAL use (no Apple cert).
#
# Produces an ad-hoc-signed Release .app and installs it where you choose.
# No Developer ID, no notarization, no Gatekeeper prompt (quarantine stripped).
#
# Why ad-hoc WITHOUT hardened runtime (`--options runtime`):
#   Hardened runtime enables library validation, which requires every loaded
#   framework to share the main binary's Team ID. Ad-hoc signatures ("-") carry
#   no Team ID, so the bundled Sparkle.framework gets rejected at launch with
#   "different Team IDs" and the app dies in dyld. Dropping the runtime flag
#   disables library validation and the ad-hoc Sparkle helpers load fine.
#   (The CI release workflow's unsigned lane signs the same way; only its SIGNED
#   lane uses `--options runtime`, where a Developer ID cert satisfies library
#   validation.)
#
# Usage:  ./scripts/build-local.sh [--dest <dir>]
#
#   Asks where to install: /Applications (default), ~/Applications, or a path.
#   --dest <dir> skips the question; without a terminal, --dest is required.
#
set -euo pipefail

ORIG_PWD="$PWD"
cd "$(dirname "$0")/.."

SCHEME="AgentsUsageBar"
PROJECT="AgentsUsageBar.xcodeproj"
DD="build/dd"
APP="$DD/Build/Products/Release/$SCHEME.app"

usage() { echo "usage: $0 [--dest <dir>]"; }

DEST_DIR=""
DEST_GIVEN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dest) [ $# -ge 2 ] || { usage >&2; exit 2; }; DEST_DIR="$2"; DEST_GIVEN=1; shift 2 ;;
    --dest=*) DEST_DIR="${1#--dest=}"; DEST_GIVEN=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

# Ask before the build, so an unattended build is never left waiting for an answer.
if [ "$DEST_GIVEN" -eq 0 ]; then
  if [ ! -t 0 ]; then
    echo "No terminal to ask where to install. Pass --dest /Applications or --dest ~/Applications." >&2
    exit 2
  fi
  echo "Install $SCHEME.app to:"
  echo "  1) /Applications (default)"
  echo "  2) $HOME/Applications"
  echo "  3) another directory"
  read -r -p "Choice [1]: " choice || { echo; echo "No answer." >&2; exit 2; }
  case "${choice:-1}" in
    1) DEST_DIR="/Applications" ;;
    2) DEST_DIR="$HOME/Applications" ;;
    3) read -r -p "Directory: " DEST_DIR || { echo; echo "No answer." >&2; exit 2; } ;;
    *) echo "Unknown choice: $choice" >&2; exit 2 ;;
  esac
fi
[ -n "$DEST_DIR" ] || { echo "Empty destination." >&2; exit 2; }
# Expand only ~ and ~/…; a relative path is relative to where the script was run.
# shellcheck disable=SC2088 # matching a literal ~ on purpose
case "$DEST_DIR" in
  "~"|"~/"*) DEST_DIR="$HOME${DEST_DIR#\~}" ;;
esac
case "$DEST_DIR" in
  /*) ;;
  *) DEST_DIR="$ORIG_PWD/$DEST_DIR" ;;
esac
DEST_DIR="${DEST_DIR%/}"
DEST="${DEST_DIR:-}/$SCHEME.app"
# Fail before a minutes-long build, not after it.
if ! mkdir -p "${DEST_DIR:-/}" 2>/dev/null || [ ! -w "${DEST_DIR:-/}" ]; then
  echo "Cannot write to ${DEST_DIR:-/}." >&2
  exit 2
fi

echo "==> Building $SCHEME (Release, no signing)…"
rm -rf "$DD"
xcodebuild build \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -derivedDataPath "$DD" \
  -destination 'generic/platform=macOS' \
  CODE_SIGNING_ALLOWED=NO \
  CLANG_COVERAGE_MAPPING=NO \
  ENABLE_CODE_COVERAGE=NO

test -d "$APP"
bash scripts/check-no-coverage.sh "$APP/Contents/MacOS/$SCHEME"

echo "==> Ad-hoc signing (nested helpers first, no hardened runtime)…"
# `find ... -depth` yields children before parents so each nested XPC/app/
# framework is sealed before the outer bundle signs over it.
while IFS= read -r item; do
  codesign --force --sign - "$item"
done < <(find "$APP/Contents" \
           \( -name '*.xpc' -o -name '*.app' -o -name '*.framework' \) \
           -depth)
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"

echo "==> Installing to ${DEST}…"
mkdir -p "$(dirname "$DEST")"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
  "$DEST/Contents/Info.plist" 2>/dev/null || echo '?')"

echo "==> Done. Installed $SCHEME $VERSION → $DEST"
# Two copies share one bundle id; Launch Services may open the other one.
for other in "/Applications/$SCHEME.app" "$HOME/Applications/$SCHEME.app"; do
  if [ "$other" != "$DEST" ] && [ -d "$other" ]; then
    echo "    Note: another copy is still at $other"
  fi
done
echo "    Launch:  open \"$DEST\""
echo "    (menu bar app — icon appears top-right, no Dock icon / window)"
