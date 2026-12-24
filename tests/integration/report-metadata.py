#!/usr/bin/env python3
"""Validate evidence metadata and the version command on a live Linux host."""

import os
import subprocess
import unittest
from datetime import datetime
from pathlib import Path

TRIAGE = Path(__file__).resolve().parents[2] / "src" / "process-triage.sh"


class ReportMetadataTests(unittest.TestCase):
    def run_triage(self, *args):
        return subprocess.run(
            [str(TRIAGE), *args], capture_output=True, text=True, timeout=15
        )

    def test_version(self):
        result = self.run_triage("--version")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "process-triage 0.1.0-dev\n")
        self.assertEqual(result.stderr, "")

    def test_live_evidence_metadata(self):
        worker = subprocess.Popen(["sleep", "60"])
        try:
            result = self.run_triage("--pid", str(worker.pid))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stderr, "")
            self.assertTrue(result.stdout.startswith("[EVIDENCE REPORT]\n"))
            section = result.stdout.split("\n[", 1)[0]
            fields = dict(line.split(": ", 1) for line in section.splitlines()[1:]
                          if line)
            self.assertEqual(fields["Tool version"], "0.1.0-dev")
            self.assertEqual(fields["Report format"], "text")
            self.assertEqual(fields["Observer hostname"], os.uname().nodename)
            self.assertEqual(fields["Kernel release"], os.uname().release)
            self.assertEqual(fields["Observer effective UID"], str(os.geteuid()))
            self.assertEqual(fields["Snapshot consistency"], "Best effort (not atomic)")
            try:
                boot_id = Path("/proc/sys/kernel/random/boot_id").read_text().strip()
            except OSError:
                boot_id = "Unavailable"
            self.assertEqual(fields["Observed boot ID"], boot_id.lower()
                             if boot_id != "Unavailable" else boot_id)
            for name, label in (("pid", "PID"), ("mnt", "mount"), ("cgroup", "cgroup")):
                try:
                    expected = os.readlink("/proc/self/ns/" + name)
                except OSError:
                    expected = "Unavailable"
                self.assertEqual(fields["Observer " + label + " namespace"], expected)
            for label in ("Collection started (UTC)", "Collection completed (UTC)"):
                value = fields[label]
                self.assertRegex(value, r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{9}Z$")
                # datetime supports microseconds; retain the full precision above.
                datetime.strptime(value[:26], "%Y-%m-%dT%H:%M:%S.%f")
            # No wall-clock ordering requirement: the system clock can step.
            self.assertIn("\n[PROCESS IDENTITY]\n", result.stdout)
            self.assertIn(f"\nPID: {worker.pid}\n", result.stdout)
        finally:
            worker.terminate()
            worker.wait(timeout=5)

    def test_failed_collection_has_no_report(self):
        result = self.run_triage("--pid", "999999999")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")
        self.assertIn("Error:", result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
