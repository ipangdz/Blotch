"""Measure the real window and its streaming child, with the normal live integrations."""
import json, pathlib, plistlib, statistics, subprocess, time, math, os
root=pathlib.Path(__file__).resolve().parents[1]
os.chdir(root)
app=pathlib.Path(os.environ.get("APP",".build/tests/Blotch.app"))
binary=app/"Contents/MacOS/Blotch"
subprocess.run(["xcrun","clang","-Os","tests/usage.c","-o",".build/usage"],check=True)
calibration=subprocess.check_output([".build/usage","--verify"],text=True).strip()
def sample(pid):
    out=subprocess.check_output(["ps","-A","-o","pid=,ppid=,rss=,%cpu="],text=True)
    rows=[row.split() for row in out.splitlines()]
    matches=[(int(k),int(rss)/1024,float(cpu)) for k,parent,rss,cpu in rows if int(k)==pid or int(parent)==pid]
    if not matches:
        raise ProcessLookupError(pid)
    matches.sort(key=lambda v:v[0]!=pid)
    raw=subprocess.check_output([".build/usage","--wakeups"]+[str(k) for k,_,_ in matches],text=True)
    usage=[tuple(map(float,row.split())) for row in raw.strip().splitlines()]
    return (sum(r for _,r,_ in matches),sum(p for _,_,p in matches),next(r for k,r,_ in matches if k==pid),len(matches),
            sum(u[0] for u in usage),usage[0][0],sum(u[1] for u in usage),time.monotonic(),
            sum(u[2] for u in usage),sum(u[3] for u in usage),tuple(sorted(k for k,_,_ in matches)))
def rates(samples):
    first, last = samples[0], samples[-1]
    assert all(r[10] == first[10] for r in samples), "Measured process set changed"
    dt = last[7] - first[7]
    return dict(seconds=round(dt, 3), cpu_pct_one_core=round(100*(last[6]-first[6])/dt, 4),
                interrupt_wakeups_per_s=round((last[8]-first[8])/dt, 3),
                package_wakeups_per_s=round((last[9]-first[9])/dt, 3))
def p95(a):
    return sorted(a)[math.ceil(len(a)*.95)-1]
def stats(a):
    return {"mean":round(statistics.mean(a),3),"p95":round(p95(a),3),"max":round(max(a),3)}
ticks=pathlib.Path(".build/ticks.plist")
ticks.unlink(missing_ok=True)
proc=subprocess.Popen([str(binary),"--bench"])
try:
    time.sleep(5)
    data=[]
    for _ in range(16):
        assert proc.poll() is None
        data.append(sample(proc.pid))
        time.sleep(1)
    cpu_delta=100*(data[-1][6]-data[0][6])/(data[-1][7]-data[0][7])
    active=[]
    time.sleep(4)
    while proc.poll() is None and not ticks.exists() and len(active)<30:
        try:
            active.append(sample(proc.pid))
        except (ProcessLookupError, subprocess.CalledProcessError):
            # The app writes its completed frame log before exiting. It can
            # exit between ps and proc_pid_rusage during the last poll.
            if ticks.exists():
                break
            raise
        time.sleep(1)
    assert proc.wait(timeout=10)==0
finally:
    if proc.poll() is None:
        proc.terminate()
times=plistlib.loads(ticks.read_bytes())
assert len(times)>300, "Not enough display-link callbacks. Check Reduce Motion."
report={"binary_bytes":binary.stat().st_size,"bundle_bytes":sum(f.stat().st_size for f in app.rglob("*") if f.is_file() and not f.is_symlink()),
        "idle_samples":len(data),"processes":max(v[3] for v in data),"rss_mib_app":stats([v[2] for v in data]),
        "rss_mib_total":stats([v[0] for v in data]),"physical_charge_app_mib":stats([v[5] for v in data]),"physical_charge_total_mib":stats([v[4] for v in data]),
        "cpu_calibration":calibration,"cpu_pct_one_core":round(cpu_delta,3),"ps_pct_one_core":stats([v[1] for v in data]),"active_rss_mib":stats([v[0] for v in active]),
        "callbacks":len(times),"interval_ms":stats(times),"over_25ms":sum(1 for t in times if t>25)}
report.update(idle=rates(data), motion=rates(active))
out=json.dumps(report,indent=2)
print(out)
pathlib.Path(".build/bench.json").write_text(out+"\n")
