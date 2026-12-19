"""Check local Markdown/HTML links and heading fragments in the project guides."""

import html
from pathlib import Path
import re
from urllib.parse import unquote, urlsplit


def check():
    errors = []
    count = 0
    for file in [
        *Path(".").glob("*.md"),
        *Path("docs").glob("*.md"),
        *Path(".github").glob("*.md"),
    ]:
        body = file.read_text(encoding="utf-8")
        for ref in re.findall(r'(?:\]\(|(?:src|srcset|href)=")([^"\s)]+)', body):
            url = urlsplit(html.unescape(ref))
            if url.scheme or url.netloc:
                continue
            target = file.parent / unquote(url.path) if url.path else file
            count += 1
            if not target.exists():
                errors.append(f"{file}: missing {ref}")
            elif url.fragment and target.suffix == ".md":
                headings = re.findall(
                    r"^#+ (.+)$", target.read_text(encoding="utf-8"), re.M
                )
                slugs = [
                    re.sub(r"[^\w\- ]", "", h.lower()).replace(" ", "-")
                    for h in headings
                ]
                if unquote(url.fragment) not in slugs:
                    errors.append(f"{file}: missing heading {ref}")
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"Checked {count} local documentation links")


if __name__ == "__main__":
    check()
