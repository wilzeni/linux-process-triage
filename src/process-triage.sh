#!/usr/bin/env bash

# SPDX-License-Identifier: MIT
# MIT License
#
# Copyright (c) 2026 Wilbert Zeni
#
# Permission is hereby granted, free of charge, to any person obtaining a copy
# of this software and associated documentation files (the "Software"), to deal
# in the Software without restriction, including without limitation the rights
# to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
# copies of the Software, and to permit persons to whom the Software is
# furnished to do so, subject to the following conditions:
#
# The above copyright notice and this permission notice shall be included in all
# copies or substantial portions of the Software.
#
# THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
# IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
# FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
# AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
# LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
# OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
# SOFTWARE.

set -uo pipefail

readonly TRIAGE_VERSION='0.1.0'

# Render untrusted text as printable ASCII, independently of the caller's
# locale. Escape literal backslashes so encoded bytes remain unambiguous.
# Keep original values in the snapshot and let the JSON encoder handle them.
escape_text() {
    local value=$1 byte ordinal encoded result=
    local LC_ALL=C
    local -i i

    for ((i=0; i<${#value}; i++)); do
        byte=${value:i:1}
        case "$byte" in
            \\) result+='\\' ;;
            [[:print:]]) result+=$byte ;;
            *)
                printf -v ordinal '%d' "'$byte"
                printf -v encoded '\\x%02X' "$(( ordinal & 255 ))"
                result+=$encoded
                ;;
        esac
    done
    printf '%s' "$result"
}

usage() {
    printf 'Usage: process-triage --pid PID\n'
    printf '       process-triage --pid PID --format text|json\n'
    printf '       process-triage --version\n'
    printf '       process-triage --help\n'
}

fail() {
    local exit_code=$1
    shift
    printf 'Error: %s\n' "$(escape_text "$*")" >&2
    exit "$exit_code"
}

# Validate the observer before reading any target process files.
runtime_has_command() {
    command -v "$1" >/dev/null 2>&1
}

require_supported_bash() {
    local major=$1

    [[ $major =~ ^[0-9]+$ ]] && (( major >= 5 )) ||
        fail 1 "Bash 5.0 or newer is required"
}

read_runtime_system() {
    LC_ALL=C uname -s 2>/dev/null
}

read_runtime_procfs_type() {
    LC_ALL=C stat -fc '%T' -- /proc 2>/dev/null
}

runtime_procfs_readable() {
    [[ -r /proc/self/stat && -r /proc/self/status ]]
}

warn_optional_dependency() {
    local dependency=$1 impact=$2

    if ! runtime_has_command "$dependency"; then
        printf 'Warning: Optional dependency not found: %s (%s)\n' \
            "$dependency" "$impact" >&2
    fi
}

validate_runtime_environment() {
    local dependency system fs_type

    require_supported_bash "${BASH_VERSINFO[0]}"

    for dependency in cat uname stat; do
        runtime_has_command "$dependency" ||
            fail 1 "Missing required dependency: $dependency"
    done

    if ! system=$(read_runtime_system) || [[ $system != Linux ]]; then
        fail 1 "A Linux environment is required"
    fi

    # A directory called /proc is not sufficient: require a procfs mount.
    if ! fs_type=$(read_runtime_procfs_type) || [[ $fs_type != proc ]]; then
        fail 1 "Unable to verify a procfs mount at /proc"
    fi
    runtime_procfs_readable ||
        fail 1 "Observer process information is not readable in /proc"

    # These tools enrich evidence rather than identify the target process.
    # Warnings remain on stderr so JSON stdout is safe for automation.
    warn_optional_dependency find "descriptor and thread enumeration unavailable"
    warn_optional_dependency awk "descriptor counts and utilization unavailable"
    warn_optional_dependency getconf "clock tick rate unavailable"
    warn_optional_dependency date "UTC timestamps unavailable"
    warn_optional_dependency readlink "namespace links unavailable"
    warn_optional_dependency realpath "cgroup metric resolution unavailable"
    warn_optional_dependency findmnt "cgroup metric resolution unavailable"
}

# All report metadata describes the observer, not an inferred physical host.
read_report_timestamp() {
    LC_ALL=C date -u '+%Y-%m-%dT%H:%M:%S.%NZ' 2>/dev/null
}

read_report_hostname() {
    uname -n 2>/dev/null
}

read_report_kernel_release() {
    uname -r 2>/dev/null
}

read_report_boot_id() {
    cat -- /proc/sys/kernel/random/boot_id 2>/dev/null
}

read_report_observer_namespace() {
    readlink -- "/proc/self/ns/$1" 2>/dev/null
}

capture_timestamp() {
    local -n timestamp_out=$1
    local raw

    timestamp_out=
    if raw=$(read_report_timestamp) &&
       [[ $raw =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{9}Z$ ]]; then
        timestamp_out=$raw
    fi
}

capture_report_start() {
    local -n metadata_ref=$1
    local timestamp raw name

    capture_timestamp timestamp

    metadata_ref=(
        [version]="$TRIAGE_VERSION"
        [format]=text
        [started_at]="$timestamp"
        [completed_at]=
        [observer_hostname]=
        [kernel_release]=
        [boot_id]=
        [observer_euid]="$EUID"
    )

    if raw=$(read_report_hostname) && [[ -n $raw && ! $raw =~ [[:cntrl:]] ]]; then
        metadata_ref[observer_hostname]=$raw
    fi
    if raw=$(read_report_kernel_release) && [[ -n $raw && ! $raw =~ [[:cntrl:]] ]]; then
        metadata_ref[kernel_release]=$raw
    fi
    if raw=$(read_report_boot_id) &&
       [[ $raw =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
        metadata_ref[boot_id]=${raw,,}
    fi

    for name in pid mnt cgroup; do
        metadata_ref["observer_ns_$name"]=
        if raw=$(read_report_observer_namespace "$name") &&
           [[ $raw =~ ^$name:\[[1-9][0-9]*\]$ ]]; then
            metadata_ref["observer_ns_$name"]=$raw
        fi
    done
}

capture_report_end() {
    local -n metadata_ref=$1
    local timestamp

    # Wall-clock timestamps are evidence, not a monotonic elapsed-time clock.
    capture_timestamp timestamp
    metadata_ref[completed_at]=$timestamp
}

render_report_metadata() {
    local -n metadata_ref=$1

    printf '[EVIDENCE REPORT]\n'
    printf 'Tool version: %s\n' "${metadata_ref[version]}"
    printf 'Report format: %s\n' "${metadata_ref[format]}"
    printf 'Collection started (UTC): %s\n' "${metadata_ref[started_at]:-Unavailable}"
    printf 'Collection completed (UTC): %s\n' "${metadata_ref[completed_at]:-Unavailable}"
    printf 'Observer hostname: %s\n' "$(escape_text "${metadata_ref[observer_hostname]:-Unavailable}")"
    printf 'Kernel release: %s\n' "$(escape_text "${metadata_ref[kernel_release]:-Unavailable}")"
    printf 'Observed boot ID: %s\n' "${metadata_ref[boot_id]:-Unavailable}"
    printf 'Observer effective UID: %s\n' "${metadata_ref[observer_euid]}"
    printf 'Observer PID namespace: %s\n' "${metadata_ref[observer_ns_pid]:-Unavailable}"
    printf 'Observer mount namespace: %s\n' "${metadata_ref[observer_ns_mnt]:-Unavailable}"
    printf 'Observer cgroup namespace: %s\n' "${metadata_ref[observer_ns_cgroup]:-Unavailable}"
    printf 'Snapshot consistency: Best effort (not atomic)\n\n'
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

collect_memory_metrics() {
    local -n status_fields_ref=$1 stat_fields_ref=$2 memory_ref=$3
    local pair key status_key value

    memory_ref=()
    # /proc/PID/status reports memory sizes in kB (1024-byte units).
    for pair in virtual_kib:VmSize resident_kib:VmRSS \
        peak_virtual_kib:VmPeak peak_resident_kib:VmHWM \
        anon_rss_kib:RssAnon file_rss_kib:RssFile \
        shmem_rss_kib:RssShmem swap_kib:VmSwap; do
        key=${pair%%:*}
        status_key=${pair#*:}
        value=${status_fields_ref[$status_key]:-}
        memory_ref[$key]=
        if [[ $value =~ ^[[:blank:]]*([0-9]+)[[:blank:]]+kB[[:blank:]]*$ ]]; then
            memory_ref[$key]=${BASH_REMATCH[1]}
        fi
    done

    # Fields 10 and 12 of /proc/PID/stat exclude waited-for child faults.
    memory_ref[minor_faults]="${stat_fields_ref[7]:-}"
    memory_ref[major_faults]="${stat_fields_ref[9]:-}"
    for key in minor_faults major_faults; do
        [[ ${memory_ref[$key]} =~ ^[0-9]+$ ]] || memory_ref[$key]=
    done
}

read_process_limits() {
    cat -- "/proc/$1/limits" 2>/dev/null
}

read_process_fd_entries() {
    # Enumerate names only; never read or dereference descriptor targets.
    find "/proc/$1/fd" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null
}

collect_fd_metrics() {
    local pid=$1
    local -n fd_ref=$2
    local limits line summary total below above available utilization condition key
    local limit_pattern='^Max[[:blank:]]+open[[:blank:]]+files[[:blank:]]+(0|[1-9][0-9]*|unlimited)[[:blank:]]+(0|[1-9][0-9]*|unlimited)[[:blank:]]+files[[:blank:]]*$'

    fd_ref=(
        [open_count]= [soft_limit]= [hard_limit]=
        [below_limit]= [above_limit]= [available]= [utilization]= [condition]=
    )

    if limits=$(read_process_limits "$pid"); then
        while IFS= read -r line; do
            if [[ $line =~ $limit_pattern ]]; then
                fd_ref[soft_limit]=${BASH_REMATCH[1]}
                fd_ref[hard_limit]=${BASH_REMATCH[2]}
                break
            fi
        done <<< "$limits"
    fi

    # Stream directory entries. A failed listing must not look like zero FDs.
    # Only numbers below a finite soft limit consume newly allocatable slots.
    if ! summary=$(
        read_process_fd_entries "$pid" |
            LC_ALL=C awk -v limit="${fd_ref[soft_limit]}" '
                BEGIN { finite = (limit ~ /^(0|[1-9][0-9]*)$/) }
                $0 !~ /^(0|[1-9][0-9]*)$/ { invalid = 1; next }
                {
                    total++
                    if (finite && ($0 + 0) < (limit + 0)) below++
                }
                END {
                    if (invalid) exit 1
                    printf "%.0f", total
                    if (!finite || below > limit + 0) {
                        print " - - - - -"
                        exit
                    }
                    available = (limit + 0) - below
                    printf " %.0f %.0f %.0f ", below, total - below, available
                    if (limit + 0 > 0) printf "%.2f ", below * 100 / limit
                    else printf "- "
                    if (available == 0) print "reached"
                    else if (below * 10 >= limit * 9) print "near"
                    else print "ok"
                }
            ' 2>/dev/null
    ); then
        return 0
    fi

    read -r total below above available utilization condition <<< "$summary"
    fd_ref[open_count]=$total
    fd_ref[below_limit]=$below
    fd_ref[above_limit]=$above
    fd_ref[available]=$available
    fd_ref[utilization]=$utilization
    fd_ref[condition]=$condition
    for key in below_limit above_limit available utilization condition; do
        [[ ${fd_ref[$key]} != - ]] || fd_ref[$key]=
    done
}

normalize_signal_mask() {
    local raw_mask=$1
    local -n mask_out=$2
    local mask_pattern='^[[:blank:]]*([0-9a-fA-F]{16})[[:blank:]]*$'

    mask_out=
    if [[ $raw_mask =~ $mask_pattern ]]; then
        mask_out=${BASH_REMATCH[1],,}
    fi
}

collect_signal_metrics() {
    local -n status_fields_ref=$1 signal_ref=$2
    local pair key status_key mask queue
    local queue_pattern='^[[:blank:]]*([0-9]+)/([0-9]+)[[:blank:]]*$'

    signal_ref=([queued]= [queue_limit]=)
    queue=${status_fields_ref[SigQ]:-}
    if [[ $queue =~ $queue_pattern ]]; then
        signal_ref[queued]=${BASH_REMATCH[1]}
        signal_ref[queue_limit]=${BASH_REMATCH[2]}
    fi

    for pair in leader_pending:SigPnd shared_pending:ShdPnd \
        leader_blocked:SigBlk ignored:SigIgn caught:SigCgt; do
        key=${pair%%:*}
        status_key=${pair#*:}
        normalize_signal_mask "${status_fields_ref[$status_key]:-}" mask
        signal_ref[$key]=$mask
    done
}

# Namespace links are handles, not paths to follow or enter.
read_process_namespace() {
    readlink -- "/proc/$1/ns/$2" 2>/dev/null
}

normalize_namespace_id_list() {
    local raw=$1 allow_zero=$2
    local -n list_out=$3
    local id
    local -a ids=()
    local IFS=$' \t'
    local list_pattern='^[[:blank:]]*[0-9]+([[:blank:]]+[0-9]+)*[[:blank:]]*$'

    list_out=
    [[ $raw =~ $list_pattern ]] || return 0
    read -r -a ids <<< "$raw"

    for id in "${ids[@]}"; do
        if [[ $id == 0 && $allow_zero == yes ]]; then
            continue
        fi
        [[ $id =~ ^[1-9][0-9]*$ ]] || return 0
    done
    list_out="${ids[*]}"
}

collect_namespace_metrics() {
    local pid=$1
    local -n ns_status_ref=$2 namespace_ref=$3
    local name kind target key value allow_zero
    local -a ids=()

    namespace_ref=([levels]= [inner_pid]=)
    for name in pid pid_for_children mnt net uts ipc user cgroup time time_for_children; do
        namespace_ref[$name]=
        kind=${name%_for_children}

        # Validate the namespace type as well as its numeric inode identifier.
        if target=$(read_process_namespace "$pid" "$name") &&
           [[ $target =~ ^$kind:\[[1-9][0-9]*\]$ ]]; then
            namespace_ref[$name]=$target
        fi
    done

    # The list starts in the PID namespace associated with this procfs mount,
    # not necessarily the root namespace of the host.
    for key in NSpid NStgid NSpgid NSsid; do
        allow_zero=no
        # A process group or session outside a namespace can be reported as 0.
        case "$key" in
            NSpgid|NSsid) allow_zero=yes ;;
        esac

        normalize_namespace_id_list "${ns_status_ref[$key]:-}" "$allow_zero" value
        case "$key" in
            NSpid|NStgid)
                # The target is a thread group leader in this procfs view.
                [[ ${value%% *} == "$pid" ]] || value=
                ;;
        esac
        namespace_ref[$key]=$value
    done

    if [[ -n ${namespace_ref[NSpid]} ]]; then
        IFS=' ' read -r -a ids <<< "${namespace_ref[NSpid]}"
        namespace_ref[levels]=${#ids[@]}
        namespace_ref[inner_pid]=${ids[-1]}
    fi
}

read_process_cgroup() {
    cat -- "/proc/$1/cgroup" 2>/dev/null
}

read_cgroup_mountinfo() {
    # The paths in /proc/PID/cgroup are relative to the reader's cgroup namespace.
    cat -- /proc/self/mountinfo 2>/dev/null
}

parse_cgroup_membership() {
    local content=$1
    local -n membership_out=$2
    local line hierarchy controllers path v2_path= v1_seen=no v2_seen=no
    local pattern='^(0|[1-9][0-9]*):([^:[:cntrl:]]*):(/[^[:cntrl:]]*)$'

    membership_out=([mode]=Unavailable [path]=)
    [[ -n $content ]] || return 0

    while IFS= read -r line; do
        [[ $line =~ $pattern ]] || return 0
        hierarchy=${BASH_REMATCH[1]}
        controllers=${BASH_REMATCH[2]}
        path=${BASH_REMATCH[3]}

        if [[ $hierarchy == 0 ]]; then
            [[ -z $controllers && $v2_seen == no ]] || return 0
            v2_seen=yes
            v2_path=$path
        else
            [[ -n $controllers ]] || return 0
            v1_seen=yes
        fi
    done <<< "$content"

    if [[ $v2_seen == yes ]]; then
        membership_out[mode]=v2
        if [[ $v1_seen == yes ]]; then
            membership_out[mode]=hybrid
        fi
        membership_out[path]=$v2_path
    elif [[ $v1_seen == yes ]]; then
        membership_out[mode]=v1
    fi
}

safe_cgroup_path() {
    local path=$1
    [[ $path == /* && ! $path =~ [[:cntrl:]] ]] || return 1
    [[ $path != *' (deleted)' ]] || return 1
    [[ $path == / || ( $path != */ && $path != *//* ) ]] || return 1
    [[ /${path#/}/ != */../* && /${path#/}/ != */./* ]]
}

decode_cgroup_mount_path() {
    local encoded=$1 decoded remainder
    local -n mount_path_out=$2

    mount_path_out=
    # Reject escaped tabs/newlines instead of emitting ambiguous report paths.
    # Decode mountinfo spaces and backslashes in this order, only once.
    remainder=${encoded//\\040/}
    remainder=${remainder//\\134/}
    [[ $remainder != *\\* ]] || return 1

    decoded=${encoded//\\040/ }
    decoded=${decoded//\\134/\\}
    safe_cgroup_path "$decoded" || return 1
    mount_path_out=$decoded
}

cgroup_directory_identity() {
    local directory=$1 expected_id=$2 canonical mount_record mount_id fs_type extra

    [[ -d $directory ]] || return 1
    canonical=$(realpath -e -- "$directory" 2>/dev/null) || return 1
    [[ $canonical == "$directory" ]] || return 1

    # Verify the covering mount rather than blindly following a mountinfo prefix.
    mount_record=$(LC_ALL=C findmnt --kernel --first-only --noheadings --raw \
        --output ID,FSTYPE --target "$directory" 2>/dev/null) || return 1
    [[ $mount_record != *$'\n'* ]] || return 1
    read -r mount_id fs_type extra <<< "$mount_record"
    [[ $mount_id == "$expected_id" && $fs_type == cgroup2 && -z $extra ]] || return 1
    stat -Lc '%d:%i' -- "$directory" 2>/dev/null
}

resolve_cgroup_v2_mount() {
    local membership=$1
    local -n resolved_out=$2
    local mounts line mount_root mount_point suffix candidate fingerprint
    local -i index best_length=-1
    local -a tokens=()

    resolved_out=()
    safe_cgroup_path "$membership" || return 1
    mounts=$(read_cgroup_mountinfo) || return 1

    while IFS= read -r line; do
        IFS=' ' read -r -a tokens <<< "$line"
        (( ${#tokens[@]} >= 10 )) || continue
        [[ ${tokens[0]} =~ ^[1-9][0-9]*$ ]] || continue

        for ((index=6; index<${#tokens[@]}; index++)); do
            [[ ${tokens[index]} != - ]] || break
        done
        [[ ${tokens[index+1]:-} == cgroup2 ]] || continue
        decode_cgroup_mount_path "${tokens[3]}" mount_root || continue
        decode_cgroup_mount_path "${tokens[4]}" mount_point || continue

        if [[ $membership == "$mount_root" ]]; then
            suffix=
        elif [[ $mount_root == / ]]; then
            suffix=$membership
        elif [[ $membership == "$mount_root/"* ]]; then
            suffix=${membership#"$mount_root"}
        else
            continue
        fi

        candidate=$mount_point
        if [[ -n $suffix ]]; then
            candidate="${mount_point%/}$suffix"
        fi

        (( ${#mount_root} > best_length )) || continue
        fingerprint=$(cgroup_directory_identity "$candidate" "${tokens[0]}") || continue
        [[ $fingerprint =~ ^[0-9]+:[0-9]+$ ]] || continue
        best_length=${#mount_root}
        resolved_out=(
            [directory]="$candidate"
            [mount_id]="${tokens[0]}"
            [mount_root]="$mount_root"
            [fingerprint]="$fingerprint"
        )
    done <<< "$mounts"

    (( best_length >= 0 ))
}

read_cgroup_file() {
    local path="$1/$2" fs_type
    # Do not read a non-cgroup file shadowing a controller interface.
    [[ -f $path && ! -L $path ]] || return 1
    fs_type=$(stat -fc '%T' -- "$path" 2>/dev/null) || return 1
    [[ $fs_type == cgroup2fs ]] || return 1
    cat -- "$path" 2>/dev/null
}

read_cgroup_scalar() {
    local directory=$1 file=$2 allow_max=$3 raw
    local -n scalar_out=$4
    scalar_out=
    if raw=$(read_cgroup_file "$directory" "$file"); then
        if [[ $raw =~ ^(0|[1-9][0-9]*)$ || ( $allow_max == yes && $raw == max ) ]]; then
            scalar_out=$raw
        fi
    fi
}

collect_cgroup_counters() {
    local directory=$1 file=$2 prefix=$3
    local -n counter_out=$4
    shift 4
    local key content line counter_value
    local -A allowed=() seen=()

    for key in "$@"; do
        allowed[$key]=1
        counter_out["$prefix$key"]=
    done
    content=$(read_cgroup_file "$directory" "$file") || return 0

    while IFS= read -r line; do
        key=${line%%[[:blank:]]*}
        [[ -n $key && -n ${allowed[$key]+present} ]] || continue
        if [[ -n ${seen[$key]+present} ]]; then
            counter_out["$prefix$key"]=
            continue
        fi
        seen[$key]=1
        if [[ $line =~ ^[a-zA-Z0-9_]+[[:blank:]]+(0|[1-9][0-9]*)[[:blank:]]*$ ]]; then
            counter_value=${BASH_REMATCH[1]}
            counter_out["$prefix$key"]=$counter_value
        fi
    done <<< "$content"
}

collect_cgroup_metrics() {
    local pid=$1
    local -n cg_ref=$2
    local before after directory mode member raw file key allow_max pair value fingerprint
    local -A membership=() resolved=()

    cg_ref=([mode]=Unavailable [status]=Unavailable)
    before=$(read_process_cgroup "$pid") || return 0
    parse_cgroup_membership "$before" membership
    mode=${membership[mode]}
    member=${membership[path]}
    cg_ref[mode]=$mode
    cg_ref[path]=$member

    if [[ $mode == v1 ]]; then
        cg_ref[status]='v1 metrics not supported'
        return 0
    elif [[ $mode == Unavailable ]]; then
        return 0
    elif ! safe_cgroup_path "$member"; then
        cg_ref[status]='Unresolvable membership'
        return 0
    elif ! runtime_has_command realpath || ! runtime_has_command findmnt; then
        cg_ref[status]='Cgroup resolution dependencies unavailable'
        return 0
    elif ! resolve_cgroup_v2_mount "$member" resolved; then
        cg_ref[status]='No accessible cgroup2 mount'
        return 0
    fi

    directory=${resolved[directory]}
    cg_ref[directory]=$directory
    cg_ref[mount_root]=${resolved[mount_root]}
    cg_ref[status]=Resolved

    if raw=$(read_cgroup_file "$directory" cgroup.type); then
        case "$raw" in
            domain|'domain threaded'|'domain invalid'|threaded) cg_ref[type]=$raw ;;
        esac
    fi
    if raw=$(read_cgroup_file "$directory" cpu.max) &&
       [[ $raw =~ ^(max|[1-9][0-9]*)[[:blank:]]+([1-9][0-9]*)$ ]]; then
        cg_ref[cpu_quota]=${BASH_REMATCH[1]}
        cg_ref[cpu_period]=${BASH_REMATCH[2]}
    fi
    collect_cgroup_counters "$directory" cpu.stat cpu_ "$2" \
        usage_usec user_usec system_usec nr_periods nr_throttled throttled_usec

    for pair in memory.current:no memory.high:yes memory.max:yes \
        memory.swap.current:no memory.swap.max:yes pids.current:no pids.max:yes; do
        file=${pair%%:*}
        allow_max=${pair#*:}
        read_cgroup_scalar "$directory" "$file" "$allow_max" value
        cg_ref[$file]=$value
    done
    collect_cgroup_counters "$directory" memory.events memory_event_ "$2" \
        low high max oom oom_kill oom_group_kill
    collect_cgroup_counters "$directory" pids.events pids_event_ "$2" max

    # Do not associate observations with a process that migrated mid-collection.
    if ! after=$(read_process_cgroup "$pid"); then
        cg_ref=([mode]=Unavailable [status]='Membership verification failed')
    elif [[ $before != "$after" ]]; then
        cg_ref=([mode]=Unavailable [status]='Membership changed during collection')
    elif ! fingerprint=$(cgroup_directory_identity "$directory" "${resolved[mount_id]}") ||
         [[ $fingerprint != "${resolved[fingerprint]}" ]]; then
        cg_ref=([mode]="$mode" [path]="$member" [status]='Cgroup directory changed during collection')
    fi
}

# Compare canonical unsigned decimal strings without signed Bash overflow.
decimal_ge() {
    local left=$1 right=$2 LC_ALL=C
    [[ $left =~ ^(0|[1-9][0-9]*)$ && $right =~ ^(0|[1-9][0-9]*)$ ]] || return 1
    (( ${#left} > ${#right} )) && return 0
    (( ${#left} == ${#right} )) && [[ $left == "$right" || $left > $right ]]
}

collect_cgroup_findings() {
    local -n cg_metrics_ref=$1 findings_ref=$2

    [[ ${cg_metrics_ref[status]} == Resolved ]] || return 0

    if [[ ${cg_metrics_ref[cpu_nr_throttled]:-} =~ ^[1-9][0-9]*$ ]]; then
        findings_ref+=(CGROUP_CPU_THROTTLING_RECORDED)
    fi
    if decimal_ge "${cg_metrics_ref[memory.current]:-}" "${cg_metrics_ref[memory.max]:-}"; then
        findings_ref+=(CGROUP_MEMORY_LIMIT_REACHED)
    elif [[ ${cg_metrics_ref[memory.current]:-} != "${cg_metrics_ref[memory.high]:-}" ]] &&
         decimal_ge "${cg_metrics_ref[memory.current]:-}" "${cg_metrics_ref[memory.high]:-}"; then
        findings_ref+=(CGROUP_MEMORY_HIGH_EXCEEDED)
    fi
    if [[ ${cg_metrics_ref[memory_event_oom_kill]:-} =~ ^[1-9][0-9]*$ ]]; then
        findings_ref+=(CGROUP_OOM_KILLS_RECORDED)
    fi
    if decimal_ge "${cg_metrics_ref[pids.current]:-}" "${cg_metrics_ref[pids.max]:-}"; then
        findings_ref+=(CGROUP_TASK_LIMIT_REACHED)
    fi
    if [[ ${cg_metrics_ref[pids_event_max]:-} =~ ^[1-9][0-9]*$ ]]; then
        findings_ref+=(CGROUP_TASK_DENIALS_RECORDED)
    fi
}

read_task_status() {
    cat -- "/proc/$1/task/$2/status" 2>/dev/null
}

collect_task_signal_masks() {
    local pid=$1 tid=$2 content line key value raw_pending= raw_blocked=

    if content=$(read_task_status "$pid" "$tid"); then
        while IFS= read -r line; do
            key=${line%%:*}
            value=${line#*:}
            case "$key" in
                SigPnd) raw_pending=$value ;;
                SigBlk) raw_blocked=$value ;;
            esac
        done <<< "$content"
    fi

    normalize_signal_mask "$raw_pending" "$3"
    normalize_signal_mask "$raw_blocked" "$4"
}

read_process_task_entries() {
    find "/proc/$1/task" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null
}

read_task_stat() {
    cat -- "/proc/$1/task/$2/stat" 2>/dev/null
}

read_task_wchan() {
    cat -- "/proc/$1/task/$2/wchan" 2>/dev/null
}

collect_wait_channel() {
    local pid=$1 tid=$2 raw_channel
    local channel_pattern='^[a-zA-Z0-9_.$-]+$'
    local -n channel_out=$3

    channel_out=Unavailable
    if raw_channel=$(read_task_wchan "$pid" "$tid"); then
        if [[ $raw_channel == 0 ]]; then
            # Zero may mean a running task or a symbol that is not exposed.
            channel_out='Not reported'
        elif [[ $raw_channel =~ ^[a-zA-Z0-9_.$-]+$ ]]; then
            channel_out=$raw_channel
        fi
    fi
}

collect_wait_metrics() {
    local pid=$1 leader_state=$2
    local -n wait_ref=$3 thread_rows_ref=$4 signal_metrics_ref=$5
    local entries tid task_stat state channel starttime leader_channel pending blocked
    local -i enumerated=0 sampled=0 unavailable=0 omitted=0 d_count=0
    local -r sample_limit=64
    local -a tids=() task_fields=() verify_fields=()
    local -A seen_tids=()

    collect_wait_channel "$pid" "$pid" leader_channel
    wait_ref=(
        [leader_state]="$leader_state"
        [leader_wchan]="$leader_channel"
        [scan]=Unavailable [sample_limit]="$sample_limit"
        [enumerated]= [sampled]= [unavailable]= [omitted]= [d_count]=
    )
    thread_rows_ref=()

    if ! entries=$(read_process_task_entries "$pid"); then
        return 0
    fi

    # Bound the per-thread reads, but count and validate every directory entry.
    if [[ -n $entries ]]; then
        while IFS= read -r tid; do
            if [[ ! $tid =~ ^[1-9][0-9]*$ || -n ${seen_tids[$tid]+present} ]]; then
                return 0
            fi
            seen_tids[$tid]=1
            ((enumerated += 1))
            if (( enumerated <= sample_limit )); then
                tids+=("$tid")
            else
                ((omitted += 1))
            fi
        done <<< "$entries"
    fi

    for tid in "${tids[@]}"; do
        pending=
        blocked=
        if [[ $tid == "$pid" ]]; then
            # Leader identity is verified by the outer process snapshot.
            state=$leader_state
            channel=$leader_channel
            pending=${signal_metrics_ref[leader_pending]}
            blocked=${signal_metrics_ref[leader_blocked]}
        else
            state=Unavailable
            channel=Unavailable
            if task_stat=$(read_task_stat "$pid" "$tid") &&
               parse_process_stat_fields "$tid" "$task_stat" task_fields &&
               [[ ${task_fields[0]:-} =~ ^[A-Za-z]$ ]]; then
                starttime=${task_fields[19]}
                collect_wait_channel "$pid" "$tid" channel
                collect_task_signal_masks "$pid" "$tid" pending blocked

                # Do not combine evidence from a disappearing or reused TID.
                if task_stat=$(read_task_stat "$pid" "$tid") &&
                   parse_process_stat_fields "$tid" "$task_stat" verify_fields &&
                   [[ ${verify_fields[19]} == "$starttime" ]]; then
                    state=${task_fields[0]}
                else
                    channel=Unavailable
                fi
            fi
        fi

        if [[ $state =~ ^[A-Za-z]$ ]]; then
            ((sampled += 1))
            if [[ $state == D ]]; then
                ((d_count += 1))
            fi
        else
            state=Unavailable
            channel=Unavailable
            pending=
            blocked=
            ((unavailable += 1))
        fi
        thread_rows_ref+=("$tid|$state|$channel|${pending:-Unavailable}|${blocked:-Unavailable}")
    done

    wait_ref[enumerated]=$enumerated
    wait_ref[sampled]=$sampled
    wait_ref[unavailable]=$unavailable
    wait_ref[omitted]=$omitted
    wait_ref[d_count]=$d_count
    if (( unavailable > 0 || omitted > 0 )) || [[ -z ${seen_tids[$pid]+present} ]]; then
        wait_ref[scan]=Partial
    else
        wait_ref[scan]=Complete
    fi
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
            voluntary_ctxt_switches|nonvoluntary_ctxt_switches|Cpus_allowed_list|\
            VmSize|VmRSS|VmPeak|VmHWM|RssAnon|RssFile|RssShmem|VmSwap|\
            SigQ|SigPnd|ShdPnd|SigBlk|SigIgn|SigCgt|\
            NSpid|NStgid|NSpgid|NSsid)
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

    collect_memory_metrics fields stat_fields "$4"
    collect_fd_metrics "$pid" "$5"
    collect_signal_metrics fields "$8"
    collect_wait_metrics "$pid" "${fields[State]:0:1}" "$6" "$7" "$8"
    collect_namespace_metrics "$pid" fields "$9"
    collect_cgroup_metrics "$pid" "${10}"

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

collect_fd_findings() {
    local -n fd_metrics_ref=$1 findings_ref=$2

    case "${fd_metrics_ref[condition]}" in
        reached) findings_ref+=(FD_LIMIT_REACHED) ;;
        near) findings_ref+=(FD_LIMIT_NEAR) ;;
    esac
}

collect_wait_findings() {
    local -n wait_metrics_ref=$1 findings_ref=$2

    if [[ ${wait_metrics_ref[leader_state]} == D || ${wait_metrics_ref[d_count]:-0} != 0 ]]; then
        findings_ref+=(THREAD_UNINTERRUPTIBLE_SLEEP)
    fi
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
        FD_LIMIT_REACHED)
            severity_ref=WARNING
            message_ref="No descriptor numbers are available below the observed soft limit."
            ;;
        FD_LIMIT_NEAR)
            severity_ref=WARNING
            message_ref="At least 90% of descriptor numbers below the soft limit are occupied."
            ;;
        THREAD_UNINTERRUPTIBLE_SLEEP)
            severity_ref=WARNING
            message_ref="An observed thread is in uninterruptible sleep; investigate if persistent."
            ;;
        CGROUP_CPU_THROTTLING_RECORDED)
            severity_ref=INFO
            message_ref="Cgroup CPU throttling was recorded; a cumulative counter does not establish current throttling."
            ;;
        CGROUP_MEMORY_LIMIT_REACHED)
            severity_ref=WARNING
            message_ref="Observed cgroup memory usage is at or above its local hard limit."
            ;;
        CGROUP_MEMORY_HIGH_EXCEEDED)
            severity_ref=WARNING
            message_ref="Observed cgroup memory usage exceeds its local high boundary; investigate reclaim pressure."
            ;;
        CGROUP_OOM_KILLS_RECORDED)
            severity_ref=INFO
            message_ref="OOM kills were recorded in the cgroup; the counter does not identify the target process or event time."
            ;;
        CGROUP_TASK_LIMIT_REACHED)
            severity_ref=WARNING
            message_ref="Observed cgroup task count is at or above its local limit."
            ;;
        CGROUP_TASK_DENIALS_RECORDED)
            severity_ref=INFO
            message_ref="Task creation limit events were recorded; a cumulative counter does not establish current saturation."
            ;;
        *)
            fail 1 "Unknown finding code: $code"
            ;;
    esac
}

render_process_identity() {
    local -n identity_ref=$1

    printf '[PROCESS IDENTITY]\n'
    printf 'Name: %s\n' "$(escape_text "${identity_ref[name]}")"
    printf 'PID: %s\n' "${identity_ref[pid]}"
    printf 'PPID: %s\n' "${identity_ref[ppid]}"
    printf 'TGID: %s\n' "${identity_ref[tgid]}"
    printf 'Start time (clock ticks since boot): %s\n' "${identity_ref[starttime]}"
    printf 'State: %s\n' "$(escape_text "${identity_ref[state]}")"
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

render_memory() {
    local -n memory_ref=$1

    printf '\n[MEMORY]\n'
    printf 'Virtual memory (KiB): %s\n' "${memory_ref[virtual_kib]:-Unavailable}"
    printf 'Resident memory (KiB): %s\n' "${memory_ref[resident_kib]:-Unavailable}"
    printf 'Peak virtual memory (KiB): %s\n' "${memory_ref[peak_virtual_kib]:-Unavailable}"
    printf 'Peak resident memory (KiB): %s\n' "${memory_ref[peak_resident_kib]:-Unavailable}"
    printf 'Anonymous resident memory (KiB): %s\n' "${memory_ref[anon_rss_kib]:-Unavailable}"
    printf 'File-backed resident memory (KiB): %s\n' "${memory_ref[file_rss_kib]:-Unavailable}"
    printf 'Shmem resident memory (KiB): %s\n' "${memory_ref[shmem_rss_kib]:-Unavailable}"
    printf 'Anonymous private swap (KiB): %s\n' "${memory_ref[swap_kib]:-Unavailable}"
    printf 'Minor page faults: %s\n' "${memory_ref[minor_faults]:-Unavailable}"
    printf 'Major page faults: %s\n' "${memory_ref[major_faults]:-Unavailable}"
}

render_fd_metrics() {
    local -n fd_ref=$1
    local derived_missing=Unavailable utilization_missing=Unavailable

    if [[ ${fd_ref[soft_limit]} == unlimited ]]; then
        derived_missing='Not applicable'
        utilization_missing='Not applicable'
    elif [[ ${fd_ref[soft_limit]} == 0 ]]; then
        utilization_missing='Not applicable'
    fi

    printf '\n[FILE DESCRIPTORS]\n'
    printf 'Open descriptors: %s\n' "${fd_ref[open_count]:-Unavailable}"
    printf 'Soft limit: %s\n' "${fd_ref[soft_limit]:-Unavailable}"
    printf 'Hard limit: %s\n' "${fd_ref[hard_limit]:-Unavailable}"
    printf 'Descriptors below soft limit: %s\n' "${fd_ref[below_limit]:-$derived_missing}"
    printf 'Descriptors at or above soft limit: %s\n' "${fd_ref[above_limit]:-$derived_missing}"
    printf 'Available descriptor numbers: %s\n' "${fd_ref[available]:-$derived_missing}"
    if [[ -n ${fd_ref[utilization]} ]]; then
        printf 'Utilization: %s%%\n' "${fd_ref[utilization]}"
    else
        printf 'Utilization: %s\n' "$utilization_missing"
    fi

    case "${fd_ref[condition]}" in
        reached|near) printf 'Status: WARNING\n' ;;
        ok) printf 'Status: OK\n' ;;
        *) printf 'Status: %s\n' "$derived_missing" ;;
    esac
}

render_wait_metrics() {
    local -n wait_ref=$1 thread_rows_ref=$2
    local row tid state channel pending blocked

    printf '\n[WAIT STATE]\n'
    printf 'Leader state: %s\n' "${wait_ref[leader_state]:-Unavailable}"
    printf 'Leader wait channel: %s\n' "${wait_ref[leader_wchan]}"
    printf 'Thread state scan: %s\n' "${wait_ref[scan]}"
    printf 'Thread sample limit: %s\n' "${wait_ref[sample_limit]}"
    printf 'Thread entries enumerated: %s\n' "${wait_ref[enumerated]:-Unavailable}"
    printf 'Threads sampled: %s\n' "${wait_ref[sampled]:-Unavailable}"
    printf 'Threads unavailable: %s\n' "${wait_ref[unavailable]:-Unavailable}"
    printf 'Threads omitted: %s\n' "${wait_ref[omitted]:-Unavailable}"
    printf 'Sampled threads in D state: %s\n' "${wait_ref[d_count]:-Unavailable}"

    for row in "${thread_rows_ref[@]}"; do
        IFS='|' read -r tid state channel pending blocked <<< "$row"
        printf 'Thread %s: %s | %s\n' "$tid" "$state" "$channel"
    done
}

format_signal_mask() {
    local mask=$1
    local -n display_out=$2 cache_ref=$3
    local offset index digit nibble bit number label names=
    display_out=Unavailable

    [[ $mask =~ ^[0-9a-f]{16}$ ]] || return 0

    # Decode a nibble at a time; a full 64-bit mask can exceed signed Bash arithmetic.
    for ((offset=0; offset<${#mask}; offset++)); do
        index=$(( ${#mask} - offset - 1 ))
        digit=${mask:index:1}
        nibble=$((16#$digit))
        for ((bit=0; bit<4; bit++)); do
            if (( (nibble & (1 << bit)) != 0 )); then
                number=$((offset * 4 + bit + 1))

                if [[ -z ${cache_ref[$number]+present} ]]; then
                    if label=$(kill -l "$number" 2>/dev/null) &&
                       [[ $label =~ ^[A-Z0-9_+.-]+$ ]]; then
                        [[ $label == SIG* ]] || label="SIG$label"
                    else
                        label="Signal-$number"
                    fi
                    cache_ref[$number]=$label
                fi

                if [[ -n $names ]]; then
                    names+=", "
                fi
                names+=${cache_ref[$number]}
            fi
        done
    done

    display_out="$mask (${names:-None})"
}

render_signal_metrics() {
    local -n signal_ref=$1 thread_rows_ref=$2
    local pair key label display row tid state channel pending blocked
    local pending_display blocked_display
    local -A signal_names=()

    printf '\n[SIGNALS]\n'
    printf 'Queued signals (real UID): %s\n' "${signal_ref[queued]:-Unavailable}"
    printf 'Signal queue limit (process): %s\n' "${signal_ref[queue_limit]:-Unavailable}"

    for pair in 'leader_pending:Leader pending signals' \
        'shared_pending:Shared pending signals' \
        'leader_blocked:Leader blocked signals' \
        'ignored:Ignored signals (process)' \
        'caught:Caught signals (process)'; do
        key=${pair%%:*}
        label=${pair#*:}
        format_signal_mask "${signal_ref[$key]}" display signal_names
        printf '%s: %s\n' "$label" "$display"
    done

    # The thread rows share the bounded, identity-checked wait state sample.
    for row in "${thread_rows_ref[@]}"; do
        IFS='|' read -r tid state channel pending blocked <<< "$row"
        format_signal_mask "$pending" pending_display signal_names
        format_signal_mask "$blocked" blocked_display signal_names
        printf 'Thread %s signals: Pending=%s | Blocked=%s\n' \
            "$tid" "$pending_display" "$blocked_display"
    done
}

render_namespace_metrics() {
    local -n namespace_ref=$1
    local name

    printf '\n[NAMESPACES]\n'
    printf 'PID hierarchy (NSpid): %s\n' "${namespace_ref[NSpid]:-Unavailable}"
    printf 'TGID hierarchy (NStgid): %s\n' "${namespace_ref[NStgid]:-Unavailable}"
    printf 'Process group hierarchy (NSpgid): %s\n' "${namespace_ref[NSpgid]:-Unavailable}"
    printf 'Session hierarchy (NSsid): %s\n' "${namespace_ref[NSsid]:-Unavailable}"
    printf 'Visible PID namespace levels: %s\n' "${namespace_ref[levels]:-Unavailable}"
    printf 'Innermost PID (NSpid): %s\n' "${namespace_ref[inner_pid]:-Unavailable}"

    for name in pid pid_for_children mnt net uts ipc user cgroup time time_for_children; do
        printf '%s: %s\n' "$name" "${namespace_ref[$name]:-Unavailable}"
    done
}

render_cgroup_metrics() {
    local -n cg_ref=$1
    local pair key label

    printf '\n[CGROUPS]\n'
    printf 'Hierarchy mode: %s\n' "${cg_ref[mode]:-Unavailable}"
    printf 'Cgroup path (reader namespace): %s\n' "$(escape_text "${cg_ref[path]:-Unavailable}")"
    printf 'Cgroup collection: %s\n' "${cg_ref[status]:-Unavailable}"
    printf 'Resolved directory: %s\n' "$(escape_text "${cg_ref[directory]:-Unavailable}")"
    printf 'Cgroup2 mount root: %s\n' "$(escape_text "${cg_ref[mount_root]:-Unavailable}")"
    printf 'Cgroup type: %s\n' "${cg_ref[type]:-Unavailable}"

    # Limits are local to the resolved cgroup, not computed effective limits.
    for pair in 'cpu_quota:CPU quota (us)' 'cpu_period:CPU period (us)' \
        'cpu_usage_usec:CPU usage (us, cumulative)' 'cpu_user_usec:CPU user time (us, cumulative)' \
        'cpu_system_usec:CPU system time (us, cumulative)' 'cpu_nr_periods:CPU periods (cumulative)' \
        'cpu_nr_throttled:CPU throttled periods (cumulative)' 'cpu_throttled_usec:CPU throttled time (us, cumulative)' \
        'memory.current:Memory current (bytes)' 'memory.high:Memory high (bytes)' \
        'memory.max:Memory max (bytes)' 'memory.swap.current:Swap current (bytes)' 'memory.swap.max:Swap max (bytes)' \
        'memory_event_low:Memory low events (cumulative)' 'memory_event_high:Memory high events (cumulative)' \
        'memory_event_max:Memory max events (cumulative)' 'memory_event_oom:OOM events (cumulative)' \
        'memory_event_oom_kill:OOM kills (cumulative)' 'memory_event_oom_group_kill:OOM group kills (cumulative)' \
        'pids.current:Tasks current' 'pids.max:Tasks max' 'pids_event_max:Task limit events (cumulative)'; do
        key=${pair%%:*}
        label=${pair#*:}
        printf '%s: %s\n' "$label" "${cg_ref[$key]:-Unavailable}"
    done
}

render_diagnostic_findings() {
    local -n findings_ref=$1
    local code severity message

    printf '\n[DIAGNOSTIC FINDINGS]\n'

    if (( ${#findings_ref[@]} == 0 )); then
        printf 'No diagnostic findings.\n'
        return 0
    fi

    for code in "${findings_ref[@]}"; do
        describe_finding "$code" severity message
        printf '[%s] %s: %s\n' "$severity" "$code" "$message"
    done
}

# Send data as NUL-delimited records, never as shell or Python source code.
# All section and field names and types are fixed by this schema.
emit_json_fields() {
    local json_section=$1
    local -n json_source_ref=$2
    shift 2
    local spec json_field json_kind json_key

    for spec in "$@"; do
        IFS=: read -r json_field json_kind json_key <<< "$spec"
        printf '%s\0' "$json_section" "$json_field" "$json_kind" \
            "${json_source_ref[$json_key]:-}" || return 1
    done
}

emit_json_snapshot() {
    local -n json_threads_ref=${10} json_findings_ref=${11}
    local row tid state channel pending blocked code severity message

    emit_json_fields metadata "$1" \
        tool_version:text:version report_format:text:format \
        collection_started_utc:text:started_at collection_completed_utc:text:completed_at \
        observer_hostname:text:observer_hostname kernel_release:text:kernel_release \
        boot_id:text:boot_id observer_euid:integer:observer_euid \
        observer_pid_namespace:text:observer_ns_pid observer_mount_namespace:text:observer_ns_mnt \
        observer_cgroup_namespace:text:observer_ns_cgroup || return 1
    emit_json_fields process_identity "$2" \
        name:required_text:name pid:integer:pid ppid:integer:ppid tgid:integer:tgid \
        starttime_ticks:integer:starttime state:text:state state_code:text:state_code \
        threads:integer:threads real_uid:integer:real_uid effective_uid:integer:effective_uid || return 1
    emit_json_fields scheduling "$3" \
        user_cpu_ticks:integer:user_ticks system_cpu_ticks:integer:system_ticks \
        clock_ticks_per_second:integer:clock_ticks nice:integer:nice \
        raw_priority:integer:priority policy_id:integer:policy \
        voluntary_context_switches:integer:voluntary involuntary_context_switches:integer:involuntary \
        allowed_cpus:text:allowed_cpus || return 1
    emit_json_fields memory "$4" \
        virtual_kib:integer:virtual_kib resident_kib:integer:resident_kib \
        peak_virtual_kib:integer:peak_virtual_kib peak_resident_kib:integer:peak_resident_kib \
        anon_rss_kib:integer:anon_rss_kib file_rss_kib:integer:file_rss_kib \
        shmem_rss_kib:integer:shmem_rss_kib swap_kib:integer:swap_kib \
        minor_faults:integer:minor_faults major_faults:integer:major_faults || return 1
    emit_json_fields file_descriptors "$5" \
        open_count:integer:open_count soft_limit:limit:soft_limit hard_limit:limit:hard_limit \
        below_soft_limit:integer:below_limit at_or_above_soft_limit:integer:above_limit \
        available:integer:available utilization_percent:percent:utilization \
        condition:text:condition || return 1
    emit_json_fields wait_state "$6" \
        leader_state:text:leader_state leader_wait_channel:channel:leader_wchan \
        scan_status:status:scan sample_limit:integer:sample_limit \
        enumerated:integer:enumerated sampled:integer:sampled unavailable:integer:unavailable \
        omitted:integer:omitted sampled_d_state:integer:d_count || return 1
    emit_json_fields signals "$7" \
        queued_real_uid:integer:queued queue_limit:integer:queue_limit \
        leader_pending:mask:leader_pending shared_pending:mask:shared_pending \
        leader_blocked:mask:leader_blocked ignored:mask:ignored caught:mask:caught || return 1
    emit_json_fields namespaces "$8" \
        pid_hierarchy:ids:NSpid tgid_hierarchy:ids:NStgid \
        process_group_hierarchy:ids:NSpgid session_hierarchy:ids:NSsid \
        visible_pid_levels:integer:levels innermost_pid:integer:inner_pid \
        pid:text:pid pid_for_children:text:pid_for_children \
        mnt:text:mnt net:text:net uts:text:uts ipc:text:ipc user:text:user \
        cgroup:text:cgroup time:text:time time_for_children:text:time_for_children || return 1
    emit_json_fields cgroups "$9" \
        hierarchy_mode:status:mode path:text:path collection_status:status:status \
        directory:text:directory mount_root:text:mount_root type:text:type \
        cpu_quota_usec:limit:cpu_quota cpu_period_usec:integer:cpu_period \
        cpu_usage_usec:integer:cpu_usage_usec cpu_user_usec:integer:cpu_user_usec \
        cpu_system_usec:integer:cpu_system_usec cpu_periods:integer:cpu_nr_periods \
        cpu_throttled_periods:integer:cpu_nr_throttled cpu_throttled_usec:integer:cpu_throttled_usec \
        memory_current_bytes:integer:memory.current memory_high_bytes:limit:memory.high \
        memory_max_bytes:limit:memory.max swap_current_bytes:integer:memory.swap.current \
        swap_max_bytes:limit:memory.swap.max memory_low_events:integer:memory_event_low \
        memory_high_events:integer:memory_event_high memory_max_events:integer:memory_event_max \
        oom_events:integer:memory_event_oom oom_kills:integer:memory_event_oom_kill \
        oom_group_kills:integer:memory_event_oom_group_kill tasks_current:integer:pids.current \
        tasks_max:limit:pids.max task_limit_events:integer:pids_event_max || return 1

    for row in "${json_threads_ref[@]}"; do
        IFS='|' read -r tid state channel pending blocked <<< "$row"
        printf '%s\0' threads "$tid" thread "$state|$channel|$pending|$blocked" || return 1
    done
    for code in "${json_findings_ref[@]}"; do
        describe_finding "$code" severity message
        printf '%s\0' findings "$code" finding "$severity|$message" || return 1
    done

    # Detect truncated internal streams before a report can be published.
    printf '%s\0' end '' '' ''
}

# Python is optional for text reports. Use the standard library for correct
# escaping and exact integer serialization; do not parse the human report.
encode_json_stream() {
    command python3 -I -c "$(cat <<'PY'
import json
import math
import re
import sys


def integer(value):
    if re.fullmatch(r"-?[0-9]+", value):
        return int(value)
    return None


def signal_mask(value):
    if not re.fullmatch(r"[0-9a-f]{16}", value):
        return None
    bits = int(value, 16)
    return {
        "mask": value,
        "signal_numbers": [i + 1 for i in range(64) if bits & (1 << i)],
    }


def wait_channel(value):
    if value in ("", "Unavailable"):
        return {"status": "unavailable", "symbol": None}
    if value == "Not reported":
        return {"status": "not_reported", "symbol": None}
    return {"status": "reported", "symbol": value}


def typed_value(kind, value):
    if kind == "required_text":
        return value
    if kind == "channel":
        return wait_channel(value)
    if kind == "text":
        return value or None
    if kind == "status":
        return value if value not in ("", "Unavailable") else None
    if kind == "integer":
        return integer(value)
    if kind == "limit":
        return "unlimited" if value in ("max", "unlimited") else integer(value)
    if kind == "percent":
        if re.fullmatch(r"[0-9]+(\.[0-9]+)?", value):
            number = float(value)
            if math.isfinite(number) and 0 <= number <= 100:
                return number
        return None
    if kind == "ids":
        if re.fullmatch(r"[0-9]+( [0-9]+)*", value):
            return [int(item) for item in value.split(" ")]
        return None
    if kind == "mask":
        return signal_mask(value)
    raise ValueError("unknown field type")


def build_report(data):
    tokens = data.split(b"\0")
    if tokens[-5:] != [b"end", b"", b"", b"", b""] or len(tokens) % 4 != 1:
        raise ValueError("incomplete internal report stream")

    sections = (
        "metadata", "process_identity", "scheduling", "memory",
        "file_descriptors", "wait_state", "signals", "namespaces", "cgroups",
    )
    report = {"schema_version": 1}
    report.update((name, {}) for name in sections)
    report["threads"] = []
    report["findings"] = []
    report["metadata"]["snapshot_consistency"] = "best_effort_non_atomic"
    seen = set()

    for i in range(0, len(tokens) - 5, 4):
        section, key, kind = (part.decode("ascii") for part in tokens[i:i + 3])
        # Linux comm and filesystem names can contain non-UTF-8 bytes.
        # Replace invalid UTF-8 explicitly; keep valid Unicode and controls.
        value = tokens[i + 3].decode("utf-8", errors="replace")
        if (section, key) in seen:
            raise ValueError("duplicate internal report field")
        seen.add((section, key))

        if section == "threads" and kind == "thread":
            state, channel, pending, blocked = value.split("|")
            tid = integer(key)
            if tid is None or tid <= 0:
                raise ValueError("invalid thread ID")
            report["threads"].append({
                "tid": tid,
                "state_code": typed_value("status", state),
                "wait_channel": wait_channel(channel),
                "pending_signals": signal_mask(pending),
                "blocked_signals": signal_mask(blocked),
            })
        elif section == "findings" and kind == "finding":
            severity, message = value.split("|", 1)
            report["findings"].append({"code": key, "severity": severity, "message": message})
        elif section in sections and key not in report[section]:
            report[section][key] = typed_value(kind, value)
        else:
            raise ValueError("unexpected internal report field")

    return report


try:
    document = build_report(sys.stdin.buffer.read())
    print(json.dumps(document, ensure_ascii=True, allow_nan=False, indent=2))
except (UnicodeError, ValueError, OSError):
    sys.exit(1)
PY
)"
}

render_json_report() {
    local json_document

    # Buffer the bounded result, so a failed encoder or emitter cannot leave
    # a partial JSON report on stdout. pipefail preserves either failure.
    if ! json_document=$(emit_json_snapshot "$@" | encode_json_stream); then
        fail 1 "Unable to serialize JSON report"
    fi
    printf '%s\n' "$json_document"
}

report_process() {
    local pid=$1 report_format="${2:-text}"
    local -A identity=() scheduling=() memory=() descriptors=() wait_metrics=() signals=() namespaces=() cgroups=()
    local -A metadata=()
    local -a findings=() thread_rows=()

    capture_report_start metadata
    metadata[format]=$report_format

    collect_process_snapshot "$pid" identity scheduling memory descriptors wait_metrics thread_rows signals namespaces cgroups
    collect_state_findings "${identity[state_code]}" findings
    if [[ ${identity[state_code]} != Z ]]; then
        collect_fd_findings descriptors findings
        collect_cgroup_findings cgroups findings
    fi
    collect_wait_findings wait_metrics findings
    capture_report_end metadata

    if [[ $report_format == json ]]; then
        render_json_report metadata identity scheduling memory descriptors wait_metrics \
            signals namespaces cgroups thread_rows findings
        return
    fi

    render_report_metadata metadata
    render_process_identity identity
    render_scheduling scheduling
    render_memory memory
    render_fd_metrics descriptors
    render_wait_metrics wait_metrics thread_rows
    render_signal_metrics signals thread_rows
    render_namespace_metrics namespaces
    render_cgroup_metrics cgroups
    render_diagnostic_findings findings
}

main() {
    if [[ $# -eq 1 && ${1:-} == --help ]]; then
        usage
        exit 0
    fi

    if [[ $# -eq 1 && ${1:-} == --version ]]; then
        printf 'process-triage %s\n' "$TRIAGE_VERSION"
        exit 0
    fi

    local pid= report_format=text pid_seen=no format_seen=no

    while (( $# > 0 )); do
        case "$1" in
            --pid)
                [[ $# -ge 2 && $pid_seen == no ]] || fail 2 "Expected one --pid PID"
                pid=$2
                pid_seen=yes
                shift 2 ;;
            --format)
                [[ $# -ge 2 && $format_seen == no ]] || fail 2 "Expected one --format text|json"
                report_format=$2
                format_seen=yes
                shift 2 ;;
            *)
                usage >&2
                exit 2 ;;
        esac
    done

    if [[ $pid_seen == no ]]; then
        usage >&2
        exit 2
    fi

    [[ $pid =~ ^[1-9][0-9]*$ ]] || fail 2 "Invalid PID: $pid"
    case "$report_format" in
        text) ;;
        json)
            runtime_has_command python3 ||
                fail 1 "JSON output requires python3"
            ;;
        *) fail 2 "Invalid report format: $report_format" ;;
    esac

    validate_runtime_environment
    report_process "$pid" "$report_format"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
