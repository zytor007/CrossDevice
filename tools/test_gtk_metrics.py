import json
import unittest

from gtk_metrics import stats, summarize


def sample(cycle, phase):
    return json.dumps(
        dict(
            cycle=cycle,
            phase=phase,
            pid=1,
            elapsed_s=cycle * 30,
            wall_s=cycle * 30,
            rss_kib=1024,
            RssAnon=512,
            RssFile=384,
            RssShmem=128,
            fds=14,
            children=2,
            objects=10,
            cpu_s=cycle,
            sampling_us=100,
            pending_delays_ms=[100] if phase == "control" else [],
            remote_delays_ms=[],
            input_delays_ms=[],
        )
    )


class MetricsTest(unittest.TestCase):
    def setUp(self):
        self.rows = [sample(0, "start")] + [
            sample(1, p) for p in ("background", "control", "idle")
        ]
        self.end = [
            "PASS · 1 alternating sends, two UDP rebinds",
            "PASS · both temporary profiles removed",
        ]

    def test_end_markers_and_units(self):
        data = summarize(self.rows + self.end, 100)
        self.assertTrue(data["passed"])
        self.assertEqual(data["total"]["rss_mib"]["median"], 1)
        self.assertEqual(data["total"]["pending_ms"]["n"], 1)
        self.assertEqual(data["total"]["remote_ms"], {"n": 0})
        self.assertEqual(data["sampling_cpu_s"], 0.0004)
        self.assertEqual(stats(range(1, 21))["p95"], 19)

    def test_incomplete_and_mixed_runs(self):
        self.assertFalse(summarize(self.rows + self.end[:1], 100)["passed"])
        data = summarize(self.rows + [sample(2, "background")] + self.end, 100)
        self.assertFalse(data["passed"])
        self.assertEqual(data["partial_samples"], 1)
        with self.assertRaises(ValueError):
            summarize(self.rows * 2, 100)
