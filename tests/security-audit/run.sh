#!/usr/bin/env bash
set -euo pipefail
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/project"
cd "$WORK/project"
git init -q
git config user.email test@example.org
git config user.name Test
printf 'print("unverändert")\n' > app.py
printf '{"require":{"openai/client":"^1"}}\n' > composer.json
mkdir -p templates
mkdir -p docs/security
printf '/findings.jsonl\n' > docs/security/.gitignore
git add app.py composer.json templates docs/security/.gitignore
git commit -qm init

cat > "$WORK/agent" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
agent="$1"; stage="$2"; project="$3"; output="$4"; prompt="$5"
printf '%s\n' "$prompt" > "$project/docs/.guard/security-audit/prompt-$stage"
printf '%s:%s\n' "$agent" "$stage" >> "$project/docs/.guard/security-audit/calls"
case "$stage" in
  bedrohungsmodell)
    if [ -n "${OPENCODE_DISABLE_AUTOCOMPACT:-}" ]; then
      echo 'ContextOverflowError' >&2
      exit 1
    fi
    history=docs/.guard/security-audit/01-historie.md
    git -C "$project" check-ignore -q "$history"
    if [[ "$prompt" != *"\`$history\`"* ]] || ! grep -Fxq 'Ergebnis vorhanden' "$project/$history"; then
      exit 18
    fi
    printf '%s\n' 'Ergebnis vorhanden' > "$output"
    ;;
  historie|plan) printf '%s\n' 'Ergebnis vorhanden' > "$output" ;;
  suche) printf '[]\n' > "$output" ;;
  dubletten)
    if [[ "${STUB_BAD_JSON:-}" == wiederholt ]] ||
       [[ "${STUB_BAD_JSON:-}" == einmal && "$prompt" != *"Korrigiere ausschließlich die JSON-Syntax"* ]]; then
      printf '%s\n' '[{"beschreibung":"Zitat "synthetischer-geheimwert""}]' > "$output"
    else
      printf '[]\n' > "$output"
    fi
    ;;
  gegenpruefung) printf '[{"fingerabdruck":"sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef","status":"offen","datei":"app.py","zeile":1,"severity":"HIGH","beschreibung":"Vertrauliches Detail","angreifer":"Nutzer","grenze":"Zugriff","wirkung":"Offenlegung"}]\n' > "$output" ;;
esac
conflicts="${output%.*}-widersprueche.md"
if [[ "$prompt" == *"aufrufende Script"*"widersprechen"*"${conflicts#"$project"/}"* ]]; then
  case "$stage" in
    plan) printf '%s\n' 'Auftrag nennt Markdown, Script erwartet JSON' > "$conflicts" ;;
    suche) printf '%s\n' 'Das Script /pfad/guard.py konnte nicht gelesen werden.' > "$conflicts" ;;
    gegenpruefung) ;;
    *) printf '%s\n' 'Keine Widersprüche' > "$conflicts" ;;
  esac
fi
if [ -n "${STUB_FINDINGS:-}" ] && [ "$stage" = gegenpruefung ]; then printf '%s\n' "$STUB_FINDINGS" > "$output"; fi
if [ "${STUB_MISSING:-}" = "$stage" ]; then rm -f "$output"; fi
if [ "${STUB_INVALID:-}" = "$stage" ]; then printf '[{"fingerabdruck":42,"status":"offen","datei":"app.py","zeile":1,"beschreibung":"Prüfung"}]\n' > "$output"; fi
if [ "${STUB_MUTATE:-}" = "$stage" ]; then printf 'verändert\n' > "$project/app.py"; fi
if [ "${STUB_FAIL:-}" = "$stage" ]; then
    printf 'synthetischer-geheimwert-stdout\n'
    printf 'synthetischer-geheimwert-stderr\n' >&2
    exit 17
fi
STUB
chmod +x "$WORK/agent"

python3 - "$ROOT/claude/skills/code-quality/bin/guard-security-audit" <<'PY'
import importlib.machinery
import os
import sys

audit = importlib.machinery.SourceFileLoader("audit", sys.argv[1]).load_module()
from pathlib import Path
selected = audit.companions(Path.cwd(), False)
assert len(selected) == 3 and all(path.is_absolute() for path in selected)
deep = [path.name for path in audit.companions(Path.cwd(), True)]
assert "AI-AND-LLM.md" in deep and "RESOURCE-EXHAUSTION-AND-AVAILABILITY.md" in deep
assert "VALIDATION-AND-REPORTING.md" in audit.prompt("suche", Path.cwd() / "docs/.guard/security-audit/04-suche.json", Path.cwd() / "docs/.guard/security-audit", audit.companions(Path.cwd(), True), True)
project = "/tmp/test projekt"
message = "Prüfung"
assert audit.agent_command("opencode", project, message) == [
    "opencode", "run", "--auto", "--dir", project, message
]
os.environ["GUARD_SECURITY_OPENCODE_MODEL"] = "test/modell"
assert audit.agent_command("opencode", project, message) == [
    "opencode", "run", "--auto", "--dir", project, "-m", "test/modell", message
]
del os.environ["GUARD_SECURITY_OPENCODE_MODEL"]
assert audit.agent_command("codex", project, message) == [
    "codex", "exec", "--sandbox", "workspace-write", "--cd", project, message
]
assert audit.agent_command("claude", project, message) == [
    "claude", "-p", message, "--permission-mode", "acceptEdits", "--allowedTools",
    "Read", "Grep", "Glob", "Write", "Edit", "Bash(git log:*)", "Bash(git show:*)"
]
PY

run_audit() {
  set +e
  GUARD_SECURITY_AGENT_STUB="$WORK/agent" STUB_MISSING="${STUB_MISSING:-}" STUB_INVALID="${STUB_INVALID:-}" STUB_MUTATE="${STUB_MUTATE:-}" STUB_FINDINGS="${STUB_FINDINGS:-}" STUB_FAIL="${STUB_FAIL:-}" STUB_BAD_JSON="${STUB_BAD_JSON:-}" \
    "$ROOT/claude/skills/code-quality/bin/code-guard" --security-audit --project "$WORK/project" "${@}" > "$WORK/output" 2>&1
  RC=$?
  set -e
}

run_audit
[ "$RC" -eq 0 ] || { cat "$WORK/output" >&2; exit 1; }
[ "$(cat docs/.guard/security-audit/calls)" = $'opencode:historie\nopencode:bedrohungsmodell\nopencode:plan\nopencode:suche\nopencode:dubletten\nopencode:gegenpruefung' ]
jq -e '.fingerabdruck and .status == "offen"' docs/security/findings.jsonl >/dev/null
grep -q 'app.py:1' docs/quality-report.md
grep -q 'Fachreferenzen: ATTACK-CLASSES.md, WEB-PROTOCOL-AND-AUTH.md, DATA-ISOLATION-AND-LIFECYCLE.md' "$WORK/output"
# Der lokale Agent darf nur im Projekt lesen: Referenzen und Script-Auszug stehen
# als Text im Auftrag, Pfade außerhalb des Projekts nicht.
python3 - "$ROOT/claude/skills/code-quality" docs/.guard/security-audit <<'PY'
import sys
from pathlib import Path
skill, workspace = map(Path, sys.argv[1:])
cf = skill / "references/cf-security"
names = ("ATTACK-CLASSES.md", "WEB-PROTOCOL-AND-AUTH.md", "DATA-ISOLATION-AND-LIFECYCLE.md")
for stage in ("historie", "bedrohungsmodell", "plan", "suche", "dubletten", "gegenpruefung"):
    message = (workspace / f"prompt-{stage}").read_text(encoding="utf-8")
    assert str(skill) not in message, f"{stage}: Pfad außerhalb des Projekts"
    assert len(message.encode()) <= 96 * 1024, f"{stage}: Auftrag zu groß"
    assert 'raise ValueError(f"Stufenergebnis fehlt: {stage}")' in message, f"{stage}: Ausgabeprüfung fehlt"
    assert message.rstrip().rpartition("\n\n")[2].startswith("Nur diese Stufe: "), stage
    wanted = stage not in ("historie", "dubletten")
    for name in names:
        assert ((cf / name).read_text(encoding="utf-8").strip() in message) is wanted, (stage, name)
    assert "# Client-Side and Browser Hunting" not in message, stage
    review = stage == "gegenpruefung"
    assert ("\n### Bewertungsraster\n" in message) is review, stage
    assert ("`fingerabdruck` ist eine stabile Kennung" in message) is review, stage
    assert "## Schritt 0" not in message and "## `history.jsonl`" not in message, stage
PY
! grep -q 'Vertrauliches Detail' docs/quality-report.md
grep -q '^## Widersprüche zwischen Script und Anweisungen$' docs/quality-report.md
grep -Fq -- '- historie: keine (`docs/.guard/security-audit/01-historie-widersprueche.md`)' docs/quality-report.md
grep -Fq -- '- plan: gemeldet (`docs/.guard/security-audit/03-plan-widersprueche.md`)' docs/quality-report.md
grep -Fq -- '- suche: nicht beantwortet (`docs/.guard/security-audit/04-suche-widersprueche.md`)' docs/quality-report.md
grep -Fq -- '- gegenpruefung: keine Antwort' docs/quality-report.md
python3 - "$ROOT/claude/skills/code-quality/bin/guard-security-audit" <<'PY'
import importlib.machinery
import sys
audit = importlib.machinery.SourceFileLoader("audit_conflicts", sys.argv[1]).load_module()
cases = {
    "keine Antwort": ("", " \n"),
    "keine": ("Keine Widersprüche", "Keine Widersprüche.\n"),
    "nicht beantwortet": (
        "Nicht beantwortet: Script fehlt",
        "Keine Widersprüche. Das aufrufende Script war nicht lesbar.",
        "Ich konnte die Datei /a/b.md nicht öffnen.",
        "Das Script konnte aufgrund fehlender Rechte nicht gelesen werden",
        "Kein Zugriff auf das Script",
        "Wir können die Referenzen nicht einsehen",
        "Das Script konnte nicht überprüft werden",
        "Zugriff auf /a/b wurde verweigert",
        "The script could not be read",
    ),
    "gemeldet": (
        "Auftrag nennt Markdown, Script erwartet JSON",
        "Referenz verlangt eine Sandbox, laut Auftrag ist sie nicht verfügbar",
        "Auftrag: Dateien außerhalb nicht lesen. Referenz: weitere Dateien lesen",
        "Auftrag: kein Zugriff auf das Netz. Referenz: Netzprüfung nötig",
        "Laut Auftrag kann der Agent das Laufzeitverhalten nicht prüfen, die Referenz verlangt es",
        "Der Agent darf laut Script keine Projektdatei ändern, die Referenz verlangt es",
    ),
}
for expected, texts in cases.items():
    for text in texts:
        assert audit.contradiction_state(text) == expected, (text, audit.contradiction_state(text))
PY
! grep -q 'Script erwartet JSON' docs/quality-report.md
grep -Fq 'Ändere keine Projektdatei außer den angegebenen Ausgabedateien.' docs/.guard/security-audit/prompt-suche
[ "$(cat app.py)" = 'print("unverändert")' ]
python3 - "$ROOT/claude/skills/code-quality/bin/guard-security-audit" <<'PY'
import importlib.machinery
import sys
audit = importlib.machinery.SourceFileLoader("audit_merge", sys.argv[1]).load_module()
old = {"sha256:a": {"fingerabdruck": "sha256:a", "status": "verworfen", "begründung": "geprüft"},
       "sha256:b": {"fingerabdruck": "sha256:b", "status": "erledigt"},
       "sha256:c": {"fingerabdruck": "sha256:c", "status": "offen", "severity": "HIGH"}}
new = [{"fingerabdruck": key, "status": "offen", "severity": "LOW"} for key in ("sha256:a", "sha256:b", "sha256:d")]
new.append({"fingerabdruck": "sha256:c", "status": "erledigt"})
merged = {item["fingerabdruck"]: item for item in audit.merge_findings(old, new)}
assert merged["sha256:a"]["status"] == "verworfen"
assert merged["sha256:a"]["begründung"] == "geprüft"
assert merged["sha256:b"]["status"] == "erledigt"
assert merged["sha256:c"]["status"] == "erledigt"
assert merged["sha256:d"]["status"] == "offen"
new = [{"fingerabdruck": "sha256:c", "status": "bedingt", "offene_voraussetzung": "Betreiber prüft Konfiguration"}]
conditional = audit.merge_findings(old, new)[2]
assert conditional["status"] == "bedingt" and "severity" not in conditional
closed = audit.merge_findings({"sha256:c": conditional}, [{"fingerabdruck": "sha256:c", "status": "erledigt", "begründung": "behoben"}])[0]
assert closed["status"] == "erledigt"
PY
if git -c core.excludesFile=/dev/null status --porcelain --untracked-files=all | grep -q 'docs/.guard'; then
    echo 'Stufenordner ist nicht vor Git verborgen' >&2
    exit 1
fi

# Fehlende, geänderte oder zu große Referenzen brechen vor dem ersten Agentenaufruf ab.
SKILL_COPY="$WORK/skill"
CF_COPY="$SKILL_COPY/references/cf-security"
expect_reference_error() {
  : > docs/.guard/security-audit/calls
  set +e
  GUARD_SECURITY_AGENT_STUB="$WORK/agent" python3 "$SKILL_COPY/bin/guard-security-audit" --project "$WORK/project" > "$WORK/output" 2>&1
  RC=$?
  set -e
  [ "$RC" -eq 2 ] || { cat "$WORK/output" >&2; exit 1; }
  grep -Fq "$1" "$WORK/output" || { cat "$WORK/output" >&2; exit 1; }
  [ ! -s docs/.guard/security-audit/calls ]
  [ -s docs/.guard/security-audit/06-gegenpruefung.json ]
  rm -rf "$SKILL_COPY"
}
copy_skill() { cp -r "$ROOT/claude/skills/code-quality" "$SKILL_COPY"; }
copy_skill
rm "$CF_COPY/WEB-PROTOCOL-AND-AUTH.md"
expect_reference_error 'Fachreferenz fehlt oder ist nicht lesbar: WEB-PROTOCOL-AND-AUTH.md'
copy_skill
: > "$CF_COPY/ATTACK-CLASSES.md"
expect_reference_error 'Fachreferenz ist leer: ATTACK-CLASSES.md'
copy_skill
printf '# Semantisches Review\n' > "$SKILL_COPY/references/semantic-review.md"
expect_reference_error "Abschnitt '## Gegenprüfung von Sicherheitsbefunden' fehlt in Fachreferenz semantic-review.md"
copy_skill
head -c 100000 /dev/zero | tr '\0' 'x' >> "$CF_COPY/ATTACK-CLASSES.md"
expect_reference_error 'Stufenauftrag bedrohungsmodell ist mit'

: > docs/.guard/security-audit/calls
STUB_MISSING=plan run_audit --agent claude
grep -Fq "$ROOT/claude/skills/code-quality/references/cf-security/ATTACK-CLASSES.md" docs/.guard/security-audit/prompt-plan
[ "$RC" -ne 0 ]
[ "$(wc -l < docs/.guard/security-audit/calls)" -eq 3 ]
grep -q 'Stufenergebnis fehlt' "$WORK/output"

: > docs/.guard/security-audit/calls
cp docs/security/findings.jsonl "$WORK/previous-findings"
STUB_FAIL=bedrohungsmodell run_audit
[ "$RC" -eq 2 ]
[ "$(cat docs/.guard/security-audit/calls)" = $'opencode:historie\nopencode:bedrohungsmodell' ]
grep -q 'Agentenaufruf für bedrohungsmodell fehlgeschlagen (Exit 17)' "$WORK/output"
if grep -q 'synthetischer-geheimwert' "$WORK/output"; then
    echo 'Fehlerausgabe enthält unverarbeitete Agentenausgabe' >&2
    exit 1
fi
cmp docs/security/findings.jsonl "$WORK/previous-findings"

# Kontextüberlauf: Die Attrappe scheitert wie der lokale Agent, wenn die
# Kontextverdichtung abgeschaltet bei ihr ankommt.
export OPENCODE_DISABLE_AUTOCOMPACT=1
run_audit
[ "$RC" -eq 0 ] || { cat "$WORK/output" >&2; exit 1; }
grep -q 'Stufe bedrohungsmodell: vorhanden' "$WORK/output"
run_audit --agent claude
[ "$RC" -eq 2 ]
grep -q 'Agentenaufruf für bedrohungsmodell fehlgeschlagen (Exit 1)' "$WORK/output"
unset OPENCODE_DISABLE_AUTOCOMPACT
cp docs/security/findings.jsonl "$WORK/previous-findings"

STUB_MISSING=bedrohungsmodell run_audit
[ "$RC" -eq 2 ]
grep -q 'Stufenergebnis fehlt: bedrohungsmodell' "$WORK/output"
cmp docs/security/findings.jsonl "$WORK/previous-findings"

run_audit
[ "$RC" -eq 0 ]
grep -q 'Stufe gegenpruefung: vorhanden' "$WORK/output"

: > docs/.guard/security-audit/calls
STUB_BAD_JSON=einmal run_audit
[ "$RC" -eq 0 ] || { cat "$WORK/output" >&2; exit 1; }
[ "$(grep -c '^opencode:dubletten$' docs/.guard/security-audit/calls)" -eq 2 ]
grep -q 'Stufe gegenpruefung: vorhanden' "$WORK/output"

: > docs/.guard/security-audit/calls
cp docs/security/findings.jsonl "$WORK/previous-findings"
STUB_BAD_JSON=wiederholt run_audit
[ "$RC" -eq 2 ]
[ "$(grep -c '^opencode:dubletten$' docs/.guard/security-audit/calls)" -eq 2 ]
if grep -q '^opencode:gegenpruefung$' docs/.guard/security-audit/calls; then
    echo 'Gegenprüfung hat trotz ungültiger Dubletten-Datei begonnen' >&2
    exit 1
fi
grep -q 'Ungültiges JSON in Stufe dubletten' "$WORK/output"
if grep -q 'synthetischer-geheimwert' "$WORK/output"; then
    echo 'JSON-Fehlerausgabe enthält Fundinhalte' >&2
    exit 1
fi
cmp docs/security/findings.jsonl "$WORK/previous-findings"

: > docs/.guard/security-audit/calls
STUB_INVALID=gegenpruefung run_audit
[ "$RC" -eq 2 ]
grep -q 'Ungültiger Sicherheitsfund' "$WORK/output"

: > docs/.guard/security-audit/calls
STUB_MUTATE=suche run_audit --agent codex
[ "$RC" -eq 3 ]
[ "$(wc -l < docs/.guard/security-audit/calls)" -eq 4 ]
grep -q 'UNSAFE SIDE EFFECT' "$WORK/output"

printf 'print("unverändert")\n' > app.py
FP='sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef'
CONDITIONAL="$(jq -nc --arg fp "$FP" '[{fingerabdruck:$fp,status:"bedingt",datei:"app.py",zeile:1,beschreibung:"Prüfung",offene_voraussetzung:"Betreiber prüft Konfiguration gefahrlos"}]')"
STUB_FINDINGS="$CONDITIONAL" run_audit
[ "$RC" -eq 0 ]
grep -q '## Offene Voraussetzungen' docs/quality-report.md
grep -q '\*\*Verdikt:\*\* YELLOW' docs/quality-report.md
grep -q 'bedingte Sicherheitsfunde' docs/quality-report.md
jq -e 'select(.status == "bedingt" and (has("severity") | not))' docs/security/findings.jsonl >/dev/null

expect_invalid() {
  STUB_FINDINGS="$1" run_audit
  [ "$RC" -eq 2 ] || { cat "$WORK/output" >&2; exit 1; }
  grep -Eq "Fund [12] \($FP\)" "$WORK/output"
}
expect_invalid "$(jq -c '.[0] | del(.offene_voraussetzung) | [. ]' <<<"$CONDITIONAL")"
expect_invalid "$(jq -c '.[0] | .severity="HIGH" | [.]' <<<"$CONDITIONAL")"
expect_invalid "$(jq -cn --argjson item "$CONDITIONAL" '$item + $item')"
OPEN="$(jq -c '.[0] | .status="offen" | .severity="MEDIUM" | .angreifer="Nutzer" | .grenze="Rolle" | .wirkung="Datenzugriff" | del(.offene_voraussetzung) | [. ]' <<<"$CONDITIONAL")"
expect_invalid "$(jq -c '.[0] | del(.angreifer) | [. ]' <<<"$OPEN")"
expect_invalid "$(jq -c '.[0] | .datei="fehlt.py" | [.]' <<<"$OPEN")"
expect_invalid "$(jq -c '.[0] | .zeile=99 | [.]' <<<"$OPEN")"
STUB_FINDINGS="$OPEN" run_audit
[ "$RC" -eq 0 ]
jq -e 'select(.status == "offen" and .severity == "MEDIUM")' docs/security/findings.jsonl >/dev/null

printf 'andere-datei.log' > docs/security/.gitignore
run_audit
[ "$RC" -eq 0 ]
grep -qx 'andere-datei.log' docs/security/.gitignore
grep -qx 'findings.jsonl' docs/security/.gitignore
grep -q 'docs/security/.gitignore.*ergänzt' "$WORK/output"

rm docs/security/.gitignore
git rm -q --cached docs/security/.gitignore
run_audit
[ "$RC" -eq 0 ]
grep -qx 'findings.jsonl' docs/security/.gitignore
grep -qx 'coverage-ledger.json' docs/security/.gitignore
grep -q 'docs/security/.gitignore.*angelegt' "$WORK/output"

git add -f docs/security/findings.jsonl
run_audit
[ "$RC" -eq 2 ]
grep -q 'docs/security/findings.jsonl ist versioniert' "$WORK/output"

echo 'OK: Sicherheits-Audit-Stufen und Schreibgrenze'
