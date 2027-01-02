"""Exercise the failure paths of the installed runner and timed trials."""
from contextlib import contextmanager
import fcntl
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "test/mutations"))
import trial


def fixture(name, body):
    path = root / name
    path.write_text("#!/usr/bin/env bash\nset -euo pipefail\n" + body)
    path.chmod(0o755)


def check_cleanup(name, started):
    # A leaked writer can keep captured pipes open until sleep exits naturally.
    assert time.monotonic() - started < 15, f"late cleanup of {name}"
    pids = (out / name).read_text().split()
    assert len(pids) == 2 and all(pid.isdecimal() for pid in pids), pids
    for pid in pids:
        assert not Path("/proc", pid).exists(), f"unreaped process {pid}"
    assert not list(scratch.iterdir()), list(scratch.iterdir())
    print("PASS reaped", name, *pids, "and removed temporary files")


@contextmanager
def console(full):
    read, write = os.pipe()
    with os.fdopen(read, "rb") as reader, os.fdopen(write, "wb", buffering=0) as writer:
        if full:
            capacity = fcntl.fcntl(writer, fcntl.F_GETPIPE_SZ)
            assert writer.write(b"x" * capacity) == capacity
        yield reader, writer


def check_console(name, command, sig, *, group=False, full=False, evidence=None):
    marker = out / f"{name}.pids"
    started = time.monotonic()
    env = dict(os.environ, PATH=f"{stage_bin}:{os.environ['ORIGINAL_PATH']}", MARKER=str(marker),
               LOUD=str(int(full and evidence is not None)))
    with console(full) as (reader, writer), subprocess.Popen(
            command, env=env, stdout=writer, stderr=subprocess.STDOUT, start_new_session=True) as process:
        try:
            while not marker.exists() or not marker.read_text().strip():
                assert process.poll() is None and time.monotonic() - started < 10, command
                time.sleep(0.02)
            children = Path(f"/proc/{process.pid}/task/{process.pid}/children").read_text().split()
            if not full:
                reader.close()
            if group:
                os.killpg(process.pid, sig)
            elif sig:
                process.send_signal(sig)
            expected = 128 + sig if sig else 124
            assert process.wait(timeout=8) == expected, process.returncode
            check_cleanup(marker.name, started)
            for pid in children:
                assert not Path("/proc", pid).exists(), f"unreaped child {pid}"
            # Keep the full pipe open and unread through all evidence checks.
            if evidence:
                assert (evidence / "snapshot.log").stat().st_size
                log = (evidence / "bootstrap.log").read_text()
                assert "bash -x tools/verification/bootstrap.sh" in log
                if full:
                    assert log == f"{'stdout':>65536}\nstderr\nsignal {int(sig)}: bash -x tools/verification/bootstrap.sh\n"
                summary = (evidence / "summary.txt").read_text().splitlines()
                assert summary[-1].startswith(f"exit={expected} seconds="), summary
                run = (evidence / "run.log").read_text()
                assert log in run and run.endswith(summary[-1] + "\n")
            print("PASS", name, "full pipe" if full else "closed pipe", f"exit={expected}")
        except BaseException:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGKILL)
            if marker.exists():
                for pid in marker.read_text().split():
                    if Path("/proc", pid).exists():
                        os.kill(int(pid), signal.SIGKILL)
            raise


out = Path(sys.argv[1]).resolve()
out.mkdir()
with tempfile.TemporaryDirectory() as work:
    root = Path(work)
    scratch = root / "tmp"
    scratch.mkdir()
    # Run the real Haskell orchestrator against stubbed children.
    subprocess.run(["packaging/haskell/install-consumer-drivers", str(root), "installed"], check=True)
    os.environ.update(ORIGINAL_PATH=os.environ["PATH"], PATH=f"{root}:{os.environ['PATH']}",
                      TMPDIR=str(scratch), CONTROL=str(out), SLOW_COMPILER="")
    # Before packaging, stub the archive build and compilers, keeping real redirects.
    fixture("cabal", """
case "$1" in
  build) ;;
  path) echo '{"compiler":{"store-path":"fixture"}}' ;;
  *) exit 99 ;;
esac
""")
    fixture("ghc", """
if [[ $1 == --numeric-version ]]; then echo 9.10.3
elif [[ $1 != --version && -n ${FAIL_SECOND:-} ]]; then
  if [[ -f $CONTROL/first-compile ]]; then
    echo 'second compile failed' >&2
    exit 1
  fi
  touch "$CONTROL/first-compile"
  while [[ $1 != -o ]]; do shift; done
  cp /bin/true "$2"
elif [[ $1 != --version && -n ${SLOW_COMPILER:-} ]]; then
  echo "$PPID $$" > "$CONTROL/compiler.pids"
  echo 'compiler started'
  exec sleep 30
fi
""")
    fixture("hekate-readiness", """
[[ $1 == ./ReadyHost && $2 == 1 ]] || exit 99
echo '{"partial":"readiness"}'
exit 23
""")
    fixture("stack", """
for target in "$@"; do
  if [[ $target == hekate-readiness:exe:hekate-readiness ]]; then
    while [[ $1 != --local-bin-path ]]; do shift; done
    cp "$(command -v hekate-installed)" "$2/"
    cp /bin/true "$2/hekate-conversations"
    cp "$(command -v hekate-readiness)" "$2/"
    exit 0
  fi
done
while [[ $# -gt 0 && $1 != run ]]; do shift; done
if [[ $# == 4 && $2 == hekate-projects && $3 == -- && $4 == --store-package-db ]]; then
  cat >/dev/null
  echo fixture/package.db
  exit 0
fi
if [[ $# == 6 && $2 == hekate-projects && $3 == -- && $4 == --installed-unit-ids ]]; then
  printf '%s\n' hekate-{shared,client,server}-fixture
  exit 0
fi
[[ $# == 7 && $2 == hekate-projects && $3 == -- && $7 == joint ]] || exit 99
mkdir "$5/joint"
cp -R packages/hekate-{client,server} "$5/joint"
""")
    with (out / "installed.log").open("w") as log:
        result = subprocess.run(["bash", "-x", "packaging/consumer/installed.sh", out / "installed"],
                                stdout=log, stderr=subprocess.STDOUT)
    assert result.returncode == 23, result
    assert (out / "installed/readiness-1.jsonl").read_text() == '{"partial":"readiness"}\n'
    assert not list(scratch.iterdir())
    print("PASS installed readiness exited 23 and retained the partial trace")

    os.environ["FAIL_SECOND"] = "1"
    try:
        trial.run(["bash", "test/integration/source.sh", "--work-retention-only"], cwd=Path.cwd(),
                  capture_output=True, text=True, timeout=10)
    except RuntimeError as exc:
        assert "second compile failed" in str(exc), exc
    else:
        raise AssertionError("borrowed the first compilation as proof for the second")
    del os.environ["FAIL_SECOND"]
    assert not list(scratch.iterdir())
    print("PASS second compile failure invalidates earlier proof")

    os.environ["SLOW_COMPILER"] = "1"
    started = time.monotonic()
    try:
        trial.run(["bash", "test/integration/source.sh", "--CleanupBoundary"], cwd=Path.cwd(),
                  capture_output=True, text=True, timeout=1)
    except subprocess.TimeoutExpired as exc:
        assert "compiler started" in exc.stdout and "timeout after 1s" in exc.stderr, exc
    else:
        raise AssertionError("slow compiler did not time out")
    check_cleanup("compiler.pids", started)

    # The outer deadline expires first. The nested probe ignores TERM and
    # runs under GNU timeout, which creates another process group.
    probe = """trap '' TERM; echo "$PPID $$" > "$CONTROL/probe.pids"; exec sleep 30"""
    supervisor = [sys.executable, "tools/verification/deadline.py"]
    started = time.monotonic()
    with (out / "deadline.log").open("w") as log:
        result = subprocess.run([*supervisor, "1", *supervisor, "25", "bash", "-c",
                                 'timeout 20 bash -c "$1"; exit', "fixture", probe],
                                stdout=log, stderr=subprocess.STDOUT)
    assert result.returncode == 124, result
    assert "timeout after 1s:" in (out / "deadline.log").read_text()
    check_cleanup("probe.pids", started)

    # Replace only the bootstrap command. The real driver takes its snapshot
    # from the Git checkout, while the other controls run in a disposable copy.
    checkout = Path(sys.argv[2]) if len(sys.argv) > 2 else Path.cwd()
    stage_bin = root / "stage"
    stage_bin.mkdir()
    stub = stage_bin / "bash"
    stub.write_text("""#!/bin/bash
[[ $* == '-x tools/verification/bootstrap.sh' ]] || exit 99
if [[ $LOUD == 1 ]]; then
    printf '%65536s\\n' stdout
    echo stderr >&2
fi
echo "$PPID $$" > "$MARKER"
exec sleep 30
""")
    stub.chmod(0o755)
    bootstrap = ["bash", "-x", "tools/verification/bootstrap.sh"]
    check_console("supervisor", [*supervisor, "20", *bootstrap], signal.SIGTERM)
    check_console("deadline-full", [*supervisor, "1", *bootstrap], None, full=True)
    for sig, group, full in [(signal.SIGINT, True, False), (signal.SIGTERM, False, False),
                             (signal.SIGTERM, False, True)]:
        name = f"cancel-{sig.name}" + ("-full" if full else "")
        evidence = out / name
        check_console(name, ["/bin/bash", checkout / "tools/verify-release", "bootstrap", evidence],
                      sig, group=group, full=full, evidence=evidence)
