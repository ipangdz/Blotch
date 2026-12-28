#!/bin/sh
# Local by default. No upload, registration, application install, or Finder automation.
set -eu
cd "$(dirname "$0")/.."
app=$1
out=$2
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
codesign --verify --deep --strict "$app"
mkdir -p .build "$(dirname "$out")"
requirements=tools/dmg-requirements.txt
stamp=$(shasum -a 256 "$requirements" | cut -c1-12)
envdir=".build/dmg-tools-$stamp"
if ! test -f "$envdir/ready" || ! test -x "$envdir/bin/dmgbuild"; then
    python3 -m venv "$envdir"
    "$envdir/bin/python3" -m pip install --disable-pip-version-check --require-hashes \
        --only-binary=:all: -r "$requirements"
    touch "$envdir/ready"
fi
img="$envdir/Blotch-$version-arm64.dmg"
xcrun clang -Os -fobjc-arc -framework AppKit -framework Foundation tools/DiskArt.m -o "$envdir/DiskArt"
"$envdir/DiskArt" "$envdir/Install"
"$envdir/bin/dmgbuild" -s tools/disk.py -D "app=$app" -D "art=$envdir/Install.png" Blotch "$img"
if [ -n "${BLOTCH_IDENTITY:-}" ]; then
    codesign --timestamp --sign "$BLOTCH_IDENTITY" "$img"
    codesign --verify --strict "$img"
fi
hdiutil verify "$img"
mv "$img" "$out"
shasum -a 256 "$out"
