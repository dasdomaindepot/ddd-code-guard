"""Gemeinsame Senken: Die Suche nennt jede Schreibstelle, die Gegenprüfung prüft jeden Weg.

Das erfundene Beispielprojekt gibt Meldungen im Layout ungeschützt aus. Zwei Stellen füllen
sie mit fremden Werten: eine mit Zeilen einer importierten Datei, eine mit einem
gespeicherten Namen. Geprüft werden die Aufträge samt Referenzen und der Weg bis zum Report.
Wie gut ein echtes Modell die Aufträge befolgt, kann dieser Test nicht zeigen.
"""
import importlib.machinery
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
SKILL = HERE.parents[1] / "claude/skills/code-quality"
os.environ.update(GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1", PYTHONDONTWRITEBYTECODE="1")
for variable in ("OPENCODE_CONFIG_CONTENT", "GUARD_SECURITY_OPENCODE_MODEL", "GUARD_SECURITY_OPENCODE_CONTEXT",
                 "GUARD_SECURITY_OPENCODE_OUTPUT"):
    os.environ.pop(variable, None)
sys.dont_write_bytecode = True
audit = importlib.machinery.SourceFileLoader("audit", str(SKILL / "bin/guard-security-audit")).load_module()

IMPORT, STORED = "src/Controller/GartenImport.php", "src/Controller/Pflanzplan.php"
FILES = {
    "composer.json": "{}\n",
    ".gitignore": "docs/security/\n",
    "todo.md": "- [ ] Anmeldung hat noch keinen Schutz gegen zu viele Versuche\n",
    "config/packages/security.yaml": "security:\n  firewalls:\n    main:\n      login_throttling: ~\n",
    "templates/layout.html.twig": "{% for meldung in app.flashes('info') %}\n<p>{{ meldung|raw }}</p>\n{% endfor %}\n",
    IMPORT: "<?php\nforeach ($zeilen as $zeile) {\n    $this->addFlash('info', 'Unbekanntes Beet: ' . $zeile['beet']);\n}\n",
    STORED: "<?php\n$plan = $plaene->find($id);\n$this->addFlash('info', 'Gespeichert: ' . $plan->getName());\n",
    "src/Controller/Fest.php": "<?php\n$this->addFlash('info', 'Gespeichert');\n",
    "src/Controller/Maskiert.php": "<?php\n$this->addFlash('info', htmlspecialchars($plan->getName()));\n",
}
# Regeln, wie sie im Auftrag stehen; die Regel zum Verfasser steht umbrochen in der Referenz.
REVIEW = (SKILL / "references/semantic-review.md").read_text()
AUTHOR = REVIEW[REVIEW.index("   „Betrifft nur denselben Nutzer“ gilt nur"):REVIEW.index("3. **Durchgehender Weg:**")]
SCOPE = ("Es geht nur um diese Vorgaben an dich. Widersprüche innerhalb des geprüften Projekts, etwa zwischen "
         "Code, Tests, Konfiguration, Doku und Aufgabenlisten, gehören nicht in diese Antwort. ")


def run(root, without=(), agent="opencode"):
    root.mkdir()
    for name, text in FILES.items():
        (root / name).parent.mkdir(parents=True, exist_ok=True)
        (root / name).write_text(text)
    for command in (["init", "-q"], ["add", "."],
                    ["-c", "user.name=Test", "-c", "user.email=test@example.org", "commit", "-qm", "init"]):
        subprocess.run(["git", *command], cwd=root, check=True)
    stub = root.parent / "agent"
    stub.write_text((HERE / "agent.py").read_text())
    stub.chmod(0o755)
    done = subprocess.run(
        [sys.executable, str(SKILL / "bin/guard-security-audit"), "--project", str(root), "--agent", agent],
        env={**os.environ, "GUARD_SECURITY_AGENT_STUB": str(stub), "OHNE_REGELN": json.dumps(list(without))},
        capture_output=True, text=True)
    assert done.returncode == 0, done.stdout + done.stderr
    workspace = root / "docs/.guard/security-audit"
    store = root / "docs/security/findings.jsonl"
    return (workspace, [(item["datei"], item["zeile"]) for item in json.loads((workspace / "04-suche.json").read_text())],
            {(item["datei"], item["zeile"]): item["status"] for item in map(json.loads, store.read_text().splitlines())},
            (root / "docs/quality-report.md").read_text())


with tempfile.TemporaryDirectory() as directory:
    base = Path(directory)
    both = [(IMPORT, 3), (STORED, 3)]

    # Beide Fehlerklassen werden Kandidaten und erreichen den Report; fester und maskierter Text nicht.
    workspace, found, stored, report = run(base / "mit")
    assert found == both, found
    assert stored == dict.fromkeys(both, "offen"), stored
    assert all(f"| MEDIUM | {name}:{line} |" in report for name, line in both), report
    prompts = {stage: (workspace / f"prompt-{stage}").read_text()
               for stage in ("historie", "bedrohungsmodell", "plan", "suche", "dubletten", "gegenpruefung-paket-1")}
    assert audit.PLAN_SINKS in prompts["plan"]
    task = prompts["suche"].rpartition("Nur diese Stufe: ")[2]
    for part in (audit.SEARCH_SINKS, "Ausgabe von Meldungen im Layout", "gespeicherte Namen und Texte",
                 "Inhalte importierter Dateien", "wer den Wert verfassen und wer das Ergebnis sehen"):
        assert part in task, part
    # Die eingefügten Referenzen der Suche beschreiben beide Klassen.
    for part in ("escaped text enters raw rendering", "**Import/restore as injection**",
                 "data stored safely, then retrieved and used in a dangerous context"):
        assert part in prompts["suche"], part
    assert audit.VERIFY_SINKS in prompts["gegenpruefung-paket-1"] and AUTHOR in prompts["gegenpruefung-paket-1"]

    # Die Widerspruchsfrage meint nur Auftrag, Referenzen und Script, in jeder Stufe.
    for stage, text in prompts.items():
        assert SCOPE in text, stage
    assert ": gemeldet (" not in report and report.count(": keine (") == 6, report

    # Claude und Codex bekommen dieselben Regeln, die Referenzen als Pfad.
    workspace, found, _, _ = run(base / "claude", agent="claude")
    text = (workspace / "prompt-suche").read_text()
    assert found == both and audit.SEARCH_SINKS in text and SCOPE in text
    assert str(SKILL / "references/cf-security/ATTACK-CLASSES.md") in text

    # Übersieht die Suche eine Schreibstelle, findet sie noch die Gegenprüfung.
    _, found, stored, _ = run(base / "nur-gegenpruefung", without=[audit.SEARCH_SINKS])
    assert len(found) == 1 and stored.get((STORED, 3)) == "offen", (found, stored)

    # Gegenlauf ohne die Regeln: eine Stelle fehlt, die andere wird verworfen, das Projekt gilt als Widerspruch.
    _, found, stored, report = run(base / "ohne", without=[audit.SEARCH_SINKS, audit.VERIFY_SINKS, AUTHOR, SCOPE])
    assert found == [(IMPORT, 3)] and stored == {(IMPORT, 3): "verworfen"}, (found, stored)
    assert "- suche: gemeldet (" in report, report

print("OK: Schreibstellen gemeinsamer Senken und Grenze der Widerspruchsfrage")
