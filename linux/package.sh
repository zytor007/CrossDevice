#!/bin/sh
# Run on the same architecture as the Linux helper.
set -eu
cd "$(dirname "$0")/.."
peer=${1:-target/release/cd-peer}
dest=${2:-target/dist}
arch=$(uname -m)
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$dest" "$stage/src" "$stage/extracted"
install -m755 "$peer" "$stage/src/cd-peer"
install -m644 linux/crossdevice.py linux/cd_desktop.py linux/crossdevice.svg linux/install.py LICENSE "$stage/src/"
archive="cd-peer-linux-$arch.tar.gz"
tar --owner=0 --group=0 --numeric-owner -czf "$stage/$archive" -C "$stage/src" \
    cd-peer crossdevice.py cd_desktop.py crossdevice.svg install.py LICENSE
tar -xzf "$stage/$archive" -C "$stage/extracted"
export XDG_DATA_HOME="$stage/用户 data"
app="$XDG_DATA_HOME/crossdevice"
mkdir -p "$app/peer"
printf '{}\n' > "$app/peer/gtk.json"
for pass in 1 2; do
    /usr/bin/python3 -I "$stage/extracted/install.py"
    desktop-file-validate "$XDG_DATA_HOME/applications/app.crossdevice.Peer.desktop"
    cmp "$app/bin/cd-peer" "$peer"
    "$app/bin/cd-peer" "$stage/profile" "Package test" id >/dev/null
    /usr/bin/python3 -I "$app/bin/crossdevice.py" --help >/dev/null
    test "$(cat "$app/peer/gtk.json")" = '{}'
done
mv "$stage/$archive" "$dest/"
(cd "$dest" && sha256sum "$archive" > SHA256SUMS-linux.txt && sha256sum -c SHA256SUMS-linux.txt)
