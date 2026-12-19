#!/usr/bin/env python3
"""Interrupt a test sender after a real GTK save on an isolated display."""

import argparse
import os
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

from interop import check, digest
from receipt_check import drop_after_commit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "linux"))
import cd_i18n as i18n  # noqa: E402
from crossdevice import Gtk, Workspace, style  # noqa: E402
from test_workspace import pair, until  # noqa: E402


def run(peer, root):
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
        w.present()
        until(lambda: w.pages.is_sensitive(), w)
        return w

    a, b = window("A"), window("B")
    try:
        pair(a, b, True)
        b.go("serve")
        b.receive.emit("clicked")
        until(lambda: "127.0.0.1:" in b.bound.get_text(), b)
        address = b.bound.get_text()
        a.go("send")
        src = root / "报告.txt"
        src.write_text("receipt-test" * 50, encoding="utf-8")
        target = b.inbox / src.name
        with patch.object(b, "notify_received") as notify:
            with drop_after_commit(address, target) as relay:
                a.destination.set_text(relay)
                a.select_file(src)
                a.send.emit("clicked")
                until(lambda: len(b.history) == 1, a, b)
                first = target.stat()
                check(digest(src) == digest(target), "Missing initial save")
                a.jobs["send"].process.kill()
                until(lambda: "send" not in a.jobs, a, b)
                check(
                    not a.queue[0].saved
                    and len(a.unfinished[b.identity.get_text()]) == 1,
                    "Lost task",
                )
                check(
                    ("原名" if i18n.language == "zh-CN" else "same name")
                    in a.queue[0].status,
                    "Missing recovery instructions",
                )
            a.destination.set_text(address)
            a.send.emit("clicked")
            until(
                lambda: (
                    "send" not in a.jobs
                    and ("未新增文件" if i18n.language == "zh-CN" else "no new file")
                    in b.status["serve"].get_text()
                ),
                a,
                b,
            )
            notify.assert_called_once_with()
            check(
                len(b.history) == 1 and list(b.inbox.iterdir()) == [target],
                "Duplicate save or history",
            )
            check(
                a.queue[0].saved
                and (
                    "已核实上次保存"
                    if i18n.language == "zh-CN"
                    else "Previous save confirmed"
                )
                in a.queue[0].status
                and not a.unfinished,
                "Sender recovery failed",
            )
            last = target.stat()
            check(
                last.st_ino == first.st_ino
                and last.st_mtime_ns == first.st_mtime_ns
                and digest(src) == digest(target),
                "File changed",
            )
    finally:
        for w in (a, b):
            w.quit_workspace()
    print(
        "PASS · GTK sender recovery, one saved file, one history entry and one notification request"
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", type=Path, required=True)
    args = parser.parse_args()
    check(os.environ.get("CD_ISOLATED_DISPLAY") == "1", "Use a disposable Xvfb display")
    with TemporaryDirectory() as directory:
        run(args.peer.resolve(), Path(directory))
