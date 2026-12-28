#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
cd -- "$ROOT_DIR"

usage() {
    printf 'Usage: tests/run.sh [--standard|--privileged]\n'
    printf '  --standard    Run syntax checks and ordinary test suites (default).\n'
    printf '  --privileged  Run explicitly authorized root/systemd tests.\n'
}

die() {
    printf 'Error: %s\n' "$*" >&2
    exit 1
}

run_suite() {
    local label=$1
    shift
    printf '\n========== %s ==========\n' "$label"
    "$@"
}

require_commands() {
    local command_name
    for command_name in "$@"; do
        command -v "$command_name" >/dev/null 2>&1 ||
            die "Test dependency not found: $command_name"
    done
}

validate_test_environment() {
    local soft_limit

    require_commands bash env cat uname stat find awk getconf date readlink realpath \
        findmnt python3 grep mktemp rm rmdir dirname sleep id

    [[ -x src/process-triage.sh ]] || die "CLI is not executable"

    # The full integration suite requires the v2 controller interfaces, even
    # though the runtime tool itself supports degraded operation on cgroup v1.
    grep -Eq '^0::/' /proc/self/cgroup ||
        die "The complete test suite requires cgroup v2 membership"
    soft_limit=$(ulimit -Sn)
    if [[ $soft_limit != unlimited ]]; then
        [[ $soft_limit =~ ^[0-9]+$ ]] && (( soft_limit >= 64 )) ||
            die "The test suite requires a soft descriptor limit of at least 64"
    fi
}

check_syntax() {
    local script
    for script in src/*.sh scripts/*.sh tests/run.sh tests/unit/*.sh tests/integration/*.sh; do
        bash -n "$script"
        printf 'PASS: Bash syntax: %s\n' "$script"
    done

    # Compile in memory so the suite can also run from a read-only checkout.
    python3 - <<'PY'
from pathlib import Path

for path in sorted(Path("tests").rglob("*.py")):
    compile(path.read_bytes(), str(path), "exec")
    print("PASS: Python syntax:", path)
PY
}

run_standard() {
    # Never enable privileged cases implicitly via an inherited environment.
    unset TRIAGE_TEST_PRIVILEGED

    run_suite "SYNTAX" check_syntax
    run_suite "IDENTITY UNIT" bash tests/unit/process-identity.sh
    run_suite "CGROUP UNIT" bash tests/unit/process-cgroups.sh
    run_suite "METADATA UNIT" bash tests/unit/report-metadata.sh
    run_suite "JSON UNIT" python3 tests/unit/report-json.py
    run_suite "RUNTIME UNIT" python3 tests/unit/runtime-environment.py

    run_suite "IDENTITY INTEGRATION" bash tests/integration/process-identity.sh
    run_suite "LIFECYCLE INTEGRATION" python3 tests/integration/process-lifecycle.py
    run_suite "MEMORY INTEGRATION" python3 tests/integration/process-memory.py
    run_suite "FD INTEGRATION" python3 tests/integration/process-file-descriptors.py
    run_suite "WAIT STATE INTEGRATION" python3 tests/integration/process-wait.py
    run_suite "SIGNAL INTEGRATION" python3 tests/integration/process-signals.py
    run_suite "NAMESPACE INTEGRATION" python3 tests/integration/process-namespaces.py \
        ProcessNamespaceTests.test_live_namespace_report
    run_suite "CGROUP INTEGRATION" python3 tests/integration/process-cgroups.py \
        ProcessCgroupTests.test_live_cgroup_report
    run_suite "METADATA INTEGRATION" python3 tests/integration/report-metadata.py
    run_suite "JSON INTEGRATION" python3 tests/integration/report-json.py
    run_suite "RUNTIME INTEGRATION" python3 tests/integration/runtime-environment.py

    printf '\nPASS: Standard test suites completed\n'
}

run_privileged() {
    (( EUID == 0 )) || die "Run privileged tests explicitly as root (sudo tests/run.sh --privileged)"
    require_commands unshare systemd-run systemctl
    [[ -d /run/systemd/system ]] || die "Privileged tests require a running systemd system"

    run_suite "NESTED PID NAMESPACES" env TRIAGE_TEST_PRIVILEGED=1 \
        python3 tests/integration/process-namespaces.py \
        ProcessNamespaceTests.test_nested_pid_namespaces
    run_suite "TRANSIENT CGROUP LIMITS" env TRIAGE_TEST_PRIVILEGED=1 \
        python3 tests/integration/process-cgroups.py \
        ProcessCgroupTests.test_transient_cgroup_limits
    run_suite "PRIVILEGE BOUNDARIES" env TRIAGE_TEST_PRIVILEGED=1 \
        python3 tests/integration/privilege-boundaries.py

    printf '\nPASS: Privileged test suites completed\n'
}

mode=--standard
if (( $# > 1 )); then
    usage >&2
    exit 2
elif (( $# == 1 )); then
    mode=$1
fi

case "$mode" in
    --help) usage; exit 0 ;;
    --standard|--privileged) ;;
    *) usage >&2; exit 2 ;;
esac

validate_test_environment

printf 'Test mode: %s\n' "$mode"
printf 'Effective UID: %s\n' "$EUID"
printf 'Bash: %s\n' "$BASH_VERSION"
uname -srmo
python3 --version

case "$mode" in
    --standard) run_standard ;;
    --privileged) run_privileged ;;
esac
