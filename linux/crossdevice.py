#!/usr/bin/python3
"""GTK 4 client for the current cd-peer JSON event interface."""

import argparse
from dataclasses import dataclass
from datetime import datetime
import fcntl
import json
import math
import sys
import os
from pathlib import Path
import socket
import re
import subprocess
import struct
from tempfile import NamedTemporaryFile
import time

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
from gi.repository import Gdk, Gio, GLib, Gtk, Pango  # noqa: E402


# The installed launcher uses -I. Import only from its own installation.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cd_i18n as i18n  # noqa: E402
from cd_i18n import tr  # noqa: E402
from cd_desktop import Job, SessionGuard, StatusItem, TextSync  # noqa: E402

sys.path.pop(0)


def addresses():
    """Enumerate local IPv4 interfaces without contacting an external host."""
    addresses = []
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
            for _, name in socket.if_nameindex():
                try:
                    request = struct.pack("256s", os.fsencode(name)[:15])
                    flags = fcntl.ioctl(sock.fileno(), 0x8913, request)  # SIOCGIFFLAGS
                    if not struct.unpack_from("H", flags, 16)[0] & 1:  # IFF_UP
                        continue
                    raw = fcntl.ioctl(sock.fileno(), 0x8915, request)  # SIOCGIFADDR
                    ip = socket.inet_ntoa(raw[20:24])
                    if not ip.startswith("127.") and ip not in addresses:
                        addresses.append(ip)
                except OSError:
                    continue
    except OSError:
        pass
    return addresses


def read_settings(path):
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {}
    if (
        not isinstance(value, dict)
        or not isinstance(value.get("devices", {}), dict)
        or not isinstance(value.get("pending", {}), dict)
        or any(
            not isinstance(items, list)
            or any(
                not isinstance(item, dict)
                or not isinstance(item.get("path"), str)
                or not isinstance(item.get("name"), str)
                for item in items
            )
            for items in value.get("pending", {}).values()
        )
        or not isinstance(value.get("history", []), list)
        or not all(
            isinstance(value.get(k, ""), str)
            for k in ("label", "inbox", "selected", "theme")
        )
        or any(
            not isinstance(d, dict) or not all(isinstance(v, str) for v in d.values())
            for d in value.get("devices", {}).values()
        )
        or any(
            not isinstance(item, dict)
            or not all(
                isinstance(item.get(k), str)
                for k in ("file", "path", "peer", "time", "status", "direction")
            )
            for item in value.get("history", [])
        )
    ):
        raise ValueError(tr("ui.invalid_workspace_settings"))
    return value


def save_settings(path, data):
    with NamedTemporaryFile(dir=path.parent, delete=False) as handle:
        temp = Path(handle.name)
        try:
            handle.write(json.dumps(data, ensure_ascii=False).encode("utf-8"))
            handle.flush()
            os.fsync(handle.fileno())
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)


@dataclass(frozen=True)
class EdgePreview:
    lo: float
    hi: float
    usable_lo: float
    usable_hi: float
    valid: bool
    point: float

    @property
    def lands(self):
        return (
            self.valid
            and self.usable_lo - 1e-12 <= self.point <= self.usable_hi + 1e-12
        )

    def hint(self):
        if not self.valid:
            return tr("ui.overlap_below_of_shorter_edge_reduce_2")
        span = f"{self.usable_lo:.1%}–{self.usable_hi:.1%}"
        return (
            tr("ui.preview")
            + span
            + ("" if self.lands else tr("ui.point_outside_range"))
        )


class LayoutPreview:
    """Scaled screen rectangles, using the same millimetres as Placement.resolve."""

    width, height = 420, 192

    def __init__(self, source, target):
        def size(d):
            if not d:
                return 160, 100
            if d.get("mm_w") and d.get("mm_h"):
                return d["mm_w"], d["mm_h"]
            return d["width"] * 25.4 / 96, d["height"] * 25.4 / 96

        def bound(a, b):
            return max(a + b, 1.5 * a + 0.5 * b)

        w, h = size(source)
        u, v = size(target or source)
        k = min((self.width - 32) / bound(w, u), (self.height - 32) / bound(h, v))
        self.local = w * k, h * k
        self.other = u * k, v * k
        self.gap = (w + u) * k / 2 + 8, (h + v) * k / 2 + 8

    def delta(self, side, offset):
        w, h = self.local
        x, y = self.gap
        if side in (0, 2):
            return (-x if side == 0 else x), h * offset / 100
        return w * offset / 100, (-y if side == 1 else y)

    def positions(self, side, offset):
        def axis(size, a, b, d):
            center = (size - min(-a / 2, d - b / 2) - max(a / 2, d + b / 2)) / 2
            return center - a / 2, center + d - b / 2

        dx, dy = self.delta(side, offset)
        x, u = axis(self.width, self.local[0], self.other[0], dx)
        y, v = axis(self.height, self.local[1], self.other[1], dy)
        return (x, y), (u, v)

    def edge(self, side, offset, dead, position):
        axis = 1 if side in (0, 2) else 0
        ratio = self.other[axis] / self.local[axis]
        start = (1 - ratio) / 2 + offset / 100
        lo, hi = max(0, start), min(1, start + ratio)
        margin = (hi - lo) * dead / 100
        valid = hi - lo + 1e-12 >= 0.25 * min(1, ratio)
        return EdgePreview(lo, hi, lo + margin, hi - margin, valid, position / 100)

    def snap(self, current, x, y):
        def candidate(side):
            shift = 100 * (y / self.local[1] if side in (0, 2) else x / self.local[0])
            shift = max(-100, min(100, shift))
            u, v = self.delta(side, shift)
            # Prefer the current side near a corner.
            return (
                math.hypot(x - u, y - v) - (4 if side == current else 0),
                side != current,
                side,
                int(shift + math.copysign(0.5, shift)),
            )

        _, _, side, offset = min(map(candidate, range(4)))
        return side, 0 if abs(offset) <= 3 else offset


@dataclass
class Draft:
    path: Path
    name: str
    status: str = ""
    saved: bool = False
    size: int | None = None
    queried: bool = False


def receipt_status(kind, size):
    if kind == "confirmed":
        saved = tr("ui.previous_save_confirmed")
    elif kind == "sent":
        saved = tr("ui.saved_by_receiver")
    else:
        saved = tr("ui.saved_locally")
    return f"{saved} · {size:,} B"


def history_status(item):
    # Older versions and errors store only the original display string.
    kind = item.get("receipt")
    size = item.get("bytes")
    if (
        kind in ("sent", "received", "confirmed")
        and type(size) is int
        and 0 <= size <= 4 * 1024**3
        and item["direction"] == ("receive" if kind == "received" else "send")
    ):
        return receipt_status(kind, size)
    return item["status"]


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


def localized(factory, **kwargs):
    widget = factory(**kwargs)
    for prop, value in kwargs.items():
        if isinstance(value, i18n.Caption):
            widget.caption = (prop, value)
    return widget


def refresh_captions(widget):
    if hasattr(widget, "caption"):
        prop, previous = widget.caption
        # Never replace an edited field, file name or a dynamic status.
        if widget.get_property(prop) == previous:
            current = tr(*previous.source)
            widget.set_property(prop, current)
            widget.caption = (prop, current)
    child = widget.get_first_child()
    while child:
        refresh_captions(child)
        child = child.get_next_sibling()


def text(value="", style=None):
    label = localized(
        Gtk.Label, label=value, xalign=0, wrap=True, wrap_mode=Pango.WrapMode.WORD_CHAR
    )
    label.set_max_width_chars(64)
    if style:
        label.add_css_class(style)
    return label


def button(title, action, primary=False):
    widget = localized(Gtk.Button, label=title)
    label = widget.get_child()
    if isinstance(label, Gtk.Label):
        label.set_wrap(True)
        label.set_wrap_mode(Pango.WrapMode.WORD_CHAR)
        label.set_max_width_chars(28)
    widget.connect("clicked", lambda _: action())
    if primary:
        widget.add_css_class("suggested-action")
    return widget


def address(port):
    return Gtk.Entry(placeholder_text=f"192.168.1.20:{port}", hexpand=True)


def scroll(child, height=0):
    widget = Gtk.ScrolledWindow(
        child=child, hscrollbar_policy=Gtk.PolicyType.NEVER, min_content_height=height
    )
    return widget


def section(*items):
    box = row(*items, vertical=True)
    box.add_css_class("surface")
    return box


def clear(box):
    while (child := box.get_first_child()) is not None:
        box.remove(child)


def style():
    provider = Gtk.CssProvider()
    provider.load_from_data(b"""
    .cd-sidebar { background: #172426; color: #f2f7f3; padding: 20px 15px; }
    .cd-sidebar .address { color: #aab9ae; font-size: 0.94em; }
    .cd-sidebar .light { color: #d6f16a; font-weight: bold; }
    .cd-sidebar button { color: #e3ece8; background: transparent; border: none;
      padding: 12px; border-radius: 8px; box-shadow: none; text-shadow: none; }
    .cd-sidebar button:hover { background: #243638; }
    .cd-sidebar button:checked { background: #2d4142; color: #d6f16a; font-weight: bold; }
    .cd-content { padding: 22px 28px; }
    .cd-content .headline { font-size: 1.65em; font-weight: bold; }
    .cd-content .surface { padding: 16px; border: 1px solid alpha(currentColor,0.15);
      border-radius: 10px; background: alpha(currentColor,0.025); }
    .cd-content button.suggested-action { color: white; background: #175b58;
      text-shadow: none; padding: 8px 16px; border: none; }
    .cd-content button.suggested-action:hover { background: #236f6b; }
    .cd-content button.suggested-action:disabled { opacity: 0.48; }
    .cd-content button { padding: 7px 12px; border-radius: 7px; }
    .cd-content entry { padding: 3px 8px; }
    .cd-content progressbar progress { background: #319684; }
    .cd-content .drop { border: 1px dashed alpha(currentColor, 0.38);
      padding: 12px; border-radius: 9px; }
    .cd-content .drop:drop(active) { background: alpha(#319684,0.2); }
    .cd-content list { background: transparent; }
    .cd-content list > row { padding: 8px 6px; border-radius: 6px; }
    .cd-content .unpaired-edge { background: #929997; }
    .cd-content .dead-edge { background: #df7c39; }
    .cd-content .usable-edge { background: #28ac70; }
    .cd-content .landing { background: #1479ed; border: 1px solid white; border-radius: 50%; }
    .cd-content .screen-local { border-radius: 6px; background: alpha(currentColor,0.10); }
    .cd-content .screen-remote { border-radius: 6px; color: white; background: #175b58; }
    .cd-content .error { color: @error_color; }
    .cd-content .saved { color: #319684; font-weight: bold; }
    """)
    Gtk.StyleContext.add_provider_for_display(
        Gdk.Display.get_default(), provider, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION
    )


def layout_caption(event):
    span = event.get("usable")
    if not span:
        return tr("ui.overlap_below_of_shorter_edge_reduce")
    usable = tr("ui.usable_edge") + f"{span[0]:.1f}%–{span[1]:.1f}%"
    xy = event.get("entry")
    if not xy:
        return usable + tr("ui.preview_outside_range")
    estimate = tr("ui.estimated") if event.get("estimated") else ""
    return usable + tr("ui.entry") + str(tuple(xy)) + estimate


class Workspace(Gtk.ApplicationWindow):
    def __init__(
        self,
        app,
        peer,
        profile,
        name,
        inbox=None,
        pair_bind="0.0.0.0:49180",
        inbox_bind="0.0.0.0:49181",
    ):
        super().__init__(
            application=app, title="CrossDevice", default_width=960, default_height=720
        )
        self.profile_dir = profile
        self.language_choice = i18n.read_choice(profile)
        i18n.select(os.environ.get("CROSSDEVICE_LANG") or self.language_choice)
        self.command = [str(peer), "--events", str(profile), name]
        self.metadata = profile / "gtk.json"
        self.jobs = {}
        self.pair_bind = pair_bind
        self.inbox_bind = inbox_bind
        self.sightings = []
        self.services = {}
        self.closed = False
        self.loading = True
        self.connect("close-request", self.close_workspace)
        self.problem = text("", "error")
        try:
            self.data = read_settings(self.metadata)
        except (OSError, ValueError) as error:
            self.problem.set_text(str(error))
            self.metadata = None  # preserve an unreadable file
            self.data = {}
        self.contacts = self.data.setdefault("devices", {})
        self.unfinished = self.data.setdefault("pending", {})
        self.history = self.data.setdefault("history", [])[:100]
        self.history_dirty = True
        self.trusted = []
        self.prompt = None
        self.queue = []
        self.pending = []
        self.paused = False
        self.current = None
        self.batch_peer = ""
        self.incoming_item = None
        self.inbox = inbox or (
            Path(self.data["inbox"]) if self.data.get("inbox") else default_inbox()
        )
        self.device = text(name, "title-3")
        self.device.set_max_width_chars(20)
        self.identity = text("", "dim-label")
        self.identity.set_selectable(True)
        self.identity.set_focusable(False)
        self.local_ip = text("", "address")
        self.local_ip.set_max_width_chars(20)
        self.inbox_status = text(tr("ui.inbox_off"), "light")
        self.inbox_status.set_max_width_chars(21)
        self.status = {key: text() for key in ("pair", "send", "serve")}
        for label in self.status.values():
            label.set_selectable(True)
        self.pages = Gtk.Stack(transition_type=Gtk.StackTransitionType.CROSSFADE)
        self.nav = {}
        self.brand_label = Gtk.Label(label="CrossDevice")
        self.brand_label.add_css_class("title-3")
        brand = row(
            Gtk.Image(file=str(Path(__file__).with_suffix(".svg")), pixel_size=36),
            self.brand_label,
        )
        brand.set_margin_bottom(20)
        sidebar = row(brand, vertical=True)
        sidebar.set_spacing(6)
        sidebar.set_size_request(188, -1)
        sidebar.add_css_class("cd-sidebar")
        for key, title, icon, page in [
            ("pair", tr("ui.devices"), "computer-symbolic", self.pair_page()),
            (
                "send",
                tr("ui.send_files"),
                "mail-send-symbolic",
                self.send_page(),
            ),
            (
                "serve",
                tr("ui.inbox"),
                "folder-download-symbolic",
                self.inbox_page(),
            ),
            (
                "control",
                tr("ui.collaboration"),
                "input-keyboard-symbolic",
                self.input_page(),
            ),
            (
                "clipboard",
                tr("ui.clipboard"),
                "edit-paste-symbolic",
                self.clipboard_page(),
            ),
            (
                "history",
                tr("ui.activity"),
                "document-open-recent-symbolic",
                self.history_page(),
            ),
            (
                "settings",
                tr("ui.this_device"),
                "preferences-system-symbolic",
                self.settings_page(),
            ),
        ]:
            nav = Gtk.ToggleButton(child=row(Gtk.Image(icon_name=icon), text(title)))
            nav.connect("clicked", lambda _, key=key: self.go(key))
            self.nav[key] = nav
            sidebar.append(nav)
            page.set_valign(Gtk.Align.START)
            page.set_spacing(16)
            self.pages.add_named(page, key)
        self.pages.connect("notify::visible-child-name", self.navigate)
        footer = row(
            self.inbox_status,
            Gtk.Separator(),
            self.device,
            self.local_ip,
            vertical=True,
        )
        footer.set_vexpand(True)
        footer.set_valign(Gtk.Align.END)
        footer.set_margin_start(10)
        sidebar.append(footer)
        self.viewport = scroll(self.pages)
        self.viewport.set_vexpand(True)
        content = row(self.viewport, self.problem, vertical=True)
        content.set_hexpand(True)
        content.add_css_class("cd-content")
        content.set_size_request(510, 420)
        layout = row(sidebar, content)
        layout.set_spacing(0)
        self.set_child(layout)
        self.set_titlebar(Gtk.HeaderBar())
        self.pages.set_sensitive(False)
        self.ips = None
        self.listeners = {}
        self.refresh_addresses()
        # GNetworkMonitor may miss an address change on the same route.
        self.address_watch = GLib.timeout_add_seconds(5, self.refresh_addresses)
        self.navigate()
        self.connect(
            "notify::is-active",
            lambda *_: self.take_input() if not self.is_active() else None,
        )
        self.run_peer("peers")

    def go(self, key):
        self.pages.set_visible_child_name(key)
        self.navigate()

    def navigate(self, *_):
        key = self.pages.get_visible_child_name()
        if key != "control" and self.control_peer:
            self.stop_input()
        if key != "clipboard" and self.clip_peer:
            self.stop_clip()
        for page, nav in self.nav.items():
            nav.set_active(page == key)
        self.viewport.get_vadjustment().set_value(0)
        if key == "settings":
            self.refresh_addresses()
        if key == "history" and self.history_dirty:
            self.show_history()

    def refresh_addresses(self):
        ips = addresses()
        if ips == self.ips:
            return GLib.SOURCE_CONTINUE
        self.ips = ips
        self.local_ip.set_text(self.ips[0] if self.ips else tr("ui.no_lan_address"))
        self.lan.set_text("  ·  ".join(self.ips) or self.local_ip.get_text())

        for key, (bind, previous) in self.listeners.items():
            self.show_listener(key, bind, previous)
        return GLib.SOURCE_CONTINUE

    def show_listener(self, key, bind, previous=None):
        addr = bind
        if bind.startswith("0.0.0.0:"):
            port = bind.rsplit(":", 1)[1]
            addr = "  ·  ".join(f"{ip}:{port}" for ip in self.ips) or tr(
                "ui.no_lan_address_udp", port
            )
        if key == "serve":
            self.bound.set_text(addr)
        message = tr("ui.listening_on") + addr
        # Do not replace progress, comparison prompts or error details.
        status = self.status[key]
        if previous is None or status.get_text() == previous:
            status.set_text(message)
        self.listeners[key] = (bind, message)

    def persist(self):
        if self.loading or self.closed or not self.metadata:
            return
        self.data["history"] = self.history
        try:
            save_settings(self.metadata, self.data)
        except OSError as error:
            self.problem.set_text(str(error))

    def layout_panel(self):
        self.monitors = self.get_display().get_monitors()
        self.monitor_watch = self.monitors.connect(
            "items-changed", self.refresh_monitors
        )
        self.mapped_side = None
        self.map_request = 0
        self.map_pending = False
        self.edge_request = False
        self.edge_armed = False
        self.remote_samples = []
        self.revision = ""
        self.monitor_signals = []
        self.choose_screen = Gtk.DropDown(hexpand=True)
        self.target_screen = Gtk.DropDown(hexpand=True, visible=False)
        self.offset = Gtk.SpinButton.new_with_range(-100, 100, 1)
        self.screen_hint = text("", "dim-label")
        self.direction = Gtk.DropDown(
            model=Gtk.StringList.new(
                [
                    tr("ui.left"),
                    tr("ui.above"),
                    tr("ui.right"),
                    tr("ui.below"),
                ]
            )
        )
        self.dead = Gtk.SpinButton.new_with_range(0, 40, 1)
        self.edge = Gtk.Scale.new_with_range(Gtk.Orientation.HORIZONTAL, 0, 100, 1)
        self.edge.set_hexpand(True)
        self.edge.set_value(50)
        self.edge.set_draw_value(True)
        self.screen_rows = Gtk.Fixed(
            halign=Gtk.Align.CENTER,
            width_request=LayoutPreview.width,
            height_request=LayoutPreview.height,
        )
        self.remote_screen = Gtk.Label(ellipsize=Pango.EllipsizeMode.END)
        self.remote_screen.add_css_class("screen-remote")
        self.remote_screen.set_cursor_from_name("move")
        self.home_screen = localized(
            Gtk.Label, label=tr("ui.this_device_2"), ellipsize=Pango.EllipsizeMode.END
        )
        self.home_screen.add_css_class("screen-local")
        self.screen_rows.put(self.home_screen, 0, 0)
        self.screen_rows.put(self.remote_screen, 0, 0)
        # Use the stationary parent so moving the tile cannot change the drag origin.
        self.drag_origin = None
        self.offline_preview = False
        self.range_hint = text("", "dim-label")
        self.marks = []
        for style in ["unpaired-edge", "dead-edge", "usable-edge"] * 2 + ["landing"]:
            mark = Gtk.Box(can_target=False)
            mark.add_css_class(style)
            self.screen_rows.put(mark, 0, 0)
            self.marks.append(mark)
        drag = Gtk.GestureDrag()
        drag.connect("drag-begin", self.grab_screen)
        drag.connect("drag-update", self.drag_screen)
        drag.connect("drag-end", self.move_screen)
        self.screen_rows.add_controller(drag)
        self.status["layout"] = text("", "dim-label")
        self.direction.connect("notify::selected", lambda *_: self.place_screen())
        for widget in [self.edge, self.dead, self.offset]:
            widget.connect("value-changed", lambda *_: self.place_screen())
        for widget in [self.choose_screen, self.target_screen]:
            widget.connect("notify::selected", lambda *_: self.place_screen())
        self.refresh_monitors()
        self.target_row = row(
            localized(Gtk.Label, label=tr("ui.peer")), self.target_screen
        )
        self.layout_box = section(
            text(tr("ui.screen_layout"), "title-3"),
            row(localized(Gtk.Label, label=tr("ui.local")), self.choose_screen),
            self.target_row,
            self.screen_hint,
            self.screen_rows,
            row(
                text(
                    tr("ui.green_usable_orange_dead_zone_gray"),
                    "dim-label",
                ),
                button(tr("ui.center"), lambda: self.offset.set_value(0)),
                button(tr("ui.reset"), self.reset_screen),
            ),
            self.range_hint,
            row(
                self.direction,
                localized(Gtk.Label, label=tr("ui.offset")),
                self.offset,
                localized(Gtk.Label, label=tr("ui.dead_zone")),
                self.dead,
            ),
            row(
                localized(Gtk.Label, label=tr("ui.point")),
                self.edge,
                button(tr("ui.save_preview"), self.preview_screen),
                button(tr("ui.disable_edge"), self.clear_mapping),
            ),
            self.status["layout"],
        )
        return self.layout_box

    def reset_screen(self):
        self.choose_screen.set_selected(0)
        if self.remote_samples:
            self.target_screen.set_selected(0)
        self.direction.set_selected(2)
        self.offset.set_value(0)
        self.dead.set_value(8)
        self.edge.set_value(50)
        self.place_screen()

    def clear_mapping(self, *_):
        self.offline_preview = False
        self.range_hint.set_visible(True)
        if self.mapped_side or self.map_pending:
            self.map_request += 1
            self.map_pending = False
            self.mapped_side = None
            self.control_command(f"unmap {self.map_request}")
        self.edge_armed = False
        self.status["layout"].set_text("")
        self.pad_hint.set_text(tr("ui.pointer_area_esc_takes_back_control"))

    def remote_monitors(self, samples, revision):
        self.clear_mapping()
        self.remote_samples = samples
        self.revision = revision
        self.target_row.set_visible(bool(samples))
        self.target_screen.set_visible(bool(samples))
        self.target_screen.set_model(
            Gtk.StringList.new(
                [self.describe_screen(d, i) for i, d in enumerate(samples)]
            )
        )
        self.screen_hint.set_text(
            tr("ui.drag_to_place_the_peer_save")
            if samples
            else tr("ui.no_exchange_or_older_peer_same")
        )
        self.restore_screen()

    def layout_peer(self):
        item = self.input_devices.get_selected_item()
        return self.control_peer or (item.get_string() if item else "")

    def restore_screen(self):
        peer = self.layout_peer()
        self.layout_box.set_visible(bool(peer))
        self.remote_screen.set_label(self.label(peer) if peer else "—")
        self.remote_screen.set_tooltip_text(self.remote_screen.get_label())
        info = self.contacts.get(peer, {})

        def number(name, maximum, default=0):
            try:
                v = int(info.get(name, default))
                if (name == "offset" and -100 <= v <= 100) or 0 <= v <= maximum:
                    return v
            except ValueError:
                pass
            return default

        match = self.revision == info.get("revision", "")
        self.direction.set_selected(
            {"left": 0, "top": 1, "right": 2, "bottom": 3}.get(info.get("edge"), 2)
            if match
            else 2
        )
        self.dead.set_value(number("dead", 40, 8) if match else 8)
        self.offset.set_value(number("offset", 100) if match else 0)
        self.edge.set_value(number("position", 100, 50) if match else 50)
        self.choose_screen.set_selected(
            number("source", len(self.samples) - 1) if match else 0
        )
        if self.remote_samples:
            self.target_screen.set_selected(
                number("target", len(self.remote_samples) - 1) if match else 0
            )
        self.place_screen()

    @staticmethod
    def describe_screen(d, i):
        angle = f" · {d['rotation']}°" if d.get("rotation") is not None else ""
        return f"{i + 1} · {d['width']} × {d['height']} · {d['pixels_w']} × {d['pixels_h']} px · {d['scale']:g}×{angle} · ({d['x']}, {d['y']})"

    def rotations(self):
        # GDK doesn't expose output transforms on every backend. Never guess a rotation.
        if "X11" not in type(self.get_display()).__name__:
            return {}
        try:
            data = subprocess.run(
                ["xrandr", "--query"],
                capture_output=True,
                text=True,
                timeout=1,
                check=True,
            ).stdout
        except (OSError, subprocess.SubprocessError, UnicodeError):
            return {}
        angles = {"left": 270, "right": 90, "inverted": 180, None: 0}
        return {
            name: angles[rotation or None]
            for name, rotation in re.findall(
                r"^(\S+) connected (?:primary )?\d+x\d+[+-]\d+[+-]\d+ (?:(left|right|inverted) )?\(",
                data,
                re.MULTILINE,
            )
        }

    def refresh_monitors(self, *_):
        for monitor, signal in self.monitor_signals:
            monitor.disconnect(signal)
        self.monitor_signals = []
        samples = []
        rotation = self.rotations()
        for m in self.monitors:
            for prop in ("geometry", "scale-factor", "width-mm", "height-mm", "scale"):
                if m.find_property(prop):
                    self.monitor_signals.append(
                        (m, m.connect("notify::" + prop, self.refresh_monitors))
                    )
            g = m.get_geometry()
            w, h = m.get_width_mm(), m.get_height_mm()
            scale = m.get_scale() if hasattr(m, "get_scale") else m.get_scale_factor()
            angle = rotation.get(m.get_connector())
            sample = dict(
                x=g.x,
                y=g.y,
                width=g.width,
                height=g.height,
                scale=scale,
                pixels_w=round(g.width * scale),
                pixels_h=round(g.height * scale),
                rotation=angle,
            )
            if min(w, h) > 10:
                if (g.width > g.height) != (w > h):
                    w, h = h, w
                sample.update(mm_w=w, mm_h=h)
            samples.append(sample)
        if self.control_peer and (samples != self.samples or _):
            self.stop_input()
        self.samples = samples
        self.choose_screen.set_model(
            Gtk.StringList.new(
                [self.describe_screen(d, i) for i, d in enumerate(samples)]
            )
        )
        self.place_screen()

    def place_screen(self):
        self.clear_mapping()
        local = self.choose_screen.get_selected()
        remote = self.target_screen.get_selected()
        self.preview = LayoutPreview(
            self.samples[local] if local < len(self.samples) else None,
            self.remote_samples[remote] if remote < len(self.remote_samples) else None,
        )
        home, peer = self.preview.positions(
            self.direction.get_selected(), self.offset.get_value()
        )
        self.peer_origin = peer
        self.home_screen.set_label(tr("ui.this_device_2") + f" {local + 1}")
        if self.remote_screen.get_tooltip_text():
            number = remote + 1 if remote < len(self.remote_samples) else 1
            self.remote_screen.set_label(
                f"{number} · {self.remote_screen.get_tooltip_text()}"
            )
        for widget, size, point in [
            (self.home_screen, self.preview.local, home),
            (self.remote_screen, self.preview.other, peer),
        ]:
            widget.set_size_request(max(1, round(size[0])), max(1, round(size[1])))
            self.screen_rows.move(widget, *point)

        side = self.direction.get_selected()
        edge = self.preview.edge(
            side,
            self.offset.get_value(),
            self.dead.get_value(),
            int(self.edge.get_value()),
        )
        self.range_hint.set_text(edge.hint())
        axis = 1 if side in (0, 2) else 0
        length = self.preview.local[axis]

        def along(t):
            return home[axis] + length * t

        for i, (origin, size) in enumerate(
            [(home, self.preview.local), (peer, self.preview.other)]
        ):
            normal = origin[1 - axis] + (
                size[1 - axis] if (side >= 2) != bool(i) else 0
            )

            def segment(mark, lo, hi, normal=normal):
                mark.set_visible(hi > lo)
                if hi <= lo:
                    return
                pos = (round(normal) - 2, round(lo))
                dims = (4, max(1, round(hi) - round(lo)))
                mark.set_size_request(*(dims if axis else dims[::-1]))
                self.screen_rows.move(mark, *(pos if axis else pos[::-1]))

            gray, orange, green = self.marks[i * 3 : i * 3 + 3]
            segment(gray, origin[axis], origin[axis] + size[axis])
            segment(orange, along(edge.lo), along(edge.hi))
            segment(
                green,
                along(edge.usable_lo),
                along(edge.usable_hi) if edge.valid else along(edge.usable_lo),
            )
        dot = self.marks[-1]
        dot.set_visible(edge.lands)
        if edge.lands:
            pos = (round(normal) - 5, round(along(edge.point)) - 5)
            dot.set_size_request(10, 10)
            self.screen_rows.move(dot, *(pos if axis else pos[::-1]))

    def grab_screen(self, gesture, x, y):
        u, v = self.peer_origin
        w, h = self.preview.other
        self.drag_origin = None
        if not (u <= x <= u + w and v <= y <= v + h):
            gesture.set_state(Gtk.EventSequenceState.DENIED)
            return
        self.drag_origin = self.preview.delta(
            self.direction.get_selected(), self.offset.get_value()
        )

    def drag_screen(self, gesture, dx, dy):
        side = self.direction.get_selected()
        if self.drag_origin is None:
            if gesture is not None:
                return
            self.drag_origin = self.preview.delta(side, self.offset.get_value())
        x, y = self.drag_origin
        new, offset = self.preview.snap(side, x + dx, y + dy)
        self.direction.set_selected(new)
        self.offset.set_value(offset)

    def move_screen(self, gesture, dx, dy):
        self.drag_screen(gesture, dx, dy)
        self.drag_origin = None

    def preview_screen(self):
        peer = self.layout_peer()
        idx = self.choose_screen.get_selected()
        if (
            peer not in self.trusted
            or idx >= len(self.samples)
            or "layout" in self.jobs
        ):
            return
        sample = dict(
            source=idx,
            target=self.target_screen.get_selected() if self.remote_samples else 0,
            revision=self.revision,
            offset=self.offset.get_value_as_int(),
            side=["left", "top", "right", "bottom"][self.direction.get_selected()],
            dead=self.dead.get_value_as_int(),
            position=int(self.edge.get_value()),
        )
        self.contacts.setdefault(peer, {}).update(
            {("edge" if k == "side" else k): str(v) for k, v in sample.items()}
        )
        self.persist()
        if self.remote_samples:
            if self.control_phase != "local":
                return
            self.map_request += 1
            self.map_pending = True
            self.mapped_side = None
            self.edge_armed = False
            self.status["layout"].set_text(tr("ui.checking_layout"))
            sample["request"] = self.map_request
            self.control_command("map " + json.dumps(sample))
        else:
            sample["source"] = self.samples[idx]
            sample.pop("target")
            self.offline_preview = self.run_peer("layout", peer, json.dumps(sample))

    def checkpoints(self):
        if "partials" in self.jobs or "discard" in self.jobs:
            return
        clear(self.partial_list)
        self.run_peer("partials")

    def confirm_discard(self, event):
        dialog = Gtk.MessageDialog(
            transient_for=self,
            modal=True,
            buttons=Gtk.ButtonsType.YES_NO,
            text=tr("ui.discard_this_local_checkpoint"),
            secondary_text=event["id"]
            + " · "
            + tr("ui.the_original_and_saved_files_are"),
        )
        dialog.set_default_response(Gtk.ResponseType.NO)

        def answer(d, result):
            d.destroy()
            if result == Gtk.ResponseType.YES and "partials" not in self.jobs:
                self.run_peer("discard", event["id"], event["revision"])

        dialog.connect("response", answer)
        dialog.present()

    def change_language(self, *_):
        choice = i18n.CHOICES[self.language_menu.get_selected()]
        if choice == self.language_choice:
            return
        try:
            i18n.save_choice(self.profile_dir, choice)
        except OSError:
            self.language_menu.set_selected(i18n.CHOICES.index(self.language_choice))
            self.problem.set_text(tr("language.write_failed"))
            return
        self.language_choice = choice
        i18n.select(choice)
        refresh_captions(self.get_child())
        for menu, labels in [
            (self.theme, [tr("ui.system"), tr("ui.light"), tr("ui.dark")]),
            (self.filter, [tr("ui.all"), tr("ui.sent"), tr("ui.received")]),
            (
                self.direction,
                [tr("ui.left"), tr("ui.above"), tr("ui.right"), tr("ui.below")],
            ),
        ]:
            old = menu.get_selected()
            with menu.freeze_notify():
                menu.set_model(Gtk.StringList.new(labels))
                menu.set_selected(old)
        # GtkDropDown still owns the active list item while emitting selected.
        # Replacing that model from the callback can free it under GTK.
        GLib.idle_add(self.refresh_language_menu)
        self.ips = None
        self.refresh_addresses()
        self.show_history()

    def refresh_language_menu(self):
        if not self.closed:
            with self.language_menu.freeze_notify():
                self.language_menu.set_model(Gtk.StringList.new(self.language_names()))
                self.language_menu.set_selected(
                    i18n.CHOICES.index(self.language_choice)
                )
        return GLib.SOURCE_REMOVE

    @staticmethod
    def language_names():
        return [
            tr("language.system"),
            i18n.MESSAGES["language.chinese"]["zh-CN"],
            i18n.MESSAGES["language.english"]["en-US"],
            tr("language.test"),
        ]

    def settings_page(self):
        self.language_menu = Gtk.DropDown(
            model=Gtk.StringList.new(self.language_names())
        )
        self.language_menu.set_selected(i18n.CHOICES.index(self.language_choice))
        self.language_menu.connect("notify::selected", self.change_language)
        self.partial_list = row(vertical=True)
        self.status["partials"] = self.status["discard"] = text("", "dim-label")
        self.lan = text()
        self.lan.set_selectable(True)
        self.cert_name = text()
        self.local_label = Gtk.Entry(
            hexpand=True, max_length=40, text=self.data.get("label", "")
        )
        self.theme = Gtk.DropDown(
            model=Gtk.StringList.new([tr("ui.system"), tr("ui.light"), tr("ui.dark")])
        )
        self.theme.set_selected({"light": 1, "dark": 2}.get(self.data.get("theme"), 0))
        self.change_theme()
        self.theme.connect("notify::selected", self.change_theme)
        return row(
            text(tr("ui.this_device"), "headline"),
            row(text(tr("language.title")), self.language_menu),
            section(
                text(tr("ui.certificate_name_and_fingerprint"), "title-3"),
                self.cert_name,
                self.identity,
            ),
            section(
                text(tr("ui.local_display_name"), "title-3"),
                row(self.local_label, button(tr("ui.save"), self.set_label, True)),
                text(
                    tr("ui.only_affects_this_workspace_your_certificate"),
                    "dim-label",
                ),
            ),
            section(
                row(
                    text(tr("ui.transfer_checkpoints"), "title-3"),
                    button(tr("ui.check"), self.checkpoints),
                ),
                self.status["partials"],
                self.partial_list,
            ),
            section(text(tr("ui.lan_addresses"), "title-3"), self.lan),
            row(localized(Gtk.Label, label=tr("ui.appearance")), self.theme),
            vertical=True,
        )

    def set_label(self):
        self.data["label"] = self.local_label.get_text().strip()
        self.device.set_text(self.data["label"] or self.cert_name.get_text())
        self.persist()

    def change_theme(self, *_):
        mode = self.theme.get_selected()
        settings = Gtk.Settings.get_default()
        key = "gtk-application-prefer-dark-theme"
        if mode == 0:
            settings.reset_property(key)
        else:
            settings.set_property(key, mode == 2)
        self.data["theme"] = ["system", "light", "dark"][mode]
        self.persist()

    def label(self, peer):
        info = self.contacts.get(peer, {})
        return info.get("alias") or info.get("name") or peer[:12]

    def refresh_devices(self, selected=None):
        selected = selected or self.data.get("selected")
        clear(self.device_rows)
        self.presence = {}
        self.no_devices.set_visible(not self.trusted)
        for peer in self.trusted:
            info = text(f"{self.label(peer)}   ·   {peer[:12]}", "title-4")
            info.set_hexpand(True)
            self.presence[peer] = text("", "dim-label")
            fp = text(peer, "dim-label")
            fp.set_selectable(True)
            alias = localized(
                Gtk.Entry,
                placeholder_text=tr("ui.local_label"),
                text=self.contacts.get(peer, {}).get("alias", ""),
                max_length=40,
                hexpand=True,
            )
            card = section(
                row(
                    info,
                    button(tr("ui.send"), lambda p=peer: self.pick_device(p)),
                ),
                self.presence[peer],
                fp,
                row(
                    alias,
                    button(
                        tr("ui.save_2"),
                        lambda p=peer, a=alias: self.rename(p, a.get_text()),
                    ),
                    button(tr("ui.revoke"), lambda p=peer: self.ask_forget(p)),
                ),
            )
            target = Gtk.DropTarget.new(Gdk.FileList, Gdk.DragAction.COPY)
            target.connect(
                "drop", lambda obj, files, x, y, p=peer: self.drop_on_device(p, files)
            )
            card.add_controller(target)
            self.device_rows.append(card)
        self.update_presence()
        # Rebuilding a drop-down can temporarily select its first item.
        # Resolve the final recipient before refreshing any address field.
        with self.devices.handler_block(self.device_selection):
            self.devices.set_model(Gtk.StringList.new(self.trusted))
            if selected in self.trusted:
                self.devices.set_selected(self.trusted.index(selected))
        self.clip_devices.set_model(Gtk.StringList.new(self.trusted))
        if selected in self.trusted:
            self.clip_devices.set_selected(self.trusted.index(selected))
        if not self.control_peer:
            self.input_devices.set_model(Gtk.StringList.new(self.trusted))
            if selected in self.trusted:
                self.input_devices.set_selected(self.trusted.index(selected))
        self.input_selection()
        self.clip_selection()
        self.select_device()

    def drop_on_device(self, peer, files):
        if self.current or peer not in self.trusted:
            return False
        if self.data.get("selected") != peer and any(
            not item.saved for item in self.queue
        ):
            return False
        if not self.drop_files(None, files):
            return False
        self.pick_device(peer)
        return True

    def pick_device(self, peer):
        if peer in self.trusted and not self.pending and not self.current:
            self.devices.set_selected(self.trusted.index(peer))
        self.pages.set_visible_child_name("send")

    def rename(self, peer, value):
        self.contacts.setdefault(peer, {})["alias"] = value.strip()[:40]
        self.refresh_devices()
        self.show_history()
        self.persist()

    def ask_forget(self, peer):
        dialog = Gtk.MessageDialog(
            transient_for=self,
            modal=True,
            buttons=Gtk.ButtonsType.YES_NO,
            text=tr("ui.revoke_trust_for", self.label(peer)),
            secondary_text=peer,
        )
        dialog.set_default_response(Gtk.ResponseType.NO)

        def response(dialog, answer):
            dialog.destroy()
            if answer == Gtk.ResponseType.YES:
                self.forget(peer)

        dialog.connect("response", response)
        dialog.present()

    def forget(self, peer):
        if (
            peer in self.trusted
            and "pair" not in self.jobs
            and "forget" not in self.jobs
        ):
            if peer == self.batch_peer and "send" in self.jobs:
                self.cancel_batch()
            if self.control_peer == peer:
                self.stop_input()
            if self.clip_peer == peer:
                self.stop_clip()
            self.forgetting = peer
            self.run_peer("forget", peer)

    def select_device(self, *_):
        item = self.devices.get_selected_item()
        peer = item.get_string() if item else ""
        self.peer_label.set_text(
            self.label(peer) if peer else tr("ui.pair_a_device_first")
        )
        if not (peer and self.manual_route and peer == self.data.get("selected")):
            self.suggest_address(peer)
        self.data["selected"] = peer
        self.refresh_routes(peer)
        self.show_recovery()
        self.persist()

    def suggest_address(self, peer):
        self.destination.set_text(self.inbox_address(peer))
        self.manual_route = False
        self.auto_route.set_visible(False)

    def manual_address(self, *_):
        self.manual_route = True
        self.auto_route.set_visible(True)

    def restore_address(self):
        if not self.current and not self.pending:
            self.suggest_address(self.data.get("selected", ""))

    def inbox_routes(self, peer):
        return list(
            dict.fromkeys(
                address
                for item in self.sightings
                if peer and item["fingerprint"] == peer and item["service"] == "files"
                for address in item["addresses"]
            )
        )

    def refresh_routes(self, peer):
        choices = self.inbox_routes(peer)
        self.routes.popdown()
        self.routes.set_visible(bool(choices))
        self.routes.set_label(tr("ui.nearby_addresses", len(choices)))
        clear(self.route_rows)
        for route in choices:
            self.route_rows.append(
                button(route, lambda r=route: self.choose_route(peer, r))
            )

    def choose_route(self, peer, route):
        self.routes.popdown()
        if (
            not self.current
            and not self.pending
            and peer == self.data.get("selected")
            and route in self.inbox_routes(peer)
        ):
            self.destination.set_text(route)
            self.manual_address()

    def inbox_address(self, peer):
        if not peer:
            return ""
        previous = self.contacts.get(peer, {}).get("address", "")
        choices = self.inbox_routes(peer)
        return previous if not choices or previous in choices else choices[0]

    def publish(self, service, value="off"):
        self.services[service] = value
        if "discover" in self.jobs:
            self.jobs["discover"].answer(service + " " + value)

    def discovery(self, *_):
        enabled = self.scan.get_active()
        self.data["discovery"] = enabled
        self.persist()
        job = self.jobs.get("discover")
        if not enabled:
            if job:
                job.stop()
            self.display_nearby([])
        elif job:
            job.answer("refresh")
        elif self.run_peer("discover"):
            for key, value in self.services.items():
                self.publish(key, value)
        self.rescan.set_sensitive(enabled)

    def update_suggestion(self, *_):
        if (
            not self.closed
            and not self.current
            and not self.pending
            and not self.manual_route
            and not self.destination_focus.contains_focus()
        ):
            self.suggest_address(self.data.get("selected", ""))

    def display_nearby(self, devices):
        peer = self.data.get("selected", "")
        self.sightings = devices
        self.update_suggestion()
        self.refresh_routes(peer)
        clear(self.nearby_rows)
        self.scan_status.set_text(
            tr("ui.no_services_found_manual_ip_is")
            if not devices and self.scan.get_active()
            else ""
        )
        for item in devices[:12]:
            fp = item["fingerprint"]
            paired = fp in self.trusted
            label = text(
                item["name"]
                + " · "
                + item["platform"]
                + " · "
                + (tr("ui.paired") if paired else tr("ui.unpaired"))
            )
            label.set_tooltip_text("  ·  ".join(item["addresses"]))
            label.set_hexpand(True)
            if item["service"] == "pair":
                action = button(
                    tr("ui.use_pairing_address"),
                    lambda a=item["address"]: self.target.set_text(a),
                )
            elif paired:
                action = button(tr("ui.send_files_2"), lambda p=fp: self.pick_device(p))
            else:
                action = text(tr("ui.inbox_online"), "dim-label")
            self.nearby_rows.append(row(label, action))
        self.update_presence()

    def update_presence(self):
        for peer, label in getattr(self, "presence", {}).items():
            last = next((x["time"] for x in self.history if x["peer"] == peer), "")
            online = any(
                x["fingerprint"] == peer and x["service"] == "files"
                for x in self.sightings
            )
            state = tr("ui.inbox_online") if online else tr("ui.inbox_not_detected")
            label.set_text(
                "   ·   ".join(
                    filter(
                        None,
                        [
                            state if self.scan.get_active() else "",
                            tr("ui.recent") + last if last else "",
                        ],
                    )
                )
            )
            label.set_visible(bool(label.get_text()))

    def pair_page(self):
        self.target = address(49180)
        self.connect_peer = button(
            tr("ui.connect"),
            lambda: self.run_peer("pair", self.target.get_text().strip()),
            True,
        )
        self.wait_peer = button(
            tr("ui.wait_on_this_device"),
            lambda: self.run_peer("pair-listen", self.pair_bind),
        )
        self.start_pair = row(
            text(tr("ui.enter_the_other_device_s_pairing")),
            row(self.target, self.connect_peer),
            self.wait_peer,
            vertical=True,
        )
        self.code = text("", "title-1")
        self.digits = Gtk.Entry(
            max_length=6,
            input_purpose=Gtk.InputPurpose.DIGITS,
            hexpand=True,
            placeholder_text=tr("ui.six_digits_on_the_other_screen"),
        )
        self.approve = button(tr("ui.confirm"), self.confirm, True)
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
            text(tr("ui.compare_both_screens_if_the_codes")),
            row(self.digits, self.approve),
            vertical=True,
        )
        self.cancel = button(tr("ui.cancel_pairing"), lambda: self.jobs["pair"].stop())
        self.challenge.set_visible(False)
        self.cancel.set_visible(False)
        self.no_devices = text(tr("ui.no_paired_devices_yet"), "dim-label")
        self.device_rows = row(vertical=True)
        self.scan = localized(Gtk.CheckButton, label=tr("ui.nearby_devices"))
        self.scan.connect("toggled", self.discovery)
        self.rescan = button(tr("ui.refresh"), self.discovery)
        self.rescan.set_sensitive(False)
        self.nearby_rows = row(vertical=True)
        self.scan_status = text("", "dim-label")
        self.status["discover"] = self.scan_status
        return row(
            text(tr("ui.devices"), "headline"),
            section(
                row(self.scan, self.rescan),
                text(
                    tr("ui.when_enabled_share_name_and_os"),
                    "dim-label",
                ),
                self.nearby_rows,
                self.scan_status,
            ),
            section(self.start_pair, self.challenge, self.cancel, self.status["pair"]),
            text(tr("ui.trusted_devices"), "title-3"),
            self.no_devices,
            self.device_rows,
            vertical=True,
        )

    def send_page(self):
        self.devices = Gtk.DropDown(model=Gtk.StringList.new([]), hexpand=True)
        self.destination = address(49181)
        self.destination_focus = Gtk.EventControllerFocus()
        self.destination_focus.connect("leave", self.update_suggestion)
        self.destination.add_controller(self.destination_focus)
        self.manual_route = False
        self.auto_route = button(tr("ui.use_suggested"), self.restore_address)
        self.auto_route.set_visible(False)
        self.auto_route.set_tooltip_text(tr("ui.manual_address_pinned"))
        self.destination.connect("changed", self.manual_address)
        self.routes = Gtk.MenuButton(visible=False)
        self.route_rows = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=4)
        route_scroll = scroll(self.route_rows)
        route_scroll.set_propagate_natural_height(True)
        route_scroll.set_max_content_height(280)
        self.routes.set_popover(Gtk.Popover(child=route_scroll))
        self.peer_label = text("", "title-3")
        self.device_selection = self.devices.connect(
            "notify::selected", self.select_device
        )
        self.select = button(tr("ui.choose_files"), lambda: self.choose(False))
        self.recover = button(tr("ui.restore_unfinished"), self.restore_queue)
        self.ignore = button(tr("ui.dismiss"), self.dismiss_queue)
        self.recovery = row(self.recover, self.ignore)
        self.send = button(tr("ui.send_queue"), self.send_file, True)
        self.pause_send = button(tr("ui.pause_queue"), lambda: self.cancel_batch(True))
        self.pause_send.set_visible(False)
        self.stop_send = button(tr("ui.cancel_sending"), self.cancel_batch)
        self.stop_send.set_visible(False)
        self.file_rows = Gtk.ListBox(selection_mode=Gtk.SelectionMode.NONE)
        self.drop = Gtk.DropTarget.new(Gdk.FileList, Gdk.DragAction.COPY)
        self.drop.connect("drop", self.drop_files)
        self.list_scroll = scroll(self.file_rows)
        self.list_scroll.set_propagate_natural_height(True)
        self.list_scroll.set_max_content_height(168)
        self.file_actions = row(
            self.select,
            button(tr("ui.clear"), self.clear_queue),
            text(
                tr("ui.drop_files_here_gib_per_file"),
                "dim-label",
            ),
        )
        self.queue_area = section(
            self.recovery,
            self.file_actions,
            self.list_scroll,
        )
        self.queue_area.add_css_class("drop")
        self.queue_area.add_controller(self.drop)
        self.recipient = section(
            self.peer_label,
            self.devices,
            row(
                localized(Gtk.Label, label=tr("ui.remote_inbox")),
                self.destination,
                self.auto_route,
                self.routes,
            ),
        )
        self.send_form = row(
            self.recipient,
            self.queue_area,
            vertical=True,
        )
        self.progress = Gtk.ProgressBar()
        self.batch_progress = Gtk.ProgressBar()
        self.batch_summary = text()
        self.render_queue()
        return row(
            text(tr("ui.send_files"), "headline"),
            self.send_form,
            self.batch_summary,
            self.batch_progress,
            self.progress,
            row(self.send, self.pause_send, self.stop_send),
            self.status["send"],
            vertical=True,
        )

    def drop_files(self, _, value, *args):
        paths = [
            Path(p)
            for f in value.get_files()
            if (p := f.get_path()) and Path(p).is_file()
        ]
        if not paths or self.current:
            return False
        self.add_files(paths)
        return True

    def add_files(self, paths):
        if self.current:
            return
        self.queue.extend(Draft(p, p.name) for p in paths)
        self.progress.set_fraction(0)
        self.status["send"].set_text("")
        self.render_queue()

    def select_file(self, path):
        self.clear_queue()
        self.add_files([path])

    def clear_queue(self):
        if not self.current:
            self.queue.clear()
            self.render_queue()
            self.progress.set_fraction(0)
            self.status["send"].set_text("")

    def show_recovery(self):
        peer = self.data.get("selected")
        count = len(self.unfinished.get(peer, []))
        self.recovery.set_visible(
            bool(count and peer in self.trusted and not self.queue)
        )
        self.recover.set_label(tr("ui.restore_unfinished") + f" ({count})")

    def restore_queue(self):
        peer = self.data.get("selected")
        if self.queue or self.current or peer not in self.trusted:
            return
        self.queue = [
            Draft(Path(item["path"]), item["name"])
            for item in self.unfinished.get(peer, [])
        ]
        self.render_queue()
        self.status["send"].set_text(tr("ui.review_before_sending"))

    def dismiss_queue(self):
        self.unfinished.pop(self.data.get("selected"), None)
        self.show_recovery()
        self.persist()

    def remember_queue(self):
        remaining = [
            {"path": str(item.path), "name": item.name}
            for item in self.queue
            if not item.saved
        ]
        if remaining and self.batch_peer in self.trusted:
            self.unfinished[self.batch_peer] = remaining
        else:
            self.unfinished.pop(self.batch_peer, None)

    def update_batch(self, event=None):
        count = len(self.queue)
        self.batch_progress.set_visible(count > 1)
        self.batch_summary.set_visible(count > 1)
        if count < 2:
            return
        saved = sum(item.saved for item in self.queue)
        self.batch_progress.set_fraction(saved / count)
        label = tr("ui.saved_unsaved", saved, count, count - saved)
        if all(item.size is not None for item in self.queue):
            size = sum(item.size for item in self.queue)
            label += tr("ui.b_total", f"{size:,}")
            if event and event.get("rate") and count - saved == len(self.pending) + 1:
                left = (
                    sum(item.size for item in self.queue if not item.saved)
                    - event["bytes"]
                )
                if left > 0:
                    eta = math.ceil(left / event["rate"])
                    label += tr("ui.queue_s", eta)
        self.batch_summary.set_text(label)

    def got_size(self, file, result, item):
        try:
            info = file.query_info_finish(result)
        except GLib.Error:
            return
        # A delayed metadata read cannot overwrite the peer's exact count.
        if (
            not self.closed
            and item.size is None
            and info.get_file_type() == Gio.FileType.REGULAR
        ):
            item.size = info.get_size()
            self.update_batch()

    def render_queue(self):
        self.update_batch()
        self.show_recovery()
        clear(self.file_rows)
        self.batch_rows = {}
        self.active_status = None
        self.list_scroll.set_visible(bool(self.queue))
        self.send.set_sensitive(any(not item.saved for item in self.queue))
        for item in self.queue:
            if len(self.queue) > 1 and not item.queried:
                item.queried = True
                Gio.File.new_for_path(str(item.path)).query_info_async(
                    "standard::size,standard::type",
                    Gio.FileQueryInfoFlags.NONE,
                    GLib.PRIORITY_DEFAULT,
                    None,
                    self.got_size,
                    item,
                )
            if item.saved or self.current:
                filename = Gtk.Label(
                    label=item.name,
                    xalign=0,
                    hexpand=True,
                    ellipsize=Pango.EllipsizeMode.MIDDLE,
                )
                filename.set_tooltip_text(str(item.path))
                icon = text("✓", "saved") if item.saved else text("·")
                label = text(item.status or tr("ui.queued"))
                if self.current:
                    # A draft may share its name and path with a retry.
                    self.batch_rows[id(item)] = (icon, label)
                self.file_rows.append(row(icon, filename, label))
                continue
            name = Gtk.Entry(text=item.name, hexpand=True)
            name.set_tooltip_text(str(item.path))
            name.connect(
                "changed", lambda entry, d=item: setattr(d, "name", entry.get_text())
            )
            send = button(
                tr("ui.retry") if item.status else tr("ui.send_only"),
                lambda d=item: self.send_file(d),
            )
            line = row(name, send)
            if item.status:
                label = text(item.status, "dim-label")
                line = row(line, label, vertical=True)
            self.file_rows.append(line)

    def update_batch_row(self, item, active):
        icon, label = self.batch_rows[id(item)]
        icon.set_text("↑" if active else "✓" if item.saved else "·")
        if item.saved:
            icon.add_css_class("saved")
        label.set_text(item.status)
        if active:
            self.active_status = label

    def transfer_status(self, event):
        if not self.current or self.current.saved:
            return
        if event["event"] == "preparing":
            phase = event["phase"]
            message = {
                "scanning": tr("ui.checking_file"),
                "hashing": tr("ui.verifying_source"),
                "connecting": tr("ui.connecting_2"),
                "negotiating": tr("ui.waiting_for_inbox"),
                "verifying": tr("ui.verifying_checkpoint"),
            }.get(phase, tr("ui.preparing"))
            if event["total"]:
                message += f" · {event['bytes'] * 100 // event['total']}%"
        elif event["bytes"] == event["total"]:
            message = tr("ui.waiting_for_save_receipt")
        elif event["event"] == "waiting":
            message = tr("ui.waiting_for_progress")
        else:
            message = tr("ui.sending")
        self.current.status = message
        if self.active_status:
            self.active_status.set_text(message)

    def send_file(self, only=None):
        if self.current or "forget" in self.jobs or "pair" in self.jobs:
            return
        selected = self.devices.get_selected_item()
        items = [only] if only else [d for d in self.queue if not d.saved]
        addr = self.destination.get_text().strip()
        if not selected or not items or not addr:
            self.status["send"].set_text(tr("ui.check_device_address_and_files"))
            return
        self.paused = False
        self.send.set_label(tr("ui.send_queue"))
        self.pending = items
        self.batch_peer = selected.get_string()
        self.batch_address = addr
        self.remember_queue()
        self.persist()
        self.next_item()

    def next_item(self):
        # The queue is read-only until this batch ends. Keep the rows and
        # scroll position while the previous and next statuses change.
        if self.current and self.batch_rows:
            self.update_batch_row(self.current, False)
        while self.pending and not self.closed:
            self.current = self.pending.pop(0)
            self.progress.set_fraction(0)
            item = self.current
            item.status = tr("ui.checking_file")
            if self.run_peer(
                "send",
                self.batch_address,
                self.batch_peer,
                str(item.path),
                "--as",
                item.name,
            ):
                if self.batch_rows:
                    self.update_batch()
                else:
                    self.render_queue()
                self.update_batch_row(item, True)
                return
            item.status = self.status["send"].get_text()
            if self.batch_rows:
                self.update_batch_row(item, False)
            self.record(item.path, item.name, self.batch_peer, item.status, "send")
        self.current = None
        self.update_suggestion()
        self.busy("send", False)
        self.render_queue()

    def cancel_batch(self, pause=False):
        self.paused = pause
        self.pending.clear()
        if job := self.jobs.get("send"):
            if not pause:
                self.unfinished.pop(self.batch_peer, None)
                self.persist()
            job.stop()

    def tray_changed(self, *_):
        if self.tray:
            self.tray.close()
            self.tray = None
        app = self.get_application()
        if self.background.get_active() and app.get_dbus_connection():
            try:
                self.tray = StatusItem(app.get_dbus_connection(), self.present)
            except GLib.Error:
                self.problem.set_text(
                    tr("ui.tray_unavailable_reopen_from_the_launcher")
                )

    def quit_workspace(self):
        self.background.set_active(False)
        self.close()

    def notify_received(self):
        if self.notices.get_active():
            message = Gio.Notification.new(tr("ui.crossdevice_received_a_file"))
            message.set_body(tr("ui.verified_and_saved_open_the_inbox"))
            message.set_default_action("app.show")
            self.get_application().send_notification("inbox", message)

    def inbox_page(self):
        self.tray = None
        self.background = localized(
            Gtk.CheckButton, label=tr("ui.keep_transfers_running_on_close_for")
        )
        self.notices = localized(
            Gtk.CheckButton, label=tr("ui.notify_on_receipt_without_filenames")
        )
        app = self.get_application()
        available = bool(app.get_application_id() and app.get_dbus_connection())
        self.background.set_sensitive(available)
        self.notices.set_sensitive(available)
        self.background.connect("toggled", self.tray_changed)
        self.folder = text(str(self.inbox))
        self.folder.set_selectable(True)
        self.browse = button(tr("ui.choose_folder"), lambda: self.choose(True))
        self.receive = button(tr("ui.start_receiving"), self.toggle_inbox, True)
        self.incoming = Gtk.ProgressBar()
        self.bound = text("", "title-3")
        self.bound.set_selectable(True)
        return row(
            text(tr("ui.local_inbox"), "headline"),
            text(
                tr("ui.any_paired_device_can_send_to"),
                "dim-label",
            ),
            section(
                text(tr("ui.save_to"), "title-3"),
                self.folder,
                row(self.browse, button(tr("ui.open_folder"), self.open_folder)),
            ),
            section(self.bound, self.receive, self.incoming, self.status["serve"]),
            section(
                self.notices,
                self.background,
                text(
                    tr("ui.restore_from_the_tray_or_app")
                    if available
                    else tr("ui.session_bus_unavailable_closing_exits"),
                    "dim-label",
                ),
                button(tr("ui.quit_crossdevice"), self.quit_workspace),
            ),
            vertical=True,
        )

    def open_folder(self):
        try:
            self.inbox.mkdir(parents=True, exist_ok=True)
            Gio.AppInfo.launch_default_for_uri(self.inbox.absolute().as_uri(), None)
        except (OSError, GLib.Error) as error:
            self.status["serve"].set_text(str(error))

    def choose(self, folder):
        action = (
            Gtk.FileChooserAction.SELECT_FOLDER
            if folder
            else Gtk.FileChooserAction.OPEN
        )
        dialog = Gtk.FileChooserNative.new(
            tr("ui.inbox_folder") if folder else tr("ui.choose_files_2"),
            self,
            action,
            None,
            None,
        )
        dialog.set_modal(True)
        dialog.set_select_multiple(not folder)

        def selected(chooser, result):
            try:
                if result == Gtk.ResponseType.ACCEPT and not self.closed:
                    paths = [
                        Path(path)
                        for f in chooser.get_files()
                        if (path := f.get_path())
                    ]
                    if folder and paths and "serve" not in self.jobs:
                        self.inbox = paths[0]
                        self.folder.set_text(str(self.inbox))
                        self.data["inbox"] = str(self.inbox)
                        self.persist()
                    elif not folder:
                        self.add_files(paths)
            finally:
                chooser.destroy()

        dialog.connect("response", selected)
        dialog.show()

    def input_page(self):
        self.control_peer = ""
        self.control_phase = "local"
        self.control_serial = 0
        self.control_allowed = False
        self.control_join = False
        self.input_devices = Gtk.DropDown(model=Gtk.StringList.new([]))
        self.input_address = address(49182)
        self.input_status = text(tr("ui.session_off"), "title-3")
        self.status["control"] = self.input_status
        self.input_bind = "0.0.0.0:49182"
        self.input_label = text("", "title-3")
        self.input_peer = text("", "dim-label")
        self.input_devices.connect("notify::selected", self.input_selection)
        self.input_guard = None
        self.exchange = localized(
            Gtk.CheckButton, label=tr("ui.exchange_display_geometry_for_this_session")
        )
        self.input_form = section(
            self.input_label,
            self.input_devices,
            self.input_address,
            self.exchange,
            row(
                button(tr("ui.host"), lambda: self.start_input(True), True),
                button(tr("ui.join"), lambda: self.start_input(False)),
            ),
        )
        self.input_request = button(
            tr("ui.request_control"),
            lambda: self.control_command("handoff"),
            True,
        )
        self.input_accept = button(
            tr("ui.allow_this_request"),
            lambda: self.accept_input(True),
            True,
        )
        self.input_reject = button(tr("ui.reject"), lambda: self.accept_input(False))
        self.input_take = button(tr("ui.take_back"), self.take_input)
        self.input_end = button(tr("ui.end_session"), self.stop_input)
        self.input_line = Gtk.Entry(
            hexpand=True,
            placeholder_text=tr("ui.send_one_line_while_controlling"),
        )
        self.input_send = button(tr("ui.send_text"), self.send_input)
        self.input_line.connect("activate", lambda _: self.send_input())
        self.input_buffer = Gtk.TextBuffer()
        self.input_editor = Gtk.TextView(
            buffer=self.input_buffer,
            wrap_mode=Gtk.WrapMode.WORD_CHAR,
            top_margin=12,
            left_margin=12,
            bottom_margin=12,
            right_margin=12,
        )
        key = Gtk.EventControllerKey()
        key.set_propagation_phase(Gtk.PropagationPhase.CAPTURE)
        key.connect("key-pressed", lambda *_: self.take_input() or False)
        self.input_editor.add_controller(key)
        click = Gtk.GestureClick()
        click.set_propagation_phase(Gtk.PropagationPhase.CAPTURE)
        click.connect("pressed", lambda *_: self.take_input())
        self.input_editor.add_controller(click)
        self.input_pad = Gtk.Fixed(hexpand=True, height_request=64)
        self.input_pad.add_css_class("surface")
        self.marker = Gtk.Label(label="●", visible=False)
        self.input_pad.put(self.marker, 0, 0)
        self.last_motion = 0
        motion = Gtk.EventControllerMotion()
        motion.connect("motion", self.move_input)
        self.input_pad.add_controller(motion)
        self.pad_hint = text("", "dim-label")
        self.input_view = section(
            scroll(self.input_editor, 120), self.pad_hint, self.input_pad
        )
        escape = Gtk.EventControllerKey()
        escape.set_propagation_phase(Gtk.PropagationPhase.CAPTURE)
        escape.connect("key-pressed", self.input_escape)
        self.add_controller(escape)
        self.control_widgets()
        return row(
            text(tr("ui.app_collaboration"), "headline"),
            text(
                tr("ui.input_stays_in_this_workspace_each"),
                "dim-label",
            ),
            self.input_form,
            self.input_peer,
            self.input_status,
            row(
                self.input_request,
                self.input_accept,
                self.input_reject,
                self.input_take,
                self.input_end,
            ),
            self.input_view,
            row(self.input_line, self.input_send),
            self.layout_panel(),
            vertical=True,
        )

    def input_escape(self, _, key, *args):
        if self.control_peer and key == Gdk.KEY_Escape:
            self.take_input()
            return True
        return False

    def input_selection(self, *_):
        if self.control_peer:
            return
        self.exchange.set_active(False)
        self.remote_monitors([], "")
        item = self.input_devices.get_selected_item()
        peer = item.get_string() if item else ""
        self.input_label.set_text(
            self.label(peer) if peer else tr("ui.pair_a_device_first")
        )
        addr = self.contacts.get(peer, {}).get("address", "")
        self.input_address.set_text(
            addr.rsplit(":", 1)[0] + ":49182" if ":" in addr else ""
        )

    def control_widgets(self):
        on = bool(self.control_peer)
        self.input_form.set_sensitive(not on)
        self.input_form.set_visible(not on)
        self.input_peer.set_visible(on)
        if on:
            self.input_peer.set_text(
                self.label(self.control_peer) + " · " + self.control_peer
            )
        self.input_send.set_visible(on and self.control_join)
        self.input_line.set_visible(on and self.control_join)
        self.input_request.set_visible(
            on and self.control_join and self.control_phase == "local"
        )
        deciding = on and not self.control_join and self.control_phase == "pending"
        self.input_accept.set_visible(deciding)
        self.input_reject.set_visible(deciding)
        self.input_end.set_visible(on)
        self.input_take.set_visible(
            on
            and not deciding
            and self.control_phase in ("pending", "remote", "returning")
        )
        sending = on and self.control_join and self.control_phase == "remote"
        self.input_line.set_sensitive(sending)
        self.input_send.set_sensitive(sending)
        self.input_editor.set_editable(not on or not self.control_join)
        self.input_view.set_sensitive(
            not on or not self.control_join or sending or self.control_phase == "local"
        )
        if hasattr(self, "layout_box"):
            self.layout_box.set_sensitive(not on or self.control_phase == "local")

    def start_input(self, receive):
        item = self.input_devices.get_selected_item()
        if not item or self.control_peer:
            return
        peer = item.get_string()
        if peer not in self.trusted:
            return
        self.refresh_monitors()
        extra = (
            ["--screens", json.dumps(self.samples)]
            if self.exchange.get_active() and self.samples
            else []
        )
        self.exchange.set_active(False)
        try:
            self.input_guard = SessionGuard(self.stop_input)
        except GLib.Error:
            # No logind on e.g. nested X servers. App-only focus guard still applies.
            self.input_guard = None
        except ValueError:
            self.input_status.set_text(tr("ui.session_is_locked"))
            return
        self.control_join = not receive
        self.control_peer = peer
        self.control_allowed = False
        self.request_issued = False
        self.control_phase = "connecting"
        self.control_serial = 0
        self.blocked_serial = 0
        self.input_status.set_text(tr("ui.connecting"))
        self.control_widgets()
        if not self.run_peer(
            "control-listen" if receive else "control",
            self.input_bind if receive else self.input_address.get_text().strip(),
            peer,
            *extra,
        ):
            self.release_guard()
            self.control_peer = ""
            self.control_widgets()

    def control_command(self, command):
        if job := self.jobs.get("control"):
            if command.startswith("preview "):
                parts = command.split()
                if (
                    not self.control_join
                    or len(parts) != 4
                    or self.control_phase not in ("pending", "remote")
                    or parts[1] != str(self.control_serial)
                ):
                    return
            if command == "handoff" or command.startswith("border "):
                if self.control_phase != "local":
                    return
                self.request_issued = True
                self.edge_request = command.startswith("border ")
            job.answer(command)

    def accept_input(self, allow):
        if not self.control_join and self.control_phase == "pending":
            self.control_command(
                ("accept" if allow else "reject") + f" {self.control_serial}"
            )
            if not allow:
                self.blocked_serial = self.control_serial
            self.control_phase = "deciding"
            self.control_widgets()

    def take_input(self):
        if not self.control_peer:
            return
        self.edge_armed = False
        if self.request_issued and self.control_phase == "local":
            self.request_issued = False
            self.control_phase = "withdrawing"
            self.control_widgets()
            self.control_command("take")
            return
        if self.control_phase in ("pending", "deciding", "remote", "returning"):
            self.control_allowed = False
            self.blocked_serial = self.control_serial
            self.control_phase = "local"
            self.control_widgets()
            self.control_command("take")
            self.input_status.set_text(tr("ui.local_control"))
            self.marker.set_visible(False)

    def send_input(self):
        value = self.input_line.get_text()
        if (
            self.control_peer
            and self.control_join
            and self.control_phase == "remote"
            and value
            and len(value.encode()) <= 4096
            and not any(ord(c) < 32 or 127 <= ord(c) <= 159 for c in value)
        ):
            self.control_command("text " + value)
            self.input_line.set_text("")

        elif self.control_phase == "remote":
            self.input_status.set_text(tr("ui.use_one_line_of_up_to"))

    def move_input(self, controller, x, y):
        if (
            self.mapped_side
            and self.control_join
            and self.control_phase == "local"
            and self.is_active()
            and not self.is_fullscreen()
        ):
            if controller and controller.get_current_event_state() & (
                Gdk.ModifierType.BUTTON1_MASK
                | Gdk.ModifierType.BUTTON2_MASK
                | Gdk.ModifierType.BUTTON3_MASK
            ):
                return
            self.try_border(
                x, y, self.input_pad.get_width(), self.input_pad.get_height()
            )
        if (
            self.control_peer
            and self.control_join
            and self.edge_request
            and self.control_phase == "pending"
        ):
            now = time.monotonic()
            if now - self.last_motion >= 0.016:
                self.last_motion = now
                width = max(1, self.input_pad.get_width())
                height = max(1, self.input_pad.get_height())
                self.control_command(
                    f"preview {self.control_serial} {self.pad_position(x, y, width, height)}"
                )
        if self.control_peer and self.control_join and self.control_phase == "remote":
            now = time.monotonic()
            if now - self.last_motion < 0.016:
                return
            self.last_motion = now
            width = max(1, self.input_pad.get_width())
            height = max(1, self.input_pad.get_height())
            self.control_command(f"move {self.pad_position(x, y, width, height)}")

    def try_border(self, x, y, w, h):
        side = self.mapped_side
        if not side or w < 16 or h < 16:
            return
        distance = {"left": x, "right": w - x, "top": y, "bottom": h - y}[side]
        if distance > 12:
            self.edge_armed = True
        elif 0 <= distance <= 5 and self.edge_armed:
            self.edge_armed = False
            self.control_command(f"border {side} {self.pad_position(x, y, w, h)}")

    @staticmethod
    def pad_position(x, y, w, h):
        return f"{max(0, min(65535, round(x / w * 65535)))} {max(0, min(65535, round(y / h * 65535)))}"

    def input_event(self, event):
        kind = event["event"]
        if kind == "state":
            if event["serial"] < self.control_serial or (
                event["phase"] in ("remote", "pending")
                and (
                    event["serial"] <= self.blocked_serial
                    or self.control_phase == "withdrawing"
                )
            ):
                return
            if event["phase"] in ("local", "returning", "suspended"):
                self.blocked_serial = max(self.blocked_serial, event["serial"])
            self.request_issued = False
            self.edge_armed = False
            self.control_phase = event["phase"]
            self.control_serial = event["serial"]
            self.control_allowed = (
                not self.control_join and self.control_phase == "remote"
            )
            self.input_status.set_text(
                {
                    "local": tr("ui.local_control"),
                    "pending": tr("ui.awaiting_consent"),
                    "remote": (
                        tr("ui.peer_controls_this_area")
                        if not self.control_join
                        else tr("ui.controlling_the_peer_area")
                    ),
                    "suspended": tr("ui.session_suspended"),
                    "returning": tr("ui.returning_control"),
                }.get(self.control_phase, self.control_phase)
            )
            if self.control_phase != "remote":
                self.marker.set_visible(False)
            self.control_widgets()
        elif (
            kind == "input"
            and self.control_allowed
            and event["serial"] == self.control_serial
        ):
            value = event["input"]
            if "Text" in value:
                self.input_buffer.insert_at_cursor(value["Text"])
            elif "Move" in value:
                move = value["Move"]
                self.input_pad.move(
                    self.marker,
                    max(0, self.input_pad.get_width() - 18) * move["x"] / 65535,
                    max(0, self.input_pad.get_height() - 20) * move["y"] / 65535,
                )
                self.marker.set_visible(True)

    def release_guard(self):
        if self.input_guard:
            self.input_guard.close()
            self.input_guard = None

    def stop_input(self):
        self.release_guard()
        self.map_pending = False
        self.mapped_side = None
        self.control_allowed = False
        self.blocked_serial = self.control_serial
        self.marker.set_visible(False)
        self.input_line.set_text("")
        if job := self.jobs.get("control"):
            job.stop()

    def clipboard_page(self):
        self.sync = None
        self.both = localized(Gtk.CheckButton, label=tr("ui.two_way"))
        self.clip_reader = None
        self.clip_tag = ""
        self.clip_until = 0
        self.clip_peer = ""
        self.clip_deadline = 0
        self.clip_generation = 0
        self.clip_devices = Gtk.DropDown(model=Gtk.StringList.new([]))
        self.clip_label = text()
        self.clip_address = address(49183)
        self.clip_devices.connect("notify::selected", self.clip_selection)
        self.clip_form = section(
            self.clip_label,
            self.clip_devices,
            self.clip_address,
            row(
                button(
                    tr("ui.send_text_2"),
                    lambda: self.authorize_clip(False),
                    True,
                ),
                button(tr("ui.receive_once"), lambda: self.authorize_clip(True)),
            ),
            row(
                self.both,
                button(
                    tr("ui.host_sync"),
                    lambda: self.authorize_clip(True, True),
                ),
                button(
                    tr("ui.join_sync"),
                    lambda: self.authorize_clip(False, True),
                ),
            ),
            text(
                tr("ui.host_receives_joiner_sends_both_can"),
                "dim-label",
            ),
        )
        self.clip_cancel = button(tr("ui.cancel_permission"), self.stop_clip)
        self.clip_cancel.set_visible(False)
        self.status["clipboard"] = text()
        self.status["clipboard"].set_selectable(True)
        self.clip_watch = None
        return row(
            text(tr("ui.clipboard"), "headline"),
            text(
                tr("ui.off_by_default_authorize_one_device"),
                "dim-label",
            ),
            text(tr("ui.start_receiving_first_then_enter_that")),
            self.clip_form,
            self.clip_cancel,
            self.status["clipboard"],
            vertical=True,
        )

    def clip_selection(self, *_):
        item = self.clip_devices.get_selected_item()
        peer = item.get_string() if item else ""
        self.clip_label.set_text(
            self.label(peer) if peer else tr("ui.pair_a_device_first")
        )
        addr = self.contacts.get(peer, {}).get("address", "")
        self.clip_address.set_text(
            addr.rsplit(":", 1)[0] + ":49183" if ":" in addr else ""
        )

    def clip_change(self, *_):
        self.clip_generation += 1

    def authorize_clip(self, receive, auto=False):
        item = self.clip_devices.get_selected_item()
        if not item or self.clip_peer:
            return
        peer = item.get_string()
        dialog = Gtk.MessageDialog(
            transient_for=self,
            modal=True,
            buttons=Gtk.ButtonsType.YES_NO,
            text=tr("ui.sync_new_copies_for_seconds_filters")
            if auto
            else tr("ui.allow_this_device_to_replace_your")
            if receive
            else tr("ui.send_current_clipboard_text_to_this"),
            secondary_text=f"{self.label(peer)}\n{peer}"
            + ("\n" + TextSync.mode(receive, self.both.get_active()) if auto else ""),
        )
        dialog.set_default_response(Gtk.ResponseType.NO)

        def response(dialog, choice):
            dialog.destroy()
            if choice == Gtk.ResponseType.YES:
                if auto:
                    self.start_sync(peer, receive, self.both.get_active())
                else:
                    self.start_clip(peer, receive)

        dialog.connect("response", response)
        dialog.present()

    def start_sync(self, peer, host, both, bind="0.0.0.0:49183"):
        if (
            self.closed
            or self.clip_peer
            or peer not in self.trusted
            or self.pages.get_visible_child_name() != "clipboard"
        ):
            return
        try:
            self.sync = TextSync(self, peer, host, both)
        except (GLib.Error, ValueError):
            self.status["clipboard"].set_text(
                tr("ui.session_lock_status_unavailable_use_one")
            )
            return
        self.clip_peer = peer
        self.clip_form.set_sensitive(False)
        self.clip_cancel.set_visible(True)
        if not self.run_peer(
            "clipboard-sync-listen" if host else "clipboard-sync",
            bind if host else self.clip_address.get_text().strip(),
            peer,
        ):
            self.end_clip()
            return
        self.sync.answer(dict(allow_sync=peer, both=both))

    def stop_clip(self):
        if self.sync:
            self.sync.stop()
            self.sync = None
        self.clip_deadline = 0
        if self.clip_reader:
            self.clip_reader.cancel()
            self.clip_reader = None
        if job := self.jobs.get("clipboard"):
            job.stop()
        else:
            self.end_clip()

    def unwatch(self):
        if self.clip_watch is not None:
            self.get_clipboard().disconnect(self.clip_watch)
            self.clip_watch = None

    def end_clip(self):
        if self.sync:
            self.sync.stop()
            self.sync = None
            self.status["clipboard"].set_text(
                tr("ui.sync_ended_authorize_again_to_reconnect")
            )
        self.unwatch()
        self.clip_form.set_sensitive(True)
        self.clip_cancel.set_visible(False)
        self.clip_peer = ""
        self.clip_deadline = 0

    def start_clip(self, peer, receive, bind="0.0.0.0:49183"):
        if peer not in self.trusted or self.clip_peer or self.closed:
            return
        self.clip_peer = peer
        self.clip_form.set_sensitive(False)
        self.clip_cancel.set_visible(True)
        self.clip_deadline = time.monotonic() + 60
        self.clip_watch = self.get_clipboard().connect("changed", self.clip_change)
        self.clip_changed = self.clip_generation
        self.clip_receiving = receive
        status = self.status["clipboard"]
        grant = {
            "allow_once": peer,
            "previous": self.clip_tag if time.monotonic() < self.clip_until else "",
        }

        def launch():
            if not self.run_peer(
                "clipboard-listen" if receive else "clipboard-send",
                bind if receive else self.clip_address.get_text().strip(),
                peer,
            ):
                self.end_clip()
                return
            self.jobs["clipboard"].answer(json.dumps(grant, ensure_ascii=False))

        if receive:
            launch()
            return
        board = self.get_clipboard()
        types = board.get_formats().get_mime_types()
        if any(
            t in types
            for t in (
                "x-kde-passwordManagerHint",
                "application/x-kde-passwordmanagerhint",
                "application/x-keepassxc",
            )
        ):
            status.set_text(tr("ui.protected_clipboard"))
            self.end_clip()
            return
        request = Gio.Cancellable()
        self.clip_reader = request

        def ready(board, result):
            if self.clip_reader != request or self.closed:
                return
            self.clip_reader = None
            try:
                content = board.read_text_finish(result)
            except GLib.Error:
                content = None
            if (
                not content
                or len(content.encode()) > 4096
                or self.clip_changed != self.clip_generation
                or time.monotonic() >= self.clip_deadline
            ):
                status.set_text(tr("ui.copy_up_to_kib_of_plain"))
                self.end_clip()
                return
            grant["text"] = content
            launch()

        board.read_text_async(request, ready)

    def clip_event(self, event):
        kind = event["event"]
        if kind == "clipboard_apply":
            applied = False
            if (
                self.clip_receiving
                and event["fingerprint"] == self.clip_peer
                and self.clip_peer in self.trusted
                and time.monotonic() < self.clip_deadline
                and self.clip_generation == self.clip_changed
            ):
                try:
                    applied = self.get_clipboard().set_content(
                        Gdk.ContentProvider.new_for_value(event["text"])
                    )
                except (GLib.Error, ValueError, TypeError):
                    pass
            self.jobs["clipboard"].answer("applied" if applied else "declined")
        elif kind == "clipboard_done" and event["fingerprint"] == self.clip_peer:
            self.clip_tag = event["digest"]
            self.clip_until = time.monotonic() + 10
            self.status["clipboard"].set_text(
                tr("ui.applied_locally")
                if self.clip_receiving
                else tr("ui.applied_by_peer")
            )

    def history_page(self):
        self.search = localized(
            Gtk.SearchEntry,
            placeholder_text=tr("ui.search_file_device_or_status"),
            hexpand=True,
        )
        self.search.connect("search-changed", lambda *_: self.show_history())
        self.filter = Gtk.DropDown(
            model=Gtk.StringList.new([tr("ui.all"), tr("ui.sent"), tr("ui.received")])
        )
        self.filter.connect("notify::selected", lambda *_: self.show_history())
        self.history_rows = Gtk.ListBox(selection_mode=Gtk.SelectionMode.NONE)
        self.visible_history = {}
        self.no_history = text(tr("ui.no_transfers_yet"), "dim-label")
        return row(
            text(tr("ui.activity"), "headline"),
            text(
                tr("ui.last_transfers_stored_on_this_device"),
                "dim-label",
            ),
            row(self.search, self.filter),
            self.no_history,
            self.history_rows,
            vertical=True,
        )

    def record(self, path, name, peer, status, direction, *, receipt=None, size=None):
        self.history.insert(
            0,
            dict(
                time=datetime.now().astimezone().strftime("%Y-%m-%d %H:%M"),
                file=name,
                path=str(path),
                peer=peer,
                status=status,
                direction=direction,
            ),
        )
        if receipt is not None:
            self.history[0].update(receipt=receipt, bytes=size)
        del self.history[100:]
        self.update_presence()
        self.persist()
        self.show_history()

    def show_history(self):
        # Persist every receipt immediately, but only build visible rows.
        self.history_dirty = self.pages.get_visible_child_name() != "history"
        if self.history_dirty:
            return
        query = self.search.get_text().strip().casefold()
        kind = self.filter.get_selected()
        filtered = [
            x
            for x in self.history
            if (not kind or (x["direction"] == "send") == (kind == 1))
            and query
            in (
                " ".join((x["file"], history_status(x), x["peer"]))
                + " "
                + self.label(x["peer"])
            ).casefold()
        ]
        self.no_history.set_visible(not filtered)
        # Records are immutable and ordered newest first. Filtering and newly
        # received files preserve the relative order of all unchanged rows.
        # Alias or trust changes must replace the label and retry action.
        keys = [
            (
                id(item),
                self.label(item["peer"]),
                item["direction"] == "send" and item["peer"] in self.trusted,
                history_status(item),
            )
            for item in filtered
        ]
        for key in self.visible_history.keys() - set(keys):
            _, old = self.visible_history.pop(key)
            self.history_rows.remove(old)
        for index, (key, item) in enumerate(zip(keys, filtered, strict=True)):
            if key in self.visible_history:
                continue
            _, name, retry, status = key
            title = text(item["file"], "title-3")
            title.set_hexpand(True)
            title.set_tooltip_text(item["path"])
            top = row(title)
            if retry:
                top.append(button(tr("ui.send_again"), lambda i=item: self.retry(i)))
            meta = f"{item['time']}   ·   {name}"
            widget = Gtk.ListBoxRow(
                child=section(top, text(status), text(meta, "dim-label"))
            )
            self.history_rows.insert(widget, index)
            # Retain the record while its id is used, including hidden pages.
            self.visible_history[key] = (item, widget)

    def retry(self, item):
        peer = item["peer"]
        self.pages.set_visible_child_name("send")
        if peer not in self.trusted or self.current:
            return
        if any(not d.saved for d in self.queue) and peer != self.data.get("selected"):
            self.status["send"].set_text(tr("ui.finish_the_current_queue_first"))
            return
        self.pick_device(peer)
        self.queue.append(Draft(Path(item["path"]), item["file"]))
        self.render_queue()
        self.status["send"].set_text(tr("ui.added_to_queue_check_the_address"))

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
            self.status["pair"].set_text(tr("ui.waiting_for_confirmation"))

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
                tr("ui.stop_receiving") if active else tr("ui.start_receiving")
            )
            if not active:
                self.inbox_status.set_text(tr("ui.inbox_off"))
                self.incoming.set_fraction(0)
        elif key == "send":
            self.stop_send.set_visible(active)
            self.pause_send.set_visible(active)

        self.start_pair.set_sensitive(
            not any(k in self.jobs for k in ("forget", "send"))
        )
        self.device_rows.set_sensitive(
            not any(k in self.jobs for k in ("pair", "forget", "send"))
        )
        editing = not any(k in self.jobs for k in ("pair", "forget", "send"))
        self.recipient.set_sensitive(editing)
        self.queue_area.set_sensitive(
            not any(k in self.jobs for k in ("pair", "forget"))
        )
        self.file_actions.set_visible("send" not in self.jobs)
        self.send.set_visible(editing)

    def run_peer(self, operation, *args):
        key = "pair" if operation == "pair-listen" else operation
        if operation == "control-listen":
            key = "control"
        if operation.startswith("clipboard-"):
            key = "clipboard"
        if self.closed or key in self.jobs:
            return False
        status = self.status.get("pair" if key == "forget" else key, self.problem)
        try:
            self.jobs[key] = Job(
                [*self.command, operation, *args],
                lambda event: self.handle(key, event),
                control=key == "control",
            )
        except (OSError, ValueError) as error:
            status.set_text(str(error))
            return False
        self.busy(key, True)
        if key != "peers":
            status.set_text(
                tr("ui.checking_file") if key == "send" else tr("ui.connecting")
            )
        return True

    def finish(self, key, code, status):
        job = self.jobs.pop(key)
        self.listeners.pop(key, None)
        if key in ("discard", "partials"):
            if code:
                status.set_text(tr("ui.in_use_or_changed_refresh_and"))
            elif key == "discard":
                self.checkpoints()
            else:
                status.set_text(
                    ""
                    if self.partial_list.get_first_child()
                    else tr("ui.no_checkpoints")
                )
            return
        if key == "discover":
            self.display_nearby([])
            if job.cancelled and self.scan.get_active():
                self.discovery()
            elif not job.cancelled:
                self.scan_status.set_text(tr("ui.discovery_unavailable_use_manual_ip"))
            return
        if key in ("serve", "pair"):
            self.publish("files" if key == "serve" else "pair")
        if job.cancelled and not (key == "send" and self.current.saved):
            if key == "send" and self.paused:
                self.send.set_label(tr("ui.resume_queue"))
                status.set_text(tr("ui.paused_resume_rechecks_the_file_and"))
            else:
                status.set_text(tr("ui.stopped"))
        elif code and not job.error and key != "send":
            status.set_text(tr("ui.cd_peer_exited_unexpectedly"))
        if key == "send":
            if not self.current.saved:
                if not job.error and not job.cancelled:
                    status.set_text(tr("ui.transfer_interrupted_check_the_inbox_then"))
                self.current.status = status.get_text()
                self.record(
                    self.current.path,
                    self.current.name,
                    self.batch_peer,
                    self.current.status,
                    "send",
                )
                # A peer or connection failure affects every remaining item.
                # Keep the persisted drafts, but do not launch more helpers.
                if not job.can_continue_batch and self.pending:
                    for draft in self.pending:
                        draft.status = tr("ui.not_attempted")
                    self.pending.clear()
                    self.send.set_label(tr("ui.retry_unsaved"))
            self.next_item()
            return
        self.busy(key, False)
        if key == "peers" and not code and self.identity.get_text():
            self.refresh_devices()
            self.show_history()
            self.loading = False
            self.pages.set_sensitive(True)
            self.scan.set_active(self.data.get("discovery") is True)
            if self.trusted:
                self.pages.set_visible_child_name("send")
        elif key == "clipboard":
            self.end_clip()
        elif key == "control":
            self.release_guard()
            self.control_peer = ""
            self.control_phase = "local"
            self.request_issued = False
            self.remote_monitors([], "")
            self.control_allowed = False
            self.marker.set_visible(False)
            self.input_line.set_text("")
            if job.stale_input:
                self.input_status.set_text(
                    tr("ui.delayed_input_discarded_request_control_again")
                )
            elif not code and not job.cancelled and not job.error:
                self.input_status.set_text(tr("ui.session_ended"))
            self.control_widgets()
        elif key == "forget" and not code:
            self.trusted.remove(self.forgetting)
            self.contacts.pop(self.forgetting, None)
            self.unfinished.pop(self.forgetting, None)
            self.refresh_devices()
            self.show_history()
            self.persist()
            status.set_text(tr("ui.trust_revoked"))
        elif key == "pair":
            self.prompt = None
        elif key == "serve":
            self.bound.set_text("")
            self.incoming_item = None

    def handle(self, key, event):
        if self.closed:
            return
        kind = event["event"]
        status = self.status.get("pair" if key == "forget" else key, self.problem)
        job = self.jobs[key]
        if kind == "exit":
            self.finish(key, event["status"], status)
            return
        if key == "partials" and kind == "partial":
            kind_label = (
                tr("ui.incoming")
                if event["id"].startswith("inc-")
                else tr("ui.outgoing_record")
            )
            self.partial_list.append(
                row(
                    text(f"{kind_label} · {event['id'][4:14]} · {event['bytes']:,} B"),
                    button(tr("ui.discard"), lambda: self.confirm_discard(event)),
                )
            )
            return
        if job.cancelled and kind not in ("paired", "sent", "received"):
            return
        if (
            key == "control"
            and kind in ("screens", "mapped")
            and event["fingerprint"] == self.control_peer
        ):
            if kind == "screens":
                self.remote_monitors(event["screens"], event["revision"])
            elif event.get("request", 0) != self.map_request and (
                event.get("request", 0) or event["valid"]
            ):
                return
            elif not event["valid"]:
                self.map_pending = False
                self.mapped_side = None
                self.clear_mapping()
            else:
                if not self.map_pending:
                    return
                self.map_pending = False
                self.mapped_side = event["side"]
                self.edge_armed = False
                if self.mapped_side:
                    label = {
                        "top": tr("ui.above"),
                        "right": tr("ui.right"),
                        "left": tr("ui.left"),
                        "bottom": tr("ui.below"),
                    }[self.mapped_side]
                    self.pad_hint.set_text(
                        tr("ui.cross_the_edge_to_request_esc", label)
                    )
                self.range_hint.set_visible(False)
                self.status["layout"].set_text(layout_caption(event))
            return
        if (
            kind == "layout"
            and key == "layout"
            and self.offline_preview
            and event["fingerprint"] == self.layout_peer()
            and not self.remote_samples
        ):
            self.range_hint.set_visible(False)
            status.set_text(layout_caption(event))
        elif kind == "nearby" and key == "discover":
            self.display_nearby(event["devices"])
        elif kind == "identity" and key == "peers":
            self.identity.set_text(event["fingerprint"])
            self.cert_name.set_text(event["name"])
            self.device.set_text(self.data.get("label") or event["name"])
        elif kind == "peer" and key == "peers":
            self.trusted.append(event["fingerprint"])
        elif kind == "paired" and key == "pair" and self.prompt:
            peer = event["fingerprint"]
            if self.prompt["fingerprint"] != peer:
                return
            if peer not in self.trusted:
                self.trusted.append(peer)
            info = self.contacts.setdefault(peer, {})
            info["name"] = self.prompt["name"]
            info.setdefault(
                "address", self.prompt["address"].rsplit(":", 1)[0] + ":49181"
            )
            self.refresh_devices(peer)
            self.show_history()
            self.persist()
            status.set_text(tr("ui.paired_2") + self.label(peer))
            self.clear_code()
        elif kind in ("state", "input") and key == "control":
            # Match the helper's 750 ms liveness limit. Stale grants and input
            # must not be replayed when the UI becomes responsive again.
            queued = event.get("_queued_at")
            if queued is not None and time.monotonic() - queued >= 0.750:
                job.stale_input = True
                self.stop_input()
                return
            self.input_event(event)
        elif key == "clipboard" and self.sync and kind.startswith("sync_"):
            self.sync.event(event)
        elif kind in ("clipboard_done", "clipboard_apply"):
            self.clip_event(event)
        elif kind == "compare":
            self.publish("pair")
            self.prompt = event
            self.pages.set_visible_child_name("pair")
            self.code.set_text(event["code"])
            status.set_text(
                f"{event['name']} · {event['address']}\n{event['fingerprint']}"
            )
            self.challenge.set_visible(True)
            self.digits.grab_focus()
        elif kind == "listening":
            addr = event["address"]
            if key in ("serve", "pair"):
                self.publish("files" if key == "serve" else "pair", addr)
            port = addr.rsplit(":", 1)[1]
            self.refresh_addresses()
            if key == "serve":
                self.inbox_status.set_text(tr("ui.inbox_udp") + port)
            self.show_listener(key, addr)
        elif kind == "preparing" and key == "send" and self.current:
            self.transfer_status(event)
            message = self.current.status
            if event.get("delayed"):
                message = (
                    tr("ui.still_waiting_check_the_network_and")
                    if event["phase"] in ("connecting", "negotiating")
                    else tr("ui.slow_read_check_the_source_drive")
                )
            status.set_text(message)
        elif kind == "waiting" and key == "send":
            self.update_batch()
            self.transfer_status(event)
            status.set_text(
                tr("ui.still_waiting_for_a_save_receipt")
                if event["bytes"] == event["total"]
                else tr("ui.no_new_progress_check_the_network")
            )
        elif kind in ("progress", "receiving"):
            bar = self.progress if key == "send" else self.incoming
            bar.set_fraction(event["bytes"] / max(1, event["total"]))
            if kind == "receiving":
                self.incoming_item = event
            elif key == "send":
                self.current.size = event["total"]
                self.update_batch(event)
                self.transfer_status(event)
            message = f"{event['bytes']:,} / {event['total']:,} B"
            if event.get("rate") and event.get("eta"):
                speed = event["rate"] / 1048576
                eta = event["eta"]
                message += tr("ui.mib_s_s_left", f"{speed:.1f}", eta)
            if event["bytes"] == event["total"]:
                message += tr("ui.waiting_for_receipt")
            status.set_text(message)
        elif kind == "reconfirmed" and key == "serve":
            status.set_text(tr("ui.receipt_confirmed_again_no_new_file"))
        elif kind in ("sent", "received"):
            sent = kind == "sent"
            peer = event["fingerprint"]
            path = Path(event["path"])
            if sent and (peer != self.batch_peer or path != self.current.path):
                return
            (self.progress if sent else self.incoming).set_fraction(1)
            receipt = "confirmed" if sent and event.get("reconfirmed") else kind
            result = receipt_status(receipt, event["bytes"])
            name = self.current.name if sent else path.name
            status.set_text(f"{result} · {name}\n{peer}")
            if sent:
                self.current.saved = True
                self.current.size = event["bytes"]
                self.update_batch()
                self.current.status = result
                if not job.cancelled or self.paused:
                    self.remember_queue()
                self.contacts.setdefault(peer, {})["address"] = self.batch_address
            else:
                self.incoming_item = None
                self.notify_received()
            self.record(
                path,
                name,
                peer,
                result,
                "send" if sent else "receive",
                receipt=receipt,
                size=event["bytes"],
            )
        elif kind == "error":
            job.error = event["message"]
            message = job.error
            if key == "send":
                job.can_continue_batch = any(
                    reason in message
                    for reason in (
                        "already exists",
                        "invalid file name",
                        "previously saved file moved or removed",
                    )
                )
            if "previously saved file moved or removed" in message:
                message = tr("ui.previously_saved_file_moved_or_removed")
            elif "permission denied" in message.lower():
                message = tr("ui.cannot_access_this_file_or_folder")
            elif "source changed" in message:
                message = tr("ui.source_changed_check_the_file_before")
            elif (
                "denied" in message
                or "trust was revoked" in message
                or "pair this peer" in message
            ):
                message = tr("ui.authorization_lost_check_pairing_on_both")
            elif "missing saved receipt" in message:
                message = tr("ui.no_receipt_check_the_inbox_then")
            elif key == "control" and any(
                reason in message
                for reason in ("connection lost", "timed out", "elapsed")
            ):
                message = tr("ui.session_interrupted_request_control_again_after")
            elif key == "send" and any(
                reason in message
                for reason in ("connection lost", "timed out", "elapsed")
            ):
                message = tr("ui.connection_interrupted_check_the_inbox_before")
            elif "insufficient disk space" in message or "No space left" in message:
                message = (
                    tr("ui.free_space_for_the_checkpoint_and")
                    if key == "serve" or "No space left" in message
                    else tr("ui.free_space_for_the_checkpoint_and_2")
                )
            elif "already exists" in message:
                message = tr("ui.a_file_already_exists_retry_with")
            elif "address already in use" in message.lower():
                message = tr("ui.port_in_use_choose_another_port")
            elif "4 gib" in message.lower():
                message = tr("cli.too_large")
            elif "checksum" in message.lower():
                message = tr("ui.file_verification_failed_nothing_saved_send")
            elif any(
                x in message.lower()
                for x in ("connection lost", "timed out", "elapsed")
            ):
                message = tr("cli.disconnected")
            else:
                message = tr("ui.could_not_finish_check_the_device")
            job.error = message
            status.set_text(message)
            if key == "pair":
                self.clear_code()
            elif key == "serve" and self.incoming_item:
                info = self.incoming_item
                path = Path(info["path"])
                self.record(path, path.name, info["fingerprint"], message, "receive")
                self.incoming_item = None

    def close_workspace(self, *_):
        if self.background.get_active():
            self.stop_clip()
            self.stop_input()
            if job := self.jobs.get("pair"):
                job.stop()
            self.set_visible(False)
            return True
        if self.tray:
            self.tray.close()
            self.tray = None
        self.closed = True
        GLib.source_remove(self.address_watch)
        self.monitors.disconnect(self.monitor_watch)
        for monitor, signal in self.monitor_signals:
            monitor.disconnect(signal)
        self.unwatch()
        self.stop_clip()
        self.stop_input()
        self.pending.clear()
        for job in self.jobs.values():
            job.stop()


def default_inbox():
    downloads = GLib.get_user_special_dir(GLib.UserDirectory.DIRECTORY_DOWNLOAD)
    return Path(downloads or Path.home() / "Downloads") / "CrossDevice"


def main():
    peer = Path(__file__).resolve().with_name("cd-peer")
    parser = argparse.ArgumentParser(description=tr("gtk.description"))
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
    )
    args = parser.parse_args()
    app = Gtk.Application(application_id="app.crossdevice.Peer")

    def activate(app):
        window = next(
            (w for w in app.get_windows() if isinstance(w, Workspace)), None
        ) or Workspace(
            app,
            args.peer.resolve(),
            args.profile,
            args.name,
            args.inbox,
            args.pair_bind,
            args.inbox_bind,
        )
        window.present()

    show = Gio.SimpleAction.new("show", None)
    show.connect("activate", lambda *_: activate(app))
    app.add_action(show)
    app.connect("startup", lambda _: style())
    app.connect("activate", activate)
    return app.run([])


if __name__ == "__main__":
    raise SystemExit(main())
