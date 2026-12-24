"""Integration tests for cgroup v2 evidence and task limit findings."""

import os
import subprocess
import unittest
import uuid
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "src" / "process-triage.sh"


class ProcessCgroupTests(unittest.TestCase):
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
        self.assertIn("[CGROUPS]\n", result.stdout)
        section = result.stdout.split("[CGROUPS]\n", 1)[1].split("\n[", 1)[0]
        fields = dict(line.split(": ", 1) for line in section.splitlines() if line)
        return fields, result.stdout

    def membership(self, pid):
        return next(
            (line[3:] for line in Path(f"/proc/{pid}/cgroup").read_text().splitlines()
             if line.startswith("0::")),
            None,
        )

    def test_live_cgroup_report(self):
        worker = subprocess.Popen(["sleep", "60"])
        try:
            path = self.membership(worker.pid)
            if path is None:
                self.skipTest("cgroup v2 membership not available")

            fields, _ = self.report(worker.pid)
            self.assertIn(fields["Hierarchy mode"], ("v2", "hybrid"))
            self.assertEqual(fields["Cgroup path (reader namespace)"], path)
            self.assertEqual(fields["Cgroup collection"], "Resolved", fields)

            directory = Path(fields["Resolved directory"])
            self.assertTrue(directory.is_dir())
            for filename, label in (
                ("memory.high", "Memory high (bytes)"),
                ("memory.max", "Memory max (bytes)"),
                ("memory.swap.max", "Swap max (bytes)"),
                ("pids.max", "Tasks max"),
            ):
                try:
                    expected = (directory / filename).read_text().strip()
                except OSError:
                    expected = "Unavailable"
                self.assertEqual(fields[label], expected, label)

            cpu_max = directory / "cpu.max"
            if cpu_max.exists():
                quota, period = cpu_max.read_text().split()
                self.assertEqual(fields["CPU quota (us)"], quota)
                self.assertEqual(fields["CPU period (us)"], period)
        finally:
            worker.terminate()
            worker.wait(timeout=5)

    @unittest.skipUnless(
        os.environ.get("TRIAGE_TEST_PRIVILEGED") == "1",
        "Transient systemd service test requires explicit privileged opt-in",
    )
    def test_transient_cgroup_limits(self):
        self.assertEqual(os.geteuid(), 0, "Run privileged test as root")
        unit = f"triage-cgroup-test-{uuid.uuid4().hex[:12]}.service"
        started = False
        try:
            subprocess.run(
                [
                    "systemd-run", "--unit", unit, "--collect",
                    "--property=Type=exec",
                    "--property=CPUQuota=50%",
                    "--property=CPUQuotaPeriodSec=100ms",
                    "--property=MemoryHigh=32M",
                    "--property=MemoryMax=96M",
                    "--property=MemorySwapMax=0",
                    "--property=TasksMax=1",
                    "--property=RuntimeMaxSec=45s",
                    "/usr/bin/sleep", "45",
                ],
                capture_output=True,
                text=True,
                timeout=10,
                check=True,
            )
            started = True
            pid = int(subprocess.check_output(
                ["systemctl", "show", unit, "--property=MainPID", "--value"],
                text=True,
                timeout=5,
            ).strip())
            self.assertGreater(pid, 0)

            fields, report = self.report(pid)
            self.assertEqual(fields["Cgroup collection"], "Resolved", fields)
            self.assertEqual(fields["Cgroup path (reader namespace)"], self.membership(pid))
            self.assertEqual(fields["CPU quota (us)"], "50000")
            self.assertEqual(fields["CPU period (us)"], "100000")
            self.assertEqual(fields["Memory high (bytes)"], str(32 * 1024 * 1024))
            self.assertEqual(fields["Memory max (bytes)"], str(96 * 1024 * 1024))
            self.assertEqual(fields["Swap max (bytes)"], "0")
            self.assertEqual(fields["Tasks current"], "1")
            self.assertEqual(fields["Tasks max"], "1")
            self.assertEqual(fields["OOM kills (cumulative)"], "0")
            self.assertEqual(fields["Task limit events (cumulative)"], "0")
            self.assertIn("[WARNING] CGROUP_TASK_LIMIT_REACHED:", report)
            self.assertNotIn("CGROUP_MEMORY_LIMIT_REACHED:", report)
            self.assertNotIn("CGROUP_OOM_KILLS_RECORDED:", report)
        finally:
            if started:
                subprocess.run(
                    ["systemctl", "stop", unit],
                    capture_output=True,
                    text=True,
                    timeout=10,
                    check=True,
                )


if __name__ == "__main__":
    unittest.main(verbosity=2)
