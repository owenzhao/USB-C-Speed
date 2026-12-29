#!/bin/bash
#
# Build the pinned smartctl from upstream source and install it into
# vendor/smartmontools for embedding in USB-C Speed.
#
# Requirements: macOS with Xcode Command Line Tools (clang, make, lipo, codesign).
# The source archive is kept in vendor/smartmontools so the app can be shipped
# together with the corresponding source required by GPLv2.
#
# To move to a newer smartmontools release, update VERSION and SHA256 below
# (and THIRD_PARTY_NOTICES.md), then run this script and review the binary diff.

set -euo pipefail

VERSION="${SMARTMONTOOLS_VERSION:-7.5}"
SHA256="${SMARTMONTOOLS_SHA256:-690b83ca331378da9ea0d9d61008c4b22dde391387b9bbad7f29387f2595f76e}"

if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+)+$ ]]; then
  echo "error: unexpected smartmontools version: $VERSION" >&2
  exit 1
fi
if [[ ! "$SHA256" =~ ^[0-9a-f]{64}$ ]]; then
  echo "error: SMARTMONTOOLS_SHA256 must be a lowercase SHA-256 hex digest" >&2
  exit 1
fi

for tool in curl shasum tar make install lipo codesign otool xcrun; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "error: required tool not found: $tool" >&2
    exit 1
  fi
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/vendor/smartmontools"
ARCHIVE="smartmontools-$VERSION.tar.gz"
RELEASE_TAG="RELEASE_${VERSION//./_}"
URL="https://github.com/smartmontools/smartmontools/releases/download/$RELEASE_TAG/$ARCHIVE"
CACHED="$VENDOR/$ARCHIVE"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/usb-c-speed-smartctl.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

if [[ -f "$CACHED" ]]; then
  echo "Using cached $ARCHIVE"
  cp "$CACHED" "$WORK/$ARCHIVE"
else
  echo "Downloading $URL"
  curl --fail --location --silent --show-error --retry 3 --output "$WORK/$ARCHIVE" "$URL"
fi

ACTUAL="$(shasum -a 256 "$WORK/$ARCHIVE" | awk '{print $1}')"
if [[ "$ACTUAL" != "$SHA256" ]]; then
  echo "error: SHA-256 mismatch for $ARCHIVE" >&2
  echo "  expected: $SHA256" >&2
  echo "  actual:   $ACTUAL" >&2
  exit 1
fi
echo "Verified SHA-256 of $ARCHIVE"

tar -xzf "$WORK/$ARCHIVE" -C "$WORK"
SOURCE="$WORK/smartmontools-$VERSION"
if [[ ! -x "$SOURCE/configure" ]]; then
  echo "error: expected source directory not found: $SOURCE" >&2
  exit 1
fi

# Universal binary, minimum macOS 11.0. The data directory (smartctl's built-in
# drive database) is compiled into the executable, and only system frameworks
# and libraries are linked; no Homebrew libraries are used.
ARCHS=(-arch arm64 -arch x86_64)
MIN="-mmacosx-version-min=11.0"
BUILD_FLAGS="${ARCHS[*]} $MIN"
BUILD="$WORK/build"
mkdir -p "$BUILD"

(
  cd "$BUILD"
  "$SOURCE/configure" \
    --disable-dependency-tracking \
    --with-initscriptdir=no \
    --with-smartdscriptdir=no \
    --with-smartdplugindir=no \
    --with-systemdsystemunitdir=no \
    --with-libcap-ng=no \
    --with-libsystemd=no \
    --with-selinux=no \
    --with-update-smart-drivedb=no \
    CFLAGS="$BUILD_FLAGS" \
    CXXFLAGS="$BUILD_FLAGS" \
    LDFLAGS="$BUILD_FLAGS"
  make -j"$(getconf _NPROCESSORS_ONLN)" smartctl
)

BIN="$BUILD/smartctl"
if [[ ! -x "$BIN" ]]; then
  echo "error: build did not produce smartctl" >&2
  exit 1
fi

# Smoke tests before publishing the binary into vendor/.
"$BIN" --version > "$WORK/version.txt"
if ! grep -q "^smartctl $VERSION " "$WORK/version.txt"; then
  echo "error: built binary does not report smartctl $VERSION" >&2
  cat "$WORK/version.txt" >&2
  exit 1
fi
ARCHES="$(lipo -archs "$BIN")"
for arch in arm64 x86_64; do
  if [[ " $ARCHES " != *" $arch "* ]]; then
    echo "error: built binary is missing $arch (found: $ARCHES)" >&2
    exit 1
  fi
done
otool -L "$BIN" > "$WORK/libraries.txt"
while IFS= read -r dependency; do
  case "$dependency" in
    /System/Library/*|/usr/lib/*) ;;
    *)
      echo "error: unexpected non-system dependency: $dependency" >&2
      exit 1
      ;;
  esac
done < <(awk '/^\t/ {print $1}' "$WORK/libraries.txt")

codesign --force --sign - "$BIN"
codesign --verify --strict "$BIN"

mkdir -p "$VENDOR"
install -m 0755 "$BIN" "$VENDOR/smartctl"
install -m 0644 "$SOURCE/COPYING" "$VENDOR/COPYING"
install -m 0644 "$WORK/$ARCHIVE" "$VENDOR/$ARCHIVE"
printf '%s\n' "$VERSION" > "$VENDOR/VERSION"
printf '%s\n' "$SHA256" > "$VENDOR/SOURCE_SHA256"

echo "Installed smartctl $VERSION into vendor/smartmontools"
echo "  architectures: $ARCHES"
echo "  source archive: vendor/smartmontools/$ARCHIVE"
