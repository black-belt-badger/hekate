"""Small independent controls for the finite liveness argument."""
from collections import namedtuple
import unittest

from .explore import Graph


class Progress(unittest.TestCase):
    def graph(self, advances, others):
        state = namedtuple("Point", "n")

        def advance(s):
            return {("Advance", state(t)) for x, t in advances if x == s.n}

        def successors(s):
            return advance(s) | {("Environment", state(t)) for x, t in others if x == s.n}

        return Graph(dict(Initial={state(0)}, Fair="Advance", Advance=advance, Next=successors,
                          response=lambda s: (s.n == 0, s.n == 2)), [], [])

    def test_only_whole_action_is_fair(self):
        # The exit 0 -> 2 is continuously available on visits to 0. Fairness
        # of every alternative would eliminate the valid infinite 0,1 cycle.
        g = self.graph([(0, 1), (0, 2), (1, 0), (1, 2)], [])
        report = g.progress("response")
        self.assertEqual(report["result"], "violated")
        self.assertEqual(report["internalAdvance"], 2)

    def test_only_environment_moves_inside_cycle(self):
        g = self.graph([(0, 2), (1, 2)], [(0, 1), (1, 0)])
        self.assertEqual(g.progress("response")["result"], "holds")
        self.assertEqual(g.progress("response", fairness=False)["result"], "violated")

    def test_stutter_after_trigger_at_disabled_state(self):
        g = self.graph([(0, 2), (1, 1)], [(0, 1)])
        report = g.progress("response")
        self.assertEqual(report["result"], "violated")
        self.assertEqual(report["disabled"], 1)

    def test_target_breaks_cycle(self):
        g = self.graph([(0, 2), (2, 0)], [])
        self.assertEqual(g.progress("response")["result"], "holds")


if __name__ == "__main__":
    unittest.main()
