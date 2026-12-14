#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
export XDG_DATA_HOME="$temp/测试 user"
export GSK_RENDERER=cairo GTK_A11Y=none
/usr/bin/python3 linux/install.py "${1:-target/debug/cd-peer}"
desktop-file-validate "$XDG_DATA_HOME/applications/app.crossdevice.Peer.desktop"
bin="$XDG_DATA_HOME/crossdevice/bin"
/usr/bin/python3 -I "$bin/crossdevice.py" --help >/dev/null
GDK_BACKEND=x11 CD_ISOLATED_DISPLAY=1 xvfb-run -a /usr/bin/python3 linux/test_workspace.py "$bin/cd-peer"
