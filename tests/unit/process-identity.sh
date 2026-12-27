#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)

# shellcheck source=../../src/process-triage.sh
source "$ROOT_DIR/src/process-triage.sh"

TEST_DIR=$(mktemp -d)
STDOUT_FILE="$TEST_DIR/stdout"
STDERR_FILE="$TEST_DIR/stderr"
MARKER_FILE="$TEST_DIR/status-read"
THREAD_MARKER_FILE="$TEST_DIR/thread-wchan-read"

passed=0
failed=0

cleanup() {
    rm -f -- "$STDOUT_FILE" "$STDERR_FILE" "$MARKER_FILE" "$THREAD_MARKER_FILE"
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
    local name=$1 starttime=$2 minor=${3:-37} major=${4:-2}
    local task_id=${5:-123} state=${6:-S}
    printf '%s (%s) %s 1 123 123 0 -1 4194304 %s 0 %s 0 10 2 0 0 20 0 1 0 %s 4096 1 0 0 0 0 0 0 0 0 0 0 0 0 0 17 0 0 0\n' \
        "$task_id" "$name" "$state" "$minor" "$major" "$starttime"
}

mock_collect_identity() {
    local scenario=$1

    rm -f -- "$MARKER_FILE" "$THREAD_MARKER_FILE"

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

        if [[ $scenario == malformed_faults ]]; then
            make_stat fixture 123456 invalid -1
        else
            make_stat fixture 123456
        fi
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
            leader_d|leader_d_no_tasks) printf 'State:\tD (disk sleep)\n' ;;
            *) printf 'State:\tS (sleeping)\n' ;;
        esac
        printf 'Tgid:\t123\nPid:\t123\nPPid:\t1\n'
        printf 'Uid:\t1000\t1000\t1000\t1000\n'

        if [[ $scenario != missing_field ]]; then
            case "$scenario" in
                multithread) printf 'Threads:\t3\n' ;;
                worker_d|thread_disappeared|thread_reused|thread_unreadable|\
                thread_signal_unavailable|thread_signal_malformed)
                    printf 'Threads:\t2\n' ;;
                thread_cap) printf 'Threads:\t65\n' ;;
                *) printf 'Threads:\t1\n' ;;
            esac
        fi
        if [[ $scenario != missing_scheduling ]]; then
            printf 'voluntary_ctxt_switches:\t100\n'
            printf 'nonvoluntary_ctxt_switches:\t20\n'
            printf 'Cpus_allowed_list:\t0-1\n'
        fi

        case "$scenario" in
            namespace_ids_missing) ;;
            namespace_ids_malformed)
                printf 'NSpid:\t123 2 bad\n'
                printf 'NStgid:\t123 0 1\n'
                printf 'NSpgid:\t123 -1\n'
                printf 'NSsid:\t123 01\n'
                ;;
            namespace_pid_mismatch)
                printf 'NSpid:\t124 2 1\n'
                printf 'NStgid:\t124 2 1\n'
                ;;
            namespace_group_zero)
                printf 'NSpid:\t123 1\n'
                printf 'NStgid:\t123 1\n'
                printf 'NSpgid:\t100 0\n'
                printf 'NSsid:\t100 0\n'
                ;;
            namespace_single)
                printf 'NSpid:\t123\nNStgid:\t123\n'
                printf 'NSpgid:\t100\nNSsid:\t100\n'
                ;;
            *)
                printf 'NSpid:\t 123\t2  1 \t\n'
                printf 'NStgid:\t123\t2\t1\n'
                printf 'NSpgid:\t123\t2\t1\n'
                printf 'NSsid:\t100\t3\t1\n'
                ;;
        esac

        case "$scenario" in
            signals_missing) ;;
            signals_malformed)
                printf 'SigQ:\t1/bad\n'
                printf 'SigPnd:\t000000000000000g\n'
                printf 'SigBlk:\tff\n'
                printf 'SigIgn:\t0000000000000000 trailing\n'
                ;;
            *)
                printf 'SigQ:\t1/14437\n'
                printf 'SigPnd:\t0000000000000000\n'
                printf 'ShdPnd:\t0000000000000800\n'
                case "$scenario" in
                    signal_high) printf 'SigBlk:\t8000000000000000\n' ;;
                    signal_uppercase) printf 'SigBlk:\t0000000000000A00\n' ;;
                    *) printf 'SigBlk:\t0000000000000a00\n' ;;
                esac
                printf 'SigIgn:\t0000000000001000\n'
                printf 'SigCgt:\t0000000000000200\n'
                ;;
        esac

        case "$scenario" in
            zombie|missing_memory) ;;
            malformed_memory)
                printf 'VmSize:\t-1 kB\n'
                printf 'VmRSS:\t4096 MB\n'
                printf 'VmSwap:\t12 kB extra\n'
                ;;
            *)
                printf 'VmSize:\t   32768 kB\n'
                printf 'VmRSS:\t    8192 kB\n'
                printf 'VmPeak:\t   65536 kB\n'
                printf 'VmHWM:\t   16384 kB\n'
                printf 'RssAnon:\t    4096 kB\n'
                printf 'RssFile:\t    4096 kB\n'
                printf 'RssShmem:\t      0 kB\n'
                printf 'VmSwap:\t      0 kB\n'
                ;;
        esac
    }

    read_process_limits() {
        local soft=64 hard=524288
        case "$scenario" in
            limits_unavailable) return 1 ;;
            malformed_limits)
                printf 'Max open files bad 524288 files\n'
                return 0
                ;;
            near|exhausted) soft=10 ;;
            below_threshold) soft=100 ;;
            sparse) soft=4 ;;
            zero_limit) soft=0 ;;
            unlimited) soft=unlimited; hard=unlimited ;;
        esac
        printf 'Max processes 100 100 processes\n'
        printf 'Max open files    %s    %s    files\n' "$soft" "$hard"
    }

    read_process_fd_entries() {
        local fd
        case "$scenario" in
            zombie|empty_fds) return 0 ;;
            fds_unavailable) return 1 ;;
            partial_fds) printf '0\n1\n'; return 1 ;;
            malformed_fds) printf '0\nnot-a-descriptor\n' ;;
            near) for ((fd=0; fd<9; fd++)); do printf '%s\n' "$fd"; done ;;
            exhausted) for ((fd=0; fd<10; fd++)); do printf '%s\n' "$fd"; done ;;
            below_threshold) for ((fd=0; fd<89; fd++)); do printf '%s\n' "$fd"; done ;;
            sparse) printf '0\n1\n2\n100\n' ;;
            *) printf '0\n1\n2\n' ;;
        esac
    }

    read_process_task_entries() {
        local tid
        case "$scenario" in
            tasks_unavailable|leader_d_no_tasks) return 1 ;;
            tasks_partial) printf '123\n'; return 1 ;;
            tasks_malformed) printf '123\nbad\n' ;;
            tasks_duplicate) printf '123\n123\n' ;;
            tasks_empty) return 0 ;;
            multithread) printf '123\n124\n125\n' ;;
            worker_d|thread_disappeared|thread_reused|thread_unreadable|\
            thread_signal_unavailable|thread_signal_malformed)
                printf '123\n124\n' ;;
            thread_cap)
                for ((tid=123; tid<188; tid++)); do printf '%s\n' "$tid"; done ;;
            *) printf '123\n' ;;
        esac
    }

    read_task_stat() {
        local tid=$2 start=123456 state=S
        if [[ $tid == 124 ]]; then
            case "$scenario" in
                worker_d) state=D ;;
                thread_unreadable) return 1 ;;
                thread_disappeared)
                    [[ ! -f $THREAD_MARKER_FILE ]] || return 1 ;;
                thread_reused)
                    [[ ! -f $THREAD_MARKER_FILE ]] || start=123457 ;;
            esac
        fi
        make_stat fixture "$start" 37 2 "$tid" "$state"
    }

    read_process_cgroup() {
        # Identity tests must not read an unrelated live PID's cgroup.
        return 1
    }

    read_process_namespace() {
        local name=$2
        case "$scenario:$name" in
            namespace_unavailable:pid)
                printf 'pid:[4026531836]\n'
                return 1
                ;;
            namespace_malformed:mnt)
                printf 'net:[4026531841]\n'
                return 0
                ;;
            namespace_malformed:net)
                printf 'net:[bad]\n'
                return 0
                ;;
            namespace_empty:pid_for_children)
                return 0
                ;;
        esac
        case "$name" in
            pid) printf 'pid:[4026532190]\n' ;;
            pid_for_children) printf 'pid:[4026532192]\n' ;;
            mnt) printf 'mnt:[4026531841]\n' ;;
            net) printf 'net:[4026531840]\n' ;;
            uts) printf 'uts:[4026531838]\n' ;;
            ipc) printf 'ipc:[4026531839]\n' ;;
            user) printf 'user:[4026531837]\n' ;;
            cgroup) printf 'cgroup:[4026531835]\n' ;;
            time) printf 'time:[4026531834]\n' ;;
            time_for_children) printf 'time:[4026532200]\n' ;;
            *) return 1 ;;
        esac
    }

    read_task_status() {
        case "$scenario" in
            thread_signal_unavailable) return 1 ;;
            thread_signal_malformed)
                printf 'SigPnd:\tbad\n'
                printf 'SigBlk:\t0000000000000000\n'
                return 0
                ;;
        esac

        printf 'SigPnd:\t0000000000000200\n'
        printf 'SigBlk:\t0000000000000a00\n'
    }

    read_task_wchan() {
        local tid=$2
        if [[ $tid == 123 ]]; then
            case "$scenario" in
                wchan_zero|zombie|stopped|traced) printf '0\n' ;;
                wchan_unavailable) return 1 ;;
                wchan_invalid) printf 'bad channel\n' ;;
                *) printf 'futex_do_wait\n' ;;
            esac
        elif [[ $tid == 124 ]]; then
            : > "$THREAD_MARKER_FILE"
            if [[ $scenario == worker_d ]]; then
                printf 'io_schedule\n'
            else
                printf 'pipe_read\n'
            fi
        else
            printf 'unix_stream_data_wait\n'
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

run_case "sleeping process has no state finding" 0 '^No diagnostic findings\.$' '' mock_collect_identity stable
run_case "zombie finding" 0 '^\[INFO\] PROCESS_ZOMBIE:' '' mock_collect_identity zombie
run_case "stopped process finding" 0 '^\[INFO\] PROCESS_STOPPED:' '' mock_collect_identity stopped
run_case "trace stop is distinct from signal stop" 0 '^No diagnostic findings\.$' '' mock_collect_identity traced

run_case "user CPU ticks" 0 '^User CPU ticks: 10$' '' mock_collect_identity stable
run_case "system CPU ticks" 0 '^System CPU ticks: 2$' '' mock_collect_identity stable
run_case "leader raw priority" 0 '^Raw priority \(leader\): 20$' '' mock_collect_identity stable
run_case "leader nice" 0 '^Nice \(leader\): 0$' '' mock_collect_identity stable
run_case "leader policy" 0 '^Policy ID \(leader\): 0$' '' mock_collect_identity stable
run_case "leader voluntary switches" 0 '^Voluntary context switches \(leader\): 100$' '' mock_collect_identity stable
run_case "leader involuntary switches" 0 '^Involuntary context switches \(leader\): 20$' '' mock_collect_identity stable
run_case "leader CPU affinity" 0 '^Allowed CPUs \(leader\): 0-1$' '' mock_collect_identity stable
run_case "missing scheduling field" 0 '^Voluntary context switches \(leader\): Unavailable$' '' mock_collect_identity missing_scheduling

run_case "virtual memory" 0 '^Virtual memory \(KiB\): 32768$' '' mock_collect_identity stable
run_case "resident memory" 0 '^Resident memory \(KiB\): 8192$' '' mock_collect_identity stable
run_case "peak virtual memory" 0 '^Peak virtual memory \(KiB\): 65536$' '' mock_collect_identity stable
run_case "peak resident memory" 0 '^Peak resident memory \(KiB\): 16384$' '' mock_collect_identity stable
run_case "anonymous RSS" 0 '^Anonymous resident memory \(KiB\): 4096$' '' mock_collect_identity stable
run_case "file-backed RSS" 0 '^File-backed resident memory \(KiB\): 4096$' '' mock_collect_identity stable
run_case "zero shmem RSS" 0 '^Shmem resident memory \(KiB\): 0$' '' mock_collect_identity stable
run_case "zero swap" 0 '^Anonymous private swap \(KiB\): 0$' '' mock_collect_identity stable
run_case "minor page faults" 0 '^Minor page faults: 37$' '' mock_collect_identity stable
run_case "major page faults" 0 '^Major page faults: 2$' '' mock_collect_identity stable
run_case "missing memory field" 0 '^Resident memory \(KiB\): Unavailable$' '' mock_collect_identity missing_memory
run_case "zombie memory unavailable" 0 '^Virtual memory \(KiB\): Unavailable$' '' mock_collect_identity zombie
run_case "negative memory value" 0 '^Virtual memory \(KiB\): Unavailable$' '' mock_collect_identity malformed_memory
run_case "invalid memory unit" 0 '^Resident memory \(KiB\): Unavailable$' '' mock_collect_identity malformed_memory
run_case "trailing memory value" 0 '^Anonymous private swap \(KiB\): Unavailable$' '' mock_collect_identity malformed_memory
run_case "invalid minor faults" 0 '^Minor page faults: Unavailable$' '' mock_collect_identity malformed_faults
run_case "negative major faults" 0 '^Major page faults: Unavailable$' '' mock_collect_identity malformed_faults

run_case "open descriptors" 0 '^Open descriptors: 3$' '' mock_collect_identity stable
run_case "open file soft limit" 0 '^Soft limit: 64$' '' mock_collect_identity stable
run_case "open file hard limit" 0 '^Hard limit: 524288$' '' mock_collect_identity stable
run_case "descriptor utilization" 0 '^Utilization: 4\.69%$' '' mock_collect_identity stable
run_case "available descriptor numbers" 0 '^Available descriptor numbers: 61$' '' mock_collect_identity stable
run_case "healthy descriptor status" 0 '^Status: OK$' '' mock_collect_identity stable
run_case "empty directory is zero descriptors" 0 '^Open descriptors: 0$' '' mock_collect_identity empty_fds
run_case "zero utilization" 0 '^Utilization: 0\.00%$' '' mock_collect_identity empty_fds
run_case "unreadable directory" 0 '^Open descriptors: Unavailable$' '' mock_collect_identity fds_unavailable
run_case "partial directory listing discarded" 0 '^Open descriptors: Unavailable$' '' mock_collect_identity partial_fds
run_case "malformed directory listing discarded" 0 '^Open descriptors: Unavailable$' '' mock_collect_identity malformed_fds
run_case "unreadable limits retain count" 0 '^Open descriptors: 3$' '' mock_collect_identity limits_unavailable
run_case "unreadable limits" 0 '^Soft limit: Unavailable$' '' mock_collect_identity limits_unavailable
run_case "malformed limits" 0 '^Soft limit: Unavailable$' '' mock_collect_identity malformed_limits
run_case "missing limit means unknown utilization" 0 '^Utilization: Unavailable$' '' mock_collect_identity limits_unavailable
run_case "unlimited soft limit" 0 '^Soft limit: unlimited$' '' mock_collect_identity unlimited
run_case "unlimited utilization not applicable" 0 '^Utilization: Not applicable$' '' mock_collect_identity unlimited
run_case "zero limit utilization not applicable" 0 '^Utilization: Not applicable$' '' mock_collect_identity zero_limit
run_case "zero limit has no allocatable numbers" 0 '^Available descriptor numbers: 0$' '' mock_collect_identity zero_limit
run_case "zero limit warning" 0 '^\[WARNING\] FD_LIMIT_REACHED:' '' mock_collect_identity zero_limit
run_case "sparse descriptor count" 0 '^Open descriptors: 4$' '' mock_collect_identity sparse
run_case "sparse entries below limit" 0 '^Descriptors below soft limit: 3$' '' mock_collect_identity sparse
run_case "sparse entries above limit" 0 '^Descriptors at or above soft limit: 1$' '' mock_collect_identity sparse
run_case "sparse available slot" 0 '^Available descriptor numbers: 1$' '' mock_collect_identity sparse
run_case "sparse utilization" 0 '^Utilization: 75\.00%$' '' mock_collect_identity sparse
run_case "sparse no false alert" 0 '^No diagnostic findings\.$' '' mock_collect_identity sparse
run_case "below warning threshold" 0 '^No diagnostic findings\.$' '' mock_collect_identity below_threshold
run_case "near limit utilization" 0 '^Utilization: 90\.00%$' '' mock_collect_identity near
run_case "near limit finding" 0 '^\[WARNING\] FD_LIMIT_NEAR:' '' mock_collect_identity near
run_case "exhausted utilization" 0 '^Utilization: 100\.00%$' '' mock_collect_identity exhausted
run_case "exhausted available numbers" 0 '^Available descriptor numbers: 0$' '' mock_collect_identity exhausted
run_case "exhausted finding" 0 '^\[WARNING\] FD_LIMIT_REACHED:' '' mock_collect_identity exhausted
run_case "unreadable descriptors no false alert" 0 '^No diagnostic findings\.$' '' mock_collect_identity fds_unavailable

run_case "leader wait state" 0 '^Leader state: S$' '' mock_collect_identity stable
run_case "leader wait channel" 0 '^Leader wait channel: futex_do_wait$' '' mock_collect_identity stable
run_case "zero wait channel is not proof of running" 0 '^Leader wait channel: Not reported$' '' mock_collect_identity wchan_zero
run_case "unreadable wait channel" 0 '^Leader wait channel: Unavailable$' '' mock_collect_identity wchan_unavailable
run_case "invalid wait channel" 0 '^Leader wait channel: Unavailable$' '' mock_collect_identity wchan_invalid
run_case "single leader thread" 0 '^Thread 123: S \| futex_do_wait$' '' mock_collect_identity stable
run_case "different worker wait channel" 0 '^Thread 124: S \| pipe_read$' '' mock_collect_identity multithread
run_case "socket worker wait channel" 0 '^Thread 125: S \| unix_stream_data_wait$' '' mock_collect_identity multithread
run_case "thread total" 0 '^Thread entries enumerated: 3$' '' mock_collect_identity multithread
run_case "thread sample count" 0 '^Threads sampled: 3$' '' mock_collect_identity multithread
run_case "complete thread scan" 0 '^Thread state scan: Complete$' '' mock_collect_identity multithread
run_case "no alarm for interruptible sleep" 0 '^No diagnostic findings\.$' '' mock_collect_identity multithread
run_case "leader D finding" 0 '^\[WARNING\] THREAD_UNINTERRUPTIBLE_SLEEP:' '' mock_collect_identity leader_d
run_case "leader D with unreadable task directory" 0 '^\[WARNING\] THREAD_UNINTERRUPTIBLE_SLEEP:' '' mock_collect_identity leader_d_no_tasks
run_case "nonleader D finding" 0 '^\[WARNING\] THREAD_UNINTERRUPTIBLE_SLEEP:' '' mock_collect_identity worker_d
run_case "nonleader D row" 0 '^Thread 124: D \| io_schedule$' '' mock_collect_identity worker_d
run_case "D sample count" 0 '^Sampled threads in D state: 1$' '' mock_collect_identity worker_d
run_case "unreadable task directory" 0 '^Thread state scan: Unavailable$' '' mock_collect_identity tasks_unavailable
run_case "failed task listing discarded" 0 '^Thread entries enumerated: Unavailable$' '' mock_collect_identity tasks_partial
run_case "malformed task list discarded" 0 '^Thread state scan: Unavailable$' '' mock_collect_identity tasks_malformed
run_case "duplicate task entries discarded" 0 '^Thread state scan: Unavailable$' '' mock_collect_identity tasks_duplicate
run_case "empty task list is partial" 0 '^Thread state scan: Partial$' '' mock_collect_identity tasks_empty
run_case "unreadable thread state" 0 '^Thread 124: Unavailable \| Unavailable$' '' mock_collect_identity thread_unreadable
run_case "disappearing thread state discarded" 0 '^Thread 124: Unavailable \| Unavailable$' '' mock_collect_identity thread_disappeared
run_case "reused TID evidence discarded" 0 '^Thread 124: Unavailable \| Unavailable$' '' mock_collect_identity thread_reused
run_case "failed task read tracked" 0 '^Threads unavailable: 1$' '' mock_collect_identity thread_reused
run_case "partial thread state scan" 0 '^Thread state scan: Partial$' '' mock_collect_identity thread_reused
run_case "thread sample cap" 0 '^Threads sampled: 64$' '' mock_collect_identity thread_cap
run_case "threads omitted by cap" 0 '^Threads omitted: 1$' '' mock_collect_identity thread_cap
run_case "capped sample not complete" 0 '^Thread state scan: Partial$' '' mock_collect_identity thread_cap

run_case "signal queue count" 0 '^Queued signals \(real UID\): 1$' '' mock_collect_identity stable
run_case "signal queue limit" 0 '^Signal queue limit \(process\): 14437$' '' mock_collect_identity stable
run_case "empty leader pending mask" 0 '^Leader pending signals: 0000000000000000 \(None\)$' '' mock_collect_identity stable
run_case "process shared pending mask" 0 '^Shared pending signals: 0000000000000800 \(SIGUSR2\)$' '' mock_collect_identity stable
run_case "leader blocked signal names" 0 '^Leader blocked signals: 0000000000000a00 \(SIGUSR1, SIGUSR2\)$' '' mock_collect_identity stable
run_case "process ignored signal" 0 '^Ignored signals \(process\): 0000000000001000 \(SIGPIPE\)$' '' mock_collect_identity stable
run_case "process caught signal" 0 '^Caught signals \(process\): 0000000000000200 \(SIGUSR1\)$' '' mock_collect_identity stable
run_case "uppercase signal mask normalized" 0 '^Leader blocked signals: 0000000000000a00 \(SIGUSR1, SIGUSR2\)$' '' mock_collect_identity signal_uppercase
run_case "highest signal bit decoded without overflow" 0 '^Leader blocked signals: 8000000000000000 \((SIG[A-Z0-9_+.-]+|Signal-64)\)$' '' mock_collect_identity signal_high
run_case "missing signal queue" 0 '^Queued signals \(real UID\): Unavailable$' '' mock_collect_identity signals_missing
run_case "missing pending mask" 0 '^Shared pending signals: Unavailable$' '' mock_collect_identity signals_missing
run_case "malformed queue rejected" 0 '^Signal queue limit \(process\): Unavailable$' '' mock_collect_identity signals_malformed
run_case "malformed hex rejected" 0 '^Leader pending signals: Unavailable$' '' mock_collect_identity signals_malformed
run_case "short mask rejected" 0 '^Leader blocked signals: Unavailable$' '' mock_collect_identity signals_malformed
run_case "trailing signal mask data rejected" 0 '^Ignored signals \(process\): Unavailable$' '' mock_collect_identity signals_malformed
run_case "leader thread masks reused" 0 '^Thread 123 signals: Pending=0000000000000000 \(None\) \| Blocked=0000000000000a00 \(SIGUSR1, SIGUSR2\)$' '' mock_collect_identity stable
run_case "worker thread pending mask" 0 '^Thread 124 signals: Pending=0000000000000200 \(SIGUSR1\) \| Blocked=0000000000000a00 \(SIGUSR1, SIGUSR2\)$' '' mock_collect_identity multithread
run_case "unreadable worker masks" 0 '^Thread 124 signals: Pending=Unavailable \| Blocked=Unavailable$' '' mock_collect_identity thread_signal_unavailable
run_case "independent mask validation" 0 '^Thread 124 signals: Pending=Unavailable \| Blocked=0000000000000000 \(None\)$' '' mock_collect_identity thread_signal_malformed
run_case "reused TID signal masks discarded" 0 '^Thread 124 signals: Pending=Unavailable \| Blocked=Unavailable$' '' mock_collect_identity thread_reused
run_case "disappearing TID signal masks discarded" 0 '^Thread 124 signals: Pending=Unavailable \| Blocked=Unavailable$' '' mock_collect_identity thread_disappeared
run_case "pending blocked signals no automatic finding" 0 '^No diagnostic findings\.$' '' mock_collect_identity stable

run_case "nested PID hierarchy normalized" 0 '^PID hierarchy \(NSpid\): 123 2 1$' '' mock_collect_identity stable
run_case "nested TGID hierarchy" 0 '^TGID hierarchy \(NStgid\): 123 2 1$' '' mock_collect_identity stable
run_case "process group hierarchy" 0 '^Process group hierarchy \(NSpgid\): 123 2 1$' '' mock_collect_identity stable
run_case "session hierarchy" 0 '^Session hierarchy \(NSsid\): 100 3 1$' '' mock_collect_identity stable
run_case "visible namespace levels" 0 '^Visible PID namespace levels: 3$' '' mock_collect_identity stable
run_case "innermost PID" 0 '^Innermost PID \(NSpid\): 1$' '' mock_collect_identity stable
run_case "single PID namespace level" 0 '^Visible PID namespace levels: 1$' '' mock_collect_identity namespace_single
run_case "single PID" 0 '^Innermost PID \(NSpid\): 123$' '' mock_collect_identity namespace_single
run_case "PID namespace" 0 '^pid: pid:\[4026532190\]$' '' mock_collect_identity stable
run_case "PID namespace for children" 0 '^pid_for_children: pid:\[4026532192\]$' '' mock_collect_identity stable
run_case "mount namespace" 0 '^mnt: mnt:\[4026531841\]$' '' mock_collect_identity stable
run_case "network namespace" 0 '^net: net:\[4026531840\]$' '' mock_collect_identity stable
run_case "UTS namespace" 0 '^uts: uts:\[4026531838\]$' '' mock_collect_identity stable
run_case "IPC namespace" 0 '^ipc: ipc:\[4026531839\]$' '' mock_collect_identity stable
run_case "user namespace" 0 '^user: user:\[4026531837\]$' '' mock_collect_identity stable
run_case "cgroup namespace" 0 '^cgroup: cgroup:\[4026531835\]$' '' mock_collect_identity stable
run_case "time namespace" 0 '^time: time:\[4026531834\]$' '' mock_collect_identity stable
run_case "time namespace for children" 0 '^time_for_children: time:\[4026532200\]$' '' mock_collect_identity stable
run_case "failed namespace link discarded" 0 '^pid: Unavailable$' '' mock_collect_identity namespace_unavailable
run_case "independent namespace link availability" 0 '^net: net:\[4026531840\]$' '' mock_collect_identity namespace_unavailable
run_case "namespace link type mismatch" 0 '^mnt: Unavailable$' '' mock_collect_identity namespace_malformed
run_case "nonnumeric namespace inode" 0 '^net: Unavailable$' '' mock_collect_identity namespace_malformed
run_case "empty namespace link" 0 '^pid_for_children: Unavailable$' '' mock_collect_identity namespace_empty
run_case "missing PID hierarchy" 0 '^PID hierarchy \(NSpid\): Unavailable$' '' mock_collect_identity namespace_ids_missing
run_case "missing hierarchy not zero levels" 0 '^Visible PID namespace levels: Unavailable$' '' mock_collect_identity namespace_ids_missing
run_case "malformed PID hierarchy" 0 '^PID hierarchy \(NSpid\): Unavailable$' '' mock_collect_identity namespace_ids_malformed
run_case "zero TGID rejected" 0 '^TGID hierarchy \(NStgid\): Unavailable$' '' mock_collect_identity namespace_ids_malformed
run_case "negative process group rejected" 0 '^Process group hierarchy \(NSpgid\): Unavailable$' '' mock_collect_identity namespace_ids_malformed
run_case "noncanonical session ID rejected" 0 '^Session hierarchy \(NSsid\): Unavailable$' '' mock_collect_identity namespace_ids_malformed
run_case "PID does not match procfs view" 0 '^PID hierarchy \(NSpid\): Unavailable$' '' mock_collect_identity namespace_pid_mismatch
run_case "TGID does not match procfs view" 0 '^TGID hierarchy \(NStgid\): Unavailable$' '' mock_collect_identity namespace_pid_mismatch
run_case "zero process group preserved" 0 '^Process group hierarchy \(NSpgid\): 100 0$' '' mock_collect_identity namespace_group_zero
run_case "zero session ID preserved" 0 '^Session hierarchy \(NSsid\): 100 0$' '' mock_collect_identity namespace_group_zero
run_case "namespace isolation no automatic finding" 0 '^No diagnostic findings\.$' '' mock_collect_identity stable

# Compare in the subshell; never print unsanitized fixture data on failure.
assert_escaped_text() {
    [[ $(escape_text "$1") == "$2" ]]
}

assert_escaped_metadata() {
    local -A metadata=(
        [version]=test [format]=text [observer_euid]=1000
        [observer_hostname]=$'node\xc2\x9b'
        [kernel_release]=$'kernel\x7f'
    )
    local output
    output=$(render_report_metadata metadata)
    [[ $output == *'Observer hostname: node\xC2\x9B'* &&
       $output == *'Kernel release: kernel\x7F'* ]]
}

assert_escaped_cgroup_paths() {
    local -A metrics=(
        [path]=$'/service\xc2\x9b'
        [directory]=$'/sys/fs/cgroup/service\xc2\x9b'
        [mount_root]='/root\literal'
    )
    local output
    output=$(render_cgroup_metrics metrics)
    [[ $output == *'Cgroup path (reader namespace): /service\xC2\x9B'* &&
       $output == *'Resolved directory: /sys/fs/cgroup/service\xC2\x9B'* &&
       $output == *'Cgroup2 mount root: /root\\literal'* ]]
}

run_case "printable ASCII text preserved" 0 '' '' assert_escaped_text 'triage ) test' 'triage ) test'
run_case "text control bytes escaped" 0 '' '' assert_escaped_text $'a\x1b[31m\r\n\t\x7f' 'a\x1B[31m\x0D\x0A\x09\x7F'
run_case "text high bytes escaped" 0 '' '' assert_escaped_text $'\x80\x9b\xff\xc2\xa3' '\x80\x9B\xFF\xC2\xA3'
run_case "literal text backslash escaped" 0 '' '' assert_escaped_text 'name\x1B' 'name\\x1B'
run_case "empty text preserved" 0 '' '' assert_escaped_text '' ''
run_case "observer text fields escaped" 0 '' '' assert_escaped_metadata
run_case "cgroup text paths escaped" 0 '' '' assert_escaped_cgroup_paths

printf '\nResults: %s passed, %s failed\n' "$passed" "$failed"
[[ $failed -eq 0 ]]
