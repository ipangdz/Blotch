#!/bin/sh
set -eu
app="${APP:-.build/tests/Blotch.app}/Contents"
check() {
    /usr/bin/perl "$app/Resources/mediaremote-adapter.pl" "$app/Frameworks/MediaRemoteAdapter.framework" get --allow-missing-title --no-artwork
}
test "$(check)" = null || { echo "Media already present. Leave it undisturbed."; exit 2; }
stub=.build/Silent.app/Contents
mkdir -p "$stub/MacOS"
xcrun clang -fobjc-arc -Os -framework AppKit -framework MediaPlayer tests/silent.m -o "$stub/MacOS/Silent"
echo '{CFBundleName="Silent";CFBundleIdentifier="dev.blotch.app.silent";CFBundleExecutable="Silent";CFBundlePackageType="APPL";LSUIElement=1;}' > "$stub/Info.plist"
plutil -convert xml1 "$stub/Info.plist"
codesign --force -s - .build/Silent.app
"$stub/MacOS/Silent" &
pid=$!
sleep 1
check | jq '{fixture:(.title=="Blotch silent check"),duration,playing}'
result=$("$app/MacOS/Blotch" --live-check)
echo "$result"
wait "$pid"
echo "$result" | grep -q 'player=1 source=Silent'
echo "$result" | grep -q 'title_present=1 artist_present=1 artwork_present=1'
