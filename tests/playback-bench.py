"""Sample Blotch plus its responsible WebKit processes during real local WAV playback.

Run after make music. The macOS process attribution API is confined to this test.
No YouTube connection or user account is involved.
"""
import ctypes
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import time

os.chdir(Path(__file__).resolve().parents[1])
app = Path(os.environ.get("APP", ".build/tests/Blotch.app"))
binary = app / "Contents/MacOS/Blotch"
usage = ".build/playback-usage"
subprocess.run(["xcrun", "clang", "-Os", "tests/usage.c", "-o", usage], check=True)
calibration = subprocess.check_output([usage, "--verify"], text=True).strip()
responsible = ctypes.CDLL(None).responsibility_get_pid_responsible_for_pid
responsible.argtypes = [ctypes.c_int]
responsible.restype = ctypes.c_int


def playback_processes(pid, required=True):
    # WebKit's XPC services have launchd as their parent. Match the host PID
    # explicitly, otherwise other open browsers inflate the measurement.
    children = {"Blotch": pid}
    rows = subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True).splitlines()
    for row in rows:
        pid_string, command = row.split(maxsplit=1)
        name = Path(command).name
        k = int(pid_string)
        if name.startswith("com.apple.WebKit.") and responsible(k) == pid:
            children[name if name not in children else f"{name}.{k}"] = k
    if required and not all(any(role in name for name in children) for role in ("WebContent", "GPU", "Networking")):
        raise RuntimeError("Could not attribute all three WebKit services to this playback test")
    return children


def measure():
    process = subprocess.Popen([binary, "--probe", "--song-route-check"], stdout=subprocess.PIPE, text=True)
    try:
        for line in process.stdout:
            if "native Play resumes" in line:
                break
        else:
            raise RuntimeError("Missing playback event")
        time.sleep(.2)
        pids = playback_processes(process.pid)
        rows = []
        start = time.monotonic()
        for n in range(10):
            time.sleep(max(0, start + n * .2 - time.monotonic()))
            raw = subprocess.check_output([usage, *map(str, pids.values())], text=True)
            rows.append((time.monotonic(), [tuple(map(float, r.split())) for r in raw.splitlines()]))
        duration = rows[-1][0] - rows[0][0]
        if duration > 2 or pids != playback_processes(process.pid):
            raise RuntimeError("Playback sample interval changed")
        log = process.communicate(timeout=30)[0]
        if process.returncode or "actual playback advances while the island stays collapsed" not in log:
            raise RuntimeError("Playback did not finish cleanly")
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait()
    memory = {name: round(statistics.mean(values[i][0] for _, values in rows), 3)
              for i, name in enumerate(pids)}
    cpu = sum(b[1] - a[1] for a, b in zip(rows[0][1], rows[-1][1]))
    return {"physical_mib": memory, "total_mib": round(sum(memory.values()), 3),
            "sample_seconds": round(duration, 3), "cpu_pct_one_core": round(cpu * 100 / duration, 3)}


def lifetime():
    """Compare stable portions of one real playback, pause, resume, end and replay cycle."""
    process = subprocess.Popen([binary, "--probe", "--song-route-check", "--lifetime-check"],
                               stdout=subprocess.PIPE, text=True)
    phases = {}
    try:
        for line in process.stdout:
            print(line.rstrip(), flush=True)
            if "lifetime: " not in line:
                continue
            phase = line.strip().split("lifetime: ")[1]
            # Allow the renderer to exit. Sample only processes still owned by this app.
            time.sleep(2.6 if phase == "ended" else .6)
            pids = playback_processes(process.pid, required=phase != "ended")
            args = [usage, "--wakeups", *map(str, pids.values())]
            def read():
                raw = subprocess.check_output(args, text=True).strip().splitlines()
                return time.monotonic(), [tuple(map(float, r.split())) for r in raw]
            start, first = read()
            time.sleep(.7 if phase == "ended" else 2.2)
            stop, last = read()
            if pids != playback_processes(process.pid, required=phase != "ended"):
                raise RuntimeError("Service PIDs changed within a measurement")
            phases[phase] = {
                "seconds": round(stop - start, 3),
                "total_mib": round(sum(x[0] for x in last), 3),
                "physical_mib": {name: round(x[0], 3) for name, x in zip(pids, last)},
                "cpu_pct_one_core": round(100 * sum(b[1] - a[1] for a, b in zip(first, last)) / (stop - start), 3),
                "interrupt_wakeups": int(sum(b[2] - a[2] for a, b in zip(first, last))),
            }
        rc = process.wait(timeout=10)
        assert set(phases) == {"playing", "paused", "ended"}
        return phases, rc
    finally:
        if process.poll() is None:
            process.terminate()
            process.wait()

if __name__ == "__main__" and "--lifetime" in sys.argv:
    phases, rc = lifetime()
    report = {"fixture": "local silent WAV in WebKit", "cpu_calibration": calibration, "phases": phases,
              "probe_exit": rc}
    Path(".build/lifetime.json").write_text(json.dumps(report, indent=2) + "\n")
    sys.exit(rc)
elif __name__ == "__main__":
    results = [measure() for _ in range(3)]
    output = json.dumps({"fixture": "local silent WAV in WebKit", "cpu_calibration": calibration,
                         "samples_per_trial": 10,
                         "trials": results}, indent=2)
    print(output)
    Path(".build/playback-bench.json").write_text(output + "\n")
