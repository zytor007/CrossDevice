#!/usr/bin/env python3
"""Opt-in loopback checks for capacity, persistent inboxes and compatibility."""

import argparse
import copy
import math
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, ExitStack
import json
import os
from pathlib import Path
import shutil
import signal
import sys
from threading import Event
from time import monotonic, sleep, thread_time
from tempfile import TemporaryDirectory, TemporaryFile

from interop import Device, LARGE, SMALL, Worker, check, digest, pair, read, transfer


def loopback(stack, program):
    root = Path(stack.enter_context(TemporaryDirectory(prefix="cd-limit-")))
    worker = Worker(program.resolve(), root)
    stack.callback(worker.close)
    return Device(worker.run, "127.0.0.1", "127.0.0.1"), worker, root


def storage_changes(peer, kind):
    """Change only the private source or inbox after transfer negotiation."""
    with ExitStack() as stack:
        a, sender, source = loopback(stack, peer)
        b, receiver, target = loopback(stack, peer)
        pair(a, b, "accept")
        path = sender.files[LARGE]
        alias = kind + ".bin"
        with path.open("r+b") as file:
            original = file.read(4)
            file.truncate(64 * 1024**2)
        expected = digest(path)
        mode = receiver.inbox.stat().st_mode & 0o777
        sender.start("send", b.listen(), b.fp, str(path), "--as", alias)
        first = sender.event("progress")
        check(first["task"] and first["bytes"] == 0, "Missing initial task")
        try:
            try:
                receiver.child.send_signal(signal.SIGSTOP)
                if kind == "permission":
                    receiver.inbox.chmod(0o500)
                    check(
                        not os.access(receiver.inbox, os.W_OK), "Run as a non-root user"
                    )
                elif kind == "replace":
                    replacement = source / "replacement"
                    shutil.copy2(path, replacement)
                    replacement.replace(path)
                else:
                    with path.open("r+b") as file:
                        file.write(b"test")
            finally:
                receiver.child.send_signal(signal.SIGCONT)
            sent = sender.event("error")
            sender.end(False)
            received = receiver.event("error")
            receiver.end(False)
            if kind == "permission":
                check(
                    "os error 13" in received["message"], "Expected permission failure"
                )
            else:
                check("source changed" in sent["message"], "Source change not detected")
        finally:
            receiver.inbox.chmod(mode)
        b.verify()
        if kind == "overwrite":
            # A changed digest must not be adopted by the interrupted task.
            sender.start("send", "127.0.0.1:1", b.fp, str(path), "--as", alias)
            a.call("done", "error", "source changed since interruption")
            with path.open("r+b") as file:
                file.write(original)
        check(digest(path) == expected, "Source not restored")
        transfer(a, b, LARGE, alias)
        check(not checkpoint_count((source, target)), "Incomplete recovery")
        print(f"PASS · {kind} stopped the transfer, original content recovered")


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
        first = helper.event("error", "progress", "receiving")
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

    # Reserve space only on the explicitly selected, bounded test mount.
    if hasattr(os, "posix_fallocate") and hasattr(signal, "SIGSTOP"):
        # Keep the first verified file. Use a second, block-aligned fixture
        # that fits on the remaining volume before competing for its space.
        block = 1024**2
        available = shutil.disk_usage(mount).free
        size = min(16 * block, available // (2 * block) * block)
        check(size >= 2 * block, "Too little remaining space for the late test")
        with source.open("r+b") as fixture:
            fixture.truncate(size)
        late_space(mount, sender, receiver, a, b, target, size)


def late_space(mount, sender, receiver, a, b, target, size):
    """Let preflight pass, then make final commit fail on the isolated inbox volume."""
    alias = "保存前空间下降.bin"
    path = sender.files[LARGE]
    expected = digest(path)
    address = b.listen()
    sender.start("send", address, b.fp, str(path), "--as", alias)
    first = sender.event("progress")
    check(first["bytes"] == 0 and first["task"], "Missing initial progress")
    with TemporaryFile(dir=mount) as reservation:
        receiver.child.send_signal(signal.SIGSTOP)
        try:
            free = shutil.disk_usage(mount).free
            check(size <= free <= 128 * 1024**2, "Volume size changed")
            os.posix_fallocate(reservation.fileno(), 0, free - size // 2)
            remaining = shutil.disk_usage(mount).free
            check(0 < remaining < size, "Could not simulate capacity drop")
        finally:
            receiver.child.send_signal(signal.SIGCONT)
        for helper in (sender, receiver):
            check(
                "insufficient disk space" in helper.event("error")["message"],
                "Expected late space rejection",
            )
            helper.end(False)
        b.verify()
        partials = list((target / "profile" / "resume-v1").glob("inc-*"))
        check(
            len(partials) == 1 and partials[0].stat().st_size == size,
            "Missing complete checkpoint",
        )
    sender.start("send", b.listen(), b.fp, str(path), "--as", alias)
    resume = sender.event("progress")
    check(
        resume["task"] == first["task"] and resume["bytes"] == size,
        "Lost completed blocks",
    )
    check(a.call("done", "sent", b.fp) == size, "Sender receipt")
    check(b.call("done", "received", a.fp) == size, "Receiver receipt")
    b.saved[alias] = expected
    b.verify()
    check(not partials[0].exists(), "Retained incoming checkpoint after commit")
    print(
        f"PASS · available space dropped to {remaining} B after preflight, {size} B resumed at commit, SHA-256 {expected[1]}"
    )


def duplex_control(stack, source_a, source_b, a, b):
    """Use both profiles concurrently for file streams and a separate app grant."""

    def isolated(worker):
        w = copy.copy(worker)
        stack.callback(w.close)
        return w

    send_a, send_b, recv_a, recv_b = map(
        isolated, (source_a, source_b, source_a, source_b)
    )
    sizes = []
    for side, worker in enumerate((source_a, source_b)):
        with worker.files[LARGE].open("r+b") as fixture:
            fixture.truncate(256 * 1024**2 + side)
        sizes.append(digest(worker.files[LARGE]))
    a.call("control", b.call("control-listen", "127.0.0.1:0", a.fp), b.fp)

    def phase(name, id):
        a.call("phase", name, id)
        b.call("phase", name, id)

    phase("local", 0)
    a.call("answer", "handoff")
    phase("pending", 1)
    b.call("answer", "accept 1")
    phase("remote", 1)
    begin = monotonic()
    for send, recv, peer in ((send_a, recv_b, b), (send_b, recv_a, a)):
        recv.start("receive", "127.0.0.1:0", str(recv.inbox))
        addr = recv.event("listening")["address"]
        send.start("send", addr, peer.fp, str(send.files[LARGE]))
    for send in (send_a, send_b):
        while send.event("progress")["bytes"] < 1048576:
            pass
    ms = []
    for i in range(128):
        t = monotonic()
        a.call("answer", f"move {i} {65535 - i}")
        e = source_b.event("input")
        ms.append(round(1000 * (monotonic() - t), 3))
        check(
            e["serial"] == 1 and e["input"] == {"Move": {"x": i, "y": 65535 - i}},
            "unexpected position",
        )
    t = monotonic()
    b.call("answer", "take")
    b.call("phase", "local", 1)
    local = monotonic() - t
    a.call("phase", "local", 1)
    both = monotonic() - t
    for rec in [recv_a, recv_b]:
        check(not (rec.inbox / LARGE).exists(), "file finished before take")
    a.call("answer", "move 2 4")
    source_a.event("ignored")
    a.call("answer", "quit")
    for worker in [source_a, source_b]:
        worker.end(True)
    for send, recv, sender, peer, expected in (
        (send_a, recv_b, a, b, sizes[0]),
        (send_b, recv_a, b, a, sizes[1]),
    ):
        check(send.run("done", "sent", peer.fp) == expected[0], "sender")
        check(recv.run("done", "received", sender.fp) == expected[0], "receiver")
        peer.saved[LARGE] = expected
    elapsed = monotonic() - begin
    a.verify()
    b.verify()
    print(
        json.dumps(
            {
                "ms": ms,
                "bytes": [d[0] for d in sizes],
                "duration": round(elapsed, 3),
                **{
                    f"p{k}": sorted(ms)[math.ceil(len(ms) * k / 100) - 1]
                    for k in [50, 95, 99, 100]
                },
                "take_local_ms": round(local * 1000, 3),
                "take_both_ms": round(both * 1000, 3),
            }
        )
    )
    print(
        "PASS: concurrent bidirectional transfers, both receipts and SHA-256, application-only motion, take-back and delayed input rejection"
    )


def busy_control(sender, receiver, a, b):
    """Exercise an app-only handoff while a file occupies another QUIC stream."""
    path = sender.files[LARGE]
    with path.open("r+b") as fixture:
        fixture.truncate(128 * 1024**2)
    expected = digest(path)
    address = b.call(
        "control-listen", "127.0.0.1:0", a.fp, "--inbox", str(receiver.inbox)
    )
    a.call("control", address, b.fp)

    def phase(name, serial):
        for device in (a, b):
            device.call("phase", name, serial)

    phase("local", 0)
    a.call("answer", "handoff")
    phase("pending", 1)
    b.call("answer", "accept 1")
    phase("remote", 1)
    a.call("answer", f"file {path}")
    start = monotonic()
    latencies = []
    # Probe the first half of the transfer, including rapid reversals, before take-back.
    # The receiver stages to a private named file on this local test volume.
    for i in range(64):
        target = 1 + i * 1024**2
        while not any(
            p.stat().st_size >= target
            for p in receiver.inbox.iterdir()
            if p.name != path.name
        ):
            check(
                monotonic() - start < 60 and not (receiver.inbox / path.name).exists(),
                "No transfer in progress",
            )
            sleep(0.001)
        x = 65535 - i if i % 2 else i
        tick = monotonic()
        a.call("answer", f"move {x} {65535 - x}")
        event = receiver.event("input")
        check(
            event["serial"] == 1 and event["input"]["Move"] == dict(x=x, y=65535 - x),
            "Wrong point",
        )
        latencies.append(monotonic() - tick)
    tick = monotonic()
    b.call("answer", "take")
    phase("local", 1)
    elapsed = monotonic() - tick
    check(not (receiver.inbox / path.name).exists(), "File finished before take-back")
    a.call("answer", "move 2 3")
    sender.event("ignored")
    a.call("answer", "handoff")
    phase("pending", 2)
    b.call("answer", "accept 1")
    receiver.event("ignored")
    b.call("answer", "reject 2")
    phase("local", 2)
    for helper, kind, fp in ((sender, "sent", b.fp), (receiver, "received", a.fp)):
        saved = helper.event(kind)
        check(
            saved["bytes"] == expected[0] and saved["fingerprint"] == fp,
            "Wrong attachment receipt",
        )
    duration = monotonic() - start
    b.saved[LARGE] = expected
    b.verify()
    a.call("answer", "handoff")
    phase("pending", 3)
    b.call("answer", "accept 3")
    phase("remote", 3)
    a.call("answer", "take")
    phase("local", 3)
    a.call("answer", "quit")
    for helper in (sender, receiver):
        helper.end(True)
    print(
        json.dumps(
            {
                "attachment_moves_ms": [round(v * 1000, 3) for v in latencies],
                "take_ms": round(elapsed * 1000, 3),
            }
        )
    )
    print(
        f"PASS · 128 MiB in {duration:.3f}s, {len(latencies)} moves max {max(latencies) * 1000:.2f} ms, take-back {elapsed * 1000:.2f} ms, old approval ignored, SHA-256 {expected[1]}"
    )


def cancel_hash(sender, receiver, a, b, source):
    """A cancelled initial scan must not leave a resumable-looking task."""
    file = sender.files[LARGE]
    with file.open("r+b") as fixture:
        fixture.truncate(256 * 1024**2)
    addr = b.listen()
    sender.start("send", addr, b.fp, str(file))
    while True:
        ev = read(sender.events)
        check(ev["event"] == "preparing", "Expected source preparation")
        if ev["phase"] == "hashing" and ev["bytes"] < ev["total"]:
            break
    start = monotonic()
    sender.child.stdin.close()
    check("workspace closed" in sender.event("error")["message"], "Not cancelled")
    sender.end(False)
    elapsed = monotonic() - start
    check(
        not list((source / "profile" / "resume-v1").glob("out-*")),
        "Empty reservation after cancellation",
    )
    check(not list(receiver.inbox.iterdir()), "Premature delivery")
    sender.start("send", addr, b.fp, str(file))
    expected = digest(file)
    check(a.call("done", "sent", b.fp) == expected[0], "Sender receipt")
    check(b.call("done", "received", a.fp) == expected[0], "Receiver receipt")
    b.saved[LARGE] = expected
    b.verify()
    print(
        f"PASS · 256 MiB hash cancelled in {elapsed:.4f}s, no reservation, manual retry and both receipts, SHA-256 {expected[1]}"
    )


def slow_start(sender, receiver, a, b):
    """Hold our own inbox before the handshake. No data has been sent yet."""
    address = b.listen()
    source = sender.files[LARGE]
    expected = digest(source)
    receiver.child.send_signal(signal.SIGSTOP)
    try:
        started = monotonic()
        sender.start("send", address, b.fp, str(source))
        phases = []
        hashed = -1
        connecting = None
        while True:
            event = read(sender.events)
            check(event["event"] == "preparing", "Unexpected transfer before connect")
            phase = event["phase"]
            elapsed = monotonic() - started
            if not phases or phases[-1] != phase:
                phases.append(phase)
                print(f"  {phase} at {elapsed:.3f}s", flush=True)
            if phase == "hashing":
                check(
                    hashed < event["bytes"] <= event["total"] == expected[0],
                    "Invalid hash progress",
                )
                hashed = event["bytes"]
            if event.get("delayed"):
                check(
                    phase == "connecting"
                    and connecting is not None
                    and 4.8 <= elapsed - connecting < 12,
                    "Wrong warning",
                )
                print(f"  connection warning after {elapsed - connecting:.3f}s")
                break
            if phase == "connecting":
                connecting = elapsed
        check(
            phases == ["scanning", "hashing", "connecting"] and hashed == expected[0],
            "Missing preparation stage",
        )
    finally:
        receiver.child.send_signal(signal.SIGCONT)
    check(
        read(sender.events).get("phase") == "negotiating",
        "Repeated or missing notification",
    )
    first = sender.event("progress")
    check(
        first["bytes"] == first["rate"] == 0 and first["eta"] is None,
        "Preparation counted toward transfer",
    )
    check(a.call("done", "sent", b.fp) == expected[0], "Sender receipt")
    check(b.call("done", "received", a.fp) == expected[0], "Receiver receipt")
    b.saved[LARGE] = expected
    b.verify()
    print("PASS · slow start, one warning, fresh meter, both receipts and SHA-256")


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


def process_sample(pid):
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
    return dict(
        rss_kib=int(fields[21]) * os.sysconf("SC_PAGE_SIZE") // 1024,
        cpu_s=round((int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK"), 3),
        fds=len(fds),
        udp=udp,
        children=len(children),
        open_temp_files=sum(os.path.basename(h).startswith(".tmp") for h in handles),
    )


def checkpoint_count(roots):
    checkpoints = 0
    for root in roots:
        try:
            with os.scandir(root / "profile" / "resume-v1") as entries:
                checkpoints += sum(1 for _ in entries)
        except FileNotFoundError:
            pass
    return checkpoints


def storage_sample(roots, start):
    sampled, cpu = monotonic(), thread_time()
    disk_bytes = temp_files = 0
    # Walk only the two temporary trees. Reuse DirEntry metadata rather
    # than rebuilding Path objects for each saved file every second.
    pending = list(roots)
    while pending:
        folder = pending.pop()
        try:
            with os.scandir(folder) as entries:
                for entry in entries:
                    try:
                        disk_bytes += entry.stat(follow_symlinks=False).st_blocks * 512
                        temp_files += entry.name.startswith(".tmp")
                        if entry.is_dir(follow_symlinks=False):
                            pending.append(entry.path)
                    except FileNotFoundError:
                        continue
        except FileNotFoundError:
            continue
    return dict(
        disk_bytes=disk_bytes,
        temp_files=temp_files,
        disk_start_s=round(sampled - start, 3),
        disk_ms=round((monotonic() - sampled) * 1000, 3),
        disk_cpu_ms=round((thread_time() - cpu) * 1000, 3),
    )


@contextmanager
def sample_inbox(pid, roots, cycle, disk_interval):
    """Sample on a monotonic clock even during idle periods or blocked sends."""
    state = dict(completed=0, phase="idle")
    if not roots:
        yield state
        return
    start = monotonic()
    stop = Event()

    def record(disk=None):
        sampled = monotonic()
        cpu = thread_time()
        row = dict(elapsed_s=round(sampled - start, 3), cycle=cycle, pid=pid, **state)
        row.update(process_sample(pid))
        row["checkpoint_entries"] = checkpoint_count(roots)
        # Only report a completed scan once. It may have started several
        # samples earlier, so never attribute its cost to this process tick.
        row.update(disk or dict(disk_bytes=None, temp_files=None))
        row["sample_ms"] = round((monotonic() - sampled) * 1000, 3)
        row["sample_cpu_ms"] = round((thread_time() - cpu) * 1000, 3)
        print(json.dumps(row), flush=True)

    def periodic():
        deadline = start + 1
        next_scan = start + disk_interval
        pending = None
        with ThreadPoolExecutor(max_workers=1) as scanner:
            while not stop.wait(max(0, deadline - monotonic())):
                disk = None
                if pending is not None and pending.done():
                    disk = pending.result()
                    pending = None
                # Never enqueue a second walk behind a slow filesystem.
                if pending is None and deadline >= next_scan:
                    pending = scanner.submit(storage_sample, roots, start)
                    next_scan = deadline + disk_interval
                record(disk)
                deadline += 1
                if deadline <= monotonic():
                    deadline = monotonic() + 1
            if pending is not None:
                record(pending.result())

    record(storage_sample(roots, start))
    with ThreadPoolExecutor(max_workers=1) as executor:
        task = executor.submit(periodic)
        try:
            yield state
        finally:
            stop.set()
        task.result()
    record(storage_sample(roots, start))


def batch(args, sender, receiver, a, b, roots, cycle, crash):
    """Keep one inbox alive through idle, load, conflict and verification."""
    previous_rebinds = receiver.rebound
    receiver.start("serve", "127.0.0.1:0", str(receiver.inbox))
    endpoint = receiver.event("listening")["address"]
    count = args.batch
    expected = digest(sender.files[SMALL])
    large = digest(sender.files[LARGE]) if args.large_every else None
    with sample_inbox(receiver.child.pid, roots, cycle, args.disk_interval) as state:
        sleep(args.idle_seconds)
        state["phase"] = "receiving"
        start = monotonic()
        last = None
        for i in range(count):
            sleep(max(0, start + i * args.interval - monotonic()))
            big = args.large_every and (i + 1) % args.large_every == 0
            fixture, info, suffix = (
                (LARGE, large, "bin") if big else (SMALL, expected, "txt")
            )
            name = f"批量 {cycle}-{i:05}.{suffix}"
            if i % 10 == 0 and i:
                a.call("send", endpoint, b.fp, SMALL, last, False)
                a.call("done", "error", "already exists")
                check(
                    "already exists" in receiver.event("error")["message"],
                    "Missing conflict",
                )
            a.call("send", endpoint, b.fp, fixture, name, False)
            check(a.call("done", "sent", b.fp) == info[0], "Sender receipt")
            saved = receiver.event("received")
            check(
                saved["fingerprint"] == a.fp
                and saved["bytes"] == info[0]
                and Path(saved["path"]).name == name,
                "Inbox receipt",
            )
            b.saved[name] = info
            last = name
            state["completed"] = i + 1
        state["phase"] = "verify"
        b.verify()
        state["phase"] = "cooldown"
        sleep(args.idle_seconds)
    if crash:
        receiver.child.kill()
    else:
        receiver.child.stdin.close()
        check(
            "workspace closed" in receiver.event("error")["message"],
            "Expected shutdown",
        )
    receiver.end(False)
    check(receiver.rebound == previous_rebinds + 1, "Missing inbox rebind check")
    print(
        f"PASS · one listener, {count} files, {(count - 1) // 10} conflicts, all digests and UDP rebind"
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", type=Path, required=True)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument(
        "--storage-changes",
        action="store_true",
        help="Non-root Unix test of inbox permissions and source changes",
    )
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
        "--duplex-control",
        action="store_true",
        help="Two simultaneous 256 MiB transfers plus 128 acknowledged pointer updates",
    )
    mode.add_argument(
        "--busy-control",
        action="store_true",
        help="Request and reclaim app-only input during a 128 MiB session attachment",
    )
    mode.add_argument(
        "--cancel-hash",
        action="store_true",
        help="Cancel source hashing before connecting and retry",
    )
    mode.add_argument(
        "--slow-start",
        action="store_true",
        help="Pause the Unix inbox before connection and check early progress",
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
    parser.add_argument(
        "--disk-interval",
        type=int,
        help="Seconds between full test tree scans with --resources (default 30)",
    )
    parser.add_argument(
        "--idle-seconds", type=int, default=0, help="Idle before and after each batch"
    )
    parser.add_argument(
        "--interval",
        type=int,
        default=0,
        help="Target seconds between batch starts of successive files",
    )
    parser.add_argument(
        "--large-every",
        type=int,
        default=0,
        help="Use a 17,563,648 byte file for every Nth batch item",
    )
    parser.add_argument(
        "--cycles",
        type=int,
        default=1,
        help="Repeat a batch, alternating forced and normal exits, revoking trust and pairing again in between",
    )
    args = parser.parse_args()
    if (
        args.idle_seconds < 0
        or args.interval < 0
        or args.large_every < 0
        or args.cycles < 1
        or (
            not args.batch
            and (
                args.idle_seconds
                or args.cycles != 1
                or args.interval
                or args.large_every
            )
        )
    ):
        parser.error(
            "Use --batch with nonnegative timing and file options and at least one cycle"
        )
    if (args.stall_receiver or args.slow_start) and not hasattr(signal, "SIGSTOP"):
        parser.error("Pausing the test inbox requires Unix signals")
    if args.disk_interval is not None and (
        not args.resources or args.disk_interval < 1
    ):
        parser.error("--disk-interval requires --resources and a positive interval")
    args.disk_interval = args.disk_interval or 30
    if args.resources and (
        not args.batch
        or not sys.platform.startswith("linux")
        or not Path("/proc/self/stat").exists()
    ):
        parser.error("--resources requires --batch and a Linux procfs")
    if args.batch is not None and args.batch < 1:
        parser.error("--batch must be positive")
    if args.storage_changes:
        if not hasattr(signal, "SIGSTOP") or os.geteuid() == 0:
            parser.error("--storage-changes requires a non-root Unix user")
        for kind in ("permission", "replace", "overwrite"):
            storage_changes(args.peer, kind)
        return
    with ExitStack() as stack:
        a, worker, source = loopback(stack, args.peer)
        b, receiver, target = loopback(stack, args.previous or args.peer)
        pair(a, b, "accept")
        if args.batch:
            roots = (source, target) if args.resources else None
            for cycle in range(1, args.cycles + 1):
                crash = cycle < args.cycles and cycle % 2 == 1
                batch(args, worker, receiver, a, b, roots, cycle, crash)
                if cycle < args.cycles:
                    b.call("forget", a.fp)
                    b.trust()
                    transfer(a, b, SMALL, "已撤销.txt", "denied")
                    a.call("forget", b.fp)
                    a.trust()
                    pair(a, b, "accept")
                    print(
                        f"PASS · cycle {cycle}, forced exit={crash}, revoked, denied and paired again"
                    )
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
        if args.cancel_hash:
            cancel_hash(worker, receiver, a, b, source)
            return
        if args.slow_start:
            slow_start(worker, receiver, a, b)
            return
        if args.duplex_control:
            duplex_control(stack, worker, receiver, a, b)
            return
        if args.busy_control:
            busy_control(worker, receiver, a, b)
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
