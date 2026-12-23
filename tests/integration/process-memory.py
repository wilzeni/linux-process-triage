"""Integration tests for process memory reporting on Linux."""

import mmap
import os
import subprocess
import unittest
from pathlib import Path


CLI = Path(__file__).resolve().parents[2] / "src" / "process-triage.sh"

MEMORY_FIELDS = (
    "Virtual memory (KiB)",
    "Resident memory (KiB)",
    "Peak virtual memory (KiB)",
    "Peak resident memory (KiB)",
    "Anonymous resident memory (KiB)",
    "File-backed resident memory (KiB)",
    "Shmem resident memory (KiB)",
    "Anonymous private swap (KiB)",
    "Minor page faults",
    "Major page faults",
)


class ProcessMemoryTests(unittest.TestCase):
    def report_memory(self):
        result = subprocess.run(
            [str(CLI), "--pid", str(os.getpid())],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        self.assertIn("[MEMORY]\n", result.stdout)

        memory_section = result.stdout.split("[MEMORY]\n", 1)[1]
        memory_section = memory_section.split("\n[", 1)[0]
        fields = dict(line.split(": ", 1) for line in
                      memory_section.splitlines() if line)

        for key in MEMORY_FIELDS:
            self.assertIn(key, fields)
            self.assertRegex(fields[key], r"^[0-9]+$")

        return {key: int(fields[key]) for key in MEMORY_FIELDS}

    def test_live_memory_fields(self):
        fields = self.report_memory()
        self.assertGreater(fields["Virtual memory (KiB)"], 0)
        self.assertGreater(fields["Resident memory (KiB)"], 0)

    def test_demand_paging(self):
        size = 16 * 1024 * 1024
        size_kib = size // 1024
        # Leave headroom for approximate RSS accounting and Python allocations.
        minimum_delta = size_kib * 3 // 4
        page_size = os.sysconf("SC_PAGE_SIZE")
        before = self.report_memory()

        with mmap.mmap(
            -1,
            size,
            flags=mmap.MAP_PRIVATE | mmap.MAP_ANONYMOUS,
            prot=mmap.PROT_READ | mmap.PROT_WRITE,
        ) as region:
            mapped = self.report_memory()
            self.assertGreaterEqual(
                mapped["Virtual memory (KiB)"] - before["Virtual memory (KiB)"],
                minimum_delta,
            )

            for offset in range(0, size, page_size):
                region[offset] = 1

            touched = self.report_memory()
            self.assertGreaterEqual(
                touched["Anonymous resident memory (KiB)"]
                - mapped["Anonymous resident memory (KiB)"],
                minimum_delta,
            )
            # THP changes fault granularity, so do not assert a fixed count.
            self.assertGreater(
                touched["Minor page faults"], mapped["Minor page faults"]
            )

        released = self.report_memory()
        self.assertGreaterEqual(
            touched["Virtual memory (KiB)"] - released["Virtual memory (KiB)"],
            minimum_delta,
        )
        self.assertGreaterEqual(
            touched["Anonymous resident memory (KiB)"]
            - released["Anonymous resident memory (KiB)"],
            minimum_delta,
        )


if __name__ == "__main__":
    unittest.main(verbosity=2)
