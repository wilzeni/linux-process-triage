#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
# shellcheck source=../../src/process-triage.sh
source "$ROOT_DIR/src/process-triage.sh"

TEST_DIR=$(mktemp -d)
MARKER="$TEST_DIR/metrics-read"
OUT="$TEST_DIR/out"
ERR="$TEST_DIR/err"
passed=0
failed=0

cleanup() {
    rm -f -- "$MARKER" "$OUT" "$ERR"
    rmdir -- "$TEST_DIR"
}
trap cleanup EXIT

mock_report() {
    local scenario=$1
    local -A metrics=()
    local -a findings=()
    rm -f -- "$MARKER"

    read_process_cgroup() {
        case "$scenario" in
            unavailable) return 1 ;;
            legacy) printf '2:cpu,cpuacct:/legacy\n'; return ;;
            hybrid) printf '2:cpu:/legacy\n0::/system.slice/demo.service\n'; return ;;
            duplicate_membership) printf '0::/one\n0::/two\n'; return ;;
            malformed_membership) printf '0:cpu:/one\n'; return ;;
            outside) printf '0::/../other\n'; return ;;
            deleted) printf '0::/system.slice/demo.service (deleted)\n'; return ;;
            dot_path) printf '0::/system.slice/./demo.service\n'; return ;;
            root) printf '0::/\n'; return ;;
            root_match) printf '0::/system.slice\n'; return ;;
            prefix_mismatch) printf '0::/system.slice-other/demo.service\n'; return ;;
            escaped_path) printf '0::/system.slice/demo service\n'; return ;;
            colon_path) printf '0::/system.slice/demo:service\n'; return ;;
            migrated)
                if [[ -f $MARKER ]]; then printf '0::/other\n'; return; fi
                ;;
            verification_failed)
                if [[ -f $MARKER ]]; then return 1; fi
                ;;
        esac
        printf '0::/system.slice/demo.service\n'
    }

    read_cgroup_mountinfo() {
        case "$scenario" in
            inaccessible_mountinfo) return 1 ;;
            non_cgroup_mount)
                printf '42 1 0:25 / /sys/fs/cgroup rw - tmpfs tmpfs rw\n'
                return ;;
            invalid_root)
                printf '42 1 0:25 /.. /sys/fs/cgroup rw - cgroup2 cgroup rw\n'
                return ;;
            prefix_mismatch)
                printf '43 1 0:25 /system.slice /submount rw - cgroup2 cgroup rw\n'
                return ;;
            nested_mount|root_match|escaped_path)
                printf '%s\n' \
                    '42 1 0:25 / /sys/fs/cgroup rw - cgroup2 cgroup rw' \
                    '43 1 0:25 /system.slice /custom\040mount rw - cgroup2 cgroup rw'
                return ;;
            backslash_mount)
                printf '%s\n' '42 1 0:25 / /mount\134point rw - cgroup2 cgroup rw'
                return ;;
            escaped_control)
                printf '%s\n' '42 1 0:25 / /mount\012point rw - cgroup2 cgroup rw'
                return ;;
        esac
        printf '42 1 0:25 / /sys/fs/cgroup rw shared:1 - cgroup2 cgroup rw\n'
    }

    cgroup_directory_identity() {
        case "$scenario" in
            inaccessible_directory) return 1 ;;
            directory_changed)
                if [[ -f $MARKER ]]; then printf '1:3\n'; return; fi
                ;;
        esac
        printf '1:2\n'
    }

    read_cgroup_file() {
        : > "$MARKER"

        case "$2" in
            cgroup.type) printf 'domain\n' ;;
            cpu.max)
                case "$scenario" in
                    unlimited) printf 'max 100000\n' ;;
                    malformed) printf '25000 0\n' ;;
                    *) printf '25000 100000\n' ;;
                esac ;;
            cpu.stat)
                case "$scenario" in
                    partial_read) printf 'usage_usec 50000\n'; return 1 ;;
                    malformed)
                        printf 'usage_usec bad\nuser_usec 40\nnr_periods 1\nnr_periods 2\nnr_throttled -1\n'
                        return ;;
                    historical) printf 'nr_throttled 40\nthrottled_usec 2992575\n' ;;
                    *) printf 'nr_throttled 0\nthrottled_usec 0\n' ;;
                esac
                printf 'usage_usec 50000\nuser_usec 40000\nsystem_usec 10000\nnr_periods 100\n' ;;
            memory.current)
                case "$scenario" in
                    high) printf '41943040\n' ;;
                    saturated) printf '100663296\n' ;;
                    malformed) printf '12 kB\n' ;;
                    overflow) printf '18446744073709551615\n' ;;
                    *) printf '20971520\n' ;;
                esac ;;
            memory.high)
                case "$scenario" in
                    unlimited) printf 'max\n' ;;
                    *) printf '33554432\n' ;;
                esac ;;
            memory.max)
                case "$scenario" in
                    unlimited) printf 'max\n' ;;
                    overflow) printf '9223372036854775808\n' ;;
                    *) printf '100663296\n' ;;
                esac ;;
            memory.swap.current) printf '0\n' ;;
            memory.swap.max) printf '0\n' ;;
            memory.events)
                case "$scenario" in
                    historical) printf 'low 0\nhigh 136\nmax 37\noom 1\noom_kill 1\n' ;;
                    *) printf 'low 0\nhigh 0\nmax 0\noom 0\noom_kill 0\n' ;;
                esac ;;
            pids.current)
                case "$scenario" in
                    saturated) printf '8\n' ;;
                    malformed) printf '%s\n' '-1' ;;
                    *) printf '1\n' ;;
                esac ;;
            pids.max)
                case "$scenario" in
                    unlimited) printf 'max\n' ;;
                    *) printf '8\n' ;;
                esac ;;
            pids.events)
                case "$scenario" in
                    historical) printf 'max 2\n' ;;
                    *) printf 'max 0\n' ;;
                esac ;;
            *) return 1 ;;
        esac
    }

    collect_cgroup_metrics 123 metrics
    collect_cgroup_findings metrics findings
    render_cgroup_metrics metrics
    render_diagnostic_findings findings

    case "$scenario" in
        unavailable|legacy|duplicate_membership|malformed_membership|outside|deleted|dot_path|\
        prefix_mismatch|non_cgroup_mount|invalid_root|escaped_control|inaccessible_directory|inaccessible_mountinfo)
            [[ ! -e $MARKER ]] || return 1 ;;
    esac
}

run_case() {
    local title=$1 scenario=$2 expected=$3 forbidden=${4:-}
    local exit_code=0

    (trap - EXIT; mock_report "$scenario") > "$OUT" 2> "$ERR" || exit_code=$?
    if [[ $exit_code == 0 && ! -s $ERR ]] &&
       grep -Eq -- "$expected" "$OUT" &&
       { [[ -z $forbidden ]] || ! grep -Eq -- "$forbidden" "$OUT"; }; then
        printf 'PASS: %s\n' "$title"
        ((passed += 1))
    else
        printf 'FAIL: %s (exit %s)\n' "$title" "$exit_code" >&2
        cat -- "$OUT" "$ERR" >&2
        ((failed += 1))
    fi
}

run_case "v2 membership" stable '^Hierarchy mode: v2$'
run_case "reader-relative membership path" stable '^Cgroup path \(reader namespace\): /system.slice/demo.service$'
run_case "hybrid membership" hybrid '^Hierarchy mode: hybrid$'
run_case "v1 unsupported" legacy '^Cgroup collection: v1 metrics not supported$'
run_case "unavailable membership" unavailable '^Hierarchy mode: Unavailable$'
run_case "duplicate v2 membership rejected" duplicate_membership '^Hierarchy mode: Unavailable$'
run_case "malformed membership rejected" malformed_membership '^Hierarchy mode: Unavailable$'
run_case "outside namespace not resolved" outside '^Cgroup collection: Unresolvable membership$'
run_case "deleted membership not resolved" deleted '^Cgroup collection: Unresolvable membership$'
run_case "dot path not resolved" dot_path '^Cgroup collection: Unresolvable membership$'
run_case "colon in cgroup name preserved" colon_path '^Resolved directory: /sys/fs/cgroup/system.slice/demo:service$'
run_case "root cgroup resolved" root '^Resolved directory: /sys/fs/cgroup$'
run_case "longest matching mount root" nested_mount '^Resolved directory: /custom mount/demo.service$'
run_case "exact mount root" root_match '^Resolved directory: /custom mount$'
run_case "space in membership and mount point" escaped_path '^Resolved directory: /custom mount/demo service$'
run_case "escaped backslash mount point" backslash_mount '^Resolved directory: /mount\\\\point/system.slice/demo.service$'
run_case "escaped control character rejected" escaped_control '^Cgroup collection: No accessible cgroup2 mount$'
run_case "mount root component boundary" prefix_mismatch '^Cgroup collection: No accessible cgroup2 mount$'
run_case "non-cgroup mount ignored" non_cgroup_mount '^Cgroup collection: No accessible cgroup2 mount$'
run_case "mount namespace outside root rejected" invalid_root '^Cgroup collection: No accessible cgroup2 mount$'
run_case "unreadable mountinfo" inaccessible_mountinfo '^Cgroup collection: No accessible cgroup2 mount$'
run_case "unverified mount directory" inaccessible_directory '^Cgroup collection: No accessible cgroup2 mount$'

run_case "cgroup type" stable '^Cgroup type: domain$'
run_case "CPU quota" stable '^CPU quota \(us\): 25000$'
run_case "CPU period" stable '^CPU period \(us\): 100000$'
run_case "CPU usage counter" stable '^CPU usage \(us, cumulative\): 50000$'
run_case "CPU throttle counter" historical '^CPU throttled periods \(cumulative\): 40$'
run_case "CPU throttle time" historical '^CPU throttled time \(us, cumulative\): 2992575$'
run_case "memory current" stable '^Memory current \(bytes\): 20971520$'
run_case "memory high" stable '^Memory high \(bytes\): 33554432$'
run_case "memory max" stable '^Memory max \(bytes\): 100663296$'
run_case "swap zero limit" stable '^Swap max \(bytes\): 0$'
run_case "OOM kills counter" historical '^OOM kills \(cumulative\): 1$'
run_case "missing optional counter" stable '^OOM group kills \(cumulative\): Unavailable$'
run_case "tasks current" stable '^Tasks current: 1$'
run_case "tasks max" stable '^Tasks max: 8$'
run_case "task limit events" historical '^Task limit events \(cumulative\): 2$'
run_case "unlimited CPU" unlimited '^CPU quota \(us\): max$'
run_case "unlimited memory" unlimited '^Memory max \(bytes\): max$'
run_case "unlimited tasks" unlimited '^Tasks max: max$'
run_case "invalid CPU max discarded" malformed '^CPU quota \(us\): Unavailable$'
run_case "invalid scalar discarded" malformed '^Memory current \(bytes\): Unavailable$'
run_case "negative task count rejected" malformed '^Tasks current: Unavailable$'
run_case "invalid counter discarded" malformed '^CPU usage \(us, cumulative\): Unavailable$'
run_case "duplicate counter discarded" malformed '^CPU periods \(cumulative\): Unavailable$'
run_case "independent valid counter retained" malformed '^CPU user time \(us, cumulative\): 40$'
run_case "partial file discarded" partial_read '^CPU usage \(us, cumulative\): Unavailable$'
run_case "membership changed" migrated '^Cgroup collection: Membership changed during collection$'
run_case "migrated metrics discarded" migrated '^Memory max \(bytes\): Unavailable$'
run_case "membership verification failed" verification_failed '^Cgroup collection: Membership verification failed$'
run_case "recreated directory discarded" directory_changed '^Cgroup collection: Cgroup directory changed during collection$'
run_case "directory change clears counters" directory_changed '^CPU usage \(us, cumulative\): Unavailable$'

run_case "healthy cgroup no finding" stable '^No diagnostic findings\.$'
run_case "unlimited not saturated" unlimited '^No diagnostic findings\.$'
run_case "invalid metrics no false finding" malformed '^No diagnostic findings\.$'
run_case "discarded metrics no false finding" migrated '^No diagnostic findings\.$'
run_case "historical throttling informational" historical '^\[INFO\] CGROUP_CPU_THROTTLING_RECORDED:' '^\[WARNING\]'
run_case "historical OOM informational" historical '^\[INFO\] CGROUP_OOM_KILLS_RECORDED:' '^\[WARNING\]'
run_case "historical task events informational" historical '^\[INFO\] CGROUP_TASK_DENIALS_RECORDED:' '^\[WARNING\]'
run_case "memory high exceeded" high '^\[WARNING\] CGROUP_MEMORY_HIGH_EXCEEDED:'
run_case "memory hard limit reached" saturated '^\[WARNING\] CGROUP_MEMORY_LIMIT_REACHED:' 'CGROUP_MEMORY_HIGH_EXCEEDED:'
run_case "task limit reached" saturated '^\[WARNING\] CGROUP_TASK_LIMIT_REACHED:'
run_case "unsigned limit comparison without overflow" overflow '^\[WARNING\] CGROUP_MEMORY_LIMIT_REACHED:'

printf '\nResults: %s passed, %s failed\n' "$passed" "$failed"
[[ $failed -eq 0 ]]
