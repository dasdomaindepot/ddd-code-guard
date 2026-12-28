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


def run(root, without=(), agent="opencode", files=FILES, verdicts=None):
    root.mkdir()
    for name, text in files.items():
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
        env={**os.environ, "GUARD_SECURITY_AGENT_STUB": str(stub), "OHNE_REGELN": json.dumps(list(without)),
             "URTEILE": json.dumps(verdicts or {})},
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
    for part in (audit.SEARCH_ALL + audit.SEARCH_SINKS, "Ausgabe von Meldungen im Layout", "gespeicherte Namen und Texte",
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

    # 18 Schreibstellen ergeben zwei Pakete, und beide beurteilen alle Schreibstellen im Projekt.
    # Beete.php füllt die Senke an zwei Stellen derselben Klasse: gleiche Datei, zwei echte Funde.
    row = "src/Controller/Reihe{:02}.php".format
    beds = "src/Controller/Beete.php"
    files = {**FILES, beds: "<?php\n$this->addFlash('info', $beet->getName());\n$this->addFlash('info', $beet->getSorte());\n",
             **{row(number): "<?php\n$this->addFlash('info', $reihe->getName());\n" for number in range(1, 15)}}
    places = [(beds, 2), (beds, 3), *both, *((row(number), 2) for number in range(1, 15))]
    rejected = {"status": "verworfen", "begründung": "Betrifft nur denselben Nutzer"}
    open_question = {"status": "bedingt", "offene_voraussetzung": "Herkunft der Namen"}
    verdicts = {
        "1": {f"{IMPORT}:3": rejected,                      # eigener Kandidat verworfen, Paket 2 offen
              f"{row(14)}:2": {"severity": "HIGH"},         # fremde Stelle, höhere Schwere
              f"{row(13)}:2": rejected, f"{row(1)}:2": rejected, f"{row(2)}:2": open_question},
        "2": {f"{STORED}:3": rejected, f"{row(13)}:2": open_question, f"{row(1)}:2": rejected,
              f"{row(2)}:2": rejected, f"{row(3)}:2": {"symbol": "Reihe03::speichern"},
              # Andere Fehlerklasse an derselben Zeile ist ein eigener Fund.
              "weitere": [{"datei": STORED, "zeile": 3, "fehlerklasse": "datenabfluss", "status": "offen",
                           "severity": "LOW", "angreifer": "Gast", "grenze": "Rolle", "wirkung": "Fremder Name"}]}}
    root = base / "pakete"
    workspace, found, _, report = run(root, files=files, verdicts=verdicts)
    assert sorted(found) == sorted(places) and (workspace / "06-gegenpruefung-paket-2.json").is_file(), found
    stored = [json.loads(line) for line in (root / "docs/security/findings.jsonl").read_text().splitlines()]
    seen = sorted((item["datei"], item["zeile"], item["fehlerklasse"]) for item in stored)
    assert seen == sorted([*((*place, "xss") for place in places), (STORED, 3, "datenabfluss")]), seen
    assert len({item["fingerabdruck"] for item in stored}) == len(stored)
    # Es gilt das strengste Urteil: offen, bedingt, erledigt, verworfen; bei offen die höchste Schwere.
    xss = {(item["datei"], item["zeile"]): item for item in stored if item["fehlerklasse"] == "xss"}
    expected = {**dict.fromkeys(places, "offen"), (row(1), 2): "verworfen", (row(2), 2): "bedingt", (row(13), 2): "bedingt"}
    assert {place: item["status"] for place, item in xss.items()} == expected, xss
    assert xss[(row(14), 2)]["severity"] == "HIGH" and "severity" not in xss[(row(13), 2)]
    assert f"| MEDIUM | {IMPORT}:3 |" in report and report.count(f"| {IMPORT}:3 |") == 1, report
    # Der Report nennt die widersprüchlichen Stellen, ohne Inhalte.
    assert "- Mehrfach beurteilte Stellen zusammengeführt: 18, davon widersprüchlich: 4" in report, report
    assert f"- {IMPORT}:3: offen gilt (Paket 1: verworfen, Paket 2: offen)" in report, report
    assert f"- {row(13)}:2: bedingt gilt (Paket 1: verworfen, Paket 2: bedingt)" in report, report
    # Ein zweiter Lauf legt nichts Neues an.
    audit_again = [(item["fingerabdruck"], item["status"]) for item in stored]
    subprocess.run([sys.executable, str(SKILL / "bin/guard-security-audit"), "--project", str(root)], check=True,
                   env={**os.environ, "GUARD_SECURITY_AGENT_STUB": str(base / "agent"), "OHNE_REGELN": "[]",
                        "URTEILE": json.dumps(verdicts)}, capture_output=True)
    again = [json.loads(line) for line in (root / "docs/security/findings.jsonl").read_text().splitlines()]
    assert [(item["fingerabdruck"], item["status"]) for item in again] == audit_again, again


def merged(*packets):
    """Führt Urteile zusammen; je Paket (Kandidaten als {ID: Zeile}, Urteile als (IDs, Zeile, Status, Name))."""
    checked = []
    for places, verdicts in packets:
        entries = [{"kandidat_id": name, "datei": "a.php", "zeile": line} for name, line in places.items()]
        items = [{"kandidaten": ids, "datei": "a.php", "zeile": line, "fehlerklasse": "xss", "symbol": symbol,
                  "status": status, "severity": "LOW" if status == "offen" else "ungeprüft"}
                 for ids, line, status, symbol in verdicts]
        checked.append((entries, [{**item, "fingerabdruck": audit.fingerprint_of(item)} for item in items]))
    findings, _ = audit.merge_verdicts(checked)
    return [(item["zeile"], item["status"], item["kandidaten"]) for item in findings]


# Zwei eigene Kandidaten eines Pakets hat ein Aufruf bewusst getrennt, auch an derselben Zeile.
assert merged(({"k1": 5, "k2": 5}, [(["k1"], 5, "offen", "a"), (["k2"], 5, "verworfen", "a")])) == [
    (5, "offen", ["k1"]), (5, "verworfen", ["k2"])]
# Dieselbe Stelle steht unerkannt doppelt in der Suche: ein Fund, sofern auch der Name gleich ist.
assert merged(({"k1": 5}, [(["k1"], 5, "verworfen", "a")]), ({"k2": 5}, [(["k2"], 5, "offen", "A()")])) == [
    (5, "offen", ["k1", "k2"])]
assert len(merged(({"k1": 5}, [(["k1"], 5, "offen", "a")]), ({"k2": 5}, [(["k2"], 5, "offen", "b")]))) == 2
# Das Urteil einer Gruppe steht für alle ihre Stellen, ein Zusatzeintrag dort gehört dazu.
assert merged(({"k1": 5, "k2": 9}, [(["k1", "k2"], 5, "verworfen", "a")]),
              ({"k3": 1}, [(["k3"], 1, "verworfen", "c"), (["k3"], 9, "offen", "b")])) == [
    (9, "offen", ["k1", "k2", "k3"]), (1, "verworfen", ["k3"])]
# Zwei Pakete finden eine Stelle, die kein Kandidat ist; die Nachbarzeile bleibt ein eigener Fund.
assert merged(({"k1": 1}, [(["k1"], 1, "offen", "a"), (["k1"], 7, "bedingt", "b"), (["k1"], 8, "offen", "b")]),
              ({"k2": 2}, [(["k2"], 2, "offen", "c"), (["k2"], 7, "erledigt", "d")])) == [
    (1, "offen", ["k1"]), (7, "bedingt", ["k1", "k2"]), (8, "offen", ["k1"]), (2, "offen", ["k2"])]
# Ein Zusatzeintrag verbindet getrennte Funde nicht; unbrauchbare Kandidatenangaben stören nicht.
assert merged(({"k1": 5, "k2": 5}, [(["k1"], 5, "bedingt", "a"), (["k2"], 5, "verworfen", "b")]),
              ({"k3": [1]}, [(["k3"], 1, "erledigt", "c"), (["k3"], 5, "offen", "c")])) == [
    (5, "offen", ["k1", "k3"]), (5, "verworfen", ["k2"]), (1, "erledigt", ["k3"])]

print("OK: Schreibstellen gemeinsamer Senken und Grenze der Widerspruchsfrage")
