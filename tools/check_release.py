"""Check workspace versions and the combined release directory before drafting."""

import argparse
import hashlib
from pathlib import Path
import plistlib
import re
import tarfile
import tomllib
import zipfile


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def digest(file):
    return hashlib.file_digest(file, "sha256").hexdigest()


def tar(path, expected):
    with tarfile.open(path, "r:gz") as package:
        require(sorted(package.getnames()) == sorted(expected), f"Wrong layout: {path}")
        for item in package:
            require(item.isfile() and item.size, f"Invalid entry: {item.name}")
        require(package.getmember("cd-peer").mode & 0o111, "cd-peer is not executable")
        return digest(package.extractfile("cd-peer"))


def windows(path, standalone=False):
    expected = ["cd-peer.exe"] if standalone else ["CrossDevice.exe", "cd-peer.exe"]
    with zipfile.ZipFile(path) as package:
        require(sorted(package.namelist()) == expected, f"Wrong layout: {path}")
        for item in expected:
            with package.open(item) as file:
                require(file.read(2) == b"MZ", f"Invalid PE header: {item}")
        require(package.testzip() is None, f"Damaged zip: {path}")
        return digest(package.open("cd-peer.exe"))


def macos(path, version):
    base = "CrossDevice.app/Contents/"
    expected = {
        base + file
        for file in (
            "MacOS/CrossDevice",
            "Helpers/cd-peer",
            "Resources/CrossDevice.icns",
            "Info.plist",
            "_CodeSignature/CodeResources",
        )
    }
    with zipfile.ZipFile(path) as package:
        names = []
        for entry in package.infolist():
            name = entry.filename
            require(
                not name.startswith("/") and ".." not in name.split("/"),
                f"Invalid path: {name}",
            )
            if not entry.is_dir() and not name.startswith("__MACOSX/"):
                names.append(name)
        require(sorted(names) == sorted(expected), f"Wrong layout: {path}")
        info = plistlib.loads(package.read(base + "Info.plist"))
        require(
            info["CFBundleShortVersionString"] == version, "Wrong packaged app version"
        )
        require(package.testzip() is None, f"Damaged zip: {path}")
        return digest(package.open(base + "Helpers/cd-peer"))


def check_dist(folder, version, linux_arch):
    mac = list(folder.glob("CrossDevice-macos-*.zip"))
    require(len(mac) == 1, "Expected one macOS app")
    arch = mac[0].stem.split("-")[-1]
    require(arch in ("x86_64", "arm64"), "Unexpected macOS architecture")
    linux = f"cd-peer-linux-{linux_arch}.tar.gz"
    cli = f"cd-peer-macos-{arch}.tar.gz"
    app = "CrossDevice-windows-x86_64.zip"
    peer = "cd-peer-windows-x86_64.zip"
    expected = {"linux": {linux}, "macos": {mac[0].name, cli}, "windows": {app, peer}}
    files = set()
    for system, archives in expected.items():
        name = f"SHA256SUMS-{system}.txt"
        files.add(name)
        lines = (folder / name).read_text(encoding="ascii").splitlines()
        require(len(lines) == len(archives), f"Wrong entry count in {name}")
        for line in lines:
            match = re.fullmatch(r"([0-9a-f]{64})  ([\w.-]+)", line)
            require(
                match and match[2] in archives and match[2] not in files,
                f"Invalid entry in {name}",
            )
            files.add(match[2])
            with (folder / match[2]).open("rb") as file:
                require(digest(file) == match[1], f"SHA-256 mismatch for {match[2]}")
    require(files == {p.name for p in folder.iterdir()}, "Unexpected release contents")
    tar(
        folder / linux,
        [
            "cd-peer",
            "crossdevice.py",
            "cd_desktop.py",
            "crossdevice.svg",
            "install.py",
            "LICENSE",
        ],
    )
    require(
        macos(mac[0], version) == tar(folder / cli, ["cd-peer"]), "Mac helpers differ"
    )
    require(
        windows(folder / app) == windows(folder / peer, True), "Windows helpers differ"
    )
    print("Verified 5 archives, 3 checksum manifests, layouts and bundled helpers")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag")
    parser.add_argument("--dist", type=Path)
    parser.add_argument("--linux-arch", choices=("x86_64", "aarch64"), default="x86_64")
    args = parser.parse_args()
    with open("Cargo.toml", "rb") as file:
        version = tomllib.load(file)["workspace"]["package"]["version"]
    with open("macos/Info.plist", "rb") as file:
        require(
            plistlib.load(file)["CFBundleShortVersionString"] == version,
            "macOS version differs from Cargo",
        )
    if args.tag is not None:
        require(args.tag == "v" + version, "Tag differs from Cargo")
    print("Workspace and macOS version", version)
    if args.dist:
        check_dist(args.dist, version, args.linux_arch)


if __name__ == "__main__":
    main()
