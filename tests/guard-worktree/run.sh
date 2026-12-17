#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GUARD="$ROOT/claude/skills/code-quality/bin/code-guard"
READER="$ROOT/claude/skills/code-quality/bin/guard-ergebnis"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

unset BASH_ENV ENV
unset -f docker curl sha256sum 2>/dev/null || true
unset MAKEFLAGS MFLAGS GUARD_WEB_URL
mkdir "$TMP/bin" "$TMP/home"
export HOME="$TMP/home" GIT_CONFIG_NOSYSTEM=1
export REAL_SHA256SUM="$(command -v sha256sum)"
export PATH="$TMP/bin:$PATH"
export DOCKER_CALLS="$TMP/docker-calls"
cat > "$TMP/bin/docker" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$DOCKER_CALLS"
case "$*" in
    'compose ps --services --filter status=running'|'compose down') exit 0 ;;
    'compose up -d') exit 19 ;;
    *) exit 99 ;;
esac
STUB
cat > "$TMP/bin/curl" <<'STUB'
#!/usr/bin/env bash
exit 99
STUB
cat > "$TMP/bin/sha256sum" <<'STUB'
#!/usr/bin/env bash
if [ -e docs/.guard/fail-fingerprint ]; then
    echo fixture-secret-error >&2
    exit 1
fi
exec "$REAL_SHA256SUM" "$@"
STUB
chmod +x "$TMP/bin/docker" "$TMP/bin/curl" "$TMP/bin/sha256sum"

cd "$TMP"
git init -q
export EDITED_FILE=$'tracked file\nwith newline'
cat > Makefile <<'MAKE'
test:
	@case "$$ACTION" in \
	    content) printf '%s\n' fixture-secret-after > "$$EDITED_FILE" ;; \
	    new) touch generated.txt ;; \
	    both) printf '%s\n' fixture-secret-after > "$$EDITED_FILE"; touch generated.txt ;; \
	    restore) git restore -- "$$EDITED_FILE" ;; \
	    symlink) ln -sfn missing-target-b tracked-link ;; \
	    fail-fingerprint) touch docs/.guard/fail-fingerprint ;; \
	    regenerate) printf '%s\n' generated > config/reference.php ;; \
	    regenerate-and-write) printf '%s\n' generated > config/reference.php; touch config/reference.php.extra ;; \
	    regenerate-and-edit) printf '%s\n' generated-again > config/reference.php; printf '%s\n' fixture-secret-after > "$$EDITED_FILE" ;; \
	    restore-reference) git restore -- config/reference.php ;; \
	    stage-reference) printf '%s\n' generated > config/reference.php; git add -- config/reference.php ;; \
	    reference-directory) rm config/reference.php; mkdir config/reference.php; touch config/reference.php/other ;; \
	    brackets) touch 'config/reference[1].php' config/reference1.php ;; \
	esac
MAKE
printf '%s\n' original > "$EDITED_FILE"
ln -s missing-target tracked-link
git add -- Makefile "$EDITED_FILE" tracked-link
git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm Initial

assert_verdict() {
    local action="$1" expected_exit="$2" verdict="$3" side_effect="$4" actual=0
    ACTION="$action" "$GUARD" --only test --quiet > output.log 2>&1 || actual=$?
    if [ "$actual" -ne "$expected_exit" ] || ! grep -Fxq "$verdict" output.log ||
        ! jq -e --arg verdict "$verdict" --argjson side_effect "$side_effect" \
            '.verdict == $verdict and .side_effect.detected == $side_effect' \
            docs/.guard/results.json > /dev/null; then
        printf 'Expected %s (exit %s), got exit %s for %s\n' "$verdict" "$expected_exit" "$actual" "$action" >&2
        cat output.log >&2
        return 1
    fi
}

# Changing bytes again leaves the original porcelain status intact.
printf '%s\n' fixture-secret-before > "$EDITED_FILE"
before="$(git status --porcelain --untracked-files=no)"
assert_verdict content 5 WORKTREE_CHANGED_DURING_RUN false
[[ "$(git status --porcelain --untracked-files=no)" == "$before" ]]
reader_exit=0
"$READER" > reader.log || reader_exit=$?
[[ "$reader_exit" == 5 ]]
grep -q '^WORKTREE_CHANGED_DURING_RUN' reader.log
if grep -rqE 'fixture-secret|Traceback' output.log reader.log docs/.guard; then
    echo 'Worktree measurement exposed fixture content or a traceback' >&2
    exit 1
fi

assert_verdict unchanged 0 PASS false
ln -sfn missing-target-a tracked-link
assert_verdict symlink 5 WORKTREE_CHANGED_DURING_RUN false
assert_verdict new 3 UNSAFE true
jq -e '.side_effect.files | any(contains("generated.txt"))' docs/.guard/results.json >/dev/null
rm generated.txt
printf '%s\n' fixture-secret-before > "$EDITED_FILE"
assert_verdict both 3 UNSAFE true
rm generated.txt
assert_verdict restore 3 UNSAFE true
jq -e '.side_effect.files | any(startswith("verschwunden:"))' docs/.guard/results.json >/dev/null
[[ "$(cat "$EDITED_FILE")" == original ]]

cp docs/.guard/results.json previous.json
fingerprint_exit=0
ACTION=fail-fingerprint "$GUARD" --only test --quiet > output.log 2>&1 || fingerprint_exit=$?
[[ "$fingerprint_exit" == 2 ]]
grep -q 'Kann Worktree-Inhalt nach den Checks nicht erfassen' output.log
if grep -q 'fixture-secret-error' output.log; then
    echo 'Worktree measurement exposed a raw error' >&2
    exit 1
fi
cmp docs/.guard/results.json previous.json
rm docs/.guard/fail-fingerprint

touch compose.yaml
boot_exit=0
"$GUARD" --boot --only test --quiet > output.log 2>&1 || boot_exit=$?
[[ "$boot_exit" == 4 ]]
grep -q "ist fehlgeschlagen (Exit 19)" output.log
cmp docs/.guard/results.json previous.json
diff -u - "$DOCKER_CALLS" <<'EXPECTED'
compose ps --services --filter status=running
compose up -d
compose down
EXPECTED

mkdir -p .ai config
printf '%s\n' original > config/reference.php
git add -- config/reference.php
git -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm Reference

# The same regeneration is unsafe by default and passes with the profile.
assert_verdict regenerate 3 UNSAFE true
jq -e '.side_effect.files | any(contains("config/reference.php"))' docs/.guard/results.json >/dev/null
git restore -- config/reference.php
cat > .ai/guard-profile.yml <<'YAML'
generierte_dateien:
  - pfad: config/reference.php
    grund: Regeneration beim Aufwärmen des Symfony-Caches.
  - pfad: 'config/reference[1].php'
    grund: Generierte Testdatei.
YAML
assert_verdict regenerate 0 PASS false
git diff -- config/reference.php > reference.diff
grep -Fxq -- '-original' reference.diff
grep -Fxq -- '+generated' reference.diff
git diff --cached --quiet -- config/reference.php
assert_verdict restore-reference 0 PASS false

# A neighboring file still yields UNSAFE and an already dirty file still
# yields WORKTREE_CHANGED_DURING_RUN, even during regeneration.
assert_verdict regenerate-and-write 3 UNSAFE true
jq -e '.side_effect.files | length == 1 and any(endswith("config/reference.php.extra"))' docs/.guard/results.json >/dev/null
rm config/reference.php.extra
printf '%s\n' fixture-secret-before > "$EDITED_FILE"
assert_verdict regenerate-and-edit 5 WORKTREE_CHANGED_DURING_RUN false
git restore -- "$EDITED_FILE"
assert_verdict stage-reference 3 UNSAFE true
git restore --staged --worktree -- config/reference.php
assert_verdict reference-directory 3 UNSAFE true
jq -e '.side_effect.files | any(endswith("config/reference.php/other"))' docs/.guard/results.json >/dev/null
rm config/reference.php/other
rmdir config/reference.php
git restore -- config/reference.php
assert_verdict brackets 3 UNSAFE true
jq -e '.side_effect.files | length == 1 and any(endswith("config/reference1.php"))' docs/.guard/results.json >/dev/null
