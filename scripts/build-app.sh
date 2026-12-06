#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
identity="${STRAIT_SIGN_IDENTITY:-Strait Local Signing}"
app="$root/build/Strait.app"

cd "$root"
swift build -c release --product Strait
swift build -c release --product strait-e2e
bin="$(swift build -c release --show-bin-path)"

staging="$root/build/Strait.app.next"
rm -rf "$staging"
mkdir -p "$staging/Contents/MacOS" "$staging/Contents/Resources"
cp Resources/Info.plist "$staging/Contents/Info.plist"
cp -R Resources/*.lproj "$staging/Contents/Resources/"
cp "$bin/Strait" "$staging/Contents/MacOS/Strait"
cp "$bin/strait-e2e" "$root/build/strait-e2e"

if security find-certificate -c "$identity" >/dev/null 2>&1; then
    codesign --force --options runtime --sign "$identity" "$staging"
else
    echo "Signing identity '$identity' not found; signing ad hoc (Accessibility must be re-granted after each build)" >&2
    codesign --force --sign - "$staging"
fi

rm -rf "$app"
mv "$staging" "$app"
echo "$app"
