# shellcheck shell=bash
# shellcheck disable=SC2034  # LOG_LINE is used by report.sh.
# Recent error messages from the systemd journal, collected only when there are
# alerts. They stay in the local reports and are never sent in notifications,
# because log lines can contain private data.

readonly LOG_MINUTES=15 LOG_MAX_LENGTH=200

# read_journal JOURNALCTL_ARGUMENTS...: adds new lines to LOG_LINE.
read_journal() {
    local line known
    while IFS= read -r line; do
        line=$(sanitize "${line:0:LOG_MAX_LENGTH}")
        [[ -n $line ]] || continue
        for known in "${LOG_LINE[@]}"; do
            [[ $known == "$line" ]] && continue 2
        done
        LOG_LINE+=("$line")
    done < <(timeout 10 journalctl --quiet --no-pager --output=short-iso \
        --lines="$CFG_LOG_LINES" "$@" 2>/dev/null)
}

collect_logs() {
    local key
    LOG_LINE=()
    ((CFG_LOG_LINES > 0 && ${#ALERT_KEY[@]} > 0)) || return 0
    command -v journalctl >/dev/null || return 0

    # A stopped service may have failed long ago, so its own last lines are
    # shown whatever their age or priority.
    for key in "${ALERT_KEY[@]}"; do
        case $key in
            service:* | systemd:*) read_journal --unit="${key#*:}" ;;
        esac
    done
    read_journal --priority=err --since="@$((NOW - LOG_MINUTES * 60))"
}
