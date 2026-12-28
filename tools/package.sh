#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
root=$PWD
if ! test -d .build/bridge/MediaRemoteAdapter.framework ||
   ! grep -Eq '^CMAKE_OSX_DEPLOYMENT_TARGET:[^=]+=15[.]0$' .build/bridge/CMakeCache.txt; then
    sh tools/setup.sh
fi
dest=${APP:-dist/Blotch.app}
mkdir -p "$(dirname "$dest")"
dir=$(mktemp -d "$root/.build/pack.XXXXXX")
trap 'rm -rf "$dir"' EXIT
app="$dir/Blotch.app"
mac="$app/Contents/MacOS"
res="$app/Contents/Resources"
fw="$app/Contents/Frameworks/MediaRemoteAdapter.framework"
mkdir -p "$mac" "$res" "$app/Contents/Frameworks"
# The test driver is opt-in. Blood reads its C sources and flags from the
# package manifest. Generate the extra test inputs only in a temporary copy.
source_dir=src
if [ "${1:-}" = --probes ]; then
    unset BLOTCH_IDENTITY BLOTCH_PUBLIC_KEY BLOTCH_FEED_URL
    source_dir="$dir/src"
    mkdir "$source_dir"
    cp src/*.[mh] src/*.blood tests/Probe.m "$source_dir/"
    sed -e 's/c_sources: \[/c_sources: ["Probe.m", /' \
        -e 's/c_flags: \[/c_flags: ["-DBLOTCH_PROBES=1", /' src/package.blood > "$source_dir/package.blood"
    grep -q 'DBLOTCH_PROBES=1' "$source_dir/package.blood"
fi
(cd "$source_dir" && "$root/.build/toolchain/blood" build --release --opt=z -o "$mac/Blotch")
xcrun clang -arch arm64 -mmacosx-version-min=15.0 -Os -Wall -Werror tools/BrowserHost.c -o "$mac/BrowserHost"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' assets/Info.plist)
xcrun clang -arch arm64 -mmacosx-version-min=15.0 -Os -Wall -Werror -fobjc-arc -framework Foundation \
    "-DBLOTCH_VERSION=\"$version\"" tools/AgentBridge.m -o "$mac/BlotchAgent"
cp assets/Changes.json assets/Player.html assets/Music.js assets/Agents.txt "$res/"
cp assets/Info.plist "$app/Contents/"
cp assets/Blotch.icns assets/Pixel.svg assets/Surface.svg assets/Waveform.dat assets/youtube.svg assets/spotify.svg assets/origins.json .build/adapter/bin/mediaremote-adapter.pl "$res/"
cp LICENSE "$res/Blotch-LICENSE.txt"
cp .build/adapter/LICENSE "$res/MediaRemoteAdapter-LICENSE.txt"
cp .build/toolchain/LICENSE "$res/Blood-LICENSE.txt"
cp .build/toolchain/UNICODE-LICENSE.txt "$res/"
cp .build/toolchain/THIRD-PARTY-NOTICES.md "$res/Blood-Notices.md"
mkdir "$res/Extension"
cp extension/manifest.json extension/background.js extension/content.js "$res/Extension/"
(cd "$res/Extension" && /usr/bin/zip -q "$res/Blotch-Media.zip" manifest.json *.js)
ditto .build/bridge/MediaRemoteAdapter.framework "$fw"
lipo "$fw/MediaRemoteAdapter" -thin arm64 -output "$dir/adapter"
cp "$dir/adapter" "$fw/Versions/A/MediaRemoteAdapter"
for f in "$mac/BlotchAgent" "$mac/Blotch" "$mac/BrowserHost" "$fw/Versions/A/MediaRemoteAdapter"; do
    target=$(xcrun vtool -show-build "$f" | awk '/minos/ {print $2; exit}')
    if test "$target" != "15.0"; then
        echo "Unexpected minimum macOS ($target) for $f" >&2
        exit 1
    fi
    codesign --remove-signature "$f" 2>/dev/null || :
    strip -x "$f"
done
sign() {
    if test -n "${BLOTCH_IDENTITY:-}"; then
        codesign --force --options runtime --timestamp --sign "$BLOTCH_IDENTITY" "$1"
    else
        codesign --force --sign - "$1"
    fi
}
if test -n "${BLOTCH_FEED_URL:-}${BLOTCH_PUBLIC_KEY:-}"; then
    : "${BLOTCH_FEED_URL:?Set the HTTPS appcast URL}"
    : "${BLOTCH_PUBLIC_KEY:?Set the Sparkle public key}"
    sh tools/embed-updater.sh "$app"
    # Re-sign every nested executable with the same team for library validation.
    updatefw="$app/Contents/Frameworks/Sparkle.framework"
    for helper in "$updatefw"/Versions/B/XPCServices/*.xpc "$updatefw"/Versions/B/Autoupdate "$updatefw"/Versions/B/Updater.app; do
        sign "$helper"
    done
    sign "$updatefw"
    sign "$app/Contents/PlugIns/Updates.bundle"
fi
sign "$fw"
sign "$mac/BrowserHost"
sign "$mac/BlotchAgent"
sign "$app"
codesign --verify --deep --strict "$app"
if test -d "$dest"; then mv "$dest" "$dir/previous.app"; fi
mv "$app" "$dest"
du -sh "$dest"
