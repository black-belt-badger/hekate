"""Small controls for the same validator used by the full suite."""
import unittest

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
