#!/bin/bash
#
# Verify an unsigned universal Release build of USB-C Speed before signing it.
# Usage: verify-build.sh <path-to-app>

set -euo pipefail

APP="${1:?usage: verify-build.sh <path-to-app>}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

fail() {
  echo "verify-build: $*" >&2
  exit 1
}

[ -d "$APP" ] || fail "app bundle not found: $APP"
APP="$(cd "$APP" && pwd)"

read -r EXPECTED_VERSION EXPECTED_BUILD <<< "$(python3 "$ROOT/.github/scripts/project-version.py")"

PLIST="$APP/Contents/Info.plist"
[ -f "$PLIST" ] || fail "missing Info.plist"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$PLIST")
[ "$VERSION" = "$EXPECTED_VERSION" ] || fail "CFBundleShortVersionString is '$VERSION', expected '$EXPECTED_VERSION'"
[ "$BUILD" = "$EXPECTED_BUILD" ] || fail "CFBundleVersion is '$BUILD', expected '$EXPECTED_BUILD'"
[ "$BUNDLE_ID" = "com.parussoft.USB-C-Speed" ] || fail "CFBundleIdentifier is '$BUNDLE_ID'"

for required in \
  "Contents/MacOS/USB-C Speed" \
  "Contents/Resources/smartmontools/smartctl" \
  "Contents/Resources/smartmontools/COPYING" \
  "Contents/Frameworks/Sparkle.framework/Versions/B/Sparkle" \
  "Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate" \
  "Contents/Frameworks/Sparkle.framework/Versions/B/Updater.app/Contents/MacOS/Updater"; do
  [ -f "$APP/$required" ] || fail "missing $required"
done

VENDOR_VERSION=$(tr -d '[:space:]' < "$ROOT/vendor/smartmontools/VERSION")
[ -n "$VENDOR_VERSION" ] || fail "vendor/smartmontools/VERSION is empty"
SMARTCTL_LINE=$("$APP/Contents/Resources/smartmontools/smartctl" --version 2>/dev/null | head -1)
case "$SMARTCTL_LINE" in
  "smartctl $VENDOR_VERSION "*) ;;
  *) fail "bundled smartctl reports '$SMARTCTL_LINE', expected smartctl $VENDOR_VERSION" ;;
esac

MACHO_COUNT=0
while IFS= read -r -d '' file; do
  case "$(file -b "$file")" in
    Mach-O*) ;;
    *) continue ;;
  esac
  rel="${file#$APP/}"
  MACHO_COUNT=$((MACHO_COUNT + 1))

  ARCHS="$(lipo -archs "$file")" || fail "lipo failed for $rel"
  case " $ARCHS " in
    *" arm64 "*) ;;
    *) fail "$rel is missing arm64 (architectures: $ARCHS)" ;;
  esac
  case " $ARCHS " in
    *" x86_64 "*) ;;
    *) fail "$rel is missing x86_64 (architectures: $ARCHS)" ;;
  esac

  DEPS=$(otool -L "$file" | awk '/^\t/ {print $1}' | sort -u)
  UNEXPECTED=$(printf '%s\n' "$DEPS" | grep -v -E '^(/System/Library/|/usr/lib/|@rpath/Sparkle\.framework/)' || true)
  [ -z "$UNEXPECTED" ] || fail "$rel links unexpected libraries: $UNEXPECTED"
  echo "Universal [$ARCHS]: $rel"
done < <(find "$APP" -type f -print0)

[ "$MACHO_COUNT" -ge 7 ] || fail "expected at least 7 Mach-O files, found $MACHO_COUNT"
echo "verify-build: OK - USB-C Speed $VERSION (build $BUILD), $MACHO_COUNT universal Mach-O files, bundled smartctl $VENDOR_VERSION"
