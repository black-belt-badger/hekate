"""Validate the structured agent and workflow configuration."""
from pathlib import Path
import os
import tomllib

import yaml

from workflow import check

root = Path.cwd()
assert os.access("tools/verify-release", os.X_OK)
for name, field in [(".codex/agents/reviewer.toml", "developer_instructions"),
                    (".gemini/commands/check.toml", "prompt")]:
    config = tomllib.loads(Path(name).read_text())
    assert config["description"] and config[field], name
for name, allowed in [(".claude/agents/reviewer.md", "Read, Grep, Glob, Bash"),
                      (".github/agents/reviewer.agent.md", ["read", "search", "execute"])]:
    config = yaml.safe_load(Path(name).read_text().split("---", 2)[1])
    assert config["name"] and config["description"] and config["tools"] == allowed, name
for name in ["stack.yaml", "stack.yaml.lock", "test/package.yaml", "examples/triage/package.yaml",
             *root.glob("packages/*/package.yaml")]:
    assert isinstance(yaml.safe_load(Path(name).read_text()), dict)
check(yaml.safe_load(Path(".github/workflows/linux.yml").read_text()))
print("PASS TOML, YAML and workflow pins")
