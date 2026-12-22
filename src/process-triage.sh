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

parse_process_starttime() {
    local pid=$1 stat_line=$2
    local stat_tail
    local -a stat_fields=()

    [[ $stat_line == "$pid ("*") "* ]] || return 1

    # Field 3 starts after the final closing parenthesis of comm.
    stat_tail=${stat_line##*) }
    IFS=' ' read -r -a stat_fields <<< "$stat_tail"
    [[ ${stat_fields[19]:-} =~ ^[0-9]+$ ]] || return 1

    printf '%s\n' "${stat_fields[19]}"
}

read_process_starttime() {
    local pid=$1 stat_line

    if ! stat_line=$(cat -- "/proc/$pid/stat" 2>/dev/null); then
        return 1
    fi

    parse_process_starttime "$pid" "$stat_line"
}

read_process_status() {
    local pid=$1
    cat -- "/proc/$pid/status" 2>/dev/null
}

collect_process_identity() {
    local pid=$1
    local -n identity_ref=$2
    local content line key value
    local real_uid effective_uid
    local start_before start_after
    local -A fields=()

    if ! start_before=$(read_process_starttime "$pid"); then
        fail 1 "Unable to read process starttime for PID $pid"
    fi

    if ! content=$(read_process_status "$pid"); then
        fail 1 "Unable to read process status for PID $pid"
    fi

    while IFS= read -r line; do
        key=${line%%:*}
        value=${line#*:}

        case "$key" in
            Name|State|Tgid|Pid|PPid|Uid|Threads)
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
    local -A identity=()
    local -a findings=()

    collect_process_identity "$pid" identity
    collect_state_findings "${identity[state_code]}" findings

    render_process_identity identity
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
