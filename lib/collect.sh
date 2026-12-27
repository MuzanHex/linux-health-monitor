# shellcheck shell=bash
# shellcheck disable=SC2034  # Collected values are used by alerts.sh and report.sh.
# Metric collectors. Each one fills global variables or arrays.
# HM_PROC_ROOT lets the tests replace /proc with fixture files.

HM_PROC_ROOT=${HM_PROC_ROOT:-/proc}

# Prints "TOTAL IDLE" jiffies from the first line of /proc/stat.
# guest time is already included in user time, so it is not added again.
cpu_times() {
    local label user nice system idle iowait irq softirq steal _
    read -r label user nice system idle iowait irq softirq steal _ <"$HM_PROC_ROOT/stat" ||
        return 1
    [[ $label == cpu && -n ${idle:-} ]] || return 1
    iowait=${iowait:-0} irq=${irq:-0} softirq=${softirq:-0} steal=${steal:-0}
    printf '%d %d\n' \
        "$((user + nice + system + idle + iowait + irq + softirq + steal))" \
        "$((idle + iowait))"
}

# cpu_usage_tenths TOTAL1 IDLE1 TOTAL2 IDLE2
cpu_usage_tenths() {
    local total=$(($3 - $1)) idle=$(($4 - $2))
    # iowait can move backwards slightly, so keep the result between 0 and 100%.
    ((idle < 0)) && idle=0
    ((idle > total)) && idle=$total
    percent_tenths "$((total - idle))" "$total"
}

# Prints one "PID JIFFIES STATE NAME" line per process. The name is in brackets
# and may contain spaces or ")", so split at the last ")".
process_snapshot() {
    cat "$HM_PROC_ROOT"/[0-9]*/stat 2>/dev/null | awk '
        {
            open = index($0, "(")
            close_at = match($0, /\)[^)]*$/)
            if (!open || !close_at) next
            name = substr($0, open + 1, close_at - open - 1)
            split(substr($0, close_at + 2), f, " ")
            print substr($0, 1, open - 2), f[12] + f[13], f[1], name
        }'
}

# top_cpu SNAPSHOT1 SNAPSHOT2 TOTAL_JIFFIES CORES LIMIT
# Prints "TENTHS PID NAME"; as in top, 100% means one full core.
# ps is not used for this because its CPU% is an average over process lifetime.
top_cpu() {
    awk -v total="$3" -v cores="$4" '
        {
            name = $0
            sub(/^[^ ]+ [^ ]+ [^ ]+ /, "", name)
        }
        FNR == NR { before[$1] = $2; old_name[$1] = name; next }
        ($1 in before) && old_name[$1] == name && $2 > before[$1] && total > 0 {
            printf "%d %s %s\n", ($2 - before[$1]) * cores * 1000 / total + 0.5, $1, name
        }' <(printf '%s\n' "$1") <(printf '%s\n' "$2") |
        sort -k1,1nr -k2,2n | awk -v limit="$5" 'NR <= limit'
}

collect_cpu_and_processes() {
    local before after total1 idle1 total2 idle2 snap1 snap2 tenths pid name
    before=$(cpu_times) || hm_die "cannot read CPU data from $HM_PROC_ROOT/stat"
    snap1=$(process_snapshot)
    sleep "$CFG_CPU_SAMPLE_SECONDS"
    after=$(cpu_times) || hm_die "cannot read CPU data from $HM_PROC_ROOT/stat"
    snap2=$(process_snapshot)
    read -r total1 idle1 <<<"$before"
    read -r total2 idle2 <<<"$after"

    CPU_TENTHS=$(cpu_usage_tenths "$total1" "$idle1" "$total2" "$idle2")
    CPU_CORES=$(grep -c '^cpu[0-9]' "$HM_PROC_ROOT/stat")
    read -r LOAD_1 LOAD_5 LOAD_15 _ <"$HM_PROC_ROOT/loadavg" ||
        hm_die "cannot read $HM_PROC_ROOT/loadavg"

    read -r PROC_TOTAL PROC_ZOMBIES < <(
        awk '$3 == "Z" { z++ } NF { n++ } END { print n + 0, z + 0 }' <<<"$snap2"
    )

    TOP_CPU_PID=() TOP_CPU_NAME=() TOP_CPU_TENTHS=()
    while read -r tenths pid name; do
        TOP_CPU_TENTHS+=("$tenths")
        TOP_CPU_PID+=("$pid")
        TOP_CPU_NAME+=("$(sanitize "$name")")
    done < <(top_cpu "$snap1" "$snap2" "$((total2 - total1))" "$CPU_CORES" "$CFG_TOP_PROCESSES")
}

collect_memory() {
    local key value _ available="" swap_free=0
    MEM_TOTAL_KB=0 SWAP_TOTAL_KB=0
    while read -r key value _; do
        case $key in
            MemTotal:) MEM_TOTAL_KB=$value ;;
            MemAvailable:) available=$value ;;
            SwapTotal:) SWAP_TOTAL_KB=$value ;;
            SwapFree:) swap_free=$value ;;
        esac
    done <"$HM_PROC_ROOT/meminfo"
    [[ $MEM_TOTAL_KB -gt 0 && -n $available ]] ||
        hm_die "cannot read memory data from $HM_PROC_ROOT/meminfo"

    # MemAvailable, unlike MemFree, counts cache that the kernel can reclaim.
    MEM_USED_KB=$((MEM_TOTAL_KB - available))
    MEM_TENTHS=$(percent_tenths "$MEM_USED_KB" "$MEM_TOTAL_KB")
    SWAP_USED_KB=$((SWAP_TOTAL_KB - swap_free))
    SWAP_TENTHS=$(percent_tenths "$SWAP_USED_KB" "$SWAP_TOTAL_KB")
}

collect_top_memory() {
    local pid rss name
    TOP_MEM_PID=() TOP_MEM_NAME=() TOP_MEM_KB=()
    while read -r pid rss name; do
        TOP_MEM_PID+=("$pid")
        TOP_MEM_KB+=("$rss")
        TOP_MEM_NAME+=("$(sanitize "$name")")
    done < <(ps -eo pid=,rss=,comm= --sort=-rss | awk -v limit="$CFG_TOP_PROCESSES" 'NR <= limit')
}

collect_disks() {
    local source fstype blocks used avail _ mount
    DISK_MOUNT=() DISK_TYPE=() DISK_TOTAL_KB=() DISK_USED_KB=() DISK_AVAIL_KB=() DISK_TENTHS=()
    # squashfs (snap packages) is read-only and always 100% full.
    # -l skips network mounts, which can hang when their server is down.
    while read -r source fstype blocks used avail _ mount; do
        [[ $blocks =~ ^[0-9]+$ && $used =~ ^[0-9]+$ && $avail =~ ^[0-9]+$ ]] || continue
        ((blocks > 0)) || continue
        DISK_MOUNT+=("$(sanitize "$mount")")
        DISK_TYPE+=("$fstype")
        DISK_TOTAL_KB+=("$blocks")
        DISK_USED_KB+=("$used")
        DISK_AVAIL_KB+=("$avail")
        # Same formula as df: space reserved for root is not counted.
        DISK_TENTHS+=("$(percent_tenths "$used" "$((used + avail))")")
    done < <(timeout 15 df -PTlk -x tmpfs -x devtmpfs -x squashfs -x overlay -x efivarfs 2>/dev/null)
}

collect_services() {
    local service load active key value units
    local -a services
    SERVICE_NAME=() SERVICE_STATE=() FAILED_UNITS=() FAILED_UNITS_READ=yes
    read -ra services <<<"$CFG_SERVICES"

    for service in "${services[@]}"; do
        load="" active=""
        while IFS='=' read -r key value; do
            case $key in
                LoadState) load=$value ;;
                ActiveState) active=$value ;;
            esac
        done < <(systemctl show -p LoadState -p ActiveState -- "$service" 2>/dev/null)
        SERVICE_NAME+=("$service")
        if [[ $load == not-found ]]; then
            SERVICE_STATE+=("not-found")
        else
            SERVICE_STATE+=("${active:-unknown}")
        fi
    done

    if [[ $CFG_CHECK_FAILED_UNITS == yes ]]; then
        units=$(systemctl list-units --state=failed --plain --no-legend --no-pager 2>/dev/null) ||
            FAILED_UNITS_READ=no
        while read -r value _; do
            [[ -n $value ]] && FAILED_UNITS+=("$(sanitize "$value")")
        done <<<"$units"
    fi
}

collect_all() {
    HOST_NAME=$(<"$HM_PROC_ROOT/sys/kernel/hostname")
    KERNEL=$(<"$HM_PROC_ROOT/sys/kernel/osrelease")
    read -r UPTIME_SECONDS _ <"$HM_PROC_ROOT/uptime"
    UPTIME_SECONDS=${UPTIME_SECONDS%.*}
    # HM_NOW lets the tests simulate days of history.
    NOW=${HM_NOW:-$(date '+%s')}
    TIMESTAMP=$(date -d "@$NOW" '+%Y-%m-%dT%H:%M:%S%:z')
    MINUTE_OF_DAY=$((10#$(date -d "@$NOW" '+%H') * 60 + 10#$(date -d "@$NOW" '+%M')))
    collect_cpu_and_processes
    collect_memory
    collect_top_memory
    collect_disks
    collect_services
}
