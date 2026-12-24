"""Integration tests that exercise real Linux process lifecycle states."""

import os
import signal
import subprocess
import time
import unittest
from pathlib import Path


CLI = Path(__file__).resolve().parents[2] / "src" / "process-triage.sh"


def run_cli(pid):
    return subprocess.run(
        [str(CLI), "--pid", str(pid)],
        capture_output=True,
        text=True,
        timeout=10,
        check=False,
    )


def wait_for_state(pid, expected):
    deadline = time.monotonic() + 5
    status_file = Path(f"/proc/{pid}/status")

    while time.monotonic() < deadline:
        for line in status_file.read_text().splitlines():
            if line.startswith("State:") and line.split()[1] == expected:
                return
        time.sleep(0.05)

    raise AssertionError(f"PID {pid} did not reach state {expected}")


class ProcessLifecycleTests(unittest.TestCase):
    def assert_successful_report(self, result, state):
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertIn(f"State: {state}\n", result.stdout)
        self.assertIn("[DIAGNOSTIC FINDINGS]\n", result.stdout)

    def test_zombie_finding(self):
        child_pid = os.fork()
        if child_pid == 0:
            os._exit(42)

        try:
            os.waitid(os.P_PID, child_pid, os.WEXITED | os.WNOWAIT)
            result = run_cli(child_pid)
            self.assert_successful_report(result, "Z (zombie)")
            self.assertIn("[INFO] PROCESS_ZOMBIE:", result.stdout)
            self.assertNotIn("PROCESS_STOPPED", result.stdout)
            self.assertIn("Virtual memory (KiB): Unavailable\n", result.stdout)
            self.assertIn("Resident memory (KiB): Unavailable\n", result.stdout)
            self.assertRegex(result.stdout, r"(?m)^Minor page faults: [0-9]+$")
        finally:
            waited_pid, status = os.waitpid(child_pid, 0)

        self.assertEqual(waited_pid, child_pid)
        self.assertEqual(os.waitstatus_to_exitcode(status), 42)

    def test_stopped_then_resumed(self):
        process = subprocess.Popen(["sleep", "120"])

        try:
            wait_for_state(process.pid, "S")
            initial = run_cli(process.pid)
            self.assert_successful_report(initial, "S (sleeping)")
            self.assertNotIn("PROCESS_STOPPED", initial.stdout)
            self.assertNotIn("PROCESS_ZOMBIE", initial.stdout)

            process.send_signal(signal.SIGSTOP)
            wait_for_state(process.pid, "T")
            stopped = run_cli(process.pid)
            self.assert_successful_report(stopped, "T (stopped)")
            self.assertIn("[INFO] PROCESS_STOPPED:", stopped.stdout)
            self.assertNotIn("PROCESS_ZOMBIE", stopped.stdout)

            process.send_signal(signal.SIGCONT)
            wait_for_state(process.pid, "S")
            resumed = run_cli(process.pid)
            self.assert_successful_report(resumed, "S (sleeping)")
            self.assertNotIn("PROCESS_ZOMBIE", resumed.stdout)
            self.assertNotIn("PROCESS_STOPPED", resumed.stdout)
        finally:
            if process.poll() is None:
                process.send_signal(signal.SIGCONT)
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()


if __name__ == "__main__":
    unittest.main(verbosity=2)
