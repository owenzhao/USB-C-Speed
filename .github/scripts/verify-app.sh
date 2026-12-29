#!/bin/bash
#
# Verify that every executable inside the app bundle carries our Developer ID
# signature with the hardened runtime and a secure timestamp, and that the
# bundle is a complete universal build. Usage: verify-app.sh <path-to-app>

set -euo pipefail

APP="${1:?usage: verify-app.sh <path-to-app>}"
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
AUTHORITY="Developer ID Application: Zhao Xin (96NM39SGJ5)"
TEAM_ID="96NM39SGJ5"

fail() {
  echo "verify-app: $*" >&2
  exit 1
}

[ -d "$APP" ] || fail "app bundle not found: $APP"
APP="$(cd "$APP" && pwd)"

bash "$ROOT/.github/scripts/verify-build.sh" "$APP"

check_signature() {
  local label="$1" info="$2"
  printf '%s\n' "$info" | grep -Fxq "Authority=$AUTHORITY" || fail "$label is not signed by $AUTHORITY"
  printf '%s\n' "$info" | grep -Fxq "TeamIdentifier=$TEAM_ID" || fail "$label has an unexpected or missing TeamIdentifier"
  printf '%s\n' "$info" | grep -q '^Timestamp=' || fail "$label has no secure timestamp"
  printf '%s\n' "$info" | grep -q 'flags=.*(runtime)' || fail "$label is not signed with the hardened runtime"
  if printf '%s\n' "$info" | grep -q '^Signature=adhoc'; then fail "$label is ad-hoc signed"; fi
}

check_entitlements() {
  local label="$1" entitlements="$2"
  if printf '%s' "$entitlements" | grep -q '<key>get-task-allow</key>'; then fail "$label has the get-task-allow entitlement"; fi
  if printf '%s' "$entitlements" | grep -q '<key>com.apple.application-identifier</key>'; then fail "$label has the com.apple.application-identifier entitlement"; fi
}

COUNT=0
while IFS= read -r -d '' file; do
  case "$(file -b "$file")" in
    Mach-O*) ;;
    *) continue ;;
  esac
  COUNT=$((COUNT + 1))
  rel="${file#$APP/}"
  codesign --verify --strict "$file" 2>/dev/null || fail "signature verification failed: $rel"
  INFO=$(codesign -dvvv "$file" 2>&1)
  check_signature "$rel" "$INFO"
  ENTITLEMENTS=$(codesign -d --entitlements :- "$file" 2>/dev/null || true)
  check_entitlements "$rel" "$ENTITLEMENTS"
  echo "Mach-O signed: $rel"
done < <(find "$APP" -type f -print0)
[ "$COUNT" -ge 7 ] || fail "expected at least 7 signed Mach-O files, found $COUNT"

INFO=$(codesign -dvvv "$APP" 2>&1)
check_signature "main app bundle" "$INFO"
if ! printf '%s\n' "$INFO" | grep -Fxq 'Identifier=com.parussoft.USB-C-Speed'; then
  fail "main bundle identifier is not com.parussoft.USB-C-Speed"
fi
APP_ENTITLEMENTS=$(codesign -d --entitlements :- "$APP" 2>/dev/null || true)
check_entitlements "main app" "$APP_ENTITLEMENTS"
if printf '%s' "$APP_ENTITLEMENTS" | grep -q '<key>'; then
  fail "main app has unexpected entitlements"
fi

B="Contents/Frameworks/Sparkle.framework/Versions/B"
BUNDLES=("$APP/$B" "$APP/$B/Updater.app")
for xpc in "$APP/$B"/XPCServices/*.xpc; do
  [ -d "$xpc" ] || fail "no XPC services found in $B/XPCServices"
  BUNDLES+=("$xpc")
done
for bundle in "${BUNDLES[@]}"; do
  rel="${bundle#$APP/}"
  codesign --verify --strict "$bundle" 2>/dev/null || fail "bundle signature verification failed: $rel"
  INFO=$(codesign -dvvv "$bundle" 2>&1)
  check_signature "$rel" "$INFO"
  ENTITLEMENTS=$(codesign -d --entitlements :- "$bundle" 2>/dev/null || true)
  check_entitlements "$rel" "$ENTITLEMENTS"
  echo "Bundle signed: $rel"
done

codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | tail -2
echo "verify-app: OK - $COUNT Mach-O files and ${#BUNDLES[@]} nested bundles carry the Developer ID hardened-runtime signature"
