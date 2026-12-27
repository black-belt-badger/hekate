"""Own one timed command, including nested process groups, on Linux."""
import ctypes
import os
from pathlib import Path
import shlex
import signal
import stat
import subprocess
import sys
import tempfile
import time


PR_SET_CHILD_SUBREAPER = 36
children = Path("/proc/thread-self/children")


def reap():
    # GNU timeout and nested supervisors can start new process groups. Once
    # their parents exit, only this command's orphans are reparented here.
    deadline = time.monotonic() + 2
    notified = set()
    while True:
        try:
            if os.waitpid(-1, os.WNOHANG)[0]:
                continue
        except ChildProcessError:
            return
        for pid in map(int, children.read_text().split()):
            if time.monotonic() >= deadline:
                os.kill(pid, signal.SIGKILL)
            elif pid not in notified:
                os.kill(pid, signal.SIGTERM)
                notified.add(pid)
        time.sleep(0.01)


def report(message):
    # Stages and families inherit regular evidence files. A standalone
    # invocation may instead have a stalled pipe. Reopen it privately so
    # O_NONBLOCK doesn't change the caller's or another writer's flags.
    try:
        if stat.S_ISREG(os.fstat(2).st_mode):
            os.write(2, message)
        else:
            fd = os.open("/proc/self/fd/2", os.O_WRONLY | os.O_NONBLOCK | os.O_NOCTTY)
            try:
                os.write(fd, message)
            finally:
                os.close(fd)
    except OSError:
        # A full or disconnected console cannot change the exit status.
        pass


def run(seconds, command):
    # Run in a separate supervisor per invocation. A shared waitpid in a
    # thread pool could collect a different family's child.
    if ctypes.CDLL(None, use_errno=True).prctl(PR_SET_CHILD_SUBREAPER, 1, 0, 0, 0):
        raise OSError(ctypes.get_errno(), "cannot become a child subreaper")
    children.read_text()  # Check procfs before launching anything.
    interrupted = 0

    def cancel(signum, frame):
        nonlocal interrupted
        interrupted = interrupted or signum

    signal.signal(signal.SIGTERM, cancel)
    signal.signal(signal.SIGINT, cancel)
    # Even a forced kill that skips a Bash EXIT trap leaves its files here.
    with tempfile.TemporaryDirectory() as work:
        child = subprocess.Popen(command, start_new_session=True, env=dict(os.environ, TMPDIR=work))
        end = time.monotonic() + seconds
        reason = None
        while not interrupted and (remaining := end - time.monotonic()) > 0:
            try:
                status = child.wait(timeout=min(remaining, 0.25))
                break
            except subprocess.TimeoutExpired:
                continue
        else:
            status = 128 + interrupted if interrupted else 124
            reason = f"signal {interrupted}" if interrupted else f"timeout after {seconds:g}s"
            os.killpg(child.pid, signal.SIGTERM)
            try:
                child.wait(timeout=2)
            except subprocess.TimeoutExpired:
                os.killpg(child.pid, signal.SIGKILL)
                child.wait()
        reap()
    if reason:
        report(os.fsencode(f"{reason}: {shlex.join(command)}\n"))
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    sys.exit(run(float(sys.argv[1]), sys.argv[2:]))
