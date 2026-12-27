#!/usr/bin/env bash
# Tests for notifications and error logs. Nothing is really sent.
# shellcheck source=tests/helpers.sh
source "$(dirname -- "${BASH_SOURCE[0]}")/helpers.sh"

SECRETS="$HOME/.config/linux-health-monitor/secrets"
TOKEN=123456:TEST-token_abc
mkdir -p "$(dirname "$SECRETS")"
printf 'TELEGRAM_BOT_TOKEN=%s\nTELEGRAM_CHAT_ID=-1001\n' "$TOKEN" >"$SECRETS"
chmod 600 "$SECRETS"

fresh_notify() { # CHANNELS
    fresh
    rm -f "${FAKE:?}/offline"
    : >"$FAKE/curl.args"; : >"$FAKE/curl.stdin"; : >"$FAKE/telegram.out"; : >"$FAKE/mail.out"
    printf 'NOTIFY="%s"\nEMAIL_TO=admin@example.com\n' "$1" >>"$WORK/test.conf"
}
waiting() { find "$WORK/reports/outbox" -type f 2>/dev/null | wc -l; }

# ---------- Telegram ----------
fresh_notify telegram; at 0
equal "a healthy system sends nothing" "" "$(<"$FAKE/telegram.out")"
disk 950000; at 5
contains "a new problem is sent" "testhost: CRITICAL alert" "$(<"$FAKE/telegram.out")"
contains "the message explains the problem" "NEW [CRITICAL] Disk / is at 95.0%" "$(<"$FAKE/telegram.out")"
contains "the message goes to the chat" 'chat_id=-1001' "$(<"$FAKE/curl.stdin")"
contains "the token is used" "bot$TOKEN/sendMessage" "$(<"$FAKE/curl.stdin")"
equal "the token is not in the command arguments" 0 "$(grep -c "$TOKEN" "$FAKE/curl.args")"
equal "sent messages leave the outbox" 0 "$(waiting)"
at 10
equal "the same problem is sent once" 1 "$(grep -c NEW "$FAKE/telegram.out")"
disk 100000; at 15; at 20
contains "recovery is sent" "testhost: recovered" "$(<"$FAKE/telegram.out")"

fresh_notify telegram; touch "$FAKE/offline"; disk 850000; at 0
equal "offline messages wait in the outbox" 1 "$(waiting)"
equal "a failed message does not change the exit code" 1 "$CODE"
contains "a failed message is logged" "NOTIFY-FAILED telegram" "$(<"$LOG")"
rm "${FAKE:?}/offline"; at 5
contains "waiting messages are sent later" "testhost: WARNING alert" "$(<"$FAKE/telegram.out")"
equal "the outbox is empty again" 0 "$(waiting)"

fresh_notify telegram; touch "$FAKE/offline"; disk 850000; at 0
touch -d '2 days ago' "$WORK/reports/outbox"/*; rm "${FAKE:?}/offline"; at 5
equal "messages older than a day are dropped" "0 " "$(waiting) $(<"$FAKE/telegram.out")"

fresh_notify telegram; disk 850000; run --config "$WORK/test.conf"
equal "looking at a report sends nothing" "" "$(<"$FAKE/telegram.out")"

run notify-test --config "$WORK/test.conf"
equal "notify-test reports success" "0 telegram: sent" "$CODE $OUTPUT"
chmod 644 "$SECRETS"; run notify-test --config "$WORK/test.conf"
equal "a secrets file others can read is refused" 3 "$CODE"
contains "the fix is explained" "chmod 600" "$OUTPUT"
chmod 600 "$SECRETS"
echo 'TELEGRAM_BOT_TOKEN=bad" token' >"$SECRETS"; at 5
equal "a bad token does not stop monitoring" 1 "$CODE"
contains "a bad token is explained" "TELEGRAM_BOT_TOKEN is missing or invalid" "$OUTPUT"
echo 'WRONG=1' >"$SECRETS"; at 10
equal "a broken secrets file does not stop monitoring" 1 "$CODE"
rm "$SECRETS"; run notify-test --config "$WORK/test.conf"
equal "a missing secrets file exits 3" 3 "$CODE"

# ---------- email ----------
fresh_notify email; disk 950000; at 0
contains "email has a recipient" "To: admin@example.com" "$(<"$FAKE/mail.out")"
contains "email has a subject" "Subject: testhost: CRITICAL alert" "$(<"$FAKE/mail.out")"
fresh; echo 'NOTIFY=email' >>"$WORK/test.conf"; at 0
equal "email without an address is refused" 3 "$CODE"
fresh; echo 'NOTIFY=pigeon' >>"$WORK/test.conf"; at 0
equal "an unknown channel is refused" 3 "$CODE"
fresh; run notify-test --config "$WORK/test.conf"
equal "notify-test without channels exits 3" 3 "$CODE"

# ---------- error logs ----------
fresh; : >"$FAKE/journal.log"; at 0
equal "logs are not read when all is well" "" "$(<"$FAKE/journal.log")"
printf 'TELEGRAM_BOT_TOKEN=%s\nTELEGRAM_CHAT_ID=-1001\n' "$TOKEN" >"$SECRETS"
chmod 600 "$SECRETS"
fresh_notify telegram; echo 'SERVICES="dead"' >>"$WORK/test.conf"; at 0
report=$(<"$WORK/reports/latest.json")
equal "service logs and recent errors are included" 3 "$(json_get "$report" 'len(d["recent_errors"])')"
contains "the service's own log comes first" 'cannot open "config"' \
    "$(json_get "$report" 'd["recent_errors"][0]')"
contains "logs are in the text report" "app[2]: ?[31mdisk error" "$(<"$WORK/reports/latest.txt")"
contains "only recent errors are read" "--priority=err --since=@$((START - 900))" "$(<"$FAKE/journal.log")"
contains "the service alert is sent" "Service dead is inactive" "$(<"$FAKE/telegram.out")"
equal "log lines are never sent" 0 \
    "$(cat "$FAKE/curl.args" "$FAKE/curl.stdin" "$FAKE/telegram.out" | grep -c 'disk error\|cannot open')"
echo 'LOG_LINES=0' >>"$WORK/test.conf"; at 5
equal "logs can be turned off" "[]" "$(json_get "$(<"$WORK/reports/latest.json")" 'd["recent_errors"]')"

finish
