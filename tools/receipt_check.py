#!/usr/bin/env python3
"""Drop return datagrams after a real inbox commit. Loopback fixtures only."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
from pathlib import Path
import socket
from threading import Event
from time import monotonic

from interop import check, pair, digest, LARGE, SMALL, EMPTY
from transfer_check import loopback


@contextmanager
def drop_after_commit(endpoint, destination):
    host, port = endpoint.rsplit(":", 1)
    check(host == "127.0.0.1", "Expected loopback")
    server = host, int(port)
    stop = Event()
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.bind((host, 0))
        sock.settimeout(0.05)

        def relay():
            client = None
            dropped = 0
            while not stop.is_set():
                try:
                    packet, origin = sock.recvfrom(65535)
                except TimeoutError:
                    continue
                if origin[0] != host:
                    continue
                if origin == server:
                    if destination.exists():
                        dropped += 1
                    elif client:
                        sock.sendto(packet, client)
                elif client is None or origin == client:
                    client = origin
                    sock.sendto(packet, server)
            return dropped

        with ThreadPoolExecutor(max_workers=1) as executor:
            future = executor.submit(relay)
            try:
                yield f"{host}:{sock.getsockname()[1]}"
            finally:
                stop.set()
            count = future.result()
            check(count, "No datagrams dropped")
            print(f"Suppressed {count} return datagrams after commit", flush=True)


def run(program):
    with ExitStack() as stack:
        a, sender, root = loopback(stack, program)
        b, receiver, _ = loopback(stack, program)
        pair(a, b, "accept")
        for fixture in (SMALL, EMPTY, LARGE):
            path = sender.files[fixture]
            dest = receiver.inbox / fixture
            expected = digest(path)
            with drop_after_commit(b.listen(), dest) as endpoint:
                sender.start("send", endpoint, b.fp, str(path))
                check(b.call("done", "received", a.fp) == expected[0], "Missing commit")
                check(sender.child.poll() is None, "Sender exited before fault")
                if fixture == SMALL:
                    # Wait for the normal timeout in one case. The other two
                    # exercise a forced sender exit with the receipt in flight.
                    start = monotonic()
                    check(
                        "missing saved receipt" in sender.event("error")["message"],
                        "Unexpected failure",
                    )
                    sender.end(False)
                    print(
                        f"Missing receipt detected {monotonic() - start:.2f}s after listener shutdown"
                    )
                else:
                    sender.child.kill()
                    sender.end(False)
            b.saved[fixture] = expected
            b.verify()
            before = dest.stat()
            sender.start("send", b.listen(), b.fp, str(path))
            event = sender.event("progress", "error")
            check(
                event.get("bytes") == expected[0] and event.get("rate") == 0,
                "Retry did not confirm without upload",
            )
            confirmed = sender.event("sent")
            check(
                confirmed.get("reconfirmed")
                and confirmed["fingerprint"] == b.fp
                and confirmed["bytes"] == expected[0],
                "Missing sender receipt",
            )
            sender.end(True)
            check(
                b.call("done", "reconfirmed", a.fp) == expected[0],
                "Duplicate notification",
            )
            check(
                not list((root / "profile" / "resume-v1").glob("out-*")), "Stale task"
            )
            after = dest.stat()
            check(
                before.st_ino == after.st_ino
                and before.st_mtime_ns == after.st_mtime_ns,
                "Destination rewritten",
            )
            b.verify()
            print(
                f"PASS · {expected[0]} bytes, same destination, SHA-256 {expected[1]}",
                flush=True,
            )


def cache_unavailable(program):
    """A missing receiver record must never be inferred from an existing file."""
    with ExitStack() as stack:
        a, sender, _ = loopback(stack, program)
        b, receiver, root = loopback(stack, program)
        pair(a, b, "accept")
        # Block creation only in this disposable profile, even when run as root.
        cache = root / "profile" / "receipts-v1"
        with cache.open("xb") as marker:
            marker.write(b"fixture")
        path = sender.files[SMALL]
        dest = receiver.inbox / SMALL
        expected = digest(path)
        with drop_after_commit(b.listen(), dest) as endpoint:
            sender.start("send", endpoint, b.fp, str(path))
            check(b.call("done", "received", a.fp) == expected[0], "Missing commit")
            check(sender.child.poll() is None, "Receipt was delivered")
            sender.child.kill()
            sender.end(False)
        before = dest.stat()
        b.saved[SMALL] = expected
        check(cache.read_bytes() == b"fixture", "Marker overwritten")
        cache.unlink()
        sender.start("send", b.listen(), b.fp, str(path))
        a.call("done", "error", "already exists")
        b.call("done", "error", "already exists")
        after = dest.stat()
        check(
            before.st_ino == after.st_ino and before.st_mtime_ns == after.st_mtime_ns,
            "Retry modified original without proof",
        )
        check(not any(cache.iterdir()), "False receipt for a pre-existing file")
        b.verify()
        print("PASS · unavailable cache, same-name retry refused, original intact")


def cache_boundary(program):
    """Exercise periodic pruning and the next listener startup with real sends."""
    with ExitStack() as stack:
        a, sender, left = loopback(stack, program)
        b, receiver, right = loopback(stack, program)
        pair(a, b, "accept")
        previous = receiver.rebound
        receiver.start("serve", "127.0.0.1:0", str(receiver.inbox))
        endpoint = receiver.event("listening")["address"]
        cache = right / "profile" / "receipts-v1"
        tasks = left / "profile" / "resume-v1"
        expected = digest(sender.files[SMALL])
        interrupted = {}
        limit, step = 4096, 256
        total = limit + step + 1
        start = monotonic()
        for i in range(1, total + 1):
            name = f"cache-{i:04}.txt"
            dest = receiver.inbox / name
            if i in (1, total):
                # Leave the oldest and newest sender tasks without receipts.
                with drop_after_commit(endpoint, dest) as proxy:
                    a.call("send", proxy, b.fp, SMALL, name, False)
                    event = receiver.event("received")
                    check(sender.child.poll() is None, "Receipt was delivered")
                    sender.child.kill()
                    sender.end(False)
                interrupted[name] = dest.stat()
            else:
                a.call("send", endpoint, b.fp, SMALL, name, False)
                check(a.call("done", "sent", b.fp) == expected[0], "Missing receipt")
                event = receiver.event("received")
            check(
                event["fingerprint"] == a.fp
                and event["bytes"] == expected[0]
                and Path(event["path"]).name == name,
                "Wrong inbox event",
            )
            b.saved[name] = expected
            if i % step == 0 or i == total:
                entries = sum(1 for _ in cache.iterdir())
                print(
                    f"{i} files, {entries} receipts, {monotonic() - start:.2f}s",
                    flush=True,
                )
                check(
                    entries == (limit + 1 if i == total else i),
                    "Unexpected periodic pruning",
                )

        check(len(list(tasks.glob("out-*"))) == 2, "Lost a pending sender task")
        receiver.child.kill()
        receiver.end(False)
        oldest, newest = interrupted
        a.call("send", b.listen(), b.fp, SMALL, oldest, False)
        a.call("done", "error", "already exists")
        b.call("done", "error", "already exists")
        check(sum(1 for _ in cache.iterdir()) == limit, "Missing startup pruning")
        a.call("send", b.listen(), b.fp, SMALL, newest, False)
        sent = sender.event("sent")
        check(
            sent.get("reconfirmed")
            and sent["fingerprint"] == b.fp
            and sent["bytes"] == expected[0],
            "Newest receipt not confirmed",
        )
        sender.end(True)
        check(b.call("done", "reconfirmed", a.fp) == expected[0], "Duplicate receipt")
        for name, old in interrupted.items():
            current = (receiver.inbox / name).stat()
            check(
                current.st_ino == old.st_ino and current.st_mtime_ns == old.st_mtime_ns,
                "A retry modified the original file",
            )
        b.verify()
        check(receiver.rebound == previous + 3, "Missing UDP rebind")
    check(not left.exists() and not right.exists(), "Temporary profiles not removed")
    print(
        f"PASS · {total} SHA-256 checks, old task rejected, newest task reconfirmed, "
        f"{limit} receipts after restart, three UDP rebinds, both profiles removed"
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", type=Path, required=True)
    parser.add_argument(
        "--cache", action="store_true", help="Run the 4353-file pruning case only"
    )
    args = parser.parse_args()
    if args.cache:
        cache_boundary(args.peer)
    else:
        run(args.peer)
        cache_unavailable(args.peer)
