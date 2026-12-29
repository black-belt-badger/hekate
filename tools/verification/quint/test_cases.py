"""Small controls for the same validator used by the full suite."""
from contextlib import chdir
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from . import collect
from .backend import groups, load_model, solve
from .cases import inventory
from .collect import validate


class Cases(unittest.TestCase):
    def setUp(self):
        self.case = next(c for c in inventory() if c["id"] == "history/Shutdown")
        self.result = dict(id=self.case["id"], exit=0, result="holds",
                           exploration=dict(states=45, edges=44, pending=0),
                           checks={k: dict(result="holds", tested=45)
                                   for k in ("Order", "Record", "CanFinish")})
        validate(self.case, self.result)

    def test_missing_check(self):
        del self.result["checks"]["Order"]
        with self.assertRaisesRegex(ValueError, "Order expected holds, observed missing"):
            validate(self.case, self.result)

    def test_wrong_counterexample(self):
        self.case["violations"] = {"Record"}
        self.result["checks"]["Order"]["result"] = "violated"
        self.result["result"] = "violated"
        with self.assertRaisesRegex(ValueError, "Order expected holds, observed violated"):
            validate(self.case, self.result)

    def test_incomplete(self):
        for field in ("states", "edges", "pending"):
            with self.subTest(field=field), self.assertRaises(ValueError):
                validate(self.case, dict(self.result, exploration={**self.result["exploration"], field: 1}))

    def test_failed_backend(self):
        with self.assertRaises(AssertionError):
            validate(self.case, dict(self.result, exit=124))

    def test_schedules(self):
        schedules = [c for c in inventory() if c["model"] == "ShutdownSchedule"]
        self.assertEqual(len(schedules), 32)
        self.assertEqual([c["id"] for c in schedules if not c["violations"]],
                         ["history/schedules-control/TRUE-ok-failed-ok",
                          "history/schedules-control/TRUE-ok-failed-failed"])


class IntakeWitness(unittest.TestCase):
    def setUp(self):
        self.work = Path(self.enterContext(TemporaryDirectory()))
        self.case = next(c for c in inventory() if c["id"] == "intake/lost")
        self.enterContext(patch.object(collect, "inventory", return_value=[self.case]))

    def test_november_does_not_cover_july(self):
        source = Path("docs/developer/formal/quint/Intake.qnt")
        prefix, predicate = source.read_text().split("def NoLateCancel(", 1)
        changed = predicate.replace('"jul"', '"nov"', 1)
        self.assertNotEqual(changed, predicate)
        target = self.work/source
        target.parent.mkdir(parents=True)
        target.write_text(prefix + "def NoLateCancel(" + changed)
        with chdir(self.work), self.assertRaisesRegex(SystemExit, "NoLateCancel expected July"):
            collect.collect(self.work/"evidence")

    def test_retained_trace(self):
        collect.collect(self.work)
        collect.audit(self.work)
        path = self.work/"quint/results/intake/lost.json"
        original = path.read_text()
        for index, message in [(0, "expected Init"), (2, "illegal step")]:
            with self.subTest(step=index):
                result = json.loads(original)
                trace = result["checks"]["NoLateCancel"]["trace"]
                if index == 0:
                    trace[0] = {"action": "Impossible", "state": {}}
                else:
                    trace[index]["action"] = "Impossible"
                collect.write(path, result)
                with self.assertRaisesRegex((ValueError, AssertionError), message):
                    collect.audit(self.work)


class FairnessWitness(unittest.TestCase):
    def test_group_order(self):
        by_id = {c["id"]: c for c in inventory()}
        work = Path(self.enterContext(TemporaryDirectory()))
        pairs = [("check/none", "check/success"), ("reviewed/none", "reviewed/first")]
        cases = [by_id[key] for pair in pairs for key in pair]
        ir, versions, errors = collect.typecheck(work, cases)
        self.assertFalse(errors)
        for group in groups(cases):
            baseline, companion = group
            with self.subTest(baseline=baseline["id"]):
                first, _ = solve(group, ir)
                later, seconds = solve([companion, baseline], ir)
                self.assertEqual(first.summary, later.summary)
                for case in group:
                    result = collect.observation(case, later, seconds, versions)
                    validate(case, result, later.model, later.hidden)
        graph, seconds = solve([by_id["check/success"]], ir)
        self.assertNotIn("withoutFairness", graph.summary)
        case = by_id["check/success"]
        validate(case, collect.observation(case, graph, seconds, versions), graph.model, graph.hidden)

    def test_invalid_case_constants(self):
        work = Path(self.enterContext(TemporaryDirectory()))
        case = next(c for c in inventory() if c["id"] == "reviewed/none")
        ir, _, errors = collect.typecheck(work, [case])
        self.assertFalse(errors)
        constants = case["obligations"]["constants"]
        valid = dict(constants)
        for key, value, message in (
            ("MaxRetyr", 1, "unknown constants MaxRetyr"),
            ("Reviewed", True, "runner supplies constants Reviewed"),
            ("MaxRetry", None, "missing constants MaxRetry"),
            ("MaxRetry", True, "constant MaxRetry requires int"),
        ):
            with self.subTest(message=message):
                constants.clear()
                constants.update(valid)
                if value is None:
                    del constants[key]
                else:
                    constants[key] = value
                with self.assertRaisesRegex(ValueError, rf"reviewed/none \(Interaction\): {message}"):
                    load_model(case, ir)

    def test_retained_control_requires_violation(self):
        work = Path(self.enterContext(TemporaryDirectory()))
        case = next(c for c in inventory() if c["id"] == "check/none")
        with patch.object(collect, "inventory", return_value=[case]):
            collect.collect(work)
        path = work/"quint/results/check/none.json"
        result = json.loads(path.read_text())
        control = result["exploration"]["withoutFairness"]
        self.assertEqual(control["result"], "violated")
        for value in ("holds", "missing"):
            with self.subTest(value=value):
                if value == "missing":
                    del control["result"]
                else:
                    control["result"] = value
                collect.write(path, result)
                with self.assertRaisesRegex(ValueError, "check/none withoutFairness expected violated"):
                    collect.audit_results(work, [case], work/"quint/ir")
