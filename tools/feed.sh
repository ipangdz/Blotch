#!/bin/sh
# Runs only on a finished, signed (and, for distribution, stapled) DMG.
# The Sparkle key stays in the publisher's Keychain. Never uploads files.
set -eu
cd "$(dirname "$0")/.."
if [ "$#" -ne 0 ]; then
    echo "This command uses the notarized DMG in .build/channel. See docs/Release.md." >&2
    exit 2
fi
: "${BLOTCH_DOWNLOAD_URL:?Set the public HTTPS base URL ending in / for this version}"
: "${BLOTCH_KEY_ACCOUNT:?Set the Sparkle Keychain account name}"
python3 - <<'PY'
from os import environ
from urllib.parse import urlsplit
url = urlsplit(environ["BLOTCH_DOWNLOAD_URL"])
if (url.scheme != "https" or not url.hostname or not url.path.endswith("/") or
        url.username is not None or url.password is not None or url.query or url.fragment):
    raise SystemExit("Expected a public HTTPS download directory ending in a slash.")
PY
sdk=$(sh tools/sparkle.sh)
dir=.build/channel
app="$dir/Blotch.app"
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
file="Blotch-$version-arm64.dmg"
codesign --verify --strict "$dir/$file"
public=$("$sdk/bin/generate_keys" --account "$BLOTCH_KEY_ACCOUNT" -p)
test "$public" = "$(/usr/libexec/PlistBuddy -c 'Print SUPublicEDKey' "$app/Contents/Info.plist")"
out=$(mktemp -d "$dir/release.XXXXXXXX")
cp "$dir/$file" "$out/"
python3 - "$version" "$out/${file%.dmg}.html" "$app/Contents/Resources/Changes.json" <<'PY'
import html, json, pathlib, sys
version, output, notes = sys.argv[1:]
latest = json.loads(pathlib.Path(notes).read_text())[0]
if latest["version"] != version:
    sys.exit("The changelog must start with this version.")
pathlib.Path(output).write_text("<p>Install Update will restart Blotch.</p><ul>" +
    "".join("<li>"+html.escape(item)+"</li>" for item in latest["notes"])+"</ul>")
PY
"$sdk/bin/generate_appcast" --account "$BLOTCH_KEY_ACCOUNT" --maximum-deltas 0 --embed-release-notes \
    --download-url-prefix "$BLOTCH_DOWNLOAD_URL" -o "$out/appcast.xml" "$out"
"$sdk/bin/sign_update" --account "$BLOTCH_KEY_ACCOUNT" --verify "$out/appcast.xml"
echo "Release files ready locally in $out"
