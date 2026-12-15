#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
GUARD="$HERE/../../claude/skills/code-quality/bin/code-guard"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PROJECT="$TMP/projekt"
FIXTURE="$HERE/fixtures/frontend/package-lock.json.fixture"
REPORT="$PROJECT/docs/.guard/results.json"

mkdir -p "$TMP/bin" "$PROJECT/frontend" "$PROJECT/tools/worker jobs/runner" "$PROJECT/frontend/node_modules/ignored"
export PATH="$TMP/bin:$PATH" GUARD_WEB_URL=
# Test-Isolation: Der Test muss seine eigenen Attrappen für npm und find
# aufrufen. Geerbte, exportierte Shell-Funktionen gleichen Namens und per
# BASH_ENV/ENV nachgeladene Startdateien hätten in Guard und check-npm-audit
# Vorrang vor PATH und würden die Attrappen überdecken. Entfernt wird nur das.
unset -f npm find
unset BASH_ENV ENV
export AUDIT_CALLS="$TMP/calls"
cat > "$TMP/bin/npm" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == --prefix && "$3" == audit && " $* " == *" --include=dev "* && " $* " == *" --json "* ]]
directory="$2"
printf '%s\n' "$directory" >> "$AUDIT_CALLS"
jq -e '.packages["node_modules/audit-fixture-package"].dev == true' "$directory/package-lock.json" >/dev/null
severity="$(cat "$directory/severity")"
if [ "$severity" = error ]; then
    echo 'fixture-secret-json'
    echo 'fixture-secret-stderr' >&2
    exit 1
fi
if [ "$severity" = unmeasurable ]; then
    echo 'fixture-secret-stderr' >&2
    exit 77
fi
jq -nc --arg severity "$severity" '
    def count($level): if $severity == $level then 1 else 0 end;
    {metadata:{vulnerabilities:{low:count("low"),moderate:count("moderate"),
        high:count("high"),critical:count("critical")}}}'
if [ -f "$directory/npm-exit" ]; then
    exit "$(cat "$directory/npm-exit")"
fi
case "$severity" in high|critical) exit 1 ;; esac
STUB
chmod +x "$TMP/bin/npm"

put_lock() {
    cp "$FIXTURE" "$PROJECT/$1/package-lock.json"
    printf '%s\n' "$2" > "$PROJECT/$1/severity"
}

run_guard() {
    local expected="$1" code=0
    : > "$AUDIT_CALLS"
    "$GUARD" --project "$PROJECT" --only npm-audit --no-color > "$TMP/output" 2>&1 || code=$?
    if [ "$code" -ne "$expected" ]; then
        cat "$TMP/output" >&2
        echo "Exit $code statt $expected" >&2
        exit 1
    fi
}

put_lock frontend high
put_lock "tools/worker jobs/runner" low
put_lock frontend/node_modules/ignored critical
run_guard 1
diff -u <(printf '%s\n' './frontend' './tools/worker jobs/runner') <(sort "$AUDIT_CALLS") || {
    cat "$TMP/output" >&2
    exit 1
}
jq -e '.verdict == "FAIL" and .counts.MISSING == 0 and
    (.checks[] | .id == "npm-audit" and .status == "FAIL" and
        (.note | contains("FAIL ./frontend: 0 low, 0 moderate, 1 high") and contains("PASS ./tools/")))' "$REPORT" >/dev/null

put_lock . critical
put_lock frontend moderate
run_guard 1
jq -e '.verdict == "FAIL" and
    (.checks[] | .note | contains("FAIL .: 0 low, 0 moderate, 0 high, 1 critical") and
        contains("WARN ./frontend: 1 moderate Befunde"))' "$REPORT" >/dev/null

put_lock . clean
run_guard 0
grep -qF 'WARN ./frontend: 1 moderate Befunde' "$TMP/output"
jq -e '.verdict == "PASS" and .counts.MISSING == 0 and .counts.WARN == 1 and
    (.checks[] | .status == "WARN" and (.note | contains("WARN ./frontend: 1 moderate Befunde")))' "$REPORT" >/dev/null

put_lock frontend error
run_guard 1
grep -qF 'kein auswertbarer npm-Audit-Bericht' "$TMP/output"
if grep -RFq 'fixture-secret-' "$TMP/output" "$PROJECT/docs/.guard"; then
    echo "Rohe npm-Ausgabe ist im Bericht gelandet" >&2
    exit 1
fi

run_check() {
    local expected="$1" code=0
    shift
    (cd "$PROJECT" && "${GUARD%/*}/check-npm-audit" 0 "$TMP/bin/npm" -- "$@") > "$TMP/output" 2>&1 || code=$?
    if [ "$code" -ne "$expected" ]; then
        cat "$TMP/output" >&2
        echo "check-npm-audit: Exit $code statt $expected" >&2
        exit 1
    fi
}

# npm Exit 77 ohne JSON: nicht messbar, also MISSING statt FAIL.
put_lock frontend unmeasurable
run_check 77 ./frontend/package-lock.json
grep -qxF 'MISSING ./frontend: npm-Audit nicht messbar (npm Exit 77).' "$TMP/output"
if grep -q '^FAIL' "$TMP/output"; then
    echo "Exit 77 ohne JSON darf nicht FAIL sein" >&2
    exit 1
fi
run_check 77 ./frontend/package-lock.json ./package-lock.json
grep -qF 'PASS .: 0 low' "$TMP/output"
run_guard 1
jq -e '.counts.FAIL == 0 and .counts.MISSING == 1 and
    (.checks[] | .id == "npm-audit" and .status == "MISSING" and
        (.note | contains("nicht messbar")))' "$REPORT" >/dev/null
if grep -RFq 'fixture-secret-' "$TMP/output" "$PROJECT/docs/.guard"; then
    echo "Rohe npm-Ausgabe ist im Bericht gelandet" >&2
    exit 1
fi

# Ein echter Fehler in einem anderen Lockfile hat Vorrang vor der Messlücke.
sed -i 's/^low$/error/' "$PROJECT/tools/worker jobs/runner/severity"
run_check 1 ./frontend/package-lock.json "./tools/worker jobs/runner/package-lock.json"
grep -qxF 'MISSING ./frontend: npm-Audit nicht messbar (npm Exit 77).' "$TMP/output"
grep -qF 'FAIL ./tools/worker\ jobs/runner: kein auswertbarer npm-Audit-Bericht (npm Exit 1).' "$TMP/output"
printf 'low\n' > "$PROJECT/tools/worker jobs/runner/severity"

# Jeder andere Exit ohne JSON bleibt FAIL.
put_lock frontend error
run_check 1 ./frontend/package-lock.json
grep -qxF 'FAIL ./frontend: kein auswertbarer npm-Audit-Bericht (npm Exit 1).' "$TMP/output"

# npm Exit 77 mit JSON: Befunde werden wie bisher bewertet.
put_lock frontend high
printf '77\n' > "$PROJECT/frontend/npm-exit"
run_check 1 ./frontend/package-lock.json
grep -qxF 'FAIL ./frontend: 0 low, 0 moderate, 1 high, 0 critical' "$TMP/output"
put_lock frontend clean
run_check 1 ./frontend/package-lock.json
grep -qxF 'FAIL ./frontend: npm-Audit fehlgeschlagen (npm Exit 77).' "$TMP/output"
rm "$PROJECT/frontend/npm-exit"

put_lock frontend low
touch "$PROJECT/frontend/npm-shrinkwrap.json"
run_guard 1
grep -qF 'npm würde npm-shrinkwrap.json statt package-lock.json prüfen' "$TMP/output"
if grep -qxF './frontend' "$AUDIT_CALLS"; then
    echo "npm hätte das falsche Lockfile geprüft" >&2
    exit 1
fi
rm "$PROJECT/frontend/npm-shrinkwrap.json"
run_guard 0
jq -e '.verdict == "PASS" and .counts.PASS == 1 and .counts.WARN == 0 and
    (.checks[] | .note | contains("PASS ./frontend: 1 low, 0 moderate"))' "$REPORT" >/dev/null

: > "$AUDIT_CALLS"
ln -s "$BASH" "$TMP/bin/bash"
code=0
(cd "$PROJECT" && PATH="$TMP/bin" "${GUARD%/*}/check-npm-audit" \
    0 "$TMP/bin/npm" -- ./frontend/package-lock.json) > "$TMP/output" 2>&1 || code=$?
test "$code" -eq 77
grep -qxF 'MISSING npm-Audit: jq nicht im PATH.' "$TMP/output"
test ! -s "$AUDIT_CALLS"

touch "$PROJECT/Makefile"
rm "$PROJECT/package-lock.json" "$PROJECT/frontend/package-lock.json" "$PROJECT/tools/worker jobs/runner/package-lock.json"
run_guard 1
test ! -s "$AUDIT_CALLS"
jq -e '.verdict == "INCOMPLETE" and .counts.MISSING == 1' "$REPORT" >/dev/null

cat > "$TMP/bin/find" <<'STUB'
#!/usr/bin/env bash
if [[ "$1" == . && " $* " == *" -name package-lock.json "* ]]; then
    if [ -f ./frontend/package-lock.json ]; then
        printf '%s\0' ./frontend/package-lock.json
    fi
    echo 'fixture-secret-find' >&2
    exit 1
fi
exec "$REAL_FIND" "$@"
STUB
REAL_FIND="$(command -v find)"
export REAL_FIND
chmod +x "$TMP/bin/find"

assert_search_failure() {
    run_guard 1
    jq -e '.verdict == "FAIL" and .counts.MISSING == 0 and
        (.checks[] | .id == "npm-audit" and .status == "FAIL" and
            (.note | contains("FAIL Lockfile-Suche")))' "$REPORT" >/dev/null || {
        cat "$TMP/output" >&2
        exit 1
    }
}

assert_search_failure
test ! -s "$AUDIT_CALLS"

put_lock frontend low
assert_search_failure
grep -qxF './frontend' "$AUDIT_CALLS"
if grep -RFq 'fixture-secret-find' "$TMP/output" "$PROJECT/docs/.guard"; then
    echo "Rohe find-Ausgabe ist im Bericht gelandet" >&2
    exit 1
fi

rm "$TMP/bin/find"
run_guard 0
grep -qxF './frontend' "$AUDIT_CALLS"
jq -e '.verdict == "PASS" and (.checks[] | .id == "npm-audit" and .status == "PASS")' "$REPORT" >/dev/null

echo 'OK: npm audit prüft Lockfiles, Suchfehler und Audit-Ausgaben'
