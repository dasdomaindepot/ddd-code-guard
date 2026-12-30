#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
export GUARD="$ROOT/claude/skills/code-quality/bin/code-guard"
WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
export PROJECT="$WORK/project"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GUARD_WEB_URL GUARD_PROFILE_OVERRIDE GUARD_COMPARE_FINDINGS MAKEFLAGS MFLAGS
mkdir -p "$PROJECT"/{sub,tests,.ai,docs/.guard/logs} "$WORK/bin"
export PATH="$WORK/bin:$PATH"
export FIXTURE_CALLS="$WORK/calls"
cd "$PROJECT"
git init -q

cat > Makefile <<'MAKE'
test:
	@echo make-test >> "$$FIXTURE_CALLS"
	@exit "$${MAKE_TEST_EXIT:-0}"
lint:
	@echo lint >> "$$FIXTURE_CALLS"
MAKE
printf '{"scripts":{"test":"fixture"}}\n' > package.json
cat > "$WORK/bin/npm" <<'STUB'
#!/usr/bin/env bash
set -eu
[ "$#" -eq 2 ] && [ "$1" = run ] && [ "$2" = test ]
echo npm-test >> "$FIXTURE_CALLS"
STUB
chmod +x "$WORK/bin/npm"

cat > tests/run <<'RUN'
#!/usr/bin/env bash
set -eu
test "$PWD" = "$PROJECT"
test -f docs/.guard/running
echo lane-test >> "$FIXTURE_CALLS"
case "$1" in
    prepare) sleep 1; printf '%s\0' "${@:2}" ;;
    timeout) sleep 10 ;;
    lock)
        nested_exit=0
        "$GUARD" --only test || nested_exit=$?
        test "$nested_exit" = 2 ;;
    side-effect) touch unexpected-file ;;
    *) printf '%s\0' "${@:2}"; exit "$1" ;;
esac
RUN
chmod +x tests/run
git add .
git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm 'Testprojekt anlegen'
printf 'Vollergebnis\n' > docs/.guard/results.json
printf 'Volles Log\n' > docs/.guard/logs/test.log
printf 'Weiteres volles Log\n' > docs/.guard/logs/previous.log
cp -a docs/.guard/results.json docs/.guard/logs "$WORK"
FULL_FILES=(docs/.guard/results.json docs/.guard/logs docs/.guard/logs/*.log)
FULL_STAT="$(stat -c '%n %i %s %y %z' "${FULL_FILES[@]}")"
RESULT=docs/.guard/lane/results.json
PLAN="$WORK/plan with spaces.json"
ARG=$'space ; $(touch injected-file) * [x] "\nlast line'

plan() {
    jq -n --arg mode "$1" --arg action "$2" --arg arg "$ARG" '
        {schema:1, scope:"lane-staged", mode:$mode, reason:"Testdatei geändert",
         files:{"tests/run":["Name"]},
         test_argv:(if $mode == "voll" then null else ["./tests/run",$action,$arg,""] end)}' > "$PLAN"
}

run_guard() {
    local expected="$1" actual=0
    shift
    : > "$FIXTURE_CALLS"
    "$GUARD" "$@" > "$WORK/out" 2> "$WORK/err" || actual=$?
    if [ "$actual" -ne "$expected" ]; then
        cat "$WORK/out" "$WORK/err" >&2
        echo "Guard-Exit $actual, erwartet $expected" >&2
        exit 1
    fi
    test ! -e "$PROJECT/docs/.guard/running"
}

assert_status() {
    jq -e --arg id "$1" --arg status "$2" --argjson code "$3" '
        .checks[] | select(.id == $id) | .status == $status and .exit_code == $code
    ' "$RESULT" > /dev/null
}

"$GUARD" --help > "$WORK/help"
grep -Fq -- '--lane-test-plan FILE' "$WORK/help"

for mode in voll auswahl doku; do
    for exit_code in 0 1; do
        action="$exit_code"
        if [[ "$mode" = doku && "$exit_code" -eq 0 ]]; then
            action=prepare
        fi
        plan "$mode" "$action"
        MAKE_TEST_EXIT="$exit_code" run_guard "$exit_code" --lane-test-plan "$PLAN"
        jq -e --arg mode "$mode" '
            .scope == "lane-staged" and
            .lane_test_plan == {mode:$mode, reason:"Testdatei geändert", files:{"tests/run":["Name"]}}
            and all(.checks[] | select(.log != ""); .log == ("docs/.guard/lane/logs/" + .id + ".log"))
        ' "$RESULT" > /dev/null
        assert_status lint PASS 0
        grep -Fxq lint "$FIXTURE_CALLS"
        if [ "$mode" = doku ]; then
            assert_status npm-test SKIPPED 0
            if grep -Fxq npm-test "$FIXTURE_CALLS"; then exit 1; fi
        else
            assert_status npm-test PASS 0
            grep -Fxq npm-test "$FIXTURE_CALLS"
        fi
        if [ "$mode" = voll ]; then
            grep -Fxq make-test "$FIXTURE_CALLS"
            if grep -Fxq lane-test "$FIXTURE_CALLS"; then exit 1; fi
        else
            grep -Fxq lane-test "$FIXTURE_CALLS"
            if grep -Fxq make-test "$FIXTURE_CALLS"; then exit 1; fi
            printf '%s\0' "$ARG" "" | cmp - docs/.guard/lane/logs/test.log
        fi
        if [ "$exit_code" -eq 1 ]; then
            assert_status test FAIL "$([ "$mode" = voll ] && echo 2 || echo 1)"
        elif [ "$mode" = doku ]; then
            assert_status test SKIPPED 0
            jq -e '.checks[] | select(.id == "test") |
                .duration_s >= 1 and .note == "statische Vorbereitung erfolgreich"' "$RESULT" > /dev/null
        else
            assert_status test PASS 0
        fi
    done
done
test ! -e injected-file

plan auswahl 0
(cd sub && run_guard 0 --lane-test-plan "../../${PLAN##*/}")
assert_status test PASS 0

plan auswahl timeout
printf '1\n' > .ai/guard-test-timeout
run_guard 1 --lane-test-plan "$PLAN"
assert_status test TIMEOUT 124
jq -e '.checks[] | select(.id == "test") | .duration_s >= 1 and
    .note == "nach 1s abgebrochen"' "$RESULT" > /dev/null

plan doku timeout
run_guard 1 --lane-test-plan "$PLAN" --timeout 1
assert_status test FAIL 124
plan doku 77
run_guard 1 --lane-test-plan "$PLAN"
assert_status test FAIL 77

plan auswahl lock
run_guard 0 --lane-test-plan "$PLAN"
grep -Fq 'läuft bereits in diesem Worktree' docs/.guard/lane/logs/test.log
plan auswahl side-effect
run_guard 3 --lane-test-plan "$PLAN"
jq -e '.verdict == "UNSAFE" and .side_effect.detected' "$RESULT" > /dev/null
rm unexpected-file

printf 'version: 1\nchecks_aus:\n  - check: test\n    grund: Testweise abgeschaltet.\n' > .ai/guard-profile.yml
git add .ai/guard-profile.yml
git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm 'Vorhandenes Projektprofil abbilden'
for mode in auswahl doku; do
    plan "$mode" 1
    run_guard 0 --quiet --lane-test-plan "$PLAN" --base HEAD
    assert_status test SKIPPED 0
    grep -Fq 'Check test im Projekt abgeschaltet' "$WORK/err"
    if grep -Fxq lane-test "$FIXTURE_CALLS"; then exit 1; fi
done
rm .ai/guard-profile.yml
printf 'lint:\n\t@echo lint >> "$$FIXTURE_CALLS"\n' > Makefile
for mode in auswahl doku; do
    plan "$mode" 1
    run_guard 0 --quiet --lane-test-plan "$PLAN"
    assert_status test MISSING 0
    grep -Fq 'Check test fehlt' "$WORK/err"
    test ! -e docs/.guard/lane/logs/test.log
done
cp "$RESULT" "$WORK/latest"
plan auswahl 0
cp "$PLAN" "$WORK/valid"
for filter in \
    '.schema = 2' '.schema = true' '.scope = "full"' '.mode = "other"' \
    'del(.reason)' '.reason = ["fixture-secret-marker"]' '.files = []' \
    '.files = {"tests/run":"Name"}' '.files = {"tests/run":[1]}' \
    '.files = {"/tests/run":[]}' '.files = {"../tests/run":[]}' \
    'del(.test_argv)' '.test_argv = null' '.test_argv = "make test"' \
    '.test_argv = []' '.test_argv = [""]' '.test_argv = ["./tests/run",7]' \
    '.test_argv = ["./tests/run","\u0000"]'; do
    jq "$filter" "$WORK/valid" > "$PLAN"
    run_guard 2 --lane-test-plan "$PLAN"
    test ! -s "$FIXTURE_CALLS"
    grep -Fq -- '--lane-test-plan:' "$WORK/err"
    if grep -Eq 'fixture-secret-marker|Traceback' "$WORK/err"; then exit 1; fi
done
for invalid in '{"fixture-secret-marker":' '{} {}'; do
    printf '%s\n' "$invalid" > "$PLAN"
    run_guard 2 --lane-test-plan "$PLAN"
    test ! -s "$FIXTURE_CALLS"
    grep -Fq 'kein gültiges JSON' "$WORK/err"
    if grep -Eq 'fixture-secret-marker|Traceback' "$WORK/err"; then exit 1; fi
done
run_guard 2 --lane-test-plan "$WORK/nonexistent"
grep -Fq 'Datei nicht lesbar' "$WORK/err"
run_guard 2 --lane-test-plan
cp "$WORK/valid" "$PLAN"
for options in '--only test' '--baseline HEAD' '--full' '--list' '--install-make'; do
    read -r -a args <<< "$options"
    run_guard 2 --lane-test-plan "$PLAN" "${args[@]}"
    test ! -s "$FIXTURE_CALLS"
    grep -Fq 'nicht kombinierbar' "$WORK/err"
done
run_guard 2 --lane-test-plan "$PLAN" --only ""
grep -Fq 'nicht kombinierbar' "$WORK/err"

# Ein abgebrochener Parser darf selbst mit Teilausgabe keinen Check starten.
cat > "$WORK/bin/python3" <<'STUB'
#!/usr/bin/env bash
printf '{"mode":"auswahl"}\0./tests/run\0'
exit 2
STUB
chmod +x "$WORK/bin/python3"
run_guard 2 --lane-test-plan "$PLAN"
test ! -s "$FIXTURE_CALLS"
rm "$WORK/bin/python3"

mv docs/.guard/lane/logs "$WORK/lane-logs"
ln -s ../logs docs/.guard/lane/logs
run_guard 2 --lane-test-plan "$PLAN"
grep -Fq 'symbolischer Link' "$WORK/err"
rm docs/.guard/lane/logs
mv "$WORK/lane-logs" docs/.guard/lane/logs
cmp "$RESULT" "$WORK/latest"

cmp docs/.guard/results.json "$WORK/results.json"
diff -r docs/.guard/logs "$WORK/logs"
test "$(stat -c '%n %i %s %y %z' "${FULL_FILES[@]}")" = "$FULL_STAT"
