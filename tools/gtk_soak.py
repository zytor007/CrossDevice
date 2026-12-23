#!/usr/bin/env python3
"""Two GTK workspaces in an isolated Xvfb display, with disposable profiles."""

import argparse
from collections import Counter
import gc
from contextlib import ExitStack
import json
import os
from pathlib import Path
import socket
import sys
from tempfile import TemporaryDirectory
from time import monotonic, sleep, thread_time_ns, time

from interop import check, digest
from transfer_check import process_sample

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "linux"))
from test_workspace import GLib, Gtk, Workspace, pair, style, until  # noqa: E402


def run(peer, root, stack, cycles, interval, metrics=False):
    delays = {"pending": [], "remote": [], "input": []}

    class TimedWorkspace(Workspace):
        def handle(self, key, event):
            if key == "control" and "_queued_at" in event:
                phase = event.get("phase", event["event"])
                if phase in delays:
                    delays[phase].append(
                        round((monotonic() - event["_queued_at"]) * 1000, 3)
                    )
            return super().handle(key, event)

    workspace = TimedWorkspace if metrics else Workspace
    app = Gtk.Application(application_id="app.crossdevice.Peer")
    app.register()
    style()

    def window(name):
        win = workspace(
            app,
            peer,
            root / name,
            name,
            root / (name + " inbox"),
            "127.0.0.1:0",
            "127.0.0.1:0",
        )
        stack.callback(win.quit_workspace)
        win.set_default_size(820, 580)
        win.present()
        until(lambda: win.pages.is_sensitive(), win)
        return win

    a, b = window("A"), window("B")
    pair(a, b, True)
    binding = {}
    listeners = []
    for w in (a, b):
        w.go("serve")
        w.background.set_active(True)
        w.receive.emit("clicked")
        until(lambda: "127.0.0.1:" in w.status["serve"].get_text(), w)
        binding[w] = w.listeners["serve"][0]
        listeners.append(w.jobs["serve"].process)
    started = monotonic()

    def sample(n, phase):
        # Only charge this thread's main-process probe. Child /proc reads,
        # serialization and logging are deliberately outside this interval.
        elapsed = monotonic() - started
        before = thread_time_ns()
        data = process_sample(os.getpid())
        if metrics:
            data["wall_s"] = time()
            for line in Path("/proc/self/status").read_text().splitlines():
                if line.startswith(("RssAnon:", "RssFile:", "RssShmem:", "Threads:")):
                    key, value, *_ = line.split()
                    data[key[:-1]] = int(value)
            for key, values in delays.items():
                data[key + "_delays_ms"] = values.copy()
                values.clear()
            if phase in ("start", "idle"):
                data["objects"] = len(gc.get_objects())
                if n % 10 == 0:
                    counts = Counter(type(item).__name__ for item in gc.get_objects())
                    data["by_type"] = {
                        k: counts[k]
                        for k in (
                            "Label",
                            "Button",
                            "Box",
                            "Job",
                            "TimedWorkspace",
                            "Caption",
                            "Thread",
                            "Popen",
                            "Draft",
                        )
                    }
            data["sampling_us"] = (thread_time_ns() - before) / 1000
        print(
            json.dumps(
                dict(
                    cycle=n,
                    phase=phase,
                    elapsed_s=round(elapsed, 3),
                    pid=os.getpid(),
                    **data,
                    inbox_rss_kib=[process_sample(p.pid)["rss_kib"] for p in listeners],
                    history=[len(w.history) for w in (a, b)],
                )
            ),
            flush=True,
        )

    def wait_until(deadline):
        while monotonic() < deadline:
            GLib.MainContext.default().iteration(False)
            sleep(0.025)

    sample(0, "start")
    for n in range(1, cycles + 1):
        if n % 2 == 0:
            a, b = b, a
        b.close()
        until(lambda: not b.get_visible(), b)
        check("serve" in b.jobs and not b.closed, "Listener closed")
        a.go("send")
        a.destination.set_text(binding[b])
        source = root / f"fixture-{n}.bin"
        with source.open("wb") as out:
            out.write(n.to_bytes(8, "big"))
            if n % 5 == 0:
                out.truncate(2 * 1024**2 + 5)
        expected = digest(source)
        a.select_file(source)
        a.send.emit("clicked")
        until(lambda: "send" not in a.jobs, a, b)
        check(
            a.queue[0].saved and digest(b.inbox / source.name) == expected,
            "Hidden inbox file mismatch",
        )
        a.clear_queue()
        sample(n, "background")
        b.present()
        for w in (a, b):
            w.go("control")
            w.exchange.set_active(True)
        b.input_bind = "127.0.0.1:0"
        b.start_input(True)
        until(lambda: "127.0.0.1:" in b.input_status.get_text(), b)
        a.input_address.set_text(b.listeners["control"][0])
        a.start_input(False)
        until(lambda: a.remote_samples and b.remote_samples, a, b)
        a.input_request.emit("clicked")
        until(lambda: a.control_phase == b.control_phase == "pending", a, b)
        check(not b.control_allowed, "Input before consent")
        b.input_accept.emit("clicked")
        until(lambda: a.control_phase == b.control_phase == "remote", a, b)
        for i in range(48):
            a.control_command("move 0 0" if i % 2 else "move 65535 65535")
        until(lambda: b.marker.get_visible(), a, b)
        sample(n, "control")
        b.take_input()
        check(
            not b.control_allowed and not b.marker.get_visible(),
            "Local take-back failed",
        )
        until(lambda: a.control_phase == b.control_phase == "local", a, b)
        a.go("history")
        until(lambda: all(set(w.jobs) == {"serve"} for w in (a, b)), a, b)
        check(
            all(len(w.history) == min(100, n) for w in (a, b)),
            "Unexpected history length",
        )
        wait_until(started + n * interval)
        sample(n, "idle")
    for w in (a, b):
        w.receive.emit("clicked")
    until(lambda: not a.jobs and not b.jobs, a, b)
    for address in binding.values():
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.bind(("127.0.0.1", int(address.split(":")[-1])))
    check(all(p.poll() is not None for p in listeners), "Listener survived shutdown")
    print(
        f"PASS · {cycles} alternating sends, verified files, fresh approvals, take-backs, two UDP rebinds"
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", type=Path, required=True)
    parser.add_argument("--cycles", type=int, default=4)
    parser.add_argument("--interval", type=int, default=3)
    parser.add_argument(
        "--metrics",
        action="store_true",
        help="Record memory, object counts, control queuing and sampling CPU",
    )
    args = parser.parse_args()
    if args.cycles < 1 or args.interval < 0:
        parser.error("Positive cycles and non-negative interval required")
    check(
        os.environ.get("CD_ISOLATED_DISPLAY") == "1"
        and sys.platform.startswith("linux"),
        "Requires a disposable Linux Xvfb display",
    )
    with ExitStack() as stack:
        root = Path(stack.enter_context(TemporaryDirectory(prefix="gtk-soak-")))
        run(args.peer.resolve(), root, stack, args.cycles, args.interval, args.metrics)
    check(not root.exists(), "Temporary profiles survived shutdown")
    print("PASS · both temporary profiles removed")
