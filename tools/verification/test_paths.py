"""Reject in-tree destinations before creating anything. Test actual snapshot selection."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from paths import settings


def check(root, out):
    alias = root.parent / "into checkout"
    alias.symlink_to(root)
    never = root / "not created"
    base = dict(os.environ)
    base.pop("HEKATE_CACHE", None)
    base.pop("XDG_CACHE_HOME", None)
    base.update(HOME=str(root.parent / "home with spaces"), ZEROSHOT_TOOLS=str(root.parent / "tools"))
    expected = Path(base["HOME"]) / ".cache/hekate"
    assert settings(root, base, "")["HEKATE_CACHE"] == expected
    assert settings(root, base, root / ".." / "sibling")["out"] == root.parent / "sibling"
    command = ["/bin/bash", "tools/verify-release", "bootstrap"]
    for path in [never, alias / never.name]:
        for name in ("HEKATE_CACHE", "XDG_CACHE_HOME", "ZEROSHOT_TOOLS", "TMPDIR", "evidence"):
            destination = root.parent / "no evidence"
            env = base.copy()
            if name == "evidence":
                destination = path
            else:
                env[name] = str(path)
            run = subprocess.run([*command, destination], cwd=root, env=env, capture_output=True)
            assert run.returncode == 2 and b"outside the checkout" in run.stderr, run
            assert not never.exists() and not destination.exists()
            print("PASS rejected", name, path.parent.name)
    # Bootstrap is replaced only after the actual Git snapshot and status.
    stub = root.parent / "bash"
    stub.write_text("#!/bin/bash\n[[ $* == '-x tools/verification/bootstrap.sh' ]] || exit 99\n"
                    "test -f ordinary-source && test ! -e .hekate && test ! -e .zeroshot || exit 98\nexit 23\n")
    stub.chmod(0o700)
    base.update(PATH=f"{stub.parent}:{base['PATH']}", XDG_CACHE_HOME=str(root.parent / "cache with spaces"))
    assert settings(root, base, "")["HEKATE_CACHE"] == root.parent / "cache with spaces/hekate"
    for args in [["init", "-q"], ["add", "."], ["-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                 "-c", "commit.gpgsign=false", "commit", "-qm", "snapshot"]]:
        subprocess.run(["git", *args], cwd=root, check=True)
    (root / "ordinary-source").write_text("ordinary\n")
    # Rehearse checkouts which do not ignore either obsolete root.
    (root / ".gitignore").write_text("**/ignored-private\n")
    for directory in (".hekate", ".zeroshot"):
        legacy = root / directory
        legacy.mkdir()
        (legacy / "private-sentinel").write_text("private-body")
        (legacy / "ignored-private").write_text("private-body")
        (legacy / "env").write_text("exit 88 # private-body\n")
        (legacy / "plans").mkdir()
        (legacy / "plans/GH-1.md").write_text("private-plan")
    for nested in [False, True]:
        if nested:
            (root / ".zeroshot/plans/.gitignore").write_text("*\n")
        def state():
            return {file: (file.read_bytes(), file.stat().st_mtime_ns)
                    for d in (".zeroshot", ".hekate") for file in (root / d).rglob("*") if file.is_file()}
        before = state()
        evidence = out / f"upgrade-{int(nested)}"
        result = subprocess.run([*command, evidence], cwd=root, env=base, capture_output=True)
        assert result.returncode == 23 and before == state(), result
        assert "ordinary-source" in (evidence / "source.sha256").read_text()
        for file in evidence.iterdir():
            data = file.read_bytes()
            for word in (b"private-body", b"private-sentinel", b"GH-1.md", b"private-plan", b".zeroshot/", b".hekate/"):
                assert word not in data, file
        print("PASS unchanged obsolete state and active untracked source, nested ignore", nested)


with tempfile.TemporaryDirectory() as work:
    check(shutil.copytree(Path(sys.argv[1]), Path(work) / "tree"), Path(sys.argv[2]))
