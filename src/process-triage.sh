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

    printf '[PROCESS IDENTITY]\n'
    printf 'Name: %s\n' "${fields[Name]}"
    printf 'PID: %s\n' "${fields[Pid]}"
    printf 'PPID: %s\n' "${fields[PPid]}"
    printf 'TGID: %s\n' "${fields[Tgid]}"
    printf 'Start time (clock ticks since boot): %s\n' "$start_before"
    printf 'State: %s\n' "${fields[State]}"
    printf 'Threads: %s\n' "${fields[Threads]}"
    printf 'Real UID: %s\n' "$real_uid"
    printf 'Effective UID: %s\n' "$effective_uid"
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

    collect_process_identity "$2"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
