"""Process ownership and temporary clipboard permission for the GTK workspace."""

import json
import locale
import os
import signal
import subprocess
import threading
import time

from gi.repository import GLib, Gio, Gdk


def tr(en, zh):
    return zh if (locale.getlocale()[0] or "").startswith("zh") else en


class Job:
    """Keep pipe reads and process waits off the GTK main thread."""

    def __init__(self, command, deliver, *, control=False):
        self.deliver = deliver
        # Redraw work can keep default-idle callbacks waiting indefinitely.
        # Preserve ordering across one control pipe, including errors and exit.
        self.priority = GLib.PRIORITY_DEFAULT if control else GLib.PRIORITY_DEFAULT_IDLE
        self.can_continue_batch = False
        self.cancelled = False
        self.stale_input = False
        self.error = ""
        self.process = subprocess.Popen(
            command,
            env={
                **os.environ,
                "CROSSDEVICE_WORKSPACE_PID": str(os.getpid()),
                "CROSSDEVICE_WORKSPACE_STDIN": "1",
            },
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            encoding="utf-8",
        )
        threading.Thread(target=self.read, daemon=True).start()

    def post(self, event):
        GLib.idle_add(self.deliver, event, priority=self.priority)

    def read(self):
        with self.process as proc:
            try:
                for line in proc.stdout:
                    event = json.loads(line)
                    if event.get("event") == "input" or (
                        event.get("event") == "state"
                        and event.get("phase") in ("remote", "pending")
                    ):
                        # A responsive helper cannot detect a stalled GTK loop.
                        event["_queued_at"] = time.monotonic()
                    self.post(event)
            except (OSError, ValueError) as error:
                self.process.send_signal(signal.SIGINT)
                self.post(dict(event="error", message=str(error)))
        self.post(dict(event="exit", status=proc.returncode))

    def answer(self, digits):
        try:
            self.process.stdin.write(digits + "\n")
            self.process.stdin.flush()
        except (OSError, ValueError):
            # A timeout or disconnect may have closed the pipe first.
            pass

    def stop(self):
        if self.cancelled:
            return
        self.cancelled = True
        try:
            self.process.stdin.close()
        except (OSError, ValueError):
            pass
        # Older Unix helpers only handle SIGINT.
        self.process.send_signal(signal.SIGINT)
        # The last window may disappear before our daemon reader reaches
        # wait(). Keep a bounded waiter alive without blocking the GTK loop.
        threading.Thread(target=self.reap, daemon=False).start()

    def reap(self):
        try:
            self.process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            self.process.kill()
            try:
                self.process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                # A blocked kernel I/O operation must not hold up shutdown.
                pass


class SessionGuard:
    """Require a current unlocked logind session. Fail closed on logout or sleep."""

    def __init__(self, stop):
        self.bus = Gio.bus_get_sync(Gio.BusType.SYSTEM, None)
        name = "org.freedesktop.login1"
        flags = Gio.DBusProxyFlags.DO_NOT_AUTO_START
        path = self.bus.call_sync(
            name,
            "/org/freedesktop/login1",
            "org.freedesktop.login1.Manager",
            "GetSessionByPID",
            GLib.Variant("(u)", (os.getpid(),)),
            GLib.VariantType.new("(o)"),
            Gio.DBusCallFlags.NO_AUTO_START,
            1500,
            None,
        ).unpack()[0]
        self.session = Gio.DBusProxy.new_sync(
            self.bus,
            flags,
            None,
            name,
            path,
            "org.freedesktop.login1.Session",
            None,
        )
        if not self.active():
            raise ValueError("inactive session")
        self.watches = [
            self.session.connect("g-properties-changed", lambda *_: self.check(stop)),
            self.session.connect("notify::g-name-owner", lambda *_: self.check(stop)),
        ]
        self.sleep = self.bus.signal_subscribe(
            name,
            "org.freedesktop.login1.Manager",
            "PrepareForSleep",
            None,
            None,
            Gio.DBusSignalFlags.NONE,
            lambda *_: stop(),
        )

    def active(self):
        active = self.session.get_cached_property("Active")
        locked = self.session.get_cached_property("LockedHint")
        return bool(
            self.session.get_name_owner()
            and active is not None
            and locked is not None
            and active.unpack()
            and not locked.unpack()
        )

    def check(self, stop):
        if not self.active():
            stop()

    def close(self):
        for handler in self.watches:
            self.session.disconnect(handler)
        self.bus.signal_unsubscribe(self.sleep)


class TextSync:
    @staticmethod
    def mode(host, both):
        if both:
            return tr("Two-way", "双向同步")
        return tr("Receive only", "仅接收") if host else tr("Send only", "仅发送")

    def __init__(self, window, peer, host, both):
        self.window = window
        self.peer = peer
        self.guard = SessionGuard(window.stop_clip)
        self.deadline = time.monotonic() + 60
        self.mode_label = self.mode(host, both)
        self.send = both or not host
        self.receive = both or host
        self.board = window.get_clipboard()
        self.changed = None
        self.reader = None
        self.owned = None

    def active(self):
        return (
            self.window.sync is self
            and self.guard.active()
            and self.peer in self.window.trusted
            and time.monotonic() < self.deadline
            and not self.window.closed
        )

    def status(self, value):
        self.window.status["clipboard"].set_text(
            f"{self.mode_label} · {self.window.label(self.peer)} · {value}"
        )

    def answer(self, message):
        if self.active():
            self.window.jobs["clipboard"].answer(
                json.dumps(message, ensure_ascii=False)
            )

    def stop(self):
        self.deadline = 0
        if self.changed is not None:
            self.board.disconnect(self.changed)
        if self.reader:
            self.reader.cancel()
        self.guard.close()

    def on_change(self, board):
        if not self.active() or not self.send:
            return
        if self.owned is not None and board.get_content() is self.owned:
            return
        if self.reader:
            self.reader.cancel()
        self.reader = None
        formats = board.get_formats().get_mime_types()
        if any(
            "password" in t.lower() or "keepass" in t.lower() or "secret" in t.lower()
            for t in formats
        ):
            return
        reader = Gio.Cancellable()
        self.reader = reader

        def ready(board, result):
            if not self.active() or self.reader != reader:
                return
            self.reader = None
            try:
                content = board.read_text_finish(result)
            except GLib.Error:
                return
            if content and len(content.encode()) <= 4096:
                self.answer(dict(text=content))

        board.read_text_async(reader, ready)

    def event(self, event):
        if not self.active() or event.get("fingerprint") != self.peer:
            return
        kind = event["event"]
        if kind == "sync_ready":
            self.changed = self.board.connect("changed", self.on_change)
            self.status(tr("Connected · new copies only", "已连接，仅同步新复制的文本"))
        elif kind == "sync_apply" and self.receive:
            ok = False
            if self.reader is None:
                try:
                    self.owned = Gdk.ContentProvider.new_for_value(event["text"])
                    ok = self.board.set_content(self.owned)
                except (GLib.Error, ValueError, TypeError):
                    pass
            self.answer(dict(serial=event["serial"], applied=ok))
            self.status(
                tr("Received", "已接收")
                if ok
                else tr("Kept local copy", "保留了本机内容")
            )
        elif kind == "sync_receipt" and event["applied"]:
            self.status(tr("Applied by peer", "对方已写入"))
        else:
            self.status(tr("Skipped", "已跳过"))


class StatusItem:
    """Expose a restore-only item to desktops implementing StatusNotifier."""

    interface = "org.kde.StatusNotifierItem"
    xml = """<node><interface name="org.kde.StatusNotifierItem">
      <method name="Activate"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
      <method name="ContextMenu"><arg type="i" direction="in"/><arg type="i" direction="in"/></method>
      <property name="Category" type="s" access="read"/>
      <property name="Id" type="s" access="read"/>
      <property name="Title" type="s" access="read"/>
      <property name="Status" type="s" access="read"/>
      <property name="IconName" type="s" access="read"/>
    </interface></node>"""

    def __init__(self, bus, restore):
        self.bus = bus
        self.restore = restore
        node = Gio.DBusNodeInfo.new_for_xml(self.xml)
        self.object = bus.register_object(
            "/StatusNotifierItem", node.interfaces[0], self.activate, self.get, None
        )
        self.watch = Gio.bus_watch_name_on_connection(
            bus,
            "org.kde.StatusNotifierWatcher",
            Gio.BusNameWatcherFlags.NONE,
            self.register,
            None,
        )

    def register(self, bus, name, owner):
        bus.call(
            owner,
            "/StatusNotifierWatcher",
            name,
            "RegisterStatusNotifierItem",
            GLib.Variant("(s)", ("/StatusNotifierItem",)),
            None,
            Gio.DBusCallFlags.NONE,
            2000,
            None,
            None,
        )

    def activate(self, bus, sender, path, interface, method, args, call):
        self.restore()
        call.return_value(None)

    def get(self, bus, sender, path, interface, name):
        return GLib.Variant(
            "s",
            {
                "Category": "ApplicationStatus",
                "Id": "crossdevice",
                "Title": "CrossDevice",
                "Status": "Active",
                "IconName": "folder-download-symbolic",
            }[name],
        )

    def close(self):
        Gio.bus_unwatch_name(self.watch)
        self.bus.unregister_object(self.object)
