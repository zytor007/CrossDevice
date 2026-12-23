#!/usr/bin/env python3
"""Measure isolated GTK soak samples. Report complete and interrupted runs separately."""

import argparse
import json
import math
from pathlib import Path
from statistics import median


def stats(values):
    data = sorted(values)
    if not data:
        return {"n": 0}
    return {
        "n": len(data),
        "median": round(median(data), 3),
        "p95": round(data[math.ceil(len(data) * 0.95) - 1], 3),
        "max": round(data[-1], 3),
    }


def window(samples):
    idle = [s for s in samples if s["phase"] == "idle"]
    return {
        "cycles": [idle[0]["cycle"], idle[-1]["cycle"]],
        **{
            key.removesuffix("_kib") + "_mib": stats(s[key] / 1024 for s in idle)
            for key in ("rss_kib", "RssAnon", "RssFile", "RssShmem")
        },
        **{
            key + "_ms": stats(t for s in samples for t in s[key + "_delays_ms"])
            for key in ("pending", "remote", "input")
        },
        "sampling_ms": stats(s["sampling_us"] / 1000 for s in samples),
        "objects": stats(s["objects"] for s in idle),
        "fds": stats(s["fds"] for s in idle),
        "children": stats(s["children"] for s in idle),
    }


def summarize(lines, group):
    samples = []
    reported = None
    cleaned = False
    for line in lines:
        if line.startswith('{"cycle":'):
            samples.append(json.loads(line))
        elif line.startswith("PASS ·") and "two UDP rebinds" in line:
            reported = int(line.split()[2])
        elif line.startswith("PASS ·") and "profiles removed" in line:
            cleaned = True
    if (
        not samples
        or samples[0]["phase"] != "start"
        or samples[0]["cycle"] != 0
        or group < 1
    ):
        raise ValueError("Need a start sample and a positive group size")
    start, *rows = samples
    for i, s in enumerate(rows):
        if (
            s["cycle"] != 1 + i // 3
            or s["phase"] != ("background", "control", "idle")[i % 3]
            or s["pid"] != start["pid"]
            or s["elapsed_s"] < samples[i]["elapsed_s"]
        ):
            raise ValueError("Missing, reordered or mixed GTK samples")
    n = len(rows) // 3
    if not n:
        raise ValueError("No complete cycles")
    complete = rows[: n * 3]
    end = complete[-1]
    return {
        "passed": reported == n and cleaned and len(rows) == len(complete),
        "completed_cycles": n,
        "partial_samples": len(rows) - len(complete),
        "elapsed_s": end["elapsed_s"],
        "wall_s": round(end["wall_s"] - start["wall_s"], 3),
        "process_cpu_s": round(end["cpu_s"] - start["cpu_s"], 3),
        "sampling_cpu_s": round(
            sum(s["sampling_us"] for s in [start, *complete]) / 1e6, 4
        ),
        "first_30": window(complete[:90]),
        "last_30": window(complete[-90:]),
        "total": window(complete),
        "groups": [
            window(complete[i : i + 3 * group])
            for i in range(0, len(complete), 3 * group)
        ],
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("log", type=Path)
    parser.add_argument("--group", type=int, default=100)
    args = parser.parse_args()
    with args.log.open(encoding="utf-8") as f:
        print(json.dumps(summarize(f, args.group), indent=2))
