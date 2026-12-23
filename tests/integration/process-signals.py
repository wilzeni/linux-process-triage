"""Integration tests for process and thread signal masks on Linux."""

import json
import re
import select
import signal
import subprocess
import sys
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "src" / "process-triage.sh"
FIXTURE = ROOT / "tests" / "fixtures" / "signal_target.py"


class ProcessSignalTests(unittest.TestCase):
    def read_event(self, worker):
        ready, _, _ = select.select([worker.stdout], [], [], 5)
        self.assertTrue(ready, "Signal fixture did not respond")
        line = worker.stdout.readline()
        self.assertTrue(line, "Signal fixture exited unexpectedly")
        return json.loads(line)

    def report(self, pid):
        result = subprocess.run(
            [str(CLI), "--pid", str(pid)],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertIn("[SIGNALS]\n", result.stdout)
        return result.stdout

    def mask(self, report, label):
        match = re.search(rf"(?m)^{re.escape(label)}: ([0-9a-f]{{16}}) \(([^)]*)\)$", report)
        self.assertIsNotNone(match, report)
        return int(match.group(1), 16), match.group(2)

    def test_process_and_thread_pending_signals(self):
        worker = subprocess.Popen(
            [sys.executable, "-u", str(FIXTURE)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            bufsize=0,
        )
        try:
            tids = self.read_event(worker)
            self.assertEqual(tids["leader"], worker.pid)
            self.assertNotEqual(tids["worker"], worker.pid)
            worker.send_signal(signal.SIGUSR2)

            report = self.report(worker.pid)
            usr1 = 1 << (signal.SIGUSR1 - 1)
            usr2 = 1 << (signal.SIGUSR2 - 1)
            leader_pending, _ = self.mask(report, "Leader pending signals")
            shared_pending, shared_names = self.mask(report, "Shared pending signals")
            blocked, blocked_names = self.mask(report, "Leader blocked signals")
            ignored, ignored_names = self.mask(report, "Ignored signals (process)")
            caught, caught_names = self.mask(report, "Caught signals (process)")

            self.assertEqual(leader_pending & (usr1 | usr2), 0)
            self.assertEqual(shared_pending & (usr1 | usr2), usr2)
            self.assertIn("SIGUSR2", shared_names)
            self.assertEqual(blocked & (usr1 | usr2), usr1 | usr2)
            self.assertIn("SIGUSR1", blocked_names)
            self.assertIn("SIGUSR2", blocked_names)
            self.assertTrue(ignored & (1 << (signal.SIGWINCH - 1)))
            self.assertIn("SIGWINCH", ignored_names)
            self.assertTrue(caught & (1 << (signal.SIGHUP - 1)))
            self.assertIn("SIGHUP", caught_names)

            row = re.search(
                rf"(?m)^Thread {tids['worker']} signals: Pending=([0-9a-f]{{16}})"
                r" \(([^)]*)\) \| Blocked=([0-9a-f]{16}) \(([^)]*)\)$",
                report,
            )
            self.assertIsNotNone(row, report)
            self.assertEqual(int(row.group(1), 16) & (usr1 | usr2), usr1)
            self.assertIn("SIGUSR1", row.group(2))
            self.assertEqual(int(row.group(3), 16) & (usr1 | usr2), usr1 | usr2)

            worker.stdin.write(b"1")
            received = self.read_event(worker)
            self.assertEqual(received["leader_received"], "SIGUSR2")
            self.assertEqual(received["worker_received"], ["SIGUSR1"])

            after = self.report(worker.pid)
            shared_pending, _ = self.mask(after, "Shared pending signals")
            self.assertEqual(shared_pending & (usr1 | usr2), 0)
            self.assertNotIn(f"Thread {tids['worker']} signals:", after)

            worker.stdin.write(b"2")
            self.assertEqual(worker.wait(timeout=5), 0)
        finally:
            if worker.poll() is None:
                worker.kill()
                worker.wait(timeout=5)
            worker.stdin.close()
            worker.stdout.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
