#!/bin/bash
# SocksGuard build script — builds an unsigned app, signs it with ldid
# (TrollStore-style entitlements), and packages it as SocksGuard.tipa.
#
# Requirements on the Mac:
#   brew install xcodegen ldid
#   Xcode (any recent version) with command line tools
set -euo pipefail
cd "$(dirname "$0")"

for tool in xcodegen ldid xcodebuild zip; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "error: '$tool' not found. Install Xcode plus: brew install xcodegen ldid"
        exit 1
    fi
done

echo "==> Generating Xcode project"
xcodegen

echo "==> Resolving Swift packages & building (unsigned)"
rm -rf DerivedData
xcodebuild -project SocksGuard.xcodeproj \
    -scheme SocksGuard \
    -configuration Release \
    -sdk iphoneos \
    -derivedDataPath DerivedData \
    CODE_SIGNING_ALLOWED=NO \
    build

APP="DerivedData/Build/Products/Release-iphoneos/SocksGuard.app"
if [ ! -d "$APP" ]; then
    echo "error: build product not found at $APP"
    exit 1
fi

echo "==> Signing with ldid (nested binaries first)"
# Embedded frameworks (e.g. HevSocks5Tunnel.framework from Tun2SocksKit)
find "$APP" -name "*.framework" | while read -r fw; do
    bin="$fw/$(basename "$fw" .framework)"
    [ -f "$bin" ] && ldid -S "$bin"
done
# Network extension
ldid -Sentitlements/SocksGuardTunnel.entitlements \
    "$APP/PlugIns/SocksGuardTunnel.appex/SocksGuardTunnel"
# Main app
ldid -Sentitlements/SocksGuard.entitlements "$APP/SocksGuard"

echo "==> Packaging SocksGuard.tipa"
rm -rf Payload SocksGuard.tipa
mkdir Payload
cp -R "$APP" Payload/
zip -qr SocksGuard.tipa Payload
rm -rf Payload

echo ""
echo "Done: $(pwd)/SocksGuard.tipa"
echo "Transfer it to your phone (AirDrop, Files, whatever) and open it with TrollStore."
