#!/bin/sh
# Isolated Weston session. Uses no display server on the host.
set -eu
cd "$(dirname "$0")/.."
XDG_RUNTIME_DIR=$(mktemp -d)
export XDG_RUNTIME_DIR GDK_BACKEND=wayland WAYLAND_DISPLAY=wayland-cd GSK_RENDERER=cairo GTK_A11Y=none
case "$(weston --version | cut -d ' ' -f 2 | cut -d . -f 1)" in
    1[0-2]) renderer=--use-pixman ;;
    *) renderer=--renderer=pixman ;;
esac
weston --backend=headless-backend.so "$renderer" --socket="$WAYLAND_DISPLAY" \
    --idle-time=0 --log="$XDG_RUNTIME_DIR/weston.log" &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" || true; rm -rf "$XDG_RUNTIME_DIR"' EXIT
for n in $(seq 1 50); do
    if [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ]; then break; fi
    if ! kill -0 "$pid" 2>/dev/null; then break; fi
    sleep 0.1
done
if ! [ -S "$XDG_RUNTIME_DIR/$WAYLAND_DISPLAY" ]; then
    cat "$XDG_RUNTIME_DIR/weston.log" >&2
    exit 1
fi
CD_ISOLATED_DISPLAY=1 /usr/bin/python3 linux/test_workspace.py "${1:-target/debug/cd-peer}"
