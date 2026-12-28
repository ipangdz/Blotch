"""Measure the same eight native calls. No network, dependencies or app windows."""
import hashlib
import json
import os
import pathlib
import random
import re
import shutil
import statistics
import subprocess

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / ".build" / "rules"
BLOOD = ROOT / ".build" / "toolchain" / "blood"
RUNS = 15
LANGUAGES = ("blood", "rust", "swift")


def run(command, cwd=OUT, env=None):
    return subprocess.check_output(command, cwd=cwd, env=env)


def build(mode):
    size = mode == "size"
    opt = "z" if size else "3"
    work = OUT / mode
    work.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(HERE / "driver.c", work / "driver.c")
    # Use the production entry model (C -> @export). Building as a standalone
    # Blood library would add a trap boundary absent from the app executable.
    source = (ROOT / "src" / "rules.blood").read_text()
    names = ["dark_ink", "glass_tint", "priority", "source", "panel_source", "remaining",
             "battery_event", "battery_band", "clip_allowed", "wave_step"]
    program = """namespace notch
pub extern service Host {
    fn bench() -> u8 = "an_bench";
}
pub fn main() -> u8 {
    provide { std.sys.Host, Host } { Host.bench() }
}
"""
    for name in names:
        fn = re.search(r'^(?:@export\("[^"]+"\)\n)?(?:pub|priv) fn ' + name + r'\(.*?^}',
                       source, re.M | re.S)
        if not fn:
            raise ValueError("Missing " + name)
        program += fn[0] + "\n"
    (work / "rules.blood").write_text(program)
    (work / "package.blood").write_text("""Package {
    name: "rules"
    version: "0.1.0"
    entry: "notch.main"
    caps: [.Env, .Stdio]
    ffi: Ffi {
        symbols: ["an_*"]
        macos: Link {
            c_sources: ["driver.c"]
            c_flags: ["-O3", "-DBLOOD_ENTRY"]
        }
    }
}
""")
    run([BLOOD, "build", "--release", "--opt=" + opt, "-o", "blood"], work)
    run(["xcrun", "clang", "-c", "-O3", "driver.c", "-o", "driver.o"], work)
    run(["rustc", "--edition=2021", "-C", "opt-level=" + opt, "-C", "panic=abort",
         "--crate-type=lib", "--emit=obj", HERE / "rules.rs", "-o", "rust.o"], work)
    run(["xcrun", "clang", "driver.o", "rust.o", "-o", "rust"], work)
    run(["xcrun", "swiftc", "-parse-as-library", "-Osize" if size else "-O",
         HERE / "rules.swift", "driver.o", "-o", "swift"], work)
    return {lang: work / lang for lang in LANGUAGES}


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    report = {
        "cpu": run(["sysctl", "-n", "machdep.cpu.brand_string"]).decode().strip(),
        "os": run(["sw_vers", "-productVersion"]).decode().strip(),
        "compilers": [run(args).decode().splitlines()[0] for args in
                      [[BLOOD, "version"], ["rustc", "-V"], ["xcrun", "swiftc", "-version"],
                       ["xcrun", "clang", "-v", "--version"]]],
        "inputs": 8192, "calls_per_batch": 8, "timed_batches_per_run": 8192 * 256,
        "samples": RUNS, "modes": {}
    }
    reference = checksum = None
    programs = {}
    for mode in ("size", "speed"):
        for lang, exe in build(mode).items():
            outputs = run([exe], env=dict(os.environ, BLOTCH_VERIFY_RULES="1"))
            if reference is None:
                reference = outputs
                report["output_sha256"] = hashlib.sha256(outputs).hexdigest()
            if len(outputs) != 8192 * 8 * 8 or reference != outputs:
                raise ValueError("Different rule outputs in " + str(exe))
            programs[(mode, lang)] = exe
            report["modes"].setdefault(mode, {})[lang] = {"values_ns": []}
    order = list(programs)
    rng = random.Random(57)
    for i in range(RUNS + 1):
        rng.shuffle(order)
        for mode, lang in order:
            t, result = run([programs[(mode, lang)]]).decode().split()
            checksum = checksum or result
            if result != checksum:
                raise ValueError("Different timed loop result")
            if i:
                report["modes"][mode][lang]["values_ns"].append(float(t))
    for mode, languages in report["modes"].items():
        for lang, stats in languages.items():
            q1, q2, q3 = statistics.quantiles(stats["values_ns"], n=4)
            stats.update(median_ns=q2, q1_ns=q1, q3_ns=q3)
            print(f"{mode} {lang} {q2:.2f} ns per batch, middle half {q1:.2f}–{q3:.2f}")
    (OUT / "results.json").write_text(json.dumps(report, indent=2) + "\n")


if __name__ == "__main__":
    main()
