#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
identity="${STRAIT_SIGN_IDENTITY:-Strait Local Signing}"
version="${STRAIT_VERSION:-$(TZ=Asia/Shanghai date +%Y%m%d%H%M)}"
app="$root/build/Strait.app"

cd "$root"
swift build -c release --product Strait
swift build -c release --product strait-e2e
swift build -c release --product strait-feel-e2e
bin="$(swift build -c release --show-bin-path)"

staging="$root/build/Strait.app.next"
rm -rf "$staging"
mkdir -p "$staging/Contents/MacOS" "$staging/Contents/Resources"
cp Resources/Info.plist "$staging/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$version" "$staging/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$version" "$staging/Contents/Info.plist"
cp -R Resources/*.lproj "$staging/Contents/Resources/"
icon_plist="$(mktemp)"
if ! icon_log=$(xcrun actool Resources/AppIcon.icon --compile "$staging/Contents/Resources" \
    --app-icon AppIcon --platform macosx --target-device mac --minimum-deployment-target 14.0 \
    --output-partial-info-plist "$icon_plist" --errors --warnings --output-format human-readable-text 2>&1); then
    echo "$icon_log" >&2
    exit 1
fi
rm -f "$icon_plist"
ictool="$(xcode-select -p)/../Applications/Icon Composer.app/Contents/Executables/ictool"
iconset="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        suffix=$([ "$scale" = 2 ] && echo "@2x" || true)
        "$ictool" Resources/AppIcon.icon --export-image --output-file "$iconset/icon_${size}x${size}${suffix}.png" \
            --platform macOS --rendition Default --width "$size" --height "$size" --scale "$scale" >/dev/null
    done
done
iconutil -c icns "$iconset" -o "$staging/Contents/Resources/AppIcon.icns"
cp "$bin/Strait" "$staging/Contents/MacOS/Strait"
cp "$bin/strait-e2e" "$root/build/strait-e2e"
cp "$bin/strait-feel-e2e" "$root/build/strait-feel-e2e"

if security find-certificate -c "$identity" >/dev/null 2>&1; then
    codesign --force --options runtime --sign "$identity" "$staging"
else
    echo "Signing identity '$identity' not found; signing ad hoc (Accessibility must be re-granted after each build)" >&2
    codesign --force --sign - "$staging"
fi

rm -rf "$app"
mv "$staging" "$app"
echo "$app"
