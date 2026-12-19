"""Application-owned text only. Operational data is never a lookup key."""

import json
import locale
import os
from pathlib import Path
import re
from tempfile import NamedTemporaryFile

CHOICES = ("system", "zh-CN", "en-US", "qps-ploc")
HERE = Path(__file__).resolve().parent
RESOURCE = HERE / "messages.json"
if not RESOURCE.is_file():
    RESOURCE = HERE.parent / "locales" / "messages.json"
MESSAGES = json.loads(RESOURCE.read_text(encoding="utf-8"))


def resolve(choice):
    if choice in CHOICES[1:]:
        return choice
    tag = (
        os.environ.get("LC_ALL")
        or os.environ.get("LC_MESSAGES")
        or locale.getlocale()[0]
        or ""
    )
    return "zh-CN" if tag.lower().replace("_", "-").split("-")[0] == "zh" else "en-US"


def read_choice(profile):
    try:
        with (profile / "language.txt").open(encoding="ascii") as f:
            choice = f.read(32).strip()
        if choice in CHOICES:
            return choice
    except (OSError, UnicodeError):
        pass
    return "system"


def save_choice(profile, choice):
    if choice not in CHOICES:
        raise ValueError
    profile.mkdir(mode=0o700, parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=profile, delete=False) as temp:
        path = Path(temp.name)
        try:
            temp.write((choice + "\n").encode("ascii"))
            temp.close()
            path.replace(profile / "language.txt")
        finally:
            path.unlink(missing_ok=True)


def pseudo(template):
    core = template.strip()
    if not core:
        return template
    expanded = re.sub("[aeiou]", lambda m: m[0] * 2, core)
    return template.replace(core, "⟦" + expanded + "⟧")


class Caption(str):
    """Keep the resource identity on static controls for live language changes."""


def translate(language, key, *values):
    entry = MESSAGES.get(key, {})
    template = entry.get(language) or entry.get("en-US") or key
    if language == "qps-ploc":
        template = pseudo(template)
    result = Caption(template.format(*values))
    result.source = (key, *values)
    return result


language = resolve(os.environ.get("CROSSDEVICE_LANG"))


def select(choice):
    global language
    language = resolve(choice)


def tr(key, *values):
    return translate(language, key, *values)
