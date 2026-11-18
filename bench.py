#!/usr/bin/env python3
"""Measures Pip's memory + CPU in each state. Usage: ./bench.py [recording_seconds=30]

Memory = "phys_footprint" (what Activity Monitor's Memory column shows: the real RAM cost).
RSS (what `ps` shows) is also printed; it includes shared system-library pages, so it is always much bigger.
CPU = % of ONE core (100 = one full core), from process CPU-time deltas.
The recording phase needs Screen Recording + Microphone permission for PipCore; it records with no UI, then deletes the file."""
import os, re, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(HERE, "Pip.app")
CORE = os.path.join(APP, "Contents/Helpers/PipCore.app")
N = int(sys.argv[1]) if len(sys.argv) > 1 else 30


def pid(name):
    out = subprocess.run(["pgrep", "-x", name], capture_output=True, text=True).stdout.split()
    return out[0] if out else None


def snap(p):
    ps = subprocess.run(["ps", "-o", "cputime=,rss=", "-p", p], capture_output=True, text=True).stdout.split()
    if len(ps) < 2:
        return None
    t = 0.0
    for part in ps[0].split(":"):
        t = t * 60 + float(part)
    fp = subprocess.run(["footprint", "-p", p], capture_output=True, text=True).stdout
    m = re.search(r"phys_footprint:\s+([\d.]+)\s+(KB|MB|GB)", fp)
    mb = float(m.group(1)) / {"KB": 1024, "MB": 1, "GB": 1 / 1024}[m.group(2)] if m else float("nan")
    return t, int(ps[1]) / 1024, mb


def stop_all():
    subprocess.run(["pkill", "-x", "PipCore"]); subprocess.run(["pkill", "-x", "Pip"]); time.sleep(1)


def measure(label, name, secs):
    p = pid(name)
    if not p:
        print(f"{label:<30} FAILED: not running (permissions? see ~/Library/Application Support/SkimaRecorder/recorder.log)"); return
    last, lt, rows = snap(p), time.time(), []
    for _ in range(secs):
        time.sleep(1)
        cur, now = snap(p), time.time()
        if not cur:
            break
        rows.append((cur[2], cur[1], (cur[0] - last[0]) / (now - lt) * 100)); last, lt = cur, now
    if not rows:
        print(f"{label:<30} FAILED: exited early (permissions?)"); return
    fp, rss, cpu = ([r[i] for r in rows] for i in range(3))
    print(f"{label:<30} MEMORY avg {sum(fp)/len(fp):5.1f} MB  max {max(fp):5.1f} MB | CPU avg {sum(cpu)/len(cpu):5.1f}%  max {max(cpu):5.1f}% | (RSS max {max(rss):.0f} MB)")


stop_all()
subprocess.run(["open", "-n", APP]); time.sleep(5)
measure("agent, idle (always running)", "Pip", 10)
subprocess.run(["open", "-n", CORE, "--args", "--cmd", "show"]); time.sleep(5)
measure("core, window open", "PipCore", 10)
stop_all()
subprocess.run(["open", "-n", CORE, "--args", "--bench", str(N)]); time.sleep(5)
measure(f"core, recording ({N}s)", "PipCore", max(5, N - 7))
stop_all()
