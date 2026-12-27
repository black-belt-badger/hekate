"""Validate the local destinations rendered from contributor Markdown."""
from html.parser import HTMLParser
from pathlib import Path
import re
from urllib.parse import unquote, urlsplit

import markdown


class Destinations(HTMLParser):
    def __init__(self):
        super().__init__()
        self.urls = []

    def handle_starttag(self, tag, attrs):
        key = {"a": "href", "img": "src"}.get(tag)
        if key and key in dict(attrs):
            self.urls.append(dict(attrs)[key])


def targets(root, path):
    reader = Destinations()
    reader.feed(markdown.markdown(path.read_text(), extensions=["fenced_code", "tables"]))
    found = set()
    for url in reader.urls:
        parts = urlsplit(url)
        if parts.scheme or parts.netloc:
            continue
        target = (path.parent / unquote(parts.path)).resolve() if parts.path else path
        assert target.is_relative_to(root) and target.exists(), (path, url)
        if parts.fragment:
            headings = re.findall(r"^#+ (.+)$", target.read_text(), re.M)
            assert unquote(parts.fragment) in [
                re.sub(r"[^\w -]", "", h.lower()).replace(" ", "-") for h in headings
            ], (path, url)
        found.add(target)
    return found


def check_guides(root):
    index = root / "docs/README.md"
    routes = targets(root, index)
    for name in ["user/README.md", "developer/README.md", "developer/architecture/README.md", "agents.md"]:
        assert index.parent / name in routes, (index, name)
    for directory in ["docs", ".agents"]:
        for path in (root / directory).rglob("*.md"):
            targets(root, path)


def check_archive(root):
    for path in sorted(root.rglob("*.md")):
        targets(root, path)


if __name__ == "__main__":
    import sys
    check_guides(Path(sys.argv[1]).resolve())
    for directory in sys.argv[1:]:
        check_archive(Path(directory).resolve())
