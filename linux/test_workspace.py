"""Run with xvfb-run -a /usr/bin/python3 linux/test_workspace.py <cd-peer>."""

from pathlib import Path
import sys
import os
import socket
from tempfile import TemporaryDirectory
from unittest.mock import patch
import time

import cd_i18n as i18n  # noqa: E402
from crossdevice import GLib, Gtk, Gdk, Gio, Workspace, style, LayoutPreview, Job


def expected(zh, en):
    if i18n.language == "qps-ploc":
        return i18n.pseudo(en).strip("⟦⟧")
    return zh if i18n.language == "zh-CN" else en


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
    a.target.set_text(b.listeners["pair"][0])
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


def check_reap():
    # A helper blocked after stdin closure must not delay the GTK thread.
    ready = []
    script = (
        "import signal,time; signal.signal(signal.SIGINT,signal.SIG_IGN); "
        "print('{}',flush=True); time.sleep(10)"
    )
    job = Job([sys.executable, "-c", script], ready.append)
    try:
        until(lambda: ready)
        job.stop()
        job.stop()
        assert job.process.returncode is None
        start = time.monotonic()
        until(lambda: job.process.returncode is not None)
        assert time.monotonic() - start < 5 and job.process.returncode < 0
    finally:
        if job.process.poll() is None:
            job.process.kill()
            job.process.wait()
    print("GTK: stalled helper reaped without blocking the window")


def check_localized_layout(window):
    """Measure Pango's final allocations, after navigation and live relabeling."""

    def labels(widget):
        if not widget.get_mapped():
            return
        if isinstance(widget, Gtk.Label) and widget.get_text().strip():
            yield widget
        child = widget.get_first_child()
        while child:
            yield from labels(child)
            child = child.get_next_sibling()

    transition = window.pages.get_transition_type()
    window.pages.set_transition_type(Gtk.StackTransitionType.NONE)
    for size in [(800, 550), (1040, 720)]:
        window.set_default_size(*size)
        measured = 0
        for key in window.nav:
            window.go(key)
            # Two completed frame cycles include any queued resize.
            ticks = []

            def frame(*_):
                ticks.append(True)
                return len(ticks) < 3

            window.add_tick_callback(frame)
            until(lambda: len(ticks) == 3, window)
            for label in labels(window):
                text = label.get_text()
                if "⟦" not in text:
                    continue
                layout = label.get_layout()
                width, height = layout.get_pixel_size()
                measured += 1
                assert not layout.is_ellipsized(), key
                # Pango rounds to whole pixels.
                assert width <= label.get_width() + 1, (key, width, label.get_width())
                assert height <= label.get_height() + 1, (
                    key,
                    height,
                    label.get_height(),
                )
        assert measured >= len(window.nav)
        print("GTK: pseudo layout", window.get_width(), window.get_height(), measured)
    window.set_default_size(800, 550)
    window.go("pair")
    window.pages.set_transition_type(transition)


def check(peer, root):
    layout = LayoutPreview(dict(mm_w=480, mm_h=300), dict(mm_w=270, mm_h=480))
    assert layout.local[0] == layout.other[1]
    for side in range(4):
        for offset in (-100, -20, 0, 25, 100):
            assert layout.snap(side, *layout.delta(side, offset)) == (side, offset)
            for (x, y), (w, h) in zip(
                layout.positions(side, offset),
                (layout.local, layout.other),
                strict=True,
            ):
                assert 0 <= x <= layout.width - w and 0 <= y <= layout.height - h
    assert layout.snap(2, *layout.delta(0, 15)) == (0, 15)
    equal = LayoutPreview(dict(mm_w=480, mm_h=300), None)
    for side in range(4):
        span = equal.edge(side, 25, 8, 31)
        assert (
            span.lands
            and abs(span.usable_lo - 0.31) < 1e-9
            and abs(span.usable_hi - 0.94) < 1e-9
        )
        assert not equal.edge(side, 25, 8, 30).lands
        assert equal.edge(side, -75, 8, 15).valid
        assert not equal.edge(side, -76, 8, 15).valid
        assert not equal.edge(side, 100, 0, 100).lands
        assert equal.snap(side, *equal.delta(side, -3)) == (side, 0)
    print("GTK: portrait, landscape, four sides and extreme offsets passed")
    app = Gtk.Application()
    app.register()
    style()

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
        w.set_default_size(800, 550)
        w.present()
        until(lambda: w.pages.is_sensitive() and w.get_width() > 0, w)
        assert w.brand_label.get_layout().get_line_count() == 1
        return w

    a = open_window("Studio A")
    b = open_window("工作站 B")
    try:
        original = i18n.language
        token = a.identity.get_text()
        a.target.set_text("192.0.2.7:51200")
        for idx in (1, 2, 3, i18n.CHOICES.index(original)):
            a.language_menu.set_selected(idx)
            assert i18n.read_choice(a.profile_dir) == i18n.language == i18n.CHOICES[idx]
            assert a.nav["pair"].get_child().get_last_child().get_text() == i18n.tr(
                "ui.devices"
            )
            assert a.target.get_text() == "192.0.2.7:51200"
            assert token == a.identity.get_text() and not a.jobs
            assert i18n.read_choice(b.profile_dir) == "system"
            if idx == 3 and i18n.language != original:
                check_localized_layout(a)
        if original == "qps-ploc":
            check_localized_layout(a)
        print(
            "GTK: live languages, identity, manual address and independent preferences passed"
        )
        # Replay interface changes while real jobs remain bound to loopback.
        with patch(
            "crossdevice.addresses", return_value=["192.0.2.8", "192.0.2.9"]
        ) as ips:
            b.receive.emit("clicked")
            until(lambda: "127.0.0.1:" in b.bound.get_text(), b)
            # Feed a synthetic progress event on the loopback listener.
            b.handle(
                "serve",
                {
                    "event": "receiving",
                    "bytes": 1 << 20,
                    "total": 1 << 32,
                    "rate": 1572864,
                    "eta": 2730,
                },
            )
            shown = b.status["serve"].get_text()
            assert shown.startswith("1,048,576 / 4,294,967,296 B")
            assert i18n.tr("ui.mib_s_s_left", "1.5", 2730) in shown
            b.incoming_item = None
            b.incoming.set_fraction(0)
            b.status["serve"].set_text("")
            print("GTK: 4 GiB progress, decimal rate and ETA passed")
            fixed = b.bound.get_text()
            b.handle("serve", {"event": "listening", "address": "0.0.0.0:51129"})
            assert b.bound.get_text() == "192.0.2.8:51129  ·  192.0.2.9:51129"
            b.target.set_text("192.0.2.7:51200")
            ips.return_value = []
            b.refresh_addresses()
            assert (
                "192.0.2." not in b.bound.get_text() and "51129" in b.bound.get_text()
            )
            b.status["serve"].set_text("64 / 128 B")
            ips.return_value = ["192.0.2.17"]
            b.refresh_addresses()
            assert b.bound.get_text() == "192.0.2.17:51129"
            assert b.status["serve"].get_text() == "64 / 128 B"
            assert b.target.get_text() == "192.0.2.7:51200"
            b.handle("serve", {"event": "listening", "address": fixed})
            b.refresh_addresses()
            assert b.bound.get_text() == fixed
            b.receive.emit("clicked")
            until(lambda: not b.jobs, b)
            b.refresh_addresses()
            assert not b.bound.get_text()
        print(
            "GTK: LAN changes, fixed binding, port, manual address and progress preserved"
        )
        pair(a, b, False)
        pair(a, b, True)
        if os.environ.get("CD_ISOLATED_DISPLAY") == "1":
            a.go("clipboard")
            b.go("clipboard")
            content = "clipboard-fixture 🦀\n第二行"
            board = a.get_clipboard()
            assert board.set_content(Gdk.ContentProvider.new_for_value(content))
            b.start_clip(a.identity.get_text(), True, "127.0.0.1:0")
            until(lambda: "127.0.0.1:" in b.status["clipboard"].get_text(), b)
            a.clip_address.set_text(b.listeners["clipboard"][0])
            a.start_clip(b.identity.get_text(), False)
            until(lambda: not a.clip_peer and not b.clip_peer, a, b)
            assert a.clip_tag and a.clip_tag == b.clip_tag, [
                w.status["clipboard"].get_text() for w in (a, b)
            ]
            stored = []
            board.read_text_async(
                None,
                lambda board, result: stored.append(board.read_text_finish(result)),
            )
            until(lambda: stored, a, b)
            assert stored == [content]
            assert not a.history and not b.history
            assert all(
                "clipboard-fixture" not in w.metadata.read_text() for w in (a, b)
            )
            b.start_clip(a.identity.get_text(), True, "127.0.0.1:0")
            until(lambda: "127.0.0.1:" in b.status["clipboard"].get_text(), b)
            b.stop_clip()
            until(lambda: not b.jobs, b)

            with patch("cd_desktop.SessionGuard") as guard:
                guard.return_value.active.return_value = True
                b.start_sync(a.identity.get_text(), True, False, "127.0.0.1:0")
                until(lambda: "127.0.0.1:" in b.status["clipboard"].get_text(), b)
                a.clip_address.set_text(b.listeners["clipboard"][0])
                a.start_sync(b.identity.get_text(), False, False)
                until(
                    lambda: (
                        a.sync
                        and a.sync.changed is not None
                        and b.sync
                        and b.sync.changed is not None
                    ),
                    a,
                    b,
                )
                # Both test windows share this isolated display. The resulting
                # local echo can immediately replace the receipt status.
                with patch.object(a.sync, "event", wraps=a.sync.event) as events:
                    assert board.set_content(
                        Gdk.ContentProvider.new_for_value("synthetic-autosync")
                    )
                    until(
                        lambda: any(
                            call.args[0].get("applied") is True
                            for call in events.call_args_list
                        ),
                        a,
                        b,
                    )
                    until(
                        lambda: any(
                            call.args[0]["event"] == "sync_skipped"
                            for call in events.call_args_list
                        ),
                        a,
                        b,
                    )
                guard.call_args.args[0]()
                until(lambda: not a.jobs and not b.jobs, a, b)
                assert all(
                    "synthetic-autosync" not in w.metadata.read_text() for w in (a, b)
                )
                print(
                    "GTK: temporary one-way sync, isolated clipboard and simulated lock passed"
                )
            print(
                "GTK: isolated clipboard text, OS write receipt and cancellation passed"
            )
        a.go("control")
        b.go("control")
        b.input_bind = "127.0.0.1:0"
        assert not a.exchange.get_active() and not b.exchange.get_active()
        a.exchange.set_active(True)
        b.exchange.set_active(True)
        b.start_input(True)
        until(lambda: "127.0.0.1:" in b.input_status.get_text(), b)
        bind = b.listeners["control"][0]
        a.input_address.set_text(bind)
        a.start_input(False)

        def phase(value):
            until(lambda: a.control_phase == b.control_phase == value, a, b)

        phase("local")
        a.input_request.emit("clicked")
        a.take_input()  # Simulated loss of focus before a pending event can be dispatched.
        until(
            lambda: (
                a.control_serial == b.control_serial == 1
                and a.control_phase == b.control_phase == "local"
            ),
            a,
            b,
        )
        a.input_request.emit("clicked")
        phase("pending")
        b.input_reject.emit("clicked")
        phase("local")
        until(lambda: a.remote_samples and b.remote_samples, a, b)
        assert a.remote_samples[0]["width"] == b.samples[0]["width"]
        a.direction.set_selected(0)
        a.offset.set_value(10)
        # Edit before the first helper reply can be dispatched. Use an
        # ignored input as a FIFO barrier, then check the obsolete reply.
        barrier = []
        handle = a.handle

        def observe(key, event):
            handle(key, event)
            if key == "control" and event["event"] == "ignored":
                barrier.append(True)

        a.handle = observe
        a.preview_screen()
        a.direction.set_selected(2)
        a.control_command("text stale")
        until(lambda: barrier, a)
        assert a.mapped_side is None, "a late mapping re-enabled the old edge"
        a.handle = handle
        a.preview_screen()
        a.clear_mapping()
        a.direction.set_selected(0)
        a.offset.set_value(96)
        a.preview_screen()
        until(lambda: not a.map_pending, a)
        assert a.mapped_side is None
        assert (
            expected("减小偏移", "Reduce the offset") in a.status["layout"].get_text()
        )
        a.offset.set_value(10)
        a.preview_screen()
        until(lambda: a.mapped_side == "left", a)
        assert expected("可交接", "Usable edge") in a.status["layout"].get_text()
        a.try_border(60, 50, 120, 100)
        a.try_border(2, 50, 120, 100)
        phase("pending")
        b.input_accept.emit("clicked")
        phase("remote")
        a.input_line.set_text("编辑 🦀")
        a.input_send.emit("clicked")
        a.move_input(None, 15, 15)
        until(lambda: b.input_buffer.get_char_count() and b.marker.get_visible(), a, b)
        assert b.input_buffer.get_text(*b.input_buffer.get_bounds(), False) == "编辑 🦀"
        assert b.input_escape(None, Gdk.KEY_Escape)
        b.input_event(dict(event="state", phase="remote", serial=b.control_serial))
        b.input_event(
            dict(event="input", serial=b.control_serial, input={"Text": "late"})
        )
        assert not b.control_allowed and not b.marker.get_visible()
        assert b.input_buffer.get_text(*b.input_buffer.get_bounds(), False) == "编辑 🦀"
        phase("local")
        b.input_event(dict(event="state", phase="local", serial=4))
        b.input_event(dict(event="state", phase="remote", serial=4))
        assert b.control_phase == "local" and not b.control_allowed
        a.refresh_monitors(a.monitors)
        until(lambda: not a.jobs and not b.jobs, a, b)
        assert (
            not a.remote_samples
            and not b.remote_samples
            and not a.exchange.get_active()
        )
        a.go("send")
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
            udp.bind(("127.0.0.1", int(bind.split(":")[-1])))
        print(
            "GTK: explicit handoff, rejection, app-only input, take back and session cleanup passed"
        )
        peer_b = b.identity.get_text()
        assert not a.scan.get_active()
        a.scan.set_active(True)
        until(
            lambda: "discover" in a.jobs and "onnect" not in a.scan_status.get_text(), a
        )
        original = a.destination.get_text()
        candidate = dict(
            name="Demo",
            platform="Windows",
            fingerprint=peer_b,
            service="files",
            address="192.0.2.2:49181",
            addresses=["192.0.2.2:49181", "[fe80::5%3]:49181"],
        )
        a.display_nearby([candidate])
        assert a.inbox_address(peer_b) == candidate["address"]
        assert a.routes.get_visible()
        assert a.inbox_routes(peer_b) == candidate["addresses"]
        # A new service can arrive while the queue still owns the old address.
        a.pending = [object()]
        latest = "192.0.2.9:49190"
        a.display_nearby([dict(candidate, address=latest, addresses=[latest])])
        assert a.destination.get_text() == candidate["address"]
        a.pending.clear()
        a.next_item()
        assert a.destination.get_text() == latest, "stale route after batch completion"
        a.display_nearby([])
        assert a.destination.get_text() == original
        a.display_nearby([candidate])
        a.route_rows.get_last_child().emit("clicked")
        assert a.destination.get_text() == candidate["addresses"][1]
        a.rename(peer_b, "其他地址")
        assert a.destination.get_text() == candidate["addresses"][1], (
            "rename lost manual route"
        )
        a.route_rows.get_first_child().emit("clicked")
        a.display_nearby([])
        assert not a.routes.get_visible()
        assert a.destination.get_text() == candidate["address"]
        a.choose_route(peer_b, candidate["addresses"][1])
        assert a.destination.get_text() == candidate["address"]
        a.destination.set_text("127.0.0.1:5522")
        a.refresh_devices()
        a.display_nearby([candidate])
        a.display_nearby([])
        assert a.destination.get_text() == "127.0.0.1:5522"
        a.display_nearby([candidate])
        assert (
            a.auto_route.get_visible() and a.destination.get_text() == "127.0.0.1:5522"
        )
        a.contacts[peer_b]["address"] = candidate["addresses"][1]
        a.auto_route.emit("clicked")
        assert (
            not a.manual_route and a.destination.get_text() == candidate["addresses"][1]
        )
        a.display_nearby([dict(candidate, addresses=[candidate["address"]])])
        assert a.destination.get_text() == candidate["address"]
        a.contacts[peer_b]["address"] = original
        a.destination.set_text(original)
        a.scan.set_active(False)
        until(lambda: not a.jobs, a)
        assert a.inbox_address(peer_b) == original
        print(
            "GTK: discovery toggle, suggested route, manual override and shutdown passed"
        )
        a.go("control")
        a.reset_screen()
        a.drag_screen(None, 0, a.preview.local[1] * 0.96)
        assert "25%" in a.range_hint.get_text() and not a.marks[-1].get_visible()
        a.drag_screen(None, -270, 0)
        assert a.direction.get_selected() == 0 and a.marks[-1].get_visible()
        a.move_screen(None, -270, 0)
        assert a.direction.get_selected() == 0
        a.preview_screen()
        until(lambda: not a.jobs, a)
        assert "(" in a.status["layout"].get_text(), a.status["layout"].get_text()
        a.preview_screen()
        a.edge.set_value(1)
        until(lambda: not a.jobs, a)
        assert not a.status["layout"].get_text()
        a.preview_screen()
        until(lambda: not a.jobs, a)
        assert (
            expected("试算点在范围外", "Preview outside range")
            in a.status["layout"].get_text()
        )
        a.rename(peer_b, "书房")
        a.local_label.set_text("手提电脑")
        a.set_label()
        a.theme.set_selected(2)
        b.close()
        b = open_window("工作站 B")
        assert b.devices.get_selected_item().get_string() == a.identity.get_text()
        b.pages.set_visible_child_name("serve")
        b.receive.emit("clicked")
        until(lambda: "127.0.0.1:" in b.status["serve"].get_text(), b)
        a.pages.set_visible_child_name("send")
        a.destination.set_text(b.listeners["serve"][0])
        file = root / "交换 🦀 01.txt"
        file.write_bytes(b"data\x00" * 65537)
        a.select_file(file)
        a.send.emit("clicked")
        # Drive the real queue row synchronously before the GTK loop reads the helper.
        assert a.active_status.is_sensitive() and not a.file_actions.get_visible()
        assert not a.recipient.is_sensitive()
        a.handle("send", dict(event="preparing", phase="hashing", bytes=2, total=3))
        assert "66%" in a.active_status.get_text() and a.progress.get_fraction() == 0
        for kind, done, label in [
            (
                "waiting",
                1,
                expected("等待传输继续", "Waiting for progress"),
            ),
            ("progress", 2, expected("正在发送…", "Sending…")),
            (
                "waiting",
                3,
                expected("等待保存回执", "Waiting for save receipt"),
            ),
        ]:
            a.handle("send", dict(event=kind, bytes=done, total=3))
            assert a.active_status.get_text() == a.current.status
            assert a.current.status == (
                "⟦" + label + "⟧" if i18n.language == "qps-ploc" else label
            )
            assert not a.current.saved
        until(
            lambda: "send" not in a.jobs and file.name in b.status["serve"].get_text(),
            a,
            b,
        )
        assert (
            expected("对方已保存", "Saved by receiver") in a.status["send"].get_text()
        )
        assert a.progress.get_fraction() == b.incoming.get_fraction() == 1
        saved = b.inbox / file.name
        assert saved.read_bytes() == file.read_bytes()
        assert a.queue[0].saved
        addr = a.destination.get_text()
        a.close()
        a = open_window("Studio A")
        assert a.label(peer_b) == "书房"
        assert a.theme.get_selected() == 2
        assert a.identity.get_text() == b.trusted[0]
        assert a.device.get_text() == "手提电脑"
        assert a.destination.get_text() == addr
        assert len(a.history) == 1 and a.history[0]["file"] == file.name
        assert (a.metadata.stat().st_mode & 0o777) == 0o600
        from crossdevice import history_status

        row = a.history[0]
        assert row["receipt"] == "sent" and row["bytes"] == file.stat().st_size
        assert b.history[0]["receipt"] == "received"
        previous = a.language_menu.get_selected()
        a.go("history")
        for idx in (1, 2, 3, previous):
            a.language_menu.set_selected(idx)
            a.filter.set_selected(1)
            a.search.set_text(i18n.tr("ui.saved_by_receiver"))
            a.show_history()
            assert len(a.visible_history) == 1
            shown = (
                a.history_rows.get_row_at_index(0)
                .get_child()
                .get_first_child()
                .get_next_sibling()
            )
            assert (
                shown.get_text()
                == f"{i18n.tr('ui.saved_by_receiver')} · {row['bytes']:,} B"
            )
            assert i18n.tr("ui.saved_locally") in history_status(b.history[0])
            assert i18n.tr("ui.previous_save_confirmed") in history_status(
                dict(row, receipt="confirmed")
            )
            assert history_status({"status": "legacy {1}"}) == "legacy {1}"
            for size in (-1, True, 2**32 + 1, "4"):
                assert history_status(dict(row, bytes=size)) == row["status"]
        a.search.set_text("")
        a.filter.set_selected(0)
        print(
            "GTK: reopened receipt history, translated filter, invalid and legacy rows passed"
        )
        # Reopen before checking lazy creation on a never-visited history page.
        a.close()
        a = open_window("Studio A")
        assert a.destination.get_text() == addr
        file.write_bytes(b"replacement")
        a.retry(a.history[0])
        a.send.emit("clicked")
        until(lambda: "send" not in a.jobs, a)
        assert (
            expected("同名文件已存在", "already exists") in a.status["send"].get_text()
        ), a.status["send"].get_text()
        assert saved.read_bytes() == b"data\x00" * 65537
        small = root / "空 文件.txt"
        small.write_bytes(b"")
        other = root / "Slide 01.pdf"
        other.write_bytes(b"pages")
        a.clear_queue()
        dropped = Gdk.FileList.new_from_list(
            [Gio.File.new_for_path(str(p)) for p in (small, file, other)]
        )
        assert a.drop.emit("drop", dropped, 0.0, 0.0)
        a.send.emit("clicked")
        first_row = a.file_rows.get_row_at_index(0)
        until(lambda: a.current is not a.queue[0], a, b)
        assert a.file_rows.get_row_at_index(0) is first_row
        assert first_row.get_child().get_last_child().get_text() == a.queue[0].status
        assert a.history_rows.get_first_child() is None
        a.go("history")
        until(lambda: "send" not in a.jobs, a, b)
        assert a.history_rows.get_row_at_index(4) is not None
        previous_history_row = a.history_rows.get_row_at_index(0)
        assert a.history_rows.get_row_at_index(5) is None
        a.go("send")
        assert [d.saved for d in a.queue] == [True, False, True]
        assert a.batch_progress.get_fraction() == 2 / 3
        assert (
            "2/3" in a.batch_summary.get_text() and "16 B" in a.batch_summary.get_text()
        )
        assert [item["name"] for item in a.unfinished[peer_b]] == [a.queue[1].name]
        assert (b.inbox / small.name).read_bytes() == b""
        assert (b.inbox / other.name).read_bytes() == b"pages"
        assert len(a.history) == 5
        a.queue[1].name = "新文件 2.txt"
        a.send_file(a.queue[1])
        until(lambda: not a.jobs, a, b)
        assert all(d.saved for d in a.queue) and len(a.history) == 6
        assert a.history_rows.get_row_at_index(5) is None
        a.go("history")
        assert a.history_rows.get_row_at_index(5) is not None
        assert a.history_rows.get_row_at_index(1) is previous_history_row
        a.filter.set_selected(2)
        assert a.history_rows.get_row_at_index(0) is None
        a.filter.set_selected(0)
        a.search.set_text("新文件")
        a.show_history()
        assert a.history_rows.get_row_at_index(0) is not None
        assert a.history_rows.get_row_at_index(1) is None
        a.search.set_text("")
        a.show_history()
        assert a.history_rows.get_row_at_index(5) is not None
        a.go("send")
        assert a.batch_progress.get_fraction() == 1
        assert peer_b not in a.unfinished
        assert (b.inbox / a.queue[1].name).read_bytes() == file.read_bytes()
        assert saved.read_bytes() == b"data\x00" * 65537
        a.select_file(other)
        a.destination.set_text("127.0.0.1:1")
        a.send.emit("clicked")
        a.pause_send.emit("clicked")
        until(lambda: not a.jobs, a)
        assert a.paused and not a.queue[0].saved
        a.close()
        a = open_window("Studio A")
        assert not a.queue and a.recovery.get_visible() and "send" not in a.jobs
        a.recover.emit("clicked")
        assert [d.path for d in a.queue] == [other] and "send" not in a.jobs
        a.destination.set_text("127.0.0.1:1")
        a.send.emit("clicked")
        a.stop_send.emit("clicked")
        until(lambda: not a.jobs, a)
        assert (
            not a.queue[0].saved and expected("已停止", "Stopped") in a.queue[0].status
        )
        assert peer_b not in a.unfinished
        print(
            "GTK: restored only unfinished items on demand after restart, cleared on cancel"
        )
        a.destination.set_text(addr)
        b.forget(a.identity.get_text())
        until(lambda: "forget" not in b.jobs, b)
        assert not b.trusted and b.devices.get_selected_item() is None
        a.queue[0].name = "revoked.pdf"
        a.add_files([file])
        assert len(a.queue) == 2
        before = len(a.history)
        a.send.emit("clicked")
        until(lambda: not a.jobs, a, b)
        assert not a.queue[0].saved and not (b.inbox / "revoked.pdf").exists()
        assert len(a.history) == before + 1, "Stop the batch on loss of trust"
        assert len(a.unfinished[peer_b]) == 2 and not a.queue[1].saved
        b.receive.emit("clicked")
        until(lambda: not b.jobs, b)
        b.receive.emit("clicked")
        until(lambda: "127.0.0.1:" in b.status["serve"].get_text(), b)
        port = int(b.bound.get_text().split(":")[-1])
        listener = b.jobs["serve"].process
        assert not b.background.get_active() and not b.notices.get_active()
        b.background.set_active(True)
        b.close()
        until(lambda: not b.get_visible(), b)
        assert not b.closed and listener.poll() is None
        b.present()
        until(lambda: b.get_visible(), b)
        b.checkpoints()
        until(lambda: "partials" not in b.jobs, b)
        b.quit_workspace()
        until(lambda: listener.poll() is not None, b)
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as udp:
            udp.bind(("127.0.0.1", port))
        a.go("history")
        for i in range(101):
            a.record(file, f"fixture-{i}", peer_b, "saved", "send")
        assert len(a.history) == 100
        assert a.history_rows.get_row_at_index(100) is None
        assert a.history_rows.get_row_at_index(99) is not None

        def history_header(index):
            return a.history_rows.get_row_at_index(index).get_child().get_first_child()

        assert history_header(0).get_first_child().get_text() == "fixture-100"
        assert history_header(99).get_first_child().get_text() == "fixture-1"
        assert isinstance(history_header(0).get_last_child(), Gtk.Button)
        a.forget(peer_b)
        until(lambda: not a.jobs, a)
        assert not isinstance(history_header(0).get_last_child(), Gtk.Button)
        assert not a.trusted and peer_b not in a.contacts
        print(
            "GTK: pairing, settings, restart, queue, drop, receipts, rename, cancel, revoke, stop and close passed"
        )
    finally:
        for window in app.get_windows():
            window.close()


if __name__ == "__main__":
    check_reap()
    with TemporaryDirectory() as directory:
        check(Path(sys.argv[1]).resolve(), Path(directory))
