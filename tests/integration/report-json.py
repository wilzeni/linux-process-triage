#!/usr/bin/env python3
"""Validate JSON output against real process observations on Linux."""

import json
import os
import resource
import select
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "src" / "process-triage.sh"
FIXTURES = ROOT / "tests" / "fixtures"


class ReportJsonTests(unittest.TestCase):
    def run_cli(self, *args):
        return subprocess.run(
            [str(CLI), *args], capture_output=True, timeout=15,
        )

    def report(self, pid, format_first=False):
        args = ("--format", "json", "--pid", str(pid)) if format_first else (
            "--pid", str(pid), "--format", "json"
        )
        result = self.run_cli(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, b"")
        return json.loads(result.stdout)

    def cleanup_process(self, worker):
        if worker.poll() is None:
            worker.terminate()
            try:
                worker.wait(timeout=5)
            except subprocess.TimeoutExpired:
                worker.kill()
                worker.wait(timeout=5)
        for stream in (worker.stdin, worker.stdout, worker.stderr):
            if stream is not None:
                stream.close()

    def spawn_sleep(self):
        worker = subprocess.Popen(["sleep", "120"])
        self.addCleanup(self.cleanup_process, worker)
        return worker

    def test_live_json_report(self):
        worker = self.spawn_sleep()
        pid = worker.pid
        report = self.report(pid)
        self.assertEqual(report["schema_version"], 1)
        meta = report["metadata"]
        self.assertEqual(meta["report_format"], "json")
        self.assertEqual(meta["observer_euid"], os.geteuid())
        self.assertRegex(meta["collection_started_utc"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{9}Z$")
        self.assertRegex(meta["collection_completed_utc"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{9}Z$")
        identity = report["process_identity"]
        self.assertEqual(identity["pid"], pid)
        self.assertEqual(identity["tgid"], pid)
        self.assertEqual(identity["ppid"], os.getpid())
        self.assertEqual(identity["real_uid"], os.getuid())
        self.assertEqual(identity["effective_uid"], os.geteuid())
        stat = Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()
        self.assertEqual(identity["starttime_ticks"], int(stat[19]))
        self.assertEqual(report["scheduling"]["clock_ticks_per_second"], os.sysconf("SC_CLK_TCK"))
        self.assertIs(type(report["memory"]["resident_kib"]), int)
        self.assertEqual(report["file_descriptors"]["open_count"], len(os.listdir(f"/proc/{pid}/fd")))
        self.assertEqual(report["namespaces"]["pid_hierarchy"][0], pid)
        self.assertEqual(report["namespaces"]["pid"], os.readlink(f"/proc/{pid}/ns/pid"))
        self.assertIn("collection_status", report["cgroups"])
        self.assertIsInstance(report["findings"], list)

    def test_format_option_order(self):
        worker = self.spawn_sleep()
        self.assertEqual(self.report(worker.pid, format_first=True)["process_identity"]["pid"], worker.pid)

    def test_text_default_and_explicit(self):
        worker = self.spawn_sleep()
        for args in (("--pid", str(worker.pid)), ("--format", "text", "--pid", str(worker.pid))):
            result = self.run_cli(*args)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stderr, b"")
            self.assertTrue(result.stdout.startswith(b"[EVIDENCE REPORT]\n"))
            self.assertIn(b"Report format: text\n", result.stdout)
            self.assertIn(f"PID: {worker.pid}\n".encode(), result.stdout)

    def test_control_character_process_name(self):
        # The kernel allows ESC in comm. Never write the raw report to a
        # terminal, including in an assertion failure.
        code = r"""
import ctypes
import sys
libc = ctypes.CDLL(None, use_errno=True)
if libc.prctl(15, ctypes.c_char_p(b"triage\x1b[31m"), 0, 0, 0) != 0:
    raise OSError(ctypes.get_errno(), "prctl failed")
print("ready", flush=True)
sys.stdin.read()
"""
        worker = subprocess.Popen(
            [sys.executable, "-c", code],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        )
        self.addCleanup(self.cleanup_process, worker)
        readable, _, _ = select.select([worker.stdout], [], [], 5)
        self.assertTrue(readable, "Fixture did not become ready")
        self.assertEqual(worker.stdout.readline().strip(), b"ready")
        raw = Path(f"/proc/{worker.pid}/status").read_bytes()
        self.assertIn(b"Name:\ttriage\x1b[31m\n", raw)

        text = self.run_cli("--pid", str(worker.pid))
        self.assertEqual(text.returncode, 0, text.stderr)
        self.assertNotIn(b"\x1b", text.stdout)
        self.assertIn(b"Name: triage\\x1B[31m\n", text.stdout)

        structured = self.run_cli("--pid", str(worker.pid), "--format", "json")
        self.assertEqual(structured.returncode, 0, structured.stderr)
        self.assertNotIn(b"\x1b", structured.stdout)
        self.assertEqual(
            json.loads(structured.stdout)["process_identity"]["name"],
            "triage\x1b[31m",
        )

    def test_invalid_argument_diagnostics_escape_controls(self):
        payload = "bad\x1b[31m\n"
        cases = (
            (("--pid", payload), b"Error: Invalid PID: "),
            (("--pid", str(os.getpid()), "--format", payload),
             b"Error: Invalid report format: "),
        )
        for args, prefix in cases:
            with self.subTest(args=args):
                result = self.run_cli(*args)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(result.stdout, b"")
                self.assertEqual(result.stderr, prefix + b"bad\\x1B[31m\\x0A\n")

    def test_json_multithread_snapshot(self):
        with tempfile.TemporaryDirectory() as directory:
            ready = Path(directory) / "ready"
            worker = subprocess.Popen([
                sys.executable, str(FIXTURES / "process_identity_target.py"), str(ready),
            ])
            self.addCleanup(self.cleanup_process, worker)
            deadline = time.monotonic() + 5
            while not ready.exists():
                self.assertIsNone(worker.poll(), "Fixture exited unexpectedly")
                self.assertLess(time.monotonic(), deadline, "Fixture did not become ready")
                time.sleep(0.02)
            tid = int(ready.read_text().strip())
            report = self.report(worker.pid)
            self.assertEqual(report["process_identity"]["name"], "triage ) test")
            self.assertEqual(report["process_identity"]["threads"], 2)
            self.assertEqual(report["wait_state"]["scan_status"], "Complete")
            self.assertEqual(report["wait_state"]["sampled"], 2)
            threads = {entry["tid"]: entry for entry in report["threads"]}
            self.assertEqual(set(threads), {worker.pid, tid})
            self.assertIn("signal_numbers", threads[tid]["blocked_signals"])

    def test_json_fd_warning(self):
        soft, _ = resource.getrlimit(resource.RLIMIT_NOFILE)
        if soft != resource.RLIM_INFINITY and soft < 64:
            self.skipTest("FD fixture requires soft limit of at least 64")
        worker = subprocess.Popen(
            [sys.executable, "-u", str(FIXTURES / "fd_target.py")],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, bufsize=0,
        )
        self.addCleanup(self.cleanup_process, worker)

        def event():
            readable, _, _ = select.select([worker.stdout], [], [], 5)
            self.assertTrue(readable, "Fixture did not respond")
            return worker.stdout.readline().strip()

        self.assertEqual(event(), b"ready")
        worker.stdin.write(b"near\n")
        self.assertEqual(event(), b"near")
        report = self.report(worker.pid)
        fds = report["file_descriptors"]
        self.assertEqual(fds["soft_limit"], 64)
        self.assertEqual(fds["open_count"], 59)
        self.assertEqual(fds["utilization_percent"], 92.19)
        self.assertEqual(fds["condition"], "near")
        self.assertIn(("FD_LIMIT_NEAR", "WARNING"), {
            (finding["code"], finding["severity"]) for finding in report["findings"]
        })

    def test_json_zombie(self):
        pid = os.fork()
        if pid == 0:
            os._exit(0)
        try:
            os.waitid(os.P_PID, pid, os.WEXITED | os.WNOWAIT)
            report = self.report(pid)
            self.assertEqual(report["process_identity"]["state_code"], "Z")
            self.assertIsNone(report["memory"]["resident_kib"])
            self.assertIn(("PROCESS_ZOMBIE", "INFO"), {
                (finding["code"], finding["severity"]) for finding in report["findings"]
            })
        finally:
            os.waitpid(pid, 0)

    def test_invalid_cli_arguments(self):
        for args in (
            ("--pid", "0", "--format", "json"),
            ("--pid", "1", "--format", "xml"),
            ("--pid", "1", "--format"),
            ("--format", "json"),
            ("--pid", "1", "--pid", "2"),
            ("--pid", "1", "--format", "text", "--format", "json"),
            ("--pid", "1", "--unknown"),
        ):
            with self.subTest(args=args):
                result = self.run_cli(*args)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(result.stdout, b"")
                self.assertTrue(result.stderr)

    def test_nonexistent_pid_no_json(self):
        result = self.run_cli("--pid", "999999999", "--format", "json")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"")
        self.assertIn(b"Error:", result.stderr)

    def test_missing_python_dependency(self):
        # Override only the dependency probe, never modify the host PATH or files.
        result = subprocess.run(
            ["bash", "-c", 'source "$1"; command() { return 1; }; main --pid 1 --format json',
             "fixture", str(CLI)],
            capture_output=True, timeout=15,
        )
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"")
        self.assertIn(b"JSON output requires python3", result.stderr)

    def test_help_documents_json(self):
        result = self.run_cli("--help")
        self.assertEqual(result.returncode, 0)
        self.assertIn(b"--format text|json", result.stdout)
        self.assertEqual(result.stderr, b"")


if __name__ == "__main__":
    unittest.main(verbosity=2)
