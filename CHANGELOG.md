# Changelog

Notable changes to Linux Process Triage are documented here.

The project follows semantic versioning for releases. The JSON schema has its own version.

## [Unreleased]

## [0.1.0]

### Added

- Process identity checks using PID, thread-group identity and start time, with controlled failure when identity cannot be verified.
- Lifecycle findings for zombie and stopped processes.
- Scheduling, memory, page fault, file descriptor and resource limit collection.
- Descriptor warnings based on occupied numbers below the soft limit, including sparse descriptor tables.
- Bounded thread wait-state and signal-mask collection.
- PID hierarchies and namespace link identifiers.
- Cgroup v2 CPU, memory, swap and task metrics, with membership and directory verification.
- UTC evidence metadata and the version command.
- Human-readable text and versioned JSON reports (schema version 1).
- Runtime environment validation and graceful handling of missing optional dependencies.
- Unit and integration test runner, Linux compatibility matrix and privileged integration workflow.
- Project documentation, synthetic evidence examples and MIT license.
- Terminal-safe text rendering for untrusted strings, with regression tests for control bytes and unchanged JSON evidence.
- Privileged integration test for cross-UID visibility, unavailable evidence and target integrity.
- Security policy, responsible disclosure guidance, local artifact ignore rules and LF line-ending normalization.
- Standalone release packaging from an annotated Git tag, embedded MIT notice and SHA-256 checksums.

### Scope

- Bash 5.0+ Linux environments; initial validation on Rocky Linux, Ubuntu and Debian.
- Cgroup v1 controller metrics and Alpine Linux are outside the initial support scope.
- No service restarts, process intervention, tracer attachment or mandatory container runtime.
