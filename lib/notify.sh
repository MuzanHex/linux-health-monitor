# shellcheck shell=bash
# Sends alert events by Telegram or email. Messages are written to an outbox
# first, so they are sent later if the network is down.

readonly OUTBOX_MAX_MINUTES=1440 MESSAGE_MAX_LENGTH=3500

secrets_file() { printf '%s/linux-health-monitor/secrets' "${XDG_CONFIG_HOME:-$HOME/.config}"; }

# The first line is also used as the email subject.
event_message() {
    local i title="recovered"
    for i in "${!EVENT_TYPE[@]}"; do
        [[ ${EVENT_TYPE[i]} != RECOVERED ]] || continue
        if [[ ${EVENT_LEVEL[i]} == CRITICAL ]]; then
            title="CRITICAL alert"
            break
        fi
        title="WARNING alert"
    done
    printf '%s: %s\n%s\n' "$HOST_NAME" "$title" "$TIMESTAMP"
    for i in "${!EVENT_TYPE[@]}"; do
        printf '\n%s [%s] %s\n' "${EVENT_TYPE[i]}" "${EVENT_LEVEL[i]}" "${EVENT_MESSAGE[i]}"
    done
}

send_telegram() { # MESSAGE_FILE
    local file mode SECRET_TELEGRAM_BOT_TOKEN="" SECRET_TELEGRAM_CHAT_ID=""
    file=$(secrets_file)
    [[ -r $file ]] || { hm_warn "Telegram: cannot read $file"; return 1; }
    mode=$(stat -Lc %a -- "$file")
    [[ $mode == ?00 ]] || { hm_warn "Telegram: run chmod 600 $file"; return 1; }
    # In a subshell, a mistake in this file cannot stop the monitor.
    (parse_settings "$file" SECRET_ TELEGRAM_BOT_TOKEN TELEGRAM_CHAT_ID) || return 1
    parse_settings "$file" SECRET_ TELEGRAM_BOT_TOKEN TELEGRAM_CHAT_ID
    [[ $SECRET_TELEGRAM_BOT_TOKEN =~ ^[0-9]+:[A-Za-z0-9_-]+$ ]] ||
        { hm_warn "Telegram: TELEGRAM_BOT_TOKEN is missing or invalid"; return 1; }
    [[ $SECRET_TELEGRAM_CHAT_ID =~ ^(-?[0-9]+|@[A-Za-z0-9_]+)$ ]] ||
        { hm_warn "Telegram: TELEGRAM_CHAT_ID is missing or invalid"; return 1; }

    # The token goes through stdin: command arguments are visible to all users.
    curl -q --silent --show-error --fail --max-time 15 --output /dev/null --config - \
        --data-urlencode "text@$1" <<CURL
url = "https://api.telegram.org/bot$SECRET_TELEGRAM_BOT_TOKEN/sendMessage"
data-urlencode = "chat_id=$SECRET_TELEGRAM_CHAT_ID"
CURL
}

send_email() { # MESSAGE_FILE
    local program subject
    program=$(command -v sendmail || command -v /usr/sbin/sendmail) ||
        { hm_warn "Email: sendmail is not installed (for example, install msmtp-mta)"; return 1; }
    IFS= read -r subject <"$1"
    {
        printf 'To: %s\nSubject: %s\n' "$CFG_EMAIL_TO" "$subject"
        printf 'MIME-Version: 1.0\nContent-Type: text/plain; charset=UTF-8\n\n'
        cat -- "$1"
    } | timeout 20 "$program" -t -i
}

# Call after record_history, which decides the events of this run.
queue_notifications() {
    local channel message outbox="$CFG_REPORT_DIR/outbox"
    ((${#EVENT_TYPE[@]})) && [[ -n $CFG_NOTIFY ]] || return 0
    mkdir -p -- "$outbox" || return 1
    message=$(event_message)
    message=$(printf '%s' "${message:0:MESSAGE_MAX_LENGTH}" | iconv -f UTF-8 -t UTF-8 -c)
    for channel in $CFG_NOTIFY; do
        printf '%s\n' "$message" >"$outbox/$NOW.$channel" || return 1
    done
}

send_notifications() {
    local channel file outbox="$CFG_REPORT_DIR/outbox"
    [[ -d $outbox ]] || return 0
    find "$outbox" -type f -mmin "+$OUTBOX_MAX_MINUTES" -delete
    for channel in $CFG_NOTIFY; do
        for file in "$outbox"/*."$channel"; do
            [[ -f $file ]] || continue
            if "send_$channel" "$file"; then
                rm -f -- "$file"
            else
                hm_warn "$channel notification not sent; it will be tried again"
                printf '%s NOTIFY-FAILED %s, will try again\n' "$TIMESTAMP" "$channel" \
                    >>"$CFG_REPORT_DIR/alerts.log"
                # The other messages would most likely fail as well.
                break
            fi
        done
    done
}

notify_test() {
    local channel file status=0
    [[ -n $CFG_NOTIFY ]] || hm_die "notifications are off: set NOTIFY in the config file"
    file=$(mktemp) || hm_die "cannot create a temporary file"
    printf '%s: test message\nLinux Health Monitor notifications work.\n' \
        "$(<"$HM_PROC_ROOT/sys/kernel/hostname")" >"$file"
    for channel in $CFG_NOTIFY; do
        if "send_$channel" "$file"; then
            printf '%s: sent\n' "$channel"
        else
            printf '%s: FAILED\n' "$channel"
            status=$HM_EXIT_ERROR
        fi
    done
    rm -f -- "$file"
    return "$status"
}
