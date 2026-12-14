#!/usr/bin/env python3
"""Run a local bundled peer against the actual GTK window in Docker Desktop."""

import argparse
from contextlib import ExitStack
import hashlib
import json
from pathlib import Path
import socket
import sys
from tempfile import TemporaryDirectory
import time

from interop import Worker, check, spawn, write

NAME = "项目计划 12月.txt"
DATA = "CrossDevice 互传验证\n".encode() * 65537


def gtk(peer, screenshots):
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "linux"))
    from crossdevice import GLib, Gtk, Workspace, tr, style
    from test_workspace import until

    def snapshot(page):
        if screenshots:
            from PIL import ImageGrab

            screenshots.mkdir(parents=True, exist_ok=True)
            end = time.monotonic() + 0.5
            while time.monotonic() < end:
                GLib.MainContext.default().iteration(False)
                time.sleep(0.005)
            im = ImageGrab.grab()
            im.crop(im.getbbox()).save(screenshots / f"gtk-{page}.png")

    def request():
        (value,) = json.loads(sys.stdin.buffer.readline())
        return value

    def reply(value):
        write(sys.stdout.buffer, value)

    with TemporaryDirectory(prefix="cd-gtk-") as directory:
        root = Path(directory)
        app = Gtk.Application()
        app.register()
        style()

        def launch():
            w = Workspace(
                app,
                peer,
                root / "linux",
                "Studio Linux",
                root / "Downloads" / "CrossDevice",
            )
            w.present()
            until(lambda: w.pages.is_sensitive(), w)
            return w

        w = launch()
        try:
            sender = request()
            w.wait_peer.emit("clicked")
            until(lambda: "49180" in w.status["pair"].get_text(), w)
            reply(w.identity.get_text())
            check(request() == "prompt", "Missing prompt request")
            until(lambda: w.code.get_text(), w)
            check(sender == w.prompt["fingerprint"], "Unexpected sender")
            reply(w.code.get_text())
            answer = request()
            check(answer == w.code.get_text(), "Mismatched codes")
            w.digits.set_text(answer)
            w.approve.emit("clicked")
            until(lambda: not w.jobs, w)
            check(w.trusted == [sender], "Failed to pair")
            w.close()
            w = launch()
            check(w.trusted == [sender], "Lost trust after restart")
            w.pages.set_visible_child_name("serve")
            w.receive.emit("clicked")
            until(lambda: "49181" in w.bound.get_text(), w)
            reply("listening")
            check(request() == "verify", "Missing request")
            file = w.inbox / NAME
            until(lambda: file.name in w.status["serve"].get_text(), w)
            check(
                file.read_bytes() == DATA and w.history[0]["peer"] == sender,
                "Incoming bytes or peer differ",
            )
            snapshot("inbox")
            reply("saved")
            check(request() == "duplicate", "Missing conflict request")
            until(
                lambda: (
                    tr("already exists", "同名文件已存在")
                    in w.status["serve"].get_text()
                ),
                w,
            )
            check(file.read_bytes() == DATA, "Replaced original")
            reply("conflict")
            port = request()
            w.pages.set_visible_child_name("send")
            w.destination.set_text(
                f"{socket.gethostbyname('host.docker.internal')}:{port}"
            )
            w.select_file(file)
            w.send.emit("clicked")
            until(lambda: "send" not in w.jobs, w)
            check(w.queue[0].saved, "Missing outbound receipt")
            snapshot("send")
            reply("done")
        finally:
            w.close()


def host(args):
    command = [
        "docker",
        "exec",
        "-i",
        "-e",
        "LANG=zh_CN.UTF-8",
        "-e",
        "GTK_A11Y=none",
        "-e",
        "GSK_RENDERER=cairo",
        args.docker,
        "xvfb-run",
        "-a",
        "/usr/bin/python3",
        "/repo/tools/gtk_interop.py",
        "--window",
        "--peer",
        args.container_peer,
    ]
    if args.screenshots:
        command.extend(["--screenshots", str(args.screenshots)])
    with ExitStack() as stack:
        root = Path(stack.enter_context(TemporaryDirectory(prefix="cd-host-")))
        local = Worker(args.peer.resolve(), root)
        stack.callback(local.close)
        remote = stack.enter_context(spawn(command))
        fp = local.run("init")
        peer = remote(fp)
        local.run("pair", "127.0.0.1:49180")
        target, code = local.run("compare")
        check(
            peer != fp and peer == target and code == remote("prompt"),
            "Unexpected pair",
        )
        local.run("answer", code)
        check(remote(code) == "listening", "GTK not listening")
        local.run("done", "paired", peer)
        print("Paired with GTK, restarted and reopened inbox")
        path = root / NAME
        path.write_bytes(DATA)
        for conflict in (False, True):
            local.start("send", "127.0.0.1:49181", peer, str(path))
            if conflict:
                local.run("done", "error", "already exists")
                check(remote("duplicate") == "conflict", "Missing conflict")
            else:
                check(local.run("done", "sent", peer) == len(DATA), "Bad sent count")
                check(remote("verify") == "saved", "Missing GTK receipt")
            path.write_bytes(b"replacement")
        addr = local.run("listen", "127.0.0.1:0", False)
        check(remote(addr.split(":")[-1]) == "done", "GTK send failed")
        check(local.run("done", "received", peer) == len(DATA), "Bad incoming count")
        check((local.inbox / NAME).read_bytes() == DATA, "Different return contents")
        print(
            "PASS · bidirectional GTK, conflict and contents",
            len(DATA),
            hashlib.sha256(DATA).hexdigest(),
        )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", type=Path, required=True)
    parser.add_argument("--docker")
    parser.add_argument("--window", action="store_true")
    parser.add_argument("--container-peer", default="/build/release/cd-peer")
    parser.add_argument(
        "--screenshots",
        type=Path,
        help="Output directory inside the container (requires python3-pil)",
    )
    args = parser.parse_args()
    if args.window:
        gtk(args.peer, args.screenshots)
    elif args.docker:
        host(args)
    else:
        parser.error("--docker CONTAINER is required")
