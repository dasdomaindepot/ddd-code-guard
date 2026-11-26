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

assert_result() {
    local expected="$1" pattern="$2" actual=0
    "$READER" "$PROJECT" > "$TMP/output" 2>&1 || actual=$?
    if [ "$actual" -ne "$expected" ] || ! grep -q "$pattern" "$TMP/output"; then
        printf 'Expected exit %s and %s, got exit %s:\n' "$expected" "$pattern" "$actual" >&2
        cat "$TMP/output" >&2
        exit 1
    fi
}

assert_result 2 'FEHLT'
: > "$PROJECT/docs/.guard/results.json"
assert_result 2 'Guard selbst fahren'
printf '{broken\n' > "$PROJECT/docs/.guard/results.json"
assert_result 2 'Guard selbst fahren'
printf '{"generated_at":"2099-01-01T00:00:00+00:00","verdict":"PASS","checks":[]}' > "$PROJECT/docs/.guard/results.json"
assert_result 0 'OK: PASS'
printf '{"generated_at":"2099-01-01T00:00:00+00:00","verdict":"FAIL","checks":[]}' > "$PROJECT/docs/.guard/results.json"
assert_result 1 'ROT: FAIL'
printf '{"generated_at":"2099-01-01T00:00:00+00:00","verdict":"PASS_WITH_GAPS","checks":[]}' > "$PROJECT/docs/.guard/results.json"
assert_result 0 'OK: PASS_WITH_GAPS'
printf '{"generated_at":"2099-01-01T00:00:00+00:00","verdict":"PASS","checks":[],"side_effect":{"detected":true}}' > "$PROJECT/docs/.guard/results.json"
assert_result 3 'UNSAFE SIDE EFFECT'

# A failed JSON writer must preserve the last complete result.
printf 'test:\n\t@true\n' > "$PROJECT/Makefile"
printf 'previous result\n' > "$PROJECT/docs/.guard/results.json"
REAL_JQ="$(command -v jq)"
mkdir -p "$TMP/bin"
cat > "$TMP/bin/jq" <<'WRAPPER'
#!/usr/bin/env bash
for arg in "$@"; do
    if [ "$arg" = 'schema' ]; then
        exit 1
    fi
done
exec "$REAL_JQ" "$@"
WRAPPER
chmod +x "$TMP/bin/jq"
writer_exit=0
PATH="$TMP/bin:$PATH" REAL_JQ="$REAL_JQ" "$WRITER" --project "$PROJECT" --only test --quiet > "$TMP/writer-output" 2>&1 || writer_exit=$?
if [ "$writer_exit" -eq 0 ] || [ "$(cat "$PROJECT/docs/.guard/results.json")" != 'previous result' ]; then
    printf 'Writer failed to preserve the previous result (exit %s)\n' "$writer_exit" >&2
    cat "$TMP/writer-output" >&2
    exit 1
fi

(umask 0027; "$WRITER" --project "$PROJECT" --only test --quiet) > "$TMP/writer-output" 2>&1 || {
    cat "$TMP/writer-output" >&2
    exit 1
}
jq -e --arg v "$GUARD_VERSION" '.guard_version == $v and (.checks | type == "array")' \
    "$PROJECT/docs/.guard/results.json" > /dev/null
if [ "$(stat -c '%a' "$PROJECT/docs/.guard/results.json")" != '640' ]; then
    printf 'Result file mode must respect umask 0027\n' >&2
    exit 1
fi
