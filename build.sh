#!/bin/bash
# SocksGuard build script — builds an unsigned app, signs it with ldid
# (TrollStore-style entitlements), and packages it as SocksGuard.tipa.
#
# Requirements on the Mac:
#   brew install xcodegen ldid-procursus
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
# Dumps are printed to the log so a silent bad signature can never ship.
# brew's "ldid" (saurik 2.1.5) silently embeds empty entitlements with
# -S<path>; ldid-procursus is the fork the TrollStore community uses.
sign_with_entitlements() {
    local ents="$1" bin="$2" dump
    dump=$(mktemp)

    ldid -S"$ents" "$bin"
    ldid -e "$bin" >"$dump" 2>/dev/null || true
    echo "--- ldid -e $(basename "$bin"):"; cat "$dump"
    grep -q packet-tunnel-provider "$dump" && return 0

    echo "--- ldid failed, retrying with codesign ad-hoc"
    codesign --force --sign - --entitlements "$ents" "$bin"
    codesign -d --entitlements - --xml "$bin" >"$dump" 2>/dev/null || true
    echo "--- codesign -d --entitlements:"; cat "$dump"
    grep -q packet-tunnel-provider "$dump" && return 0

    echo "error: could not embed entitlements into $bin"
    exit 1
}

echo "==> DEBUG: entitlements files as seen on the runner"
ls -la entitlements/
cat entitlements/SocksGuardTunnel.entitlements
plutil -p entitlements/SocksGuardTunnel.entitlements || true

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
