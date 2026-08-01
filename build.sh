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

# Sign a binary with entitlements and VERIFY they were embedded.
# brew's ldid (saurik lineage) has been observed to silently embed empty
# entitlements, so fall back to Apple's codesign in ad-hoc mode and fail
# the build loudly if neither worked. TrollStore accepts ad-hoc signatures.
sign_with_entitlements() {
    local ents="$1" bin="$2"
    local ents_backup; ents_backup=$(mktemp /tmp/ents.XXXXXX.plist)
    cp "$ents" "$ents_backup"

    ldid -S"$ents_backup" "$bin" 2>/dev/null || true
    if ldid -e "$bin" 2>/dev/null | grep -q packet-tunnel-provider; then
        echo "    signed with ldid: $(basename "$bin")"
        return 0
    fi

    echo "    ldid left empty entitlements on $(basename "$bin"), using codesign ad-hoc"
    codesign --force --sign - --entitlements "$ents_backup" "$bin"
    if codesign -d --entitlements - --xml "$bin" 2>/dev/null | grep -q packet-tunnel-provider; then
        echo "    signed with codesign: $(basename "$bin")"
        return 0
    fi
    echo "error: could not embed entitlements into $bin"
    exit 1
}

echo "==> Signing (nested binaries first)"
# Embedded frameworks, if any (HevSocks5Tunnel is currently linked statically,
# so usually none — keep this for future-proofing)
find "$APP" -name "*.framework" | while read -r fw; do
    bin="$fw/$(basename "$fw" .framework)"
    [ -f "$bin" ] && codesign --force --sign - "$bin"
done
# Network extension, then main app
sign_with_entitlements entitlements/SocksGuardTunnel.entitlements \
    "$APP/PlugIns/SocksGuardTunnel.appex/SocksGuardTunnel"
sign_with_entitlements entitlements/SocksGuard.entitlements "$APP/SocksGuard"

echo "==> Packaging SocksGuard.tipa"
rm -rf Payload SocksGuard.tipa
mkdir Payload
cp -R "$APP" Payload/
zip -qr SocksGuard.tipa Payload
rm -rf Payload

echo ""
echo "Done: $(pwd)/SocksGuard.tipa"
echo "Transfer it to your phone (AirDrop, Files, whatever) and open it with TrollStore."
