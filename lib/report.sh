# shellcheck shell=bash
# Report output (text and JSON) and saving to disk.

usual_text() {
    [[ -z $1 ]] || printf ', normally up to %s%% at this time' "$(fmt_tenths "$1")"
}

render_text() {
    local i forecast
    printf 'LINUX HEALTH REPORT\n'
    printf '===================\n'
    printf '%-10s %s\n' "Status:" "$OVERALL_STATUS" "Host:" "$HOST_NAME" \
        "Kernel:" "$KERNEL" "Time:" "$TIMESTAMP" "Uptime:" "$(fmt_uptime "$UPTIME_SECONDS")"

    printf '\nALERTS (%d)\n' "${#ALERT_LEVEL[@]}"
    ((${#ALERT_LEVEL[@]})) || printf '  None\n'
    for i in "${!ALERT_LEVEL[@]}"; do
        printf '  [%s] %s\n' "${ALERT_LEVEL[i]}" "${ALERT_MESSAGE[i]}"
    done
    if ((${#EVENT_TYPE[@]})); then
        printf '\nALERT EVENTS IN THIS RUN\n'
        for i in "${!EVENT_TYPE[@]}"; do
            printf '  %-9s [%s] %s\n' "${EVENT_TYPE[i]}" "${EVENT_LEVEL[i]}" "${EVENT_MESSAGE[i]}"
        done
    fi

    if ((${#LOG_LINE[@]})); then
        printf '\nRECENT ERROR LOGS\n'
        printf '  %s\n' "${LOG_LINE[@]}"
    fi

    printf '\nRESOURCES\n'
    printf '  %-8s %5s%%  %d cores, load %s %s %s%s\n' "CPU" "$(fmt_tenths "$CPU_TENTHS")" \
        "$CPU_CORES" "$LOAD_1" "$LOAD_5" "$LOAD_15" "$(usual_text "$BASELINE_CPU")"
    printf '  %-8s %5s%%  %s of %s%s\n' "Memory" "$(fmt_tenths "$MEM_TENTHS")" \
        "$(human_kb "$MEM_USED_KB")" "$(human_kb "$MEM_TOTAL_KB")" "$(usual_text "$BASELINE_MEM")"
    printf '  %-8s %5s%%  %s of %s\n' "Swap" "$(fmt_tenths "$SWAP_TENTHS")" \
        "$(human_kb "$SWAP_USED_KB")" "$(human_kb "$SWAP_TOTAL_KB")"
    if [[ $HISTORY_OK == yes && $CFG_ANOMALY_DETECTION == yes && -z $BASELINE_CPU ]]; then
        printf '  Learning what is normal at this time of day: %d of %d days\n' \
            "$BASELINE_LEARNED_DAYS" "$BASELINE_MIN_DAYS"
    fi

    printf '\nDISKS\n'
    for i in "${!DISK_MOUNT[@]}"; do
        case ${DISK_FORECAST[i]} in
            "") forecast="" ;;
            stable) forecast=", not filling up" ;;
            *) forecast=", full in $(fmt_days "${DISK_FORECAST[i]}")" ;;
        esac
        printf '  %5s%%  %s (%s), %s free of %s%s\n' "$(fmt_tenths "${DISK_TENTHS[i]}")" \
            "${DISK_MOUNT[i]}" "${DISK_TYPE[i]}" "$(human_kb "${DISK_AVAIL_KB[i]}")" \
            "$(human_kb "${DISK_TOTAL_KB[i]}")" "$forecast"
    done

    printf '\nSERVICES\n'
    ((${#SERVICE_NAME[@]})) || printf '  None configured\n'
    for i in "${!SERVICE_NAME[@]}"; do
        printf '  %-20s %s\n' "${SERVICE_NAME[i]}" "${SERVICE_STATE[i]}"
    done

    printf '\nPROCESSES (%d total, %d zombie)\n' "$PROC_TOTAL" "$PROC_ZOMBIES"
    printf '  Top by CPU (100%% = one core)\n'
    for i in "${!TOP_CPU_PID[@]}"; do
        printf '    %8s  %6s%%  %s\n' "${TOP_CPU_PID[i]}" \
            "$(fmt_tenths "${TOP_CPU_TENTHS[i]}")" "${TOP_CPU_NAME[i]}"
    done
    printf '  Top by memory\n'
    for i in "${!TOP_MEM_PID[@]}"; do
        printf '    %8s  %10s  %s\n' "${TOP_MEM_PID[i]}" \
            "$(human_kb "${TOP_MEM_KB[i]}")" "${TOP_MEM_NAME[i]}"
    done
}

# Prints a comma before every item except the first.
json_sep() { (($1 == 0)) || printf ','; }

json_tenths() { if [[ -n $1 ]]; then fmt_tenths "$1"; else printf 'null'; fi; }

render_json_raw() {
    local i days
    printf '{"schema_version":1,"timestamp":%s,"status":%s,' \
        "$(json_string "$TIMESTAMP")" "$(json_string "$OVERALL_STATUS")"
    printf '"host":{"name":%s,"kernel":%s,"uptime_seconds":%d},' \
        "$(json_string "$HOST_NAME")" "$(json_string "$KERNEL")" "$UPTIME_SECONDS"
    printf '"cpu":{"used_percent":%s,"cores":%d,"load_average":[%s,%s,%s]},' \
        "$(fmt_tenths "$CPU_TENTHS")" "$CPU_CORES" "$LOAD_1" "$LOAD_5" "$LOAD_15"
    printf '"memory":{"used_percent":%s,"used_kb":%d,"total_kb":%d},' \
        "$(fmt_tenths "$MEM_TENTHS")" "$MEM_USED_KB" "$MEM_TOTAL_KB"
    printf '"swap":{"used_percent":%s,"used_kb":%d,"total_kb":%d},' \
        "$(fmt_tenths "$SWAP_TENTHS")" "$SWAP_USED_KB" "$SWAP_TOTAL_KB"

    printf '"baseline":{"cpu_percent":%s,"memory_percent":%s,"learned_days":%d},' \
        "$(json_tenths "$BASELINE_CPU")" "$(json_tenths "$BASELINE_MEM")" "$BASELINE_LEARNED_DAYS"

    printf '"disks":['
    for i in "${!DISK_MOUNT[@]}"; do
        json_sep "$i"
        days=${DISK_FORECAST[i]}
        [[ $days =~ ^[0-9]+$ ]] || days=null
        printf '{"mount":%s,"type":%s,"used_percent":%s,"used_kb":%d,"available_kb":%d,"total_kb":%d,"days_until_full":%s}' \
            "$(json_string "${DISK_MOUNT[i]}")" "$(json_string "${DISK_TYPE[i]}")" \
            "$(fmt_tenths "${DISK_TENTHS[i]}")" "${DISK_USED_KB[i]}" \
            "${DISK_AVAIL_KB[i]}" "${DISK_TOTAL_KB[i]}" "$days"
    done

    printf '],"services":['
    for i in "${!SERVICE_NAME[@]}"; do
        json_sep "$i"
        printf '{"name":%s,"state":%s}' "$(json_string "${SERVICE_NAME[i]}")" \
            "$(json_string "${SERVICE_STATE[i]}")"
    done
    printf '],"failed_units":['
    for i in "${!FAILED_UNITS[@]}"; do
        json_sep "$i"
        json_string "${FAILED_UNITS[i]}"
    done

    printf '],"processes":{"total":%d,"zombies":%d,"top_cpu":[' "$PROC_TOTAL" "$PROC_ZOMBIES"
    for i in "${!TOP_CPU_PID[@]}"; do
        json_sep "$i"
        printf '{"pid":%d,"name":%s,"cpu_percent":%s}' "${TOP_CPU_PID[i]}" \
            "$(json_string "${TOP_CPU_NAME[i]}")" "$(fmt_tenths "${TOP_CPU_TENTHS[i]}")"
    done
    printf '],"top_memory":['
    for i in "${!TOP_MEM_PID[@]}"; do
        json_sep "$i"
        printf '{"pid":%d,"name":%s,"rss_kb":%d}' "${TOP_MEM_PID[i]}" \
            "$(json_string "${TOP_MEM_NAME[i]}")" "${TOP_MEM_KB[i]}"
    done

    printf ']},"alerts":['
    for i in "${!ALERT_LEVEL[@]}"; do
        json_sep "$i"
        printf '{"level":%s,"metric":%s,"key":%s,"message":%s}' \
            "$(json_string "${ALERT_LEVEL[i]}")" "$(json_string "${ALERT_METRIC[i]}")" \
            "$(json_string "${ALERT_KEY[i]}")" "$(json_string "${ALERT_MESSAGE[i]}")"
    done
    printf '],"events":['
    for i in "${!EVENT_TYPE[@]}"; do
        json_sep "$i"
        printf '{"type":%s,"level":%s,"key":%s,"message":%s}' \
            "$(json_string "${EVENT_TYPE[i]}")" "$(json_string "${EVENT_LEVEL[i]}")" \
            "$(json_string "${EVENT_KEY[i]}")" "$(json_string "${EVENT_MESSAGE[i]}")"
    done
    printf '],"recent_errors":['
    for i in "${!LOG_LINE[@]}"; do
        json_sep "$i"
        json_string "${LOG_LINE[i]}"
    done
    printf ']}\n'
}

# The kernel cuts process names at 15 bytes, which can split a UTF-8 character
# and make the JSON invalid. iconv -c drops such broken bytes.
render_json() { render_json_raw | { iconv -f UTF-8 -t UTF-8 -c || true; }; }

# write_atomic TARGET COMMAND...: readers never see a half-written report.
write_atomic() {
    local target=$1 temp
    shift
    temp=$(mktemp "$CFG_REPORT_DIR/.tmp.XXXXXX") || return 1
    if "$@" >"$temp" && mv -f -- "$temp" "$target"; then
        return 0
    fi
    rm -f -- "$temp"
    return 1
}

# Call before collecting, so an overlapping run stops early.
prepare_report_dir() {
    umask 077
    mkdir -p -- "$CFG_REPORT_DIR" || hm_die "cannot create $CFG_REPORT_DIR"
    exec 9>"$CFG_REPORT_DIR/.lock" || hm_die "cannot write to $CFG_REPORT_DIR"
    flock -n 9 || hm_die "another run is still in progress"
}

save_reports() {
    local i base
    base="health-$(date -d "@$NOW" '+%Y%m%dT%H%M%S')"
    write_atomic "$CFG_REPORT_DIR/$base.json" render_json || hm_die "cannot save JSON report"
    write_atomic "$CFG_REPORT_DIR/$base.txt" render_text || hm_die "cannot save text report"
    ln -sfn -- "$base.json" "$CFG_REPORT_DIR/latest.json"
    ln -sfn -- "$base.txt" "$CFG_REPORT_DIR/latest.txt"

    for i in "${!EVENT_TYPE[@]}"; do
        printf '%s %s [%s] %s\n' "$TIMESTAMP" "${EVENT_TYPE[i]}" "${EVENT_LEVEL[i]}" \
            "${EVENT_MESSAGE[i]}"
    done >>"$CFG_REPORT_DIR/alerts.log"

    if ((CFG_RETENTION_DAYS > 0)); then
        find "$CFG_REPORT_DIR" -maxdepth 1 -type f \
            \( -name 'health-*.json' -o -name 'health-*.txt' \) \
            -mmin "+$((CFG_RETENTION_DAYS * 1440))" -delete
    fi
}
