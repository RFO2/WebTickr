#!/bin/bash
set -euo pipefail

project=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/webtickr-package.XXXXXX")
if [ -n "${WEBTICKR_NOTARY_PROFILE:-}" ] && [ -z "${WEBTICKR_SIGNING_IDENTITY:-}" ]; then
    printf '%s\n' 'A Developer ID Application identity is required to notarize.' >&2
    exit 1
fi

xcodebuild -project "$project/WebTickr.xcodeproj" -scheme WebTickr -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$work/build" \
    ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO build

product="$work/build/Build/Products/Release/WebTickr.app"
stage="$work/staging"
mkdir -p "$stage" "$project/Releases"
ditto "$product" "$stage/WebTickr.app"
ln -s /Applications "$stage/Applications"
app="$stage/WebTickr.app"

version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
build=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Contents/Info.plist")
suffix=-Preview
if [ -n "${WEBTICKR_SIGNING_IDENTITY:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$WEBTICKR_SIGNING_IDENTITY" "$app"
fi
if [ -n "${WEBTICKR_NOTARY_PROFILE:-}" ]; then
    suffix=
fi
codesign --verify --strict "$app"
architectures=$(lipo -archs "$app/Contents/MacOS/WebTickr")
[[ " $architectures " == *" arm64 "* && " $architectures " == *" x86_64 "* ]]

image="$work/WebTickr.dmg"
if diskutil image --help 2>/dev/null | grep -q 'Create a disk image'; then
    diskutil image create from --format UDZO --volumeName WebTickr "$stage" "$image"
else
    hdiutil create -volname WebTickr -srcfolder "$stage" -format UDZO "$image"
fi
if [ -n "${WEBTICKR_SIGNING_IDENTITY:-}" ]; then
    codesign --timestamp --sign "$WEBTICKR_SIGNING_IDENTITY" "$image"
fi
if [ -n "${WEBTICKR_NOTARY_PROFILE:-}" ]; then
    xcrun notarytool submit "$image" --keychain-profile "$WEBTICKR_NOTARY_PROFILE" --wait
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
fi
destination="$project/Releases/WebTickr-$version-build-$build$suffix.dmg"
mv -f "$image" "$destination"
printf 'DMG: %s\n' "$destination"
