#!/usr/bin/env python3
"""Validate the shipping catalog, safe interpolation and optional local artifacts."""

import argparse
import ast
from collections import Counter
import json
import os
from pathlib import Path
import re
import string
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "linux"))
import cd_i18n as ui  # noqa: E402


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def unique(pairs):
    require(len(dict(pairs)) == len(pairs), "Duplicate key")
    return dict(pairs)


def fields(value):
    slots = []
    for _, name, spec, conversion in string.Formatter().parse(value):
        if name is not None:
            require(name.isdigit() and not spec and not conversion, value)
            slots.append(int(name))
    require(set(slots) == set(range(len(set(slots)))), value)
    return Counter(slots), Counter(re.findall(r"%[.0-9]*[fd%]", value))


def catalog():
    data = json.loads(ui.RESOURCE.read_text(encoding="utf-8"), object_pairs_hook=unique)
    for key, pair in data.items():
        require(re.fullmatch(r"[a-z]+\.[a-z][a-z0-9_]*", key), key)
        require(set(pair) == {"zh-CN", "en-US"}, key)
        zh, en = pair["zh-CN"], pair["en-US"]
        require(
            re.search("[一-鿿]", zh) and en.strip() and not re.search("[一-鿿]", en),
            key,
        )
        require(zh.count("\n") == en.count("\n"), key)
        expanded = ui.pseudo(en)
        require(fields(zh) == fields(en) == fields(expanded), key)
        require(len(expanded) <= 2 * len(en) + 2, key)
        values = ["🦀 {1} 汉字\nRésumé %d"] * len(fields(en)[0])
        for tag in ui.CHOICES[1:]:
            shown = ui.translate(tag, key, *values)
            require(not values or values[0] in shown, key)
        require(ui.translate("xx", key, *values) == en.format(*values), key)

    # Cross-language call sites use literal keys, including XAML bindings.
    paths = []
    for parent, pattern in [
        ("macos/Sources", "*.swift"),
        ("windows/App", "*.cs"),
        ("windows/App", "*.xaml"),
        ("windows/Core", "*.cs"),
        ("linux", "*.py"),
        ("crates/cd-sync/src/bin", "**/*.rs"),
        ("crates/cd-sync/native", "*.m"),
    ]:
        paths += list((ROOT / parent).glob(pattern))
    keys = set()
    for p in paths:
        if p.name in {"SmokeTest.cs", "test_workspace.py"}:
            continue
        source = p.read_text(encoding="utf-8")
        for line in source.splitlines():
            if re.search("[一-鿿]", line):
                # Legacy Codable identifiers. Views use .label.
                require(
                    p.name == "Models.swift" and line.strip().startswith("case "),
                    f"{p}: inline copy",
                )
        keys.update(
            re.findall(
                r'(?:["]|DynamicResource )((?:ui|pad|history|queue|control|language|devices|cli|install|gtk|inbox)\.[a-z][a-z0-9_]*)(?=["}])',
                source,
            )
        )
        if p.suffix == ".py":
            for node in ast.walk(ast.parse(source)):
                if (
                    not isinstance(node, ast.Call)
                    or not isinstance(node.func, ast.Name)
                    or node.func.id != "tr"
                ):
                    continue
                arg = node.args[0]
                if isinstance(arg, ast.Starred):
                    require(ast.unparse(arg) == "*previous.source", "Dynamic key")
                    continue
                require(isinstance(arg, ast.Constant), f"Dynamic key in {p}")
                require(
                    len(node.args) - 1 == len(fields(data[arg.value]["en-US"])[0]),
                    arg.value,
                )
        if p.suffix in {".swift", ".cs"}:
            for call in re.findall(r"(?<!func )\b(?:L|I18n\.T)\(([^)\n]+)", source):
                require(call.startswith('"') or call == "key", f"Dynamic key in {p}")
    keys.difference_update({"language.txt", "gtk.json"})
    require(not keys - data.keys(), f"Unknown keys {keys - data.keys()}")
    print(
        f"PASS {len(data)} keys, {len(keys)} references, zh-CN, en-US, qps-ploc, fallback, fields, Unicode and newlines"
    )


def cli(exe):
    env = dict(os.environ)
    env.pop("CROSSDEVICE_LANG", None)

    def run(*args):
        return subprocess.run(
            [exe, *args],
            capture_output=True,
            text=True,
            encoding="utf-8",
            env=env,
            timeout=15,
        )

    with TemporaryDirectory() as temp:
        profile = Path(temp)
        identity = None
        for tag in ui.CHOICES[1:]:
            help_text = run("--lang", tag, "--help")
            require(
                help_text.returncode == 0
                and ui.translate(tag, "cli.help") in help_text.stdout,
                tag,
            )
            ui.save_choice(profile, tag)
            event = run("--events", temp, "隔离 🦀", "id")
            record = json.loads(event.stdout)
            require(record["event"] == "identity" and not event.stderr, tag)
            identity = identity or record
            require(identity == record, "Language changed identity")
            error = run(temp, "隔离 🦀", "invalid")
            require(
                error.returncode and ui.translate(tag, "cli.usage") in error.stderr, tag
            )
            (profile / "gtk.json").write_text("{}", encoding="utf-8")
            require(ui.read_choice(profile) == tag, "Profile regression")
            print(f"PASS {tag} help, error, identity and JSON")
        (profile / "language.txt").write_bytes(b"\xff")
        require(ui.read_choice(profile) == "system", "Invalid choice")


def check_ready_label(path):
    # The 1040 x 720 pt macOS first-run fixture has a low-contrast status.
    # Isolate its green channel so the check also catches a missing second line.
    from PIL import Image, ImageOps

    with Image.open(path) as screen, TemporaryDirectory() as tmp:
        w, h = screen.size
        sx, sy = w / 2080, h / 1440
        area = screen.crop((145 * sx, 1345 * sy, 371 * sx, 1433 * sy))
        green = ImageOps.autocontrast(area.convert("RGB").getchannel("G"))
        output = Path(tmp) / "label.png"
        mask = ImageOps.invert(green).resize((678, 264))
        mask.save(output, icc_profile=None)
        status = subprocess.run(
            ["tesseract", str(output), "stdout", "-l", "eng", "--psm", "6"],
            capture_output=True,
            check=True,
            text=True,
        ).stdout
        require("reeaady" in status.lower(), f"Truncated pseudo status at {path}")
        print("PASS mac qps-ploc · full device status")


def screenshots(folder):
    # OCR only disposable fixtures. Never print the recognition results.
    for tag in ui.CHOICES[1:]:
        for platform in ("gtk", "mac"):
            path = (
                folder
                / tag
                / ("gtk-first.png" if platform == "gtk" else "mac-first-light.png")
            )
            lang = "chi_sim+eng" if tag == "zh-CN" else "eng"
            ocr = subprocess.run(
                ["tesseract", str(path), "stdout", "-l", lang, "--psm", "11"],
                capture_output=True,
                check=True,
                text=True,
            ).stdout
            text = re.sub(r"\s+", "", ocr.lower())
            markers = {
                "zh-CN": ["配对", "设备", "工作台", "收件箱", "剪贴板"],
                "en-US": [
                    "devices",
                    "inbox",
                    "clipboard",
                    "workspace",
                    "sendfiles",
                    "history",
                ],
                "qps-ploc": [
                    "deeviicees",
                    "neeaarby",
                    "waaiit",
                    "paaiiriing",
                    "aaddreess",
                    "iinboox",
                    "cliipbooaard",
                    "woorkspaacee",
                    "seendfiilees",
                    "aactiiviity",
                    "deeviices",
                ],
            }
            hits = sum(word in text for word in markers[tag])
            require(hits >= 2, f"Check language at {path} ({hits} anchors)")
            print(f"PASS {platform} {tag} first screen · {hits} OCR anchors")
            if tag == "qps-ploc" and platform == "mac":
                check_ready_label(path)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--peer", type=Path)
    parser.add_argument("--screenshots", type=Path)
    args = parser.parse_args()
    catalog()
    if args.peer:
        cli(args.peer.resolve())
    if args.screenshots:
        screenshots(args.screenshots)
