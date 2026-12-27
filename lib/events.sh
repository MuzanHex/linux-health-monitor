# shellcheck shell=bash
# Turns repeated alerts into a few useful events:
#   NEW        the problem is confirmed
#   WORSE      it went from WARNING to CRITICAL
#   REMINDER   it is still there after REMIND_HOURS
#   RECOVERED  it is gone

# After a gap this long (computer switched off), checks are not "in a row".
readonly EVENT_MAX_GAP=7200

add_event() { # TYPE KEY LEVEL MESSAGE
    EVENT_TYPE+=("$1") EVENT_KEY+=("$2") EVENT_LEVEL+=("$3") EVENT_MESSAGE+=("$4")
}

# CPU and memory have short, harmless peaks, so they must stay bad for several
# checks. A full disk or a stopped service is reported at once.
checks_needed() {
    case $1 in
        cpu | memory | anomaly:* | forecast:*) printf '%d' "$CFG_ALERT_AFTER" ;;
        *) printf '1' ;;
    esac
}

# True when the data for this alert was not available in this run, so its
# absence does not prove that the problem is gone.
is_held() {
    local pattern
    for pattern in "${HELD_KEYS[@]}"; do
        # shellcheck disable=SC2053  # The pattern is meant to match as a glob.
        [[ $1 == $pattern ]] && return 0
    done
    return 1
}

state_sql() { # KEY LEVEL BAD GOOD FIRING SINCE NOTIFIED MESSAGE
    printf 'INSERT INTO alert_state VALUES (%s,%s,%d,%d,%d,%d,%d,%s);\n' "$(sql_text "$1")" \
        "$(sql_text "$2")" "$3" "$4" "$5" "$6" "$7" "$(sql_text "$8")"
}

# Compares this run with the stored state and saves everything in one
# transaction, so a crash cannot leave half of an update behind.
update_history() {
    local rows last_run=0 i key level bad good firing since notified message sql
    local -A old=() current=()
    EVENT_TYPE=() EVENT_KEY=() EVENT_LEVEL=() EVENT_MESSAGE=()

    history_create || return 1
    last_run=$(db_run <<<'SELECT coalesce(max(ts), 0) FROM samples;') || return 1
    rows=$(db_run <<<'SELECT key, level, bad, good, firing, since, notified, message FROM alert_state;') ||
        return 1
    while IFS=$SEP read -r key message; do
        [[ -n $key ]] && old[$key]=$message
    done <<<"$rows"

    sql=$'BEGIN IMMEDIATE;\nDELETE FROM alert_state;\n'
    for i in "${!ALERT_KEY[@]}"; do
        key=${ALERT_KEY[i]}
        current[$key]=1
        level="" bad=0 firing=0 since=$NOW notified=0
        if [[ -n ${old[$key]:-} ]]; then
            IFS=$SEP read -r level bad _ firing since notified _ <<<"${old[$key]}"
            if ((!firing && NOW - last_run > EVENT_MAX_GAP)); then
                bad=0 since=$NOW
            fi
        fi
        bad=$((bad + 1))
        message=${ALERT_MESSAGE[i]}

        if ((!firing)); then
            level=${ALERT_LEVEL[i]}
            if ((bad >= $(checks_needed "$key"))); then
                firing=1 notified=$NOW
                add_event NEW "$key" "$level" "$message"
            fi
        elif [[ $level == WARNING && ${ALERT_LEVEL[i]} == CRITICAL ]]; then
            level=CRITICAL notified=$NOW
            add_event WORSE "$key" "$level" "$message"
        elif ((CFG_REMIND_HOURS > 0 && NOW - notified >= CFG_REMIND_HOURS * 3600)); then
            notified=$NOW
            add_event REMINDER "$key" "$level" "$message"
        fi
        # The stored level never drops while firing. Otherwise a value moving
        # around the critical limit would send WORSE again and again.
        sql+=$(state_sql "$key" "$level" "$bad" 0 "$firing" "$since" "$notified" "$message")$'\n'
    done

    for key in "${!old[@]}"; do
        [[ -z ${current[$key]:-} ]] || continue
        IFS=$SEP read -r level bad good firing since notified message <<<"${old[$key]}"
        if ! is_held "$key"; then
            ((firing)) || continue
            good=$((good + 1))
            if ((good >= CFG_RECOVER_AFTER)); then
                add_event RECOVERED "$key" "$level" \
                    "After $(fmt_uptime "$((NOW - since))"), no longer: $message"
                continue
            fi
        fi
        sql+=$(state_sql "$key" "$level" "$bad" "$good" "$firing" "$since" "$notified" "$message")$'\n'
    done

    for i in "${!EVENT_TYPE[@]}"; do
        sql+="INSERT INTO events (ts, type, key, level, message) VALUES ($NOW, "
        sql+="$(sql_text "${EVENT_TYPE[i]}"), $(sql_text "${EVENT_KEY[i]}"), "
        sql+="$(sql_text "${EVENT_LEVEL[i]}"), $(sql_text "${EVENT_MESSAGE[i]}"));"$'\n'
    done
    db_run <<<"$sql$(sample_sql)"$'\nCOMMIT;'
}

record_history() {
    if [[ $HISTORY_OK == yes ]] && ! update_history; then
        history_failed "cannot write to $(history_db)"
    fi
    # Without history every alert is an event, so that nothing is lost.
    if [[ $HISTORY_OK == no ]]; then
        local i
        EVENT_TYPE=() EVENT_KEY=() EVENT_LEVEL=() EVENT_MESSAGE=()
        for i in "${!ALERT_KEY[@]}"; do
            add_event NEW "${ALERT_KEY[i]}" "${ALERT_LEVEL[i]}" "${ALERT_MESSAGE[i]}"
        done
    fi
}
