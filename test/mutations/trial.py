"""Keep the compiler and actual diagnostics separate for every mutant."""
import hashlib
import itertools
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

failures = itertools.count(1)
root = Path(__file__).resolve().parents[2]
deadline = root / "tools/verification/deadline.py"
client = "packages/hekate-client/src/Hekate/"
server = "packages/hekate-server/src/Hekate/"
shared = "packages/hekate-shared/src/Hekate/"
sources = {
    "Hekate": client + "Client.hs",
    "Client": client + "Client/Engine.hs",
    "Attempt": client + "Client/Attempt.hs",
    "ClientRuntime": client + "Client/Runtime.hs",
    "ClientStdio": client + "Client/Stdio.hs",
    "Server": server + "Server/Engine.hs",
    "ServerRuntime": server + "Server/Runtime.hs",
    "ServerStdio": server + "Server/Stdio.hs",
    "Output": shared + "Output.hs",
    "Wire": shared + "Wire.hs",
    "QuoteTerms": "test/integration/source/fixtures/QuoteTerms.hs",
}


def target(path, module, old=None):
    if module == "Stdio":
        module, = [key for key in ("ClientStdio", "ServerStdio")
                   if old in (path / sources[key]).read_text()]
    return path / sources[module.removeprefix("Hekate/")]


def changes(cwd):
    def digest(path):
        return hashlib.sha256(path.read_bytes()).hexdigest()

    edits = {}
    for name in sources.values():
        if (cwd / name).is_file():
            before, after = digest(root / name), digest(cwd / name)
            if before != after:
                edits[name] = [before, after]
    return edits


def timed(command, *, timeout, **options):
    result = subprocess.run([sys.executable, deadline, str(timeout), *command], **options)
    if result.returncode == 124:
        # Preserve partial output in the family log even for captured trials.
        if result.stdout:
            print(result.stdout, file=sys.stderr)
        if result.stderr:
            print(result.stderr, file=sys.stderr)
        raise subprocess.TimeoutExpired(command, timeout, result.stdout, result.stderr)
    return result


def run(command, *, cwd, **options):
    with tempfile.TemporaryDirectory() as work:
        proof = Path(work) / "compiled"
        if command[0] == "bash":
            env = dict(os.environ, HEKATE_COMPILED=str(proof))
        else:
            # The table oracle has its own tiny executable.
            timed(command, cwd=cwd, timeout=options["timeout"]).check_returncode()
            proof.write_text(shlex.join(command) + "\n")
            command = ["./table"]
            env = os.environ
        result = timed(command, cwd=cwd, env=env, **options)
        if not proof.is_file() or not proof.stat().st_size or result.returncode not in (0, 1):
            raise RuntimeError(f"{command} exit {result.returncode}\n{result.stdout}\n{result.stderr}")
        if "HEKATE_WITNESSES" in os.environ:
            directory = Path(os.environ["HEKATE_WITNESSES"])
            with (directory / "executions.jsonl").open("a") as stream:
                print(json.dumps(dict(command=command, compile=proof.read_text().splitlines(),
                                      exit=result.returncode, edits=changes(cwd),
                                      stdout=result.stdout, stderr=result.stderr)), file=stream)
        if result.returncode and "HEKATE_WITNESSES" in os.environ:
            log = Path(os.environ["HEKATE_WITNESSES"]) / f"{next(failures):02}.log"
            log.write_text(proof.read_text() + shlex.join(command) + "\n" +
                           result.stdout + (result.stderr or ""))
        return result
