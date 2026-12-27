"""Reproduce the documentation review failures in a disposable guide."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from doclinks import check_guides


class GuideNavigation(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.index = self.root / "docs/README.md"
        names = ["user/README.md", "developer/README.md", "developer/architecture/README.md", "agents.md"]
        for name in names:
            page = self.index.parent / name
            page.parent.mkdir(parents=True, exist_ok=True)
            page.write_text("# Guide\n")
        self.routes = "\n\n".join(f"[{name}]({name})" for name in names)
        self.index.write_text(self.routes)
        check_guides(self.root)

    def test_removed_routes(self):
        self.index.write_text("# Documentation\n")
        with self.assertRaises(AssertionError):
            check_guides(self.root)

    def test_broken_destinations(self):
        for markup in ['[API][ref]\n\n[ref]: missing.md', '![C4](missing.svg "Context")',
                       '[Triage](../triage/README.md)', '[Guide](agents.md#missing)']:
            with self.subTest(markup=markup):
                self.index.write_text(self.routes + "\n\n" + markup)
                with self.assertRaises(AssertionError):
                    check_guides(self.root)


if __name__ == "__main__":
    unittest.main()
