"""Integration tests for wait channels and thread state reporting."""

import json
import re
import select
import socket
import subprocess
import sys
import time
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "src" / "process-triage.sh"
FIXTURE = ROOT / "tests" / "fixtures" / "wait_target.py"


class ProcessWaitTests(unittest.TestCase):
    def wait_until_sleeping(self, pid, tids):
        deadline = time.monotonic() + 5

        while time.monotonic() < deadline:
            states = []
            for tid in tids:
                path = Path(f"/proc/{pid}/task/{tid}/status")
                state = next(line.split()[1] for line in path.read_text().splitlines()
                             if line.startswith("State:"))
                states.append(state)
            if all(state == "S" for state in states):
                return
            time.sleep(0.02)

        self.fail("Wait fixture did not reach interruptible sleep")

    def test_multithread_wait_report(self):
        parent_socket, child_socket = socket.socketpair()
        with parent_socket, child_socket:
            worker = subprocess.Popen(
                [sys.executable, "-u", str(FIXTURE), str(child_socket.fileno())],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                pass_fds=(child_socket.fileno(),),
            )
            child_socket.close()
            try:
                ready, _, _ = select.select([worker.stdout], [], [], 5)
                self.assertTrue(ready, "Fixture did not respond")
                tids = json.loads(worker.stdout.readline())
                self.assertEqual(tids["leader"], worker.pid)
                self.assertEqual(len(set(tids.values())), 3)
                self.wait_until_sleeping(worker.pid, tids.values())

                result = subprocess.run(
                    [str(CLI), "--pid", str(worker.pid)],
                    capture_output=True,
                    text=True,
                    timeout=10,
                    check=False,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stderr, "")
                self.assertIn("[WAIT STATE]\n", result.stdout)
                self.assertIn("Leader state: S\n", result.stdout)
                self.assertIn("Thread state scan: Complete\n", result.stdout)
                self.assertIn("Thread entries enumerated: 3\n", result.stdout)
                self.assertIn("Threads sampled: 3\n", result.stdout)
                self.assertIn("Threads omitted: 0\n", result.stdout)
                self.assertIn("Sampled threads in D state: 0\n", result.stdout)

                for tid in tids.values():
                    match = re.search(
                        rf"(?m)^Thread {tid}: S \| (.+)$", result.stdout
                    )
                    self.assertIsNotNone(match, result.stdout)
                    channel = match.group(1)
                    # Symbol names and visibility differ by kernel and permissions.
                    self.assertRegex(channel, r"^(Unavailable|Not reported|[a-zA-Z0-9_.$-]+)$")

                self.assertNotIn("THREAD_UNINTERRUPTIBLE_SLEEP", result.stdout)
                worker.stdin.write(b"X")
                worker.stdin.flush()
                parent_socket.sendall(b"X")
                self.assertEqual(worker.wait(timeout=5), 0)
            finally:
                if worker.poll() is None:
                    worker.kill()
                    worker.wait(timeout=5)
                worker.stdin.close()
                worker.stdout.close()


if __name__ == "__main__":
    unittest.main(verbosity=2)
