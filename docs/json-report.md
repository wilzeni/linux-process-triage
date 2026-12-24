# JSON report schema

Use `process-triage --pid PID --format json` to write one JSON document to stdout.
`--format text` and the default invocation retain the human-readable report.
JSON output requires `python3` and its standard library; text output does not.
Both formats use the same identity-checked process snapshot and findings.

```sh
./src/process-triage.sh --pid "$$" --format json > evidence.json
python3 -m json.tool evidence.json
```

## Compatibility and value conventions

- `schema_version` is the integer `1`. It versions the JSON contract independently of the tool version (`metadata.tool_version`).
- Integers are emitted as exact decimal JSON numbers, including 64-bit kernel counters. Consumers using IEEE-754 double precision alone can lose precision for values above 2^53.
- `null` means unavailable, or not applicable where a calculation depends on a finite nonzero limit; `0` is an observed zero. The literal `"unlimited"` normalizes an unlimited resource limit (`unlimited` or `max` in the kernel interfaces).
- Process names and paths are escaped by the JSON encoder. Invalid UTF-8 bytes are replaced with U+FFFD; the tool does not claim byte-for-byte preservation of arbitrary Linux names.
- A signal mask is either `null` or an object with `mask` (16 lowercase hexadecimal digits) and `signal_numbers` (ascending integer signal numbers). An observed zero mask has an empty list.
- A wait channel is an object with `status` (`reported`, `not_reported`, or `unavailable`) and `symbol` (string or null). `not_reported` does not establish that a task is running.
- `threads` and `findings` are arrays; empty means that no corresponding rows or findings were emitted. Consult `wait_state.scan_status` and counts before interpreting an empty thread array as complete evidence.
- Exit code `0` indicates a report was collected, not that all optional fields are available or that the process is healthy. Exit code `1` denotes a failed collection or serialization (including a missing JSON dependency); exit code `2` denotes invalid arguments. Fatal errors go to stderr with no report on stdout. Successful reports may emit optional dependency warnings on stderr; see [runtime compatibility](compatibility.md).

## Top-level sections

| Field | Contents |
| --- | --- |
| `schema_version` | JSON schema version |
| `metadata` | Tool version, collection timestamps (UTC), observed boot ID, observer identity and namespaces, consistency statement |
| `process_identity` | Name, PID, PPID, TGID, start time, state, thread count, UIDs |
| `scheduling` | CPU ticks, clock rate, leader priority, nice, policy, context switches and CPU affinity |
| `memory` | KiB memory measurements and cumulative page fault counts |
| `file_descriptors` | Counts, limits and utilization below the soft limit |
| `wait_state` | Leader wait channel and bounded thread scan summary |
| `signals` | Real UID queued signal count, process queue limit and signal masks |
| `namespaces` | Numeric PID hierarchies and observed namespace link identifiers |
| `cgroups` | Reader-relative cgroup membership, local v2 limits and cumulative counters |
| `threads` | Sampled TID, state code, wait channel and pending/blocked masks |
| `findings` | Objects containing `code`, `severity` and `message` |

## Interpretation

`metadata.snapshot_consistency` is `best_effort_non_atomic`. The timestamps are realtime UTC values, not a monotonic measurement. PID namespaces identify the observer and target contexts; they do not imply visibility into the physical host. PID hierarchies start in the namespace associated with the procfs mount.

`file_descriptors.condition` is `ok`, `near`, `reached`, or null. `utilization_percent` measures occupied descriptor numbers below the soft limit, rather than all open descriptors divided by that limit. A null percentage is expected for zero or unlimited soft limits.

`wait_state.scan_status` is `Complete`, `Partial`, or null. `threads` contains at most `sample_limit` rows, including unavailable entries when observed. Signal numbers preserve kernel bit positions; human-readable signal names remain in text output.

Scheduling CPU ticks are process-wide; nice, priority, policy, affinity and context switch values describe the thread-group leader. Memory sizes are KiB, cgroup memory values are bytes and cgroup CPU times use microseconds (`_usec`). CPU periods, throttle counts, memory event counts and task limit events are cumulative, not rates.

Cgroup limits describe the resolved local cgroup, not the effective limit across its ancestors. `cgroups.collection_status` retains a reason when resolution or membership verification fails. Findings describe observations and recommendations, not confirmed root causes.
