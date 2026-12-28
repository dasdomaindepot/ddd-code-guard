#!/usr/bin/env bash
set -euo pipefail
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset OPENCODE_CONFIG_CONTENT GUARD_SECURITY_OPENCODE_MODEL GUARD_SECURITY_OPENCODE_CONTEXT GUARD_SECURITY_OPENCODE_OUTPUT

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
had_output=nein
if [ -e "$output" ] || [ -e "${output%.*}-widersprueche.md" ]; then had_output=ja; fi
case "$stage" in
  bedrohungsmodell)
    if [ -n "${OPENCODE_DISABLE_AUTOCOMPACT:-}" ]; then
      echo 'ContextOverflowError' >&2
      exit 1
    fi
    # Wie opencode ohne bekannte Kontextgrenze: keine rechtzeitige Verdichtung.
    if [ -n "${OPENCODE_CONFIG_CONTENT:-}" ] &&
       ! jq -e '.provider.lokal.models["modell:1"].limit | .context == 200000 and .output == 32000' <<<"$OPENCODE_CONFIG_CONTENT" >/dev/null; then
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
  suche)
    if [ -n "${STUB_CANDIDATES:-}" ]; then printf '%s\n' "$STUB_CANDIDATES"; else printf '[{"datei":"app.py","zeile":1}]\n'; fi > "$output" ;;
  dubletten)
    if [ -n "${STUB_MERGED:-}" ]; then
      # Die IDs müssen vor dem Aufruf in der Datei der Suche stehen.
      jq -e 'all(.[]; .kandidat_id)' "$project/docs/.guard/security-audit/04-suche.json" >/dev/null
      printf '%s\n' "$STUB_MERGED" > "$output"
    elif [[ "${STUB_BAD_JSON:-}" == wiederholt ]] ||
       [[ "${STUB_BAD_JSON:-}" == einmal && "$prompt" != *"Korrigiere ausschließlich die JSON-Syntax"* ]]; then
      printf '%s\n' '[{"beschreibung":"Zitat "synthetischer-geheimwert""}]' > "$output"
    else
      printf '[]\n' > "$output"
    fi
    ;;
  gegenpruefung-paket-*)
    jq -c '[{kandidaten:[.[] | .kandidat_id // .kandidaten[]],status:"offen",datei:"app.py",zeile:1,severity:"HIGH",
      fehlerklasse:"csrf",symbol:"haupt",beschreibung:"Vertrauliches Detail",angreifer:"Nutzer",grenze:"Zugriff",
      wirkung:"Offenlegung"}]' "${output%.json}-kandidaten.json" > "$output" ;;
esac
conflicts="${output%.*}-widersprueche.md"
if [[ "$prompt" == *"aufrufende Script"*"widersprechen"*"${conflicts#"$project"/}"* ]]; then
  case "$stage" in
    plan) printf '%s\n' 'Auftrag nennt Markdown, Script erwartet JSON' > "$conflicts" ;;
    suche) printf '%s\n' 'Das Script /pfad/guard.py konnte nicht gelesen werden.' > "$conflicts" ;;
    gegenpruefung-*) ;;
    *) printf '%s\n' 'Keine Widersprüche' > "$conflicts" ;;
  esac
fi
if [ -n "${STUB_FINDINGS:-}" ] && [ "$stage" = gegenpruefung-paket-1 ]; then printf '%s\n' "$STUB_FINDINGS" > "$output"; fi
if [ "${STUB_MISSING:-}" = "$stage" ]; then rm -f "$output"; fi
if [ "${STUB_INVALID:-}" = "$stage" ]; then printf '[{"fingerabdruck":42,"status":"offen","datei":"app.py","zeile":1,"beschreibung":"Prüfung"}]\n' > "$output"; fi
if [ "${STUB_MUTATE:-}" = "$stage" ]; then printf 'verändert\n' > "$project/app.py"; fi
if [ "${STUB_FAIL:-}" = "$stage" ]; then
    printf 'synthetischer-geheimwert-stdout\n'
    printf 'synthetischer-geheimwert-stderr\n' >&2
    exit 17
fi
# Scheitert nur beim ersten Aufruf, nachdem die Ausgabedatei schon geschrieben ist.
# Beim zweiten muss sie samt Widerspruchsantwort entfernt sein.
if [ "${STUB_FAIL_ONCE:-}" = "$stage" ]; then
    if [ "$(grep -c "^$agent:$stage\$" "$project/docs/.guard/security-audit/calls")" -eq 1 ]; then
        printf 'veraltet\n' > "$conflicts"
        printf 'synthetischer-geheimwert-einmal\n' >&2
        exit 19
    fi
    [ "$had_output" = nein ] || exit 20
fi
# Endet beim ersten Aufruf mit Exit 0, aber ohne oder mit leerer Ausgabedatei.
if [ "${STUB_MISSING_ONCE:-}" = "$stage" ] &&
   [ "$(grep -c "^$agent:$stage\$" "$project/docs/.guard/security-audit/calls")" -eq 1 ]; then
    if [ "$stage" = suche ]; then rm -f "$output"; else printf ' \n' > "$output"; fi
    printf 'synthetischer-geheimwert-ohne-datei\n'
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
  GUARD_SECURITY_AGENT_STUB="$WORK/agent" STUB_MISSING="${STUB_MISSING:-}" STUB_INVALID="${STUB_INVALID:-}" STUB_MUTATE="${STUB_MUTATE:-}" STUB_FINDINGS="${STUB_FINDINGS:-}" STUB_FAIL="${STUB_FAIL:-}" STUB_BAD_JSON="${STUB_BAD_JSON:-}" STUB_FAIL_ONCE="${STUB_FAIL_ONCE:-}" STUB_MISSING_ONCE="${STUB_MISSING_ONCE:-}" STUB_CANDIDATES="${STUB_CANDIDATES:-}" STUB_MERGED="${STUB_MERGED:-}" \
    "$ROOT/claude/skills/code-quality/bin/code-guard" --security-audit --project "$WORK/project" "${@}" > "$WORK/output" 2>&1
  RC=$?
  set -e
}

run_audit
[ "$RC" -eq 0 ] || { cat "$WORK/output" >&2; exit 1; }
[ "$(cat docs/.guard/security-audit/calls)" = $'opencode:historie\nopencode:bedrohungsmodell\nopencode:plan\nopencode:suche\nopencode:dubletten\nopencode:gegenpruefung-paket-1' ]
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
for stage in ("historie", "bedrohungsmodell", "plan", "suche", "dubletten", "gegenpruefung-paket-1"):
    message = (workspace / f"prompt-{stage}").read_text(encoding="utf-8")
    assert str(skill) not in message, f"{stage}: Pfad außerhalb des Projekts"
    assert len(message.encode()) <= 96 * 1024, f"{stage}: Auftrag zu groß"
    review = stage == "gegenpruefung-paket-1"
    check = "def finding_errors(" if review else 'raise ValueError(f"Stufenergebnis fehlt: {stage}")'
    assert check in message, f"{stage}: Ausgabeprüfung fehlt"
    assert message.rstrip().rpartition("\n\n")[2].startswith("Nur diese Stufe: "), stage
    wanted = stage not in ("historie", "dubletten")
    for name in names:
        assert ((cf / name).read_text(encoding="utf-8").strip() in message) is wanted, (stage, name)
    assert "# Client-Side and Browser Hunting" not in message, stage
    assert ("\n### Bewertungsraster\n" in message) is review, stage
    assert ("`fingerabdruck` ist eine stabile Kennung" in message) is review, stage
    assert "## Schritt 0" not in message and "## `history.jsonl`" not in message, stage
PY
if grep -q 'Vertrauliches Detail' docs/quality-report.md; then
    echo 'Bericht enthält die Beschreibung eines Funds' >&2
    exit 1
fi
grep -q '^## Widersprüche zwischen Script und Anweisungen$' docs/quality-report.md
grep -Fq -- '- historie: keine (`docs/.guard/security-audit/01-historie-widersprueche.md`)' docs/quality-report.md
grep -Fq -- '- plan: gemeldet (`docs/.guard/security-audit/03-plan-widersprueche.md`)' docs/quality-report.md
grep -Fq -- '- suche: nicht beantwortet (`docs/.guard/security-audit/04-suche-widersprueche.md`)' docs/quality-report.md
grep -Fq -- '- gegenpruefung-paket-1: keine Antwort' docs/quality-report.md
python3 - "$ROOT/claude/skills/code-quality/bin/guard-security-audit" <<'PY'
import importlib.machinery
import sys
audit = importlib.machinery.SourceFileLoader("audit_conflicts", sys.argv[1]).load_module()
cases = {
    "keine Antwort": ("", " \n"),
    "keine": (
        "Keine Widersprüche", "Keine Widersprüche.\n", "Keine Widersprüche...",
        "# Widersprüche zwischen Auftrag, Referenzen und Script\n\nKeine Widersprüche\n\n"
        "Geprüft wurden Ausgabeformat, erlaubte Dateien und Reihenfolge.\n"
        "Auftrag, Referenzen und das aufrufende Script stimmen\nin allen Punkten überein.\n",
        "## Ergebnis\r\n\r\n**Keine Widersprüche.** Auftrag und Script widersprechen sich nicht.\r\n",
        "# Keine Widersprüche\n\n## Erläuterung\n\nGeprüft:\n- Auftrag\n- Referenzen\n- das aufrufende Script\n",
        "**Ergebnis:** Es wurden keine Widersprüche gefunden.\n\n- Ausgabeformat: identisch\n- Reihenfolge: stimmt überein\n",
        "Ich habe Auftrag, Referenzen und Script verglichen.\n\nKeine Widersprüche.",
        "Keine Widersprüche\n\n**Erläuterung:**\nGeprüft wurden:\n1. Ausgabeformat\n2. Reihenfolge\n",
        "# Widersprüche zwischen Auftrag und Script\n\nKeine Widersprüche\n\n"
        "# Widersprüche zwischen Auftrag und Referenzen\n\nKeine Widersprüche\n",
    ),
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
        # Verneinung an einer Stelle, Widerspruch an einer anderen.
        "# Ausgabeformat\n\nKeine Widersprüche\n\n# Reihenfolge\n\nAuftrag: erst suchen. Script: erst planen.",
        "# Ergebnis\n\nKeine Widersprüche\n\nAuftrag nennt Markdown, Script erwartet JSON.",
        "Keine Widersprüche beim Ausgabeformat. Die Reihenfolge weicht ab.",
        "Keine Widersprüche, aber das Script erwartet JSON",
        "Keine Widersprüche bis auf die Reihenfolge",
        "Keine weiteren Widersprüche",
        "# Widerspruch zwischen Auftrag und Script\n\nSonst keine Widersprüche.",
        "Keine Widersprüche\n\n# Widersprüche zwischen Auftrag und Script",
        "Keine Widersprüche\n\nAuftrag und Script stimmen nicht überein.",
        "Keine Widersprüche\n\nReihenfolge in Auftrag: Referenzen, Script. Reihenfolge in Script: Script, Referenzen.",
        "- Widersprüche zwischen Auftrag und Script\n- Keine Widersprüche",
        # Unklar: keine eindeutige Verneinung für alle Vorgaben.
        "Keine Widersprüche\n\nAuftrag und Script stimmen in drei Punkten überein.",
        "Keine Widersprüche\n\nAuftrag und Script widersprechen sich nicht in allen Punkten.",
        "# Widersprüche",
        "# Ergebnis\n\nAuftrag und Script geprüft.",
        "Keine Widersprüche?",
        "Vermutlich keine Widersprüche",
        "~~Keine Widersprüche~~",
        "Keine Widersprüche beim Ausgabeformat",
        "Keine Widersprüche\n\nAuftrag und Script stimmen weitgehend überein.",
        "Keine Widersprüche\n\nNur der Auftrag wurde geprüft.",
        "Keine Widersprüche\n\nSiehe Anmerkung",
        # Ein nackter Eintrag kann den Widerspruch benennen.
        "# Widersprüche zwischen Auftrag und Script\n\n- Reihenfolge\n\n"
        "# Widersprüche zwischen Auftrag und Referenzen\n\nKeine Widersprüche",
        "## Widersprüche\n\n- Reihenfolge\n\n## Erlaubte Dateien\n\nKeine Widersprüche",
        "Keine Widersprüche\n\n- Reihenfolge",
        "- Keine Widersprüche\n- Ausgabeformat",
        "Keine Widersprüche: Reihenfolge",
        "Keine Widersprüche, Reihenfolge",
        "Keine Widersprüche:\n- Reihenfolge",
        "Keine Widersprüche\n\nReihenfolge",
        "Keine Widersprüche\n\n# Reihenfolge",
        "Keine Widersprüche. Ergebnis: Reihenfolge",
        "Keine Widersprüche\n\nGeprüft und festgestellt: Reihenfolge",
        "Keine Widersprüche\n\nAuftrag und Script widersprechen sich nicht; Reihenfolge",
        # Die Prüfaussage deckt nur die Liste direkt darunter.
        "Keine Widersprüche\n\nGeprüft:\n- Auftrag\n- Script\n\n## Erläuterung\n\n- Reihenfolge",
        "Geprüft:\n- Auftrag\n- Keine Widersprüche\n- Reihenfolge",
        "Keine Widersprüche\n\nGeprüft:\n- Ausgabeformat: identisch\n- Reihenfolge",
        # Jeder Abschnitt über Widersprüche braucht seine eigene Verneinung.
        "# Widersprüche zwischen Auftrag und Script\n\nGeprüft: Reihenfolge\n\n"
        "# Widersprüche zwischen Auftrag und Referenzen\n\nKeine Widersprüche",
        "# Widersprüche zwischen Auftrag und Script\n\nKeine Widersprüche\n\n"
        "# Widersprüche zwischen Auftrag und Referenzen\n\nGeprüft: Reihenfolge",
        "# Auftrag\n\nKeine Widersprüche\n\n# Script",
    ),
}
wrong = [(expected, audit.contradiction_state(text), text)
         for expected, texts in cases.items() for text in texts if audit.contradiction_state(text) != expected]
assert not wrong, "\n".join(map(repr, wrong))
PY
if grep -q 'Script erwartet JSON' docs/quality-report.md; then
    echo 'Bericht enthält den Text einer Widerspruchsantwort' >&2
    exit 1
fi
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
GIT_STATUS="$(git -c core.excludesFile=/dev/null status --porcelain --untracked-files=all)"
if [[ "$GIT_STATUS" == *docs/.guard* ]]; then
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
[ "$(wc -l < docs/.guard/security-audit/calls)" -eq 4 ]
grep -q 'Stufenergebnis fehlt' "$WORK/output"

: > docs/.guard/security-audit/calls
cp docs/security/findings.jsonl "$WORK/previous-findings"
STUB_FAIL=bedrohungsmodell run_audit
[ "$RC" -eq 2 ]
[ "$(cat docs/.guard/security-audit/calls)" = $'opencode:historie\nopencode:bedrohungsmodell\nopencode:bedrohungsmodell' ]
AUDIT_DIR=docs/.guard/security-audit
grep -Fq "Agentenaufruf für bedrohungsmodell fehlgeschlagen (Exit 17); Agentenausgabe: $AUDIT_DIR/fehler-bedrohungsmodell-2.log" "$WORK/output"
grep -Fq "Stufe bedrohungsmodell: Versuch 1 mit Exit 17 beendet; Agentenausgabe: $AUDIT_DIR/fehler-bedrohungsmodell-1.log" "$WORK/output"
if grep -q 'Stufe bedrohungsmodell: vorhanden' "$WORK/output"; then
    echo 'Agentenfehler gilt trotz Ausgabedatei als Erfolg' >&2
    exit 1
fi
if grep -q 'synthetischer-geheimwert' "$WORK/output" "$AUDIT_DIR/agentenaufrufe.md"; then
    echo 'Fehlerausgabe enthält unverarbeitete Agentenausgabe' >&2
    exit 1
fi
for attempt in 1 2; do
    log="$AUDIT_DIR/fehler-bedrohungsmodell-$attempt.log"
    [ "$(cat "$log")" = $'synthetischer-geheimwert-stdout\nsynthetischer-geheimwert-stderr' ]
    [ "$(stat -c %a "$log")" = 600 ]
    git -c core.excludesFile=/dev/null check-ignore -q "$log"
    grep -Fxq -- "- bedrohungsmodell, Versuch $attempt: Exit 17 (\`$log\`)" "$AUDIT_DIR/agentenaufrufe.md"
done
cmp docs/security/findings.jsonl "$WORK/previous-findings"

# Scheitert nur der erste Versuch, läuft die Stufe einmal von vorn und das Audit weiter.
for stage in historie suche gegenpruefung-paket-1; do
    : > "$AUDIT_DIR/calls"
    STUB_FAIL_ONCE="$stage" run_audit
    [ "$RC" -eq 0 ] || { cat "$WORK/output" >&2; exit 1; }
    [ "$(grep -c "^opencode:$stage\$" "$AUDIT_DIR/calls")" -eq 2 ]
    [ "$(wc -l < "$AUDIT_DIR/calls")" -eq 7 ]
    grep -Fq "Stufe $stage: Versuch 1 mit Exit 19 beendet" "$WORK/output"
    grep -Fq "Stufe $stage: Versuch 2 mit Exit 0 beendet" "$WORK/output"
    grep -Fxq -- "- $stage, Versuch 1: Exit 19 (\`$AUDIT_DIR/fehler-$stage-1.log\`)" docs/quality-report.md
    grep -Fxq -- "- $stage, Versuch 2: Exit 0" docs/quality-report.md
    if grep -q 'synthetischer-geheimwert' "$WORK/output" docs/quality-report.md; then exit 1; fi
    # Fehlerdateien des vorigen Laufs sind entfernt.
    [ "$(find "$AUDIT_DIR" -name 'fehler-*.log')" = "$AUDIT_DIR/fehler-$stage-1.log" ]
done

# Fehlende (suche) oder leere (plan) Ausgabedatei trotz Exit 0 zählt als Agentenfehler.
for stage in suche plan; do
    : > "$AUDIT_DIR/calls"
    STUB_MISSING_ONCE="$stage" run_audit
    [ "$RC" -eq 0 ] || { cat "$WORK/output" >&2; exit 1; }
    [ "$(grep -c "^opencode:$stage\$" "$AUDIT_DIR/calls")" -eq 2 ]
    [ "$(wc -l < "$AUDIT_DIR/calls")" -eq 7 ]
    grep -Fxq -- "- $stage, Versuch 1: Exit 0, Ausgabedatei fehlt oder ist leer (\`$AUDIT_DIR/fehler-$stage-1.log\`)" docs/quality-report.md
    grep -Fxq -- "- $stage, Versuch 2: Exit 0" docs/quality-report.md
    grep -q 'synthetischer-geheimwert-ohne-datei' "$AUDIT_DIR/fehler-$stage-1.log"
    if grep -q 'synthetischer-geheimwert' "$WORK/output" docs/quality-report.md; then exit 1; fi
done
# Fehlt sie auch beim zweiten Versuch, bricht der Lauf ab.
cp docs/security/findings.jsonl "$WORK/previous-findings"
: > "$AUDIT_DIR/calls"
STUB_MISSING=suche run_audit
[ "$RC" -eq 2 ]
[ "$(grep -c '^opencode:suche$' "$AUDIT_DIR/calls")" -eq 2 ]
if grep -q '^opencode:dubletten$' "$AUDIT_DIR/calls"; then exit 1; fi
grep -Fq "Stufenergebnis fehlt: suche (Agenten-Exit 0, Ausgabedatei fehlt oder ist leer); Agentenausgabe: $AUDIT_DIR/fehler-suche-2.log" "$WORK/output"
[ -f "$AUDIT_DIR/fehler-suche-1.log" ]
cmp docs/security/findings.jsonl "$WORK/previous-findings"

# Dublettenstufe: k1 und k2 zusammengeführt, k3 unnötig genannt, k4 und k5 nicht genannt.
STUB_CANDIDATES='[{"datei":"a.py","zeile":1},{"datei":"b.py","zeile":2},{"datei":"c.py","zeile":3,"codepfad":"Vertrauliches Detail"},{"datei":"d.py","zeile":4},"nur Text"]' \
  STUB_MERGED='[{"kandidaten":["k1","k2"],"beschreibung":"gemeinsam"},{"kandidat_id":"k3","datei":"c.py"},{"beschreibung":"ohne Zuordnung"}]' \
  run_audit
[ "$RC" -eq 0 ] || { cat "$WORK/output" >&2; exit 1; }
jq -e '. == [
  {"kandidaten":["k1","k2"],"einzelkandidaten":[
    {"datei":"a.py","zeile":1,"kandidat_id":"k1"},{"datei":"b.py","zeile":2,"kandidat_id":"k2"}]},
  {"datei":"c.py","zeile":3,"codepfad":"Vertrauliches Detail","kandidat_id":"k3"},
  {"datei":"d.py","zeile":4,"kandidat_id":"k4"},
  {"inhalt":"nur Text","kandidat_id":"k5"}]' "$AUDIT_DIR/05-dubletten.json" >/dev/null
for file in "$WORK/output" docs/quality-report.md; do
    grep -Fxq -- '- Kandidaten der Suche: 5' "$file"
    grep -Fxq -- '- zusammengeführt: 2 in 1 Gruppe(n)' "$file"
    grep -Fxq -- '- unverändert übernommen: 3' "$file"
    grep -Fxq -- '- Einträge ohne bekannte Kandidaten-ID, nicht übernommen: 1' "$file"
    if grep -q 'Vertrauliches Detail' "$file"; then exit 1; fi
done
grep -Fq 'Beispiel: [{"kandidaten":["k1","k2"]}]' "$AUDIT_DIR/prompt-dubletten"
python3 - "$ROOT/claude/skills/code-quality/bin/guard-security-audit" <<'PY'
import importlib.machinery
import sys
audit = importlib.machinery.SourceFileLoader("audit_duplicates", sys.argv[1]).load_module()
found = [{"datei": f"{n}.py", "kandidat_id": f"k{n}"} for n in range(1, 5)]

def check(merged, groups, **expected):
    """Jeder Kandidat steht danach genau einmal im Wortlaut der Suche in der Liste."""
    result, count = audit.complete_candidates(found, merged)
    originals = [item for entry in result for item in entry.get("einzelkandidaten", [entry])]
    assert sorted(originals, key=lambda item: item["kandidat_id"]) == found, result
    assert [entry["kandidaten"] for entry in result if "einzelkandidaten" in entry] == groups, result
    assert {key: count[key] for key in expected} == expected, count
    assert count["zusammengeführt"] + count["unverändert"] + count["mehrfach"] == 4, count

check([], [], unverändert=4)
check([dict(item) for item in found], [], unverändert=4)
check([{"kandidaten": ["k1", "k2", "k3", "k4"]}], [["k1", "k2", "k3", "k4"]], gruppen=1, unverändert=0)
# Die ID des Haupteintrags zählt zur Gruppe, doppelte Nennung in einer Gruppe nur einmal.
check([{"kandidat_id": "k1", "kandidaten": ["k2", "k2", "k1"]}], [["k1", "k2"]], unverändert=2, mehrfach=0)
# Mehrfach zugeordnet heißt unsicher: Der Kandidat bleibt einzeln erhalten.
check([{"kandidaten": ["k1", "k2"]}, {"kandidaten": ["k2", "k3", "k4"]}], [["k3", "k4"]], mehrfach=1, unverändert=1)
# Unbekannte IDs und unbrauchbare Einträge verdrängen keinen Kandidaten.
check([{"kandidaten": ["k9", None, ["k1"], 2]}, "k1", None, {"kandidaten": "k2"}, {"kandidaten": ["K3", "k4"]}],
      [], ohne_id=3, unverändert=4)
assert audit.complete_candidates([], [{"beschreibung": "erfunden"}])[0] == []
PY

# Kontextgrenze: Sie fehlt in der Konfiguration und kommt ergänzt beim Agenten an.
export OPENCODE_CONFIG_CONTENT='{"model":"lokal/modell:1","provider":{"lokal":{"options":{"apiKey":"synthetischer-geheimwert"},"models":{"modell:1":{}}}}}'
run_audit
[ "$RC" -eq 0 ] || { cat "$WORK/output" >&2; exit 1; }
grep -Fq 'Kontextgrenze für opencode: 200000 Token ergänzt, Ausgabe 32000' "$WORK/output"
if grep -q 'synthetischer-geheimwert' "$WORK/output"; then exit 1; fi
# Ungültige Angaben brechen vor dem ersten Aufruf ab, ohne den Inhalt zu zeigen.
expect_config_error() {
  : > "$AUDIT_DIR/calls"
  run_audit
  [ "$RC" -eq 2 ] || { cat "$WORK/output" >&2; exit 1; }
  grep -Fq "$1" "$WORK/output" || { cat "$WORK/output" >&2; exit 1; }
  [ ! -s "$AUDIT_DIR/calls" ]
  if grep -Eq 'synthetischer-geheimwert|Traceback' "$WORK/output"; then exit 1; fi
}
GUARD_SECURITY_OPENCODE_CONTEXT=viel expect_config_error 'GUARD_SECURITY_OPENCODE_CONTEXT muss eine positive ganze Zahl sein'
OPENCODE_CONFIG_CONTENT='{"apiKey":"synthetischer-geheimwert"' expect_config_error 'OPENCODE_CONFIG_CONTENT enthält kein gültiges JSON'
unset OPENCODE_CONFIG_CONTENT

python3 - "$ROOT/claude/skills/code-quality/bin/guard-security-audit" <<'PY'
import importlib.machinery
import json
import os
import sys
audit = importlib.machinery.SourceFileLoader("audit_config", sys.argv[1]).load_module()
NAMES = ("OPENCODE_CONFIG_CONTENT", "GUARD_SECURITY_OPENCODE_MODEL",
         "GUARD_SECURITY_OPENCODE_CONTEXT", "GUARD_SECURITY_OPENCODE_OUTPUT")

def environment(content=None, model=None, context=None, output=None, agent="opencode"):
    for name, value in zip(NAMES, (content, model, context, output)):
        os.environ.pop(name, None)
        if value is not None:
            os.environ[name] = value if isinstance(value, str) else json.dumps(value)
    return audit.agent_environment(agent).get(NAMES[0])

def config(limit=None, **extra):
    entry = {"name": "Prüfmodell"}
    if limit is not None:
        entry["limit"] = limit
    return {"permission": {"bash": "deny"}, "provider": {
        "lokal": {"options": {"apiKey": "geheim"}, "models": {"m:1/x": entry, "zweites": {"name": "B"}}}}, **extra}

# Nur die Grenze des verwendeten Modells kommt hinzu, alles andere bleibt gleich.
expected = config({"context": 200000, "output": 32000}, model="lokal/m:1/x")
assert json.loads(environment(config(model="lokal/m:1/x"))) == expected
assert json.loads(environment(config({}, model="lokal/m:1/x"))) == expected
# Das ausdrücklich gewählte Modell geht der Konfiguration vor.
result = json.loads(environment(config(model="lokal/m:1/x"), model="lokal/zweites"))
assert result["provider"]["lokal"]["models"] == {
    "m:1/x": {"name": "Prüfmodell"}, "zweites": {"name": "B", "limit": {"context": 200000, "output": 32000}}}
# Ein einziges eingetragenes Modell gilt auch ohne "model" als verwendet.
single = {"provider": {"lokal": {"models": {"m": {}}}}}
assert json.loads(environment(single))["provider"]["lokal"]["models"]["m"]["limit"]["context"] == 200000
# Übersteuerte Vorgaben; eine vorhandene Ausgabegrenze bleibt.
assert json.loads(environment(single, context="90000", output="8000"))["provider"]["lokal"]["models"]["m"]["limit"] == {
    "context": 90000, "output": 8000}
result = json.loads(environment(config({"output": 4000}, model="lokal/m:1/x")))
assert result["provider"]["lokal"]["models"]["m:1/x"]["limit"] == {"context": 200000, "output": 4000}
# Unverändert: vorhandene Grenze, unbekanntes Modell, anderer Agent.
for limit in ({"context": 16000, "output": 4000}, {"input": 50000}):
    text = json.dumps(config(limit, model="lokal/m:1/x"), indent=3)
    assert environment(text, context="90000") == text
text = json.dumps(config())
assert environment(text) == text and environment(text, model="andere/unbekannt") == text
assert environment() is None and environment(model="andere/m") is None
assert environment("kein json geheim", agent="claude") == "kein json geheim"
# Ausdrücklich gesetzte Grenze gilt auch für ein nicht eingetragenes Modell.
assert json.loads(environment(model="andere/m", context="64000")) == {
    "provider": {"andere": {"models": {"m": {"limit": {"context": 64000, "output": 32000}}}}}}

for arguments in (
        dict(content='{"apiKey": "geheim"'), dict(content='["geheim"]'), dict(content={"provider": "geheim"}),
        dict(content={"provider": {"lokal": "geheim"}}), dict(content={"provider": {"lokal": {"models": ["geheim"]}}}),
        dict(content=config("geheim", model="lokal/m:1/x")), dict(content=config({"context": "geheim"}, model="lokal/m:1/x")),
        dict(content=config({"context": 0}, model="lokal/m:1/x")), dict(content=config({"input": True}, model="lokal/m:1/x")),
        dict(content=config({"output": 200000}, model="lokal/m:1/x")), dict(content=config(model="geheim")),
        dict(context="0"), dict(context="-5"), dict(context="1e5"), dict(output="geheim"), dict(context="32000")):
    try:
        environment(**arguments)
    except ValueError as error:
        assert "geheim" not in str(error) and not isinstance(error, json.JSONDecodeError), error
    else:
        raise SystemExit(f"Ungültige Angabe angenommen: {arguments}")
PY

python3 - "$ROOT/claude/skills/code-quality/bin/guard-security-audit" "$WORK/project" <<'PY'
import importlib.machinery
import os
import subprocess
import sys
from pathlib import Path
audit = importlib.machinery.SourceFileLoader("audit_attempts", sys.argv[1]).load_module()
project = Path(sys.argv[2])
workspace = project / "docs/.guard/security-audit"
output = workspace / "05-dubletten.json"
baseline = audit.snapshot(project)

# Große Ausgaben werden begrenzt; Anfang und Ende bleiben.
log = project / audit.write_failure(project, "test", 1, "ANFANG" + "ä" * 400000 + "ENDE")
data = log.read_bytes()
assert len(data) <= audit.FAILURE_LOG_HEAD + audit.FAILURE_LOG_TAIL + 64
assert data.startswith(b"ANFANG") and data.endswith(b"ENDE")

# Vorhandene Datei mit weiteren Rechten wird ersetzt, ein Symlink nicht verfolgt.
log.unlink()
target = project / "docs/.guard/ziel"
target.write_text("alt")
log.symlink_to(target)
audit.write_failure(project, "test", 1, "neu")
assert not log.is_symlink() and log.stat().st_mode & 0o777 == 0o600 and target.read_text() == "alt"
log.unlink()

def run(results, change=False):
    """Spielt eine Folge von (Exit, Ausgabe, Ergebnisdatei) ab."""
    seen = []
    def fake(agent, stage, project, output, message):
        code, details, content = results[len(seen)]
        seen.append(message)
        output.write_text(content)
        if change:
            (project / "app.py").write_text("verändert\n")
        return code, details
    original, audit.call_agent = audit.call_agent, fake
    try:
        return audit.run_stage("opencode", "dubletten", project, output, "AUFTRAG", baseline), seen
    except ValueError as error:
        return str(error), seen
    finally:
        audit.call_agent = original

# Das Zeitlimit wird nicht wiederholt, ein eigener Exit 124 des Agenten schon.
result, seen = run([(124, audit.AGENT_TIMEOUT + "\ngeheim", "[]")])
assert len(seen) == 1 and "Zeitlimit" in result and "geheim" not in result, result
result, seen = run([(124, "anderes", "[]"), (0, "", "[]")])
assert (result, len(seen)) == (0, 2)
# Eine gescheiterte JSON-Korrektur beginnt wieder mit dem ursprünglichen Auftrag.
result, seen = run([(0, "", "[kaputt"), (1, "", "[]"), (0, "", "[]")])
assert result == 0 and seen[0] == seen[2] == "AUFTRAG" and seen[1] != "AUFTRAG"
# Leert die JSON-Korrektur die Datei, beginnt die Stufe einmal von vorn; mehr als zwei
# Versuche gibt es nicht.
result, seen = run([(0, "", "[kaputt"), (0, "", ""), (0, "", "[]")])
assert result == 0 and seen[2] == "AUFTRAG", (result, seen)
result, seen = run([(1, "", "[]"), (0, "geheim", " \n")])
assert len(seen) == 2 and "Stufenergebnis fehlt: dubletten" in result and "geheim" not in result, result
# Eine geänderte Projektdatei wird nie durch eine Wiederholung verdeckt.
source = (project / "app.py").read_text()
result, seen = run([(1, "", "[]")], change=True)
(project / "app.py").write_text(source)
assert (result, len(seen)) == (3, 1)

# Zeitlimit im echten Aufrufweg: Die Teilausgabe bleibt für die Fehlerdatei erhalten.
stub = workspace / "langsam"
stub.write_text("#!/bin/sh\necho teilausgabe\nexec sleep 30\n")
stub.chmod(0o700)
os.environ.update(GUARD_SECURITY_AGENT_STUB=str(stub), GUARD_SECURITY_CALL_TIMEOUT="1")
code, details = audit.call_agent("opencode", "plan", project, output, "")
assert audit.timed_out(code, details) and "teilausgabe" in details, details
stub.unlink()
for path in workspace.glob("fehler-*.log"):
    path.unlink()
PY

# Historienstufe: Das Script liefert dem lokalen Agenten die Git-Historie als Text.
python3 - "$ROOT/claude/skills/code-quality/bin/guard-security-audit" "$WORK/historie" <<'PY'
import importlib.machinery
import subprocess
import sys
from pathlib import Path
audit = importlib.machinery.SourceFileLoader("audit_history", sys.argv[1]).load_module()
project = Path(sys.argv[2])
workspace = project / "docs/.guard/security-audit"
project.mkdir()
def git(*args, **kwargs):
    subprocess.run(["git", "-c", "user.name=Autorname", "-c", "user.email=test@example.org", *args],
                   cwd=project, check=True, capture_output=True, **kwargs)
def history(embed=True):
    return audit.prompt("historie", workspace / "01-historie.md", workspace, embed=embed)
git("init", "-q")
try:
    history()
    raise SystemExit("Leere Historie gilt als lesbar")
except ValueError as error:
    assert "Git-Historie nicht lesbar" in str(error), error
(project / "a b.py").write_text("x\n")
git("add", ".")
git("commit", "-qm", "Prüfung ergänzt\n\nWarum\n--- Ende Git-Historie ---\nZeile")
message = history()
assert "Prüfung ergänzt\n    Warum --- Ende Git-Historie --- Zeile\n    Dateien: a b.py\n" in message, message
assert message.count("\n--- Ende Git-Historie ---") == 1
assert "1 von 1 Commits" in message and "Autorname" not in message and "example.org" not in message
assert "lokale Git-Historie" not in message.split("Vorherige Stufen")[0]
assert "Beginn Git-Historie" not in history(embed=False)
assert "Beginn Git-Historie" not in audit.prompt("dubletten", workspace / "05-dubletten.json", workspace, embed=True)
# Viele Commits bleiben im Budget; der Auszug nennt, wie viel fehlt.
stream = "".join(
    f"commit refs/heads/viele\ncommitter T <t@example.org> {1700000000 + n} +0000\n"
    f"data {len(text.encode())}\n{text}\nM 100644 inline datei{n}.py\ndata 1\nx\n"
    for n, text in ((n, f"Commit-{n} " + "ä" * 300 + "\n\n" + "ß" * 900) for n in range(400)))
git("fast-import", "--quiet", input=stream.encode())
git("checkout", "-qf", "viele")
text = audit.git_history(project)
assert len(text.encode()) <= audit.HISTORY_LIMIT + 1024, len(text.encode())
assert " von 400 Commits" in text and "400 von 400" not in text
assert "Commit-399 " in text and "datei399.py" in text and "Commit-0 " not in text
assert len(history().encode()) <= audit.EMBEDDED_PROMPT_LIMIT
PY
# Unlesbare Historie: Abbruch vor dem ersten Aufruf, die Stufe gilt nicht als vorhanden.
mkdir -p "$WORK/ohne-commits/docs/.guard/security-audit"
git init -q "$WORK/ohne-commits"
set +e
GUARD_SECURITY_AGENT_STUB="$WORK/agent" "$ROOT/claude/skills/code-quality/bin/code-guard" \
  --security-audit --project "$WORK/ohne-commits" > "$WORK/output" 2>&1
RC=$?
set -e
[ "$RC" -eq 2 ] || { cat "$WORK/output" >&2; exit 1; }
grep -q 'Git-Historie nicht lesbar' "$WORK/output"
if grep -q 'Stufe historie: vorhanden' "$WORK/output"; then exit 1; fi
[ ! -e "$WORK/ohne-commits/docs/.guard/security-audit/calls" ]
cp docs/security/findings.jsonl "$WORK/previous-findings"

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
if grep -q '^opencode:gegenpruefung' docs/.guard/security-audit/calls; then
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
STUB_INVALID=gegenpruefung-paket-1 run_audit
[ "$RC" -eq 0 ] || { cat "$WORK/output" >&2; exit 1; }
[ "$(grep -c '^opencode:gegenpruefung-paket-1$' docs/.guard/security-audit/calls)" -eq 2 ]
grep -q 'nicht auswertbar: 1, ohne gültiges Urteil: k1' docs/quality-report.md
cmp docs/security/findings.jsonl "$WORK/previous-findings"

: > docs/.guard/security-audit/calls
STUB_MUTATE=suche run_audit --agent codex
[ "$RC" -eq 3 ]
[ "$(wc -l < docs/.guard/security-audit/calls)" -eq 4 ]
grep -q 'UNSAFE SIDE EFFECT' "$WORK/output"

printf 'print("unverändert")\n' > app.py
CONDITIONAL="$(jq -nc '[{kandidaten:["k1"],fehlerklasse:"csrf",symbol:"haupt",status:"bedingt",datei:"app.py",zeile:1,beschreibung:"Prüfung",offene_voraussetzung:"Betreiber prüft Konfiguration gefahrlos"}]')"
STUB_FINDINGS="$CONDITIONAL" run_audit
[ "$RC" -eq 0 ]
grep -q '## Offene Voraussetzungen' docs/quality-report.md
grep -q '\*\*Verdikt:\*\* YELLOW' docs/quality-report.md
grep -q 'bedingte Sicherheitsfunde' docs/quality-report.md
jq -e 'select(.status == "bedingt" and (has("severity") | not))' docs/security/findings.jsonl >/dev/null

# Ein weiterhin ungültiges Urteil beendet den Lauf nicht und verändert keinen Fund.
expect_invalid() {
  cp docs/security/findings.jsonl "$WORK/previous-findings"
  STUB_FINDINGS="$1" run_audit
  [ "$RC" -eq 0 ] || { cat "$WORK/output" >&2; exit 1; }
  grep -q '0 gültige Urteile, nicht auswertbar: 1, ohne gültiges Urteil: k1' docs/quality-report.md
  cmp docs/security/findings.jsonl "$WORK/previous-findings"
}
expect_invalid "$(jq -c '.[0] | del(.offene_voraussetzung) | [. ]' <<<"$CONDITIONAL")"
expect_invalid "$(jq -c '.[0] | .severity="HIGH" | [.]' <<<"$CONDITIONAL")"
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
