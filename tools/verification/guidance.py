"""Validate the local instructions. Live client loading is a separate review."""
from pathlib import Path
import os
import re
import tomllib
import yaml
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "packaging"))
from workflow import check
from doclinks import check_guides, targets

root = Path.cwd()
clients = [
    "AGENTS.md", ".codex/agents/reviewer.toml",
    "CLAUDE.md", ".claude/agents/reviewer.md",
    "GEMINI.md", ".gemini/commands/check.toml",
    ".github/copilot-instructions.md", ".github/agents/reviewer.agent.md",
]
commands = {"bootstrap", "test", "package", "verify"}
assert os.access("tools/verify-release", os.X_OK)
for name in clients:
    text = Path(name).read_text()
    if name in {"AGENTS.md", "CLAUDE.md", "GEMINI.md", ".github/copilot-instructions.md"}:
        assert "docs/agents.md" in text, name
    if name.endswith(".toml"):
        config = tomllib.loads(text)
        assert config["description"]
        assert config["prompt" if "gemini" in name else "developer_instructions"]
    elif "/agents/" in name:
        config = yaml.safe_load(text.split("---", 2)[1])
        assert config["name"] and config["description"]
        allowed = "Read, Grep, Glob, Bash" if "claude" in name else ["read", "search", "execute"]
        assert config["tools"] == allowed
    for target in [".agents/HARNESS.md", "CONTRIBUTING.md", ".agents/agents/reviewer.md"]:
        assert target in text and Path(target).is_file(), (name, target)
    assert set(re.findall(r"\./tools/verify-release ([\w-]+)", text)) == commands, name
    assert not re.search(r"/(?:home|Users|media|var/tmp)/|gh[pousr]_|github_pat_|PVT_|"
                         r"projects/\d+|permissionMode|bypassPermissions", text), name
    print("PASS local entry", name)

for index in ["docs/README.md", "docs/user/README.md", "docs/developer/README.md",
              "docs/developer/architecture/README.md", "docs/agents.md",
              ".agents/README.md", ".agents/HARNESS.md"]:
    assert Path(index).is_file(), index

check_guides(root)
pages = [*root.glob("*.md"), *root.glob("examples/**/*.md"), *root.glob("packages/*/README.md"),
         *root.glob("docs/**/*.md"), *root.glob(".agents/**/*.md"),
         *(root / name for name in clients if name.startswith(".") and name.endswith(".md"))]
for page in pages:
    targets(root, page)
    text = page.read_text().split("## Migrating imports")[0]
    assert not re.search(r"\./scripts/|source .*\.hekate/env|\bHekate\.Host\b|\bHost\.\w+|\bimport (?:qualified )?Hekate(?:\s|$)"
                         r"|hekate-0\.1\.0\.0|[`]hekate[`]|\bblob/[0-9a-f]+/(triage|checks|src)/", text), page
for path in [*root.glob("packages/*/examples/*.hs"), *root.glob("examples/triage/app/*.hs")]:
    for module in re.findall(r"^import (?:qualified )?(Hekate[\w.]*)", path.read_text(), re.M):
        assert module in {"Hekate.Shape", "Hekate.Shared", "Hekate.Client", "Hekate.Server"}, (path, module)
for name in ["stack.yaml", "stack.yaml.lock", "test/package.yaml", "examples/triage/package.yaml",
             *root.glob("packages/*/package.yaml")]:
    assert isinstance(yaml.safe_load(Path(name).read_text()), dict)
check(yaml.safe_load(Path(".github/workflows/linux.yml").read_text()))
print("PASS documentation links, TOML, YAML and workflow pins")
