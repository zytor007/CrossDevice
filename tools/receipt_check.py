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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", type=Path, required=True)
    run(parser.parse_args().peer)
