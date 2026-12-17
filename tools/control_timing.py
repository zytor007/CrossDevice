#!/usr/bin/env python3
"""Summarize same-host CROSSDEVICE_TRACE_MOVE logs from --busy-control."""

import argparse
import json
import math
from pathlib import Path
import re

STAGES = ("stdin", "dispatch", "write", "queued", "read", "routed")


def summarize(log):
    # The probe has one move outstanding. The rejected input after take-back
    # has no write/read and must never shift later samples by one position.
    rows = []
    totals = []
    pending = {}
    for line in log.splitlines():
        match = re.fullmatch(r"move_us (\w+) (\d+)", line)
        if match:
            stage, stamp = match.groups()
            if stage == "stdin":
                pending.clear()
            pending[stage] = int(stamp)
            if stage == "routed":
                if set(pending) != set(STAGES):
                    raise ValueError("Incomplete trace or multiple outstanding moves")
                rows.append([pending[s] for s in STAGES])
        elif line.startswith('{"attachment_moves_ms":'):
            totals.extend(json.loads(line)["attachment_moves_ms"])
    if len(rows) != len(totals) or not totals:
        raise ValueError("Use complete sequential --busy-control traces only")

    def stats(values):
        values = sorted(values)
        return {
            **{
                f"p{p}": round(values[math.ceil(p * len(values) / 100) - 1], 3)
                for p in (50, 95, 99)
            },
            "max": round(values[-1], 3),
        }

    # read can race the sender's return from write_all on a fast loopback.
    # Measure the combined span from start of write as well as write itself.
    return {
        "moves": len(rows),
        "total_ms": stats(totals),
        **{
            f"{STAGES[i]}_to_{STAGES[j]}_ms": stats((r[j] - r[i]) / 1000 for r in rows)
            for i, j in ((0, 1), (1, 2), (2, 3), (2, 4), (4, 5))
        },
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    print(json.dumps(summarize(parser.parse_args().trace.read_text()), indent=2))
