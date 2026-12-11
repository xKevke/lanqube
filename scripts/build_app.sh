#!/bin/bash
# Builds Lanqube.app (universal) and a drag-to-install DMG into ./dist
#
# For a download from a website the app must be signed with a "Developer ID Application"
# certificate and notarised by Apple, otherwise Gatekeeper blocks it on other Macs:
#
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=lanqube ./scripts/build_app.sh
#
# NOTARY_PROFILE is a keychain profile created once with:
#   xcrun notarytool store-credentials lanqube --apple-id <apple-id> --team-id <TEAMID>
# Without SIGN_IDENTITY the app is only ad-hoc signed (fine for your own Mac, not for distribution).
set -euo pipefail
cd "$(dirname "$0")/.."

APP=Lanqube
VERSION=${VERSION:-1.0.0}
DIST=dist
BUNDLE="$DIST/$APP.app"
BUILD_TMP=$(mktemp -d)

echo "▸ Kompiliere (arm64 + x86_64) …"
swift build -c release --arch arm64 --arch x86_64
BIN=$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/$APP

echo "▸ Erzeuge App-Icon …"
swiftc -O scripts/make_icon.swift -o "$BUILD_TMP/make_icon"
"$BUILD_TMP/make_icon" "$BUILD_TMP/icon_1024.png"
ICONSET="$BUILD_TMP/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s "$BUILD_TMP/icon_1024.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s*2)); sips -z $d $d "$BUILD_TMP/icon_1024.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$BUILD_TMP/AppIcon.icns"

echo "▸ Baue App-Bundle …"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp "$BIN" "$BUNDLE/Contents/MacOS/$APP"
cp Sources/Lanqube/Resources/oui.tsv "$BUNDLE/Contents/Resources/"
cp "$BUILD_TMP/AppIcon.icns" "$BUNDLE/Contents/Resources/"
cp "$BUILD_TMP/icon_1024.png" "$DIST/AppIcon.png"

cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$APP</string>
  <key>CFBundleDisplayName</key><string>Lanqube</string>
  <key>CFBundleIdentifier</key><string>de.wesolve-it.lanqube</string>
  <key>CFBundleExecutable</key><string>$APP</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>de</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>© 2026 weSolve-IT · wesolve-it.de</string>
  <key>NSLocalNetworkUsageDescription</key>
  <string>Lanqube durchsucht dein lokales Netzwerk nach Geräten, offenen Ports und Diensten.</string>
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST

SIGN_IDENTITY=${SIGN_IDENTITY:-}
if [ -n "$SIGN_IDENTITY" ]; then
  echo "▸ Signiere mit „$SIGN_IDENTITY“ …"
  codesign --force --sign "$SIGN_IDENTITY" --options runtime --timestamp "$BUNDLE"
else
  echo "▸ Signiere (ad-hoc – NICHT für die Weitergabe geeignet) …"
  codesign --force --sign - --options runtime --timestamp=none "$BUNDLE"
fi
codesign --verify --strict --verbose=1 "$BUNDLE"

echo "▸ Erzeuge DMG …"
STAGE="$BUILD_TMP/dmg"
mkdir -p "$STAGE"
cp -R "$BUNDLE" "$STAGE/"
ln -s /Applications "$STAGE/Programme"
rm -f "$DIST/$APP-$VERSION.dmg"
hdiutil create -volname "$APP" -srcfolder "$STAGE" -ov -format UDZO "$DIST/$APP-$VERSION.dmg" >/dev/null
rm -rf "$BUILD_TMP"

if [ -n "$SIGN_IDENTITY" ]; then
  codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DIST/$APP-$VERSION.dmg"
  if [ -n "${NOTARY_PROFILE:-}" ]; then
    echo "▸ Notarisiere bei Apple (dauert meist 1–5 Minuten) …"
    xcrun notarytool submit "$DIST/$APP-$VERSION.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DIST/$APP-$VERSION.dmg"
    spctl --assess --type open --context context:primary-signature -v "$DIST/$APP-$VERSION.dmg" || true
  else
    echo "⚠︎ Signiert, aber nicht notarisiert (NOTARY_PROFILE fehlt)."
  fi
else
  echo "⚠︎ Nur ad-hoc signiert: Andere Macs blockieren diese App nach dem Download."
fi
( cd "$DIST" && shasum -a 256 "$APP-$VERSION.dmg" > "$APP-$VERSION.dmg.sha256" )

echo "✓ Fertig:"
echo "   $BUNDLE"
echo "   $DIST/$APP-$VERSION.dmg"
