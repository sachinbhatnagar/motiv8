#!/usr/bin/env bash
# Builds a Motiv8 release: universal archive, Developer ID signing,
# notarization + stapling, Sparkle-signed zip, DMG, appcast entry and a
# GitHub release.
#
#   scripts/release.sh 0.2.0            full signed + notarized release
#   scripts/release.sh 0.2.0 --adhoc    local test DMG (ad-hoc signed, no upload)
#
# One-time setup (owner):
#   - "Developer ID Application" certificate in the login keychain
#   - export MOTIV8_TEAM_ID=XXXXXXXXXX
#   - xcrun notarytool store-credentials motiv8-notary   (Apple ID + app-specific password)
#   - Sparkle key in the keychain under account "motiv8" (generate_keys --account motiv8)
set -euo pipefail

VERSION="${1:?usage: release.sh <version> [--adhoc]}"
MODE="${2:-release}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/release/$VERSION"
DD="$ROOT/build/DerivedData"
BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD)"
APP="Motiv8.app"
export PATH="$HOME/.cargo/bin:$PATH"

step() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version must look like 1.2.3"
if [[ "$MODE" != "--adhoc" ]]; then
  security find-identity -v -p codesigning | grep -q "Developer ID Application" \
    || die "no Developer ID Application certificate in the keychain"
  : "${MOTIV8_TEAM_ID:?set MOTIV8_TEAM_ID to your Apple team ID}"
  [[ -z "$(git -C "$ROOT" status --porcelain -- crates apps scripts)" ]] || die "commit your changes first"
fi

mkdir -p "$OUT"
cd "$ROOT/apps/Motiv8"
xcodegen generate -q

step "Archive $VERSION ($BUILD_NUMBER), universal"
# Never let an old archive stand in for a failed one.
rm -rf "$OUT/Motiv8.xcarchive" "$OUT/export"
SIGN_ARGS=(CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual)
if [[ "$MODE" != "--adhoc" ]]; then
  SIGN_ARGS=(CODE_SIGN_IDENTITY="Developer ID Application" CODE_SIGN_STYLE=Manual
             DEVELOPMENT_TEAM="$MOTIV8_TEAM_ID" OTHER_CODE_SIGN_FLAGS=--timestamp)
fi
xcodebuild -project Motiv8.xcodeproj -scheme Motiv8 -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$DD" \
  -archivePath "$OUT/Motiv8.xcarchive" \
  MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  "${SIGN_ARGS[@]}" archive | grep -E "error:|ARCHIVE (SUCCEEDED|FAILED)" || true
[[ -d "$OUT/Motiv8.xcarchive" ]] || die "archive failed"

step "Export"
if [[ "$MODE" == "--adhoc" ]]; then
  rm -rf "$OUT/export" && mkdir -p "$OUT/export"
  cp -R "$OUT/Motiv8.xcarchive/Products/Applications/$APP" "$OUT/export/"
else
  cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>signingStyle</key><string>manual</string>
  <key>teamID</key><string>$MOTIV8_TEAM_ID</string>
  <key>signingCertificate</key><string>Developer ID Application</string>
</dict></plist>
PLIST
  xcodebuild -exportArchive -archivePath "$OUT/Motiv8.xcarchive" -exportPath "$OUT/export" \
    -exportOptionsPlist "$OUT/ExportOptions.plist" | grep -E "error:|EXPORT (SUCCEEDED|FAILED)" || true
fi
[[ -d "$OUT/export/$APP" ]] || die "export failed"

step "Verify"
EXE="$OUT/export/$APP/Contents/MacOS/Motiv8"
lipo -info "$EXE"
lipo -info "$EXE" | grep -q "x86_64 arm64\|arm64 x86_64" || die "binary is not universal"
[[ "$(defaults read "$OUT/export/$APP/Contents/Info.plist" CFBundleShortVersionString)" == "$VERSION" ]] \
  || die "version mismatch in Info.plist"
codesign --verify --deep --strict "$OUT/export/$APP"

step "DMG"
STAGE="$OUT/dmg"
rm -rf "$STAGE" && mkdir -p "$STAGE"
cp -R "$OUT/export/$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
DMG="$OUT/Motiv8-$VERSION.dmg"
hdiutil create -volname "Motiv8 $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

if [[ "$MODE" == "--adhoc" ]]; then
  step "Done (ad-hoc, not notarized): $DMG"
  exit 0
fi

step "Notarize and staple"
xcrun notarytool submit "$DMG" --keychain-profile motiv8-notary --wait
xcrun stapler staple "$DMG"
xcrun stapler staple "$OUT/export/$APP"
spctl -a -vvv "$OUT/export/$APP" 2>&1 | grep -q "Notarized Developer ID" || die "Gatekeeper did not accept the app"

step "Sparkle update archive"
ZIP="$OUT/Motiv8-$VERSION.zip"
ditto -c -k --keepParent "$OUT/export/$APP" "$ZIP"
SIGN_UPDATE="$(find "$DD/SourcePackages/artifacts" -name sign_update -type f | head -1)"
SIG="$("$SIGN_UPDATE" --account motiv8 "$ZIP")"   # sparkle:edSignature="..." length="..."

step "Appcast"
URL="https://github.com/sachinbhatnagar/motiv8/releases/download/v$VERSION/Motiv8-$VERSION.zip"
ITEM="    <item>
      <title>Version $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD_NUMBER</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <enclosure url=\"$URL\" $SIG type=\"application/octet-stream\"/>
    </item>"
APPCAST="$ROOT/docs/appcast.xml"
python3 - "$APPCAST" "$ITEM" <<'PY'
import sys
path, item = sys.argv[1], sys.argv[2]
s = open(path).read()
marker = "<!-- items -->"
assert marker in s, "appcast marker missing"
open(path, "w").write(s.replace(marker, marker + "\n" + item, 1))
PY

step "Commit appcast and publish GitHub release"
git -C "$ROOT" add docs/appcast.xml
git -C "$ROOT" commit -m "release: $VERSION"
git -C "$ROOT" tag "v$VERSION"
git -C "$ROOT" push origin HEAD "v$VERSION"
gh release create "v$VERSION" "$DMG" "$ZIP" --repo sachinbhatnagar/motiv8 \
  --title "Motiv8 $VERSION" --notes-file "$ROOT/docs/release-notes/$VERSION.md"

step "Released $VERSION"
