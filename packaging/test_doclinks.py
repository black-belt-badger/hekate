"""Check guide navigation, published examples and standalone archive links."""
from pathlib import Path
import os
import re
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


class PublishedExamples(unittest.TestCase):
    root = Path(__file__).resolve().parents[1]

    def test_discovery_matches_red(self):
        guide = (self.root / "docs/user/discovery.md").read_text()
        red = (self.root / "packages/hekate-server/examples/Red.hs").read_text()
        for package in ("hekate-shared", "hekate-client", "hekate-server"):
            self.assertIn(f"`{package}`", guide)
        alias = re.search(r"^import qualified Hekate\.Server as (\w+)$", red, re.M)
        self.assertIsNotNone(alias)
        for name in ("publish", "Return", "serve"):
            operation = f"{alias[1]}.{name}"
            self.assertIn(operation, red)
            self.assertRegex(guide, rf"`{re.escape(operation)}\b")

    def test_migration_examples_use_the_listed_names(self):
        page = self.root / "docs/user/api.md"
        table = page.read_text().split("## Migrating imports", 1)[1]
        rows = [line for line in table.splitlines() if line.startswith("| `Hekate.")]
        self.assertTrue(any("Hekate.Shared.Response" in row for row in rows))
        for row in rows:
            with self.subTest(row=row):
                _, _, _, uses, examples, _ = row.split("|")
                paths = re.findall(r"\]\(([^)]+\.hs)\)", examples)
                self.assertTrue(paths)
                source = "\n".join((page.parent / path).read_text() for path in paths)
                names = re.findall(r"`Hekate\.\w+\.(\w+)", uses)
                self.assertTrue(names)
                for name in names:
                    self.assertRegex(source, rf"\b{name}\b")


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
    if packaged := os.environ.get("HEKATE_PACKAGED_ROOT"):
        for package in ("hekate-shared", "hekate-client", "hekate-server", "triage"):
            tree = Path(packaged) / ("check-" + package)
            assert (tree / "README.md").is_file(), tree
            check_archive(tree)
    unittest.main()
