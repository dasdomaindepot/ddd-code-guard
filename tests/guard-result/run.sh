#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GUARD_VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ROOT/claude/skills/code-quality/bin/code-guard")"
READER="$ROOT/claude/skills/code-quality/bin/guard-ergebnis"
WRITER="$ROOT/claude/skills/code-quality/bin/code-guard"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
PROJECT="$TMP/project"
mkdir -p "$PROJECT/docs/.guard"
git -C "$TMP" init -q project
RESULT="$PROJECT/docs/.guard/results.json"

assert_result() {
    local expected="$1" pattern="$2" actual=0
    "$READER" "$PROJECT" > "$TMP/output" 2>&1 || actual=$?
    if [ "$actual" -ne "$expected" ] || ! grep -q "$pattern" "$TMP/output"; then
        printf 'Expected exit %s and %s, got exit %s:\n' "$expected" "$pattern" "$actual" >&2
        cat "$TMP/output" >&2
        exit 1
    fi
}

assert_result 2 '^FEHLT: .*results.json .* Guard selbst fahren$'
: > "$RESULT"
assert_result 2 '^LEER: .* Guard selbst fahren$'
printf ' \n\t' > "$RESULT"
assert_result 2 '^LEER: .* Guard selbst fahren$'
printf '{broken\n' > "$RESULT"
assert_result 2 '^UNGÜLTIG: .* Guard selbst fahren$'
printf '\377' > "$RESULT"
assert_result 2 '^UNLESBAR: .* Guard selbst fahren$'
printf '{"generated_at":"dummy-secret-marker","verdict":"PASS"}' > "$RESULT"
assert_result 2 '^UNGÜLTIG: .* Guard selbst fahren$'
if grep -Eq 'dummy-secret-marker|Traceback' "$TMP/output"; then
    printf 'Error output exposed file contents or a traceback\n' >&2
    exit 1
fi
printf '{"generated_at":"2099-01-01T00:00:00+00:00","verdict":"PASS","checks":null}' > "$RESULT"
assert_result 2 '^UNGÜLTIG: .* Guard selbst fahren$'
printf '{"generated_at":"2099-01-01T00:00:00+00:00","verdict":"PASS","checks":[]}' > "$RESULT"
assert_result 0 'OK: PASS'
printf '{"generated_at":"2099-01-01T00:00:00+00:00","verdict":"FAIL","checks":[]}' > "$RESULT"
assert_result 1 'ROT: FAIL'
printf '{"generated_at":"2099-01-01T00:00:00+00:00","verdict":"PASS_WITH_GAPS","checks":[{"status":"FAIL","label":"Unit test"}]}' > "$RESULT"
assert_result 1 'ROT: PASS_WITH_GAPS .* Unit test'
printf '{"generated_at":"2000-01-01T00:00:00+00:00","verdict":"PASS_WITH_GAPS","checks":[]}' > "$RESULT"
: > "$PROJECT/.bashrc"
assert_result 0 'OK: PASS_WITH_GAPS'
printf 'edited\n' > "$PROJECT/.bashrc"
assert_result 2 'VERALTET: .bashrc'
printf '{"generated_at":"2099-01-01T00:00:00+00:00","verdict":"PASS","checks":[],"side_effect":{"detected":true}}' > "$RESULT"
assert_result 3 'UNSAFE SIDE EFFECT'

mkdir -p "$PROJECT/docs/.guard/lane"
printf '{"generated_at":"2099-01-01T00:00:00+00:00","verdict":"PASS","checks":[],"scope":"lane-staged"}\n' \
    > "$PROJECT/docs/.guard/lane/results.json"
cp "$PROJECT/docs/.guard/lane/results.json" "$RESULT"
assert_result 2 '^UNGÜLTIG: .* enthält ein Lane-Ergebnis'
jq 'del(.scope)' "$RESULT" > "$PROJECT/docs/.guard/lane/results.json"
rm "$RESULT"
assert_result 2 '^FEHLT: .*results.json'

# A failed JSON writer must preserve the last complete result.
printf 'test:\n\t@true\n' > "$PROJECT/Makefile"
printf '{"generated_at":"2099-01-01T00:00:00+00:00","verdict":"PASS","checks":[]}\n' > "$RESULT"
cp "$RESULT" "$TMP/previous"
REAL_JQ="$(command -v jq)"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/jq" <<'WRAPPER'
#!/usr/bin/env bash
for arg in "$@"; do
    if [ "$arg" = 'schema' ]; then
        case "$WRITER_FAULT" in
            fail) printf '{"partial":'; exit 1 ;;
            empty) exec "$REAL_JQ" "$1" empty ;;
            term) kill -TERM "$PPID"; exit 1 ;;
        esac
    fi
done
exec "$REAL_JQ" "$@"
WRAPPER
chmod +x "$TMP/bin/jq"
for fault in fail empty term; do
    writer_exit=0
    expected=2
    [ "$fault" != term ] || expected=143
    PATH="$TMP/bin:$PATH" REAL_JQ="$REAL_JQ" WRITER_FAULT="$fault" \
        env --default-signal=TERM -- "$WRITER" --project "$PROJECT" --only test --quiet \
        > "$TMP/writer-output" 2>&1 || writer_exit=$?
    if [ "$writer_exit" -ne "$expected" ] || ! cmp -s "$RESULT" "$TMP/previous" ||
            compgen -G "$PROJECT/docs/.guard/.results.json.*" > /dev/null; then
        printf 'Writer failed to preserve the previous result or clean up (%s, exit %s)\n' "$fault" "$writer_exit" >&2
        cat "$TMP/writer-output" >&2
        exit 1
    fi
done

# An open file descriptor must keep seeing the previous complete result.
exec 3< "$RESULT"

(umask 0027; "$WRITER" --project "$PROJECT" --only test --quiet) > "$TMP/writer-output" 2>&1 || {
    cat "$TMP/writer-output" >&2
    exit 1
}
jq -e --arg v "$GUARD_VERSION" '.guard_version == $v and (.checks | type == "array")
    and (has("scope") or has("lane_test_plan") | not)' "$RESULT" > /dev/null
cmp "$TMP/previous" - <&3
exec 3<&-
if [ "$(stat -c '%a' "$RESULT")" != '640' ]; then
    printf 'Result file mode must respect umask 0027\n' >&2
    exit 1
fi

mv "$RESULT" "$TMP/latest"
mkdir "$RESULT"
writer_exit=0
"$WRITER" --project "$PROJECT" --only test --quiet > "$TMP/writer-output" 2>&1 || writer_exit=$?
if [ "$writer_exit" -ne 2 ] || ! grep -q 'Kann Ergebnis-JSON nicht veröffentlichen' "$TMP/writer-output" ||
        [ -n "$(ls -A "$RESULT")" ] || compgen -G "$PROJECT/docs/.guard/.results.json.*" > /dev/null; then
    printf 'Writer did not report or clean up a failed rename (exit %s)\n' "$writer_exit" >&2
    cat "$TMP/writer-output" >&2
    exit 1
fi
