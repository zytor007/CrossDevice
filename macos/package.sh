#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
app=target/macos/CrossDevice.app
dest=${1:-target/dist}
arch=$(uname -m)
gui="CrossDevice-macos-$arch.zip"
cli="cd-peer-macos-$arch.tar.gz"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "$dest"
codesign --verify --deep --strict "$app"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$gui"
COPYFILE_DISABLE=1 tar -czf "$stage/$cli" -C "$app/Contents/Helpers" cd-peer
ditto -x -k "$stage/$gui" "$stage/restored"
tar -xzf "$stage/$cli" -C "$stage/restored"
codesign --verify --deep --strict "$stage/restored/CrossDevice.app"
cmp "$stage/restored/cd-peer" "$stage/restored/CrossDevice.app/Contents/Helpers/cd-peer"
mv "$stage/$gui" "$stage/$cli" "$dest/"
(cd "$dest" && shasum -a 256 "$gui" "$cli" > SHA256SUMS-macos.txt && shasum -a 256 -c SHA256SUMS-macos.txt)
