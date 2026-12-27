# shellcheck shell=bash
# Turns collected metrics into alerts and one overall status.

# add_alert LEVEL METRIC MESSAGE KEY
# KEY identifies the same problem from one run to the next.
add_alert() {
    ALERT_LEVEL+=("$1")
    ALERT_METRIC+=("$2")
    ALERT_MESSAGE+=("$3")
    ALERT_KEY+=("$4")
    if [[ $1 == CRITICAL ]]; then
        OVERALL_STATUS=CRITICAL
    elif [[ $OVERALL_STATUS == OK ]]; then
        OVERALL_STATUS=WARNING
    fi
}

# check_threshold METRIC LABEL TENTHS WARN CRIT KEY [CAUSE]
# Returns 0 when it added an alert.
check_threshold() {
    local level limit
    if (($3 >= $5 * 10)); then
        level=CRITICAL limit=$5
    elif (($3 >= $4 * 10)); then
        level=WARNING limit=$4
    else
        return 1
    fi
    add_alert "$level" "$1" "$2 is at $(fmt_tenths "$3")% (limit $limit%)${7:-}" "$6"
}

# check_anomaly METRIC LABEL TENTHS USUAL_TENTHS CAUSE
check_anomaly() {
    [[ $CFG_ANOMALY_DETECTION == yes && -n $4 ]] || return 0
    (($3 >= $4 + CFG_ANOMALY_MARGIN * 10)) || return 0
    add_alert WARNING "$1" \
        "$2 is unusual: $(fmt_tenths "$3")%, normally up to $(fmt_tenths "$4")% at this time$5" \
        "anomaly:$1"
}

reset_alerts() {
    ALERT_LEVEL=() ALERT_METRIC=() ALERT_MESSAGE=() ALERT_KEY=() OVERALL_STATUS=OK
    # Key patterns whose data is missing in this run (see is_held).
    HELD_KEYS=()
}

evaluate_alerts() {
    local i unit cpu_cause="" mem_cause=""
    ((${#TOP_CPU_NAME[@]})) && cpu_cause="; top process: ${TOP_CPU_NAME[0]} (PID ${TOP_CPU_PID[0]})"
    ((${#TOP_MEM_NAME[@]})) && mem_cause="; top process: ${TOP_MEM_NAME[0]} (PID ${TOP_MEM_PID[0]})"

    # Without a baseline for this hour, an anomaly cannot be called finished.
    if [[ $CFG_ANOMALY_DETECTION == yes && -z $BASELINE_CPU ]]; then
        HELD_KEYS+=("anomaly:*")
    fi
    # A value over its fixed limit is not reported a second time as an anomaly.
    if check_threshold cpu "CPU usage" "$CPU_TENTHS" "$CFG_CPU_WARN" "$CFG_CPU_CRIT" \
        cpu "$cpu_cause"; then
        HELD_KEYS+=("anomaly:cpu")
    else
        check_anomaly cpu "CPU usage" "$CPU_TENTHS" "$BASELINE_CPU" "$cpu_cause"
    fi
    if check_threshold memory "Memory usage" "$MEM_TENTHS" "$CFG_MEM_WARN" "$CFG_MEM_CRIT" \
        memory "$mem_cause"; then
        HELD_KEYS+=("anomaly:memory")
    else
        check_anomaly memory "Memory usage" "$MEM_TENTHS" "$BASELINE_MEM" "$mem_cause"
    fi

    # Missing data must never look like a healthy system.
    if ((${#DISK_MOUNT[@]} == 0)); then
        add_alert WARNING disk "No disk data could be collected" disk-data
        HELD_KEYS+=("disk:*" "forecast:*")
    fi
    for i in "${!DISK_MOUNT[@]}"; do
        check_threshold disk "Disk ${DISK_MOUNT[i]}" "${DISK_TENTHS[i]}" \
            "$CFG_DISK_WARN" "$CFG_DISK_CRIT" "disk:${DISK_MOUNT[i]}"
        [[ -n ${DISK_FORECAST[i]} ]] || HELD_KEYS+=("forecast:${DISK_MOUNT[i]}")
        if [[ ${DISK_FORECAST[i]} =~ ^[0-9]+$ ]] && ((DISK_FORECAST[i] < CFG_DISK_FULL_DAYS)); then
            add_alert WARNING disk \
                "Disk ${DISK_MOUNT[i]} will be full in $(fmt_days "${DISK_FORECAST[i]}") at its current growth" \
                "forecast:${DISK_MOUNT[i]}"
        fi
    done

    for i in "${!SERVICE_NAME[@]}"; do
        case ${SERVICE_STATE[i]} in
            active | reloading | refreshing) ;;
            inactive | failed | deactivating)
                add_alert CRITICAL service "Service ${SERVICE_NAME[i]} is ${SERVICE_STATE[i]}" \
                    "service:${SERVICE_NAME[i]}"
                ;;
            *)
                add_alert WARNING service "Service ${SERVICE_NAME[i]} is ${SERVICE_STATE[i]}" \
                    "service:${SERVICE_NAME[i]}"
                ;;
        esac
    done

    if [[ $FAILED_UNITS_READ == no ]]; then
        add_alert WARNING systemd "Failed systemd units could not be read" systemd-data
        HELD_KEYS+=("systemd:*")
    fi
    for unit in "${FAILED_UNITS[@]}"; do
        # Services from SERVICES already have their own alert.
        [[ " ${SERVICE_NAME[*]} " == *" ${unit%.service} "* ||
            " ${SERVICE_NAME[*]} " == *" $unit "* ]] && continue
        add_alert WARNING systemd "Systemd unit $unit has failed" "systemd:$unit"
    done
}

status_exit_code() {
    case $OVERALL_STATUS in
        OK) return 0 ;;
        WARNING) return 1 ;;
        *) return 2 ;;
    esac
}
