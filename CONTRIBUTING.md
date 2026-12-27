# Contributing

Contributions that improve evidence quality, reliability, portability and operational usability are welcome.

## Development workflow

1. For substantial changes, open an issue to discuss the problem and proposed scope.
2. Fork the repository and create a focused branch from `main`.
3. Add or update tests for the behavior being changed.
4. Run the standard suite on Linux and review the diff.
5. Open a pull request describing the motivation, behavior, validation environment and known limitations.

Use clear commit messages and keep unrelated changes separate. Use English for code, comments, documentation and issue descriptions.

## Testing

```bash
bash tests/run.sh --standard
git diff --check
```

When changing namespace or cgroup behavior, also run the privileged suite in an authorized disposable test system with systemd and cgroup v2:

```bash
sudo bash tests/run.sh --privileged
```

Do not run privileged test workloads on production systems. See [CI and test requirements](docs/ci.md).

## Design requirements

- Keep inspection read-only with respect to the target, including when executed with elevated privileges.
- Treat procfs and cgroup data as untrusted, incomplete and potentially changing.
- Preserve PID identity verification and bounded thread collection.
- Prefer explicit unavailable values over guessed data or misleading zeroes.
- Distinguish observed conditions, historical counters and hypotheses.
- Keep stdout suitable for automation; send errors and warnings to stderr.
- Preserve the documented JSON schema or clearly document proposed compatibility changes.
- Avoid unnecessary runtime dependencies; text output must remain usable without Python.

## Bug reports

Report potential security vulnerabilities according to the [security policy](SECURITY.md), not in public issue details.

Include the tool version, distribution, kernel, Bash version, reproduction steps, exit code and relevant sanitized evidence. For collection issues, include stderr and distinguish missing fields from observed zeroes.

Do not publish credentials, customer identifiers, real internal hostnames or other sensitive data. Prefer controlled reproductions and synthetic fixtures.

Contributions are distributed under the project's [MIT License](LICENSE).
