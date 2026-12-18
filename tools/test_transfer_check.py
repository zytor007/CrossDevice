"""Regression tests for the isolated Linux resource sampler."""

from contextlib import redirect_stdout
from io import StringIO
import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Event
import unittest
from unittest.mock import patch

import transfer_check as tc


class SamplingTest(unittest.TestCase):
    def test_slow_directory_scan_does_not_block_process_and_checkpoint_samples(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            locks = root / "profile" / "resume-v1"
            locks.mkdir(parents=True)
            (root / ".tmpfixture").touch()
            (locks / "out-1").touch()
            scanning = Event()
            release = Event()
            captured = Event()
            scans = 0
            stream = StringIO()
            original = os.scandir

            def slow(path):
                nonlocal scans
                if path == root:
                    scans += 1
                    if scans == 2:
                        scanning.set()
                        self.assertTrue(release.wait(10))
                return original(path)

            def process(pid):
                if scanning.is_set() and not release.is_set():
                    captured.set()
                return {"rss_kib": pid}

            with (
                patch.object(os, "scandir", slow),
                patch.object(tc, "process_sample", process),
                redirect_stdout(stream),
                tc.sample_inbox(17, [root], 1, 1),
            ):
                try:
                    self.assertTrue(scanning.wait(5))
                    self.assertTrue(
                        captured.wait(4), "Process sampling blocked by scan"
                    )
                    self.assertEqual(scans, 2)
                finally:
                    release.set()
            rows = [json.loads(line) for line in stream.getvalue().splitlines()]
            self.assertEqual(rows[0]["temp_files"], 1)
            self.assertEqual(rows[-1]["temp_files"], 1)
            self.assertTrue(all(x["checkpoint_entries"] == 1 for x in rows))
            self.assertTrue(all(x["rss_kib"] == 17 for x in rows))
            self.assertTrue(any(x["disk_bytes"] is None for x in rows))
            reports = [x for x in rows if x["disk_bytes"] is not None]
            self.assertEqual(len(reports), scans)
            self.assertGreaterEqual(scans, 3)
            for r in reports:
                self.assertGreaterEqual(r["disk_cpu_ms"], 0)
                self.assertGreaterEqual(r["disk_ms"], 0)
                self.assertLessEqual(r["disk_start_s"], r["elapsed_s"])


if __name__ == "__main__":
    unittest.main()
