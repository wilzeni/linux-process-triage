#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)

# shellcheck source=../../src/process-triage.sh
source "$ROOT_DIR/src/process-triage.sh"

TEST_DIR=$(mktemp -d)
STDOUT_FILE="$TEST_DIR/stdout"
STDERR_FILE="$TEST_DIR/stderr"
MARKER_FILE="$TEST_DIR/status-read"

passed=0
failed=0

cleanup() {
    rm -f -- "$STDOUT_FILE" "$STDERR_FILE" "$MARKER_FILE"
    rmdir -- "$TEST_DIR" 2>/dev/null || true
}

trap cleanup EXIT

matches_output() {
    local file=$1 pattern=$2

    if [[ -z $pattern ]]; then
        [[ ! -s $file ]]
    else
        grep -Eq -- "$pattern" "$file"
    fi
}

run_case() {
    local name=$1 expected_code=$2 stdout_pattern=$3 stderr_pattern=$4
    local exit_code=0
    shift 4

    (
        trap - EXIT
        "$@"
    ) > "$STDOUT_FILE" 2> "$STDERR_FILE" || exit_code=$?

    if [[ $exit_code -eq $expected_code ]] &&
        matches_output "$STDOUT_FILE" "$stdout_pattern" &&
        matches_output "$STDERR_FILE" "$stderr_pattern"; then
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

make_stat() {
    local name=$1 starttime=$2
    printf '123 (%s) S 1 123 123 0 -1 4194304 0 0 0 0 10 2 0 0 20 0 1 0 %s 4096 1 0 0 0 0 0 0 0 0 0 0 0 0 0 17 0 0 0\n' \
        "$name" "$starttime"
}

mock_collect_identity() {
    local scenario=$1

    rm -f -- "$MARKER_FILE"

    # A marker records when status has been read. A filesystem marker is
    # required because command substitutions run in separate subshells.
    read_process_stat() {
        if [[ $scenario == initial_unavailable ]]; then
            return 1
        fi

        if [[ -f $MARKER_FILE ]]; then
            case "$scenario" in
                changed)
                    make_stat fixture 123457
                    return 0
                    ;;
                disappeared)
                    return 1
                    ;;
            esac
        fi

        make_stat fixture 123456
    }

    read_process_status() {
        if [[ $scenario == status_unavailable ]]; then
            return 1
        fi

        : > "$MARKER_FILE"

        printf 'Name:\tfixture\n'
        case "$scenario" in
            zombie) printf 'State:\tZ (zombie)\n' ;;
            stopped) printf 'State:\tT (stopped)\n' ;;
            traced) printf 'State:\tt (tracing stop)\n' ;;
            *) printf 'State:\tS (sleeping)\n' ;;
        esac
        printf 'Tgid:\t123\nPid:\t123\nPPid:\t1\n'
        printf 'Uid:\t1000\t1000\t1000\t1000\n'

        if [[ $scenario != missing_field ]]; then
            printf 'Threads:\t1\n'
        fi
        if [[ $scenario != missing_scheduling ]]; then
            printf 'voluntary_ctxt_switches:\t100\n'
            printf 'nonvoluntary_ctxt_switches:\t20\n'
            printf 'Cpus_allowed_list:\t0-1\n'
        fi
    }

    report_process 123
}

run_case "simple comm" 0 '^123456$' '' parse_process_starttime 123 "$(make_stat worker 123456)"
run_case "comm with spaces" 0 '^123456$' '' parse_process_starttime 123 "$(make_stat 'worker task' 123456)"
run_case "comm with parenthesis" 0 '^123456$' '' parse_process_starttime 123 "$(make_stat 'worker ) task' 123456)"
run_case "comm with newline" 0 '^123456$' '' parse_process_starttime 123 "$(make_stat $'worker\nname)' 123456)"
run_case "wrong PID" 1 '' '' parse_process_starttime 124 "$(make_stat worker 123456)"
run_case "missing closing parenthesis" 1 '' '' parse_process_starttime 123 '123 (worker S 1'
run_case "missing starttime field" 1 '' '' parse_process_starttime 123 '123 (worker) S 1'
run_case "nonnumeric starttime" 1 '' '' parse_process_starttime 123 "$(make_stat worker invalid)"

run_case "stable process identity" 0 '^Start time \(clock ticks since boot\): 123456$' '' mock_collect_identity stable
run_case "identity changed" 1 '' '^Error: Process identity changed during collection for PID 123$' mock_collect_identity changed
run_case "process disappeared during collection" 1 '' '^Error: Unable to verify process identity for PID 123$' mock_collect_identity disappeared
run_case "initial starttime unavailable" 1 '' '^Error: Unable to read process starttime for PID 123$' mock_collect_identity initial_unavailable
run_case "status unavailable" 1 '' '^Error: Unable to read process status for PID 123$' mock_collect_identity status_unavailable
run_case "required status field missing" 1 '' '^Error: Missing process status field: Threads$' mock_collect_identity missing_field

run_case "sleeping process has no state finding" 0 '^No state-based findings\.$' '' mock_collect_identity stable
run_case "zombie finding" 0 '^\[INFO\] PROCESS_ZOMBIE:' '' mock_collect_identity zombie
run_case "stopped process finding" 0 '^\[INFO\] PROCESS_STOPPED:' '' mock_collect_identity stopped
run_case "trace stop is distinct from signal stop" 0 '^No state-based findings\.$' '' mock_collect_identity traced

run_case "user CPU ticks" 0 '^User CPU ticks: 10$' '' mock_collect_identity stable
run_case "system CPU ticks" 0 '^System CPU ticks: 2$' '' mock_collect_identity stable
run_case "leader raw priority" 0 '^Raw priority \(leader\): 20$' '' mock_collect_identity stable
run_case "leader nice" 0 '^Nice \(leader\): 0$' '' mock_collect_identity stable
run_case "leader policy" 0 '^Policy ID \(leader\): 0$' '' mock_collect_identity stable
run_case "leader voluntary switches" 0 '^Voluntary context switches \(leader\): 100$' '' mock_collect_identity stable
run_case "leader involuntary switches" 0 '^Involuntary context switches \(leader\): 20$' '' mock_collect_identity stable
run_case "leader CPU affinity" 0 '^Allowed CPUs \(leader\): 0-1$' '' mock_collect_identity stable
run_case "missing scheduling field" 0 '^Voluntary context switches \(leader\): Unavailable$' '' mock_collect_identity missing_scheduling

printf '\nResults: %s passed, %s failed\n' "$passed" "$failed"
[[ $failed -eq 0 ]]
