#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd)"
guard="$root/claude/skills/code-quality/bin/code-guard"
work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
export TMPDIR="$work/tmp"
mkdir -p "$TMPDIR" "$work/project/.ai" "$work/project/templates"
cd "$work/project"

git init -q -b develop
git config user.name "Guard Fixture"
git config user.email "fixture@example.invalid"
git config core.hooksPath /dev/null
git config commit.gpgsign false
cat > Makefile <<'MAKE'
.PHONY: lint
lint:
	@cat diagnostics
	@! grep -q '^BEFUND' diagnostics
MAKE
printf 'Die erste Stelle\nSchweregrad\nWird korrigiert\n' > sample.txt
cat > diagnostics <<'DIAGNOSTICS'
BEFUND   [lint/style] sample.txt:1: Gleiche Stelle
Hinweis  [lint/style] sample.txt:2: Schweregrad
BEFUND   [lint/style] sample.txt:3: Wird korrigiert
DIAGNOSTICS
cat > .ai/guard-profile.yml <<'YAML'
version: 1
anrede: formell
YAML
printf '<button>Du kannst fortfahren</button>\n' > templates/example.html.twig
git add .
git commit -qm 'Ausgangsstand anlegen'
base="$(git rev-parse HEAD)"
git switch -qc feature
sed -i '1i\ ' sample.txt
printf 'Weitere Stelle\n' >> sample.txt
cat > diagnostics <<'DIAGNOSTICS'
BEFUND   [lint/style] ./sample.txt:2: Gleiche Stelle
BEFUND   [lint/style] sample.txt:3: Schweregrad
BEFUND   [lint/style] sample.txt:5: Gleiche Stelle
DIAGNOSTICS
cat >> .ai/guard-profile.yml <<'YAML'
ausnahmen:
  - regel: house-rules/R11
    pfad: templates/example.html.twig
    grund: Übernommener Beispieltext
YAML
git add .
git commit -qm 'Vergleichsstand anlegen'

run_guard() {
    local expected="$1" code=0
    shift
    "$guard" --quiet --only lint,house-rules "$@" > "$work/stdout" 2> "$work/stderr" || code=$?
    if [ "$code" -ne "$expected" ]; then
        cat "$work/stdout" "$work/stderr" >&2
        echo "Guard-Exit $code, erwartet $expected" >&2
        return 1
    fi
    test -z "$(ls -A "$TMPDIR")"
    test ! -e docs/.guard/running
    if grep -E 'Traceback|Übernommener Beispieltext' "$work/stdout" "$work/stderr" >&2; then
        echo 'Die Ausgabe enthält einen Traceback oder den Text einer Ausnahme.' >&2
        return 1
    fi
}
result=docs/.guard/results.json
before="$(git status --porcelain=v1 -uall)"
head="$(git rev-parse HEAD)"
run_guard 1
jq -e '.verdict == "FAIL" and (has("baseline") | not)' "$result" > /dev/null
test "$(cat "$work/stdout")" = FAIL

run_guard 1 --baseline develop --base "$base"
jq -e --arg base "$base" '
    .verdict == "FAIL" and .git.base_ref == $base
    and .baseline.ref == "develop" and .baseline.commit == $base
    and .baseline.status == "COMPARED" and .baseline.matched_checks == 2
    and .baseline.counts == {new:1, worsened:1, existing:1, resolved:1, uncompared:0, baseline_only:0}
    and all(.baseline.findings[]; .check == "lint" and .rule == "lint/style"
        and .file == "sample.txt" and (.fingerprint | test("^[a-f0-9]{64}$")))
    and ([.baseline.findings[] | select(.change == "existing") | [.baseline_line, .line]] == [[1,2]])
    and ([.baseline.findings[] | select(.change == "worsened") | [.baseline_severity, .severity]] == [["Hinweis","FAIL"]])
' "$result" > /dev/null
grep -q '1 schon in der Basis' "$work/stdout"

run_guard 2 --baseline missing-branch
jq -e '.verdict == "FAIL" and .baseline.status == "MISSING" and .baseline.commit == null
    and .baseline.counts.uncompared == 3 and .baseline.counts.new == 0' "$result" > /dev/null

# Ein sauberer aktueller Stand darf bei einer nicht messbaren Basis nicht
# als erfolgreicher Vergleich enden. Der Basis-Check hinterlässt absichtlich
# eine Änderung in seinem Checkout.
git switch -qc broken-base develop
printf '\t@echo changed >> sample.txt\n' > recipe
printf 'lint:\n' > Makefile
cat recipe >> Makefile
git add Makefile
git commit -qm 'Fehlerhaften Basislauf vorbereiten'
broken="$(git rev-parse HEAD)"
git switch -q feature
rm recipe
: > diagnostics
run_guard 2 --baseline "$broken"
jq -e --arg broken "$broken" '.verdict == "PASS" and .baseline.status == "MISSING"
    and .baseline.commit == $broken and (.baseline.reason | contains("Exit 3"))' "$result" > /dev/null
git restore diagnostics

git switch -qc slow-base develop
printf 'lint:\n\t@sleep 10\n' > Makefile
git add Makefile
git commit -qm 'Zeitlimit im Basislauf prüfen'
git switch -q feature
run_guard 2 --timeout 1 --baseline slow-base
jq -e '.baseline.status == "MISSING"
    and .baseline.missing_checks == [{check:"lint", current:"FAIL", baseline:"TIMEOUT"}]
    and .baseline.counts.uncompared == 3 and .baseline.counts.new == 0' "$result" > /dev/null

test "$(git status --porcelain=v1 -uall)" = "$before"
test "$(git rev-parse HEAD)" = "$head"

# Ein Lane-Bericht kann weder den aktuellen Stand noch die Basis belegen.
baseline_tool="$root/claude/skills/code-quality/bin/lib/guard_baseline.py"
fixture="$work/baseline"
mkdir -p "$fixture/docs/.guard/lane"
jq '.scope = "lane-staged"' "$result" > "$fixture/docs/.guard/lane/results.json"
cp "$fixture/docs/.guard/lane/results.json" "$fixture/docs/.guard/results.json"
compare_reports() {
    python3 -I "$baseline_tool" "$1" docs/.guard/logs "$fixture" develop "$base" "" "$work/comparison.json"
}
current_exit=0
compare_reports "$fixture/docs/.guard/results.json" > "$work/stdout" 2> "$work/stderr" || current_exit=$?
test "$current_exit" -eq 1
grep -Fq 'Basisvergleich konnte die Guard-Ergebnisse nicht verarbeiten.' "$work/stderr"
test ! -e "$work/comparison.json"
for location in standard lane; do
    test "$(compare_reports "$result")" = MISSING
    jq -e '.baseline.status == "MISSING" and .baseline.matched_checks == 0' "$work/comparison.json" > /dev/null
    if [ "$location" = standard ]; then
        jq 'del(.scope) | .checks = [{id:"lint",status:"PASS",log:""}]' \
            "$fixture/docs/.guard/results.json" > "$fixture/docs/.guard/lane/results.json"
        rm "$fixture/docs/.guard/results.json"
    fi
done

# Commit-Hashes ändern sich beim Rebase, der Fingerabdruck des Befunds bleibt.
git switch -qc rebase-base develop
printf 'Unabhängige Änderung\n' > rebase-base.txt
git add rebase-base.txt
git commit -qm 'Neue Basis vorbereiten'
git switch -qc rebase-fixture feature
git rebase -q rebase-base
rebased="$(git rev-parse HEAD)"
test "$head" != "$rebased"

python3 -I - "$baseline_tool" "$head" "$rebased" <<'PY'
import runpy
import sys
from pathlib import Path

identify = runpy.run_path(sys.argv[1])["identify"]
message = "phpstan.neon: PHPStan-Level von 8 auf 6 gesenkt"
fingerprints = {
    next(identify("gate-integrity", "gate-integrity/G1", message + suffix, Path.cwd(), "Hinweis"))["fingerprint"]
    for suffix in (
        "",
        " (Guard-Ausnahme im Commit begründet)",
        *(f" (Guard-Ausnahme in Commit {commit[:12]} begründet)" for commit in sys.argv[2:]),
    )
}
assert len(fingerprints) == 1, "Commit-Hash verändert den Fingerabdruck"
PY
