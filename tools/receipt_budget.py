#!/usr/bin/env python3
"""Opt-in Unix check of a real 4 GiB commit with a deliberately slow receiver."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
import json
from pathlib import Path
import shutil
import signal
from time import monotonic, sleep

from interop import LARGE, check, digest, pair
from transfer_check import loopback

SIZE = 4 * 1024**3


def delay_commit(receiver, dest, seconds):
    # The private inbox is initially empty. Once the second copy appears the
    # receiver has already checked the wire digest. Preserve QUIC keepalives
    # between short pauses. No sleeps or special flags in the shipped binary.
    deadline = monotonic() + 15
    while not any(f != dest and f.stat().st_size for f in receiver.inbox.iterdir()):
        check(not dest.exists() and monotonic() < deadline, "Missed commit window")
        sleep(0.005)
    start = monotonic()
    child = receiver.child
    while (remaining := seconds - (monotonic() - start)) > 0:
        check(child.poll() is None and not dest.exists(), "Receiver finished too early")
        try:
            child.send_signal(signal.SIGSTOP)
            sleep(min(6, remaining))
        finally:
            child.send_signal(signal.SIGCONT)
        sleep(0.12)
    return monotonic() - start


def run(peer, expire):
    with ExitStack() as stack:
        a, sender, source = loopback(stack, peer)
        b, receiver, target = loopback(stack, peer)
        check(shutil.disk_usage(source).free >= 14 * 1024**3, "Need 14 GiB free")
        pair(a, b, "accept")
        path = sender.files[LARGE]
        dest = receiver.inbox / LARGE
        with path.open("wb") as file:
            for index in range(4096):
                file.seek(index * 1024**2)
                file.write(index.to_bytes(4, "little"))
            file.truncate(SIZE)
        expected = digest(path)
        print(f"4 GiB SHA-256 {expected[1]}", flush=True)
        sender.start("send", b.listen(), b.fp, str(path))
        first = sender.event("progress")
        check(first["bytes"] == 0 and first["task"], "Missing initial task")
        while sender.event("progress")["bytes"] != SIZE:
            pass
        start = monotonic()
        with ThreadPoolExecutor(max_workers=1) as pool:
            lag = pool.submit(delay_commit, receiver, dest, 68 if expire else 33)
            response = sender.event("error", "sent")
            elapsed = monotonic() - start
            delayed = lag.result()
        print(
            json.dumps(
                dict(
                    simulated_delay_s=round(delayed, 3),
                    final_progress_to_response_s=round(elapsed, 3),
                    response=response["event"],
                )
            ),
            flush=True,
        )
        if expire:
            check(
                "missing saved receipt" in response.get("message", "")
                and 63.9 <= elapsed < 68,
                "Expected 64 s verification timeout",
            )
        else:
            check(
                response["event"] == "sent"
                and response["bytes"] == SIZE
                and response["fingerprint"] == b.fp
                and 30 < elapsed < 64,
                "Expected a saved receipt beyond 30 s",
            )
        sender.end(not expire)
        check(b.call("done", "received", a.fp) == SIZE, "Missing receiver commit")
        b.saved[LARGE] = expected
        b.verify()
        if expire:
            before = dest.stat()
            sender.start("send", b.listen(), b.fp, str(path))
            progress = sender.event("progress")
            check(
                progress["bytes"] == SIZE and progress["rate"] == 0,
                "Recovery re-uploaded the file",
            )
            result = sender.event("sent")
            check(
                result.get("reconfirmed")
                and result["fingerprint"] == b.fp
                and result["bytes"] == SIZE,
                "Missing recovery receipt",
            )
            sender.end(True)
            check(b.call("done", "reconfirmed", a.fp) == SIZE, "Duplicate commit")
            after = dest.stat()
            check(
                before.st_ino == after.st_ino
                and before.st_mtime_ns == after.st_mtime_ns,
                "Recovery changed destination",
            )
            b.verify()
            print(
                "PASS · timeout followed by recovery, no rewrite or duplicate notification"
            )
        for root in (source, target):
            check(
                not any((root / "profile" / "resume-v1").iterdir()), "Stale checkpoint"
            )
    check(not source.exists() and not target.exists(), "Test data survived")
    print("PASS · saved SHA-256, checkpoints, profiles and UDP listeners")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", required=True, type=Path)
    parser.add_argument(
        "--expire", action="store_true", help="Exceed 64 s then reconfirm"
    )
    args = parser.parse_args()
    if not hasattr(signal, "SIGSTOP"):
        parser.error("Pausing the isolated receiver requires Unix")
    run(args.peer, args.expire)
