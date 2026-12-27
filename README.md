# Linux Health Monitor

A lightweight Linux monitoring tool written in Bash. It learns what is normal for a computer, detects unusual usage, predicts when disks will be full, and reports only the changes that matter, by log, Telegram or email.

## Demo

`./tests/demo.sh` simulates a server with four quiet days and then a memory leak. Nine checks lead to only four alert events:

```
12:00  memory 39%  ->  OK
12:05  memory 66%  ->  WARNING
12:10  memory 72%  ->  WARNING
12:15  memory 78%  ->  WARNING
12:20  memory 85%  ->  WARNING
12:25  memory 91%  ->  WARNING
12:30  memory 96%  ->  CRITICAL
12:35  memory 40%  ->  OK
12:40  memory 39%  ->  OK

12:15 NEW [WARNING] Memory usage is unusual: 78.0%, normally up to 38.0% at this time; top process: java (PID 2210)
12:30 NEW [CRITICAL] Memory usage is at 96.0% (limit 95%); top process: java (PID 2210)
12:40 RECOVERED [CRITICAL] After 0d 0h 20m, no longer: Memory usage is at 96.0% ...
12:40 RECOVERED [WARNING] After 0d 0h 35m, no longer: Memory usage is unusual: 78.0% ...
```

The leak was reported at 12:15, before memory reached the fixed 80% limit. (Log lines are shortened here.)

## How it fits together

```mermaid
flowchart LR
    T[cron or systemd timer] --> C[Collect metrics]
    C --> A[Check limits, anomalies and forecasts]
    H[(SQLite history)] --> A
    A --> E[Decide alert events]
    E --> H
    E --> R[Text and JSON reports]
    E --> N[Telegram or email]
```

## Features

- CPU, load average, memory, swap and disk usage
- Top processes by CPU and by memory, plus zombie count
- systemd service status and failed units
- WARNING and CRITICAL alerts with configurable limits
- History in SQLite, with a daily summary
- Anomaly detection based on what is normal at this time of day
- Disk-full forecast
- Alert events without noise: confirmed, repeated only as reminders, and closed on recovery
- Text and JSON reports, with automatic cleanup of old ones
- Telegram and email notifications, sent later if the network is down
- Recent error logs next to the alerts
- Scheduled runs with cron or a systemd timer
- Automated tests that use a fake system, run by GitHub Actions

## Requirements

Bash 4.4+, systemd, cron, `sqlite3` 3.25+, and the standard Ubuntu/Debian command-line tools. Telegram needs `curl`, and email needs a `sendmail` program. The tests also need `python3`, and linting needs `shellcheck`.

## Usage

```bash
./bin/health-monitor                  # print a text report
./bin/health-monitor --format json    # print JSON
./bin/health-monitor --save --quiet   # save reports and history, print nothing
./bin/health-monitor history          # daily summary and latest alert events
```

| Exit code | Meaning |
|---|---|
| 0 | OK |
| 1 | WARNING |
| 2 | CRITICAL |
| 3 | The monitor could not run (for example, a bad setting) |

The status, alerts and exit code always describe the system right now. Only runs with `--save` add to the history, create alert events and send notifications.

## How the smart features work

**Alert events.** CPU, memory, anomaly and forecast alerts must appear in 3 saved checks in a row before they count. Disk and service problems count at once.

| Event | Meaning |
|---|---|
| `NEW` | A problem is confirmed |
| `WORSE` | It went from WARNING to CRITICAL |
| `REMINDER` | It is still active after 24 hours |
| `RECOVERED` | It has been gone for 2 checks in a row |

**Anomalies.** Current CPU and memory use is compared with the 95th percentile of the last 14 days, one hour either side of the current time. A value 20 percentage points above that is unusual. A nightly backup is therefore normal at night but not at noon. This needs history from 3 earlier days at about the same time, and a lasting change becomes the new normal after a few days.

**Disk forecast.** Growth is the median (Theil-Sen) slope of hourly disk usage over the last 7 days, measured separately in each half of the period. The slower half is used, so one big download is not mistaken for steady growth. This needs 24 hours of history.

## Configuration

The defaults are in `config/health-monitor.conf`. To customise them:

```bash
mkdir -p ~/.config/linux-health-monitor
cp config/health-monitor.conf ~/.config/linux-health-monitor/
```

The file is parsed as plain `KEY=value` text and never executed.

## Notifications

Notifications are off by default. Each message contains the computer name, the time and the alert events. Error log lines are never sent, because they can contain private data.

**Telegram**

1. In Telegram, create a bot with [@BotFather](https://t.me/BotFather) and send your new bot a message.
2. Create the secrets file, then add your own values with an editor:

   ```bash
   mkdir -p ~/.config/linux-health-monitor
   install -m 600 /dev/null ~/.config/linux-health-monitor/secrets
   nano ~/.config/linux-health-monitor/secrets
   ```

   ```
   TELEGRAM_BOT_TOKEN=your-bot-token
   TELEGRAM_CHAT_ID=your-chat-id
   ```

3. Set `NOTIFY="telegram"` in the config file and send a test message:

   ```bash
   ./bin/health-monitor notify-test
   ```

Keep the token out of Git. The monitor refuses a secrets file that other users can read.

**Email.** Install and configure a `sendmail` program such as `msmtp-mta`, then set `NOTIFY="email"` and `EMAIL_TO`. Use `NOTIFY="telegram email"` for both.

If a message cannot be sent, it waits in an outbox and is tried again at each check for one day.

## Scheduling

```bash
./bin/health-monitor schedule install --every 5                  # cron
./bin/health-monitor schedule install --every 5 --with systemd   # systemd user timer
./bin/health-monitor schedule status
./bin/health-monitor schedule remove
```

Only one method is active at a time, and installing one replaces the other. With cron, this manages one marked line and leaves your other jobs alone.

A systemd user timer runs only while you are logged in, unless you run `loginctl enable-linger`. Its output is in `journalctl --user -u linux-health-monitor`.

The schedule contains the full path to the program, so run `install` again if you move the project.

Reports are saved in `~/.local/state/linux-health-monitor`. `latest.txt` and `latest.json` point to the newest ones, alert events are added to `alerts.log`, and measurements are in `history.db`.

## Tests

```bash
./tests/run-tests.sh
shellcheck -x bin/health-monitor lib/*.sh tests/*.sh
```

GitHub Actions runs both on every push and pull request (`.github/workflows/ci.yml`).

## Design notes

- **CPU usage** is measured between two samples of `/proc/stat`. Per-process CPU uses the same interval, because `ps` reports an average over each process's lifetime.
- **Memory usage** is based on `MemAvailable`, so reclaimable cache is not counted as used.
- **Snap (squashfs) mounts are skipped**, because they are always 100% full. Network mounts are skipped because they can hang.
- **Missing data raises a warning or an error**, so a failed check never looks healthy.

## Project layout

```
bin/health-monitor          command-line entry point
lib/                        config, collectors, history, alerts, events, logs,
                            notifications, reports, schedule
config/health-monitor.conf  default settings
tests/run-tests.sh          runs all test files in parallel
tests/demo.sh               simulated demo
.github/workflows/ci.yml    GitHub Actions
```
