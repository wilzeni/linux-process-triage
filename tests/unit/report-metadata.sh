#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
# shellcheck source=../../src/process-triage.sh
source "$ROOT_DIR/src/process-triage.sh"

mock_report() {
    local scenario=$1 phase=start
    local -A metadata=()

    read_report_timestamp() {
        case "$scenario:$phase" in
            unavailable:*|end_unavailable:end|start_unavailable:start) return 1 ;;
            malformed:*) printf '2026-12-23T22:00:00+00:00\n'; return ;;
        esac
        if [[ $phase == start ]]; then
            printf '2026-12-23T22:00:00.123456789Z\n'
        else
            printf '2026-12-23T22:00:00.234567890Z\n'
        fi
    }
    read_report_hostname() {
        case "$scenario" in
            unavailable|no_hostname) return 1 ;;
            control_hostname) printf 'host\nforged\n' ;;
            *) printf 'observer.example\n' ;;
        esac
    }
    read_report_kernel_release() {
        case "$scenario" in
            unavailable) return 1 ;;
            invalid_kernel) printf 'kernel\tforged\n' ;;
            *) printf '5.14.0-test\n' ;;
        esac
    }
    read_report_boot_id() {
        case "$scenario" in
            unavailable) return 1 ;;
            invalid_boot) printf 'not-a-uuid\n' ;;
            *) printf 'AABBCCDD-EF00-1234-ABCD-001122334455\n' ;;
        esac
    }
    read_report_observer_namespace() {
        [[ $scenario != unavailable ]] || return 1
        case "$1" in
            pid)
                [[ $scenario != no_pid ]] || return 1
                printf 'pid:[4026531836]\n' ;;
            mnt)
                if [[ $scenario == malformed_mount ]]; then
                    printf 'net:[4026531841]\n'
                else
                    printf 'mnt:[4026531841]\n'
                fi ;;
            cgroup) printf 'cgroup:[4026531835]\n' ;;
            *) return 1 ;;
        esac
    }

    capture_report_start metadata
    phase=end
    capture_report_end metadata
    render_report_metadata metadata
}

passed=0
failed=0

run_case() {
    local name=$1 scenario=$2 pattern=$3 output

    if output=$(mock_report "$scenario") && grep -Eq -- "$pattern" <<< "$output"; then
        printf 'PASS: %s\n' "$name"
        passed=$((passed + 1))
    else
        printf 'FAIL: %s\n%s\n' "$name" "$output" >&2
        failed=$((failed + 1))
    fi
}

run_case 'tool version' valid '^Tool version: 0\.1\.0-dev$'
run_case 'report format' valid '^Report format: text$'
run_case 'UTC collection start' valid '^Collection started \(UTC\): 2026-12-23T22:00:00\.123456789Z$'
run_case 'UTC collection end' valid '^Collection completed \(UTC\): 2026-12-23T22:00:00\.234567890Z$'
run_case 'observer hostname' valid '^Observer hostname: observer\.example$'
run_case 'kernel release' valid '^Kernel release: 5\.14\.0-test$'
run_case 'normalized boot UUID' valid '^Observed boot ID: aabbccdd-ef00-1234-abcd-001122334455$'
run_case 'observer effective UID' valid "^Observer effective UID: $EUID$"
run_case 'observer PID namespace' valid '^Observer PID namespace: pid:\[4026531836\]$'
run_case 'observer mount namespace' valid '^Observer mount namespace: mnt:\[4026531841\]$'
run_case 'observer cgroup namespace' valid '^Observer cgroup namespace: cgroup:\[4026531835\]$'
run_case 'non-atomic snapshot note' valid '^Snapshot consistency: Best effort \(not atomic\)$'
run_case 'missing start timestamp' unavailable '^Collection started \(UTC\): Unavailable$'
run_case 'missing end timestamp' end_unavailable '^Collection completed \(UTC\): Unavailable$'
run_case 'start retained when end unavailable' end_unavailable '^Collection started \(UTC\): 2026-12-23T22:00:00\.123456789Z$'
run_case 'end retained when start unavailable' start_unavailable '^Collection completed \(UTC\): 2026-12-23T22:00:00\.234567890Z$'
run_case 'malformed timestamp rejected' malformed '^Collection started \(UTC\): Unavailable$'
run_case 'missing hostname' no_hostname '^Observer hostname: Unavailable$'
run_case 'control characters in hostname rejected' control_hostname '^Observer hostname: Unavailable$'
run_case 'control characters in kernel release rejected' invalid_kernel '^Kernel release: Unavailable$'
run_case 'invalid boot ID rejected' invalid_boot '^Observed boot ID: Unavailable$'
run_case 'incorrect namespace type rejected' malformed_mount '^Observer mount namespace: Unavailable$'
run_case 'unavailable observer PID namespace' no_pid '^Observer PID namespace: Unavailable$'
run_case 'independent namespace retained' no_pid '^Observer mount namespace: mnt:\[4026531841\]$'

printf '\nResults: %s passed, %s failed\n' "$passed" "$failed"
(( failed == 0 ))
