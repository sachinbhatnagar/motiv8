#!/usr/bin/env bash
# Builds a Motiv8 release as one installer package: the app into /Applications
# and the Motiv8 Mic driver into /Library/Audio/Plug-Ins/HAL (macOS asks for the
# administrator password once, during installation). Then notarizes, signs the
# package for Sparkle, adds the appcast entry and publishes a GitHub release.
#
#   scripts/release.sh 0.2.0            full signed + notarized release
#   scripts/release.sh 0.2.0 --adhoc    local unsigned test package (no upload)
#   scripts/release.sh 0.2.0 --publish  publish the package built by a previous run
#
# One-time setup (owner):
#   - "Developer ID Application" and "Developer ID Installer" certificates in the login keychain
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
PKG="$OUT/Motiv8-$VERSION.pkg"
export PATH="$HOME/.cargo/bin:$PATH"
# Keep macOS "._" metadata files out of the installer payload.
export COPYFILE_DISABLE=1

step() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Commit the appcast entry, tag, push and create the GitHub release (public).
publish() {
  [[ -f "$PKG" ]] || die "no package at $PKG; run without --publish first"
  xcrun stapler validate "$PKG" >/dev/null || die "package is not notarized and stapled"
  grep -q "<sparkle:shortVersionString>$VERSION<" "$ROOT/docs/appcast.xml" || die "appcast has no $VERSION entry"
  step "Commit appcast and publish GitHub release"
  git -C "$ROOT" add docs/appcast.xml
  git -C "$ROOT" commit -m "release: $VERSION"
  git -C "$ROOT" tag "v$VERSION"
  git -C "$ROOT" push origin HEAD "v$VERSION"
  # Also attach a copy under a fixed name: the website links to
  # releases/latest/download/Motiv8.pkg, which then always means the newest version.
  cp "$PKG" "$OUT/Motiv8.pkg"
  gh release create "v$VERSION" "$PKG" "$OUT/Motiv8.pkg" --repo sachinbhatnagar/motiv8 \
    --title "Motiv8 $VERSION" --notes-file "$ROOT/docs/release-notes/$VERSION.md"
  step "Released $VERSION"
}

[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "version must look like 1.2.3"
if [[ "$MODE" == "--publish" ]]; then publish; exit 0; fi
if [[ "$MODE" != "--adhoc" ]]; then
  security find-identity -v -p codesigning | grep -q "Developer ID Application" \
    || die "no Developer ID Application certificate in the keychain"
  security find-identity -v | grep -q "Developer ID Installer" \
    || die "no Developer ID Installer certificate in the keychain"
  : "${MOTIV8_TEAM_ID:?set MOTIV8_TEAM_ID to your Apple team ID}"
  [[ -z "$(git -C "$ROOT" status --porcelain -- crates apps scripts)" ]] || die "commit your changes first"
fi

# Never let output from an earlier run stand in for a failed step.
rm -rf "$OUT"
mkdir -p "$OUT"

step "Rust core (release)"
# Xcode copies the XCFramework before its pre-build script runs, so build it first.
MOTIV8_PROFILE=release "$ROOT/scripts/build-core.sh" >/dev/null
cd "$ROOT/apps/Motiv8"
xcodegen generate -q

step "Archive $VERSION ($BUILD_NUMBER), universal"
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
  mkdir -p "$OUT/export"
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

step "Verify app"
EXE="$OUT/export/$APP/Contents/MacOS/Motiv8"
lipo -info "$EXE"
lipo -info "$EXE" | grep -q "x86_64 arm64\|arm64 x86_64" || die "binary is not universal"
[[ "$(defaults read "$OUT/export/$APP/Contents/Info.plist" CFBundleShortVersionString)" == "$VERSION" ]] \
  || die "version mismatch in Info.plist"
[[ -f "$OUT/export/$APP/Contents/Resources/DeepFilterNet3_onnx.tar.gz" ]] || die "noise model missing from the app"
codesign --verify --deep --strict "$OUT/export/$APP"

step "Motiv8 Mic driver"
if [[ "$MODE" == "--adhoc" ]]; then
  "$ROOT/scripts/build-driver.sh" >/dev/null
else
  DRIVER_SIGN_IDENTITY="Developer ID Application" "$ROOT/scripts/build-driver.sh" >/dev/null
fi
codesign --verify --strict "$ROOT/build/driver/Motiv8Mic.driver"

step "Installer package"
STAGE="$OUT/pkgroot"
mkdir -p "$STAGE/app/Applications" "$STAGE/driver/Library/Audio/Plug-Ins/HAL" "$STAGE/scripts" "$OUT/pkgs"
ditto --norsrc --noextattr --noqtn "$OUT/export/$APP" "$STAGE/app/Applications/$APP"
ditto --norsrc --noextattr --noqtn "$ROOT/build/driver/Motiv8Mic.driver" "$STAGE/driver/Library/Audio/Plug-Ins/HAL/Motiv8Mic.driver"
# Core Audio only loads drivers at start, so restart it once the driver is in place.
cat > "$STAGE/scripts/postinstall" <<'SH'
#!/bin/sh
# SIP blocks `launchctl kickstart` on coreaudiod; launchd restarts it after a kill.
killall coreaudiod 2>/dev/null
exit 0
SH
chmod +x "$STAGE/scripts/postinstall"
codesign --verify --deep --strict "$STAGE/app/Applications/$APP"
codesign --verify --strict "$STAGE/driver/Library/Audio/Plug-Ins/HAL/Motiv8Mic.driver"

# Always install to /Applications, never "relocate" onto another copy found elsewhere.
pkgbuild --analyze --root "$STAGE/app" "$OUT/app-components.plist" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "$OUT/app-components.plist"
pkgbuild --root "$STAGE/app" --component-plist "$OUT/app-components.plist" \
  --identifier io.github.sachinbhatnagar.motiv8 --version "$VERSION" \
  --install-location / "$OUT/pkgs/Motiv8App.pkg" >/dev/null
pkgbuild --root "$STAGE/driver" --scripts "$STAGE/scripts" \
  --identifier io.github.sachinbhatnagar.motiv8.mic --version "$VERSION" \
  --install-location / "$OUT/pkgs/Motiv8Mic.pkg" >/dev/null

productbuild --synthesize --package "$OUT/pkgs/Motiv8App.pkg" --package "$OUT/pkgs/Motiv8Mic.pkg" \
  "$OUT/distribution.xml" >/dev/null
python3 - "$OUT/distribution.xml" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
s = s.replace("<installer-gui-script minSpecVersion=\"1\">",
              "<installer-gui-script minSpecVersion=\"1\">\n    <title>Motiv8</title>\n"
              "    <allowed-os-versions><os-version min=\"26.0\"/></allowed-os-versions>", 1)
open(p, "w").write(s)
PY
INSTALLER_SIGN=()
[[ "$MODE" != "--adhoc" ]] && INSTALLER_SIGN=(--sign "Developer ID Installer" --timestamp)
productbuild --distribution "$OUT/distribution.xml" --package-path "$OUT/pkgs" \
  ${INSTALLER_SIGN[@]+"${INSTALLER_SIGN[@]}"} "$PKG" >/dev/null
rm -rf "$STAGE" "$OUT/pkgs"

if [[ "$MODE" == "--adhoc" ]]; then
  step "Done (unsigned, not notarized): $PKG ($(du -h "$PKG" | cut -f1))"
  exit 0
fi

step "Notarize and staple"
xcrun notarytool submit "$PKG" --keychain-profile motiv8-notary --wait
xcrun stapler staple "$PKG"
# Gatekeeper can lag a few seconds behind a fresh staple, so retry briefly.
for try in 1 2 3 4 5 6; do
  spctl -a -vvv -t install "$PKG" 2>&1 | grep -q "Notarized Developer ID" && break
  [[ $try == 6 ]] && die "Gatekeeper did not accept the package"
  sleep 10
done

step "Sparkle signature"
SIGN_UPDATE="$(find "$DD/SourcePackages/artifacts" -name sign_update -type f | head -1)"
SIG="$("$SIGN_UPDATE" --account motiv8 "$PKG")"   # sparkle:edSignature="..." length="..."

step "Appcast"
URL="https://github.com/sachinbhatnagar/motiv8/releases/download/v$VERSION/Motiv8-$VERSION.pkg"
ITEM="    <item>
      <title>Version $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD_NUMBER</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <enclosure url=\"$URL\" sparkle:installationType=\"package\" $SIG type=\"application/octet-stream\"/>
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

# Everything above is local and repeatable. Publishing is public and permanent,
# so it only happens with --publish (or a typed "yes" when run by hand).
ANSWER=""
[[ -t 0 ]] && read -r -p "Publish v$VERSION to GitHub now? Type yes: " ANSWER
if [[ "$ANSWER" == "yes" ]]; then
  publish
else
  step "Stopped before publishing. Package: $PKG"
  echo "docs/appcast.xml has the new entry (uncommitted). To publish: scripts/release.sh $VERSION --publish"
fi
