"""Inspect raw sdist members before extraction. No path rewriting or tar links."""
from hashlib import sha256
from pathlib import Path, PurePosixPath
import io
import json
import subprocess
import sys
import tarfile

from doclinks import check_archive


here = Path(__file__).resolve().parent
roots = {name: here.parent / "packages" / name
         for name in ("hekate-shared", "hekate-client", "hekate-server")}
roots["triage"] = here.parent / "examples/triage"


def versioned(name):
    return name + ("-0.2.0.14" if name == "triage" else "-0.1.0.0")


def inspect(archive, name):
    prefix = versioned(name)
    expected = (here / "inventory" / f"{name}.txt").read_text().splitlines()
    assert expected == sorted(set(expected))
    files = {f"{prefix}/{entry}": entry for entry in expected}
    directories = {str(parent) for filename in files for parent in PurePosixPath(filename).parents}
    directories.discard(".")
    seen, verified = set(), {}
    for member in archive:
        raw = member.name
        assert raw not in seen, ("duplicate member", raw)
        seen.add(raw)
        if member.isdir():
            assert raw in directories, raw
            continue
        assert member.isfile() and raw in files, ("unexpected member", raw)
        entry = files[raw]
        source = roots[name] / entry
        data = archive.extractfile(member).read()
        assert not source.is_symlink() and data == source.read_bytes(), raw
        verified[entry] = data
    assert sorted(verified) == expected, (name, set(expected) - verified.keys())
    return verified


def unpack(record, name, directory):
    path = record / "pkg" / (versioned(name) + ".tar.gz")
    data = path.read_bytes()
    digest = sha256(data).hexdigest()
    proof = (record / "archives.sha256").read_text().splitlines()
    assert proof.count(f"{digest}  {path.name}") == 1, path
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as archive:
        verified = inspect(archive, name)
    directory.mkdir()
    inventory = []
    for entry, content in sorted(verified.items()):
        target = directory / entry
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(content)
        if (roots[name] / entry).stat().st_mode & 0o111:
            target.chmod(0o700)
        inventory.append(dict(path=entry, bytes=len(content), sha256=sha256(content).hexdigest()))
    return dict(archive=path.name, bytes=len(data), sha256=digest, inventory=inventory)


def negative_controls(path):
    with tarfile.open(path) as source:
        members = source.getmembers()
        runtime = next(m for m in members if m.name.endswith("/peer.py"))
        for fault in ("missing", "leak", "duplicate", "escape", "prefix", "changed"):
            data = io.BytesIO()
            with tarfile.open(fileobj=data, mode="w") as archive:
                for member in members:
                    if member == runtime and fault in ("missing", "changed"):
                        continue
                    archive.addfile(member, source.extractfile(member) if member.isfile() else None)
                if fault != "missing":
                    extra = dict(leak="test/Spec.hs", escape="../peer.py", prefix="/wrong/peer.py").get(fault)
                    raw = f"{versioned('triage')}/{extra}" if extra else runtime.name
                    archive.addfile(tarfile.TarInfo(raw), io.BytesIO())
            data.seek(0)
            with tarfile.open(fileobj=data) as archive:
                try:
                    inspect(archive, "triage")
                except AssertionError:
                    print("PASS rejected archive", fault)
                else:
                    raise RuntimeError(f"accepted {fault}")


def verify(tag, work, record):
    expected = {versioned(name) + ".tar.gz" for name in roots}
    assert {p.name for p in (record / "pkg").iterdir()} == expected
    assert len((record / "archives.sha256").read_text().splitlines()) == 4
    for name in roots:
        tree = work / ("check-" + name)
        report = unpack(record, name, tree)
        assert (tree / "LICENSE").read_bytes() == (tag / "LICENSE").read_bytes()
        assert "BSD-3-Clause" in (tree / f"{name}.cabal").read_text()
        check_archive(tree)
        subprocess.run(["cabal", "check"], cwd=tree, check=True)
        (record / f"{name}.inventory.json").write_text(json.dumps(report, indent=2) + "\n")
        print("PASS standalone", name, report["bytes"], report["sha256"], flush=True)
    negative_controls(record / "pkg" / (versioned("triage") + ".tar.gz"))


if __name__ == "__main__":
    verify(*(Path(arg).resolve() for arg in sys.argv[1:]))
