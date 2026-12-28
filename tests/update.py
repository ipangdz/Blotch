"""Exercise the release bridge in disposable, locally signed apps on loopback."""
import base64
import functools
import http.server
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import threading
import time
import uuid

def run(*cmd, **kw):
    return subprocess.run(cmd, check=True, **kw)

sdk = Path(subprocess.check_output(["sh", "tools/sparkle.sh"], text=True).strip())
with tempfile.TemporaryDirectory(dir=Path(".build").resolve()) as directory:
    work = Path(directory)
    releases = work/"feed"
    releases.mkdir()
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0),
        functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(releases)))
    base = f"http://127.0.0.1:{server.server_port}/"
    threading.Thread(target=server.serve_forever,daemon=True).start()
    # Throwaway test material stays in pipes. No Keychain or account access.
    fixture = subprocess.check_output(["xcrun", "swift", "-e",
        'import Foundation; import CryptoKit; let k = Curve25519.Signing.PrivateKey(); '
        'FileHandle.standardOutput.write(k.rawRepresentation + k.publicKey.rawRepresentation)'])
    assert len(fixture) == 64
    key = base64.b64encode(fixture[:32])
    public = base64.b64encode(fixture[32:]).decode("ascii")
    app = work/"Blotch.app"
    contents = app/"Contents"
    (contents/"MacOS").mkdir(parents=True)
    (contents/"Resources").mkdir()
    (contents/"Frameworks").mkdir()
    run("cp","assets/Blotch.icns",contents/"Resources/")
    run("xcrun","clang","-arch","arm64","-fobjc-arc","-Wall","-Werror","-framework","AppKit",
        "-framework","Foundation","tests/update-host.m","-o",contents/"MacOS/Blotch")
    info = contents/"Info.plist"
    cfg = plistlib.loads(Path("assets/Info.plist").read_bytes())
    cfg.update(CFBundleIdentifier="test.blotch."+uuid.uuid4().hex,CFBundleVersion="1",
               CFBundleShortVersionString="1.0.0",SUEnableAutomaticChecks=False)
    info.write_bytes(plistlib.dumps(cfg))
    env = dict(os.environ,BLOTCH_PUBLIC_KEY=public,BLOTCH_FEED_URL="https://localhost/appcast.xml")
    run("sh","tools/embed-updater.sh",app,env=env)
    cfg = plistlib.loads(info.read_bytes())
    assert cfg["SUVerifyUpdateBeforeExtraction"] and cfg["SURequireSignedFeed"] and cfg["SURequireFeedBundleIdentifier"]
    cfg.update(SUFeedURL=base+"appcast.xml",SUEnableAutomaticChecks=False,
               NSAppTransportSecurity={"NSAllowsLocalNetworking":True})
    info.write_bytes(plistlib.dumps(cfg))
    run("codesign","-fs","-",contents/"PlugIns/Updates.bundle")
    run("codesign","-fs","-",app)
    run("codesign","--verify","--deep","--strict",app)
    new = work/"next/Blotch.app"
    run("ditto",app,new)
    cfg.update(CFBundleVersion="2",CFBundleShortVersionString="2.0.0")
    (new/"Contents/Info.plist").write_bytes(plistlib.dumps(cfg))
    run("codesign","-fs","-",new)
    dmg = releases/"Blotch-2.0.0-arm64.dmg"
    run("hdiutil","create","-fs","APFS","-volname","BlotchUpdate","-srcfolder",new.parent,
        "-format","ULFO",dmg)
    dmg.with_suffix(".html").write_text("<p>This is a local update test.</p><p>Install Update will restart the test app.</p>")
    run(sdk/"bin/generate_appcast","--ed-key-file","-","--maximum-deltas","0","--embed-release-notes",
        "--download-url-prefix",base,releases,input=key)
    xml = releases/"appcast.xml"
    run(sdk/"bin/sign_update","--verify","--ed-key-file","-",xml,input=key)
    invalid = work/"invalid.xml"
    invalid.write_bytes(xml.read_bytes().replace(b"2.0.0",b"2.0.1"))
    if subprocess.run([sdk/"bin/sign_update","--verify","--ed-key-file","-",invalid],
                      input=key,capture_output=True).returncode == 0:
        raise RuntimeError("unexpected valid modified appcast")
    print("PASS  signed release feed rejects modified version",flush=True)
    log = work/"probes.txt"
    with subprocess.Popen([contents/"MacOS/Blotch","-AppleLanguages","(en)"]) as process:
        try:
            for _ in range(240):
                if log.exists() and "launched 2" in log.read_text():
                    break
                if process.poll() not in [None,0]:
                    break
                time.sleep(.25)
        finally:
            if process.poll() is None:
                process.terminate()
            server.shutdown()
    receipt = log.read_text()
    print(receipt)
    assert "launched 2" in receipt and receipt.count("Install") == 1
    assert plistlib.loads(info.read_bytes())["CFBundleVersion"] == "2"
    run("codesign","--verify","--deep","--strict",app)
    if os.environ.get("BLOTCH_UPDATE_SNAPSHOT"):
        Path(".build/evidence").mkdir(parents=True, exist_ok=True)
        run("cp", work/"update.png", ".build/evidence/update-restart.png")
    print("PASS  one Install click replaced and relaunched the test app from a signed DMG")
