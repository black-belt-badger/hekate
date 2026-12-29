"""Validate the local destinations rendered from contributor Markdown."""
from html.parser import HTMLParser
from pathlib import Path
import re
from urllib.parse import unquote, urlsplit

import markdown


HEADING_TAGS = {"h1", "h2", "h3", "h4", "h5", "h6"}


class Destinations(HTMLParser):
    def __init__(self):
        super().__init__()
        self.urls = []
        self.heading_ids = set()
        self.heading_text = None

    def handle_starttag(self, tag, attrs):
        if tag in HEADING_TAGS:
            self.heading_text = []
        key = {"a": "href", "img": "src"}.get(tag)
        if key and key in dict(attrs):
            self.urls.append(dict(attrs)[key])

    def handle_data(self, data):
        if self.heading_text is not None:
            self.heading_text.append(data)

    def handle_endtag(self, tag):
        if self.heading_text is None or tag not in HEADING_TAGS:
            return
        text = "".join(self.heading_text).lower()
        base = re.sub(r"[^\w -]", "", text).replace(" ", "-")
        anchor = base
        suffix = 0
        while anchor in self.heading_ids:
            suffix += 1
            anchor = f"{base}-{suffix}"
        self.heading_ids.add(anchor)
        self.heading_text = None


def rendered_page(path):
    reader = Destinations()
    reader.feed(markdown.markdown(path.read_text(), extensions=["fenced_code", "tables"]))
    reader.close()
    return reader


def targets(root, path):
    reader = rendered_page(path)
    found = set()
    for url in reader.urls:
        parts = urlsplit(url)
        if parts.scheme or parts.netloc:
            continue
        target = (path.parent / unquote(parts.path)).resolve() if parts.path else path
        assert target.is_relative_to(root) and target.exists(), (path, url)
        if parts.fragment:
            page = reader if target == path else rendered_page(target)
            assert unquote(parts.fragment) in page.heading_ids, (path, url)
        found.add(target)
    return found


def check_guides(root):
    root = root.resolve()
    index = root / "docs/README.md"
    routes = targets(root, index)
    for name in ["user/README.md", "developer/README.md", "developer/architecture/README.md", "agents.md"]:
        assert index.parent / name in routes, (index, name)
    for directory in ["docs", ".agents"]:
        for path in (root / directory).rglob("*.md"):
            targets(root, path)


def check_archive(root):
    root = root.resolve()
    for path in sorted(root.rglob("*.md")):
        targets(root, path)


if __name__ == "__main__":
    import sys
    for directory in sys.argv[1:]:
        check_archive(Path(directory).resolve())
