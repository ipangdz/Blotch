"""Check a built distribution bundle and the documents shipped with the source."""
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
from zipfile import ZipFile

contents = Path(sys.argv[1] if len(sys.argv) > 1 else "dist/Blotch.app") / "Contents"
resources = contents / "Resources"
info = plistlib.loads((contents / "Info.plist").read_bytes())
source = plistlib.loads(Path("assets/Info.plist").read_bytes())
for key in ("CFBundleVersion", "CFBundleShortVersionString", "CFBundleIdentifier"):
    assert info[key] == source[key], key
version = info["CFBundleShortVersionString"]
assert re.search(r'^\s*version: "' + re.escape(version) + '"$', Path("src/package.blood").read_text(), re.M)
assert json.loads((resources / "Changes.json").read_text())[0]["version"] == version
assert (resources / "Changes.json").read_bytes() == Path("assets/Changes.json").read_bytes()
assert json.loads(Path("extension/manifest.json").read_text())["version"] == version
with ZipFile(resources / "Blotch-Media.zip") as extension:
    for name in ("manifest.json", "background.js", "content.js"):
        assert extension.read(name) == (Path("extension") / name).read_bytes()
        assert extension.read(name) == (resources / "Extension" / name).read_bytes()
print("PASS  app, changelog, Blood package and both extension copies agree", version)

assert (resources / "Blotch-LICENSE.txt").read_bytes() == Path("LICENSE").read_bytes()
for notice in ("Blood-LICENSE.txt", "Blood-Notices.md", "UNICODE-LICENSE.txt", "MediaRemoteAdapter-LICENSE.txt"):
    assert (resources / notice).stat().st_size > 0, notice
binary = (contents / "MacOS" / info["CFBundleExecutable"]).read_bytes()
for flag in (b"--probe", b"--settings-check", b"--welcome-check", b"ANProbeDefaults"):
    assert flag not in binary, flag
subprocess.run(["codesign", "--verify", "--deep", "--strict", contents.parent], check=True)
print("PASS  bundle signature, notices and production binary")

for file in ("README.md", "docs/Guide.md", "docs/Release.md", "docs/Testing.md", "docs/WAVEFORM.md", "docs/ROADMAP.md"):
    page = Path(file)
    for target in re.findall(r'(?:\]\(|src=")([^)"]+)', page.read_text()):
        if "://" in target or target.startswith("#"):
            continue
        linked = page.parent / target.partition("#")[0]
        assert linked.is_file(), linked
        if linked.suffix == ".gif":
            assert linked.stat().st_size < 10_000_000, linked
            with linked.open("rb") as image:
                assert image.read(6) in (b"GIF87a", b"GIF89a"), linked
print("PASS  local documentation links and demo images")
