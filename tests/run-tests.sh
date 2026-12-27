#!/usr/bin/env bash
# Runs every tests/test-*.sh file at the same time and shows the results.
# Needs Bash, sqlite3 and python3 (to validate JSON).
set -uo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")" || exit 1

output=$(mktemp -d)
trap 'rm -rf -- "$output"' EXIT
files=(test-*.sh) pids=() status=0
for file in "${files[@]}"; do
    "./$file" >"$output/$file" 2>&1 &
    pids+=("$!")
done
for i in "${!files[@]}"; do
    wait "${pids[i]}" || status=1
    printf '== %s\n' "${files[i]}"
    cat "$output/${files[i]}"
done
if ((status == 0)); then echo 'ALL TESTS PASSED'; else echo 'SOME TESTS FAILED'; fi
exit "$status"
