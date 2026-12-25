# Runtime compatibility

Linux Process Triage is a standalone Bash script. It does not require systemd, a container runtime, a package manager, or compilation.

## Support policy

- Linux with a procfs filesystem mounted at `/proc`, and readable `/proc/self/stat` and `/proc/self/status`.
- Bash 5.0 or newer. Invoke the script directly or with Bash, not `sh`.
- GNU-compatible system utilities with the command options listed below.
- Python 3 (standard library only) for `--format json`; text output has no Python dependency.

The initial validated environments are Rocky Linux 9.9 (native x86_64 VM, Bash 5.1), Ubuntu 24.04 (native CI runner), and Debian 12, Debian 13 and Rocky Linux 9 (CI containers). The container jobs validate distribution user space against the runner kernel; they do not validate each distribution's native kernel configuration. See the [CI matrix](ci.md) for details.

Other Bash-based distributions may work but are not claimed as tested. Bash 5.0 is the minimum runtime requirement, not a claim that every Bash release has been tested. Alpine Linux is outside the initial support scope.

## Runtime dependencies

| Command | Required for | If missing |
| --- | --- | --- |
| `bash` | Interpreter (5.0+) | Cannot collect a report |
| `/usr/bin/env` | Direct execution through the shebang | Invoke explicitly with Bash if unavailable |
| `cat` | Reading process and kernel evidence | Collection fails |
| `uname` | Linux verification and observer metadata | Collection fails |
| `stat` | Procfs verification and cgroup filesystem checks | Collection fails |
| `find` | Descriptor and thread enumeration (`-printf`) | Counts and thread scan unavailable |
| `awk` | Descriptor counts and utilization | Descriptor metrics unavailable; limits retained when readable |
| `getconf` | `CLK_TCK` | Clock tick rate unavailable |
| `date` | UTC timestamps (`%N` for fractional seconds) | Timestamps unavailable |
| `readlink` | Observer and target namespace links | Links unavailable; PID hierarchies can still be collected |
| `realpath` | Cgroup directory resolution (`-e`) | Cgroup membership retained when readable; metrics unavailable |
| `findmnt` | Cgroup mount verification (`ID,FSTYPE`) | Cgroup membership retained when readable; metrics unavailable |
| `python3` | JSON serialization (`-I -c`, standard library) | JSON fails; text remains available |

The runtime check verifies the Linux kernel type, Bash version, essential command availability, procfs filesystem type and observer process readability before collection. The direct invocation also depends on `/usr/bin/env` finding Bash on `PATH`.

For optional commands, the startup check verifies presence, not every supported option. A failed optional operation is handled by its collector as unavailable; command presence alone is not proof of full compatibility. The test suite verifies the required command semantics on supported distributions.

Missing optional dependencies produce warnings on stderr. A successful text or JSON report can therefore have nonempty stderr. Stdout remains reserved for the report. Required dependency or environment failures return exit code 1 with no report on stdout. `--help` and `--version` do not run environment checks.

## Kernel and permissions

Resource controller metrics require an accessible cgroup v2 filesystem. Cgroup v1 membership can be reported without controller metrics. Kernel configuration, namespaces, procfs mount options, security policies and process ownership can restrict optional observations even when all tools are present.

The script is read-only with respect to the target process and does not elevate privileges automatically. Run with the minimum privileges required for the requested observation. A successful exit code does not guarantee that every field is available or that the process is healthy.

## Distribution packages

For the complete runtime feature set, typical package groups include `bash`, `coreutils`, `findutils`, an awk implementation, `util-linux`, the system package providing `getconf`, and `python3` (JSON only). Exact package names vary by distribution; packaging and supported versions should be confirmed in the compatibility matrix.
