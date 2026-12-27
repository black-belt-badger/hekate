"""Reproduce the documentation review failures in a disposable guide."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from doclinks import check_archive, check_guides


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

    def test_fenced_bash_comment_is_not_a_heading(self):
        page = self.index.parent / "agents.md"
        self.index.write_text(self.routes + "\n\n[Details](agents.md#details)")
        example = "```bash\n# Details\necho ok\n```\n"
        page.write_text(example)
        with self.assertRaises(AssertionError):
            check_guides(self.root)
        page.write_text(example + "\n**Details**\n-------\n")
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


class StandaloneArchive(unittest.TestCase):
    def test_links_between_packages_require_remote_destinations(self):
        with TemporaryDirectory() as temp:
            library = Path(temp, "hekate").resolve()
            consumer = Path(temp, "triage").resolve()
            library.mkdir()
            consumer.mkdir()
            for package in (library, consumer):
                (package / "README.md").write_text("# Guide")
                (package / "TESTING.md").write_text("[Guide](README.md#guide)")
                check_archive(package)
            for package, target in [(library, "triage/README.md"), (consumer, "../hekate/README.md")]:
                with self.subTest(package=package.name):
                    (package / "TESTING.md").write_text(f"[Guide]({target})")
                    with self.assertRaises(AssertionError):
                        check_archive(package)


if __name__ == "__main__":
    unittest.main()
