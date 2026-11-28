#!/usr/bin/env bash
# Builds the Motiv8Mic AudioServerPlugIn as a universal (arm64 + x86_64)
# bundle at build/driver/Motiv8Mic.driver.
#
#   scripts/build-driver.sh          build (and sign) the bundle
#   scripts/build-driver.sh --test   build, then run ring unit tests and a
#                                    host-side load check against the bundle
#
# DRIVER_SIGN_IDENTITY: codesign identity. Default "-" signs ad hoc; any other
# value signs with that identity and a secure timestamp.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/apps/Motiv8/Driver"
OUT="$ROOT/build/driver"
BUNDLE="$OUT/Motiv8Mic.driver"
IDENTITY="${DRIVER_SIGN_IDENTITY:--}"

RUN_TESTS=0
for arg in "$@"; do
  case "$arg" in
    --test) RUN_TESTS=1 ;;
    *) echo "unknown argument: $arg" >&2; exit 2 ;;
  esac
done

CFLAGS="-std=c11 -Wall -Wextra -Werror -O2 -mmacosx-version-min=26.0"
ARCHS="-arch arm64 -arch x86_64"

rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS"
cp "$SRC/Info.plist" "$BUNDLE/Contents/Info.plist"
plutil -lint "$BUNDLE/Contents/Info.plist" >/dev/null

# shellcheck disable=SC2086
xcrun clang $CFLAGS $ARCHS -bundle -fvisibility=hidden \
  -framework CoreAudio -framework CoreFoundation \
  -o "$BUNDLE/Contents/MacOS/Motiv8Mic" "$SRC/Motiv8Mic.c"

if [ "$IDENTITY" = "-" ]; then
  codesign --force --sign - "$BUNDLE"
else
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$BUNDLE"
fi
codesign --verify --strict "$BUNDLE"

echo "built $BUNDLE"
lipo -info "$BUNDLE/Contents/MacOS/Motiv8Mic"

if [ "$RUN_TESTS" -eq 1 ]; then
  TEST_DIR="$OUT/tests"
  mkdir -p "$TEST_DIR"
  # Ring tests run for the host architecture only; LoadCheck is built for the
  # host and loads the matching slice of the universal bundle.
  # shellcheck disable=SC2086
  xcrun clang $CFLAGS -o "$TEST_DIR/RingTests" "$SRC/RingTests.c"
  "$TEST_DIR/RingTests"
  # shellcheck disable=SC2086
  xcrun clang $CFLAGS -framework CoreAudio -framework CoreFoundation \
    -o "$TEST_DIR/LoadCheck" "$SRC/LoadCheck.c"
  "$TEST_DIR/LoadCheck" "$BUNDLE/Contents/MacOS/Motiv8Mic"
  if [ "$(uname -m)" = "arm64" ] && arch -x86_64 /usr/bin/true 2>/dev/null; then
    # shellcheck disable=SC2086
    xcrun clang $CFLAGS -arch x86_64 -o "$TEST_DIR/RingTests_x86_64" "$SRC/RingTests.c"
    arch -x86_64 "$TEST_DIR/RingTests_x86_64"
    # shellcheck disable=SC2086
    xcrun clang $CFLAGS -arch x86_64 -framework CoreAudio -framework CoreFoundation \
      -o "$TEST_DIR/LoadCheck_x86_64" "$SRC/LoadCheck.c"
    arch -x86_64 "$TEST_DIR/LoadCheck_x86_64" "$BUNDLE/Contents/MacOS/Motiv8Mic"
  fi
  echo "driver tests passed"
fi
