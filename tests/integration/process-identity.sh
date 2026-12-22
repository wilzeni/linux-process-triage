#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
CLI="$ROOT_DIR/src/process-triage.sh"
FIXTURE="$ROOT_DIR/tests/fixtures/process_identity_target.py"

TEST_DIR=$(mktemp -d)
STDOUT_FILE="$TEST_DIR/stdout"
STDERR_FILE="$TEST_DIR/stderr"
READY_FILE="$TEST_DIR/ready"

fixture_pid=""
passed=0
failed=0

cleanup() {
    if [[ -n $fixture_pid ]]; then
        kill "$fixture_pid" 2>/dev/null || true
        wait "$fixture_pid" 2>/dev/null || true
    fi

    rm -f -- "$STDOUT_FILE" "$STDERR_FILE" "$READY_FILE" "$TEST_DIR/ready.tmp"
    rmdir -- "$TEST_DIR" 2>/dev/null || true
}

trap cleanup EXIT

run_case() {
    local name=$1 expected_code=$2 expected_stream=$3 pattern=$4
    local exit_code=0 expected_file unexpected_file
    shift 4

    "$CLI" "$@" > "$STDOUT_FILE" 2> "$STDERR_FILE" || exit_code=$?

    if [[ $expected_stream == stdout ]]; then
        expected_file=$STDOUT_FILE
        unexpected_file=$STDERR_FILE
    else
        expected_file=$STDERR_FILE
        unexpected_file=$STDOUT_FILE
    fi

    if [[ $exit_code -eq $expected_code && ! -s $unexpected_file ]] &&
        grep -Eq -- "$pattern" "$expected_file"; then
        printf 'PASS: %s\n' "$name"
        ((passed += 1))
    else
        printf 'FAIL: %s (expected exit %s, got %s)\n' \
            "$name" "$expected_code" "$exit_code" >&2
        printf '%s\n' '--- stdout ---' >&2
        cat -- "$STDOUT_FILE" >&2
        printf '%s\n' '--- stderr ---' >&2
        cat -- "$STDERR_FILE" >&2
        ((failed += 1))
    fi
}

if [[ ! -x $CLI ]] || ! command -v python3 >/dev/null 2>&1; then
    printf 'Error: executable CLI and Python 3 are required\n' >&2
    exit 1
fi

python3 "$FIXTURE" "$READY_FILE" &
fixture_pid=$!

for ((attempt = 0; attempt < 100; attempt++)); do
    [[ -s $READY_FILE ]] && break
    kill -0 "$fixture_pid" 2>/dev/null || break
    sleep 0.1
done

if [[ ! -s $READY_FILE ]]; then
    printf 'Error: process fixture did not become ready\n' >&2
    exit 1
fi

IFS= read -r worker_tid < "$READY_FILE"

if [[ ! $worker_tid =~ ^[1-9][0-9]*$ || $worker_tid == "$fixture_pid" ]]; then
    printf 'Error: invalid fixture thread identity\n' >&2
    exit 1
fi

run_case "help" 0 stdout '^Usage: process-triage --pid PID$' --help
run_case "missing arguments" 2 stderr '^Usage:'
run_case "zero PID" 2 stderr '^Error: Invalid PID: 0$' --pid 0
run_case "nonnumeric PID" 2 stderr '^Error: Invalid PID: abc$' --pid abc
run_case "nonexistent process" 1 stderr '^Error: Unable to read process starttime for PID 999999999$' --pid 999999999
run_case "complex process name" 0 stdout '^Name: triage \) test$' --pid "$fixture_pid"
run_case "process PID" 0 stdout "^PID: $fixture_pid$" --pid "$fixture_pid"
run_case "thread group ID" 0 stdout "^TGID: $fixture_pid$" --pid "$fixture_pid"
run_case "starttime" 0 stdout '^Start time \(clock ticks since boot\): [0-9]+$' --pid "$fixture_pid"
run_case "thread count" 0 stdout '^Threads: 2$' --pid "$fixture_pid"
run_case "effective UID" 0 stdout "^Effective UID: $(id -u)$" --pid "$fixture_pid"
run_case "reject non-leader TID" 1 stderr "^Error: PID $worker_tid is not a thread group leader$" --pid "$worker_tid"

run_case "clock tick rate" 0 stdout "^Clock ticks per second: $(getconf CLK_TCK)$" --pid "$fixture_pid"
run_case "user CPU ticks" 0 stdout '^User CPU ticks: [0-9]+$' --pid "$fixture_pid"
run_case "system CPU ticks" 0 stdout '^System CPU ticks: [0-9]+$' --pid "$fixture_pid"
run_case "leader nice" 0 stdout '^Nice \(leader\): -?[0-9]+$' --pid "$fixture_pid"
run_case "leader policy" 0 stdout '^Policy ID \(leader\): [0-9]+$' --pid "$fixture_pid"
run_case "leader context switches" 0 stdout '^Voluntary context switches \(leader\): [0-9]+$' --pid "$fixture_pid"

printf '\nResults: %s passed, %s failed\n' "$passed" "$failed"
[[ $failed -eq 0 ]]
