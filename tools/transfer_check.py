#!/usr/bin/env python3
"""Opt-in loopback checks for capacity, persistent inboxes and compatibility."""

import argparse
from contextlib import ExitStack
from pathlib import Path
import shutil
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


def batch(count, sender, receiver, a, b):
    """Keep one inbox running over many connections, conflicts and restarts of the sender."""
    previous_rebinds = receiver.rebound
    receiver.start("serve", "127.0.0.1:0", str(receiver.inbox))
    endpoint = receiver.event("listening")["address"]
    expected = digest(sender.files[SMALL])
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
        "--batch", type=int, help="Send N files through one persistent inbox"
    )
    args = parser.parse_args()
    if args.batch is not None and args.batch < 1:
        parser.error("--batch must be positive")
    with ExitStack() as stack:
        a, worker, source = loopback(stack, args.peer)
        b, receiver, target = loopback(stack, args.previous or args.peer)
        pair(a, b, "accept")
        if args.batch:
            batch(args.batch, worker, receiver, a, b)
            return
        if args.small_volume:
            low_space(stack, args.small_volume, worker, receiver, a, b, target)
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
