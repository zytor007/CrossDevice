#!/usr/bin/env python3
"""Opt-in loopback checks for the current cd-peer transfer limit or an older peer."""

import argparse
from contextlib import ExitStack
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory

from interop import Device, LARGE, SMALL, Worker, check, pair, read, transfer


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
    args = parser.parse_args()
    with ExitStack() as stack:
        a, worker, source = loopback(stack, args.peer)
        b, receiver, target = loopback(stack, args.previous or args.peer)
        pair(a, b, "accept")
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
