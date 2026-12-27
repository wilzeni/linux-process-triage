# Continuous integration

The repository uses GitHub Actions to validate changes before release. The test runner is also available locally; it is not part of the distributed executable.

## Local execution

Run the ordinary test suites as a regular user on a Linux development or test system:

```sh
bash tests/run.sh --standard
```

The standard suite checks Bash and Python syntax, all unit suites, and the non-privileged integrations. It requires a readable procfs, cgroup v2 membership, the complete runtime tool set (including Python 3), common test utilities, and an inherited soft file descriptor limit of at least 64.

Run the separate privileged integration suite only in an authorized test environment with systemd, cgroup v2 and Python 3.9 or newer:

```sh
sudo bash tests/run.sh --privileged
```

This explicitly opts in to the nested PID namespace test, a temporary resource-limited systemd service, and a cross-UID collection test. The latter starts a temporary root-owned process, runs the CLI with a non-root numeric UID/GID and cleared supplementary groups, and compares the report with direct procfs observations under the same credentials. It does not create system accounts or modify system permissions. It also checks process identity, limits, cgroup membership and descriptor numbers before and after collection. These tests must not be run implicitly on a production host. The test runner stops on a failed suite and returns a nonzero status.

## GitHub Actions matrix

| Environment | Test scope |
| --- | --- |
| Ubuntu 24.04 hosted runner | Standard suite |
| Debian 12 container | Standard suite against Debian 12 user space |
| Debian 13 container | Standard suite against Debian 13 user space |
| Rocky Linux 9 container | Standard suite against Rocky Linux 9 user space |
| Ubuntu 24.04 hosted runner | Privileged namespace, systemd and cross-UID suite, trusted main-branch runs only |

The container jobs install distribution-specific test dependencies and execute the tests as an unprivileged UID with the repository mounted read-only. They use the runner's Linux kernel and an isolated cgroup namespace; passing these jobs validates user-space compatibility, not the distribution's own kernel configuration.

Containers are temporary test environments. No project Docker image is built or published, and users do not need Docker.

The workflow runs on pushes to `main`, pull requests targeting `main`, and manually requested runs. The privileged job is restricted to trusted `main` runs and is not executed for pull requests. Each matrix entry reports its own result even when another distribution fails.

Checkout is pinned to a reviewed upstream release commit, repository token permissions are read-only, and checkout does not persist credentials. The distribution tags deliberately track updates within the selected distribution versions.

A passing workflow is not a claim of compatibility with all Linux distributions or kernels. Native VM and hardware validation remain complementary. Refer to [runtime compatibility](compatibility.md) for the support policy.
