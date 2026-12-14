#!/usr/bin/python3
"""GTK 4 client for the current cd-peer JSON event interface."""

import argparse
import json
import locale
import os
from pathlib import Path
import signal
import socket
import subprocess
import threading

import gi

gi.require_version("Gtk", "4.0")
from gi.repository import GLib, Gtk, Pango  # noqa: E402


def tr(en, zh):
    return zh if (locale.getlocale()[0] or "").startswith("zh") else en


class Job:
    """Keep pipe reads and process waits off the GTK main thread."""

    def __init__(self, command, deliver):
        self.deliver = deliver
        self.cancelled = False
        self.error = False
        self.process = subprocess.Popen(
            command,
            env={**os.environ, "CROSSDEVICE_WORKSPACE_PID": str(os.getpid())},
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            encoding="utf-8",
        )
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        with self.process as proc:
            try:
                for line in proc.stdout:
                    GLib.idle_add(self.deliver, json.loads(line))
            except (OSError, ValueError) as error:
                self.process.send_signal(signal.SIGINT)
                GLib.idle_add(self.deliver, dict(event="error", message=str(error)))
        GLib.idle_add(self.deliver, dict(event="exit", status=proc.returncode))

    def answer(self, digits):
        try:
            self.process.stdin.write(digits + "\n")
            self.process.stdin.flush()
        except (OSError, ValueError):
            # A timeout or disconnect may have closed the pipe first.
            pass

    def stop(self):
        self.cancelled = True
        self.process.send_signal(signal.SIGINT)


def row(*widgets, vertical=False):
    box = Gtk.Box(
        spacing=12,
        orientation=Gtk.Orientation.VERTICAL
        if vertical
        else Gtk.Orientation.HORIZONTAL,
    )
    for widget in widgets:
        box.append(widget)
    return box


def text(value="", style=None):
    label = Gtk.Label(
        label=value, xalign=0, wrap=True, wrap_mode=Pango.WrapMode.WORD_CHAR
    )
    label.set_max_width_chars(58)
    if style:
        label.add_css_class(style)
    return label


def button(title, action, primary=False):
    widget = Gtk.Button(label=title)
    widget.connect("clicked", lambda _: action())
    if primary:
        widget.add_css_class("suggested-action")
    return widget


def address(port):
    return Gtk.Entry(placeholder_text=f"192.168.1.20:{port}", hexpand=True)


class Workspace(Gtk.ApplicationWindow):
    def __init__(
        self,
        app,
        peer,
        profile,
        name,
        inbox,
        pair_bind="0.0.0.0:49180",
        inbox_bind="0.0.0.0:49181",
    ):
        super().__init__(application=app, title="CrossDevice", default_width=600)
        self.command = [str(peer), "--events", str(profile), name]
        self.jobs = {}
        self.pair_bind = pair_bind
        self.inbox_bind = inbox_bind
        self.inbox = inbox
        self.source = None
        self.closed = False
        self.connect("close-request", self.close_workspace)

        self.device = text(name, "title-3")
        self.identity = text("", "dim-label")
        self.identity.set_selectable(True)
        self.identity.set_focusable(False)
        self.pages = Gtk.Stack(transition_type=Gtk.StackTransitionType.CROSSFADE)
        self.pages.add_titled(self.pair_page(), "pair", tr("Pair", "配对设备"))
        self.pages.add_titled(self.send_page(), "send", tr("Send", "发送文件"))
        self.pages.add_titled(self.inbox_page(), "serve", tr("Inbox", "收件箱"))
        self.status = {key: text() for key in ("pair", "send", "serve")}
        for key, label in self.status.items():
            label.set_selectable(True)
            self.pages.get_child_by_name(key).append(label)
        self.inbox_status = text(tr("Inbox off", "收件已关闭"), "dim-label")
        self.inbox_status.set_hexpand(True)
        top = row(
            Gtk.Image(file=str(Path(__file__).with_suffix(".svg")), pixel_size=52),
            row(self.device, self.identity, vertical=True),
        )
        layout = row(
            top,
            Gtk.Separator(),
            Gtk.StackSwitcher(stack=self.pages, halign=Gtk.Align.CENTER),
            self.pages,
            Gtk.Separator(),
            self.inbox_status,
            vertical=True,
        )
        layout.set_spacing(20)
        for edge in ("top", "bottom", "start", "end"):
            layout.set_property("margin-" + edge, 24)
        self.set_child(layout)
        self.set_titlebar(Gtk.HeaderBar())
        self.pages.set_sensitive(False)
        self.run_peer("peers")

    def pair_page(self):
        self.target = address(49180)
        self.connect_peer = button(
            tr("Connect", "连接对方"),
            lambda: self.run_peer("pair", self.target.get_text().strip()),
            True,
        )
        self.wait_peer = button(
            tr("Wait on this device", "在本机等待"),
            lambda: self.run_peer("pair-listen", self.pair_bind),
        )
        self.start_pair = row(
            text(
                tr(
                    "Enter the other device’s pairing address, or wait here for up to 60 seconds.",
                    "输入对方的配对地址，或在本机等待连接。等待时间为 60 秒。",
                )
            ),
            row(self.target, self.connect_peer),
            self.wait_peer,
            vertical=True,
        )
        self.code = text("", "title-1")
        self.digits = Gtk.Entry(
            max_length=6,
            input_purpose=Gtk.InputPurpose.DIGITS,
            hexpand=True,
            placeholder_text=tr(
                "Six digits on the other screen", "输入对方屏幕上的六位数字"
            ),
        )
        self.approve = button(tr("Confirm", "确认配对"), self.confirm, True)
        self.digits.connect(
            "changed",
            lambda entry: self.approve.set_sensitive(
                len(entry.get_text()) == 6
                and entry.get_text().isascii()
                and entry.get_text().isdigit()
            ),
        )
        self.approve.set_sensitive(False)
        self.digits.connect("activate", lambda _: self.confirm())
        self.challenge = row(
            self.code,
            text(
                tr(
                    "Compare both screens. If the codes differ, cancel.",
                    "请核对两端屏幕，数字不一致时请取消。",
                )
            ),
            row(self.digits, self.approve),
            vertical=True,
        )
        self.cancel = button(
            tr("Cancel pairing", "取消配对"), lambda: self.jobs["pair"].stop()
        )
        self.challenge.set_visible(False)
        self.cancel.set_visible(False)
        return row(
            text(tr("Pair a device", "建立信任"), "title-2"),
            self.start_pair,
            self.challenge,
            self.cancel,
            vertical=True,
        )

    def send_page(self):
        self.devices = Gtk.DropDown(model=Gtk.StringList.new([]), hexpand=True)
        self.destination = address(49181)
        self.file = text(
            tr("Choose a single file, up to 4 GiB.", "请选择单个文件，最大 4 GiB。"),
            "dim-label",
        )
        self.select = button(
            tr("Choose file…", "选择文件…"), lambda: self.choose(False)
        )
        self.send = button(tr("Send file", "发送文件"), self.send_file, True)
        self.stop_send = button(
            tr("Cancel", "取消发送"), lambda: self.jobs["send"].stop()
        )
        self.stop_send.set_visible(False)
        self.send_form = row(
            text(tr("Trusted fingerprint", "已配对设备指纹")),
            self.devices,
            text(tr("Remote inbox address", "对方收件地址")),
            self.destination,
            row(self.select, self.file),
            self.send,
            vertical=True,
        )
        self.progress = Gtk.ProgressBar()
        return row(
            text(tr("Send a file", "发送文件"), "title-2"),
            self.send_form,
            self.stop_send,
            self.progress,
            vertical=True,
        )

    def inbox_page(self):
        self.folder = text(str(self.inbox), "dim-label")
        self.folder.set_selectable(True)
        self.browse = button(
            tr("Choose folder…", "选择目录…"), lambda: self.choose(True)
        )
        self.receive = button(
            tr("Start receiving", "开启收件"), self.toggle_inbox, True
        )
        self.incoming = Gtk.ProgressBar()
        return row(
            text(tr("Local inbox", "本机收件箱"), "title-2"),
            text(
                tr(
                    "While open, any paired device can send files to this folder. Existing files are kept.",
                    "开启后，所有已配对的设备均可发来文件。同名文件会被拒收。",
                )
            ),
            row(self.browse, self.folder),
            self.receive,
            self.incoming,
            vertical=True,
        )

    def choose(self, folder):
        title = (
            tr("Inbox folder", "收件目录")
            if folder
            else tr("Select a file", "选择文件")
        )
        action = (
            Gtk.FileChooserAction.SELECT_FOLDER
            if folder
            else Gtk.FileChooserAction.OPEN
        )
        dialog = Gtk.FileChooserNative.new(title, self, action, None, None)
        dialog.set_modal(True)

        def selected(chooser, result):
            if result == Gtk.ResponseType.ACCEPT and chooser.get_file():
                path = chooser.get_file().get_path()
                if path:
                    if folder:
                        self.inbox = Path(path)
                        self.folder.set_text(path)
                    else:
                        self.select_file(Path(path))
            chooser.destroy()

        dialog.connect("response", selected)
        dialog.show()

    def select_file(self, path):
        self.source = path
        self.file.set_text(path.name)
        self.file.set_tooltip_text(str(path))
        self.progress.set_fraction(0)
        self.status["send"].set_text("")

    def send_file(self):
        selected = self.devices.get_selected_item()
        if not selected or not self.source:
            self.status["send"].set_text(
                tr("Pair a device and select a file first.", "请先配对设备并选择文件。")
            )
            return
        self.progress.set_fraction(0)
        self.run_peer(
            "send",
            self.destination.get_text().strip(),
            selected.get_string(),
            str(self.source),
        )

    def toggle_inbox(self):
        if "serve" in self.jobs:
            self.jobs["serve"].stop()
            self.receive.set_sensitive(False)
        else:
            self.run_peer("serve", self.inbox_bind, str(self.inbox))

    def confirm(self):
        if self.challenge.is_visible() and self.approve.is_sensitive():
            self.jobs["pair"].answer(self.digits.get_text())
            self.clear_code()
            self.status["pair"].set_text(
                tr("Waiting for confirmation…", "等待对方确认…")
            )

    def clear_code(self):
        self.challenge.set_visible(False)
        self.code.set_text("")
        self.digits.set_text("")

    def busy(self, key, active):
        if key == "pair":
            self.start_pair.set_visible(not active)
            self.cancel.set_visible(active)
            self.clear_code()
        elif key == "serve":
            self.browse.set_sensitive(not active)
            self.receive.set_sensitive(True)
            self.receive.set_label(
                tr("Stop receiving", "停止收件")
                if active
                else tr("Start receiving", "开启收件")
            )
            if not active:
                self.inbox_status.set_text(tr("Inbox off", "收件已关闭"))
                self.incoming.set_fraction(0)
        elif key == "send":
            self.send_form.set_sensitive(not active)
            self.stop_send.set_visible(active)

    def run_peer(self, operation, *args):
        key = "pair" if operation == "pair-listen" else operation
        if key in self.jobs:
            return
        try:
            self.jobs[key] = Job(
                [*self.command, operation, *args], lambda event: self.handle(key, event)
            )
        except OSError as error:
            self.status.get(key, self.inbox_status).set_text(str(error))
            return
        self.busy(key, True)
        if key != "peers":
            self.status[key].set_text(tr("Connecting…", "正在连接…"))

    def handle(self, key, event):
        if self.closed:
            return
        kind = event["event"]
        status = self.status.get(key, self.inbox_status)
        if kind == "exit":
            job = self.jobs.pop(key)
            self.busy(key, False)
            if job.cancelled:
                status.set_text(tr("Stopped", "已停止"))
            elif event["status"] and not job.error:
                status.set_text(tr("cd-peer exited unexpectedly", "cd-peer 意外退出"))
            elif key == "peers" and not event["status"]:
                self.pages.set_sensitive(True)
                if self.devices.get_selected_item():
                    self.pages.set_visible_child_name("send")
            return
        if kind == "identity" and key == "peers":
            self.identity.set_text(event["fingerprint"])
            self.device.set_text(event["name"])
        elif kind in ("peer", "paired"):
            model = self.devices.get_model()
            peer = event["fingerprint"]
            items = [item.get_string() for item in model]
            if peer not in items:
                model.append(peer)
            if kind == "paired":
                self.devices.set_selected(
                    items.index(peer) if peer in items else len(items)
                )
                status.set_text(tr("Paired · ", "已配对 · ") + peer)
                self.clear_code()
        elif kind == "compare":
            self.code.set_text(event["code"])
            status.set_text(
                f"{event['name']} · {event['address']}\n{event['fingerprint']}"
            )
            self.challenge.set_visible(True)
            self.digits.grab_focus()
        elif kind == "listening":
            if key == "serve":
                self.inbox_status.set_text(
                    tr("Inbox on · UDP ", "正在收件 · UDP ")
                    + event["address"].rsplit(":", 1)[1]
                )
            addr = event["address"]
            if addr.startswith("0.0.0.0:"):
                port = addr.split(":")[1]
                status.set_text(
                    tr(
                        f"Use this device’s LAN address and UDP port {port} on the other device.",
                        f"请在对方设备输入本机的局域网 IP 和端口 {port}。",
                    )
                )
            else:
                status.set_text(tr("Listening on ", "正在监听 ") + addr)
        elif kind in ("progress", "receiving"):
            bar = self.progress if key == "send" else self.incoming
            bar.set_fraction(event["bytes"] / max(1, event["total"]))
            status.set_text(f"{event['bytes']:,} / {event['total']:,} B")
        elif kind in ("sent", "received"):
            sent = kind == "sent"
            (self.progress if sent else self.incoming).set_fraction(1)
            saved = (
                tr("Saved by receiver", "对方已保存")
                if sent
                else tr("Saved locally", "已保存到本机")
            )
            status.set_text(
                f"{saved} · {Path(event['path']).name} · {event['bytes']:,} B\n{event['fingerprint']}"
            )
        elif kind == "error":
            self.jobs[key].error = True
            status.set_text(event["message"])
            if key == "pair":
                self.clear_code()

    def close_workspace(self, *_):
        self.closed = True
        for job in self.jobs.values():
            job.stop()


def main():
    peer = Path(__file__).resolve().with_name("cd-peer")
    downloads = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_DOWNLOAD)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", type=Path, default=peer)
    parser.add_argument(
        "--profile",
        type=Path,
        default=Path(GLib.get_user_data_dir()) / "crossdevice" / "peer",
    )
    parser.add_argument("--name", default=socket.gethostname())
    parser.add_argument("--pair-bind", default="0.0.0.0:49180")
    parser.add_argument("--inbox-bind", default="0.0.0.0:49181")
    parser.add_argument(
        "--inbox",
        type=Path,
        default=Path(downloads or Path.home() / "Downloads") / "CrossDevice",
    )
    args = parser.parse_args()
    app = Gtk.Application(application_id="app.crossdevice.Peer")

    def activate(app):
        window = app.get_active_window() or Workspace(
            app,
            args.peer.resolve(),
            args.profile,
            args.name,
            args.inbox,
            args.pair_bind,
            args.inbox_bind,
        )
        window.present()

    app.connect("activate", activate)
    return app.run([])


if __name__ == "__main__":
    raise SystemExit(main())
