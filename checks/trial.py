"""Keep the compiler and actual diagnostics separate for every mutant."""
import itertools
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

failures = itertools.count(1)
deadline = Path(__file__).resolve().parents[1] / "scripts/deadline.py"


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
        if not proof.exists() or result.returncode not in (0, 1):
            raise RuntimeError(f"{command} exit {result.returncode}\n{result.stdout}\n{result.stderr}")
        if result.returncode and "HEKATE_WITNESSES" in os.environ:
            log = Path(os.environ["HEKATE_WITNESSES"]) / f"{next(failures):02}.log"
            log.write_text(proof.read_text() + shlex.join(command) + "\n" +
                           result.stdout + (result.stderr or ""))
        return result
