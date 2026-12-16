#!/usr/bin/env python3
"""Opt-in loopback checks for capacity, persistent inboxes and compatibility."""

import argparse
from contextlib import ExitStack
import json
import os
from pathlib import Path
import shutil
import signal
import sys
from time import monotonic
from tempfile import TemporaryDirectory

from interop import Device, LARGE, SMALL, Worker, check, digest, pair, read, transfer


def loopback(stack, program):
    root = Path(stack.enter_context(TemporaryDirectory(prefix="cd-limit-")))
    worker = Worker(program.resolve(), root)
    stack.callback(worker.close)
    return Device(worker.run, "127.0.0.1", "127.0.0.1"), worker, root


def low_space(stack, mount, sender, receiver, a, b, target):
    """Exercise an existing small filesystem without filling or resizing it."""
    free = shutil.disk_usage(mount).free
    check(1024**2 <= free <= 128 * 1024**2, "Use a dedicated 1–128 MiB test mount")
    receiver.inbox = Path(stack.enter_context(TemporaryDirectory(dir=mount)))
    source = sender.files[LARGE]
    with source.open("r+b") as fixture:
        fixture.truncate(free + 1024**2)
    sender.start("send", b.listen(), b.fp, str(source))
    for helper in (receiver, sender):
        first = read(helper.events)
        check(
            first.get("event") == "error"
            and "insufficient disk space" in first["message"],
            "Expected a disk space rejection before any progress",
        )
        helper.end(False)
    b.verify()
    check(
        not list((target / "profile" / "resume-v1").glob("inc-*")),
        "Empty reservation left behind",
    )
    transfer(a, b, SMALL)
    print(
        "PASS · insufficient space rejected before first block, subsequent small file saved"
    )
    if free < 16 * 1024**2 or receiver.inbox.stat().st_dev == target.stat().st_dev:
        print("SKIP · resume needs a separate volume with at least 16 MiB free")
        return

    # The inbox only needs one copy. Keep the staging data on the profile volume.
    size = min(free * 5 // 8, 64 * 1024**2)
    with source.open("r+b") as fixture:
        fixture.truncate(size)
    alias = "跨卷续传.bin"
    transfer(a, b, LARGE, alias, failure="interrupt")
    transfer(a, b, LARGE, alias)
    check(
        not list((target / "profile" / "resume-v1").glob("inc-*")),
        "Incoming checkpoint left behind after cross-volume resume",
    )
    print(
        f"PASS · cross-volume resume and cleanup, {size} B on {free} B initially free"
    )


def crash_receiver(sender, receiver, a, b, roots, mode):
    """Kill only our isolated inbox after the first durable block, then reuse its port."""
    source = sender.files[LARGE]
    block = 1024**2
    with source.open("r+b") as fixture:
        fixture.seek(64 * block - 4)
        fixture.write(b"tail")
    expected = digest(source)
    endpoint = b.listen()
    sender.start("send", endpoint, b.fp, str(source))
    first = sender.event("progress")
    check(first["bytes"] == 0 and first["task"], "Missing new transfer task")
    check(sender.event("progress")["bytes"] == block, "First block not confirmed")
    if mode == "stall":
        receiver.child.send_signal(signal.SIGSTOP)
    else:
        receiver.child.kill()
        receiver.end(False)
    started = monotonic()
    try:
        wait = sender.event("waiting")
        delay = monotonic() - started
        check(
            4 <= delay < 15 and sender.child.poll() is None, "Late or premature warning"
        )
        check(
            wait["task"] == first["task"]
            and block <= wait["bytes"] <= wait["total"] == expected[0],
            "Wrong waiting task",
        )
        print(f"  waiting after {delay:.2f}s at {wait['bytes']} B", flush=True)
    finally:
        if mode == "stall":
            receiver.child.send_signal(signal.SIGCONT)
    if mode == "stall":
        check(
            a.call("done", "sent", b.fp) == expected[0], "No sender receipt after stall"
        )
        check(
            b.call("done", "received", a.fp) == expected[0],
            "No receiver receipt after stall",
        )
        b.saved[LARGE] = expected
        b.verify()
        print(
            f"PASS · temporary stall recovered without restart, both receipts, SHA-256 {expected[1]}"
        )
        return
    if mode == "cancel":
        sender.child.stdin.close()
    error = sender.event("error", "waiting")
    check(error["event"] == "error", "Repeated warning without progress")
    sender.end(False)
    elapsed = monotonic() - started
    if mode == "cancel":
        check(
            "workspace closed" in error["message"] and elapsed - delay < 3,
            "Slow cancellation",
        )
    print(f"  sender stopped in {elapsed:.2f}s: {error['message']}", flush=True)
    b.verify()
    a.trust(b)
    b.trust(a)
    receiver.start("receive", endpoint, str(receiver.inbox))
    check(receiver.event("listening")["address"] == endpoint, "Port changed")
    sender.start("send", endpoint, b.fp, str(source))
    offset = None
    last = 0
    while last < expected[0]:
        progress = sender.event("progress")
        done, total = progress["bytes"], progress["total"]
        rate, eta = progress["rate"], progress["eta"]
        check(
            progress["task"] == first["task"] and total == expected[0], "Task changed"
        )
        check(last < done <= total, "Progress did not advance")
        if offset is None:
            offset = done
            check(done % block == 0 and done < total, "Invalid resume offset")
            check(rate == 0 and eta is None, "Stale speed estimate after restart")
        check(
            rate >= 0 and eta == ((total - done + rate - 1) // rate if rate else None),
            "Invalid speed or ETA",
        )
        last = done
    check(a.call("done", "sent", b.fp) == expected[0], "Sender receipt")
    check(b.call("done", "received", a.fp) == expected[0], "Receiver receipt")
    b.saved[LARGE] = expected
    b.verify()
    for root in roots:
        check(not any((root / "profile" / "resume-v1").iterdir()), "Stale checkpoint")
    print(
        f"PASS · killed receiver, reused UDP port, resumed at {offset} B, final rate {rate} B/s, ETA {eta}, SHA-256 {expected[1]}"
    )


def resource_sample(pid, roots):
    """Only inspect our own inbox child and the two temporary profiles."""
    proc = Path("/proc") / str(pid)
    # /proc/<pid>/stat starts with pid, (comm), state. comm may contain spaces.
    fields = (proc / "stat").read_text().rsplit(")", 1)[1].split()
    handles = set()
    fds = list((proc / "fd").iterdir())
    for fd in fds:
        try:
            handles.add(os.readlink(fd))
        except FileNotFoundError:
            continue  # A transfer socket may close between listing and readlink.
    udp = 0
    for proto in ("udp", "udp6"):
        table = proc / "net" / proto
        if table.exists():
            udp += sum(
                "socket:[" + row.split()[9] + "]" in handles
                for row in table.read_text().splitlines()[1:]
            )
    children = set()
    for entry in (proc / "task").glob("*/children"):
        try:
            children.update(entry.read_text().split())
        except FileNotFoundError:
            continue
    disk_bytes = 0
    for root in roots:
        for file in root.rglob("*"):
            try:
                disk_bytes += file.stat().st_blocks * 512
            except FileNotFoundError:
                continue
    return dict(
        rss_kib=int(fields[21]) * os.sysconf("SC_PAGE_SIZE") // 1024,
        cpu_s=round((int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK"), 3),
        fds=len(fds),
        udp=udp,
        children=len(children),
        disk_bytes=disk_bytes,
    )


def batch(count, sender, receiver, a, b, roots=None):
    """Keep one inbox running over many connections, conflicts and restarts of the sender."""
    started = monotonic()
    previous_rebinds = receiver.rebound
    receiver.start("serve", "127.0.0.1:0", str(receiver.inbox))
    endpoint = receiver.event("listening")["address"]
    expected = digest(sender.files[SMALL])
    next_sample = 0.0

    def sample(completed):
        nonlocal next_sample
        now = monotonic() - started
        if roots and (now >= next_sample or completed == count):
            row = resource_sample(receiver.child.pid, roots)
            print(
                json.dumps(dict(elapsed_s=round(now, 3), completed=completed, **row)),
                flush=True,
            )
            next_sample = now + 1.0

    sample(0)
    for i in range(count):
        name = f"批量 {i:05}.txt"
        if i % 10 == 0 and i:
            last = f"批量 {i - 1:05}.txt"
            a.call("send", endpoint, b.fp, SMALL, last, False)
            a.call("done", "error", "already exists")
            check(
                "already exists" in receiver.event("error")["message"],
                "Missing conflict",
            )
        a.call("send", endpoint, b.fp, SMALL, name, False)
        check(a.call("done", "sent", b.fp) == expected[0], "Sender receipt")
        saved = receiver.event("received")
        check(
            saved["fingerprint"] == a.fp
            and saved["bytes"] == expected[0]
            and Path(saved["path"]).name == name,
            "Inbox receipt",
        )
        b.saved[name] = expected
        sample(i + 1)
    b.verify()
    receiver.child.stdin.close()
    check("workspace closed" in receiver.event("error")["message"], "Expected shutdown")
    receiver.end(False)
    check(receiver.rebound == previous_rebinds + 1, "Missing inbox rebind check")
    print(
        f"PASS · one listener, {count} files, {(count - 1) // 10} conflicts, all digests and UDP rebind"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", type=Path, required=True)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--previous", type=Path, help="Older cd-peer from this protocol")
    mode.add_argument(
        "--limit",
        action="store_true",
        help="Requires 14 GiB free in the temp directory",
    )
    mode.add_argument(
        "--small-volume", type=Path, help="Dedicated 1–128 MiB test filesystem"
    )
    mode.add_argument(
        "--crash-receiver",
        action="store_true",
        help="Kill the isolated test inbox after 1 MiB and resume on its port",
    )
    mode.add_argument(
        "--stall-receiver",
        action="store_true",
        help="Pause our Unix inbox until the stall warning, then continue the same connection",
    )
    mode.add_argument(
        "--cancel-stalled",
        action="store_true",
        help="Cancel on the first stall warning and retry after a receiver crash",
    )
    mode.add_argument(
        "--batch", type=int, help="Send N files through one persistent inbox"
    )
    parser.add_argument(
        "--resources",
        action="store_true",
        help="Sample the Linux inbox and test directories during --batch",
    )
    args = parser.parse_args()
    if args.stall_receiver and not hasattr(signal, "SIGSTOP"):
        parser.error("--stall-receiver requires Unix signals")
    if args.resources and (
        not args.batch
        or not sys.platform.startswith("linux")
        or not Path("/proc/self/stat").exists()
    ):
        parser.error("--resources requires --batch and a Linux procfs")
    if args.batch is not None and args.batch < 1:
        parser.error("--batch must be positive")
    with ExitStack() as stack:
        a, worker, source = loopback(stack, args.peer)
        b, receiver, target = loopback(stack, args.previous or args.peer)
        pair(a, b, "accept")
        if args.batch:
            roots = (source, target) if args.resources else None
            batch(args.batch, worker, receiver, a, b, roots)
            if roots:
                stack.close()
                check(
                    all(not root.exists() for root in roots), "Temporary data remains"
                )
                print("PASS · both temporary directories removed")
            return
        if args.small_volume:
            low_space(stack, args.small_volume, worker, receiver, a, b, target)
            return
        if args.crash_receiver or args.stall_receiver or args.cancel_stalled:
            scenario = (
                "stall"
                if args.stall_receiver
                else "cancel"
                if args.cancel_stalled
                else "crash"
            )
            crash_receiver(worker, receiver, a, b, (source, target), scenario)
            return
        if args.previous:
            transfer(a, b, LARGE)
            transfer(b, a, LARGE)
            print("PASS · both directions with earlier peer")
            return

        check(shutil.disk_usage(source).free >= 14 * 1024**3, "Need 14 GiB free")
        limit = 4 * 1024**3
        path = worker.files[LARGE]
        # Distinct markers throughout the file catch reordered blocks.
        with path.open("wb") as fixture:
            for index in range(4096):
                fixture.seek(index * 1024**2)
                fixture.write(index.to_bytes(4, "little"))
            fixture.truncate(limit + 1)
        worker.start("send", "127.0.0.1:1", b.fp, str(path))
        check("4 GiB" in worker.event("error")["message"], "Oversize offer accepted")
        worker.end(False)
        print("4 GiB + 1 B rejected before connecting", flush=True)
        with path.open("r+b") as fixture:
            fixture.truncate(limit)
        transfer(a, b, LARGE, failure="interrupt")
        a.trust(b)
        b.trust(a)
        transfer(a, b, LARGE)
        for root in (source, target):
            check(
                not any((root / "profile" / "resume-v1").iterdir()),
                "Checkpoint left behind",
            )
        print("PASS · 4 GiB, both receipts, matching SHA-256 and checkpoint cleanup")


if __name__ == "__main__":
    main()
