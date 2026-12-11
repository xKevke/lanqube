#!/bin/bash
# Builds Lanqube.exe (Windows 10/11, 64-bit) into ./dist – cross-compiled, needs only Go.
#
# Icon, version info and manifest come from windows/rsrc_windows_amd64.syso. Create it once
# (and again after changing windows/winres/) with:
#   cd windows && go run github.com/tc-hib/go-winres@v0.3.3 make --arch amd64
#
# For a download from a website the exe should be signed with a code-signing certificate,
# otherwise SmartScreen warns ("Unbekannter Herausgeber") and some virus scanners are stricter.
# Set SIGN_CMD to a command that signs the file given as its last argument, e.g.
#   SIGN_CMD="osslsigncode-wrapper.sh" ./scripts/build_windows.sh
# or sign on Windows afterwards:
#   signtool sign /fd SHA256 /tr http://timestamp.digicert.com /td SHA256 /a Lanqube.exe
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${VERSION:-1.0.0}
DIST=$PWD/dist
mkdir -p "$DIST"

if [ ! -f windows/rsrc_windows_amd64.syso ]; then
  echo "⚠︎ windows/rsrc_windows_amd64.syso fehlt: exe wird ohne Icon und Versionsinfo gebaut."
fi

echo "▸ Prüfe Code …"
( cd windows && GOOS=windows GOARCH=amd64 go vet -tags desktop,production . )

echo "▸ Kompiliere Lanqube.exe …"
( cd windows && GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath \
    -tags desktop,production \
    -ldflags "-s -w -H windowsgui -X main.appVersion=$VERSION" \
    -o "$DIST/Lanqube.exe" . )

if [ -n "${SIGN_CMD:-}" ]; then
  echo "▸ Signiere …"
  $SIGN_CMD "$DIST/Lanqube.exe"
else
  echo "⚠︎ Nicht signiert: SmartScreen zeigt beim ersten Start eine Warnung."
fi

echo "▸ Erzeuge ZIP und Prüfsumme …"
( cd "$DIST" && rm -f "Lanqube-$VERSION-windows.zip" \
  && zip -q -X "Lanqube-$VERSION-windows.zip" Lanqube.exe \
  && shasum -a 256 Lanqube.exe "Lanqube-$VERSION-windows.zip" > "Lanqube-$VERSION-windows.sha256" )

echo "✓ Fertig:"
echo "   dist/Lanqube.exe"
echo "   dist/Lanqube-$VERSION-windows.zip"
