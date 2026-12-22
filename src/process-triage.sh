#!/usr/bin/env bash

set -uo pipefail

usage() {
    printf 'Usage: process-triage --pid PID\n'
}

fail() {
    local exit_code=$1
    shift
    printf 'Error: %s\n' "$*" >&2
    exit "$exit_code"
}

parse_process_stat_fields() {
    local pid=$1 stat_line=$2
    local -n fields_out=$3
    local stat_tail
    local -a parsed=()

    [[ $stat_line == "$pid ("*") "* ]] || return 1

    # Field 3 starts after the final closing parenthesis of comm.
    stat_tail=${stat_line##*) }
    IFS=' ' read -r -a parsed <<< "$stat_tail"
    [[ ${parsed[19]:-} =~ ^[0-9]+$ ]] || return 1
    fields_out=("${parsed[@]}")
}

parse_process_starttime() {
    local -a stat_fields=()

    parse_process_stat_fields "$1" "$2" stat_fields || return 1
    printf '%s\n' "${stat_fields[19]}"
}

read_process_stat() {
    cat -- "/proc/$1/stat" 2>/dev/null
}

read_process_starttime() {
    local pid=$1 stat_line

    if ! stat_line=$(read_process_stat "$pid"); then
        return 1
    fi

    parse_process_starttime "$pid" "$stat_line"
}

read_process_status() {
    local pid=$1
    cat -- "/proc/$pid/status" 2>/dev/null
}

collect_process_snapshot() {
    local pid=$1
    local -n identity_ref=$2 scheduling_ref=$3
    local content line key value stat_line clock_ticks
    local real_uid effective_uid
    local start_before start_after
    local -A fields=()
    local -a stat_fields=()

    if ! stat_line=$(read_process_stat "$pid") ||
       ! parse_process_stat_fields "$pid" "$stat_line" stat_fields; then
        fail 1 "Unable to read process starttime for PID $pid"
    fi
    start_before=${stat_fields[19]}

    if ! content=$(read_process_status "$pid"); then
        fail 1 "Unable to read process status for PID $pid"
    fi

    while IFS= read -r line; do
        key=${line%%:*}
        value=${line#*:}

        case "$key" in
            Name|State|Tgid|Pid|PPid|Uid|Threads|\
            voluntary_ctxt_switches|nonvoluntary_ctxt_switches|Cpus_allowed_list)
                fields["$key"]=${value#$'\t'}
                ;;
        esac
    done <<< "$content"

    for key in Name State Tgid Pid PPid Uid Threads; do
        if [[ -z ${fields[$key]+present} ]]; then
            fail 1 "Missing process status field: $key"
        fi
    done

    if [[ ${fields[Pid]} != "$pid" ||
          ${fields[Tgid]} != "$pid" ]]; then
        fail 1 "PID $pid is not a thread group leader"
    fi

    read -r real_uid effective_uid _ <<< "${fields[Uid]}"

    clock_ticks=$(getconf CLK_TCK 2>/dev/null) || clock_ticks=
    # CPU counters are process-wide; other scheduler fields describe the leader.
    scheduling_ref=(
        [user_ticks]="${stat_fields[11]:-}"
        [system_ticks]="${stat_fields[12]:-}"
        [clock_ticks]="$clock_ticks"
        [priority]="${stat_fields[15]:-}"
        [nice]="${stat_fields[16]:-}"
        [policy]="${stat_fields[38]:-}"
        [voluntary]="${fields[voluntary_ctxt_switches]:-}"
        [involuntary]="${fields[nonvoluntary_ctxt_switches]:-}"
        [allowed_cpus]="${fields[Cpus_allowed_list]:-}"
    )
    for key in user_ticks system_ticks policy voluntary involuntary; do
        [[ ${scheduling_ref[$key]} =~ ^[0-9]+$ ]] || scheduling_ref[$key]=
    done
    for key in priority nice; do
        [[ ${scheduling_ref[$key]} =~ ^-?[0-9]+$ ]] || scheduling_ref[$key]=
    done
    [[ $clock_ticks =~ ^[1-9][0-9]*$ ]] || scheduling_ref[clock_ticks]=
    if [[ ! ${scheduling_ref[allowed_cpus]} =~ ^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$ ]]; then
        scheduling_ref[allowed_cpus]=
    fi

    if ! start_after=$(read_process_starttime "$pid"); then
        fail 1 "Unable to verify process identity for PID $pid"
    fi

    [[ $start_before == "$start_after" ]] ||
        fail 1 "Process identity changed during collection for PID $pid"

    identity_ref=(
        [name]="${fields[Name]}"
        [pid]="${fields[Pid]}"
        [ppid]="${fields[PPid]}"
        [tgid]="${fields[Tgid]}"
        [starttime]="$start_before"
        [state]="${fields[State]}"
        [state_code]="${fields[State]:0:1}"
        [threads]="${fields[Threads]}"
        [real_uid]="$real_uid"
        [effective_uid]="$effective_uid"
    )
}

collect_state_findings() {
    local state_code=$1
    local -n findings_ref=$2

    # A single state observation is informational; persistence is unknown.
    case "$state_code" in
        Z) findings_ref+=(PROCESS_ZOMBIE) ;;
        T) findings_ref+=(PROCESS_STOPPED) ;;
    esac
}

describe_finding() {
    local code=$1
    local -n severity_ref=$2 message_ref=$3

    case "$code" in
        PROCESS_ZOMBIE)
            severity_ref=INFO
            message_ref="Process has exited and awaits reaping; investigate if persistent."
            ;;
        PROCESS_STOPPED)
            severity_ref=INFO
            message_ref="Process is stopped; confirm whether suspension is intentional."
            ;;
        *)
            fail 1 "Unknown finding code: $code"
            ;;
    esac
}

render_process_identity() {
    local -n identity_ref=$1

    printf '[PROCESS IDENTITY]\n'
    printf 'Name: %s\n' "${identity_ref[name]}"
    printf 'PID: %s\n' "${identity_ref[pid]}"
    printf 'PPID: %s\n' "${identity_ref[ppid]}"
    printf 'TGID: %s\n' "${identity_ref[tgid]}"
    printf 'Start time (clock ticks since boot): %s\n' "${identity_ref[starttime]}"
    printf 'State: %s\n' "${identity_ref[state]}"
    printf 'Threads: %s\n' "${identity_ref[threads]}"
    printf 'Real UID: %s\n' "${identity_ref[real_uid]}"
    printf 'Effective UID: %s\n' "${identity_ref[effective_uid]}"
}

render_scheduling() {
    local -n scheduling_ref=$1

    printf '\n[SCHEDULING]\n'
    printf 'User CPU ticks: %s\n' "${scheduling_ref[user_ticks]:-Unavailable}"
    printf 'System CPU ticks: %s\n' "${scheduling_ref[system_ticks]:-Unavailable}"
    printf 'Clock ticks per second: %s\n' "${scheduling_ref[clock_ticks]:-Unavailable}"
    printf 'Nice (leader): %s\n' "${scheduling_ref[nice]:-Unavailable}"
    printf 'Raw priority (leader): %s\n' "${scheduling_ref[priority]:-Unavailable}"
    printf 'Policy ID (leader): %s\n' "${scheduling_ref[policy]:-Unavailable}"
    printf 'Voluntary context switches (leader): %s\n' "${scheduling_ref[voluntary]:-Unavailable}"
    printf 'Involuntary context switches (leader): %s\n' "${scheduling_ref[involuntary]:-Unavailable}"
    printf 'Allowed CPUs (leader): %s\n' "${scheduling_ref[allowed_cpus]:-Unavailable}"
}

render_diagnostic_findings() {
    local -n findings_ref=$1
    local code severity message

    printf '\n[DIAGNOSTIC FINDINGS]\n'

    if (( ${#findings_ref[@]} == 0 )); then
        printf 'No state-based findings.\n'
        return 0
    fi

    for code in "${findings_ref[@]}"; do
        describe_finding "$code" severity message
        printf '[%s] %s: %s\n' "$severity" "$code" "$message"
    done
}

report_process() {
    local pid=$1
    local -A identity=() scheduling=()
    local -a findings=()

    collect_process_snapshot "$pid" identity scheduling
    collect_state_findings "${identity[state_code]}" findings

    render_process_identity identity
    render_scheduling scheduling
    render_diagnostic_findings findings
}

main() {
    if [[ $# -eq 1 && ${1:-} == --help ]]; then
        usage
        exit 0
    fi

    if [[ $# -ne 2 || ${1:-} != --pid ]]; then
        usage >&2
        exit 2
    fi

    [[ $2 =~ ^[1-9][0-9]*$ ]] || fail 2 "Invalid PID: $2"

    report_process "$2"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
