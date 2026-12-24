#!/usr/bin/env python3
"""Validate environment checks without changing the host or its dependencies."""

import subprocess
import unittest
from pathlib import Path


CLI = Path(__file__).resolve().parents[2] / "src" / "process-triage.sh"

FIXTURE = r"""
source "$1"
set -euo pipefail
scenario=$2

runtime_has_command() {
    case "$scenario:$1" in
        missing_cat:cat|missing_uname:uname|missing_stat:stat|\
        missing_find:find|missing_awk:awk|missing_getconf:getconf|\
        missing_date:date|missing_readlink:readlink|\
        missing_realpath:realpath|missing_findmnt:findmnt|\
        cgroup_dependency:realpath|missing_python:python3)
            return 1 ;;
        missing_many:find|missing_many:awk|missing_many:date)
            return 1 ;;
        invalid_options:*) return 1 ;;
    esac
    return 0
}

read_runtime_system() {
    case "$scenario" in
        other_system) printf 'FreeBSD\n' ;;
        uname_failed) return 1 ;;
        *) printf 'Linux\n' ;;
    esac
}

read_runtime_procfs_type() {
    case "$scenario" in
        fake_proc) printf 'tmpfs\n' ;;
        stat_failed) return 1 ;;
        *) printf 'proc\n' ;;
    esac
}

runtime_procfs_readable() {
    [[ $scenario != unreadable_proc ]]
}

case "$scenario" in
    bash4) require_supported_bash 4 ;;
    bash5) require_supported_bash 5 ;;
    bash6) require_supported_bash 6 ;;
    missing_python)
        main --pid 123 --format json ;;
    invalid_options)
        main --pid 0 --format json ;;
    cgroup_dependency)
        read_process_cgroup() { printf '0::/test.slice\n'; }
        resolve_cgroup_v2_mount() { fail 1 "Unexpected cgroup resolution"; }
        declare -A metrics=()
        collect_cgroup_metrics 123 metrics
        printf '%s\n' "${metrics[mode]}" "${metrics[path]}" "${metrics[status]}"
        ;;
    *)
        validate_runtime_environment ;;
esac
"""


class RuntimeEnvironmentUnitTests(unittest.TestCase):
    def invoke(self, scenario):
        return subprocess.run(
            ["bash", "-c", FIXTURE, "fixture", str(CLI), scenario],
            capture_output=True, text=True, timeout=10,
        )

    def assert_failure(self, scenario, message, code=1):
        result = self.invoke(scenario)
        self.assertEqual(result.returncode, code, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, f"Error: {message}\n")

    def test_healthy_environment(self):
        result = self.invoke("healthy")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertEqual(result.stderr, "")

    def test_unsupported_bash(self):
        self.assert_failure("bash4", "Bash 5.0 or newer is required")

    def test_supported_bash_versions(self):
        for scenario in ("bash5", "bash6"):
            with self.subTest(scenario=scenario):
                result = self.invoke(scenario)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertEqual(result.stderr, "")

    def test_missing_required_commands(self):
        for dependency in ("cat", "uname", "stat"):
            with self.subTest(dependency=dependency):
                self.assert_failure(f"missing_{dependency}", f"Missing required dependency: {dependency}")

    def test_non_linux_system(self):
        self.assert_failure("other_system", "A Linux environment is required")

    def test_uname_failure(self):
        self.assert_failure("uname_failed", "A Linux environment is required")

    def test_non_procfs_directory(self):
        self.assert_failure("fake_proc", "Unable to verify a procfs mount at /proc")

    def test_procfs_verification_failure(self):
        self.assert_failure("stat_failed", "Unable to verify a procfs mount at /proc")

    def test_unreadable_procfs(self):
        self.assert_failure("unreadable_proc", "Observer process information is not readable in /proc")

    def test_optional_dependencies_warn(self):
        for dependency in ("find", "awk", "getconf", "date", "readlink", "realpath", "findmnt"):
            with self.subTest(dependency=dependency):
                result = self.invoke(f"missing_{dependency}")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, "")
                self.assertEqual(len(result.stderr.splitlines()), 1)
                self.assertTrue(result.stderr.startswith(f"Warning: Optional dependency not found: {dependency} ("))

    def test_multiple_optional_warnings(self):
        result = self.invoke("missing_many")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "")
        self.assertEqual(len(result.stderr.splitlines()), 3)
        for dependency in ("find", "awk", "date"):
            self.assertIn(f"Optional dependency not found: {dependency} (", result.stderr)

    def test_json_requires_python(self):
        self.assert_failure("missing_python", "JSON output requires python3")

    def test_invalid_arguments_precede_environment_check(self):
        self.assert_failure("invalid_options", "Invalid PID: 0", code=2)

    def test_cgroup_membership_retained_without_resolver(self):
        result = self.invoke("cgroup_dependency")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertEqual(result.stdout, "v2\n/test.slice\nCgroup resolution dependencies unavailable\n")


if __name__ == "__main__":
    unittest.main(verbosity=2)
