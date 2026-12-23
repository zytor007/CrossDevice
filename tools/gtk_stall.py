#!/usr/bin/env python3
"""Verify stale input, helper timeout and manual recovery in isolated GTK."""

import argparse
from contextlib import ExitStack
import os
from pathlib import Path
import signal
import socket
import sys
from tempfile import TemporaryDirectory
from threading import Event
from time import monotonic, sleep
from unittest.mock import patch

from interop import check

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "linux"))
import cd_i18n as i18n  # noqa: E402
from test_workspace import GLib, Gtk, Workspace, pair, style, until  # noqa: E402


def run(peer, root, stack, capture=lambda _name: None):
    app = Gtk.Application()
    app.register()
    style()

    def window(name):
        w = Workspace(
            app,
            peer,
            root / name,
            name,
            root / (name + " inbox"),
            "127.0.0.1:0",
            "127.0.0.1:0",
        )
        stack.callback(w.quit_workspace)
        w.present()
        until(lambda: w.pages.is_sensitive(), w)
        return w

    a, b = window("A"), window("B")
    pair(a, b, True)
    b.go("serve")
    b.receive.emit("clicked")
    until(lambda: "127.0.0.1:" in b.bound.get_text(), b)
    inbox = b.jobs["serve"].process

    def join(delay_grant=False):
        for w in (a, b):
            w.go("control")
            w.exchange.set_active(True)
        b.input_bind = "127.0.0.1:0"
        b.start_input(True)
        until(lambda: "127.0.0.1:" in b.input_status.get_text(), b)
        address = b.input_status.get_text().split()[-1]
        a.input_address.set_text(address)
        a.start_input(False)
        until(lambda: a.remote_samples and b.remote_samples, a, b)
        check(
            not b.control_allowed and a.control_phase == b.control_phase == "local",
            "Automatic grant on reconnect",
        )
        a.input_request.emit("clicked")
        until(lambda: a.control_phase == b.control_phase == "pending", a, b)
        check(not b.control_allowed, "Input before approval")
        b.input_accept.emit("clicked")
        if not delay_grant:
            until(lambda: a.control_phase == b.control_phase == "remote", a, b)
        return int(address.split(":")[-1])

    def check_closed(port):
        until(lambda: "control" not in a.jobs and "control" not in b.jobs, a, b)
        for w in (a, b):
            check(
                not w.control_peer
                and not w.control_allowed
                and not w.remote_samples
                and not w.marker.get_visible()
                and w.control_phase == "local",
                "Grant or mapping survived disconnect",
            )
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as probe:
            probe.bind(("127.0.0.1", port))
        check(inbox.poll() is None, "Background inbox stopped")

    # Simulate a continuously ready redraw. The GTK loop is still running,
    # so approval, input and take-back must not depend on an idle period.
    port = join(delay_grant=True)
    start = monotonic()
    busy = GLib.idle_add(lambda: True, priority=GLib.PRIORITY_HIGH_IDLE)
    try:
        while monotonic() - start < 1.1:
            GLib.MainContext.default().iteration(False)
            if a.control_phase == b.control_phase == "remote":
                break
            sleep(0.002)
        check(
            a.control_phase == b.control_phase == "remote", "Approval starved by redraw"
        )
        a.control_command("move 10 20")
        until(lambda: b.marker.get_visible(), a, b)
        b.take_input()
        until(lambda: a.control_phase == b.control_phase == "local", a, b)
        print(
            f"PASS · busy GTK approval, motion and take-back in {monotonic() - start:.3f}s"
        )
    finally:
        GLib.source_remove(busy)
    b.stop_input()
    check_closed(port)

    port = join()
    b.present()
    queued = Event()
    schedule = GLib.idle_add

    def observe(callback, *args, **kwargs):
        result = schedule(callback, *args, **kwargs)
        if args and isinstance(args[0], dict) and args[0].get("event") == "input":
            queued.set()
        return result

    # Hold the GTK thread after the reader has queued a genuine input notice.
    # Both helpers can still exchange their normal protocol heartbeats.
    with patch.object(GLib, "idle_add", observe):
        a.control_command("text late")
        check(queued.wait(5), "Missing queued input")
        sleep(1.0)
    until(lambda: b.input_buffer.get_char_count() or "control" not in b.jobs, a, b)
    capture("stale")
    check(
        not b.input_buffer.get_char_count(),
        "GTK applied an expired event after a stalled main loop",
    )
    check_closed(port)
    check(
        ("重新" if i18n.language == "zh-CN" else "Request")
        in b.input_status.get_text(),
        "Missing recovery guidance",
    )
    print("PASS · delayed GTK delivery rejected while helpers were responsive")

    with patch.object(b, "input_event", wraps=b.input_event) as notices:
        port = join(delay_grant=True)
        sleep(1.1)
        check_closed(port)
        check(
            not any(c.args[0].get("phase") == "remote" for c in notices.call_args_list),
            "Expired approval briefly enabled input",
        )
        check(
            ("已丢弃" if i18n.language == "zh-CN" else "Delayed")
            in b.input_status.get_text(),
            "Missing stale grant warning",
        )
    print("PASS · expired approval never enabled input")

    # Simulate the logind signal callback without suspending the host.
    with patch("crossdevice.SessionGuard", autospec=True) as guard:
        port = join()
        a.control_command("move 100 200")
        until(lambda: b.marker.get_visible(), a, b)
        callbacks = [call.args[0] for call in guard.call_args_list]
        check(len(callbacks) == 2 and b.stop_input in callbacks, "Missing sleep guard")
        next(callback for callback in callbacks if callback == b.stop_input)()
        check(
            not b.control_allowed and not b.marker.get_visible(),
            "Grant survived sleep signal",
        )
        check_closed(port)
        check(guard.return_value.close.call_count == 2, "Leaked logind subscriptions")
    print("PASS · simulated sleep callback cleared input before reconnect")

    port = join()
    a.control_command("move 100 200")
    until(lambda: b.marker.get_visible(), a, b)
    helper = a.jobs["control"].process
    helper.send_signal(signal.SIGSTOP)
    try:
        until(lambda: "control" not in b.jobs, b)
    finally:
        helper.send_signal(signal.SIGCONT)
    check_closed(port)
    capture("timeout")
    check(
        ("重新" if i18n.language == "zh-CN" else "Request")
        in b.input_status.get_text(),
        "Missing timeout guidance",
    )
    port = join()
    a.control_command("text fresh")
    until(lambda: b.input_buffer.get_char_count(), a, b)
    check(
        b.input_buffer.get_text(*b.input_buffer.get_bounds(), False) == "fresh",
        "Unexpected text after reconnect",
    )
    b.take_input()
    check(not b.control_allowed, "Local take-back waited on network")
    until(lambda: a.control_phase == b.control_phase == "local", a, b)
    b.stop_input()
    check_closed(port)
    b.receive.emit("clicked")
    until(lambda: not a.jobs and not b.jobs, a, b)
    check(inbox.poll() is not None, "Listener survived shutdown")
    print(
        "PASS · helper timeout, fresh grants, local take-back, six UDP rebinds, inbox remained available"
    )


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--peer", type=Path, required=True)
    peer = args.parse_args().peer
    check(
        os.environ.get("CD_ISOLATED_DISPLAY") == "1"
        and sys.platform.startswith("linux"),
        "Requires isolated Linux GTK",
    )
    with ExitStack() as stack:
        root = Path(stack.enter_context(TemporaryDirectory(prefix="gtk-stall-")))
        run(peer.resolve(), root, stack)
    check(not root.exists(), "Test profiles survived")
