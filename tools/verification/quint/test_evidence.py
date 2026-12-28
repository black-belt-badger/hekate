"""Rehearse damaged downloads and failed model stages on copies of a real run."""
from pathlib import Path
from tempfile import TemporaryDirectory
import os
import re
import shutil
import subprocess
import sys
import unittest

from .audit import agreement, read, replay_artifact
from .backend import parameters
from .cases import TOTALS, inventory
from .collect import observation, typecheck, write
from .compare import report
from .explore import Graph
from .ir import compile_model
from .oracle import digest


class Evidence(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        work = TemporaryDirectory()
        cls.addClassCleanup(work.cleanup)
        cls.cases = inventory()
        cls.ir, cls.versions, errors = typecheck(Path(work.name), cls.cases)
        assert not errors, errors
        cls.reference = replay_artifact(source, cls.cases, cls.ir, cls.versions)

    def setUp(self):
        work = TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.out = Path(work.name)
        for directory in (*TOTALS, "model-inputs", "tlc-graphs", "quint"):
            shutil.copytree(source/directory, self.out/directory)
        for name in ("cases.json", "comparison.json", "versions.txt", "summary.txt", "models.tsv",
                     "shutdown.tsv", "models.log", "graphs.log", "quint.log", "comparison.log",
                     *(family+"-model.log" for family in TOTALS)):
            shutil.copyfile(source/name, self.out/name)

    def replay(self):
        return replay_artifact(self.out, self.cases, self.ir, self.versions)

    def test_incomplete_controls(self):
        path = self.out/"quint/controls.json"
        write(path, {"omitted conjunct": read(path)["omitted conjunct"]})
        with self.assertRaisesRegex(AssertionError, "incomplete or changed controls"):
            self.replay()

    def test_substituted_ir(self):
        path = self.out/"quint/ir/Interaction.json"
        ir = read(path)
        clause, = [d for d in ir["modules"][0]["declarations"] if d["name"] == "Returning"]
        clause["expr"]["args"][1] = dict(kind="bool", value=False)
        write(path, ir)
        with self.assertRaisesRegex(AssertionError, "fresh typecheck"):
            self.replay()

    def substitution(self, module, name, body, reason):
        # Recompile the changed source and replace every affected observation.
        # Both processes succeed and the witnesses and verdicts are unchanged.
        ir = self.out/"quint/ir"
        src = ir/(module+".qnt")
        pattern = rf"(  pure def {name}\(.*?\): bool = ).*?(?=\n  (?:pure )?def )"
        changed, count = re.subn(pattern, rf"\g<1>{body}", src.read_text(), flags=re.S)
        self.assertEqual(count, 1)
        src.write_text(changed)
        path = src.with_suffix(".json")
        subprocess.run([os.environ["QUINT"], "typecheck", "--out", path, src], check=True, timeout=120)
        targets = {"Owner", "Terminal", "ReadyAfterRepair"} if name == "Expired" else {name}
        affected = []
        for case in self.cases:
            target, constants = parameters(case)
            if target != module:
                continue
            required = case["obligations"]
            graph = Graph(compile_model(path, constants), required["invariants"], required["actions"])
            raw = self.out/"quint/results"/(case["id"]+".json")
            original = read(raw)
            result = observation(case, graph, original["seconds"], self.versions)
            expected = targets & original["checks"].keys()
            if expected:
                affected.append(case["id"])
            self.assertEqual({prop for prop, check in result["checks"].items()
                              if original["checks"][prop]["definition"] != check["definition"]}, expected)
            for prop, check in result["checks"].items():
                original["checks"][prop]["definition"] = check["definition"]
            self.assertEqual(result, original, case["id"])
            write(raw, result)
        with self.assertRaisesRegex(RuntimeError, reason):
            report(self.out, 0, 0)
        rows = read(self.out/"comparison.json")
        self.assertEqual([r["row"] for r in rows], [r["row"] for r in read(source/"comparison.json")])
        children = [c for row in rows for c in row.get("children", [row])]
        self.assertEqual([c["id"] for c in children], [c["id"] for c in self.cases])
        failed = [c for c in children if c["status"] == "failed"]
        self.assertEqual([c["id"] for c in failed], affected)
        self.assertFalse(any(c["status"] == "unavailable" for c in children))
        self.assertRegex(failed[0]["error"], reason)

    def test_substituted_order(self):
        self.substitution("Shutdown", "Order", "true", "history/Shutdown Quint Order release")

    def test_substituted_record(self):
        self.substitution("Shutdown", "Record", "true", "history/Shutdown Quint Record ticket")

    def test_substituted_callbacks(self):
        self.substitution("Shutdown", "StableCallbacks",
                          "(s.ticket == [] and t.ticket != []) implies t.stop == s.stop",
                          "history/StableCallbacks Quint StableCallbacks release")

    def test_substituted_helper(self):
        # Equivalent on the two reachable statuses. The reviewed definition
        # of the helper still matters for all three properties that call it.
        self.substitution("Receipt", "Expired", 's.date == "nov" and s.status != 200',
                          "receipt/none Quint Owner definition differs at Receipt.Expired")

    def test_missing_expire(self):
        ir = self.out/"quint/ir"
        src = ir/"Intake.qnt"
        guard = 's.date == "nov" and s.generation == 1 and s.phase == "active"'
        text = src.read_text()
        self.assertEqual(text.count(guard), 1)
        src.write_text(text.replace(guard, guard+' and not(s.job == "suppressed" and s.notice == "opaqueToken")'))
        path = ir/"Intake.json"
        subprocess.run([os.environ["QUINT"], "typecheck", "--out", path, src], check=True, timeout=120)
        for case in self.cases:
            if case["model"] != "Intake":
                continue
            raw = self.out/"quint/results"/(case["id"]+".json")
            before = read(raw)
            checks = case["obligations"]
            graph = Graph(compile_model(path, parameters(case)[1]), checks["invariants"], checks["actions"])
            after = observation(case, graph, before["seconds"], self.versions)
            self.assertEqual(before["result"], after["result"])
            if case["id"] == "intake/none":
                self.assertEqual((before["exploration"]["states"], after["exploration"]["states"]), (214, 214))
                self.assertEqual((before["exploration"]["edges"], after["exploration"]["edges"]), (335, 332))
            write(raw, after)
        with self.assertRaisesRegex(RuntimeError, "intake/none labelled graph differs"):
            report(self.out, 0, 0)

    def test_missing_compiler_log(self):
        (self.out/"quint/ir/Interaction.log").unlink()
        with self.assertRaisesRegex(AssertionError, "compiler logs"):
            self.replay()

    def test_changed_input(self):
        (self.out/"model-inputs/tla/Reviewed.cfg").write_text("")
        with self.assertRaisesRegex(AssertionError, "model-inputs"):
            self.replay()

    def test_changed_coverage(self):
        # Alter both copies and the digest without changing a verdict.
        path = self.out/"quint/results/check/none.json"
        result = read(path)
        result["checks"]["Returning"]["responses"] -= 1
        write(path, result)
        rows = read(self.out/"comparison.json")
        rows[0].update(quint=result, quintSha256=digest(path))
        write(self.out/"comparison.json", rows)
        actual = self.replay()
        with self.assertRaisesRegex(AssertionError, "check/none differs from local outcomes"):
            agreement(actual, self.reference)

    def failure(self, tlc, quint):
        (self.out/"comparison.json").unlink()
        with self.assertRaisesRegex(RuntimeError, f"TLC exit {tlc}, Quint exit {quint}"):
            report(self.out, tlc, quint)
        rows = read(self.out/"comparison.json")
        self.assertEqual([r["number"] for r in rows], list(range(1,181)))
        children = [child for row in rows for child in row.get("children", [row])]
        self.assertEqual([c["id"] for c in children], [c["id"] for c in self.cases])
        self.assertEqual(children[0]["status"], "failed")
        self.assertTrue(all(c["status"] == "passed" for c in children[1:-1]))
        self.assertEqual(rows[-1]["status"], children[-1]["status"])
        return children

    def test_tlc_failure(self):
        (self.out/"models.tsv").unlink()
        (self.out/"check/none.log").write_text("timeout")
        for suffix in ("log", "json"):
            (self.out/(self.cases[-1]["id"]+"."+suffix)).unlink()
        children = self.failure(124, 0)
        self.assertEqual(children[0]["tlc"]["result"], "failed")
        self.assertEqual(children[-1]["tlc"]["result"], "unavailable")
        self.assertTrue(all(c["quint"]["exit"] == 0 for c in children))

    def test_quint_failure(self):
        folder = self.out/"quint/results"
        write(folder/"check/none.json", dict(id="check/none", result="failed", error="backend failure"))
        (folder/(self.cases[-1]["id"]+".json")).unlink()
        children = self.failure(0, 1)
        self.assertEqual(children[0]["quint"]["result"], "failed")
        self.assertEqual(children[-1]["quint"]["result"], "unavailable")
        self.assertTrue(all(c["tlc"]["sha256"] for c in children))

    def test_discrepancy(self):
        path = self.out/"quint/results/check/none.json"
        result = read(path)
        result["result"] = "violated"
        result["checks"]["Coherent"].update(result="violated", trace=[dict(action="Init")])
        write(path, result)
        children = self.failure(0, 0)
        self.assertIn("Coherent", children[0]["error"])
        self.assertEqual(children[-1]["status"], "passed")


if __name__ == "__main__":
    source = Path(sys.argv.pop(1))
    unittest.main(verbosity=2)
