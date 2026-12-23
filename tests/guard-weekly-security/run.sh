#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.org
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.org
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

git init -q --bare -b main "$WORK/origin.git"
git clone -q "$WORK/origin.git" "$WORK/project" 2>/dev/null
cd "$WORK/project"
echo code > app.py
echo 'docs/.guard/' > .gitignore
git add . && git commit -qm init && git push -q origin main

cat > "$WORK/guard" <<'STUB'
#!/usr/bin/env bash
project=""
audit=0
for ((i=1;i<=$#;i++)); do
    arg="${!i}"
    [ "$arg" != "--project" ] || { j=$((i+1)); project="${!j}"; }
    [ "$arg" != "--security-audit" ] || audit=1
    [ "$arg" != "--deep" ] || exit 99
done
printf '%s\n' "$*" >> "$GUARD_CALLS"
if [ "$audit" -eq 1 ]; then
    mkdir -p "$project/docs/security"
    echo 'findings.jsonl' > "$project/docs/security/.gitignore"
    if [ "${STUB_OPEN:-}" = yes ]; then
        echo '{"fingerabdruck":"sha256:0000000000000000000000000000000000000000000000000000000000000001","status":"offen","severity":"MEDIUM","datei":"app.py","zeile":1,"beschreibung":"Prüfung","angreifer":"Nutzer","grenze":"Rolle","wirkung":"Datenzugriff"}' > "$project/docs/security/findings.jsonl"
    elif [ "${STUB_CONDITIONAL:-}" = yes ]; then
        echo '{"fingerabdruck":"sha256:0000000000000000000000000000000000000000000000000000000000000001","status":"bedingt","datei":"app.py","zeile":1,"beschreibung":"Prüfung","offene_voraussetzung":"Betreiber prüft die Konfiguration"}' > "$project/docs/security/findings.jsonl"
    else
        echo '{"fingerabdruck":"sha256:0000000000000000000000000000000000000000000000000000000000000001","status":"verworfen","datei":"app.py","zeile":1,"beschreibung":"geprüft"}' > "$project/docs/security/findings.jsonl"
    fi
    echo '# Sicherheitsbericht' > "$project/docs/security/audit-report.md"
else
    mkdir -p "$project/docs/.guard"
    echo '{"verdict":"GREEN","checks":[]}' > "$project/docs/.guard/results.json"
fi
STUB
chmod +x "$WORK/guard"
export GUARD_WEEKLY_CODE_GUARD="$WORK/guard"
export GUARD_CALLS="$WORK/guard-calls"
mkdir -p "$WORK/bin"
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/opencode"
chmod +x "$WORK/bin/opencode"
export PATH="$WORK/bin:$PATH"

set +e
"$ROOT/claude/skills/code-quality/bin/guard-weekly" --project "$PWD" --security-audit --security-profile deep --agent opencode > "$WORK/invalid.out" 2>&1
rc=$?
set -e
[ "$rc" -eq 2 ]
grep -q 'claude oder --agent codex' "$WORK/invalid.out"

"$ROOT/claude/skills/code-quality/bin/guard-weekly" --project "$PWD" --security-audit --agent opencode --no-push > "$WORK/out" 2>&1
report="$(git show develop:docs/security/audit-report.md)"
grep -q '^guard_status: open$' <<< "$report"
! git cat-file -e develop:docs/quality-report.md 2>/dev/null
if [ -n "$(git status --porcelain)" ]; then
    git status --porcelain -uall >&2
    cat "$WORK/out" >&2
    exit 1
fi

set +e
"$ROOT/claude/skills/code-quality/bin/guard-weekly" --project "$PWD" --security-audit --agent opencode --no-push > "$WORK/out" 2>&1
rc=$?
set -e
[ "$rc" -eq 11 ]
grep -q 'Kalendermonat' "$WORK/out"

"$ROOT/claude/skills/code-quality/bin/guard-weekly" --project "$PWD" --agent none --no-push > "$WORK/out" 2>&1
report="$(git show develop:docs/quality-report.md)"
grep -q '^guard_status: open$' <<< "$report"
report="$(git show develop:docs/security/audit-report.md)"
grep -q '^guard_status: open$' <<< "$report"

cat > "$WORK/bin/curl" <<'STUB'
#!/usr/bin/env bash
method=GET output='' body='' url=''
while [ "$#" -gt 0 ]; do
    case "$1" in
        -X) method="$2"; shift 2 ;;
        -o) output="$2"; shift 2 ;;
        --data-binary) body="$2"; shift 2 ;;
        http*) url="$1"; shift ;;
        *) shift ;;
    esac
done
if [ "$method" = GET ]; then
    if [ -n "${VIKUNJA_TASK_TITLE:-}" ] && [[ "$url" != *'page=2'* ]]; then
        jq -nc --arg title "$VIKUNJA_TASK_TITLE" '[{id:100,title:$title,done:false}]' > "$output"
    else printf '[]' > "$output"; fi
else
    printf '%s\n' "$body" >> "$VIKUNJA_LOG"
    printf '{"id":1}' > "$output"
fi
printf 200
STUB
chmod +x "$WORK/bin/curl"
git clone -q "$WORK/origin.git" "$WORK/conditional" 2>/dev/null
STUB_CONDITIONAL=yes VIKUNJA_LOG="$WORK/vikunja.log" VIKUNJA_BASE_URL="http://example.invalid" VIKUNJA_API_TOKEN=testtoken \
    "$ROOT/claude/skills/code-quality/bin/guard-weekly" --project "$WORK/conditional" --security-audit --agent opencode --vikunja-project 81 --no-push > "$WORK/conditional.out" 2>&1
grep -q 'Prüfen: Sicherheitsfund' "$WORK/vikunja.log"
# Als `if`, denn ein verneinter Befehl bricht unter `set -e` nie ab.
if grep -q 'Schwere:' "$WORK/vikunja.log"; then
    echo 'FEHLER: Ein bedingter Fund darf keine Schwere tragen.' >&2
    exit 1
fi
VIKUNJA_TASK_TITLE="[Guard] conditional: Prüfen: Sicherheitsfund (sha256:0000000000000000000000000000000000000000000000000000000000000001)" \
STUB_OPEN=yes VIKUNJA_LOG="$WORK/vikunja.log" VIKUNJA_BASE_URL="http://example.invalid" VIKUNJA_API_TOKEN=testtoken \
    "$ROOT/claude/skills/code-quality/bin/guard-weekly" --project "$WORK/conditional" --security-audit --agent opencode --vikunja-project 81 --no-push --force > "$WORK/transition.out" 2>&1
grep -q 'Von bedingt zu offen' "$WORK/vikunja.log"

git clone -q "$WORK/origin.git" "$WORK/deep" 2>/dev/null
mkdir -p "$WORK/bin"
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/claude"
chmod +x "$WORK/bin/claude"
"$ROOT/claude/skills/code-quality/bin/guard-weekly" --project "$WORK/deep" --security-audit --security-profile deep --agent claude --no-push > "$WORK/deep.out" 2>&1
grep -q -- '--profile deep' "$GUARD_CALLS"

# ------------------------------------------------------------- Gesamtlimits ---
# Ein vorgeschaltetes `timeout` hält das Limit jedes Laufs fest und startet dann
# das echte Programm.
WEEKLY="$ROOT/claude/skills/code-quality/bin/guard-weekly"
unset GUARD_WEEKLY_SECURITY_LOCAL_TIMEOUT
export TIMEOUT_LOG="$WORK/timeouts" REAL_TIMEOUT
REAL_TIMEOUT="$(command -v timeout)"
cat > "$WORK/bin/timeout" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$TIMEOUT_LOG"
exec "$REAL_TIMEOUT" "$@"
STUB
chmod +x "$WORK/bin/timeout"
git clone -q "$WORK/origin.git" "$WORK/limits" 2>/dev/null

expect_limits() {
    local expected="$1" actual
    shift
    : > "$TIMEOUT_LOG"
    "$WEEKLY" --project "$WORK/limits" --no-push --force "$@" > "$WORK/limits.out" 2>&1 \
        || { cat "$WORK/limits.out" >&2; echo "FEHLER: Lauf mit $* gescheitert" >&2; exit 1; }
    actual="$(tr '\n' ' ' < "$TIMEOUT_LOG")"
    if [ "$actual" != "$expected " ]; then
        echo "FEHLER: Limit mit $*: erwartet $expected, erhalten $actual" >&2
        exit 1
    fi
}

expect_limits 43200 --security-audit
GUARD_WEEKLY_SECURITY_LOCAL_TIMEOUT='' expect_limits 43200 --security-audit
GUARD_WEEKLY_SECURITY_LOCAL_TIMEOUT=0 expect_limits 0 --security-audit
export GUARD_WEEKLY_SECURITY_LOCAL_TIMEOUT=50000
expect_limits 50000 --security-audit
expect_limits 77 --security-audit --guard-timeout 77
# Alle übrigen Limits bleiben, auch wenn die Variable gesetzt ist.
expect_limits 1800 --security-audit --agent claude
expect_limits 5400 --security-audit --agent claude --security-profile standard
expect_limits 10800 --security-audit --agent claude --security-profile deep
expect_limits 14400 --security-audit --agent claude --security-engine cf
expect_limits 1800 --agent none
expect_limits 0 --agent none --full
expect_limits '1800 1800' --agent opencode

rc=0
GUARD_WEEKLY_SECURITY_LOCAL_TIMEOUT=6h "$WEEKLY" --project "$WORK/limits" --security-audit --force --no-push > "$WORK/limits.out" 2>&1 || rc=$?
[ "$rc" -eq 2 ]
grep -q 'GUARD_WEEKLY_SECURITY_LOCAL_TIMEOUT erwartet ganze Sekunden: 6h' "$WORK/limits.out"
unset GUARD_WEEKLY_SECURITY_LOCAL_TIMEOUT

# ------------------------------------------------------------ Limit läuft ab ---
# Das echte Audit-Script ruft einen Schein-Agenten auf. Er schließt die Stufen
# vor AGENT_HANG ab und hängt dann, ignoriert TERM und hinterlässt ein Kind in
# derselben Gruppe sowie eines in einer eigenen Sitzung.
cat > "$WORK/agent" <<'STUB'
#!/usr/bin/env bash
stage="$2" output="$4"
if [ "$stage" = "$AGENT_HANG" ]; then
    trap '' TERM
    echo "$$" >> "$AGENT_PIDS"
    sleep 300 &
    echo "$!" >> "$AGENT_PIDS"
    setsid bash -c 'trap "" TERM; echo "$$" >> "$AGENT_PIDS"; sleep 300; :' &
    while :; do sleep 1; done
fi
echo '# Ergebnis' > "$output"
STUB
chmod +x "$WORK/agent"
trap 'cat "$WORK"/pids-* 2>/dev/null | xargs -r kill -KILL 2>/dev/null || true; rm -rf "$WORK"' EXIT

expect_expired() {
    local hang="$1" stage="$2" project="$WORK/expired-$1" out="$WORK/expired-$1.out" rc=0 pid
    export AGENT_PIDS="$WORK/pids-$hang"
    git clone -q "$WORK/origin.git" "$project" 2>/dev/null
    : > "$AGENT_PIDS"
    AGENT_HANG="$hang" GUARD_SECURITY_AGENT_STUB="$WORK/agent" \
        GUARD_WEEKLY_CODE_GUARD="$ROOT/claude/skills/code-quality/bin/code-guard" \
        GUARD_WEEKLY_SECURITY_LOCAL_TIMEOUT=8 \
        "$WEEKLY" --project "$project" --security-audit --agent opencode --no-push > "$out" 2>&1 || rc=$?
    if [ "$rc" -ne 13 ] || ! grep -qF "lief in den Timeout (8s); zuletzt abgeschlossene Stufe: $stage." "$out"; then
        cat "$out" >&2
        echo "FEHLER: Ablauf in Stufe $hang: Exit $rc, erwartet 13 mit Limit und Stufe $stage" >&2
        exit 1
    fi
    if [ "$(wc -l < "$AGENT_PIDS")" -ne 3 ]; then
        echo 'FEHLER: Der Schein-Agent hat nicht alle drei Prozesse gestartet.' >&2
        exit 1
    fi
    while read -r pid; do
        # Ein Zombie wartet nur noch auf das Abholen durch init und läuft nicht mehr.
        if [ -r "/proc/$pid/stat" ] && ! grep -q '^State:[[:space:]]*Z' "/proc/$pid/status" 2>/dev/null; then
            echo "FEHLER: Agentenprozess $pid läuft nach dem Limit weiter." >&2
            exit 1
        fi
    done < "$AGENT_PIDS"
    # Alle beendet: Die Nummern können neu vergeben werden, also nicht mehr anfassen.
    rm "$AGENT_PIDS"
}

# Beide Fälle sind unabhängig und warten nur auf das Limit, also gleichzeitig.
expect_expired plan bedrohungsmodell &
first=$!
expect_expired historie keine &
second=$!
failed=0
wait "$first" || failed=1
wait "$second" || failed=1
[ "$failed" -eq 0 ]
echo 'OK: monatlicher Sicherheitszustand und Wochenreport getrennt, Gesamtlimits und Abbruch geprüft'
