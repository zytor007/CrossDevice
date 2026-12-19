#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
arch=$(uname -m)
case "$arch" in
    arm64) triple=aarch64-apple-darwin ;;
    x86_64) triple=x86_64-apple-darwin ;;
    *) echo "Unsupported macOS architecture: $arch" >&2; exit 1 ;;
esac
if ! rustc -vV | grep -q "host: $triple" && command -v rustup >/dev/null && rustup run "stable-$triple" rustc -V >/dev/null 2>&1; then
    export RUSTUP_TOOLCHAIN="stable-$triple"
fi
export MACOSX_DEPLOYMENT_TARGET=13.0
destination="$PWD/target/macos"
app="$destination/CrossDevice.app"
mkdir -p "$destination"
cargo build --release --locked -p cd-sync --bin cd-peer --target "$triple" --target-dir "$PWD/target"
staging=$(mktemp -d "$destination/.build.XXXXXX")
trap 'rm -rf "$staging"' EXIT
bundle="$staging/CrossDevice.app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Helpers" "$bundle/Resources"
xcrun swiftc -swift-version 5 -O -target "$arch-apple-macos13.0" -parse-as-library macos/Sources/*.swift -o "$bundle/MacOS/CrossDevice"
cp "target/$triple/release/cd-peer" "$bundle/Helpers/cd-peer"
cp macos/Info.plist "$bundle/Info.plist"
cp macos/CrossDevice.icns locales/messages.json "$bundle/Resources/"
python3 - "$bundle" <<'PYTHON'
import json,sys,plistlib,pathlib
bundle=pathlib.Path(sys.argv[1])
table=json.loads((bundle/"Resources/messages.json").read_bytes())["install.network"]
for lang,tag in [("en-US","en"),("zh-CN","zh-Hans")]:
    dest=bundle/"Resources"/(tag+".lproj")
    dest.mkdir()
    (dest/"InfoPlist.strings").write_bytes(plistlib.dumps({"NSLocalNetworkUsageDescription":table[lang]}))
PYTHON
codesign --force --sign - --identifier app.crossdevice.peer "$bundle/Helpers/cd-peer"
codesign --force --sign - "$staging/CrossDevice.app"
ditto "$staging/CrossDevice.app" "$app"
codesign --verify --deep --strict "$app"
echo "$app"
