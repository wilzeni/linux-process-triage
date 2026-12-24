#!/usr/bin/env python3
"""Exercise the JSON renderer with controlled, kernel-independent snapshots."""

import json
import subprocess
import unittest
from pathlib import Path


CLI = Path(__file__).resolve().parents[2] / "src" / "process-triage.sh"

FIXTURE = r"""
source "$1"
set -euo pipefail
scenario=$2

declare -A metadata=([version]=0.1.0-dev [format]=json [observer_euid]=0)
declare -A identity=([name]=$'quote"\\tab\tline\ncaf\303\251' [pid]=123
    [ppid]=0 [tgid]=123 [starttime]=18446744073709551615 [threads]=2
    [real_uid]=0 [effective_uid]=0 [state]='S (sleeping)' [state_code]=S)
declare -A scheduling=([nice]=-10 [priority]=10 [clock_ticks]=100 [voluntary]=0
    [allowed_cpus]=0-3)
declare -A memory=([resident_kib]=512 [swap_kib]=0 [minor_faults]=18446744073709551615)
declare -A descriptors=([open_count]=59 [soft_limit]=64 [hard_limit]=unlimited
    [below_limit]=59 [above_limit]=0 [available]=5 [utilization]=92.19 [condition]=near)
declare -A wait_metrics=([leader_state]=S [leader_wchan]='Not reported'
    [scan]=Partial [sample_limit]=64 [enumerated]=2 [sampled]=1 [unavailable]=1
    [omitted]=0 [d_count]=0)
declare -A signals=([queued]=0 [queue_limit]=100 [leader_pending]=0000000000000000
    [shared_pending]=8000000000000000 [leader_blocked]=0000000000000200)
declare -A namespaces=([NSpid]='123 2 1' [NStgid]='123 2 1'
    [NSpgid]='123 0' [levels]=3 [inner_pid]=1 [pid]='pid:[4026532190]')
declare -A cgroups=([mode]=v2 [status]=Resolved [path]='/a/"quoted"\path'
    [cpu_quota]=max [cpu_period]=100000 [memory.current]=0 [memory.max]=max
    [memory_event_oom_kill]=18446744073709551615 [pids.max]=32)
declare -a thread_rows=('123|S|Not reported|0000000000000000|0000000000000200'
    '124|Unavailable|Unavailable|Unavailable|Unavailable')
declare -a findings=(FD_LIMIT_NEAR CGROUP_OOM_KILLS_RECORDED)

case "$scenario" in
    empty)
        identity[name]=''
        thread_rows=()
        findings=()
        ;;
    literal) identity[name]=Unavailable ;;
    invalid_utf8) identity[name]=$'bad\377byte' ;;
    invalid_fields)
        memory[resident_kib]=oops
        descriptors[utilization]=101.00
        signals[leader_pending]=invalid
        namespaces[NSpid]='123 bad'
        ;;
    unlimited)
        descriptors=([open_count]=3 [soft_limit]=unlimited [hard_limit]=unlimited)
        ;;
    missing)
        cgroups=([mode]=Unavailable [status]='Membership changed during collection')
        wait_metrics=([scan]=Unavailable [sample_limit]=64)
        thread_rows=()
        ;;
    broken_encoder)
        encode_json_stream() { cat >/dev/null; printf '{"partial":'; return 1; }
        ;;
    broken_emitter)
        emit_json_snapshot() { printf '%s\0' end '' '' ''; return 1; }
        ;;
    truncated)
        emit_json_snapshot() { printf '%s\0' metadata tool_version text; }
        ;;
    duplicate)
        emit_json_snapshot() {
            printf '%s\0' memory swap_kib integer 0 memory swap_kib integer 1 end '' '' ''
        }
        ;;
esac

render_json_report metadata identity scheduling memory descriptors wait_metrics \
    signals namespaces cgroups thread_rows findings
"""


class ReportJsonUnitTests(unittest.TestCase):
    def invoke(self, scenario="valid"):
        return subprocess.run(
            ["bash", "-c", FIXTURE, "fixture", str(CLI), scenario],
            capture_output=True, timeout=15,
        )

    def report(self, scenario="valid"):
        result = self.invoke(scenario)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, b"")
        self.assertTrue(result.stdout.endswith(b"\n"))
        return json.loads(result.stdout)

    def test_schema_and_objects(self):
        report = self.report()
        self.assertEqual(report["schema_version"], 1)
        self.assertEqual(set(report), {
            "schema_version", "metadata", "process_identity", "scheduling",
            "memory", "file_descriptors", "wait_state", "signals",
            "namespaces", "cgroups", "threads", "findings",
        })
        self.assertEqual(report["metadata"]["tool_version"], "0.1.0-dev")
        self.assertEqual(report["metadata"]["report_format"], "json")
        self.assertEqual(report["metadata"]["snapshot_consistency"], "best_effort_non_atomic")

    def test_escaping_and_unicode(self):
        self.assertEqual(self.report()["process_identity"]["name"], 'quote"\\tab\tline\ncaf\u00e9')
        self.assertEqual(self.report()["cgroups"]["path"], '/a/"quoted"\\path')

    def test_invalid_utf8(self):
        self.assertEqual(self.report("invalid_utf8")["process_identity"]["name"], "bad\ufffdbyte")

    def test_literal_unavailable_name(self):
        self.assertEqual(self.report("literal")["process_identity"]["name"], "Unavailable")

    def test_empty_name_and_arrays(self):
        report = self.report("empty")
        self.assertEqual(report["process_identity"]["name"], "")
        self.assertEqual(report["threads"], [])
        self.assertEqual(report["findings"], [])

    def test_exact_large_integers(self):
        report = self.report()
        expected = 18446744073709551615
        for value in (report["process_identity"]["starttime_ticks"],
                      report["memory"]["minor_faults"], report["cgroups"]["oom_kills"]):
            self.assertIs(type(value), int)
            self.assertEqual(value, expected)

    def test_zero_and_missing(self):
        report = self.report()
        self.assertIs(type(report["process_identity"]["ppid"]), int)
        self.assertEqual(report["process_identity"]["ppid"], 0)
        self.assertEqual(report["memory"]["swap_kib"], 0)
        self.assertIsNone(report["memory"]["virtual_kib"])
        self.assertIsNone(report["metadata"]["boot_id"])
        self.assertIsNone(report["scheduling"]["involuntary_context_switches"])

    def test_signed_priority(self):
        self.assertEqual(self.report()["scheduling"]["nice"], -10)

    def test_fd_pressure(self):
        fds = self.report()["file_descriptors"]
        self.assertEqual(fds["soft_limit"], 64)
        self.assertEqual(fds["hard_limit"], "unlimited")
        self.assertEqual(fds["available"], 5)
        self.assertEqual(fds["utilization_percent"], 92.19)
        self.assertEqual(fds["condition"], "near")

    def test_unlimited_limits(self):
        fds = self.report("unlimited")["file_descriptors"]
        self.assertEqual(fds["soft_limit"], "unlimited")
        self.assertEqual(fds["open_count"], 3)
        self.assertIsNone(fds["available"])
        self.assertIsNone(fds["utilization_percent"])

    def test_signal_masks(self):
        signals = self.report()["signals"]
        self.assertEqual(signals["leader_pending"], {"mask": "0000000000000000", "signal_numbers": []})
        self.assertEqual(signals["shared_pending"], {"mask": "8000000000000000", "signal_numbers": [64]})
        self.assertEqual(signals["leader_blocked"]["signal_numbers"], [10])
        self.assertIsNone(signals["caught"])

    def test_threads_and_wait_channels(self):
        report = self.report()
        self.assertEqual(report["wait_state"]["scan_status"], "Partial")
        leader, worker = report["threads"]
        self.assertEqual(leader["tid"], 123)
        self.assertEqual(leader["wait_channel"], {"status": "not_reported", "symbol": None})
        self.assertEqual(leader["blocked_signals"]["signal_numbers"], [10])
        self.assertEqual(worker["tid"], 124)
        self.assertIsNone(worker["state_code"])
        self.assertEqual(worker["wait_channel"], {"status": "unavailable", "symbol": None})
        self.assertIsNone(worker["pending_signals"])

    def test_pid_hierarchies(self):
        ns = self.report()["namespaces"]
        self.assertEqual(ns["pid_hierarchy"], [123, 2, 1])
        self.assertEqual(ns["process_group_hierarchy"], [123, 0])
        self.assertIsNone(ns["session_hierarchy"])
        self.assertEqual(ns["innermost_pid"], 1)

    def test_cgroup_limits(self):
        cg = self.report()["cgroups"]
        self.assertEqual(cg["cpu_quota_usec"], "unlimited")
        self.assertEqual(cg["memory_max_bytes"], "unlimited")
        self.assertEqual(cg["memory_current_bytes"], 0)
        self.assertEqual(cg["tasks_max"], 32)
        self.assertIsNone(cg["memory_high_bytes"])

    def test_findings(self):
        findings = self.report()["findings"]
        self.assertEqual([f["code"] for f in findings], ["FD_LIMIT_NEAR", "CGROUP_OOM_KILLS_RECORDED"])
        self.assertEqual([f["severity"] for f in findings], ["WARNING", "INFO"])
        self.assertIn("90%", findings[0]["message"])

    def test_invalid_optional_fields(self):
        report = self.report("invalid_fields")
        self.assertIsNone(report["memory"]["resident_kib"])
        self.assertIsNone(report["file_descriptors"]["utilization_percent"])
        self.assertIsNone(report["signals"]["leader_pending"])
        self.assertIsNone(report["namespaces"]["pid_hierarchy"])

    def test_missing_collections_preserve_keys(self):
        report = self.report("missing")
        self.assertIsNone(report["cgroups"]["hierarchy_mode"])
        self.assertEqual(report["cgroups"]["collection_status"], "Membership changed during collection")
        self.assertIsNone(report["cgroups"]["cpu_usage_usec"])
        self.assertIsNone(report["wait_state"]["scan_status"])
        self.assertIsNone(report["wait_state"]["enumerated"])
        self.assertEqual(report["threads"], [])

    def assert_failed_serialization(self, scenario):
        result = self.invoke(scenario)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertEqual(result.stdout, b"")
        self.assertIn(b"Unable to serialize JSON report", result.stderr)

    def test_broken_encoder(self):
        self.assert_failed_serialization("broken_encoder")

    def test_broken_emitter(self):
        self.assert_failed_serialization("broken_emitter")

    def test_truncated_stream(self):
        self.assert_failed_serialization("truncated")

    def test_duplicate_fields(self):
        self.assert_failed_serialization("duplicate")


if __name__ == "__main__":
    unittest.main(verbosity=2)
