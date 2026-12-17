#!/usr/bin/env python3
"""Measure app-only pointer updates through two temporary loopback peers."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
import heapq
import json
import math
from pathlib import Path
import select
import socket
from threading import Event
from time import monotonic

from interop import check, pair
from transfer_check import loopback


@contextmanager
def delayed(address, outage):
    """Add deterministic one-way jitter and one short outage on loopback only."""
    host, port = address.rsplit(":", 1)
    check(host == "127.0.0.1", "Only loopback is allowed")
    server = (host, int(port))
    stop = Event()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((host, 0))

        def relay():
            client = None
            queue = []
            count = skipped = 0
            resume = 0
            while not stop.is_set():
                now = monotonic()
                if outage.is_set():
                    resume = now + 0.2
                    outage.clear()
                while queue and queue[0][0] <= now:
                    _, _, data, target = heapq.heappop(queue)
                    sock.sendto(data, target)
                wait = max(0, queue[0][0] - now) if queue else 0.05
                if not select.select([sock], [], [], wait)[0]:
                    continue
                data, source = sock.recvfrom(65535)
                if source[0] != host:
                    continue
                if client is None:
                    client = source
                if source not in (client, server):
                    continue
                if monotonic() < resume:
                    skipped += 1
                    continue
                target = client if source == server else server
                due = monotonic() + (20 + count * 7 % 16) / 1000
                heapq.heappush(queue, (due, count, data, target))
                count += 1
            return skipped

        with ThreadPoolExecutor(max_workers=1) as pool:
            worker = pool.submit(relay)
            try:
                yield f"{host}:{sock.getsockname()[1]}"
            finally:
                stop.set()
            dropped = worker.result()
            check(dropped > 0, "Outage did not drop traffic")
            print(f"PASS · simulated outage dropped {dropped} packets")


def run(program, jitter):
    with ExitStack() as stack:
        a, sender, _ = loopback(stack, program)
        b, receiver, _ = loopback(stack, program)
        pair(a, b, "accept")
        endpoint = b.call("control-listen", "127.0.0.1:0", a.fp)
        outage = Event()
        if jitter:
            endpoint = stack.enter_context(delayed(endpoint, outage))
        a.call("control", endpoint, b.fp)

        def phase(name, serial):
            for device in (a, b):
                device.call("phase", name, serial)

        phase("local", 0)
        a.call("answer", "handoff")
        phase("pending", 1)
        b.call("answer", "accept 1")
        phase("remote", 1)
        times = []
        for i in range(256):
            if jitter and i == 128:
                outage.set()
            start = monotonic()
            a.call("answer", f"move {i} {65535 - i}")
            event = receiver.event("input")
            times.append((monotonic() - start) * 1000)
            check(
                event["serial"] == 1
                and event["input"] == {"Move": dict(x=i, y=65535 - i)},
                "Stale position",
            )
        samples = sorted(times)
        print(
            json.dumps(
                {
                    "jitter": jitter,
                    "samples": len(times),
                    **{
                        f"p{p}_ms": round(
                            samples[math.ceil(p * len(times) / 100) - 1], 3
                        )
                        for p in (50, 95, 99, 100)
                    },
                    "ms": [round(x, 3) for x in times],
                }
            )
        )
        # A click must observe the last position even when moves are coalesced.
        count = 4096
        commands = "".join(f"move {i} {i}\n" for i in range(count)) + "click left\n"
        start = monotonic()
        sender.child.stdin.write(commands.encode("ascii"))
        sender.child.stdin.flush()
        previous = -1
        received = 0
        while True:
            event = receiver.event("input")
            check(event["serial"] == 1, "Wrong grant")
            value = event["input"]
            if "Click" in value:
                check(previous == count - 1, "Click before the final position")
                break
            point = value["Move"]
            check(previous < point["x"] == point["y"], "Out-of-order position")
            previous = point["x"]
            received += 1
        burst = monotonic() - start
        start = monotonic()
        b.call("answer", "take")
        b.call("phase", "local", 1)
        local = monotonic() - start
        a.call("phase", "local", 1)
        both = monotonic() - start
        a.call("answer", "move 0 0")
        sender.event("ignored")
        a.call("answer", "handoff")
        phase("pending", 2)
        b.call("answer", "accept 1")
        receiver.event("ignored")
        b.call("answer", "reject 2")
        phase("local", 2)
        a.call("answer", "quit")
        for helper in (sender, receiver):
            helper.end(True)
        print(
            f"PASS · {received}/{count} moves, click after {burst * 1000:.2f} ms, take local {local * 1000:.2f} ms, both {both * 1000:.2f} ms"
        )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", type=Path, required=True)
    parser.add_argument(
        "--jitter",
        action="store_true",
        help="Delay datagrams 20–35 ms with a 200 ms interruption",
    )
    args = parser.parse_args()
    run(args.peer, args.jitter)
