# Troubleshooting

Use the tool before restarting or changing a malfunctioning service, when safe and operationally appropriate.

## Collect evidence

Identify a process through your existing service or monitoring workflow, then collect its report:

```bash
process-triage --pid 2481
```

To preserve JSON evidence with restrictive file permissions, use a private destination and a new filename:

```bash
(umask 077; set -o noclobber; process-triage --pid 2481 --format json > evidence-2481.json)
```

Replace the illustrative PID with the actual target. Review the exit code and stderr before using or sharing the resulting file; an unsuccessful collection may leave an empty redirected file. If the incident requires privileged observation, follow your organization's authorization procedures and use only the necessary access.

## Interpret common observations

| Observation | Interpretation and next investigation |
| --- | --- |
| `FD_LIMIT_NEAR` | At least 90% of finite soft-limit descriptor numbers are occupied. Review descriptor types and socket states using authorized `lsof` or `ss` observations. |
| `FD_LIMIT_REACHED` | No descriptor number is available below the observed soft limit. Correlate application logs with failed opens or accepts; verify whether utilization persists. |
| `PROCESS_ZOMBIE` | The process has exited and awaits reaping. Investigate the parent if the condition persists. A zombie is not a running workload. |
| `PROCESS_STOPPED` | The process was stopped at the observation. Confirm whether an operator or application intentionally suspended it. |
| `THREAD_UNINTERRUPTIBLE_SLEEP` | A thread was observed in D state. Examine its wait channel and relevant kernel, storage or resource-pressure evidence if persistent. D state does not prove a disk problem. |
| `CGROUP_CPU_THROTTLING_RECORDED` | A cumulative throttle counter is nonzero. Compare counter deltas over a known interval and inspect ancestor quotas before attributing latency to CPU limits. |
| `CGROUP_MEMORY_HIGH_EXCEEDED` | Observed local memory usage exceeds the high boundary. Review reclaim pressure and memory event deltas. |
| `CGROUP_MEMORY_LIMIT_REACHED` | Observed local memory usage is at or above the hard limit. Investigate memory consumption, events and applicable ancestor limits. |
| `CGROUP_OOM_KILLS_RECORDED` | OOM kills occurred in the cgroup's reported event scope. The counter alone cannot identify the victim or event time. |
| `CGROUP_TASK_LIMIT_REACHED` | The observed task count is at or above the local limit. Threads count as tasks; inspect workload creation patterns and parent limits. |
| `CGROUP_TASK_DENIALS_RECORDED` | Task limit events were recorded previously. Compare deltas and correlate with failed task creation. |

## Other evidence

### CPU and memory

CPU ticks and page faults are cumulative; a single snapshot cannot calculate instantaneous CPU utilization or fault rates. For trends, collect multiple reports and compare only the same process identity, boot and observation context.

RSS is not the same as virtual memory, proportional memory or total cgroup usage. A large virtual address space alone does not establish memory pressure.

### Sleeping threads and signals

Interruptible sleep (S) is normal for tasks waiting on an event. A wait channel describes where a task was observed, not why the application is slow. A blocked or pending signal may be part of normal application behavior. Compare thread-level evidence and application context rather than treating every blocked signal as a fault.

### Containers and cgroups

Use the PID visible in the observer's procfs. Compare namespace identifiers and PID hierarchies to determine the observation context. The tool does not enter target namespaces or provide automatic host PID discovery.

Cgroup v2 values refer to the resolved local directory. A stricter ancestor may apply a lower resource limit. Historical events may include descendants; compare the relevant event scope and deltas.

## Missing or incomplete data

- **Exit 1:** Check stderr, the target PID, process lifetime, permissions, essential utilities and procfs visibility.
- **Exit 2:** Check syntax with `process-triage --help`.
- **Unavailable / JSON null:** The kernel may not expose a field, a dependency may be absent, or access may be restricted. Do not convert null to zero.
- **Partial thread scan:** Some threads were omitted or could not be inspected. A bounded sample cannot rule out issues in unsampled threads.
- **Unresolved cgroup:** Check cgroup version, mount visibility, permissions and resolution dependencies. Migration or recreation during collection can invalidate metrics.
- **No diagnostic findings:** Continue investigating the application and environment; the report does not certify health.

Consult [runtime compatibility](compatibility.md) for dependencies and [JSON schema](json-report.md) for automation semantics.
