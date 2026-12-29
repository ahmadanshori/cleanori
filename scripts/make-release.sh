#!/bin/bash
# Builds a universal (Apple Silicon and Intel) Release of Cleanori and zips it for a GitHub release.
# Prints the zip's path and SHA-256.
#
# Signed with the certificate "Cleanori Local Signing" when this Mac has it, else ad hoc. macOS ties Full Disk Access to the
# signature: ad hoc, that is one single build, so every update loses the permission; with the certificate it is kept.
# install.sh accepts nothing but that certificate, so only a zip signed with it can be released.
# Run from anywhere: scripts/make-release.sh
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(awk -F'"' '/MARKETING_VERSION/ { print $2 }' project.yml)
data=build/ReleaseData
out=build/release
app=$data/Build/Products/Release/Cleanori.app
zip=$out/Cleanori-$version.zip

xcodegen generate --quiet
xcodebuild -project Cleanori.xcodeproj -scheme Cleanori -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$data" \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO -quiet clean build

archs=$(lipo -archs "$app/Contents/MacOS/Cleanori")
[[ $archs == *arm64* && $archs == *x86_64* ]] || { echo "expected arm64 and x86_64, got: $archs" >&2; exit 1; }

identity_name="Cleanori Local Signing"
identity=$identity_name
security find-identity -p codesigning | grep -q "\"$identity_name\"" || {
    identity=-
    echo "warning: no certificate \"$identity_name\" here; install.sh will refuse this build" >&2
}
# With only the app's own entitlements: Xcode adds get-task-allow, which lets other programs attach to the app and use its
# Full Disk Access.
codesign --force --sign "$identity" --options runtime --timestamp=none --entitlements App/Cleanori.entitlements "$app"
codesign --verify --deep --strict "$app"
if codesign -d --entitlements - "$app" 2>/dev/null | grep -q get-task-allow; then
    echo "the app must not be signed with get-task-allow" >&2
    exit 1
fi

rm -rf "$out"
mkdir -p "$out"
ditto -c -k --keepParent "$app" "$zip"
echo "$zip ($archs)"
shasum -a 256 "$zip"
