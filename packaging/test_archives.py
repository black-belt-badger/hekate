"""Check archive modes and the Bash entry point independently of checkout modes."""
from hashlib import sha256
from pathlib import Path
from stat import S_IMODE
from tempfile import TemporaryDirectory
from unittest.mock import patch
import os
import subprocess
import tarfile
import unittest

import archives


class ArchiveModes(unittest.TestCase):
    def test_triage_modes(self):
        work = Path(self.enterContext(TemporaryDirectory()))
        source = work / "source"
        prefix = archives.versioned("triage")
        (work / "pkg").mkdir()
        path = work / "pkg" / (prefix + ".tar.gz")
        entries = (archives.here / "inventory/triage.txt").read_text().splitlines()
        with tarfile.open(path, "w:gz") as archive:
            for entry in entries:
                target = source / entry
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes((archives.roots["triage"] / entry).read_bytes())
                target.chmod(0o755 if entry == "run.sh" else 0o644)
                member = archive.gettarinfo(str(target), f"{prefix}/{entry}")
                if entry == "run.sh":
                    member.mode = 0o644
                elif entry == "peer.py":
                    member.mode = 0o2011
                with target.open("rb") as stream:
                    archive.addfile(member, stream)
        digest = sha256(path.read_bytes()).hexdigest()
        (work / "archives.sha256").write_text(f"{digest}  {path.name}\n")
        tree = work / "triage"
        with patch.dict(archives.roots, triage=source):
            archives.unpack(work, "triage", tree)
        self.assertEqual(S_IMODE((tree / "run.sh").stat().st_mode), 0o600)
        self.assertEqual(S_IMODE((tree / "peer.py").stat().st_mode), 0o700)

        # Check Bash dispatch without building the executable in this control.
        cabal = work / "cabal"
        cabal.write_text(
            '#!/bin/bash\nset -eu\n'
            'case "$*" in\n'
            '  "build --offline -v0 exe:triage") test -f triage.cabal ;;\n'
            '  "list-bin -v0 exe:triage") printf "%s\\n" /bin/echo ;;\n'
            '  *) exit 2 ;;\n'
            'esac\n'
        )
        cabal.chmod(0o700)
        env = dict(os.environ, PATH=f"{work}:{os.environ['PATH']}")
        env.pop("MCP_DEMO_STORE", None)
        args = ["2025-11-25", "stdio", "queue.db", "show", "T-7"]
        outcome = subprocess.run(["bash", "run.sh", *args], cwd=tree, env=env,
                                 capture_output=True, text=True, check=True, timeout=15)
        self.assertEqual(outcome.stdout, " ".join(args) + "\n")


if __name__ == "__main__":
    unittest.main()
