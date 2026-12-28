#!/bin/sh
# Embed an optional signed-update channel in an unsigned app, before signing.
set -eu
app=$1
sdk=$(sh tools/sparkle.sh)
fw="$app/Contents/Frameworks/Sparkle.framework"
plugin="$app/Contents/PlugIns/Updates.bundle"
mkdir -p "$plugin/Contents/MacOS"
ditto "$sdk/Sparkle.framework" "$fw"
cp "$sdk/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
xcrun clang -fobjc-arc -arch arm64 -mmacosx-version-min=15.0 -Os -Wall -Werror -bundle \
    -framework Foundation -framework AppKit -F "$sdk" -framework Sparkle \
    -Wl,-rpath,@executable_path/../Frameworks tools/UpdateBridge.m -o "$plugin/Contents/MacOS/Updates"
python3 - "$app" "$plugin" <<'PY'
import base64, os, pathlib, plistlib, sys, urllib.parse
app, plugin = map(pathlib.Path, sys.argv[1:])
feed, key = os.environ["BLOTCH_FEED_URL"], os.environ["BLOTCH_PUBLIC_KEY"]
url = urllib.parse.urlsplit(feed)
if url.scheme != "https" or not url.hostname or url.username or url.password or url.fragment or url.query:
    sys.exit("Expected a public HTTPS appcast URL.")
if len(base64.b64decode(key,validate=True)) != 32:
    sys.exit("Invalid public key")
info = app / "Contents/Info.plist"
cfg = plistlib.loads(info.read_bytes())
cfg.update(SUFeedURL=feed, SUPublicEDKey=key, SUEnableAutomaticChecks=True,
           SUAutomaticallyUpdate=False, SUAllowsAutomaticUpdates=False,
           SUVerifyUpdateBeforeExtraction=True, SURequireSignedFeed=True, SURequireFeedBundleIdentifier=True)
info.write_bytes(plistlib.dumps(cfg))
(plugin / "Contents/Info.plist").write_bytes(plistlib.dumps(dict(
    CFBundleIdentifier=cfg["CFBundleIdentifier"]+".Updates", CFBundlePackageType="BNDL",
    CFBundleExecutable="Updates", CFBundleVersion=cfg["CFBundleVersion"],
    NSPrincipalClass="BlotchUpdates")))
PY
