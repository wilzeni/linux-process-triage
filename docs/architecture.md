# Architecture

Linux Process Triage is a single Bash executable with no background service. It separates collection, diagnostic evaluation and presentation so text and JSON use the same evidence.

## Collection pipeline

```text
CLI arguments and runtime checks
              |
      Capture report start
              |
   Read target PID and start time
              |
   Read procfs and cgroup evidence
              |
   Recheck target identity
              |
      Evaluate findings
              |
      Capture report end
              |
        Text or JSON
              |
            stdout
```

Fatal errors stop the pipeline before the report is rendered. Optional reads may fail independently and produce unavailable fields. The JSON encoder buffers its document before publishing it, preventing incomplete internal records from becoming a partial JSON document.

## Kernel interfaces

| Evidence | Source |
| --- | --- |
| Identity | `/proc/PID/stat`, `/proc/PID/status` |
| Scheduling | `/proc/PID/stat`, `/proc/PID/status`, `getconf CLK_TCK` |
| Memory and page faults | `/proc/PID/status`, `/proc/PID/stat` |
| File descriptors | Numeric entries in `/proc/PID/fd`, `/proc/PID/limits` |
| Wait state | `/proc/PID/wchan`, `/proc/PID/task/TID/{stat,status,wchan}` |
| Signals | `/proc/PID/status` and sampled thread status |
| Namespaces | `/proc/PID/ns/*` and `NS*` PID hierarchy fields in status |
| Cgroups | `/proc/PID/cgroup`, observer mount information and verified cgroup v2 directory |
| Metadata | Observer kernel, procfs, namespace links and UTC clock |

## Consistency model

The tool accepts a thread-group leader PID, reads its start-time field and verifies that identity again after collection. Parsing `stat` accounts for spaces, parentheses and newlines in the process name. For sampled threads, start-time checks protect against TID reuse; missing or inconsistent thread data is discarded.

These checks reduce the risk of mixing separate process lifetimes. They are not a transaction or a guarantee against every PID reuse case. An `exec` can replace the program while preserving PID and start time, and a process can change state or resources while the tool reads other files.

The result is explicitly best-effort, non-atomic evidence. The collection timestamps use the realtime UTC clock, not a monotonic interval.

## Resource semantics

- Scheduling CPU time is process-wide; priority, nice, policy, affinity and context switches describe the thread-group leader.
- Memory values are KiB and include an RSS breakdown. The kernel's procfs memory counters may be approximate. Page faults are cumulative.
- Descriptor utilization counts occupied descriptor numbers strictly below the observed soft limit. Open descriptors above a lowered limit are retained in the total but do not occupy allocatable numbers below that boundary.
- Wait and signal observations share a bounded thread sample of at most 64 entries. State scan completeness applies to the enumerated sample; tasks may change concurrently.
- Namespace links identify observed kernel namespaces. PID hierarchy values are relative to procfs visibility; they do not automatically identify a physical host PID.
- Cgroup paths are reader-relative. The collector verifies the matching cgroup v2 mount, resolves its directory and checks membership and directory identity again after reading metrics. It discards metrics when those checks fail. Local limits are not computed effective limits across ancestors.

## Findings

Findings have stable descriptive codes, an `INFO` or `WARNING` severity, and a message. They describe an observation, such as a saturated descriptor limit or a historical cgroup OOM kill counter. The collector does not infer a root cause, predict failure or take corrective action.

Zero findings means no configured finding condition was observed in the collected evidence, not that the process is healthy.

## Output contract

Text is rendered from collected values. Free-form process names, observer strings, cgroup paths and error messages escape non-printable and non-ASCII bytes as `\xHH` (two uppercase hexadecimal digits) and literal backslashes as `\\`. This keeps those fields safe to display in a terminal without changing the collected snapshot. Printable ASCII is preserved. JSON uses a fixed field mapping and NUL-delimited internal records passed to a Python standard-library encoder. Kernel strings are data, not executable code. JSON uses exact integer serialization, escaped strings and explicit nulls for unavailable or inapplicable values. Decoded JSON strings are still untrusted and consumers must escape them for their own display context.

See [JSON schema](json-report.md) for field meanings and [runtime compatibility](compatibility.md) for dependency and privilege boundaries.

## Testing

The unit suites cover parsing, unavailable evidence, races and finding boundaries. Integration fixtures exercise live processes, stopped and zombie states, memory allocation, descriptor exhaustion, thread waits and signals. Separate privileged tests exercise nested PID namespaces, resource-limited systemd cgroups, and cross-UID visibility and target integrity.

See [CI and tests](ci.md).
