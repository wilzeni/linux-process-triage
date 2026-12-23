"""Integration tests for namespace handles and PID mappings on Linux."""

import json
import os
import select
import subprocess
import sys
import unittest
from contextlib import contextmanager
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "src" / "process-triage.sh"
FIXTURE = ROOT / "tests" / "fixtures" / "namespace_target.py"
NAMESPACES = (
    "pid", "pid_for_children", "mnt", "net", "uts", "ipc",
    "user", "cgroup", "time", "time_for_children",
)
UNSHARE = ["unshare", "--pid", "--fork", "--mount-proc", "--kill-child"]


class ProcessNamespaceTests(unittest.TestCase):
    @contextmanager
    def target(self, prefix=()):
        worker = subprocess.Popen(
            [*prefix, sys.executable, "-u", str(FIXTURE)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            bufsize=0,
        )
        try:
            readable, _, _ = select.select([worker.stdout], [], [], 5)
            self.assertTrue(readable, "Namespace fixture did not respond")
            line = worker.stdout.readline()
            self.assertTrue(line, "Namespace fixture exited unexpectedly")
            yield worker, json.loads(line)
            worker.stdin.write(b"1")
            self.assertEqual(worker.wait(timeout=5), 0)
        finally:
            if worker.poll() is None:
                worker.kill()
                worker.wait(timeout=5)
            worker.stdin.close()
            worker.stdout.close()

    def report(self, pid):
        result = subprocess.run(
            [str(CLI), "--pid", str(pid)],
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertIn("[NAMESPACES]\n", result.stdout)
        section = result.stdout.split("[NAMESPACES]\n", 1)[1]
        section = section.split("\n[", 1)[0]
        return dict(line.split(": ", 1) for line in section.splitlines() if line)

    def read_status(self, pid):
        return dict(
            line.split(":", 1)
            for line in Path(f"/proc/{pid}/status").read_text().splitlines()
            if ":" in line
        )

    def read_namespace(self, pid, name):
        try:
            return os.readlink(f"/proc/{pid}/ns/{name}") or "Unavailable"
        except OSError:
            return "Unavailable"

    def assert_procfs_fields(self, pid, report):
        status = self.read_status(pid)
        for key, label in (
            ("NSpid", "PID hierarchy (NSpid)"),
            ("NStgid", "TGID hierarchy (NStgid)"),
            ("NSpgid", "Process group hierarchy (NSpgid)"),
            ("NSsid", "Session hierarchy (NSsid)"),
        ):
            expected = " ".join(status.get(key, "").split()) or "Unavailable"
            self.assertEqual(report[label], expected, label)

        ids = status.get("NSpid", "").split()
        self.assertEqual(
            report["Visible PID namespace levels"],
            str(len(ids)) if ids else "Unavailable",
        )
        self.assertEqual(
            report["Innermost PID (NSpid)"],
            ids[-1] if ids else "Unavailable",
        )

        for name in NAMESPACES:
            self.assertEqual(report[name], self.read_namespace(pid, name), name)

    def child_pid(self, pid):
        children = Path(f"/proc/{pid}/task/{pid}/children").read_text().split()
        self.assertEqual(len(children), 1)
        return int(children[0])

    def test_live_namespace_report(self):
        with self.target() as (worker, inside):
            report = self.report(worker.pid)
            self.assert_procfs_fields(worker.pid, report)
            self.assertEqual(report["pid"], inside["namespace"])
            self.assertEqual(report["Innermost PID (NSpid)"], str(inside["pid"]))

    @unittest.skipUnless(
        os.environ.get("TRIAGE_TEST_PRIVILEGED") == "1",
        "Nested PID namespace test requires explicit privileged opt-in",
    )
    def test_nested_pid_namespaces(self):
        self.assertEqual(os.geteuid(), 0, "Run privileged test as root")
        with self.target(UNSHARE + UNSHARE) as (worker, inside):
            first_pid = self.child_pid(worker.pid)
            second_pid = self.child_pid(first_pid)
            outer = self.report(worker.pid)
            middle = self.report(first_pid)
            inner = self.report(second_pid)

            for pid, report in (
                (worker.pid, outer),
                (first_pid, middle),
                (second_pid, inner),
            ):
                self.assert_procfs_fields(pid, report)

            self.assertEqual(outer["Visible PID namespace levels"], "1")
            self.assertEqual(middle["Visible PID namespace levels"], "2")
            self.assertEqual(inner["Visible PID namespace levels"], "3")
            self.assertEqual(middle["Innermost PID (NSpid)"], "1")
            self.assertEqual(inner["Innermost PID (NSpid)"], "1")
            self.assertEqual(inside["pid"], 1)
            self.assertEqual(inner["pid"], inside["namespace"])
            self.assertNotEqual(outer["pid"], middle["pid"])
            self.assertNotEqual(middle["pid"], inner["pid"])
            self.assertEqual(outer["pid_for_children"], middle["pid"])
            self.assertEqual(middle["pid_for_children"], inner["pid"])
            self.assertEqual(inner["pid_for_children"], inner["pid"])
            self.assertEqual(outer["net"], middle["net"])
            self.assertEqual(middle["net"], inner["net"])


if __name__ == "__main__":
    unittest.main(verbosity=2)
