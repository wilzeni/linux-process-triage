#!/usr/bin/env python3
"""Exercise the CLI with isolated PATHs and an actual Linux process."""

import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


CLI = Path(__file__).resolve().parents[2] / "src" / "process-triage.sh"
TOOLS = (
    "bash", "cat", "uname", "stat", "find", "awk", "getconf",
    "date", "readlink", "realpath", "findmnt", "python3",
)


class RuntimeEnvironmentTests(unittest.TestCase):
    def setUp(self):
        self.tools = {tool: shutil.which(tool) for tool in TOOLS}
        missing = [tool for tool, path in self.tools.items() if not path]
        self.assertFalse(missing, f"The test environment requires: {', '.join(missing)}")
        self.worker = subprocess.Popen(["sleep", "120"])
        self.addCleanup(self.cleanup_worker)

    def cleanup_worker(self):
        if self.worker.poll() is None:
            self.worker.terminate()
            try:
                self.worker.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.worker.kill()
                self.worker.wait(timeout=5)

    def run_cli(self, *args, missing=(), broken_awk=False):
        # Do not modify the host PATH. Only the child gets this directory.
        with tempfile.TemporaryDirectory() as directory:
            bin_dir = Path(directory)
            for tool, path in self.tools.items():
                if tool in missing:
                    continue
                if tool == "awk" and broken_awk:
                    replacement = bin_dir / tool
                    replacement.write_text(
                        "#!/usr/bin/env bash\n"
                        "printf '123 0 0 0 0 ok\\n'\n"
                        "printf 'partial output\\n' >&2\n"
                        "exit 7\n",
                        encoding="ascii",
                    )
                    replacement.chmod(0o755)
                else:
                    (bin_dir / tool).symlink_to(path)
            environment = os.environ.copy()
            environment["PATH"] = directory
            environment["LC_ALL"] = "C"
            return subprocess.run(
                [str(CLI), *args], env=environment, capture_output=True,
                text=True, timeout=15,
            )

    def report(self, **kwargs):
        result = self.run_cli("--pid", str(self.worker.pid), "--format", "json", **kwargs)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout), result.stderr

    def test_full_dependency_set(self):
        report, errors = self.report()
        self.assertEqual(errors, "")
        self.assertEqual(report["process_identity"]["pid"], self.worker.pid)
        self.assertEqual(
            report["file_descriptors"]["open_count"],
            len(os.listdir(f"/proc/{self.worker.pid}/fd")),
        )

    def test_missing_required_dependencies(self):
        for tool in ("cat", "stat", "uname"):
            with self.subTest(tool=tool):
                result = self.run_cli("--pid", str(self.worker.pid), missing=(tool,))
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stdout, "")
                self.assertEqual(result.stderr, f"Error: Missing required dependency: {tool}\n")

    def test_help_and_version_without_runtime_dependencies(self):
        missing = tuple(tool for tool in TOOLS if tool != "bash")
        help_result = self.run_cli("--help", missing=missing)
        self.assertEqual(help_result.returncode, 0, help_result.stderr)
        self.assertIn("Usage: process-triage", help_result.stdout)
        self.assertEqual(help_result.stderr, "")
        version_result = self.run_cli("--version", missing=missing)
        self.assertEqual(version_result.returncode, 0, version_result.stderr)
        self.assertEqual(version_result.stdout, "process-triage 0.1.0-dev\n")
        self.assertEqual(version_result.stderr, "")

    def test_missing_find(self):
        report, errors = self.report(missing=("find",))
        self.assertIn("Optional dependency not found: find (", errors)
        self.assertEqual(len(errors.splitlines()), 1)
        self.assertIsNone(report["file_descriptors"]["open_count"])
        self.assertIsNotNone(report["file_descriptors"]["soft_limit"])
        self.assertIsNone(report["wait_state"]["scan_status"])
        self.assertIsNone(report["wait_state"]["sampled"])
        self.assertEqual(report["threads"], [])

    def test_missing_awk(self):
        report, errors = self.report(missing=("awk",))
        self.assertIn("Optional dependency not found: awk (", errors)
        self.assertEqual(len(errors.splitlines()), 1)
        self.assertIsNone(report["file_descriptors"]["open_count"])
        self.assertIsNone(report["file_descriptors"]["utilization_percent"])
        self.assertIsNotNone(report["file_descriptors"]["soft_limit"])
        self.assertEqual(report["wait_state"]["scan_status"], "Complete")

    def test_failing_awk_discards_partial_output(self):
        report, errors = self.report(broken_awk=True)
        self.assertEqual(errors, "")
        self.assertIsNone(report["file_descriptors"]["open_count"])
        self.assertIsNone(report["file_descriptors"]["condition"])
        self.assertFalse(any(f["code"].startswith("FD_LIMIT_") for f in report["findings"]))

    def test_missing_metadata_and_scheduling_dependencies(self):
        report, errors = self.report(missing=("date", "readlink", "getconf"))
        for tool in ("date", "readlink", "getconf"):
            self.assertIn(f"Optional dependency not found: {tool} (", errors)
        self.assertEqual(len(errors.splitlines()), 3)
        self.assertIsNone(report["metadata"]["collection_started_utc"])
        self.assertIsNone(report["metadata"]["collection_completed_utc"])
        self.assertIsNone(report["metadata"]["observer_pid_namespace"])
        self.assertIsNone(report["scheduling"]["clock_ticks_per_second"])
        self.assertIsNone(report["namespaces"]["pid"])
        self.assertEqual(report["process_identity"]["pid"], self.worker.pid)

    def test_missing_cgroup_resolver(self):
        baseline, _ = self.report()
        for tool in ("realpath", "findmnt"):
            with self.subTest(tool=tool):
                report, errors = self.report(missing=(tool,))
                self.assertIn(f"Optional dependency not found: {tool} (", errors)
                self.assertEqual(len(errors.splitlines()), 1)
                cgroup = report["cgroups"]
                if baseline["cgroups"]["collection_status"] in (
                    "Resolved", "No accessible cgroup2 mount",
                ):
                    self.assertEqual(cgroup["collection_status"], "Cgroup resolution dependencies unavailable")
                    self.assertEqual(cgroup["path"], baseline["cgroups"]["path"])
                self.assertIsNone(cgroup["cpu_usage_usec"])
                self.assertIsNone(cgroup["memory_current_bytes"])
                self.assertFalse(any(f["code"].startswith("CGROUP_") for f in report["findings"]))

    def test_text_does_not_require_python(self):
        result = self.run_cli("--pid", str(self.worker.pid), missing=("python3",))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertIn("[PROCESS IDENTITY]\n", result.stdout)
        self.assertIn(f"PID: {self.worker.pid}\n", result.stdout)

    def test_json_fails_without_python(self):
        result = self.run_cli("--pid", str(self.worker.pid), "--format", "json", missing=("python3",))
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, "Error: JSON output requires python3\n")


if __name__ == "__main__":
    unittest.main(verbosity=2)
