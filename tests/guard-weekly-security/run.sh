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
    if [[ "$*" =~ --profile\ (standard|deep) ]]; then
        echo 'coverage-ledger.json' >> "$project/docs/security/.gitignore"
        echo '[]' > "$project/docs/security/coverage-ledger.json"
    fi
    if [ "${STUB_ABORT:-}" = yes ]; then
        echo 'coverage-ledger.json' >> "$project/docs/security/.gitignore"
        exit 2
    fi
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
# Als `if`, denn ein verneinter Befehl bricht unter `set -e` nie ab.
if git cat-file -e develop:docs/quality-report.md 2>/dev/null; then
    echo 'FEHLER: Der Sicherheits-Turnus darf keinen Wochenreport committen.' >&2
    exit 1
fi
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
# das echte Programm. Mit EXPIRE_WHEN_HANGING läuft das Limit nicht nach der Uhr
# ab, sondern sobald alle Prozesse des Schein-Agenten laufen: So hängt der Test
# nicht davon ab, wie schnell der Rechner die Stufen davor schafft.
WEEKLY="$ROOT/claude/skills/code-quality/bin/guard-weekly"
unset GUARD_WEEKLY_SECURITY_LOCAL_TIMEOUT
export TIMEOUT_LOG="$WORK/timeouts" REAL_TIMEOUT
REAL_TIMEOUT="$(command -v timeout)"
cat > "$WORK/bin/timeout" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$1" >> "$TIMEOUT_LOG"
[ "${EXPIRE_WHEN_HANGING:-}" = yes ] || exec "$REAL_TIMEOUT" "$@"
shift
# Das echte Programm reicht TERM wie beim Ablauf an seine Prozessgruppe weiter.
# Seine eigene Grenze greift nur, falls der Schein-Agent nie ins Hängen kommt.
"$REAL_TIMEOUT" 900 "$@" &
limited=$!
while [ "$(wc -l < "$AGENT_PIDS")" -lt 4 ]; do
    if ! kill -0 "$limited" 2>/dev/null; then
        wait "$limited"
        exit
    fi
    sleep 0.1
done
kill -TERM "$limited"
wait "$limited"
exit 124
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

# ------------------------------------------------------- Abgebrochenes Audit ---
# Das echte Audit-Script ruft einen Schein-Agenten auf. Er schließt die Stufen
# vor AGENT_HANG ab und hängt dann, ignoriert TERM und hinterlässt ein Kind in
# derselben Gruppe sowie eines in einer eigenen Sitzung. Notiert werden die
# Nummern des Audits, des Agenten und der beiden Kinder.
cat > "$WORK/agent" <<'STUB'
#!/usr/bin/env bash
stage="$2" output="$4"
if [ "$stage" = "$AGENT_HANG" ]; then
    trap '' TERM
    printf '%s\n%s\n' "$PPID" "$$" >> "$AGENT_PIDS"
    sleep 300 &
    echo "$!" >> "$AGENT_PIDS"
    setsid bash -c 'trap "" TERM; echo "$$" >> "$AGENT_PIDS"; sleep 300; :' &
    while :; do sleep 1; done
fi
echo '# Ergebnis' > "$output"
STUB
chmod +x "$WORK/agent"
trap 'cat "$WORK"/pids-* 2>/dev/null | xargs -r kill -KILL 2>/dev/null || true; rm -rf "$WORK"' EXIT

# Erwartet, dass keiner der notierten Prozesse mehr läuft.
expect_processes_ended() {
    local pid
    if [ "$(wc -l < "$AGENT_PIDS")" -ne 4 ]; then
        echo 'FEHLER: Es sind nicht genau vier Prozesse des Audits notiert.' >&2
        exit 1
    fi
    while read -r pid; do
        # Ein Zombie wartet nur noch auf das Abholen durch init und läuft nicht mehr.
        if [ -r "/proc/$pid/stat" ] && ! grep -q '^State:[[:space:]]*Z' "/proc/$pid/status" 2>/dev/null; then
            echo "FEHLER: Prozess $pid des Audits läuft nach dem Abbruch weiter." >&2
            exit 1
        fi
    done < "$AGENT_PIDS"
    # Alle beendet: Die Nummern können neu vergeben werden, also nicht mehr anfassen.
    rm "$AGENT_PIDS"
}

expect_exit() {
    local expected="$1" what="$2" out="$3" rc=0
    shift 3
    "$@" > "$out" 2>&1 || rc=$?
    if [ "$rc" -ne "$expected" ]; then
        cat "$out" >&2
        echo "FEHLER: $what: Exit $rc, erwartet $expected" >&2
        exit 1
    fi
}

# Nach einem abgebrochenen Audit: fremde Dateien sperren weiterhin und bleiben
# liegen, ohne sie läuft der nächste Turnus normal durch.
expect_next_run() {
    local project="$1" foreign="$1/docs/security/eigene-notiz.md"
    local run=("$WEEKLY" --project "$1" --security-audit --agent opencode --no-push --force)
    mkdir -p "$project/docs/security"
    echo eigen > "$foreign"
    expect_exit 10 'Lauf mit fremder Datei' "$project.foreign" "${run[@]}"
    [ "$(cat "$foreign")" = eigen ]
    rm "$foreign"
    expect_exit 0 'Nächster Lauf nach abgebrochenem Audit' "$project.next" "${run[@]}"
}

# Das Audit endet mit Exit 2, nachdem es alle seine Dateien geschrieben hat.
expect_aborted() {
    local project="$WORK/aborted" before="$WORK/aborted-before"
    local run=("$WEEKLY" --project "$project" --security-audit --agent opencode --no-push --force)
    git clone -q "$WORK/origin.git" "$project" 2>/dev/null
    STUB_ABORT=yes expect_exit 13 'Abgebrochenes erstes Audit' "$project.first" "${run[@]}"
    if [ -n "$(ls -A "$project/docs/security" 2>/dev/null)" ]; then
        ls -A "$project/docs/security" >&2
        echo 'FEHLER: Das abgebrochene Audit hat Dateien hinterlassen.' >&2
        exit 1
    fi
    expect_next_run "$project"

    # Jetzt gibt es alle Dateien schon; das Audit überschreibt und ergänzt sie.
    git -C "$project" checkout -q develop
    echo '[]' > "$project/docs/security/coverage-ledger.json"
    echo '/docs/security/coverage-ledger.json' >> "$project/.git/info/exclude"
    cp -pr "$project/docs/security" "$before"
    STUB_OPEN=yes STUB_ABORT=yes expect_exit 13 'Abgebrochenes weiteres Audit' "$project.second" "${run[@]}"
    if ! diff -r "$before" "$project/docs/security" >&2; then
        echo 'FEHLER: Das abgebrochene Audit hat vorhandene Dateien verändert.' >&2
        exit 1
    fi
    expect_next_run "$project"

    # Eine eigene ungetrackte .gitignore an derselben Stelle ist ebenfalls fremd.
    git clone -q "$WORK/origin.git" "$project-own" 2>/dev/null
    mkdir -p "$project-own/docs/security"
    echo eigen > "$project-own/docs/security/.gitignore"
    expect_exit 10 'Lauf mit eigener .gitignore' "$project-own.out" \
        "$WEEKLY" --project "$project-own" --security-audit --agent opencode --no-push
    [ "$(cat "$project-own/docs/security/.gitignore")" = eigen ]
}

# Ein Limit nach der Uhr: Das Audit hängt sofort, also läuft es immer ab.
expect_real_limit() {
    local project="$WORK/real-limit"
    git clone -q "$WORK/origin.git" "$project" 2>/dev/null
    printf '#!/bin/sh\nexec sleep 300\n' > "$WORK/hanging-guard"
    chmod +x "$WORK/hanging-guard"
    GUARD_WEEKLY_CODE_GUARD="$WORK/hanging-guard" expect_exit 13 'Limit nach der Uhr' "$project.out" \
        "$WEEKLY" --project "$project" --security-audit --agent opencode --no-push --guard-timeout 1
    grep -qF 'lief in den Timeout (1s); zuletzt abgeschlossene Stufe: keine.' "$project.out"
}

# Ein Signal von außen beendet den Turnus samt Audit und räumt trotzdem auf.
expect_interrupted() {
    local signal="$1" expected="$2" project="$WORK/interrupted-$1" out="$WORK/interrupted-$1.out"
    local weekly rc=0 round
    export AGENT_PIDS="$WORK/pids-$signal"
    git clone -q "$WORK/origin.git" "$project" 2>/dev/null
    # Eine geduldete Datei, die es nur auf dem Ausgangsbranch gibt.
    echo WERT=vorlage > "$project/.env"
    git -C "$project" add .env
    git -C "$project" commit -qm 'Vorlage anlegen'
    echo WERT=lokal > "$project/.env"
    : > "$AGENT_PIDS"
    # Hintergrundprozesse einer Shell ignorieren INT, ein Aufruf im Terminal nicht.
    AGENT_HANG=historie GUARD_SECURITY_AGENT_STUB="$WORK/agent" \
        GUARD_WEEKLY_CODE_GUARD="$ROOT/claude/skills/code-quality/bin/code-guard" \
        python3 -c 'import os, signal, sys
signal.signal(signal.SIGINT, signal.SIG_DFL)
os.execv(sys.argv[1], sys.argv[1:])' \
        "$WEEKLY" --project "$project" --security-audit --agent opencode --no-push > "$out" 2>&1 &
    weekly=$!
    echo "$weekly" > "$WORK/pids-weekly-$signal"
    while [ "$(wc -l < "$AGENT_PIDS")" -lt 4 ]; do
        if ! kill -0 "$weekly" 2>/dev/null; then
            cat "$out" >&2
            echo "FEHLER: Der Turnus endete vor dem Signal $signal." >&2
            exit 1
        fi
        sleep 0.1
    done
    kill -s "$signal" "$weekly"
    # Großzügig, weil nur ein Fehler die Zeit ausschöpft.
    for ((round = 0; round < 600; round++)); do
        kill -0 "$weekly" 2>/dev/null || break
        sleep 0.1
    done
    if kill -0 "$weekly" 2>/dev/null; then
        cat "$out" >&2
        echo "FEHLER: Der Turnus läuft nach $signal weiter." >&2
        exit 1
    fi
    wait "$weekly" || rc=$?
    rm "$WORK/pids-weekly-$signal"
    if [ "$rc" -ne "$expected" ]; then
        cat "$out" >&2
        echo "FEHLER: Ende nach $signal mit Exit $rc, erwartet $expected" >&2
        exit 1
    fi
    expect_processes_ended
    [ "$(git -C "$project" rev-parse --abbrev-ref HEAD)" = main ]
    [ "$(cat "$project/.env")" = WERT=lokal ]
    if [ "$(git -C "$project" status --porcelain -uall)" != ' M .env' ]; then
        git -C "$project" status --porcelain -uall >&2
        echo "FEHLER: Der Worktree ist nach $signal nicht aufgeräumt." >&2
        exit 1
    fi
    expect_next_run "$project"
}

# `standard` und `deep` legen den Coverage-Ledger ab. Auf dem Ausgangsbranch gibt
# es keine docs/security/.gitignore, die ihn verbirgt.
expect_ledger_hidden() {
    local profile="$1" project="$WORK/ledger-$1"
    git clone -q "$WORK/origin.git" "$project" 2>/dev/null
    expect_exit 0 "Audit mit $profile" "$project.out" \
        "$WEEKLY" --project "$project" --security-audit --security-profile "$profile" --agent claude --no-push
    [ "$(git -C "$project" rev-parse --abbrev-ref HEAD)" = main ]
    [ -f "$project/docs/security/coverage-ledger.json" ]
    if [ -n "$(git -C "$project" status --porcelain -uall)" ]; then
        git -C "$project" status --porcelain -uall >&2
        echo "FEHLER: Der Worktree ist nach einem Lauf mit $profile nicht sauber." >&2
        exit 1
    fi
    expect_next_run "$project"
}

# Das Signal trifft den Turnus nach der Messung:
#   report        während der Agent den Wochenreport schreibt
#   todos         beim Anlegen der Todos nach dem Audit
#   frontmatter   nach dem Audit, bevor der Report vorgemerkt ist
#   commit        während git commit, das mit abbricht (wie bei Strg+C)
#   audit-commit  ebenso im Sicherheits-Turnus
#   committed     während git commit, das trotzdem zu Ende läuft
# Die Attrappen senden es selbst, der Zeitpunkt hängt also nicht vom Rechner ab.
expect_interrupted_later() {
    local mode="$1" project="$WORK/later-$1" bin="$WORK/bin-$1" targets='"$WEEKLY_PID"'
    local options=(--agent opencode --security-audit)
    shift
    git clone -q "$WORK/origin.git" "$project" 2>/dev/null
    mkdir -p "$bin"
    case "$mode" in
        report)
            options=(--agent claude)
            printf '#!/bin/sh\nkill -TERM "$WEEKLY_PID"\nmkdir -p docs\necho Entwurf > docs/quality-report.md\n' > "$bin/claude"
            chmod +x "$bin/claude" ;;
        todos)
            options+=(--vikunja-project 81)
            printf '#!/bin/sh\nkill -TERM "$WEEKLY_PID"\nexit 1\n' > "$bin/curl"
            chmod +x "$bin/curl" ;;
        frontmatter)
            # Nur das Frontmatter braucht die Zeit in diesem Format.
            printf '#!/bin/sh\n[ "$1" != -Iseconds ] || kill -TERM "$WEEKLY_PID"\nexec "%s" "$@"\n' "$(command -v date)" > "$bin/date"
            chmod +x "$bin/date" ;;
        commit|audit-commit|committed)
            [ "$mode" != commit ] || options=(--agent none)
            [ "$mode" = committed ] || targets+=' "$PPID"'
            printf '#!/bin/sh\n[ -z "$WEEKLY_PID" ] || kill -TERM %s\n' "$targets" > "$project/.git/hooks/pre-commit"
            chmod +x "$project/.git/hooks/pre-commit" ;;
    esac
    PATH="$bin:$PATH" VIKUNJA_BASE_URL=http://example.invalid VIKUNJA_API_TOKEN=testtoken \
        expect_exit 143 "TERM nach der Messung ($mode)" "$project.out" \
        bash -c 'export WEEKLY_PID=$$; exec "$@"' _ "$WEEKLY" --project "$project" --no-push "${options[@]}"
    if [ -n "$(git -C "$project" status --porcelain -uall)" ] \
        || [ "$(git -C "$project" rev-parse --abbrev-ref HEAD)" != main ]; then
        git -C "$project" status --branch --porcelain -uall >&2
        echo "FEHLER: Der Worktree ist nach TERM ($mode) nicht aufgeräumt." >&2
        exit 1
    fi
    if [ "$mode" = committed ]; then
        git -C "$project" cat-file -e develop:docs/security/.gitignore
        git -C "$project" cat-file -e develop:docs/security/audit-report.md
    elif [ "$(git -C "$project" rev-parse develop)" != "$(git -C "$project" rev-parse main)" ]; then
        echo "FEHLER: Nach TERM ($mode) gibt es unerwartet einen Commit." >&2
        exit 1
    fi
    expect_next_run "$project"
}

expect_expired() {
    local hang="$1" stage="$2" project="$WORK/expired-$1" out="$WORK/expired-$1.out" rc=0
    export AGENT_PIDS="$WORK/pids-$hang"
    git clone -q "$WORK/origin.git" "$project" 2>/dev/null
    : > "$AGENT_PIDS"
    AGENT_HANG="$hang" GUARD_SECURITY_AGENT_STUB="$WORK/agent" \
        GUARD_WEEKLY_CODE_GUARD="$ROOT/claude/skills/code-quality/bin/code-guard" \
        GUARD_WEEKLY_SECURITY_LOCAL_TIMEOUT=8 EXPIRE_WHEN_HANGING=yes \
        "$WEEKLY" --project "$project" --security-audit --agent opencode --no-push > "$out" 2>&1 || rc=$?
    if [ "$rc" -ne 13 ] || ! grep -qF "lief in den Timeout (8s); zuletzt abgeschlossene Stufe: $stage." "$out"; then
        cat "$out" >&2
        echo "FEHLER: Ablauf in Stufe $hang: Exit $rc, erwartet 13 mit Limit und Stufe $stage" >&2
        exit 1
    fi
    expect_processes_ended
    expect_next_run "$project"
}

# Die Fälle sind unabhängig und warten vor allem, also gleichzeitig.
cases=()
expect_aborted & cases+=("$!")
expect_real_limit & cases+=("$!")
expect_expired plan bedrohungsmodell & cases+=("$!")
expect_expired historie keine & cases+=("$!")
expect_interrupted INT 130 & cases+=("$!")
expect_interrupted TERM 143 & cases+=("$!")
expect_interrupted_later report & cases+=("$!")
expect_interrupted_later todos & cases+=("$!")
expect_interrupted_later frontmatter & cases+=("$!")
expect_interrupted_later commit & cases+=("$!")
expect_interrupted_later audit-commit & cases+=("$!")
expect_interrupted_later committed & cases+=("$!")
expect_ledger_hidden standard & cases+=("$!")
expect_ledger_hidden deep & cases+=("$!")
failed=0
for case_pid in "${cases[@]}"; do
    wait "$case_pid" || failed=1
done
[ "$failed" -eq 0 ]
echo 'OK: monatlicher Sicherheitszustand und Wochenreport getrennt, Gesamtlimits und Abbruch geprüft'
