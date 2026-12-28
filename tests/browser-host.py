"""Two real native messaging hosts on an isolated socket, with no browser tabs."""
import json
import pathlib
import os
import select
import struct
import subprocess
import time

app = (pathlib.Path(os.environ.get("APP", ".build/tests/Blotch.app")) / "Contents/MacOS").resolve()
# A solid blue 8 x 8 PNG. Exercise the real binary framing and image decoder.
favicon = ("iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEElEQVR4nGNgaPqP"
           "HQ0tCQBcM2BByRiPCwAAAABJRU5ErkJggg==")


def host(pid):
    return subprocess.Popen([str(app / "BrowserHost"), "--fixture", str(pid)],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE)


def publish(h, title, site):
    send(h, dict(site=site, title=title, artist="Test", duration=120,
                 mediaID="fixture-" + site, faviconData=favicon, elapsed=9, playing=True))


def send(h, item):
    payload = json.dumps(item).encode()
    h.stdin.write(struct.pack("<I", len(payload)) + payload)
    h.stdin.flush()
    time.sleep(.1)


def read_packet(h):
    assert select.select([h.stdout], [], [], 4)[0], "No control sent to selected host"
    size = struct.unpack("<I", h.stdout.read(4))[0]
    return json.loads(h.stdout.read(size))


def expect_toggle(h):
    msg = read_packet(h)
    assert msg == {"command": "2"}, msg
    h.stdin.close()
    assert h.wait(timeout=3) == 0


with subprocess.Popen([str(app / "Blotch"), "--host-check"], stdout=subprocess.PIPE, text=True) as proc:
    assert proc.stdout.readline().strip() == "waiting for test host"
    with host(proc.pid) as old, host(proc.pid) as latest:
        publish(old, "Background fixture", "example.test")
        send(latest, {"musicTabs": True})
        publish(latest, "Silent browser fixture", "www.youtube.com")
        publish(old, "Background fixture", "example.test")
        # The first packet must be the user toggle. Starting a catalog track
        # in Blotch must never open or replace a browser tab.
        expect_toggle(latest)
        expect_toggle(old)
    print(proc.stdout.read().strip())
    assert proc.wait(timeout=6) == 0
