#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PROJECT="$WORK/project"
CONFIG="$PROJECT/.ai/guard-test-timeout"
mkdir -p "$PROJECT/.ai" "$WORK/bin"
printf 'test:\n\t@true\nlint:\n\t@true\ncoverage:\n\t@true\n' > "$PROJECT/Makefile"

# Prüft die an timeout übergebene Grenze, ohne auf ihren Ablauf zu warten.
cat > "$WORK/bin/timeout" <<'STUB'
#!/usr/bin/env bash
set -eu
[[ "$1" == --signal=TERM && "$2" == --kill-after=30 ]]
printf 'Zeitlimit %s\n' "$3"
shift 3
if [[ "${SIMULATE_TIMEOUT:-0}" == 1 && "$3" == 'make phpunit' ]]; then
    exit 124
fi
exec "$@"
STUB
chmod +x "$WORK/bin/timeout"
export PATH="$WORK/bin:$PATH"
unset GUARD_WEB_URL

run_guard() {
    local expected="$1" actual=0
    shift
    "$ROOT/claude/skills/code-quality/bin/code-guard" --project "$PROJECT" \
        --only test,lint,coverage --full --quiet "$@" > "$WORK/output" 2> "$WORK/errors" || actual=$?
    if [[ "$actual" != "$expected" ]]; then
        cat "$WORK/output" "$WORK/errors" >&2
        printf 'Erwarteter Exit %s, erhalten %s\n' "$expected" "$actual" >&2
        exit 1
    fi
}

expect_limit() {
    grep -Fx "Zeitlimit $2" "$PROJECT/docs/.guard/logs/$1.log"
}

run_guard 0
expect_limit test 600
[[ ! -s "$WORK/errors" ]]

printf '1200\n' > "$CONFIG"
run_guard 0
expect_limit test 1200
expect_limit lint 600
expect_limit coverage 3600
run_guard 0 --timeout 0
expect_limit test 0
expect_limit lint 0
expect_limit coverage 3600

for invalid in '' 0 -1 +1 0.5 1200s ' 1200' $'1200\n600' $'1200\n\n' 'ungueltiger-testwert'; do
    printf '%s' "$invalid" > "$CONFIG"
    run_guard 0
    expect_limit test 600
    grep -Fq 'Warnung: .ai/guard-test-timeout erwartet eine positive ganze Zahl in Sekunden. Verwende 600 s' "$WORK/errors"
    if grep -Fq 'ungueltiger-testwert' "$WORK/output" "$WORK/errors" "$PROJECT/docs/.guard/logs/test.log" "$PROJECT/docs/.guard/results.json"; then
        echo 'Der ungültige Wert wurde ausgegeben.' >&2
        exit 1
    fi
done

printf '1200\000' > "$CONFIG"
run_guard 0
expect_limit test 600
grep -Fq 'Warnung: .ai/guard-test-timeout' "$WORK/errors"

printf '001200' > "$CONFIG"
printf 'phpunit:\n\t@true\n' > "$PROJECT/Makefile"
SIMULATE_TIMEOUT=1 run_guard 1
expect_limit test 1200
jq -e '.checks[] | select(.id == "test") |
    .command == "make phpunit" and .status == "TIMEOUT" and .note == "nach 1200s abgebrochen"' \
    "$PROJECT/docs/.guard/results.json"

rm "$CONFIG"
run_guard 0
expect_limit test 600
[[ ! -s "$WORK/errors" ]]
