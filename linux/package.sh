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
install -m644 linux/crossdevice.py linux/cd_desktop.py linux/cd_i18n.py locales/messages.json linux/crossdevice.svg linux/install.py LICENSE "$stage/src/"
archive="cd-peer-linux-$arch.tar.gz"
tar --owner=0 --group=0 --numeric-owner -czf "$stage/$archive" -C "$stage/src" \
    cd-peer crossdevice.py cd_desktop.py cd_i18n.py messages.json crossdevice.svg install.py LICENSE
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
# Separate package name and paths from the historical X11 client.
version=$("$peer" --version | cut -d' ' -f2)
debarch=$(dpkg --print-architecture)
# A newer build host can introduce newer glibc symbols. Do not promise
# compatibility with an older system than the linked executable supports.
glibc=$(objdump -T "$peer" | sed -n 's/.*(GLIBC_\([0-9.]*\)).*/\1/p' | sort -Vu | tail -1)
test -n "$glibc"
if dpkg --compare-versions "$glibc" lt 2.36; then glibc=2.36; fi
deb="crossdevice-peer_${version}_${debarch}.deb"
root="$stage/debian"
base="$root/usr/lib/crossdevice"
mkdir -p "$root/DEBIAN" "$base" "$root/usr/bin" "$root/usr/share/applications"
install -m755 "$peer" "$base/cd-peer"
install -m644 linux/crossdevice.py linux/cd_desktop.py linux/cd_i18n.py locales/messages.json linux/crossdevice.svg "$base/"
install -Dm644 LICENSE "$root/usr/share/doc/crossdevice-peer/copyright"
ln -s ../lib/crossdevice/cd-peer "$root/usr/bin/cd-peer"
cat > "$root/usr/bin/crossdevice-peer" <<'EOF'
#!/bin/sh
exec /usr/bin/python3 -I -B /usr/lib/crossdevice/crossdevice.py "$@"
EOF
chmod 755 "$root/usr/bin/crossdevice-peer"
entry="$root/usr/share/applications/app.crossdevice.Peer.desktop"
cat > "$entry" <<'EOF'
[Desktop Entry]
Name=CrossDevice
Type=Application
Exec=/usr/bin/crossdevice-peer
Icon=/usr/lib/crossdevice/crossdevice.svg
Terminal=false
Categories=Network;FileTransfer;
EOF
desktop-file-validate "$entry"
cat > "$root/DEBIAN/control" <<EOF
Package: crossdevice-peer
Version: $version
Architecture: $debarch
Maintainer: CrossDevice contributors <zytor007@users.noreply.github.com>
Depends: libc6 (>= $glibc), libgcc-s1, python3 (>= 3.10), python3-gi, gir1.2-gtk-4.0 (>= 4.8), librsvg2-common
Description: CrossDevice GTK workspace and QUIC helper
EOF
dpkg-deb --root-owner-group -Zgzip --build "$root" "$stage/$deb"
dpkg-deb -x "$stage/$deb" "$stage/unpacked"
cmp "$stage/unpacked/usr/bin/cd-peer" "$peer"
test "$(dpkg-deb -f "$stage/$deb" Version)" = "$version"
/usr/bin/python3 -I "$stage/unpacked/usr/lib/crossdevice/crossdevice.py" --help >/dev/null
mv "$stage/$archive" "$stage/$deb" "$dest/"
(cd "$dest" && sha256sum "$archive" "$deb" > SHA256SUMS-linux.txt && sha256sum -c SHA256SUMS-linux.txt)
