#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
helper="$PWD/target/macos/CrossDevice.app/Contents/Helpers/cd-peer"
macos/build.sh
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cp locales/messages.json "$temp/"
xcrun swiftc -swift-version 5 -parse-as-library macos/Sources/Localization.swift macos/Sources/PeerProcess.swift macos/Sources/Models.swift macos/Sources/Nearby.swift \
    macos/Sources/Workspace.swift macos/Sources/Design.swift macos/Sources/Clipboard.swift macos/Tests/WorkspaceCheck.swift -o "$temp/workspace-check"
CROSSDEVICE_LANG=zh-CN "$temp/workspace-check" "$helper" "$@"
