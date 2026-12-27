#!/usr/bin/env python3
"""Exercise cross-UID collection in an explicitly privileged test environment."""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path


CLI = Path(__file__).resolve().parents[2] / "src" / "process-triage.sh"
UNPRIVILEGED_ID = 65534

PROBE = r"""
import json
import os
import sys
from pathlib import Path

proc = Path("/proc") / sys.argv[1]

def observed(operation):
    try:
        return operation()
    except OSError:
        return None

print(json.dumps({
    "euid": os.geteuid(),
    "identity_readable": (
        observed(lambda: (proc / "stat").read_bytes()) is not None
        and observed(lambda: (proc / "status").read_bytes()) is not None
    ),
    "fd_count": observed(lambda: len(os.listdir(proc / "fd"))),
    "pid_namespace": observed(lambda: os.readlink(proc / "ns/pid")),
}))
"""


def snapshot(proc):
    fields = (proc / "stat").read_text().rsplit(") ", 1)[1].split()
    return {
        "starttime": fields[19],
        "limits": (proc / "limits").read_bytes(),
        "cgroup": (proc / "cgroup").read_bytes(),
        "descriptors": sorted(os.listdir(proc / "fd")),
    }


class PrivilegeBoundaryTests(unittest.TestCase):
    @unittest.skipUnless(
        os.environ.get("TRIAGE_TEST_PRIVILEGED") == "1",
        "Privilege boundary test requires explicit privileged opt-in",
    )
    def test_cross_uid_collection(self):
        self.assertEqual(os.geteuid(), 0, "Run the privileged suite as root")

        # Copy the standalone CLI into a root-owned, traversable temporary
        # directory. The original checkout can be private to its owner.
        with tempfile.TemporaryDirectory(prefix="triage-privilege-", dir="/tmp") as tmp:
            work = Path(tmp)
            work.chmod(0o755)
            cli = work / "process-triage"
            shutil.copyfile(CLI, cli)
            cli.chmod(0o755)

            # Use a numeric non-root UID/GID, without creating an account or
            # retaining supplementary groups. Do not pass root's environment.
            env = {
                "PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
                "LC_ALL": "C",
                "HOME": str(work),
            }
            credentials = {
                "user": UNPRIVILEGED_ID,
                "group": UNPRIVILEGED_ID,
                "extra_groups": [],
            }

            def run(args, restricted=False):
                return subprocess.run(
                    args, cwd=work, env=env, capture_output=True, timeout=15,
                    **(credentials if restricted else {}),
                )

            worker = subprocess.Popen(
                ["sleep", "120"], cwd=work, env=env,
                stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            proc = Path("/proc") / str(worker.pid)
            try:
                # Wait until the worker has entered its predictable sleep.
                deadline = time.monotonic() + 5
                while True:
                    self.assertIsNone(worker.poll(), "Target exited early")
                    fields = (proc / "stat").read_text().rsplit(") ", 1)[1].split()
                    if fields[0] == "S":
                        break
                    self.assertLess(time.monotonic(), deadline)
                    time.sleep(0.02)

                self.assertEqual(proc.stat().st_uid, 0)
                before = snapshot(proc)
                args = ["bash", str(cli), "--pid", str(worker.pid), "--format", "json"]

                # Compare with direct observations made under the same
                # credentials instead of assuming every kernel has the same
                # procfs visibility and access policy.
                probe_result = run(
                    [sys.executable, "-I", "-c", PROBE, str(worker.pid)],
                    restricted=True,
                )
                self.assertEqual(probe_result.returncode, 0, probe_result.stderr)
                probe = json.loads(probe_result.stdout)
                self.assertEqual(probe["euid"], UNPRIVILEGED_ID)

                result = run(args, restricted=True)
                if probe["identity_readable"]:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    report = json.loads(result.stdout)
                    self.assertEqual(report["metadata"]["observer_euid"], UNPRIVILEGED_ID)
                    self.assertEqual(report["process_identity"]["real_uid"], 0)
                    self.assertEqual(report["process_identity"]["pid"], worker.pid)
                    fds = report["file_descriptors"]
                    self.assertEqual(fds["open_count"], probe["fd_count"])
                    self.assertEqual(report["namespaces"]["pid"], probe["pid_namespace"])
                    if probe["fd_count"] is None:
                        for key in ("condition", "utilization_percent", "available"):
                            self.assertIsNone(fds[key])
                        self.assertFalse(any(
                            item["code"].startswith("FD_LIMIT_")
                            for item in report["findings"]
                        ))
                else:
                    self.assertEqual(result.returncode, 1, result.stderr)
                    self.assertEqual(result.stdout, b"")

                result = run(args)
                self.assertEqual(result.returncode, 0, result.stderr)
                report = json.loads(result.stdout)
                self.assertEqual(report["metadata"]["observer_euid"], 0)
                self.assertEqual(report["process_identity"]["real_uid"], 0)
                self.assertEqual(report["process_identity"]["pid"], worker.pid)
                self.assertEqual(
                    report["file_descriptors"]["open_count"],
                    len(before["descriptors"]),
                )
                self.assertEqual(report["namespaces"]["pid"], os.readlink(proc / "ns/pid"))
                self.assertEqual(snapshot(proc), before)
                self.assertIsNone(worker.poll(), "Target did not survive collection")
            finally:
                if worker.poll() is None:
                    worker.terminate()
                    try:
                        worker.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        worker.kill()
                        worker.wait(timeout=5)


if __name__ == "__main__":
    unittest.main(verbosity=2)
