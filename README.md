# Linux Process Triage

Read-only process diagnostics and evidence collection for Linux incident response.

[![CI](https://github.com/wilzeni/linux-process-triage/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/wilzeni/linux-process-triage/actions/workflows/ci.yml)

When a service becomes slow, stops responding, or approaches a resource limit, restarting it can destroy valuable diagnostic evidence. Linux Process Triage collects a process-centered report from kernel interfaces before intervention, without attaching a tracer, signaling the target, changing resource limits, or restarting a service.

It is a standalone Bash tool for infrastructure engineers, system administrators and SRE teams. It complements tools such as `ps`, `lsof`, `ss` and `strace` rather than replacing them.

## Quick start

### Install from GitHub Releases

Use a Linux system with Bash 5.0 or newer and a readable procfs. Download the `process-triage` executable and `SHA256SUMS` from the matching [GitHub release](https://github.com/wilzeni/linux-process-triage/releases) into the same directory.

Verify the download before executing or installing it:

```bash
sha256sum --check SHA256SUMS &&
chmod 0755 process-triage &&
./process-triage --version &&
./process-triage --pid "$$"
```

To make the command available system-wide:

```bash
sudo install -m 0755 process-triage /usr/local/bin/process-triage
process-triage --version
process-triage --pid "$$"
```

Collect structured evidence for automation:

```bash
process-triage --pid "$$" --format json > evidence.json
python3 -m json.tool evidence.json
```

Replace `$$` with the PID of the process to investigate. Use the PID visible in the collector's procfs context, not an arbitrary container-local PID.

No compilation, daemon or Docker image is required. Python 3 is needed only for JSON output.

### Run from source

To inspect or contribute to the source code:

```bash
git clone https://github.com/wilzeni/linux-process-triage.git
cd linux-process-triage
./src/process-triage.sh --pid "$$"
```

## What it collects

| Section | Evidence |
| --- | --- |
| Report metadata | UTC collection timestamps, tool version, observer hostname, kernel, boot ID and namespaces |
| Process identity | PID, PPID, TGID, start time, state, threads and UIDs |
| Scheduling | CPU ticks, clock rate, leader scheduling policy, priority, nice, affinity and context switches |
| Memory | Virtual and resident memory, RSS breakdown, peaks, swap and page faults |
| File descriptors | Open descriptor count, soft/hard limits, occupied and available descriptor numbers |
| Wait state | Leader wait channel and bounded thread-level state and wait-channel scan |
| Signals | Pending, blocked, ignored and caught signal masks, including sampled thread masks |
| Namespaces | PID hierarchies and namespace link identifiers |
| Cgroups | Cgroup v2 membership, CPU, memory and task limits and cumulative events |
| Findings | Explicit informational observations and warnings |

## Example

A process has occupied 7,800 of 8,192 descriptor numbers below its soft limit:

```text
[FILE DESCRIPTORS]
Open descriptors: 7800
Soft limit: 8192
Hard limit: 524288
Descriptors below soft limit: 7800
Descriptors at or above soft limit: 0
Available descriptor numbers: 392
Utilization: 95.21%
Status: WARNING

[DIAGNOSTIC FINDINGS]
[WARNING] FD_LIMIT_NEAR: At least 90% of descriptor numbers below the soft limit are occupied.
```

See the complete synthetic [text report](examples/sample-report.txt) and [JSON report](examples/sample-report.json). These examples are illustrative, not collected from a production environment.

A finding identifies an observed condition, not a confirmed root cause. For example, a warning about descriptor utilization calls for further investigation, not an automatic restart or limit increase.

## Command reference

```text
process-triage --pid PID
process-triage --pid PID --format text|json
process-triage --version
process-triage --help
```

| Exit code | Meaning |
| --- | --- |
| 0 | Report collected; optional evidence may be unavailable and findings may exist |
| 1 | Fatal environment, collection or serialization error |
| 2 | Invalid command-line arguments |

Reports go to stdout; errors and optional dependency warnings go to stderr. The JSON contract is versioned independently of the executable. See [JSON report schema](docs/json-report.md) for field semantics and automation guidance.

## Monitoring and observability integrations

Linux Process Triage complements existing monitoring,
observability and incident response workflows.

Its versioned JSON output enables automated evidence collection
in response to monitoring alerts and infrastructure incidents.

| Platform | Potential integration |
| --- | --- |
| Zabbix | Trigger diagnostic collection in response to alerts |
| Grafana | Visualize evidence through compatible data sources |
| Prometheus | Expose selected metrics through an external exporter |
| Grafana Loki | Ingest structured diagnostic reports |
| Elastic Stack | Index and correlate process evidence |
| Ansible | Automate evidence collection across Linux infrastructure |
| Kubernetes | Support process, namespace and cgroup troubleshooting |

### Event-driven incident response

    Monitoring Alert
        |
    Automation Workflow
        |
    Linux Process Triage
        |
    Structured JSON Evidence
        |
    Storage, Correlation and Incident Analysis

The tool is intended for on-demand or event-driven diagnostics,
rather than continuous high-frequency metrics collection.

Integrations require external automation, collectors, exporters
or compatible data sources. Native integrations are not included
in the initial release.

Review sensitive report fields before forwarding evidence
to external systems.

## Linux compatibility

| Distribution | Validated environment |
| --- | --- |
| Rocky Linux 9 | Native Rocky Linux 9.9 VM and Rocky Linux 9 CI container |
| Ubuntu 24.04 | Native GitHub-hosted runner |
| Debian 12 | CI container user space |
| Debian 13 | CI container user space |

The container jobs share the runner kernel. They validate distribution user-space compatibility, not each distribution's native kernel configuration.

The tool requires Bash 5.0+ and GNU-compatible utilities. Python 3 is required only for JSON output. Other Bash-based distributions may work but are not yet validated. Alpine Linux is outside the initial support scope. See [runtime compatibility](docs/compatibility.md) for precise dependencies and limitations.

## Operational considerations

- Use the minimum authorized privileges needed to observe the target. The tool never elevates privileges automatically.
- The snapshot is best effort and non-atomic. Process identity is checked before and after collection, but concurrent state changes and exec transitions remain possible.
- Thread evidence is sampled up to 64 entries; a partial scan cannot establish the absence of a condition.
- Cgroup limits describe the resolved local cgroup, not effective limits across all ancestors. Resource event counters are cumulative.
- Kernel configuration, namespace visibility and security policies may restrict evidence. Unavailable fields are not zero.
- Free-form strings in text reports and error messages escape non-printable and non-ASCII bytes and literal backslashes. JSON retains the observed values according to its documented encoding; consumers must sanitize decoded strings for their display context.
- Reports may contain sensitive host identity, resource usage, namespace identifiers and cgroup paths. Review and sanitize them before sharing.

## Documentation and development

- [Architecture](docs/architecture.md)
- [Troubleshooting guide](docs/troubleshooting.md)
- [Runtime compatibility](docs/compatibility.md)
- [JSON report schema](docs/json-report.md)
- [Continuous integration and tests](docs/ci.md)
- [Changelog](CHANGELOG.md)
- [Contributing](CONTRIBUTING.md)
- [Security policy and responsible disclosure](SECURITY.md)
- [Release engineering](docs/release.md)

## License

Released under the [MIT License](LICENSE).
