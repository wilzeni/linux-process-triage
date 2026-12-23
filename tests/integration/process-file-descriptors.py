"""Integration tests for process file descriptor reporting on Linux."""

import os
import resource
import select
import subprocess
import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "src" / "process-triage.sh"
FIXTURE = ROOT / "tests" / "fixtures" / "fd_target.py"


class ProcessFileDescriptorTests(unittest.TestCase):
    def setUp(self):
        soft, _ = resource.getrlimit(resource.RLIMIT_NOFILE)
        if soft != resource.RLIM_INFINITY and soft < 64:
            self.skipTest("The fixture requires an inherited soft limit of at least 64")

        self.worker = subprocess.Popen(
            [sys.executable, "-u", str(FIXTURE)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            bufsize=0,
        )
        self.addCleanup(self.cleanup_worker)
        self.assertEqual(self.read_event(), "ready")

    def cleanup_worker(self):
        self.worker.stdin.close()
        try:
            self.worker.wait(timeout=5)
        except subprocess.TimeoutExpired:
            self.worker.kill()
            self.worker.wait(timeout=5)
        finally:
            self.worker.stdout.close()

    def read_event(self):
        ready, _, _ = select.select([self.worker.stdout], [], [], 5)
        self.assertTrue(ready, "Fixture did not respond")
        line = self.worker.stdout.readline()
        self.assertTrue(line, "Fixture exited unexpectedly")
        return line.decode("ascii").strip()

    def command(self, name, expected):
        self.worker.stdin.write(f"{name}\n".encode("ascii"))
        self.assertEqual(self.read_event(), expected)

    def report(self):
        result = subprocess.run(
            [str(CLI), "--pid", str(self.worker.pid)],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertIn("[FILE DESCRIPTORS]\n", result.stdout)

        section = result.stdout.split("[FILE DESCRIPTORS]\n", 1)[1]
        section = section.split("\n[", 1)[0]
        fields = dict(line.split(": ", 1) for line in section.splitlines() if line)
        count = len(os.listdir(f"/proc/{self.worker.pid}/fd"))
        self.assertEqual(fields["Open descriptors"], str(count))
        return fields, result.stdout

    def test_exhaustion_and_release(self):
        fields, report = self.report()
        self.assertEqual(fields["Open descriptors"], "3")
        self.assertEqual(fields["Soft limit"], "64")
        self.assertEqual(fields["Available descriptor numbers"], "61")
        self.assertEqual(fields["Utilization"], "4.69%")
        self.assertEqual(fields["Status"], "OK")
        self.assertNotIn("FD_LIMIT_", report)

        self.command("near", "near")
        fields, report = self.report()
        self.assertEqual(fields["Open descriptors"], "59")
        self.assertEqual(fields["Utilization"], "92.19%")
        self.assertEqual(fields["Status"], "WARNING")
        self.assertIn("[WARNING] FD_LIMIT_NEAR:", report)
        self.assertNotIn("FD_LIMIT_REACHED", report)

        self.command("exhaust", "EMFILE")
        fields, report = self.report()
        self.assertEqual(fields["Open descriptors"], "64")
        self.assertEqual(fields["Available descriptor numbers"], "0")
        self.assertEqual(fields["Utilization"], "100.00%")
        self.assertEqual(fields["Status"], "WARNING")
        self.assertIn("[WARNING] FD_LIMIT_REACHED:", report)
        self.assertNotIn("FD_LIMIT_NEAR", report)

        self.command("release", "released")
        fields, report = self.report()
        self.assertEqual(fields["Open descriptors"], "3")
        self.assertEqual(fields["Available descriptor numbers"], "61")
        self.assertEqual(fields["Status"], "OK")
        self.assertNotIn("FD_LIMIT_", report)

    def test_sparse_descriptors_above_reduced_limit(self):
        self.command("sparse", "sparse")
        fields, report = self.report()
        self.assertEqual(fields["Open descriptors"], "4")
        self.assertEqual(fields["Soft limit"], "4")
        self.assertEqual(fields["Descriptors below soft limit"], "3")
        self.assertEqual(fields["Descriptors at or above soft limit"], "1")
        self.assertEqual(fields["Available descriptor numbers"], "1")
        self.assertEqual(fields["Utilization"], "75.00%")
        self.assertEqual(fields["Status"], "OK")
        self.assertNotIn("FD_LIMIT_", report)


if __name__ == "__main__":
    unittest.main(verbosity=2)
