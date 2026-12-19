"""Check workspace versions and the combined release directory before drafting."""

import argparse
import hashlib
import io
import xml.etree.ElementTree as ET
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


def tar(path, expected, linux_arch=None):
    with tarfile.open(path, "r:gz") as package:
        require(sorted(package.getnames()) == sorted(expected), f"Wrong layout: {path}")
        for item in package:
            require(item.isfile() and item.size, f"Invalid entry: {item.name}")
        require(package.getmember("cd-peer").mode & 0o111, "cd-peer is not executable")
        if linux_arch:
            header = package.extractfile("cd-peer").read(20)
            machine = {"x86_64": 62, "aarch64": 183}[linux_arch]
            require(
                header[:6] == b"\x7fELF\x02\x01"
                and int.from_bytes(header[18:20], "little") == machine,
                f"Unexpected Linux CLI architecture: {path}",
            )
        return digest(package.extractfile("cd-peer"))


def windows(path, standalone=False):
    expected = ["cd-peer.exe"] if standalone else ["CrossDevice.exe", "cd-peer.exe"]
    with zipfile.ZipFile(path) as package:
        require(sorted(package.namelist()) == expected, f"Wrong layout: {path}")
        for item in expected:
            with package.open(item) as file:
                header = file.read(64)
                require(header[:2] == b"MZ", f"Invalid PE header: {item}")
                file.seek(int.from_bytes(header[60:64], "little"))
                require(file.read(6) == b"PE\0\0\x64\x86", f"Expected PE x64: {item}")
        require(package.testzip() is None, f"Damaged zip: {path}")
        return digest(package.open("cd-peer.exe"))


def macos(path, version, arch):
    base = "CrossDevice.app/Contents/"
    expected = {
        base + file
        for file in (
            "MacOS/CrossDevice",
            "Helpers/cd-peer",
            "Resources/CrossDevice.icns",
            "Resources/messages.json",
            "Resources/en.lproj/InfoPlist.strings",
            "Resources/zh-Hans.lproj/InfoPlist.strings",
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
        cpu = {"arm64": 0x0100000C, "x86_64": 0x01000007}[arch]
        for executable in ("MacOS/CrossDevice", "Helpers/cd-peer"):
            with package.open(base + executable) as file:
                require(
                    file.read(4) == b"\xcf\xfa\xed\xfe"
                    and int.from_bytes(file.read(4), "little") == cpu,
                    f"Unexpected macOS architecture: {executable}",
                )
        info = plistlib.loads(package.read(base + "Info.plist"))
        require(
            info["CFBundleShortVersionString"] == version, "Wrong packaged app version"
        )
        require(package.testzip() is None, f"Damaged zip: {path}")
        return digest(package.open(base + "Helpers/cd-peer"))


def check_deb(path, version, arch, portable):
    # dpkg-deb -Zgzip produces three ar members. Inspect without installing.
    with path.open("rb") as file:
        require(file.read(8) == b"!<arch>\n", "Invalid Debian archive")
        for name in ("debian-binary", "control.tar.gz", "data.tar.gz"):
            hdr = file.read(60)
            require(
                hdr[:16].strip().rstrip(b"/") == name.encode() and hdr[-2:] == b"`\n",
                "Unexpected Debian member",
            )
            size = int(hdr[48:58])
            data = file.read(size)
            require(len(data) == size, "Truncated Debian archive")
            if size % 2:
                file.read(1)
            if name == "debian-binary":
                require(data == b"2.0\n", "Wrong deb format")
                continue
            with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as package:
                if name == "control.tar.gz":
                    control = (
                        package.extractfile("./control").read().decode().splitlines()
                    )
                    for field in [
                        "Package: crossdevice-peer",
                        f"Version: {version}",
                        f"Architecture: {arch}",
                    ]:
                        require(field in control, "Wrong Debian metadata")
                else:
                    base = "./usr/lib/crossdevice/"
                    expected = {
                        base + x
                        for x in (
                            "cd-peer",
                            "crossdevice.py",
                            "cd_desktop.py",
                            "cd_i18n.py",
                            "messages.json",
                            "crossdevice.svg",
                        )
                    }
                    expected.update(
                        {
                            "./usr/bin/cd-peer",
                            "./usr/bin/crossdevice-peer",
                            "./usr/share/doc/crossdevice-peer/copyright",
                            "./usr/share/applications/app.crossdevice.Peer.desktop",
                        }
                    )
                    require(
                        sorted(m.name for m in package if not m.isdir())
                        == sorted(expected),
                        "Wrong Debian contents",
                    )
                    link = package.getmember("./usr/bin/cd-peer")
                    require(
                        link.issym() and link.linkname == "../lib/crossdevice/cd-peer",
                        "Invalid CLI link",
                    )
                    with tarfile.open(portable, "r:gz") as other:
                        for member in [
                            "cd-peer",
                            "crossdevice.py",
                            "cd_desktop.py",
                            "cd_i18n.py",
                            "messages.json",
                            "crossdevice.svg",
                        ]:
                            require(
                                package.getmember(base + member).isfile()
                                and digest(package.extractfile(base + member))
                                == digest(other.extractfile(member)),
                                "Debian and portable files differ",
                            )
        require(not file.read(1), "Unexpected Debian member")


def check_dist(folder, version, linux_arch, expected_mac=None):
    mac = list(folder.glob("CrossDevice-macos-*.zip"))
    require(len(mac) == 1, "Expected one macOS app")
    arch = mac[0].stem.split("-")[-1]
    require(arch in ("x86_64", "arm64"), "Unexpected macOS architecture")
    if expected_mac:
        require(arch == expected_mac, f"Expected macOS {expected_mac}, found {arch}")
    linux = f"cd-peer-linux-{linux_arch}.tar.gz"
    cli = f"cd-peer-macos-{arch}.tar.gz"
    app = "CrossDevice-windows-x86_64.zip"
    peer = "cd-peer-windows-x86_64.zip"
    debarch = {"x86_64": "amd64", "aarch64": "arm64"}[linux_arch]
    deb = f"crossdevice-peer_{version}_{debarch}.deb"
    dmg = f"CrossDevice-macos-{arch}.dmg"
    expected = {
        "linux": {linux, deb},
        "macos": {mac[0].name, cli, dmg},
        "windows": {app, peer},
    }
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
    check_deb(folder / deb, version, debarch, folder / linux)
    with (folder / dmg).open("rb") as disk:
        disk.seek(-512, 2)
        require(disk.read(4) == b"koly", "Missing UDIF image trailer")
    tar(
        folder / linux,
        [
            "cd-peer",
            "crossdevice.py",
            "cd_desktop.py",
            "cd_i18n.py",
            "messages.json",
            "crossdevice.svg",
            "install.py",
            "LICENSE",
        ],
        linux_arch,
    )
    require(
        macos(mac[0], version, arch) == tar(folder / cli, ["cd-peer"]),
        "Mac helpers differ",
    )
    require(
        windows(folder / app) == windows(folder / peer, True), "Windows helpers differ"
    )
    print("Verified 7 archives, 3 checksum manifests, layouts and bundled helpers")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tag")
    parser.add_argument("--dist", type=Path)
    parser.add_argument("--macos-arch", choices=("arm64", "x86_64"))
    parser.add_argument("--linux-arch", choices=("x86_64", "aarch64"), default="x86_64")
    args = parser.parse_args()
    with open("Cargo.toml", "rb") as file:
        version = tomllib.load(file)["workspace"]["package"]["version"]
    with open("macos/Info.plist", "rb") as file:
        require(
            plistlib.load(file)["CFBundleShortVersionString"] == version,
            "macOS version differs from Cargo",
        )
    require(
        ET.parse("windows/Directory.Build.props").findtext(".//Version") == version,
        "Windows version differs from Cargo",
    )
    if args.tag is not None:
        require(args.tag == "v" + version, "Tag differs from Cargo")
    print("Workspace, Windows and macOS version", version)
    if args.dist:
        check_dist(args.dist, version, args.linux_arch, args.macos_arch)


if __name__ == "__main__":
    main()
