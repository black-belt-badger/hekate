"""Validate the local instructions. Live client loading is a separate review."""
from pathlib import Path
import os
import re
import tomllib
import yaml

root = Path.cwd()
clients = [
    "AGENTS.md", ".codex/agents/reviewer.toml",
    "CLAUDE.md", ".claude/agents/reviewer.md",
    "GEMINI.md", ".gemini/commands/check.toml",
    ".github/copilot-instructions.md", ".github/agents/reviewer.agent.md",
]
commands = {"bootstrap", "test", "package", "verify"}
assert os.access("scripts/hekate", os.X_OK)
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
    for target in ["AGREEMENT.md", "CONTRIBUTING.md", "REVIEWER.md"]:
        assert target in text and Path(target).is_file(), (name, target)
    assert set(re.findall(r"\./scripts/hekate ([\w-]+)", text)) == commands, name
    assert not re.search(r"/(?:home|Users|media|var/tmp)/|gh[pousr]_|github_pat_|PVT_|"
                         r"projects/\d+|permissionMode|bypassPermissions", text), name
    print("PASS local entry", name)

for index in ["docs/README.md", "docs/user/README.md", "docs/developer/README.md",
              "docs/developer/architecture/README.md", "docs/agents.md",
              ".agents/README.md", ".agents/HARNESS.md"]:
    assert Path(index).is_file(), index

for path in [*root.glob("*.md"), *root.glob("triage/*.md"),
             *root.glob("docs/**/*.md"), *root.glob(".agents/**/*.md"),
             *(root / name for name in clients if name.startswith(".") and name.endswith(".md"))]:
    for link in re.findall(r"\]\(([^()\s]+)\)", path.read_text()):
        if link.startswith(("https://", "http://")):
            continue
        file, _, anchor = link.partition("#")
        target = (path.parent / file).resolve() if file else path
        assert target.is_relative_to(root) and target.exists(), (path, link)
        if anchor:
            headings = re.findall(r"^#+ (.+)$", target.read_text(), re.M)
            assert anchor in [re.sub(r"[^\w -]", "", h.lower()).replace(" ", "-")
                              for h in headings], (path, link)
for name in ["package.yaml", "triage/package.yaml", "stack.yaml", "stack.yaml.lock"]:
    assert isinstance(yaml.safe_load(Path(name).read_text()), dict)
workflow = yaml.safe_load(Path(".github/workflows/linux.yml").read_text())
assert workflow["permissions"] == {"contents": "read"}
job = workflow["jobs"]["check"]
assert set(job["strategy"]["matrix"]["command"]) == {"test", "verify"}
for step in job["steps"]:
    if "uses" in step:
        assert re.fullmatch(r"actions/(checkout|upload-artifact)@[a-f0-9]{40}", step["uses"])
print("PASS documentation links, TOML, YAML and workflow pins")
