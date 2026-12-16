#!/usr/bin/env python3
"""Run isolated, two-way cd-peer acceptance tests. See docs/interop.md."""

import argparse
from contextlib import ExitStack, contextmanager
import hashlib
from ipaddress import IPv4Address
import json
import os
from pathlib import Path
import platform
from queue import Empty, Queue
import socket
import subprocess
import sys
from tempfile import TemporaryDirectory
from threading import Thread
from time import monotonic

TIMEOUT = 90
EMPTY = "空 文件.txt"
SMALL = "报告 🦀 01.txt"
LARGE = "大 文件.bin"
COPY = "报告 02.txt"
REVOKED = "revoked.txt"
CLIPBOARD_FIXTURE = "一份测试文本 🦀\nCrossDevice"
DATA = b"CrossDevice\x00" + bytes(range(256))


def check(ok, message):
    if not ok:
        raise RuntimeError(message)


def write(pipe, value):
    pipe.write(json.dumps(value, ensure_ascii=True).encode("ascii") + b"\n")
    pipe.flush()


def lines(pipe):
    queue = Queue()

    def read():
        try:
            for line in pipe:
                queue.put(line)
        finally:
            queue.put(None)

    Thread(target=read, daemon=True).start()
    return queue


def read(queue):
    try:
        line = queue.get(timeout=TIMEOUT)
    except Empty as error:
        raise TimeoutError("No response from test process") from error
    check(line, "Unexpected EOF from test process")
    return json.loads(line)


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1024 * 1024), b""):
            h.update(chunk)
    return [path.stat().st_size, h.hexdigest()]


class Worker:
    """Only operates on test fixtures in this process's private temp directory."""

    def __init__(self, executable, root):
        self.command = [
            str(executable),
            "--events",
            str(root / "profile"),
            platform.system(),
        ]
        self.inbox = root / "收件 inbox"
        self.inbox.mkdir()
        self.files = {name: root / name for name in (SMALL, EMPTY, LARGE)}
        self.interrupted = None
        self.listener = None
        self.started = self.rebound = 0
        self.files[EMPTY].touch()
        self.files[SMALL].write_bytes(DATA)
        with self.files[LARGE].open("wb") as file:
            for _ in range(16):
                file.write(DATA * 4096)
        self.child = None

    def close(self):
        if self.child:
            self.child.stdin.close()
            try:
                self.child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.child.kill()
                self.child.wait()
            self.child.stdout.close()
            self.child = None
            if self.listener is not None:
                host, port = self.listener.rsplit(":", 1)
                with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
                    probe.bind((host, int(port)))
                self.listener = None
                self.rebound += 1

    def start(self, *args):
        check(not self.child, "Previous helper still running")
        self.child = subprocess.Popen(
            self.command + list(args),
            env={**os.environ, "CROSSDEVICE_WORKSPACE_STDIN": "1"},
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
        )
        self.started += 1
        self.events = lines(self.child.stdout)
        return self.event("identity")["fingerprint"]

    def event(self, *kinds):
        while True:
            event = read(self.events)
            if event["event"] == "listening":
                self.listener = event["address"]
            if event["event"] in kinds:
                return event
            check(
                event["event"] in ("receiving", "preparing", "progress", "waiting"),
                f"Expected {kinds}, got {event['event']} {event.get('message', '')}",
            )

    def end(self, success):
        result = self.child.wait(timeout=TIMEOUT)
        self.close()
        check((result == 0) == success, "Unexpected exit code " + str(result))

    def run(self, action, *args):
        if action == "stats":
            check(
                self.child is None and self.listener is None and not self.interrupted,
                "Unfinished helper, listener or transfer",
            )
            return [self.started, self.rebound]
        if action == "system":
            return [platform.system(), platform.machine()]
        if action == "init":
            fp = self.start("id")
            self.end(True)
            return fp
        if action == "peers":
            fp = self.start("peers")
            self.child.wait(timeout=TIMEOUT)
            peers = []
            while (line := self.events.get(timeout=TIMEOUT)) is not None:
                event = json.loads(line)
                check(event["event"] == "peer", "Cannot read peers")
                peers.append(event["fingerprint"])
            self.end(True)
            return [fp, peers]
        if action == "forget":
            self.start("forget", args[0])
            self.end(True)
            return
        if action in ("control-listen", "control"):
            self.start(action, *args)
            if action == "control-listen":
                return self.event("listening")["address"]
            return
        if action == "screens":
            event = self.event("screens")
            check(
                len(event["screens"]) == 1 and event["screens"][0]["width"] == args[0],
                "Wrong peer screen",
            )
            return event["revision"]
        if action == "mapped":
            event = self.event("mapped")
            check(
                event["side"] == "top" and event["entry"][0] == 480,
                "Wrong landing preview",
            )
            return
        if action == "landing":
            event = self.event("input")
            check(
                event["serial"] == 2 and event["input"]["Move"]["x"] == 32768,
                "Wrong granted landing",
            )
            return
        if action == "phase":
            event = self.event("state")
            check(
                [event["phase"], event["serial"]] == list(args),
                "Unexpected control state",
            )
            return
        if action == "input":
            event = self.event("input")
            check(
                event["serial"] == 2 and event["input"] == {"Text": "Test 交接"},
                "Unexpected app input",
            )
            return
        if action == "stop-control":
            # EOF can race a graceful End. Kill our isolated sender to test
            # loss of transport without a final release frame.
            self.child.kill()
            self.close()
            return
        if action == "disconnected":
            self.event("state", "error")
            self.end(False)
            return
        if action in ("clipboard-listen", "clipboard-send"):
            address, peer = args
            self.start(action, address, peer)
            grant = {"allow_once": peer}
            if action == "clipboard-send":
                grant["text"] = CLIPBOARD_FIXTURE
            write(self.child.stdin, grant)
            if action == "clipboard-listen":
                return self.event("listening")["address"]
            return
        if action == "apply":
            event = self.event("clipboard_apply")
            check(
                event["fingerprint"] == args[0] and event["text"] == CLIPBOARD_FIXTURE,
                "Unexpected clipboard data",
            )
            self.child.stdin.write(b"applied\n")
            self.child.stdin.flush()
            return
        if action == "listen":
            address, pair = args
            if pair:
                self.start("pair-listen", address)
            else:
                self.start("receive", address, str(self.inbox))
            return self.event("listening")["address"]
        if action == "busy":
            with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
                sock.bind(("127.0.0.1", 0))
                self.start("pair-listen", f"127.0.0.1:{sock.getsockname()[1]}")
                self.event("error")
                self.end(False)
            return
        if action == "pair":
            self.start("pair", args[0])
            return
        if action == "compare":
            e = self.event("compare")
            return [e["fingerprint"], e["code"]]
        if action == "answer":
            self.child.stdin.write(args[0].encode("utf-8") + b"\n")
            self.child.stdin.flush()
            return
        if action == "done":
            expected, peer = args
            if expected == "error" and not peer:
                self.event("receiving")
            e = self.event(expected)
            self.end(expected != "error")
            if expected == "error":
                check(peer in e["message"], f"Unexpected denial: {e['message']}")
            else:
                check(e["fingerprint"] == peer, "Wrong receipt fingerprint")
            return e.get("bytes")
        if action == "send":
            addr, peer, name, alias, interrupt = args
            source = self.files[name]
            self.start("send", addr, peer, str(source), "--as", alias)
            if interrupt:
                progress = self.event("progress")
                check(
                    progress["bytes"] == 0 and progress.get("task"),
                    "Expected a new resumable task",
                )
                self.interrupted = progress["task"]
                progress = self.event("progress")
                check(
                    0 < progress["bytes"] < progress["total"],
                    "Missing confirmed first block",
                )
                self.child.stdin.close()
                self.event("error")
                self.end(False)
            elif self.interrupted:
                progress = self.event("progress")
                check(
                    progress["task"] == self.interrupted
                    and 0 < progress["bytes"] <= progress["total"]
                    and progress["bytes"] % 1048576 == 0,
                    "Did not resume at a verified block",
                )
                self.interrupted = None
                return [*digest(source), progress["bytes"]]
            return digest(source)
        if action == "change":
            self.files[SMALL].write_bytes(DATA[::-1])
            return
        if action == "inbox":
            return {f.name: digest(f) for f in self.inbox.iterdir()}
        raise ValueError("Unknown test operation")


def worker(peer):
    with TemporaryDirectory(prefix="cd-interop-") as directory:
        w = Worker(peer, Path(directory))
        try:
            for line in sys.stdin.buffer:
                write(sys.stdout.buffer, w.run(*json.loads(line)))
        finally:
            w.close()


@contextmanager
def spawn(command):
    with subprocess.Popen(
        command, stdin=subprocess.PIPE, stdout=subprocess.PIPE
    ) as proc:
        responses = lines(proc.stdout)

        def request(*args):
            write(proc.stdin, args)
            return read(responses)

        try:
            yield request
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=12)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
                raise
    check(proc.returncode == 0, "Worker exit failed")


class Device:
    def __init__(self, request, bind, connect, fixed=False):
        self.call = request
        self.bind = bind
        self.connect = connect
        self.fixed = fixed
        self.system = " ".join(request("system"))
        self.fp = request("init")
        request("busy")
        self.saved = {}

    def listen(self, pair=False):
        port = (49180 if pair else 49181) if self.fixed else 0
        bound = self.call("listen", f"{self.bind}:{port}", pair)
        return self.connect + ":" + bound.rsplit(":", 1)[1]

    def trust(self, other=None):
        check(
            self.call("peers") == [self.fp, [other.fp] if other else []],
            "Unexpected persistent trust",
        )

    def verify(self):
        check(
            self.call("inbox") == self.saved,
            "Inbox digest mismatch or leftover temporary file",
        )


def pair(a, b, mode):
    a.call("pair", b.listen(True))
    afp, x = a.call("compare")
    bfp, y = b.call("compare")
    check(
        afp == b.fp
        and bfp == a.fp
        and x == y
        and len(x) == 6
        and x.isascii()
        and x.isdigit(),
        "Test identities or comparison codes differ",
    )
    # Only these two fresh, independently initialized test identities may confirm.
    b.call("answer", x)
    a.call(
        "answer",
        {"reject": "", "wrong": f"{(int(y) + 1) % 1000000:06}", "accept": y}[mode],
    )
    for local, other in ((a, b), (b, a)):
        if mode == "accept":
            local.call("done", "paired", other.fp)
            local.trust(other)
        else:
            local.call("done", "error", "denied")
            local.trust()


def transfer(a, b, name, alias=None, failure=None):
    alias = alias or name
    interrupted = failure == "interrupt"
    result = a.call("send", b.listen(), b.fp, name, alias, interrupted)
    if failure:
        if not interrupted:
            a.call("done", "error", failure)
        b.call("done", "error", "" if interrupted else failure)
    else:
        check(a.call("done", "sent", b.fp) == result[0], "Bad sent count")
        check(b.call("done", "received", a.fp) == result[0], "Bad received count")
        if len(result) == 3:
            print(f"  resumed from {result.pop():,} verified bytes", flush=True)
        b.saved[alias] = result
    b.verify()
    print(
        f"  {alias}  {failure or str(result[0]) + ' B  SHA-256 ' + result[1]}",
        flush=True,
    )


def collaboration(sender, receiver):
    def snapshot(width, scale):
        return json.dumps(
            [
                dict(
                    x=-width,
                    y=0,
                    width=width,
                    height=900,
                    scale=scale,
                    pixels_w=int(width * scale),
                    pixels_h=int(900 * scale),
                    rotation=0,
                )
            ]
        )

    address = receiver.call(
        "control-listen",
        f"{receiver.bind}:{49180 if receiver.fixed else 0}",
        sender.fp,
        "--screens",
        snapshot(960, 1.5),
    )
    sender.call(
        "control",
        receiver.connect + ":" + address.rsplit(":", 1)[1],
        receiver.fp,
        "--screens",
        snapshot(1440, 2),
    )

    def phase(name, serial):
        for device in (sender, receiver):
            device.call("phase", name, serial)

    phase("local", 0)
    revision = sender.call("screens", 960)
    receiver.call("screens", 1440)
    sender.call(
        "answer",
        "map "
        + json.dumps(
            dict(
                revision=revision,
                source=0,
                target=0,
                side="top",
                dead=8,
                offset=0,
                position=50,
            )
        ),
    )
    sender.call("mapped")
    sender.call("answer", "border top 50")
    phase("pending", 1)
    receiver.call("answer", "reject 1")
    phase("local", 1)
    sender.call("answer", "border top 50")
    phase("pending", 2)
    receiver.call("answer", "accept 2")
    phase("remote", 2)
    receiver.call("landing")
    sender.call("answer", "text Test 交接")
    receiver.call("input")
    receiver.call("answer", "take")
    phase("local", 2)
    sender.call("answer", "handoff")
    phase("pending", 3)
    receiver.call("answer", "accept 3")
    phase("remote", 3)
    sender.call("stop-control")
    receiver.call("phase", "local", 3)
    receiver.call("disconnected")
    print(
        "  screen exchange, edge landing, app-only control, rejection, grant, text, local priority and disconnect passed",
        flush=True,
    )


def suite(a, b):
    check(a.fp != b.fp, "Identities must be independent")
    for sender, receiver in ((a, b), (b, a)):
        print(f"{sender.system} -> {receiver.system}", flush=True)
        for mode in ("reject", "wrong", "accept"):
            pair(sender, receiver, mode)
        print(
            "  rejection, wrong code, pairing and trust on restart passed", flush=True
        )
        # Reuse the idle test pairing port so no additional inbound rules are needed.
        listener = receiver.call(
            "clipboard-listen",
            f"{receiver.bind}:{49180 if receiver.fixed else 0}",
            sender.fp,
        )
        sender.call(
            "clipboard-send",
            receiver.connect + ":" + listener.rsplit(":", 1)[1],
            receiver.fp,
        )
        receiver.call("apply", sender.fp)
        sender.call("done", "clipboard_done", receiver.fp)
        receiver.call("done", "clipboard_done", sender.fp)
        print("  synthetic text and apply acknowledgement passed", flush=True)
        collaboration(sender, receiver)
        transfer(sender, receiver, EMPTY)
        transfer(sender, receiver, SMALL)
        sender.call("change")
        transfer(sender, receiver, SMALL, failure="already exists")
        transfer(sender, receiver, SMALL, COPY)
        transfer(sender, receiver, LARGE, failure="interrupt")
        sender.trust(receiver)
        receiver.trust(sender)
        transfer(sender, receiver, LARGE)
        receiver.call("forget", sender.fp)
        receiver.trust()
        transfer(sender, receiver, SMALL, REVOKED, "denied")
        sender.call("forget", receiver.fp)
        sender.trust()


def main():
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", type=Path, required=True)
    parser.add_argument(
        "--worker", action="store_true", help="Use stdin/stdout as a test worker"
    )
    parser.add_argument(
        "--rounds",
        type=int,
        default=1,
        help="Repeat the full two-way suite with fresh profiles and workers",
    )
    parser.add_argument("--local-ip", type=IPv4Address)
    parser.add_argument("--remote-ip", type=IPv4Address)
    remote = parser.add_mutually_exclusive_group()
    remote.add_argument("--docker", metavar="CONTAINER")
    remote.add_argument("--worker-command", nargs=argparse.REMAINDER)
    parser.add_argument("--container-peer", default="/build/release/cd-peer")
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("--rounds must be positive")
    if args.worker:
        worker(args.peer.resolve())
        return
    local = [
        sys.executable,
        str(Path(__file__).resolve()),
        "--worker",
        "--peer",
        str(args.peer.resolve()),
    ]
    command = local
    loopback = "127.0.0.1"
    addresses = [(loopback, loopback), (loopback, loopback)]
    if args.docker:
        command = [
            "docker",
            "exec",
            "-i",
            args.docker,
            "python3",
            "/repo/tools/interop.py",
            "--worker",
            "--peer",
            args.container_peer,
        ]
        addresses[1] = ("0.0.0.0", loopback, True)
    elif args.worker_command:
        if not args.local_ip or not args.remote_ip:
            parser.error("Provide --local-ip and --remote-ip before --worker-command")
        addresses = [(str(ip), str(ip), True) for ip in (args.local_ip, args.remote_ip)]
        command = args.worker_command
    total = monotonic()
    helpers = rebinds = 0
    for index in range(1, args.rounds + 1):
        start = monotonic()
        print(f"Round {index}/{args.rounds}", flush=True)
        with ExitStack() as stack:
            a = stack.enter_context(spawn(local))
            b = stack.enter_context(spawn(command))
            if args.docker:
                host = subprocess.check_output(
                    [
                        "docker",
                        "exec",
                        args.docker,
                        "python3",
                        "-c",
                        "import socket; print(socket.gethostbyname('host.docker.internal'))",
                    ],
                    text=True,
                ).strip()
                addresses[0] = (loopback, str(IPv4Address(host)))
            suite(Device(a, *addresses[0]), Device(b, *addresses[1]))
            for request in (a, b):
                started, released = request("stats")
                check(
                    started > 0 and released > 0, "Missing process or listener checks"
                )
                helpers += started
                rebinds += released
        print(f"Round {index} passed in {monotonic() - start:.1f}s", flush=True)
    print(
        f"PASS · {args.rounds} rounds in {monotonic() - total:.1f}s · "
        f"{helpers} helper exits · {rebinds} UDP rebinds",
        flush=True,
    )
    print("PASS · both directions, port conflicts, cleanup and revocation")


if __name__ == "__main__":
    main()
