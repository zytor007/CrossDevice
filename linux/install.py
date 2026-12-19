#!/usr/bin/python3
"""Install the matching GTK frontend and cd-peer for the current user."""

import argparse
from pathlib import Path
import shutil
import sys
from tempfile import NamedTemporaryFile

from gi.repository import GLib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from cd_i18n import RESOURCE, MESSAGES, tr  # noqa: E402

sys.path.pop(0)


def install(source, destination, mode=0o644):
    destination.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=destination.parent, delete=False) as temp:
        path = Path(temp.name)
        try:
            if isinstance(source, Path):
                with source.open("rb") as file:
                    shutil.copyfileobj(file, temp)
            else:
                temp.write(source.encode())
            temp.flush()
            path.chmod(mode)
            path.replace(destination)
        finally:
            path.unlink(missing_ok=True)


def main():
    source = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=tr("install.description"))
    parser.add_argument("peer", type=Path, nargs="?", default=source / "cd-peer")
    args = parser.parse_args()
    data = Path(GLib.get_user_data_dir())
    target = data / "crossdevice" / "bin"
    entry = data / "applications" / "app.crossdevice.Peer.desktop"
    install(args.peer, target / "cd-peer", 0o755)
    install(RESOURCE, target / "messages.json")
    install(source / "cd_i18n.py", target / "cd_i18n.py")
    install(source / "cd_desktop.py", target / "cd_desktop.py")
    install(source / "crossdevice.py", target / "crossdevice.py")
    install(source / "crossdevice.svg", target / "crossdevice.svg")
    # GLib handles desktop key escaping. Quote the Exec argument separately.
    script = str(target / "crossdevice.py").replace("%", "%%")
    for char in '\\"$`':
        script = script.replace(char, "\\" + char)
    desktop = GLib.KeyFile()
    for key, value in {
        "Type": "Application",
        "Name": "CrossDevice (cd-peer)",
        "Comment": MESSAGES["install.comment"]["en-US"],
        "Exec": f'/usr/bin/python3 -I "{script}"',
        "Icon": str(target / "crossdevice.svg"),
        "Terminal": "false",
        "Categories": "Network;FileTransfer;",
    }.items():
        desktop.set_string("Desktop Entry", key, value)
    desktop.set_locale_string(
        "Desktop Entry", "Comment", "zh_CN", MESSAGES["install.comment"]["zh-CN"]
    )
    install(desktop.to_data()[0], entry)
    print(tr("install.complete"), entry)


if __name__ == "__main__":
    try:
        main()
    except OSError:
        sys.exit(tr("install.failed"))
