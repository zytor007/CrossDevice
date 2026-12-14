"""Run with xvfb-run -a /usr/bin/python3 linux/test_workspace.py <cd-peer>."""

from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import time

from crossdevice import GLib, Gtk, Workspace, tr


def until(condition, *windows):
    end = time.monotonic() + 15
    while not condition():
        GLib.MainContext.default().iteration(False)
        if time.monotonic() > end:
            raise AssertionError(
                [
                    (
                        list(w.jobs),
                        [label.get_text() for label in w.status.values()],
                        w.inbox_status.get_text(),
                    )
                    for w in windows
                ]
            )
        time.sleep(0.005)


def pair(a, b, approve):
    b.wait_peer.emit("clicked")
    until(lambda: "127.0.0.1:" in b.status["pair"].get_text(), b)
    a.target.set_text(b.status["pair"].get_text().split()[-1])
    a.connect_peer.emit("clicked")
    until(lambda: a.code.get_text() and b.code.get_text(), a, b)
    code = b.code.get_text()
    assert len(code) == 6 and code == a.code.get_text()
    a.digits.set_text("12ab")
    assert not a.approve.is_sensitive()
    b.digits.set_text(code)
    b.approve.emit("clicked")
    a.digits.set_text(code if approve else f"{(int(code) + 1) % 1000000:06}")
    a.approve.emit("clicked")
    until(lambda: not a.jobs and not b.jobs, a, b)
    for local, remote in ((a, b), (b, a)):
        assert not local.code.get_text() and not local.digits.get_text()
        if approve:
            assert (
                local.devices.get_selected_item().get_string()
                == remote.identity.get_text()
            )
        else:
            assert local.devices.get_selected_item() is None


def check(peer, root):
    app = Gtk.Application()
    app.register()

    def open_window(name):
        w = Workspace(
            app,
            peer,
            root / name,
            name,
            root / f"{name} inbox",
            "127.0.0.1:0",
            "127.0.0.1:0",
        )
        w.present()
        until(lambda: w.pages.is_sensitive(), w)
        return w

    a = open_window("Studio A")
    b = open_window("工作站 B")
    try:
        pair(a, b, False)
        pair(a, b, True)
        b.close()
        b = open_window("工作站 B")
        assert b.devices.get_selected_item().get_string() == a.identity.get_text()
        b.pages.set_visible_child_name("serve")
        b.receive.emit("clicked")
        until(lambda: "127.0.0.1:" in b.status["serve"].get_text(), b)
        a.pages.set_visible_child_name("send")
        a.destination.set_text(b.status["serve"].get_text().split()[-1])
        file = root / "交换 🦀 01.txt"
        file.write_bytes(b"data\x00" * 65537)
        a.select_file(file)
        a.send.emit("clicked")
        until(
            lambda: "send" not in a.jobs and file.name in b.status["serve"].get_text(),
            a,
            b,
        )
        assert tr("Saved by receiver", "对方已保存") in a.status["send"].get_text()
        assert a.progress.get_fraction() == b.incoming.get_fraction() == 1
        saved = b.inbox / file.name
        assert saved.read_bytes() == file.read_bytes()
        file.write_bytes(b"replacement")
        a.send.emit("clicked")
        until(lambda: "send" not in a.jobs, a)
        assert "already exists" in a.status["send"].get_text()
        assert saved.read_bytes() == b"data\x00" * 65537
        b.receive.emit("clicked")
        until(lambda: not b.jobs, b)
        b.receive.emit("clicked")
        until(lambda: "127.0.0.1:" in b.status["serve"].get_text(), b)
        listener = b.jobs["serve"].process
        b.close()
        until(lambda: listener.poll() is not None, b)
        print(
            "GTK: denial, pairing, restart, receipts, conflict, stop and close passed"
        )
    finally:
        for window in app.get_windows():
            window.close()


if __name__ == "__main__":
    with TemporaryDirectory() as directory:
        check(Path(sys.argv[1]).resolve(), Path(directory))
