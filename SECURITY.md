# Security policy

Linux Process Triage is a read-only diagnostic utility for authorized Linux incident investigations. Treat its inputs, collected evidence and output as untrusted whenever they cross a security boundary.

## Supported versions

Security reports are welcome for the latest published release and the current development branch. Older releases may not receive backported fixes. There is no guaranteed response time or support SLA.

## Reporting a vulnerability

Use the repository's [Security advisories](https://github.com/wilzeni/linux-process-triage/security/advisories) page and the **Report a vulnerability** option if private vulnerability reporting is available.

If the private reporting option is unavailable, open a minimal public issue asking for a private reporting channel. Do not include exploitable details, secrets, real diagnostic evidence, or sensitive reproduction steps in that issue.

A useful private report includes:

- Affected tool version or commit.
- Linux distribution, kernel and Bash version.
- Execution context and privileges required to reproduce the issue.
- Expected and observed behavior, security impact and safe reproduction steps.
- Sanitized evidence or a controlled fixture that demonstrates the issue.

Please coordinate disclosure with the maintainer while a fix is investigated. Avoid tests on infrastructure you do not own or administer.

## Operational security

- Run the tool with the minimum authorized privileges. It does not elevate privileges automatically.
- Execute a trusted copy of the tool with a trusted interpreter, PATH and shell environment, especially when running as root. Verify downloaded release artifacts against their published checksums before installation; a checksum alone does not authenticate an untrusted source.
- The collector is designed to observe procfs and verified cgroup interfaces without writing to the target, signaling it, attaching a tracer or entering its namespaces. Its snapshot is best effort, not an atomic security audit.
- The collector does not intentionally read process environments, command-line arguments, process memory contents or file descriptor targets. Process names, cgroup paths and other collected metadata may nevertheless contain sensitive information.
- Kernel permissions, namespace visibility and security policies can restrict evidence. Unavailable values are not proof of zero utilization or a healthy process.
- Text output escapes free-form control and non-ASCII bytes. JSON uses its documented serialization contract; decoded fields must still be treated as untrusted by downstream consumers.
- Save reports in access-controlled locations, review them before sharing and apply your organization's retention and redaction policies. For sensitive redirected reports, use a restrictive umask and a private destination.

## Development and distribution

Run privileged tests only on authorized test systems. Never run test workloads against production targets. See [CI requirements](docs/ci.md) and [the architecture](docs/architecture.md).

Repository ignore rules help prevent accidental inclusion of local credentials, generated reports and private development configuration. They are not a secret scanner and do not protect files that were already tracked. Review staged changes and repository history before publishing.
