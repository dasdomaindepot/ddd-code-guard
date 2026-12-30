#!/usr/bin/env bash
#
# Selbsttest für guard-weekly: Branch-Abgleich (nur Fast-Forward) und Todo-Modus.
#
# Jeder Fall baut zur Laufzeit ein nacktes origin plus Klon in einem
# mktemp-Verzeichnis. code-guard wird über GUARD_WEEKLY_CODE_GUARD durch einen
# Stub ersetzt, der ein results.json mit einem FAIL-Check schreibt; der Agent
# ist `none`. Vikunja ist ein kleiner python3-Stub auf 127.0.0.1, der die
# Anfragen protokolliert. Am Ende:
#   OK: alle Fälle bestanden   (Exit 0)
# sonst eine Meldung und Exit 1.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "$HERE/../.." && pwd)"
SCRIPT="$BASE_DIR/claude/skills/code-quality/bin/guard-weekly"

if [ ! -x "$SCRIPT" ]; then
    echo "FEHLER: Script nicht gefunden oder nicht ausführbar: $SCRIPT" >&2
    exit 1
fi

source "$HERE/../http-fixture.sh"
WORK="$(mktemp -d)"
fixture_server_setup "$WORK"

export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.org
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.org
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export NO_PROXY=127.0.0.1 no_proxy=127.0.0.1
unset VIKUNJA_BASE_URL VIKUNJA_API_TOKEN GUARD_WEEKLY_FAILED_LOG_DIR GUARD_WEEKLY_COPIED_LOGS
unset OPENCODE_CONFIG_CONTENT GUARD_SECURITY_OPENCODE_MODEL GUARD_SECURITY_OPENCODE_CONTEXT GUARD_SECURITY_OPENCODE_OUTPUT

fail=0
RC=0
OUT=""

# --------------------------------------------------------------- Stubs -------

cat > "$WORK/code-guard-stub" <<'STUB'
#!/usr/bin/env bash
if [ -n "${STUB_LOG:-}" ]; then
    printf 'code-guard-stub: %s\n' "$*" >> "$STUB_LOG"
fi
project=""
security=0
while [ $# -gt 0 ]; do
    case "$1" in
        --project) project="$2"; shift 2 ;;
        --security-audit) security=1; shift ;;
        *) shift ;;
    esac
done
if [ "$security" -eq 1 ] && [ -n "${STUB_CF:-}" ]; then
    exec python3 "$AUDIT_SCRIPT" --project "$project" --agent claude --engine cf --weekly-report
fi
if [ "$security" -eq 1 ] && [ -n "${STUB_PACKETS:-}" ]; then
    exec python3 "$AUDIT_SCRIPT" --project "$project" --agent opencode --weekly-report
fi
if [ "$security" -eq 1 ] && [ -n "${STUB_AUDIT_ABORT:-}" ]; then
    # Wie das echte Audit: Nach einem Seiteneffekt endet es, bevor es einen Report schreibt.
    echo "geändert" >> "$project/${STUB_CHANGED_FILE:-file.txt}"
    exit 3
fi
if [ "$security" -eq 1 ] && [ -n "${STUB_VERDICTS:-}" ]; then
    # Report und Fundspeicher schreibt das echte Audit-Script, nur die Urteile sind erfunden.
    [ -z "${STUB_NO_REPORT:-}" ] || exit 0
    mkdir -p "$project/docs/security"
    printf 'findings.jsonl\n' > "$project/docs/security/.gitignore"
    python3 "$AUDIT_RESULTS" "$project" || exit 2
    (cd "$project/docs/security" && eval "${STUB_REPORT_EDIT:-:}")
    exit "${STUB_SECURITY_EXIT:-0}"
fi
if [ "$security" -eq 1 ]; then
    mkdir -p "$project/docs/security"
    if [ -n "${STUB_FINDINGS_FILE:-}" ] && [ -f "${STUB_FINDINGS_FILE:-}" ]; then
        cp "$STUB_FINDINGS_FILE" "$project/docs/security/findings.jsonl"
    fi
    printf 'findings.jsonl\n' > "$project/docs/security/.gitignore"
    {
        echo "# Qualitaets-Report — Sicherheits-Audit"
        echo
        echo "**Verdikt:** RED"
    } > "$project/docs/security/audit-report.md"
    exit "${STUB_SECURITY_EXIT:-0}"
fi
mkdir -p "$project/docs/.guard/logs"
if [ -n "${STUB_LANE_RESULT:-}" ]; then
    mkdir -p "$project/docs/.guard/lane"
    case "$STUB_LANE_RESULT" in
        standard|multiple)
            printf '{"scope":"lane-staged","verdict":"PASS","checks":[]}\n' > "$project/docs/.guard/results.json"
            if [ "$STUB_LANE_RESULT" = multiple ]; then
                printf '{"verdict":"PASS","checks":[]}\n' >> "$project/docs/.guard/results.json"
            fi ;;
        lane)
            printf '{"verdict":"PASS","checks":[]}\n' > "$project/docs/.guard/lane/results.json" ;;
    esac
    exit 0
fi
printf 'PHPStan: 3 Fehler <b>kaputt</b>\nWert aus der Umgebung: %s\n' "${STUB_LOG_VALUE:-}" > "$project/docs/.guard/logs/phpstan.log"
cat > "$project/docs/.guard/results.json" <<'JSON'
{"verdict":"FAIL","checks":[
 {"id":"phpstan","label":"Statische Analyse","status":"PHPSTAN_STATUS","command":"make phpstan","log":"docs/.guard/logs/phpstan.log","note":""},
 {"id":"phpcs","label":"Code-Stil","status":"PASS","command":"make phpcs","log":"","note":""}
]}
JSON
sed -i "s/PHPSTAN_STATUS/${STUB_PHPSTAN:-FAIL}/" "$project/docs/.guard/results.json"
if [ -n "${STUB_NOTE:-}" ]; then
    jq --arg note "$STUB_NOTE" --arg command "analyse $STUB_COMMAND_VALUE" \
        '.checks[0] |= (.note = $note | .command = $command)' "$project/docs/.guard/results.json" \
        > "$project/docs/.guard/results.tmp"
    mv "$project/docs/.guard/results.tmp" "$project/docs/.guard/results.json"
fi
if [ -n "${STUB_SIDE_EFFECT:-}" ]; then
    echo "regeneriert" >> "$project/${STUB_CHANGED_FILE:-file.txt}"
    exit 3
fi
exit 1
STUB
chmod +x "$WORK/code-guard-stub"
export GUARD_WEEKLY_CODE_GUARD="$WORK/code-guard-stub"

export AUDIT_RESULTS="$WORK/audit-results.py" AUDIT_SCRIPT="$BASE_DIR/claude/skills/code-quality/bin/guard-security-audit"
cat > "$AUDIT_RESULTS" <<'PY'
import importlib.machinery, json, os, sys
from pathlib import Path
sys.dont_write_bytecode = True
audit = importlib.machinery.SourceFileLoader("audit", os.environ["AUDIT_SCRIPT"]).load_module()
project = Path(sys.argv[1])
(project / "docs/.guard/security-audit").mkdir(parents=True, exist_ok=True)
audit.write_results(
    project, [{**item, "fingerabdruck": audit.fingerprint_of(item)} for item in json.loads(os.environ["STUB_VERDICTS"])],
    "docs/security/audit-report.md", verification=["- Paket 1 von 1"], incomplete=bool(os.environ.get("STUB_INCOMPLETE")))
PY

cat > "$WORK/cf-agent" <<'PY'
#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
run, verdict = Path(sys.argv[4]).parent, os.environ["CF_VERDICT"]
place = {"file": os.environ["CF_FILE"], "line": 1}
record = {
    "verdict": verdict, "fingerprint": "cf-probe", "title": "Probe", "description": "Codepfad", "claimed_root_cause": "Ursache",
    "trace": [{**place, "kind": kind, "scope": "Nutzer", "description": "Schritt"} for kind in ("entrypoint", "sink")],
    "evidence": [{**place, "description": "Beleg"}],
    **({"reason": "Kontrolle vorhanden"} if verdict == "rejected" else
       {"blockers": ["Konfiguration fehlt"], "validation_plan": {"deployment": "Betreiber prüft"}})}
(run / "findings.json").write_text(json.dumps([record]))
(run / "coverage-ledger.json").write_text("[]\n")
PY
cp "$HERE/../security-audit-packets/agent.py" "$WORK/packet-agent"
chmod +x "$WORK/cf-agent" "$WORK/packet-agent"

# Dummy-Agenten: im Sicherheits-Turnus genuegt die PATH-Pruefung, im Gate-Turnus
# muss codex einen Report hinterlassen.
mkdir -p "$WORK/bin"
printf '#!/bin/sh\nexit 0\n' | tee "$WORK/bin/opencode" > "$WORK/bin/claude"
cat > "$WORK/bin/codex" <<'DUMMY'
#!/bin/sh
dir=""
while [ $# -gt 0 ]; do
    case "$1" in --cd) dir="$2"; shift 2 ;; *) shift ;; esac
done
[ -n "$dir" ] || exit 0
mkdir -p "$dir/docs"
{
    echo "# Qualitaets-Report — via codex"
    echo
    echo "Report via codex"
} > "$dir/docs/quality-report.md"
exit 0
DUMMY
chmod +x "$WORK/bin/opencode" "$WORK/bin/claude" "$WORK/bin/codex"
export PATH="$WORK/bin:$PATH"

cat > "$WORK/vikunja-stub.py" <<'PY'
import json, os, sys, urllib.parse
from http.server import BaseHTTPRequestHandler, HTTPServer
log_path, port_path = sys.argv[1], sys.argv[2]
tasks = []
seed_path = sys.argv[3] if len(sys.argv) > 3 else ""
def load_seed():
    reset = log_path.rsplit("/", 1)[0] + "/vikunja.reset"
    try:
        os.remove(reset)
        tasks.clear()   # Fall verlangt leeren Zustand
    except FileNotFoundError:
        pass
    if seed_path:
        try:
            lines = [l for l in open(seed_path) if l.strip()]
            if lines:
                tasks.clear()   # ein Seed ersetzt den Zustand frueherer Faelle
            for line in lines:
                if line.strip():
                    tid, title = line.rstrip("\n").split("\t", 1)
                    tasks.append({"id": int(tid), "title": title, "done": False})
            open(seed_path, "w").close()
        except FileNotFoundError:
            pass
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def _send(self, code, obj):
        data = json.dumps(obj).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def _log(self, body=""):
        with open(log_path, "a") as f:
            f.write(f"{self.command} {self.path} {body}\n")
    def do_GET(self):
        self._log()
        if self.headers.get("Authorization") != "Bearer testtoken":
            return self._send(401, {"message": "unauthorized"})
        load_seed()
        path = urllib.parse.urlparse(self.path).path
        if path.startswith("/tasks/"):
            t = next((t for t in tasks if t["id"] == int(path.split("/")[2])), None)
            return self._send(200, dict(t, description="alt", priority=3)) if t else self._send(404, {})
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        page = int(q.get("page", ["1"])[0])
        self._send(200, [t for t in tasks if not t["done"]] if page == 1 else [])
    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        self._log(body)
        data = json.loads(body)
        t = next((t for t in tasks if t["id"] == int(self.path.split("/")[2])), None)
        if t is None or data.get("description") != "alt" or data.get("priority") != 3:
            return self._send(400, {"message": "Datensatz unvollstaendig"})
        t["done"] = bool(data.get("done"))
        self._send(200, dict(t, description="alt", priority=3))
    def do_PUT(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        self._log(body)
        data = json.loads(body)
        if self.path.endswith("/comments"):
            if os.path.exists(log_path.rsplit("/", 1)[0] + "/vikunja.fail-comments"):
                return self._send(500, {"message": "gestört"})
            return self._send(201, {"id": 1, "comment": data["comment"]})
        # Titelteile in vikunja.fail lassen genau diese Tasks scheitern.
        try:
            with open(log_path.rsplit("/", 1)[0] + "/vikunja.fail") as f:
                if any(l.strip() and l.strip() in data["title"] for l in f):
                    return self._send(500, {"message": "gestört"})
        except FileNotFoundError:
            pass
        t = {"id": len(tasks) + 100, "title": data["title"], "done": False}
        tasks.append(t); self._send(201, t)
s = HTTPServer(("127.0.0.1", 0), H)
with open(port_path + ".tmp", "w") as port_file:
    port_file.write(str(s.server_address[1]))
os.replace(port_path + ".tmp", port_path)
s.serve_forever()
PY
fixture_server_start python3 "$WORK/vikunja-stub.py" "$WORK/vikunja.log" "$WORK/vikunja.port" "$WORK/vikunja.seed"
python3 "$HERE/../test_wait.py" file "$WORK/vikunja.port"
VIKUNJA_URL="http://127.0.0.1:$(cat "$WORK/vikunja.port")"

# ------------------------------------------------------------- Helfer --------

# new_repo -> legt origin (bare) + Klon an, main mit einem Commit; gibt Klonpfad aus.
# Läuft in $(...), deshalb ein eigenes mktemp-Verzeichnis statt eines Zählers.
new_repo() {
    local d; d="$(mktemp -d "$WORK/case.XXXX")"
    git init -q --bare -b main "$d/origin.git"
    git clone -q "$d/origin.git" "$d/clone" 2>/dev/null
    (
        cd "$d/clone"
        git checkout -q -b main 2>/dev/null || true
        echo "a" > file.txt
        printf 'docs/.guard/\n/dateien/\n' > .gitignore
        git add . && git commit -q -m init && git push -q origin main
    ) >/dev/null 2>&1
    echo "$d/clone"
}

run_weekly() {
    local dir="$1"; shift
    if OUT="$(cd "$dir" && HOME="$WORK/home" "$SCRIPT" --project "$dir" --agent none --no-push "$@" 2>&1)"; then
        RC=0
    else
        RC=$?
    fi
}

expect() {
    local name="$1" cond="$2"
    if eval "$cond"; then
        echo "  ok   $name"
    else
        echo "  FAIL $name  (Exit $RC)"; printf '%s\n' "$OUT" | sed 's/^/       /'
        fail=1
    fi
}

clean() { [ -z "$(git -C "$1" status --porcelain)" ]; }

mkdir -p "$WORK/home"

# ------------------------------------------------------------- Fälle ---------

echo "a) develop fehlt -> aus main angelegt"
R="$(new_repo)"
run_weekly "$R" --no-commit
expect "Exit 0" '[ "$RC" -eq 0 ]'
expect "develop existiert" 'git -C "$R" show-ref --verify --quiet refs/heads/develop'
expect "Meldung angelegt" 'grep -q "aus origin/main angelegt" <<<"$OUT"'

echo "Lane-Ergebnis belegt keinen vollständigen Turnus"
for location in standard multiple lane; do
    R="$(new_repo)"
    STUB_LANE_RESULT="$location" run_weekly "$R" --no-commit
    expect "Exit 13 ($location)" '[ "$RC" -eq 13 ]'
    expect "Kein Qualitätsbericht ($location)" '[ ! -e "$R/docs/quality-report.md" ]'
    if [ "$location" = lane ]; then
        expect "Fehlender Bericht gemeldet" 'grep -q "kein docs/.guard/results.json hinterlassen" <<<"$OUT"'
    else
        expect "Ungültiger Bericht gemeldet" 'grep -q "kein gültiges vollständiges Ergebnis" <<<"$OUT"'
    fi
done

echo "c) main und develop auseinandergelaufen -> Exit 12, Branch-Abgleich bleibt Sache des Aufrufers"
R="$(new_repo)"
(
    cd "$R"
    git checkout -q -b develop && echo dev > file.txt && git commit -q -am dev && git push -q origin develop
    git checkout -q main && echo main > file.txt && git commit -q -am main && git push -q origin main
    git checkout -q develop
)
run_weekly "$R" --no-commit
expect "Exit 12" '[ "$RC" -eq 12 ]'
expect "kein MERGE_HEAD" '[ ! -e "$R/.git/MERGE_HEAD" ]'
expect "Worktree sauber" 'clean "$R"'

echo "e) lokaler develop mit eigener Arbeit, divergent -> Exit 12, Arbeit bleibt"
R="$(new_repo)"
(
    cd "$R"
    git checkout -q -b develop && git push -q origin develop
    echo lokal > lokal.txt && git add lokal.txt && git commit -q -m lokal
    git clone -q "$(dirname "$R")/origin.git" "$(dirname "$R")/other" 2>/dev/null
    cd "$(dirname "$R")/other" && git checkout -q develop && echo c > c.txt && git add c.txt && git commit -q -m c && git push -q origin develop
)
LOCAL_SHA="$(git -C "$R" rev-parse develop)"
run_weekly "$R" --no-commit
expect "Exit 12" '[ "$RC" -eq 12 ]'
expect "lokaler Commit noch da" '[ "$(git -C "$R" rev-parse develop)" = "$LOCAL_SHA" ]'

echo "f) Todo-Modus: Task anlegen, beim zweiten Lauf nur kommentieren"
R="$(new_repo)"
: > "$WORK/vikunja.log"
export VIKUNJA_BASE_URL="$VIKUNJA_URL" VIKUNJA_API_TOKEN=testtoken
run_weekly "$R" --vikunja-project 81
expect "Exit 0" '[ "$RC" -eq 0 ]'
expect "1 angelegt" 'grep -q "1 Tasks angelegt, 0 kommentiert" <<<"$OUT"'
expect "Titel ohne Status" 'grep -q "\"title\": \"\[Guard\] clone: Statische Analyse (phpstan)\"" "$WORK/vikunja.log"'
expect "PASS-Check kein Task" '! grep -q "Code-Stil" "$WORK/vikunja.log"'
expect "bisheriger Log-Pfad ohne Archivvorgabe" 'grep -qF "$R/docs/.guard/logs/phpstan.log" "$WORK/vikunja.log"'
expect "an Projekt 81" 'grep -q "^PUT /projects/81/tasks" "$WORK/vikunja.log"'
expect "Worktree sauber" 'clean "$R"'
run_weekly "$R" --vikunja-project 81
expect "zweiter Lauf Exit 0" '[ "$RC" -eq 0 ]'
expect "0 angelegt, 1 kommentiert" 'grep -q "0 Tasks angelegt, 1 kommentiert" <<<"$OUT"'
expect "Kommentar an Task 100" 'grep -q "^PUT /tasks/100/comments" "$WORK/vikunja.log"'
expect "Worktree weiter sauber" 'clean "$R"'
run_weekly "$R" --vikunja-project 81
STUB_PHPSTAN=PASS run_weekly "$R" --vikunja-project 81
expect "PASS -> geschlossen" 'grep -q "0 Tasks angelegt, 0 kommentiert, 1 geschlossen" <<<"$OUT"'
expect "Behoben-Kommentar" 'grep -q "Automatisch geschlossen" "$WORK/vikunja.log"'
expect "done gesetzt, Datensatz vollstaendig" 'grep -q "^POST /tasks/100 .*\"done\":true" "$WORK/vikunja.log"'
STUB_PHPSTAN=FAIL run_weekly "$R" --vikunja-project 81
expect "danach neuer Task" 'grep -q "1 Tasks angelegt, 0 kommentiert, 0 geschlossen" <<<"$OUT"'
unset VIKUNJA_BASE_URL VIKUNJA_API_TOKEN

echo "f1) Todo-Modus: kopiertes Log, lokales Archiv und bereinigter Inhalt"
R="$(new_repo)"
RUN_ID=20300102-030405-123
ARCHIVE="$WORK/Archiv & Logs/$RUN_ID"
COPY="dateien/guard-$RUN_ID-phpstan.log"
mkdir -p "$ARCHIVE" "$R/dateien"
printf 'Bereinigtes Check-Log\n' > "$ARCHIVE/phpstan.log"
cp "$ARCHIVE/phpstan.log" "$R/$COPY"
touch "$R/dateien/guard-20300101-030405-123-phpstan.log"
touch "$R/dateien/guard-$RUN_ID-phpcs.log"
touch "$WORK/vikunja.reset"
: > "$WORK/vikunja.log"
export VIKUNJA_BASE_URL="$VIKUNJA_URL" VIKUNJA_API_TOKEN=testtoken
export STUB_LOG_VALUE='probe-raw-482' STUB_NOTE='probe-note-583' STUB_COMMAND_VALUE='probe-arg-684'
GUARD_WEEKLY_FAILED_LOG_DIR="$ARCHIVE/" \
    GUARD_WEEKLY_COPIED_LOGS="$(jq -nc --arg path "$COPY" '{phpstan: $path}')" \
    run_weekly "$R" --vikunja-project 81
expect "Kopie: Task angelegt" '[ "$RC" -eq 0 ] && grep -q "^PUT /projects/81/tasks" "$WORK/vikunja.log"'
expect "Kopie: bestätigter relativer Pfad" 'grep -qF "<code>$COPY</code>" "$WORK/vikunja.log"'
expect "Kopie: kein lokaler Archivpfad im Task" '! grep -qF "$RUN_ID/phpstan.log" "$WORK/vikunja.log"'
expect "Kopie: keine Rohwerte in Task oder Ausgabe" '! grep -Eq "probe-(raw|note|arg)-" "$WORK/vikunja.log" && ! grep -Eq "probe-(raw|note|arg)-" <<<"$OUT"'

rm "$R/$COPY"
rm "$ARCHIVE/phpstan.log"
rmdir "$ARCHIVE"
touch "$WORK/vikunja.reset"
: > "$WORK/vikunja.log"
GUARD_WEEKLY_FAILED_LOG_DIR="$ARCHIVE" run_weekly "$R" --vikunja-project 81
expect "Archiv: Task angelegt" '[ "$RC" -eq 0 ] && grep -q "^PUT /projects/81/tasks" "$WORK/vikunja.log"'
expect "Archiv: passender Pfad HTML-bereinigt" 'grep -qF "Archiv &amp; Logs/$RUN_ID/phpstan.log</code>" "$WORK/vikunja.log"'
expect "Archiv: keine älteren oder fremden Kopien" '! grep -qF "dateien/" "$WORK/vikunja.log"'
expect "Archiv: keine Rohwerte im Task" '! grep -Eq "probe-(raw|note|arg)-" "$WORK/vikunja.log"'

GUARD_WEEKLY_FAILED_LOG_DIR="$ARCHIVE" run_weekly "$R" --vikunja-project 81
expect "Dublettenkommentar ohne Log-Zusammenfassung" 'grep -q "^PUT /tasks/100/comments" "$WORK/vikunja.log" && ! grep -Eq "probe-(raw|note|arg)-" "$WORK/vikunja.log"'

touch "$WORK/vikunja.reset"
: > "$WORK/vikunja.log"
GUARD_WEEKLY_COPIED_LOGS="$(jq -nc --arg path "$COPY" '{phpstan: $path}')" \
    run_weekly "$R" --vikunja-project 81
expect "Bestätigte Kopie funktioniert ohne lokales Archiv und ohne lokale Kopie" 'grep -qF "<code>$COPY</code>" "$WORK/vikunja.log"'

touch "$WORK/vikunja.reset"
: > "$WORK/vikunja.log"
printf 'Datei ohne Kopiebestätigung\n' > "$R/$COPY"
GUARD_WEEKLY_FAILED_LOG_DIR="$ARCHIVE/" \
    GUARD_WEEKLY_COPIED_LOGS='{"phpcs":"dateien/guard-beispiel-phpcs.log","phpstan":"dateien/guard-../fremd-phpstan.log"}' \
    run_weekly "$R" --vikunja-project 81
expect "Nur der bestätigte Pfad für den passenden Check zählt" '! grep -qF "dateien/" "$WORK/vikunja.log" && grep -qF "$RUN_ID/phpstan.log</code>" "$WORK/vikunja.log"'

touch "$WORK/vikunja.reset"
: > "$WORK/vikunja.log"
STUB_PHPSTAN=WARN GUARD_WEEKLY_FAILED_LOG_DIR="$ARCHIVE" run_weekly "$R" --vikunja-project 81
expect "WARN bleibt beim bisherigen Log-Pfad" 'grep -qF "$R/docs/.guard/logs/phpstan.log" "$WORK/vikunja.log" && ! grep -qF "$RUN_ID/phpstan.log" "$WORK/vikunja.log"'
expect "Arbeitsbaum nach Kopie und Rückfall sauber" 'clean "$R"'
unset VIKUNJA_BASE_URL VIKUNJA_API_TOKEN STUB_LOG_VALUE STUB_NOTE STUB_COMMAND_VALUE

echo "f2) alter Titel mit Status wird über die Check-ID erkannt"
R="$(new_repo)"
: > "$WORK/vikunja.log"
printf '500\t[Guard] clone: Statische Analyse (phpstan) MISSING\n501\t[Guard] anderes: Statische Analyse (phpstan) FAIL\n' > "$WORK/vikunja.seed"
export VIKUNJA_BASE_URL="$VIKUNJA_URL" VIKUNJA_API_TOKEN=testtoken
run_weekly "$R" --vikunja-project 81
expect "kommentiert statt neu" 'grep -q "0 Tasks angelegt, 1 kommentiert" <<<"$OUT"'
expect "an Task 500" 'grep -q "^PUT /tasks/500/comments" "$WORK/vikunja.log"'
expect "fremdes Projekt unberührt" '! grep -q "/tasks/501" "$WORK/vikunja.log"'
unset VIKUNJA_BASE_URL VIKUNJA_API_TOKEN

echo "g) Todo-Modus ohne Zugangsdaten -> Exit 16"
R="$(new_repo)"
run_weekly "$R" --vikunja-project 81
expect "Exit 16" '[ "$RC" -eq 16 ]'
expect "Worktree sauber" 'clean "$R"'

echo "h) Todo-Modus mit falschem Token -> Exit 16"
R="$(new_repo)"
export VIKUNJA_BASE_URL="$VIKUNJA_URL" VIKUNJA_API_TOKEN=falsch
run_weekly "$R" --vikunja-project 81
expect "Exit 16" '[ "$RC" -eq 16 ]'
unset VIKUNJA_BASE_URL VIKUNJA_API_TOKEN

echo "j) Todo-Modus mit Seiteneffekt -> Todo dafür, Datei zurückgesetzt"
R="$(new_repo)"
: > "$WORK/vikunja.log"
export VIKUNJA_BASE_URL="$VIKUNJA_URL" VIKUNJA_API_TOKEN=testtoken
STUB_SIDE_EFFECT=1 run_weekly "$R" --vikunja-project 81
expect "Exit 0" '[ "$RC" -eq 0 ]'
expect "Seiteneffekt-Task" 'grep -qF "Seiteneffekt im Worktree (side-effect)" "$WORK/vikunja.log"'
expect "Datei im Task genannt" 'grep -q "file.txt" "$WORK/vikunja.log"'
expect "Worktree sauber" 'clean "$R"'
run_weekly "$R" --vikunja-project 81
expect "Seiteneffekt weg -> Task geschlossen" 'grep -q "Geschlossen: #.* (side-effect)" <<<"$OUT"'
unset VIKUNJA_BASE_URL VIKUNJA_API_TOKEN

echo "k) Seiteneffekt ohne Todo-Modus -> weiterhin Exit 15"
R="$(new_repo)"
STUB_SIDE_EFFECT=1 run_weekly "$R" --no-commit
expect "Exit 15" '[ "$RC" -eq 15 ]'

echo "i) ungültige Projekt-ID -> Exit 2"
R="$(new_repo)"
run_weekly "$R" --vikunja-project abc
expect "Exit 2" '[ "$RC" -eq 2 ]'

echo "l) Sicherheits-Turnus mit Vikunja: Fund wird Task, verworfene Fingerabdrücke nicht"
R="$(new_repo)"
: > "$WORK/vikunja.log"
touch "$WORK/vikunja.reset"
: > "$WORK/guard-stub.log"
FP_OFF="sha256:0000000000000000000000000000000000000000000000000000000000000001"
FP_DIS="sha256:0000000000000000000000000000000000000000000000000000000000000002"
printf '%s\n%s\n' \
    "{\"fingerabdruck\":\"$FP_OFF\",\"status\":\"offen\",\"severity\":\"HIGH\",\"datei\":\"app.py\",\"zeile\":9,\"beschreibung\":\"probe-finding-785\"}" \
    "{\"fingerabdruck\":\"$FP_DIS\",\"status\":\"verworfen\",\"datei\":\"lib.py\",\"zeile\":3,\"beschreibung\":\"Verworfener Fund\"}" \
    > "$WORK/sec.jsonl"
export VIKUNJA_BASE_URL="$VIKUNJA_URL" VIKUNJA_API_TOKEN=testtoken
STUB_FINDINGS_FILE="$WORK/sec.jsonl" STUB_LOG="$WORK/guard-stub.log" \
    run_weekly "$R" --agent opencode --security-audit --vikunja-project 81
expect "Exit 0" '[ "$RC" -eq 0 ]'
expect "1 Task angelegt" 'grep -q "1 Tasks angelegt, 0 kommentiert, 0 geschlossen" <<<"$OUT"'
expect "Task trägt Fingerabdruck" 'grep -qF "\"title\": \"[Guard] clone: Sicherheitsfund ($FP_OFF)\"" "$WORK/vikunja.log"'
expect "Sicherheitsfund ohne Rohtext" '! grep -qF "probe-finding-785" "$WORK/vikunja.log"'
expect "verworfener Fund kein Task" '! grep -q "$FP_DIS" "$WORK/vikunja.log"'
expect "Agent übergeben, nie --deep" 'grep -q -- "--agent opencode" "$WORK/guard-stub.log" && ! grep -q -- "--deep" "$WORK/guard-stub.log"'
expect "Sicherheitsreport als offen committed" 'report="$(git -C "$R" show develop:docs/security/audit-report.md)" && [[ "$report" == *"guard_status: open"* ]]'
expect "Worktree sauber" 'clean "$R"'
STUB_FINDINGS_FILE="$WORK/sec.jsonl" STUB_LOG="$WORK/guard-stub.log" \
    run_weekly "$R" --agent opencode --security-audit --vikunja-project 81
expect "offener Report blockiert" '[ "$RC" -eq 11 ]'
expect "Monatsgrenze gemeldet" 'grep -q "Kalendermonat" <<<"$OUT"'
run_weekly "$R" --agent opencode --security-audit --acknowledge
expect "Abhaken Exit 0" '[ "$RC" -eq 0 ]'
STUB_FINDINGS_FILE="$WORK/sec.jsonl" STUB_LOG="$WORK/guard-stub.log" \
    run_weekly "$R" --agent opencode --security-audit --vikunja-project 81 --force
expect "zweiter Lauf kommentiert" 'grep -q "0 Tasks angelegt, 1 kommentiert" <<<"$OUT"'
expect "Kommentar an Task 100" 'grep -q "^PUT /tasks/100/comments" "$WORK/vikunja.log"'
printf '%s\n%s\n' \
    "{\"fingerabdruck\":\"$FP_OFF\",\"status\":\"erledigt\",\"datei\":\"app.py\",\"zeile\":9,\"beschreibung\":\"Behoben\"}" \
    "{\"fingerabdruck\":\"$FP_DIS\",\"status\":\"verworfen\",\"datei\":\"lib.py\",\"zeile\":3,\"beschreibung\":\"Verworfen\"}" \
    > "$WORK/sec.jsonl"
run_weekly "$R" --agent opencode --security-audit --acknowledge
STUB_FINDINGS_FILE="$WORK/sec.jsonl" STUB_LOG="$WORK/guard-stub.log" \
    run_weekly "$R" --agent opencode --security-audit --vikunja-project 81 --force
expect "behobener Fund geschlossen" 'grep -q "0 Tasks angelegt, 0 kommentiert, 1 geschlossen" <<<"$OUT"'
expect "done gesetzt" 'grep -q "^POST /tasks/100 .*\"done\":true" "$WORK/vikunja.log"'
printf '%s\n' "{\"fingerabdruck\":\"$FP_OFF\",\"status\":\"offen\",\"severity\":\"HIGH\",\"datei\":\"app.py\",\"zeile\":9,\"beschreibung\":\"Wieder gemeldet\"}" > "$WORK/sec.jsonl"
STUB_FINDINGS_FILE="$WORK/sec.jsonl" run_weekly "$R" --agent opencode --security-audit --vikunja-project 81 --force
expect "bekannter Fingerabdruck ohne neuen Task" 'grep -q "0 Tasks angelegt, 0 kommentiert, 0 geschlossen" <<<"$OUT"'
unset VIKUNJA_BASE_URL VIKUNJA_API_TOKEN

echo "l1) Vikunja fällt mitten in der Liste aus -> nächster Lauf holt nur das fehlende Todo nach"
R="$(new_repo)"
FP_THREE="sha256:0000000000000000000000000000000000000000000000000000000000000003"
for fp in "$FP_OFF" "$FP_DIS" "$FP_THREE"; do
    printf '%s\n' "{\"fingerabdruck\":\"$fp\",\"status\":\"offen\",\"severity\":\"HIGH\",\"datei\":\"app.py\",\"zeile\":9,\"beschreibung\":\"Fund\"}"
done > "$WORK/three.jsonl"
SEC=(--agent opencode --security-audit --vikunja-project 81)
touch "$WORK/vikunja.reset"
: > "$WORK/vikunja.log"
echo "$FP_DIS" > "$WORK/vikunja.fail"
export VIKUNJA_BASE_URL="$VIKUNJA_URL" VIKUNJA_API_TOKEN=testtoken
STUB_FINDINGS_FILE="$WORK/three.jsonl" run_weekly "$R" "${SEC[@]}"
expect "Exit 16" '[ "$RC" -eq 16 ]'
expect "zwei von drei angelegt" 'grep -q "2 Tasks angelegt, 0 kommentiert" <<<"$OUT"'
expect "Worktree sauber, auf main" 'clean "$R" && [ "$(git -C "$R" rev-parse --abbrev-ref HEAD)" = main ]'
expect "Funde bleiben gespeichert" 'cmp -s "$WORK/three.jsonl" "$R/docs/security/findings.jsonl"'
echo eigen > "$R/docs/security/eigen.md"
run_weekly "$R" "${SEC[@]}"
expect "fremde Datei sperrt weiterhin" '[ "$RC" -eq 10 ] && [ "$(cat "$R/docs/security/eigen.md")" = eigen ]'
rm "$R/docs/security/eigen.md"
# Die beiden angelegten Tasks sind inzwischen abgearbeitet, der Agent meldet
# nichts Neues: Nur der gemerkte Fund darf noch ein Todo bekommen.
rm "$WORK/vikunja.fail"
touch "$WORK/vikunja.reset"
: > "$WORK/vikunja.log"
run_weekly "$R" "${SEC[@]}"
expect "nächster Lauf Exit 0" '[ "$RC" -eq 0 ]'
expect "genau das fehlende Todo" 'grep -q "1 Tasks angelegt, 0 kommentiert" <<<"$OUT" && grep -qF "Sicherheitsfund ($FP_DIS)" "$WORK/vikunja.log" && ! grep -qF -e "$FP_OFF" -e "$FP_THREE" "$WORK/vikunja.log"'
touch "$WORK/vikunja.reset"
run_weekly "$R" "${SEC[@]}" --force
expect "danach gilt jeder Fund als bekannt" '[ "$RC" -eq 0 ] && grep -q "0 Tasks angelegt, 0 kommentiert" <<<"$OUT"'
expect "Worktree sauber" 'clean "$R"'

echo "l2) Vikunja ganz weg, auch über einen Lauf ohne Todo-Modus -> alle Todos kommen nach"
R="$(new_repo)"
export VIKUNJA_API_TOKEN=falsch
STUB_FINDINGS_FILE="$WORK/three.jsonl" run_weekly "$R" "${SEC[@]}"
expect "Exit 16" '[ "$RC" -eq 16 ]'
run_weekly "$R" "${SEC[@]}"
expect "zweiter Ausfall wieder Exit 16" '[ "$RC" -eq 16 ]'
run_weekly "$R" --agent opencode --security-audit
expect "Lauf ohne Todo-Modus Exit 0" '[ "$RC" -eq 0 ]'
export VIKUNJA_API_TOKEN=testtoken
# Ein Task entstand trotz Fehlermeldung oder von Hand: kommentieren, nicht verdoppeln.
printf '700\t[Guard] clone: Sicherheitsfund (%s)\n' "$FP_OFF" > "$WORK/vikunja.seed"
run_weekly "$R" "${SEC[@]}" --force
expect "zwei angelegt, einer kommentiert" '[ "$RC" -eq 0 ] && grep -q "2 Tasks angelegt, 1 kommentiert" <<<"$OUT"'
touch "$WORK/vikunja.reset"
run_weekly "$R" "${SEC[@]}" --force
expect "kein Todo doppelt" '[ "$RC" -eq 0 ] && grep -q "0 Tasks angelegt, 0 kommentiert" <<<"$OUT"'

echo "l3) unlesbarer Merkzettel -> Abbruch vor dem Audit statt doppelter Todos"
mkdir "$R/.git/guard-weekly-pending-todos"
: > "$WORK/guard-stub.log"
STUB_LOG="$WORK/guard-stub.log" run_weekly "$R" "${SEC[@]}" --force
expect "Exit 13 ohne Audit" '[ "$RC" -eq 13 ] && [ ! -s "$WORK/guard-stub.log" ]'
expect "Meldung nennt die Datei" 'grep -q "guard-weekly-pending-todos" <<<"$OUT"'
unset VIKUNJA_BASE_URL VIKUNJA_API_TOKEN

# Ein Urteil des Audits: Status, Zeile, Name der Stelle und bei offen die Schwere.
verdict() {
    jq -nc --arg status "$1" --argjson line "$2" --arg name "$3" --arg severity "${4:-}" '
        {status: $status, datei: "app.py", zeile: $line, fehlerklasse: "xss", symbol: $name, beschreibung: "probe-finding-785"}
        + (if $severity == "" then {} else {severity: $severity} end)
        + (if $status == "bedingt" then {offene_voraussetzung: "probe-finding-785"} else {} end)'
}

# run_audit REPO URTEIL... [-- OPTIONEN]
run_audit() {
    local dir="$1" verdicts=()
    shift
    while [ $# -gt 0 ] && [ "$1" != -- ]; do verdicts+=("$1"); shift; done
    [ $# -eq 0 ] || shift
    STUB_VERDICTS="$(printf '%s\n' "${verdicts[@]}" | jq -sc .)" \
        run_weekly "$dir" --agent opencode --security-audit --force "$@"
}

CLOSED_A='<p>Vorher: offen, Schwere HIGH, <code>app.py:9</code>. Jetzt: verworfen, <code>app.py:12</code>.</p>'
CLOSED_B='<p>Vorher: bedingt, ohne Schwere, <code>app.py:5</code>. Jetzt: erledigt, <code>app.py:5</code>.</p>'
OPENED=("$(verdict offen 9 a HIGH)" "$(verdict bedingt 5 b)" "$(verdict offen 7 c LOW)")
CHANGED=("$(verdict verworfen 12 a)" "$(verdict erledigt 5 b)" "$(verdict offen 7 c LOW)")
TODOS=(-- --vikunja-project 81)
DONE_A="$(verdict verworfen 5 a)"

# run_cf REPO: echtes Audit mit der cf-Engine, nur der Agent ist erfunden. Er meldet
# einen Fund mit dem Urteil CF_VERDICT in der Datei CF_FILE.
run_cf() {
    STUB_CF=yes GUARD_SECURITY_AGENT_STUB="$WORK/cf-agent" \
        run_weekly "$1" --agent claude --security-audit --security-engine cf --force --vikunja-project 81
}

# Legt ein Projekt an, in dem a und c offen und b bedingt sind, mit den Tasks 100 bis 102.
new_audited_repo() {
    R="$(new_repo)"
    touch "$WORK/vikunja.reset"
    run_audit "$R" "${OPENED[@]}" "${TODOS[@]}"
    expect "Vorbereitung: drei Todos" '[ "$RC" -eq 0 ] && grep -q "3 Tasks angelegt" <<<"$OUT"'
    : > "$WORK/vikunja.log"
}

comment_on() { grep -A1 "^PUT /tasks/$1/comments" "$WORK/vikunja.log"; }

expect_reasons() {
    expect "a und b geschlossen" '[ "$RC" -eq 0 ] && grep -q "0 Tasks angelegt, 1 kommentiert, 2 geschlossen" <<<"$OUT"'
    expect "Begründung an a" 'grep -qF "$CLOSED_A" <<<"$(comment_on 100)"'
    expect "Begründung an b" 'grep -qF "$CLOSED_B" <<<"$(comment_on 101)"'
    expect "c ohne Statuswechsel ohne Begründung" 'grep -q "Weiterhin offen" <<<"$(comment_on 102)" && [ "$(grep -c "Vorher:" "$WORK/vikunja.log")" -eq 2 ]'
    expect "keine Fundtexte in Kommentar und Ausgabe" '! grep -qF "probe-finding-785" "$WORK/vikunja.log" && ! grep -qF "probe-finding-785" <<<"$OUT"'
}

export VIKUNJA_BASE_URL="$VIKUNJA_URL" VIKUNJA_API_TOKEN=testtoken
echo "o1) Audit schließt Funde -> Kommentar nennt Stand vorher und nachher"
new_audited_repo
run_audit "$R" "${CHANGED[@]}" "${TODOS[@]}"
expect_reasons
: > "$WORK/vikunja.log"
run_audit "$R" "${CHANGED[@]}" "${TODOS[@]}"
expect "nächster Lauf ohne Statuswechsel ohne Begründung" '[ "$RC" -eq 0 ] && ! grep -q "Vorher:" "$WORK/vikunja.log"'

echo "o2) Kommentar scheitert -> Todo bleibt offen, nächster Lauf holt es mit Begründung nach"
new_audited_repo
touch "$WORK/vikunja.fail-comments"
run_audit "$R" "${CHANGED[@]}" "${TODOS[@]}"
rm "$WORK/vikunja.fail-comments"
expect "Exit 16, nichts geschlossen" '[ "$RC" -eq 16 ] && grep -q "0 geschlossen" <<<"$OUT" && ! grep -q "^POST" "$WORK/vikunja.log"'
expect "Fehler je Todo gemeldet" '[ "$(grep -c "Schliessen von Task #10[01] " <<<"$OUT")" -eq 2 ]'
expect "Worktree sauber" 'clean "$R"'
: > "$WORK/vikunja.log"
run_audit "$R" "$(verdict offen 7 c LOW)" "${TODOS[@]}"
expect_reasons

echo "o3) Schließung in einem Lauf ohne Todo-Modus -> Begründung kommt mit dem nächsten Todo-Lauf"
new_audited_repo
run_audit "$R" "${CHANGED[@]}"
expect "ohne Todo-Modus kein Zugriff" '[ "$RC" -eq 0 ] && [ ! -s "$WORK/vikunja.log" ]'
run_audit "$R" "$(verdict offen 7 c LOW)" "${TODOS[@]}"
expect_reasons

echo "o4) Todo zu einem Fund, der nie offen war -> geschlossen ohne erfundenen früheren Stand"
R="$(new_repo)"
run_audit "$R" "$(verdict verworfen 3 d)"
printf '800\t[Guard] clone: Sicherheitsfund (%s)\n' "$(jq -r .fingerabdruck "$R/docs/security/findings.jsonl")" > "$WORK/vikunja.seed"
: > "$WORK/vikunja.log"
run_audit "$R" "$(verdict verworfen 3 d)" "${TODOS[@]}"
expect "geschlossen ohne Begründung" '[ "$RC" -eq 0 ] && grep -q "1 geschlossen" <<<"$OUT" && grep -q "Als <strong>verworfen</strong> eingestuft" "$WORK/vikunja.log" && ! grep -q "Vorher:" "$WORK/vikunja.log"'

echo "o5) Abgeschlossener Fund mit Warnung erneut offen gemeldet -> Todo bleibt mit Grund offen"
new_audited_repo
run_audit "$R" "${CHANGED[@]}"
run_audit "$R" "$(verdict offen 20 a HIGH)" "$(verdict offen 5 b LOW)" "${TODOS[@]}"
expect "nichts geschlossen, alle drei kommentiert" '[ "$RC" -eq 0 ] && grep -q "0 Tasks angelegt, 3 kommentiert, 0 geschlossen" <<<"$OUT" && ! grep -q "^POST" "$WORK/vikunja.log"'
expect "Grund an a: andere Zeile" 'grep -q "Bleibt offen.*<strong>verworfen</strong>.*andere Zeile als beim Abschluss (app.py:12)" <<<"$(comment_on 100)"'
expect "Grund an b: Schwere unbekannt" 'grep -q "Bleibt offen.*<strong>erledigt</strong>.*Schwere beim Abschluss unbekannt" <<<"$(comment_on 101)"'
expect "Status der Funde unverändert" '[ "$(jq -r .status "$R/docs/security/findings.jsonl" | tr "\n" " ")" = "verworfen erledigt offen " ]'
expect "keine Fundtexte in Kommentar und Ausgabe" '! grep -qF "probe-finding-785" "$WORK/vikunja.log" && ! grep -qF "probe-finding-785" <<<"$OUT"'
: > "$WORK/vikunja.log"
STUB_AUDIT_ABORT=yes run_audit "$R" "$DONE_A" "${TODOS[@]}"
expect "Abbruch mit Exit 3 schließt das Todo nicht" '! grep -q "^POST /tasks/10[01] " "$WORK/vikunja.log"'
touch "$WORK/vikunja.fail-comments"
run_audit "$R" "$(verdict offen 20 a HIGH)" "${TODOS[@]}"
rm "$WORK/vikunja.fail-comments"
expect "Kommentar scheitert -> Exit 16, Todo bleibt offen" '[ "$RC" -eq 16 ] && grep -q "Kommentar an Task #100 fehlgeschlagen" <<<"$OUT" && ! grep -q "^POST /tasks/100 " "$WORK/vikunja.log"'
: > "$WORK/vikunja.log"
run_audit "$R" "$(verdict offen 12 a HIGH)" "${TODOS[@]}"
expect "erneute Meldung ohne Warnung schließt a" '[ "$RC" -eq 0 ] && grep -q "^POST /tasks/100 .*\"done\":true" "$WORK/vikunja.log" && ! grep -q "Bleibt offen" "$WORK/vikunja.log"'

echo "o6) Exit 3 ohne neuen Report -> alter Report bleibt unberührt, der Monat gilt nicht als erledigt"
expect_no_report() {
    expect "$1: Exit 15 mit Grund" '[ "$RC" -eq 15 ] && grep -q "ohne neuen Report" <<<"$OUT"'
    expect "$1: kein Commit, sauber" '[ "$(git -C "$R" rev-parse develop)" = "$HEAD_BEFORE" ] && clean "$R"'
    expect "$1: Seiteneffekt als Todo ohne Reportverweis" 'grep -qF "(side-effect)" "$WORK/vikunja.log" && ! grep -q "Report ist committet" "$WORK/vikunja.log"'
}
R="$(new_repo)"
run_audit "$R" "$DONE_A"
(
    cd "$R" && git checkout -q develop
    sed -i 's/^generated_at: .*/generated_at: 2020-01-02T03:04:05+00:00/' docs/security/audit-report.md
    git commit -qam "alter Report" && git checkout -q main
)
HEAD_BEFORE="$(git -C "$R" rev-parse develop)"
touch "$WORK/vikunja.reset"
: > "$WORK/vikunja.log"
STUB_AUDIT_ABORT=yes run_audit "$R" "$DONE_A" "${TODOS[@]}"
expect_no_report "alter Report"
run_weekly "$R" --agent opencode --security-audit --status
expect "Turnus weiter fällig" 'grep -q "für diesen Kalendermonat fällig" <<<"$OUT"'
STUB_VERDICTS="[$DONE_A]" run_weekly "$R" --agent opencode --security-audit "${TODOS[@]:1}"
expect "nächster Lauf misst ohne --force" '[ "$RC" -eq 0 ] && [ "$(git -C "$R" rev-parse develop)" != "$HEAD_BEFORE" ]'
R="$(new_repo)"
mkdir -p "$R/docs/security"
printf 'findings.jsonl\n.gitignore\n' > "$R/docs/security/.gitignore"
printf '%s\n' "{\"fingerabdruck\":\"$FP_DIS\",\"status\":\"verworfen\"}" > "$R/docs/security/findings.jsonl"
HEAD_BEFORE="$(git -C "$R" rev-parse main)"
touch "$WORK/vikunja.reset"
: > "$WORK/vikunja.log"
STUB_AUDIT_ABORT=yes run_audit "$R" "$DONE_A" "${TODOS[@]}"
expect_no_report "ganz ohne Report"

echo "o7) Abgeschlossenes Urteil nennt eine nicht vorhandene Datei -> Text weder in Report noch Kommentar"
R="$(new_repo)"
touch "$WORK/vikunja.reset"
CF_FILE=file.txt CF_VERDICT=needs_validation run_cf "$R"
expect "Vorbereitung: bedingter Fund als Todo" '[ "$RC" -eq 0 ] && grep -q "1 Tasks angelegt" <<<"$OUT"'
: > "$WORK/vikunja.log"
CF_FILE="probe freier Text" CF_VERDICT=rejected run_cf "$R"
expect "Lauf geht durch, Fund bleibt bedingt" '[ "$RC" -eq 0 ] && [ "$(jq -r .status "$R/docs/security/findings.jsonl")" = bedingt ] && grep -q "0 Tasks angelegt, 1 kommentiert, 0 geschlossen" <<<"$OUT"'
expect "Text steht nirgends" '! grep -q "probe freier" "$WORK/vikunja.log" && ! grep -q "probe freier" <<<"$OUT" && ! grep -q "probe freier" <<<"$(git -C "$R" show develop:docs/security/audit-report.md)"'
expect "Hinweis ohne den Text" 'grep -q "1 abgeschlossene cf-Funde ohne vorhandene Datei" <<<"$OUT"'
CF_FILE=file.txt CF_VERDICT=rejected run_cf "$R"
expect "mit vorhandener Datei geschlossen" '[ "$RC" -eq 0 ] && grep -q "1 geschlossen" <<<"$OUT"'

# run_packets REPO STATUS DATEI: echtes Audit mit Gegenprüfung in Paketen, nur der Agent ist erfunden.
run_packets() {
    STUB_PACKETS=yes GUARD_SECURITY_AGENT_STUB="$WORK/packet-agent" SZENARIO=urteil \
        KANDIDATEN='[{"datei":"file.txt","zeile":1,"codepfad":"Weg"}]' \
        URTEIL="$(jq -nc --arg status "$2" --arg file "$3" '{status: $status, datei: $file, zeile: 1, symbol: "alt",
            severity: "HIGH", angreifer: "Nutzer", grenze: "Rolle", wirkung: "Zugriff"}')" \
        run_weekly "$1" --agent opencode --security-audit --force --vikunja-project 81
}
delete_on_develop() {
    git -C "$R" checkout -q develop
    git -C "$R" rm -q "$1"
    git -C "$R" commit -qm "Datei entfernt"
    git -C "$R" checkout -q main
}
expect_free_text_hidden() {
    expect "freier Text steht nirgends" '! grep -q "probe freier" "$WORK/vikunja.log" && ! grep -q "probe freier" <<<"$OUT" && ! grep -q "probe freier" <<<"$(git -C "$R" show develop:docs/security/audit-report.md)"'
}

echo "o8) Datei eines offenen Funds gelöscht -> Urteil erledigt schließt Fund und Todo mit Begründung"
R="$(new_repo)"
echo alt > "$R/alt.py"
git -C "$R" add alt.py
git -C "$R" commit -qm "Datei angelegt"
git -C "$R" push -q origin main
touch "$WORK/vikunja.reset"
run_packets "$R" offen alt.py
expect "Vorbereitung: offener Fund als Todo" '[ "$RC" -eq 0 ] && grep -q "1 Tasks angelegt" <<<"$OUT" && grep -q "Verdikt: RED" <<<"$OUT"'
delete_on_develop alt.py
: > "$WORK/vikunja.log"
run_packets "$R" erledigt "probe freier Text"
expect "nie gespeicherter Pfad schließt nichts" '[ "$RC" -eq 0 ] && grep -q "0 Tasks angelegt, 1 kommentiert, 0 geschlossen" <<<"$OUT" && [ "$(jq -r .status "$R/docs/security/findings.jsonl")" = offen ]'
expect_free_text_hidden
run_packets "$R" verworfen alt.py
expect "verworfen schließt nichts" '[ "$RC" -eq 0 ] && grep -q "0 geschlossen" <<<"$OUT" && [ "$(jq -r .status "$R/docs/security/findings.jsonl")" = offen ]'
: > "$WORK/vikunja.log"
run_packets "$R" erledigt alt.py
expect "Fund erledigt, Todo geschlossen, Verdikt GREEN" '[ "$RC" -eq 0 ] && grep -q "0 Tasks angelegt, 0 kommentiert, 1 geschlossen" <<<"$OUT" && [ "$(jq -r .status "$R/docs/security/findings.jsonl")" = erledigt ] && grep -q "Verdikt: GREEN" <<<"$OUT"'
expect "Begründung am Todo" 'grep -qF "<p>Vorher: offen, Schwere HIGH, <code>alt.py:1</code>. Jetzt: erledigt, <code>alt.py:1</code>.</p>" <<<"$(comment_on 100)" && grep -q "^POST /tasks/100 .*\"done\":true" "$WORK/vikunja.log"'
expect "im Report unter den geschlossenen Funden" 'grep -q "vorher offen, Schwere HIGH (alt.py:1), jetzt erledigt (alt.py:1)" <<<"$(git -C "$R" show develop:docs/security/audit-report.md | sed -n "/^## In diesem Lauf geschlossene Funde/,/^## Voll/p")"'

echo "o9) cf-Engine kennt kein erledigt -> eine Verwerfung zu einer gelöschten Datei schließt nichts"
R="$(new_repo)"
touch "$WORK/vikunja.reset"
CF_FILE=file.txt CF_VERDICT=needs_validation run_cf "$R"
delete_on_develop file.txt
CF_FILE=file.txt CF_VERDICT=rejected run_cf "$R"
expect "Fund bleibt bedingt, Hinweis in der Ausgabe" '[ "$RC" -eq 0 ] && grep -q "0 geschlossen" <<<"$OUT" && [ "$(jq -r .status "$R/docs/security/findings.jsonl")" = bedingt ] && grep -q "1 abgeschlossene cf-Funde ohne vorhandene Datei" <<<"$OUT"'

echo "o10) Erstes Audit endet mit Exit 3 -> Seiteneffekt wird trotzdem ein Todo"
R="$(new_repo)"
HEAD_BEFORE="$(git -C "$R" rev-parse main)"
touch "$WORK/vikunja.reset"
: > "$WORK/vikunja.log"
STUB_AUDIT_ABORT=yes run_audit "$R" "$DONE_A" "${TODOS[@]}"
expect_no_report "ohne Fundspeicher"
expect "genau ein Todo, kein Fundspeicher" 'grep -q "1 Tasks angelegt, 0 kommentiert, 0 geschlossen" <<<"$OUT" && [ ! -e "$R/docs/security/findings.jsonl" ]'
run_audit "$R" "$DONE_A" "${TODOS[@]}"
expect "nächster Lauf schließt es" '[ "$RC" -eq 0 ] && grep -q "Geschlossen: #100 (side-effect)" <<<"$OUT"'

echo "o11) Exit 3 bei gespeicherten Funden -> deren Todos bleiben unberührt, ausstehende bleiben vorgemerkt"
R="$(new_repo)"
touch "$WORK/vikunja.reset"
FP_C="$(run_audit "$R" "$(verdict offen 7 c LOW)" && jq -r .fingerabdruck "$R/docs/security/findings.jsonl")"
R="$(new_repo)"
echo "$FP_C" > "$WORK/vikunja.fail"
run_audit "$R" "${OPENED[@]}" "${TODOS[@]}"
rm "$WORK/vikunja.fail"
expect "Vorbereitung: ein Todo steht aus" '[ "$RC" -eq 16 ] && [ "$(cat "$R/.git/guard-weekly-pending-todos")" = "$FP_C" ]'
: > "$WORK/vikunja.log"
STUB_AUDIT_ABORT=yes run_audit "$R" "$DONE_A" "${TODOS[@]}"
expect "nur das Todo zum Seiteneffekt" '[ "$RC" -eq 15 ] && grep -q "1 Tasks angelegt, 0 kommentiert, 0 geschlossen" <<<"$OUT" && ! grep -q "Sicherheitsfund" "$WORK/vikunja.log" && ! grep -q "/comments" "$WORK/vikunja.log"'
expect "Merkzettel unverändert" '[ "$(cat "$R/.git/guard-weekly-pending-todos")" = "$FP_C" ]'
run_audit "$R" "$(verdict offen 7 c LOW)" "${TODOS[@]}"
expect "nächster Lauf holt das ausstehende Todo nach" '[ "$RC" -eq 0 ] && grep -q "1 Tasks angelegt, 2 kommentiert, 1 geschlossen" <<<"$OUT" && [ ! -e "$R/.git/guard-weekly-pending-todos" ]'

echo "o12) Warnung ging mit Exit 16 verloren, dann Exit 3 -> Todo bleibt offen"
new_audited_repo
run_audit "$R" "${CHANGED[@]}"
touch "$WORK/vikunja.fail-comments"
run_audit "$R" "$(verdict offen 20 a HIGH)" "${TODOS[@]}"
rm "$WORK/vikunja.fail-comments"
expect "Vorbereitung: Warnung nicht gemeldet" '[ "$RC" -eq 16 ] && grep -q "Kommentar an Task #100 fehlgeschlagen" <<<"$OUT"'
: > "$WORK/vikunja.log"
STUB_AUDIT_ABORT=yes run_audit "$R" "$DONE_A" "${TODOS[@]}"
expect "kein Todo eines Funds geschlossen oder kommentiert" '[ "$RC" -eq 15 ] && grep -q "0 geschlossen" <<<"$OUT" && ! grep -q "/tasks/10[0-2]" "$WORK/vikunja.log"'
run_audit "$R" "$(verdict offen 20 a HIGH)" "${TODOS[@]}"
expect "nächster Lauf meldet die Warnung" '[ "$RC" -eq 0 ] && grep -q "Bleibt offen" <<<"$(comment_on 100)" && ! grep -q "^POST /tasks/100 " "$WORK/vikunja.log"'

echo "o13) Exit 3 nur wegen einer geduldeten Datei -> Todo entsteht und bleibt beim nächsten Mal offen"
for mode in audit gates; do
    R="$(new_repo)"
    echo "WERT=probe-inhalt" > "$R/.env"
    git -C "$R" add -f .env
    git -C "$R" commit -qm "Umgebung"
    git -C "$R" push -q origin main
    touch "$WORK/vikunja.reset"
    : > "$WORK/vikunja.log"
    # run_tolerated [AN]: Lauf in der jeweiligen Betriebsart, mit AN ändert er nur .env.
    run_tolerated() {
        if [ "$mode" = audit ]; then
            STUB_CHANGED_FILE=.env STUB_AUDIT_ABORT="${1:-}" run_audit "$R" "$DONE_A" "${TODOS[@]}"
        else
            STUB_CHANGED_FILE=.env STUB_SIDE_EFFECT="${1:-}" run_weekly "$R" --vikunja-project 81
        fi
    }
    if [ "$mode" = audit ]; then WANTED_RC=15; else WANTED_RC=0; fi
    run_tolerated yes
    expect "$mode: Todo zum Seiteneffekt angelegt" '[ "$RC" -eq "$WANTED_RC" ] && grep -qF "Seiteneffekt im Worktree (side-effect)" "$WORK/vikunja.log"'
    expect "$mode: Todo nennt die geduldete Datei, nicht ihren Inhalt" 'grep -q "nur geduldete Dateien.*: \.env\." "$WORK/vikunja.log" && ! grep -q "probe-inhalt" "$WORK/vikunja.log"'
    : > "$WORK/vikunja.log"
    run_tolerated yes
    expect "$mode: vorhandenes Todo kommentiert, nicht geschlossen" '[ "$RC" -eq "$WANTED_RC" ] && grep -q "Weiterhin offen.*UNSAFE" "$WORK/vikunja.log" && ! grep -qF "(side-effect)" "$WORK/vikunja.log" && ! grep -q "^POST" "$WORK/vikunja.log" && ! grep -q "Kein Seiteneffekt" "$WORK/vikunja.log"'
    run_tolerated
    expect "$mode: Lauf ohne Seiteneffekt schließt es" '[ "$RC" -eq 0 ] && grep -q "Geschlossen: #.* (side-effect)" <<<"$OUT"'
done

echo "p) Verdikt: Log und Commit-Betreff nennen das Verdikt aus dem Report des Laufs"
expect_verdict() {
    WANTED="$2"
    expect "$1: $2" '[ "$RC" -eq 0 ] && grep -qF "**Verdikt:** $WANTED" <<<"$(git -C "$R" show develop:docs/security/audit-report.md)" && grep -q "\] Verdikt: $WANTED\$" <<<"$OUT" && [[ "$(git -C "$R" log -1 --format=%s develop)" == *"($WANTED)" ]]'
}
R="$(new_repo)"
run_audit "$R" "$(verdict verworfen 5 a)"
expect_verdict "nur verworfene Funde" GREEN
run_audit "$R" "$(verdict offen 9 a LOW)"
expect_verdict "abgeschlossener Fund erneut offen gemeldet" YELLOW
STUB_INCOMPLETE=yes run_audit "$R" "$(verdict verworfen 5 a)"
expect_verdict "Gegenprüfung unvollständig" YELLOW
run_audit "$R" "$(verdict bedingt 7 b)"
expect_verdict "bedingter Fund" YELLOW
run_audit "$R" "$(verdict offen 8 c HIGH)"
expect_verdict "offener Fund mit HIGH" RED

echo "q) Verdikt fehlt oder ist nicht lesbar -> nie GREEN, mit Grund"
expect_unknown() {
    REASON="$2"
    expect "$1" '[ "$RC" -eq 0 ] && grep -qF "Verdikt: UNBEKANNT — $REASON" <<<"$OUT" && ! grep -q GREEN <<<"$OUT" && [[ "$(git -C "$R" log -1 --format=%s develop)" == *"(UNBEKANNT)" ]]'
}
R="$(new_repo)"
DONE="$(verdict verworfen 5 a)"
STUB_REPORT_EDIT='sed -i "/Verdikt/d" audit-report.md' run_audit "$R" "$DONE"
expect_unknown "Verdikt fehlt" "Der Report nennt kein Verdikt."
STUB_REPORT_EDIT='sed -i "s/GREEN/GREENISH/" audit-report.md' run_audit "$R" "$DONE"
expect "unbekannter Wert steht nicht in der Ausgabe" '! grep -q GREENISH <<<"$OUT"'
expect_unknown "Verdikt unbekannt" "Das Verdikt im Report ist nicht lesbar."
STUB_REPORT_EDIT='echo "**Verdikt:** RED" >> audit-report.md' run_audit "$R" "$DONE"
expect_unknown "Verdikt widersprüchlich" "Der Report nennt mehrere Verdikte."
run_audit "$R" "$DONE"
expect_verdict "danach wieder lesbar" GREEN
STUB_NO_REPORT=yes run_audit "$R" "$DONE"
expect_unknown "Report eines früheren Laufs" "Der Lauf hat keinen neuen Report geschrieben."
run_audit "$R" "$DONE"
HEAD_BEFORE="$(git -C "$R" rev-parse develop)"
STUB_SECURITY_EXIT=3 run_audit "$R" "$DONE" "${TODOS[@]}"
expect "Lauf mit Seiteneffekt: unbekannt und kein Commit" '[ "$RC" -eq 15 ] && grep -qF "Verdikt: UNBEKANNT — Der Lauf hat keinen neuen Report geschrieben." <<<"$OUT" && ! grep -q GREEN <<<"$OUT" && [ "$(git -C "$R" rev-parse develop)" = "$HEAD_BEFORE" ]'
STUB_REPORT_EDIT='rm audit-report.md' run_audit "$(new_repo)" "$DONE"
expect "Report fehlt ganz" '[ "$RC" -eq 14 ] && grep -qF "Verdikt: UNBEKANNT — Der Lauf hat keinen neuen Report geschrieben." <<<"$OUT" && ! grep -q GREEN <<<"$OUT"'
unset VIKUNJA_BASE_URL VIKUNJA_API_TOKEN

echo "m) codex als Report-Agent im Gate-Turnus"
R="$(new_repo)"
run_weekly "$R" --agent codex
expect "Exit 0" '[ "$RC" -eq 0 ]'
expect "Uebergebe an codex" 'grep -q "Uebergebe an codex" <<<"$OUT"'
expect "Report via codex" 'report="$(git -C "$R" show develop:docs/quality-report.md)" && [[ "$report" == *"Report via codex"* ]]'
expect "Committed auf develop" 'grep -q "Committed auf develop" <<<"$OUT"'

echo "n) Sicherheits-Turnus ohne Agent -> Exit 2"
R="$(new_repo)"
run_weekly "$R" --security-audit --agent none
expect "Exit 2" '[ "$RC" -eq 2 ]'

if [ "$fail" -eq 0 ]; then
    echo "OK: alle Fälle bestanden"
    exit 0
fi
echo "FEHLER: mindestens ein Fall ist fehlgeschlagen" >&2
exit 1
