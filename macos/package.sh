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
lipo "$app/Contents/MacOS/CrossDevice" -verify_arch "$arch"
lipo "$app/Contents/Helpers/cd-peer" -verify_arch "$arch"
ditto -c -k --sequesterRsrc --keepParent "$app" "$stage/$gui"
COPYFILE_DISABLE=1 tar -czf "$stage/$cli" -C "$app/Contents/Helpers" cd-peer
ditto -x -k "$stage/$gui" "$stage/restored"
tar -xzf "$stage/$cli" -C "$stage/restored"
codesign --verify --deep --strict "$stage/restored/CrossDevice.app"
cmp "$stage/restored/cd-peer" "$stage/restored/CrossDevice.app/Contents/Helpers/cd-peer"
dmg="CrossDevice-macos-$arch.dmg"
mkdir "$stage/image"
ditto "$app" "$stage/image/CrossDevice.app"
ln -s /Applications "$stage/image/Applications"
hdiutil create -quiet -format UDZO -volname CrossDevice -srcfolder "$stage/image" "$stage/$dmg"
hdiutil verify -quiet "$stage/$dmg"
mount="$stage/mounted"
mkdir "$mount"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$mount" "$stage/$dmg"
trap 'hdiutil detach -quiet "$mount" && rm -rf "$stage"' EXIT
codesign --verify --deep --strict "$mount/CrossDevice.app"
cmp "$mount/CrossDevice.app/Contents/Helpers/cd-peer" "$stage/restored/cd-peer"
hdiutil detach -quiet "$mount"
trap 'rm -rf "$stage"' EXIT
mv "$stage/$gui" "$stage/$cli" "$stage/$dmg" "$dest/"
(cd "$dest" && shasum -a 256 "$gui" "$cli" "$dmg" > SHA256SUMS-macos.txt && shasum -a 256 -c SHA256SUMS-macos.txt)
