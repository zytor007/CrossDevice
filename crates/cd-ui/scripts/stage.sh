#!/usr/bin/env bash
# Stage the X11 service and the Mac-compatible CLI. Only the service autostarts.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
root="$(cd "$here/../.." && pwd)"
cd "$root"
cargo build --release --locked -p cd-daemon -p cd-sync --bins --target-dir "$root/target"
mkdir -p "$here/dist"
cp target/release/crossdev target/release/cd-peer "$here/dist/"
