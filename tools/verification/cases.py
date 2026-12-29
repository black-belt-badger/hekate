"""Pin case identities independently of the executable runners' success markers."""
from collections import Counter
import hashlib
import json
from pathlib import Path
import re

# Include duplicates, but don't depend on the order independent workers finish.
# Each producer checks its own full payload, diagnostics, ordering and side effects.
COLUMNS = """case scenario date binding transport via rev revision profile variant kind
    field form mode sample key name method direction server peer at event outcome""".split()


def digest(values):
    rows = sorted(json.dumps(value, sort_keys=True) for value in values)
    return hashlib.sha256("\n".join(rows).encode()).hexdigest()


def identity(row):
    labels = {key: row[key] for key in COLUMNS if key in row}
    body = row.get("body")
    if "direction" in row and isinstance(body, dict):
        labels.update(request=body.get("method"), correlation=body.get("id"))
    return labels


def assertions(lines):
    for line in lines:
        if line.startswith("PASS "):
            yield re.sub(r"(?<=live bytes )\(\d+,\d+,\d+\)$", "(measurements)", line)
        elif re.match(r"^(history|offer|child|worker-heap)-[01] ", line):
            yield re.sub(r"(,-?\d+){2,}\)$", ",measurements)", line)


def catalog(out):
    for folder, runner in (("", "suite"), ("installed", "installed"), ("triage", "triage")):
        log = (out / (runner + ".log")).read_text().splitlines()
        probes = list(assertions(log))
        yield runner + ".log", len(probes), digest(probes)
        for file in sorted((out / folder).glob("*.jsonl")):
            if file.name.startswith("stdio-20"):  # independent package smoke
                continue
            rows = [identity(json.loads(line)) for line in file.read_text().splitlines()]
            yield file.relative_to(out).as_posix(), len(rows), digest(rows)
    for index in range(1, 14):
        path = f"mutate/{index:02}.log"
        differences = [line for line in (out / path).read_text().splitlines()
                       if line.startswith(("client cells ", "server cells "))]
        assert len(differences) == 2, path
        yield path, len(differences), digest(list(enumerate(differences)))


def check_cases(out):
    expected = Counter(Path(__file__).with_name("cases.tsv").read_text().splitlines())
    actual = Counter(f"{name}\t{n}\t{sha}" for name, n, sha in catalog(out))
    if actual != expected:
        changed = sorted({v.split("\t")[0] for v in (expected - actual) + (actual - expected)})
        raise ValueError(f"case inventory changed in {changed}")
    print("PASS executable identities, log assertions and table differences")
