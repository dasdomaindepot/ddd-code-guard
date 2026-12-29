"""Gemeinsame Senken: Die Suche nennt jede Schreibstelle, die Gegenprüfung prüft jeden Weg.

Das erfundene Beispielprojekt gibt Meldungen im Layout ungeschützt aus. Zwei Stellen füllen
sie mit fremden Werten: eine mit Zeilen einer importierten Datei, eine mit einem
gespeicherten Namen. Geprüft werden die Aufträge samt Referenzen und der Weg bis zum Report.
Wie gut ein echtes Modell die Aufträge befolgt, kann dieser Test nicht zeigen.
"""
import importlib.machinery
import itertools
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


def judged(*packets):
    """Baut geprüfte Pakete: je Paket (Kandidaten als {ID: Zeile}, Urteile als (IDs, Zeile, Status, Name, Abweichungen))."""
    checked = []
    for places, verdicts in packets:
        entries = [{"kandidat_id": name, "datei": "a.php", "zeile": line} for name, line in places.items()]
        items = [{"kandidaten": ids, "datei": "a.php", "zeile": line, "fehlerklasse": "xss", "symbol": symbol,
                  "status": status, "beschreibung": "Meldung",
                  **({} if status == "bedingt" else {"severity": "LOW" if status == "offen" else "ungeprüft"}),
                  **(changes[0] if changes else {})}
                 for ids, line, status, symbol, *changes in verdicts]
        checked.append((entries, [{**item, "fingerabdruck": audit.fingerprint_of(item)} for item in items]))
    return audit.merge_verdicts(checked)[0]


def merged(*packets):
    return [(item["zeile"], item["status"], item["kandidaten"]) for item in judged(*packets)]


class Store:
    """Legt zusammengeführte Urteile über mehrere Läufe in Report und Fundspeicher eines Projekts ab."""

    def __init__(self, root):
        self.root = Path(root)
        for name in ("docs/.guard/security-audit", "docs/security"):
            (self.root / name).mkdir(parents=True)
        for name in ("a.php", "b.php"):
            (self.root / name).write_text("".join(f"zeile_{number}();\n" for number in range(1, 21)))

    def run(self, *packets):
        audit.write_results(self.root, judged(*packets))
        self.report = (self.root / "docs/quality-report.md").read_text()
        text = (self.root / "docs/security/findings.jsonl").read_text()
        self.items = [json.loads(line) for line in text.splitlines()]
        return sorted((item["datei"], item["zeile"], item["status"]) for item in self.items)


problems = []


def check(name, actual, expected):
    if actual != expected:
        problems.append(f"{name}:\n  ist  {actual}\n  soll {expected}")


# Zwei eigene Kandidaten eines Pakets hat ein Aufruf bewusst getrennt, auch an derselben Zeile.
assert merged(({"k1": 5, "k2": 5}, [(["k1"], 5, "offen", "a"), (["k2"], 5, "verworfen", "a")])) == [
    (5, "offen", ["k1"]), (5, "verworfen", ["k2"])]
# Dieselbe Stelle steht unerkannt doppelt in der Suche: ein Fund, sofern auch der Name gleich ist.
assert merged(({"k1": 5}, [(["k1"], 5, "verworfen", "a")]), ({"k2": 5}, [(["k2"], 5, "offen", "A()")])) == [
    (5, "offen", ["k1", "k2"])]
assert len(merged(({"k1": 5}, [(["k1"], 5, "offen", "a")]), ({"k2": 5}, [(["k2"], 5, "offen", "b")]))) == 2
# Das Urteil einer Gruppe steht im Fund nur für seine eigene Zeile, andere Stellen bleiben eigene Funde.
check("Gruppe und eine Zusatzstelle", merged(
    ({"k1": 5, "k2": 9}, [(["k1", "k2"], 5, "verworfen", "a")]),
    ({"k3": 1}, [(["k3"], 1, "verworfen", "c"), (["k3"], 9, "offen", "b")])),
    [(5, "verworfen", ["k1", "k2"]), (1, "verworfen", ["k3"]), (9, "offen", ["k3"])])
# Zwei Pakete finden eine Stelle, die kein Kandidat ist; die Nachbarzeile bleibt ein eigener Fund.
assert merged(({"k1": 1}, [(["k1"], 1, "offen", "a"), (["k1"], 7, "bedingt", "b"), (["k1"], 8, "offen", "b")]),
              ({"k2": 2}, [(["k2"], 2, "offen", "c"), (["k2"], 7, "erledigt", "d")])) == [
    (1, "offen", ["k1"]), (7, "bedingt", ["k1", "k2"]), (8, "offen", ["k1"]), (2, "offen", ["k2"])]
# Unterscheidet ein Paket zwei Namen, passt ein dritter zu keinem; unbrauchbare Kandidatenangaben stören nicht.
check("Dritter Name neben zwei Kandidaten", merged(
    ({"k1": 5, "k2": 5}, [(["k1"], 5, "bedingt", "a"), (["k2"], 5, "verworfen", "b")]),
    ({"k3": [1]}, [(["k3"], 1, "erledigt", "c"), (["k3"], 5, "offen", "c")])),
    [(5, "bedingt", ["k1"]), (5, "verworfen", ["k2"]), (1, "erledigt", ["k3"]), (5, "offen", ["k3"])])

with tempfile.TemporaryDirectory() as directory:
    base = Path(directory)

    # Eine Gruppe mit drei Zeilen, zwei davon meldet das andere Paket offen: Beide Stellen bleiben erhalten.
    for status in ("verworfen", "bedingt", "offen"):
        store = Store(base / f"gruppe-{status}")
        group = {"offene_voraussetzung": "Herkunft"} if status == "bedingt" else {}
        packets = (({"k1": 5, "k2": 9, "k3": 13}, [(["k1", "k2", "k3"], 5, status, "a", group)]),
                   ({"k4": 1}, [(["k4"], 1, "verworfen", "c"), (["k4"], 9, "offen", "b", {"stelle": "k2"}),
                                (["k4"], 13, "offen", "b", {"stelle": "k3"})]))
        for attempt in ("erster", "zweiter"):
            check(f"Gruppe {status}, {attempt} Lauf", store.run(*packets), [
                ("a.php", 1, "verworfen"), ("a.php", 5, status), ("a.php", 9, "offen"), ("a.php", 13, "offen")])
            check(f"Gruppe {status}, Report", [f"| LOW | a.php:{line} |" in store.report for line in (9, 13)], [True, True])
    # Dasselbe mit zwei Dateien, auch bei gleicher Zeile und wenn die genannte Stelle nicht passt.
    store = Store(base / "dateien")
    check("Gruppe über zwei Dateien", store.run(
        ({"k1": 5, "k2": 9}, [(["k1", "k2"], 5, "verworfen", "a")]),
        ({"k4": 1}, [(["k4"], 1, "verworfen", "c"), (["k4"], 9, "offen", "b"),
                     (["k4"], 9, "offen", "b", {"datei": "b.php", "stelle": "k2"}),
                     (["k4"], 5, "offen", "b", {"datei": "b.php", "stelle": "k1"})])),
        [("a.php", 1, "verworfen"), ("a.php", 5, "verworfen"), ("a.php", 9, "offen"),
         ("b.php", 5, "offen"), ("b.php", 9, "offen")])
    check("Report über zwei Dateien", [f"| LOW | {place} |" in store.report for place in ("a.php:9", "b.php:5", "b.php:9")],
          [True] * 3)

    # Wechselnde Urteile zu einer Stelle, die beide Pakete verschieden benennen: ein Eintrag mit festem Wert.
    def pair(first, second, names=("a", "b"), changes=()):
        return (({"k1": 5}, [(["k1"], 5, first, names[0])]),
                ({"k2": 1}, [(["k2"], 1, "verworfen", "c"), (["k2"], 5, second, names[1], *changes)]))

    def value(symbol, kind="xss"):
        return audit.fingerprint_of({"datei": "a.php", "fehlerklasse": kind, "symbol": symbol})

    def entries(store):
        return [(item["fingerabdruck"], item["status"]) for item in store.items if item["zeile"] == 5]

    rejected_twice = ("verworfen", "verworfen")
    # Nennt der erste Lauf nur einen der Namen offen, heißt der Eintrag so. Der andere wird kein Alias.
    for first, own, new in ((("offen", "verworfen"), "a", "b"), (("verworfen", "offen"), "b", "a")):
        store = Store(base / f"wechsel-getrennt-{own}")
        for statuses, expected in (
                (first, {own: "offen"}), (first, {own: "offen"}), (first[::-1], {own: "verworfen", new: "offen"}),
                *((statuses, {own: "verworfen", new: "verworfen"}) for statuses in (rejected_twice, first, first[::-1]))):
            store.run(*pair(*statuses))
            check(f"Wechsel nach {first}: {statuses}", entries(store),
                  [(value(name), status) for name, status in expected.items()])
    # Nennt der erste Lauf beide Namen offen, bleibt es bei einem Eintrag.
    for first in (("offen", "verworfen"), ("verworfen", "offen")):
        store = Store(base / f"wechsel-{first[0]}")
        # Bei gleichem Status bestimmt der eigene Kandidat den Wert.
        for statuses, names, expected in (
                (("offen", "offen"), "ab", {"a": "offen"}),
                (first, "ab", {"a": "offen"}), (first[::-1], "ab", {"a": "offen"}),
                (rejected_twice, "ab", {"a": "verworfen"}),
                # Beide Namen sind bekannt: Die Verwerfung gilt weiter, egal welcher Name wieder offen heißt.
                (("verworfen", "offen"), "ab", {"a": "verworfen"}),
                (("offen", "verworfen"), "ba", {"a": "verworfen"}),
                (rejected_twice, "ab", {"a": "verworfen"}),
                # Zwei neue Namen werden zusammen ein eigener Eintrag mit dem Namen des offenen Urteils.
                (("verworfen", "offen"), ("neu", "anders"), {"a": "verworfen", "anders": "offen"}),
                (("offen", "verworfen"), "ab", {"a": "verworfen", "anders": "offen"})):
            store.run(*pair(*statuses, names))
            check(f"Wechsel nach {first}: {statuses} {names}", entries(store),
                  [(value(name), status) for name, status in expected.items()])
        check("Report nennt den erneut gemeldeten Fund",
              f"- {value('a')}: bleibt verworfen, in diesem Lauf als offen gemeldet (a.php:5)" in store.report, True)
    # Ein verworfener Altbestand bleibt unverändert, ein offenes Urteil mit anderem Namen steht daneben. Heißt
    # das offene Urteil wie der Altbestand, gilt dessen Verwerfung, und der verworfene Name wird sein Alias.
    for name, expected, learned in (("a", {"a": "verworfen", "b": "offen"}, {}),
                                    ("b", {"b": "verworfen"}, {"aliasse": [value("a")]})):
        store = Store(base / f"altbestand-{name}")
        old = {"status": "verworfen", "datei": "a.php", "zeile": 5, "fehlerklasse": "xss", "symbol": name,
               "beschreibung": "Alt", "begründung": "geprüft"}
        old["fingerabdruck"] = audit.fingerprint_of(old)
        (store.root / "docs/security/findings.jsonl").write_text(json.dumps(old) + "\n")
        store.run(*pair("verworfen", "offen"))
        check(f"Altbestand {name}", [item for item in store.items if item["fingerabdruck"] == value(name)],
              [{**old, **learned}])
        check(f"Altbestand {name}, Einträge", entries(store), [(value(key), status) for key, status in expected.items()])
        check(f"Altbestand {name}, Report", f"- {value('b')}: bleibt verworfen" in store.report, name == "b")

    # Ein gespeicherter Eintrag verdeckt keinen Fund mit anderem Namen, egal ob ihn ein Paket allein
    # meldet oder ob ein anderes Paket dieselbe Stelle unter dem gespeicherten Namen verwirft.
    high = {"severity": "HIGH", "beschreibung": "Anderer Fehler"}
    alone = (({"k1": 5}, [(["k1"], 5, "offen", "b", high)]),)
    for status in ("verworfen", "offen"):
        for case, second in (("allein", alone), ("neben a", pair("verworfen", "offen", changes=[high])),
                             ("neben offenem a", pair("offen", "offen", changes=[high]))):
            for shifted in (False, True):
                name = f"Verdeckt {status} {case} {'verschoben' if shifted else 'unverändert'}"
                store = Store(base / name)
                if shifted:  # Zeile 4 und 5 sind textgleich; danach steht die frühere Zeile 4 auf Zeile 5.
                    (store.root / "a.php").write_text("oben();\n" * 3 + "gleich();\n" * 2)
                store.run(({"k1": 5}, [(["k1"], 5, status, "a")]))
                if shifted:
                    (store.root / "a.php").write_text("neu();\n" + "oben();\n" * 3 + "gleich();\n" * 2)
                for attempt in (1, 2):
                    store.run(*second)
                    found = [(item["status"], item["severity"], item["beschreibung"]) for item in store.items
                             if item["fingerabdruck"] == value("b")]
                    check(f"{name}, Lauf {attempt}", found, [("offen", "HIGH", "Anderer Fehler")])
                    check(f"{name}, Lauf {attempt}, Report",
                          (f"| {value('b')} | HIGH | a.php:5 |" in store.report, "**Verdikt:** RED" in store.report,
                           len(entries(store))), (True, True, 2))
    # Ist b mit geringerer Schwere gespeichert und a neu, bleibt das strengere Urteil als weiterer Eintrag sichtbar.
    store = Store(base / "strenger")
    store.run(({"k1": 5}, [(["k1"], 5, "offen", "b")]))
    store.run(*pair("verworfen", "offen", changes=[high]))
    check("Strengeres Urteil", ([(item["symbol"], item["severity"]) for item in store.items if item["zeile"] == 5],
                                "**Verdikt:** RED" in store.report), ([("b", "LOW"), ("b", "HIGH")], True))
    # Dasselbe für einen bedingten Fund neben einer gespeicherten Verwerfung.
    store = Store(base / "verdeckt-bedingt")
    store.run(({"k1": 5}, [(["k1"], 5, "verworfen", "a")]))
    store.run(*pair("verworfen", "bedingt", changes=[{"offene_voraussetzung": "Herkunft"}]))
    check("Verdeckt bedingt", entries(store), [(value("a"), "verworfen"), (value("b"), "bedingt")])
    check("Hilfsfelder", [key for item in store.items for key in ("urteile", "kandidaten", "stelle", "zeilenkennung",
                                                                  "weitere_fehlerklassen") if key in item], [])

    # Ein Paket nennt an einer Zeile zwei Namen derselben Klasse: zwei Funde, auch neben einem anderen Paket.
    def described(findings):
        return sorted((item["symbol"], item["status"], item["beschreibung"]) for item in findings if item["zeile"] == 7)

    def extra(name, *changes):
        return (["k1"], 7, "offen", name, {"beschreibung": f"Fehler {name}", **(changes[0] if changes else {})})

    own = (["k1"], 1, "verworfen", "x")
    both_names = [("b", "offen", "Fehler b"), ("c", "offen", "Fehler c")]
    for names in ("bc", "cb"):
        single = ({"k1": 1}, [own, *map(extra, names)])
        check(f"Zwei Namen {names}", described(judged(single)), both_names)
        store = Store(base / f"namen-{names}")
        store.run(single)
        check(f"Zwei Namen {names}, Fundspeicher", described(store.items), both_names)
        # Das andere Paket nennt einen der beiden Namen oder einen dritten.
        for other_name, expected in (("c", [both_names[0], ("c", "offen", "Fehler c")]),
                                     ("d", sorted([("d", "verworfen", "Meldung"), *both_names]))):
            check(f"Zwei Namen {names} neben {other_name}", described(judged(
                ({"k2": 7}, [(["k2"], 7, "verworfen", other_name)]), single)), expected)
        # Nur der Eintrag mit der Kennung der Stelle gehört zum Kandidaten, der andere ist ein eigener Fund.
        check(f"Zwei Namen {names}, einer mit Kennung", described(judged(
            ({"k2": 7}, [(["k2"], 7, "verworfen", "d")]),
            ({"k1": 1}, [own, *(extra(name, {"stelle": "k2"} if name == "b" else {}) for name in names)]))),
            both_names)
    # Unterscheidet irgendein Paket den Namen der Zielgruppe von einem weiteren, geht ein dritter Name dort
    # nicht auf. Das gilt in jeder Reihenfolge der Pakete, sonst verdrängt er eine der Beschreibungen.
    def packet(number, *names, candidate=None, **changes):
        """Paket mit Zusatzeinträgen an Zeile 7; "candidate" nennt den Namen, der dort eigener Kandidat ist."""
        rest, spot = f"r{number}", f"s{number}"
        return ({rest: number, **({spot: 7} if candidate else {})},
                [([rest], number, "verworfen", "x"),
                 *(([spot if name == candidate else rest], 7, "offen", name,
                    {"beschreibung": f"Fehler {name}", **changes}) for name in names)])

    three = [*both_names, ("d", "offen", "Fehler d")]
    third = packet(2, "d", severity="HIGH")
    for case, packets, expected in (
            ("Kandidat und Zusatzeintrag", (packet(1, "b", "c", candidate="b"), third), three),
            ("zwei Zusatzeinträge", (packet(1, "b", "c"), third), three),
            ("drittes Paket trennt b und c", (packet(1, "b", candidate="b"), third, packet(3, "b", "c")), three),
            ("drittes Paket trennt d und c", (packet(1, "b", candidate="b"), third, packet(3, "d", "c")), three),
            ("Kandidaten zweier Pakete", (packet(1, "b", candidate="b"), third, packet(3, "c", candidate="c")), three),
            # Die Kennung der Stelle ordnet eindeutig zu, c bleibt ein eigener Fund.
            ("mit Kennung", (packet(1, "b", "c", candidate="b"), packet(2, "d", severity="HIGH", stelle="s1")),
             [("b", "offen", "Fehler d"), ("c", "offen", "Fehler c")]),
            # Nennt jedes Paket nur einen Namen, ist es weiterhin ein Fund mit dem strengsten Urteil.
            ("je Paket ein Name", (packet(1, "b", candidate="b"), third, packet(3, "c")), [("b", "offen", "Fehler d")])):
        for number, ordered in enumerate(itertools.permutations(packets), 1):
            check(f"Dritter Name, {case}, Reihenfolge {number}", described(judged(*ordered)), expected)
            store = Store(base / f"dritter-{case}-{number}")
            for attempt in (1, 2):
                store.run(*ordered)
                check(f"Dritter Name, {case}, Reihenfolge {number}, Fundspeicher {attempt}", described(store.items), expected)
            check(f"Dritter Name, {case}, Reihenfolge {number}, Report",
                  (store.report.count("| a.php:7 |"), "| HIGH | a.php:7 |" in store.report), (len(expected), True))

    # Ist a offen oder bedingt gespeichert und verwirft ein Paket a, schließt das nur a. Ein neues b bekommt
    # auch mit gleicher oder geringerer Schwere einen eigenen Eintrag mit eigenem Text.
    text = {"beschreibung": "Neu"}
    for status, change in (("offen", {**text, "severity": "HIGH"}), ("offen", {**text, "severity": "LOW"}),
                           ("bedingt", {**text, "offene_voraussetzung": "Herkunft"})):
        store = Store(base / f"grenze-{status}-{change.get('severity')}")
        store.run(({"k1": 5}, [(["k1"], 5, "offen", "a", {"severity": "HIGH"})]))
        store.run(*pair("verworfen", status, changes=[change]))
        check(f"Grenze {status} {change.get('severity')}",
              [(item["symbol"], item["status"], item.get("severity"), item["beschreibung"])
               for item in store.items if item["zeile"] == 5],
              [("a", "verworfen", None, "Meldung"), ("b", status, change.get("severity"), "Neu")])
    for status, change in (("bedingt", {**text, "offene_voraussetzung": "Herkunft"}), ("offen", text)):
        store = Store(base / f"grenze-aus-bedingt-{status}")
        store.run(({"k1": 5}, [(["k1"], 5, "bedingt", "a", {"offene_voraussetzung": "Rolle"})]))
        store.run(*pair("verworfen", status, changes=[change]))
        check(f"Grenze aus bedingt, {status}", [(item["symbol"], item["status"], item["beschreibung"])
                                                for item in store.items if item["zeile"] == 5],
              [("a", "verworfen", "Meldung"), ("b", status, "Neu")])
    # Dasselbe, wenn b als eigener Kandidat zuerst steht.
    def reversed_pair(status, change, other=("verworfen", {"beschreibung": "Geprüft"}), line=5):
        return (({"k1": line}, [(["k1"], line, status, "b", {**text, **change})]),
                ({"k2": 1}, [(["k2"], 1, "verworfen", "c"), (["k2"], line, other[0], "a", other[1])]))

    def texts(store):
        return [(item["symbol"], item["zeile"], item["status"], item.get("severity"), item["beschreibung"])
                for item in store.items if item["symbol"] in ("a", "b")]

    for before, saved in (("offen", {"severity": "HIGH"}), ("bedingt", {"offene_voraussetzung": "Rolle"})):
        for status, change in (("offen", {"severity": "HIGH"}), ("offen", {"severity": "LOW"}),
                               ("bedingt", {"offene_voraussetzung": "Herkunft"})):
            name = f"Grenze umgekehrt, a {before}, b {status} {change.get('severity')}"
            store = Store(base / name)
            store.run(({"k1": 5}, [(["k1"], 5, before, "a", saved)]))
            for attempt in (1, 2):
                store.run(*reversed_pair(status, change))
                check(f"{name}, Lauf {attempt}", texts(store), [
                    ("a", 5, "verworfen", None, "Geprüft"), ("b", 5, status, change.get("severity"), "Neu")])
    # Auf anderer Zeile schließt die Verwerfung a ebenso. Ein strengeres Urteil zu a steht neben dem Eintrag a.
    for case, packets, expected in (
            ("andere Zeile", reversed_pair("offen", {"severity": "LOW"}, line=6),
             [("a", 6, "verworfen", None, "Geprüft"), ("b", 6, "offen", "LOW", "Neu")]),
            ("strengeres a", reversed_pair("offen", {"severity": "LOW"},
                                           ("offen", {"severity": "HIGH", "beschreibung": "Schwerer"})),
             [("a", 5, "offen", "HIGH", "Schwerer"), ("a", 5, "offen", "MEDIUM", "Meldung"),
              ("b", 5, "offen", "LOW", "Neu")])):
        store = Store(base / f"grenze-umgekehrt-{case}")
        store.run(({"k1": 5}, [(["k1"], 5, "offen", "a", {"severity": "MEDIUM"})]))
        store.run(*packets)
        check(f"Grenze umgekehrt, {case}", sorted(texts(store), key=str), expected)
    # Bekannte Namen einer Stelle: Was ein Lauf zu einem Eintrag zusammengeführt hat, bleibt ein Eintrag.
    def lone(*verdicts):
        """Ein Paket, in dem jedes Urteil (Zeile, Status, Name, Abweichungen) einen eigenen Kandidaten hat."""
        return ({f"k{number}": item[0] for number, item in enumerate(verdicts)},
                [([f"k{number}"], *item) for number, item in enumerate(verdicts)])

    def brief(store):
        return [(item["symbol"], item["zeile"], item["status"], item.get("severity")) for item in store.items
                if item["symbol"] != "c"]

    def serious(text):
        return {"severity": "HIGH", "beschreibung": text}

    for number, ordered in enumerate(itertools.permutations(
            (lone((5, "verworfen", "a")), *(({f"r{name}": line}, [([f"r{name}"], line, "verworfen", "c"),
                                                                ([f"r{name}"], 5, "verworfen", name)])
                                            for name, line in (("b", 1), ("d", 2)))))):
        store = Store(base / f"bekannt-{number}")
        store.run(*ordered)
        check(f"Bekannte Namen {number}, Aliasse", [item.get("aliasse") for item in store.items if item["zeile"] == 5],
              [[value(name) for name in dict.fromkeys(
                  verdict[3] for _, verdicts in ordered for verdict in verdicts) if name not in "ac"]])
        for name in "bdab":
            store.run(lone((5, "offen", name, serious("Wieder gemeldet"))))
            check(f"Bekannte Namen {number}, danach {name}", (entries(store), f"- {value('a')}: bleibt verworfen" in store.report,
                                                             # Die Schwere beim Abschluss ist hier unbekannt.
                                                             "**Verdikt:** YELLOW" in store.report),
                  ([(value("a"), "verworfen")], True, True))
    # Auch nach einer gemeinsamen offenen Meldung: b führt a fort, schließt es, und die Verwerfung bleibt.
    store = Store(base / "bekannt-offen")
    store.run(*pair("offen", "offen"))
    for status, expected in (("offen", ("a", 5, "offen", "LOW")), ("verworfen", ("a", 6, "verworfen", None)),
                             ("offen", ("a", 6, "verworfen", None))):
        store.run(lone((6, status, "b")))
        check(f"Bekannter Name {status}, danach {expected[2]}", brief(store), [expected])
    # Ein Lauf führt „a offen“ oder „a bedingt“ mit einem schwächeren Urteil zu b zusammen: b wird kein Alias, und
    # auch der Eintrag heißt nicht b. Nennt der nächste Lauf nur b, bleibt a mit eigenem Text stehen.
    def beside(first, second):
        """Zwei Pakete beurteilen Zeile 5 als (Status, Name, Abweichungen); dem ersten gehört der Kandidat."""
        return (({"k1": 5}, [(["k1"], 5, *first)]), ({"k2": 1}, [(["k2"], 1, "verworfen", "c"), (["k2"], 5, *second)]))

    own_text = {"beschreibung": "Eigener Text"}
    for (status, change), weaker, existing, swapped, turned, line in itertools.product(
            (("offen", {**own_text, "severity": "HIGH"}), ("bedingt", {**own_text, "offene_voraussetzung": "Rolle"})),
            ("verworfen", "erledigt", "bedingt"), (False, True), (False, True), (False, True), (5, 6)):
        if weaker == status or weaker == "bedingt" and existing:
            continue  # Neben einem gespeicherten a bekommt ein bedingtes b schon im selben Lauf einen Eintrag.
        name = f"Schwächeres b, a {status}, b {weaker}, {existing=} {swapped=} {turned=} {line=}"
        store = Store(base / name)
        if existing:
            store.run(lone((5, status, "a", change)))
        other = {"beschreibung": "Anderer Text", **({"offene_voraussetzung": "Herkunft"} if weaker == "bedingt" else {})}
        packets = [(status, "a", change), (weaker, "b", other)]
        packets = beside(*(packets[::-1] if swapped else packets))
        store.run(*(packets[::-1] if turned else packets))
        for attempt in (0, 1, 2):
            if attempt:
                store.run(lone((line, weaker, "b", other)))
            check(f"{name}, Lauf {attempt}", ([
                (item["symbol"], item["zeile"], item["status"], item.get("severity"), item["beschreibung"], "aliasse" in item)
                for item in store.items if item["symbol"] != "c"], "**Verdikt:** RED" in store.report),
                ([("a", 5, status, change.get("severity"), "Eigener Text", False),
                  *([("b", line, weaker, None if weaker == "bedingt" else "ungeprüft", "Anderer Text", False)]
                    if attempt else [])], status == "offen"))
    # Aliasse vergibt nur das Script, eine Angabe des Agenten zählt nicht.
    check("Alias vom Agenten", audit.normalize_finding({"aliasse": [value("b")], "symbol": "a"}), {"symbol": "a"})
    # Ein bekannter Name verdeckt trotzdem keine höhere Schwere.
    store = Store(base / "bekannt-schwerer")
    store.run(*pair("offen", "offen"))
    for attempt in (1, 2):
        store.run(lone((5, "offen", "b", serious("Schwerer"))))
        check(f"Bekannter Name, höhere Schwere {attempt}", (brief(store), "**Verdikt:** RED" in store.report),
              ([("a", 5, "offen", "LOW"), ("b", 5, "offen", "HIGH")], True))
    # Zwei Funde des Laufs beanspruchen b, oder b hat schon einen eigenen Eintrag: Dann wird b nirgends Alias.
    store = Store(base / "alias-mehrdeutig")
    store.run(*pair("verworfen", "verworfen"), lone((9, "verworfen", "b")))
    check("Mehrdeutiger Alias", [item["symbol"] for item in store.items if "aliasse" in item], [])

    # Der Report nennt jeden Eintrag, den dieser Lauf schließt, auch über einen Alias, und nur in diesem Lauf.
    def closures(report):
        return report.partition("## In diesem Lauf geschlossene Funde\n\n")[2].partition("\n\n")[0].splitlines()

    secret = {"beschreibung": "Vertraulicher Text", "begründung": "Vertraulicher Grund"}
    for (before, change, shown), after, line, name in itertools.product(
            (("offen", {"severity": "HIGH"}, "offen, Schwere HIGH"), ("offen", {"severity": "LOW"}, "offen, Schwere LOW"),
             ("bedingt", {"offene_voraussetzung": "Rolle"}, "bedingt, ohne Schwere")),
            ("verworfen", "erledigt"), (5, 9), "ab"):
        case = f"Geschlossen {shown}, {after}, Zeile {line}, Name {name}"
        store = Store(base / case)
        store.run(*beside(*((before, symbol, {**secret, **change}) for symbol in "ab")))
        check(f"{case}, vorher", closures(store.report), ["- keine"])
        for expected in ([f"- {value('a')}: vorher {shown} (a.php:5), jetzt {after} (a.php:{line})"], ["- keine"]):
            store.run(lone((line, after, name, secret)))
            check(case, (closures(store.report), "**Verdikt:** GREEN" in store.report, "Vertraulich" in store.report),
                  (expected, True, False))
            # Den Stand davor behält der Eintrag, damit ihn auch ein späterer Lauf noch nennen kann.
            check(f"{case}, Stand davor", [item.get("vor_abschluss") for item in store.items if item["fingerabdruck"] == value("a")],
                  [{"status": before, **({"severity": change["severity"]} if "severity" in change else {}), "datei": "a.php", "zeile": 5}])
        # Meldet ein Lauf den geschlossenen Eintrag erneut oder mit anderem Abschluss, ändert sich nichts.
        for status in ("offen", "verworfen", "erledigt"):
            store.run(lone((line, status, name)))
            check(f"{case}, danach {status}", closures(store.report), ["- keine"])
    # Andere Wechsel sind keine Schließung, und das Verdikt hängt weiter nur an den übrigen Einträgen.
    store = Store(base / "geschlossen-andere-wechsel")
    for status, change in (("offen", {}), ("bedingt", {"offene_voraussetzung": "Rolle"}), ("offen", {})):
        store.run(lone((5, status, "a", change), (7, "offen", "d", {"severity": "HIGH"})))
        check(f"Wechsel auf {status}", closures(store.report), ["- keine"])
    store.run(lone((5, "verworfen", "a"), (9, "verworfen", "neu")))
    check("Geschlossen neben offenem Fund", (closures(store.report), "**Verdikt:** RED" in store.report),
          ([f"- {value('a')}: vorher offen, Schwere LOW (a.php:5), jetzt verworfen (a.php:5)"], True))

    # Von Hand wieder geöffnet: Der frühere Stand gilt nicht mehr. Angaben des Agenten zählen nie.
    (store.root / "docs/security/findings.jsonl").write_text("".join(json.dumps(
        {**item, "status": "offen", "severity": "LOW"} if item["symbol"] == "a" else item) + "\n" for item in store.items))
    store.run(lone((9, "verworfen", "neu")))
    check("Von Hand geöffnet", [item["symbol"] for item in store.items if "vor_abschluss" in item], [])
    check("Stand davor vom Agenten", audit.normalize_finding({"vor_abschluss": {"status": "offen"}, "symbol": "a"}), {"symbol": "a"})

    # Meldet ein Lauf einen abgeschlossenen Eintrag wieder offen, auf anderer Zeile oder schwerer als beim Abschluss,
    # ist das Verdikt nicht GREEN, und der Report nennt den Grund. Der Fundspeicher bleibt Byte für Byte gleich.
    def reopened(report):
        return report.partition("## Erneut gemeldete abgeschlossene Funde\n\n")[2].partition("\n\n")[0].splitlines()

    def colour(report):
        return report.partition("**Verdikt:** ")[2].partition("\n")[0]

    def reopen(case, store, packets, expected, verdict):
        target = store.root / "docs/security/findings.jsonl"
        before = target.read_bytes()
        for attempt in (1, 2):
            store.run(*packets)
            check(f"{case}, Lauf {attempt}", (colour(store.report), reopened(store.report), target.read_bytes() == before,
                                              "Vertraulich" in store.report), (verdict, expected, True, False))

    ranks = ("LOW", "MEDIUM", "HIGH", "BLOCKER")
    for way, status, saved, (line, name), severity in itertools.product(
            ("direkt", "erst offen"), ("verworfen", "erledigt"), (*ranks, None), ((5, "a"), (5, "b"), (9, "a"), (4, "b")), ranks):
        case = f"Wieder offen, {way} {status} {saved}, Zeile {line} {name} {severity}"
        store = Store(base / case)
        if way == "erst offen":  # Ohne Schwere gespeichert war der Eintrag vorher bedingt.
            before = ("offen", {"severity": saved}) if saved else ("bedingt", {"offene_voraussetzung": "Rolle"})
            store.run(*beside(*((before[0], symbol, {**secret, **before[1]}) for symbol in "ab")))
        # Eine Schwere des abschließenden Urteils zählt nur, wenn der Eintrag vorher nicht gespeichert war.
        closing = {**secret, "severity": saved if way == "direkt" else "BLOCKER"}
        store.run(*beside(*((status, symbol, closing) for symbol in "ab")))
        check(f"{case}, vorher", (colour(store.report), reopened(store.report)), ("GREEN", []))
        reasons = [*(["andere Zeile als beim Abschluss (a.php:5)"] if line != 5 else []),
                   *(["Schwere beim Abschluss unbekannt"] if not saved else
                     [f"höhere Schwere als beim Abschluss ({saved})"] if ranks.index(severity) > ranks.index(saved) else [])]
        reopen(case, store, [lone((line, "offen", name, {**secret, "severity": severity}))], [
            f"- {value('a')}: bleibt {status}, in diesem Lauf als offen gemeldet (a.php:{line}), Schwere {severity}"
            + (f"; Verdikt mindestens YELLOW: {', '.join(reasons)}" if reasons else "")], "YELLOW" if reasons else "GREEN")
    # Ein übriger offener Fund bestimmt weiter das Verdikt, ein bedingter Fund löst keine Warnung aus.
    store = Store(base / "wieder-offen-neben-rot")
    store.run(lone((5, "verworfen", "a", {"severity": "LOW"}), (7, "offen", "d", {"severity": "HIGH"})))
    reopen("Wieder offen neben HIGH", store, [lone((9, "offen", "a"))], [
        f"- {value('a')}: bleibt verworfen, in diesem Lauf als offen gemeldet (a.php:9), Schwere LOW; "
        "Verdikt mindestens YELLOW: andere Zeile als beim Abschluss (a.php:5)"], "RED")
    store = Store(base / "wieder-bedingt")
    store.run(lone((5, "verworfen", "a", {"severity": "LOW"})))
    reopen("Wieder bedingt", store, [lone((9, "bedingt", "a", {"offene_voraussetzung": "Rolle"}))], [
        f"- {value('a')}: bleibt verworfen, in diesem Lauf als bedingt gemeldet (a.php:9)"], "GREEN")
    # Alte abgeschlossene Einträge dürfen ohne Zeile und mit beliebiger Schwere gespeichert sein.
    store = Store(base / "wieder-offen-altbestand")
    (store.root / "docs/security/findings.jsonl").write_text(json.dumps(
        {"fingerabdruck": value("a"), "status": "erledigt", "datei": "a.php", "zeile": None, "severity": ["HIGH"]}) + "\n")
    reopen("Wieder offen, Altbestand", store, [lone((5, "offen", "a"))], [
        f"- {value('a')}: bleibt erledigt, in diesem Lauf als offen gemeldet (a.php:5), Schwere LOW; "
        "Verdikt mindestens YELLOW: Zeile beim Abschluss unbekannt, Schwere beim Abschluss unbekannt"], "YELLOW")
    # Die Schwere beim Abschluss hält nur das Script fest, eine Angabe des Agenten zählt nicht.
    check("Schwere vom Agenten", audit.normalize_finding({"schwere_bei_abschluss": "HIGH", "symbol": "a"}), {"symbol": "a"})

    # Nie gesehener Name an derselben unveränderten Zeile: eigener Eintrag, in jeder Paketreihenfolge.
    for saved, change in (("verworfen", {}), ("offen", {}), ("offen", {"severity": "HIGH"}),
                          ("bedingt", {"offene_voraussetzung": "Rolle"})):
        for status, new in (("offen", serious("Neu")), ("offen", {"severity": "LOW", "beschreibung": "Neu"}),
                            ("bedingt", {"offene_voraussetzung": "Herkunft", "beschreibung": "Neu"})):
            third = ({"k9": 2}, [(["k9"], 2, "verworfen", "c"), (["k9"], 5, "verworfen", "a")])
            cases = [[lone((5, status, "b", new))], *(
                list(ordered) for ordered in itertools.permutations((*pair(saved, status, changes=[new]), third)))]
            for number, packets in enumerate(cases):
                name = f"Neuer Name {saved} {change.get('severity')} {status} {new.get('severity')} {number}"
                store = Store(base / name)
                store.run(lone((5, saved, "a", change)))
                for attempt in (1, 2):
                    store.run(*packets)
                    check(f"{name}, Lauf {attempt}", [(item["status"], item.get("severity"), item["beschreibung"])
                                                      for item in store.items if item["fingerabdruck"] == value("b")],
                          [(status, new.get("severity"), "Neu")])
                    check(f"{name}, Lauf {attempt}, Verdikt", "**Verdikt:** RED" in store.report,
                          "HIGH" in (change.get("severity"), new.get("severity")))

    # Gleicher Name: Höhere Schwere bekommt einen eigenen Eintrag, das Gespeicherte bleibt stehen.
    store = Store(base / "gleich-schwerer")
    store.run(lone((5, "offen", "a")))
    for attempt in (1, 2):
        store.run(lone((5, "offen", "a", serious("Schwerer"))))
        check(f"Gleicher Name, höhere Schwere {attempt}",
              ([(item["severity"], item["beschreibung"]) for item in store.items], "**Verdikt:** RED" in store.report),
              ([("LOW", "Meldung"), ("HIGH", "Schwerer")], True))
    store.run(lone((5, "offen", "a")))
    check("Gleicher Name, wieder geringere Schwere", len(store.items), 2)
    # Mehrere gleichnamige Funde: je Fall gespeicherte Funde, Funde des nächsten Laufs, erwartete Einträge.
    done, still = "verworfen", "offen"
    for case, before, after, expected in (
            ("neuer Fund davor", [(5, still)], [(3, still), (5, still)], [(5, still), (3, still)]),
            ("neuer Fund dahinter", [(5, still)], [(5, still), (9, still)], [(5, still), (9, still)]),
            ("nur der zweite", [(5, still), (9, still)], [(9, done)], [(5, still), (9, still), (9, done)]),
            ("alte Zeile verworfen, neue offen", [(5, still)], [(5, done), (9, still)], [(5, done), (9, still)]),
            ("unverändert", [(5, still), (9, done)], [(5, still), (9, still)], [(5, still), (9, done)]),
            ("getauscht", [(5, still), (9, done)], [(5, done), (9, still)], [(5, done), (9, done), (9, still)]),
            ("verworfen neben neuem", [(5, done)], [(5, still), (9, still)], [(5, done), (5, still), (9, still)]),
            # Textgleiche Zeilen nach einer Verschiebung um eins: Der neue Fund auf Zeile 5 ist der frühere auf 4.
            ("verschoben, beide", [(4, still), (5, done)], [(5, still), (6, done)], [(4, still), (5, done)]),
            ("verschoben, beide offen", [(4, still), (5, done)], [(5, still), (6, still)],
             [(4, still), (5, done), (6, still)]),
            ("verschoben, erster fehlte", [(5, done)], [(5, still), (6, done)], [(5, done), (5, still)]),
            ("verschoben, nur erster verworfen", [(4, done), (5, still)], [(5, done)], [(4, done), (5, still)]),
            ("verschoben, einziger", [(5, still)], [(7, done)], [(7, done)]),
            ("verschoben, alle verworfen", [(5, still), (9, still)], [(6, done), (10, done)], [(6, done), (10, done)])):
        for flipped in (False, True):
            name = f"Gleichnamig, {case}{', Reihenfolge getauscht' if flipped else ''}"
            store = Store(base / name)
            store.run(lone(*((line, status, "a") for line, status in before)))
            following = [(line, status, "a", {"beschreibung": f"Neu {line}"}) for line, status in after]
            store.run(lone(*(following[::-1] if flipped else following)))
            check(name, sorted((item["zeile"], item["status"]) for item in store.items), sorted(expected))
            check(f"{name}, Kennungen", len({item["fingerabdruck"] for item in store.items}), len(expected))
    # Grenze: Meldet ein Lauf statt des einzigen Eintrags nur einen anderen Fund gleichen Namens auf anderer Zeile,
    # überschreibt ein Statuswechsel Status und Text; abgeschlossene Einträge bleiben, auch bei höherer Schwere.
    kinds = {"LOW": ("offen", {"severity": "LOW"}), "HIGH": ("offen", {"severity": "HIGH"}),
             "bedingt": ("bedingt", {"offene_voraussetzung": "Rolle"}), "verworfen": ("verworfen", {}), "erledigt": ("erledigt", {})}
    for old_kind, new_kind in itertools.product(kinds, repeat=2):
        name = f"Anderer Fund, {old_kind} dann {new_kind}"
        (old_status, old_change), (new_status, new_change) = kinds[old_kind], kinds[new_kind]
        store = Store(base / name)
        store.run(lone((5, old_status, "a", {**old_change, "beschreibung": "Alt"})))
        store.run(lone((9, new_status, "a", {**new_change, "beschreibung": "Neu"})))
        kept, taken = (5, old_status, "Alt"), (9, new_status, "Neu")
        closed = old_status in audit.CLOSED
        expected = [kept] if closed or old_status == new_status else [taken]
        if (old_kind, new_kind) == ("LOW", "HIGH"):
            expected = [kept, taken]
        check(name, [(item["zeile"], item["status"], item["beschreibung"]) for item in store.items], expected)
        if closed and new_status == "offen":
            check(f"{name}, Report", f"- {value('a')}: bleibt {old_status}, in diesem Lauf als offen gemeldet" in store.report, True)
    # Mit höherer Schwere wird auf keiner Zeile etwas verdeckt, auch wenn sie nach der Verschiebung verworfen heißt.
    store = Store(base / "verschoben-schwerer")
    store.run(lone((4, "offen", "a"), (5, "verworfen", "a")))
    store.run(lone((5, "offen", "a", serious("Schwerer"))))
    check("Verschoben, höhere Schwere", (brief(store)[-1], "**Verdikt:** RED" in store.report),
          (("a", 5, "offen", "HIGH"), True))

    # Alle Folgen aus drei Läufen mit bis zu zwei Funden: Jeder offene Fund steht mit mindestens seiner Schwere
    # offen im Speicher, außer sein Name war nur verworfen gespeichert; dann nennt ihn der Report.
    options = [None, *((status, change) for status, change in (
        ("offen", {}), ("offen", {"severity": "HIGH"}), ("verworfen", {})))]
    runs = [lone(*((line, choice[0], name, choice[1]) for (line, name), choice in zip(((5, "a"), (6, other_name)), chosen)
                   if choice)) for other_name in "ab" for chosen in itertools.product(options, repeat=2) if any(chosen)]
    levels, lost = {"LOW": 1, "HIGH": 2}, []
    for number, sequence in enumerate(itertools.product(runs, repeat=2)):
        stored = {}
        for packets in (*sequence, sequence[0]):
            findings = audit.assign_fingerprints(judged(packets), stored)
            assert len({item["fingerabdruck"] for item in findings}) == len(findings), sequence
            after = {item["fingerabdruck"]: item for item in audit.merge_findings(stored, findings)}
            for item in findings:
                kept, before = after[item["fingerabdruck"]], stored.get(item["fingerabdruck"])
                names = [old for old in stored.values() if old["symbol"] == item["symbol"]]
                if item["status"] == "offen" and not (
                        levels[kept["severity"]] >= levels[item["severity"]] if kept["status"] == "offen" else
                        before and before["status"] == "verworfen" and (
                            all(old["status"] == "verworfen" for old in names) or before["zeile"] == item["zeile"])):
                    lost.append((sequence, item["symbol"], item["zeile"]))
            stored = after
    check("Verlorene offene Funde", lost[:3], [])

    # Dasselbe mit zusammengeführten Läufen und Aliassen, alle Folgen aus drei Läufen. Ein gespeicherter offener oder
    # bedingter Eintrag verliert Status und Text nur durch ein Urteil unter seinem Namen oder unter einem, den ein
    # früherer Lauf an derselben Zeile neben einem bekannten Namen und mindestens so streng beurteilt hat.
    options = [("offen", {"severity": "HIGH"}), ("bedingt", {"offene_voraussetzung": "Rolle"}), ("verworfen", {})]
    runs = [(lone((line, status, name, {**change, "beschreibung": f"{name} allein"})),) for status, change in options
            for name, line in (("a", 5), ("b", 5), ("b", 6))] + [
        beside(*((status, name, {**change, "beschreibung": f"{name} gemeinsam"}) for name, (status, change) in zip(names, chosen)))
        for names in ("ab", "ba") for chosen in itertools.product(options, repeat=2)]
    results, order, lost, learned = [judged(*packets) for packets in runs], audit.FINDING_STATUS.index, [], 0
    for sequence in itertools.product(range(len(runs)), repeat=3):
        stored, trusted = {}, {}
        for number in sequence:
            verdicts = [item for finding in results[number] for item in finding["urteile"]]
            findings = audit.assign_fingerprints(results[number], stored)
            after = {item["fingerabdruck"]: item for item in audit.merge_findings(stored, findings)}
            for key, before in stored.items():
                changed = [after[key].get(field) != before.get(field) for field in ("status", "severity", "beschreibung")]
                if before["status"] in ("offen", "bedingt") and any(changed) and not any(
                        item["fingerabdruck"] in trusted[key] and item["status"] == after[key]["status"] for item in verdicts):
                    lost.append(("gespeichert", sequence, before["symbol"]))
            # Jedes offene Urteil steht offen im Speicher, außer einer seiner bekannten Namen ist abgeschlossen.
            for finding in findings:
                kept = after[finding["fingerabdruck"]]
                for item in finding["urteile"]:
                    if item["status"] == "offen" and kept["status"] != "offen" and not (
                            finding["fingerabdruck"] in stored and item["fingerabdruck"] in trusted[finding["fingerabdruck"]]):
                        lost.append(("gemeldet", sequence, item["symbol"]))
            if {item["fingerabdruck"] for item in verdicts if item["status"] == "offen"} - {
                    item["fingerabdruck"] for finding in findings for item in finding["urteile"]}:
                lost.append(("ohne Fund", sequence))
            named = {audit.fingerprint_of(entry) for entry in after.values()}
            for key, entry in after.items():
                known = trusted.setdefault(key, {audit.fingerprint_of(entry)})
                # Ein neuer Eintrag trägt einen Namen, den ein Urteil mit seinem Status genannt hat.
                if key not in stored and not any(audit.fingerprint_of(item) == audit.fingerprint_of(entry) and
                                                 item["status"] == entry["status"] for item in verdicts):
                    lost.append(("falsch benannt", sequence, entry["symbol"]))
                for item in verdicts:
                    # Ein Name mit eigenem Eintrag gehört zu keinem anderen.
                    if item["fingerabdruck"] not in named and order(item["status"]) <= order(entry["status"]) and any(
                            other["fingerabdruck"] in known for other in verdicts if other["zeile"] == item["zeile"]):
                        known.add(item["fingerabdruck"])
                if not set(entry.get("aliasse", ())) <= known:
                    lost.append(("fremder Alias", sequence, entry["symbol"]))
                learned += "aliasse" in entry
            stored = after
    check("Verlorene offene Funde bei zusammengeführten Läufen", (lost[:3], learned > 0), ([], True))

    # Bestehende Fundspeicher ohne Aliasse bleiben Byte für Byte gleich, ungültige Aliasse brechen ab.
    store = Store(base / "altbestand-ohne-aliasse")
    target = store.root / "docs/security/findings.jsonl"
    old = [{"fingerabdruck": value(name), "status": status, "datei": "a.php", "zeile": 5, "fehlerklasse": "xss",
            "symbol": name, "beschreibung": "Alt", **extra} for name, status, extra in (
                ("a", "verworfen", {"begründung": "geprüft"}), ("b", "offen", {"severity": "LOW"}),
                ("d", "bedingt", {"offene_voraussetzung": "Rolle"}))]
    old.append({"fingerabdruck": "sha256:" + "0" * 64, "status": "erledigt", "datei": "alt.php", "zeile": 1})
    target.write_text("".join(json.dumps(item, ensure_ascii=False) + "\n" for item in old))
    before = target.read_bytes()
    store.run(lone((5, "offen", "a")))
    check("Altbestand ohne Aliasse", target.read_bytes() == before, True)
    # Zwei schon gespeicherte Namen bleiben zwei Einträge, auch wenn ein Lauf sie zusammenführt.
    store.run(*pair("verworfen", "offen"))
    check("Altbestand, beide gemeldet", (target.read_bytes().startswith(before),
                                         [item["symbol"] for item in store.items[len(old):]]), (True, ["c"]))
    for broken in ("x", [1], ["sha256:kurz"], None):
        target.write_text(json.dumps({**old[0], "aliasse": broken}) + "\n")
        try:
            audit.load_previous(target)
            problems.append(f"Ungültige Aliasse angenommen: {broken}")
        except ValueError as error:
            check(f"Ungültige Aliasse {broken}", str(error), "Ungültiger gespeicherter Fund in findings.jsonl, Zeile 1: aliasse")

    # Ein verworfener Fund einer anderen Stelle verdeckt keinen offenen, auch bei gleichem Namen.
    store = Store(base / "nachbar")
    neighbour = lambda first, second: (({"k1": 5, "k2": 9}, [(["k1"], 5, first, "a"), (["k2"], 9, second, "b")]),
                                       ({"k3": 1}, [(["k3"], 5, "offen", "b")]))
    store.run(*neighbour("offen", "verworfen"))
    check("Nachbar mit gleichem Namen", store.run(*neighbour("verworfen", "verworfen")),
          [("a.php", 5, "offen"), ("a.php", 5, "verworfen"), ("a.php", 9, "verworfen")])

    # Verschieden benannte Klassen derselben Stelle: über die Kennung der Stelle oder ein bekanntes Synonym ein Fund.
    for name, change in (("Kennung", {"fehlerklasse": "ungeschützte Ausgabe", "stelle": "k1"}),
                         ("Synonym", {"fehlerklasse": "Cross-Site Scripting"})):
        store = Store(base / f"klasse-{name}")
        for statuses, expected in ((("offen", "offen"), "offen"), (("verworfen", "offen"), "offen"),
                                   (("offen", "verworfen"), "offen"), (rejected_twice, "verworfen")):
            store.run(*pair(*statuses, changes=[change]))
            check(f"Klasse über {name}, {statuses}", entries(store), [(value("a"), expected)])
        # Klasse und Name sind schon gemeinsam zugeordnet: Die Verwerfung bleibt. Eine neue Klasse steht daneben.
        store.run(*pair("verworfen", "offen", changes=[change]))
        check(f"Klasse über {name}, nach der Verwerfung", entries(store), [(value("a"), "verworfen")])
        store.run(lone((5, "offen", "b", {"fehlerklasse": "Reflected XSS"})))
        check(f"Klasse über {name}, neue Klasse", entries(store),
              [(value("a"), "verworfen"), (value("b", "Reflected XSS"), "offen")])
    # Echte verschiedene Klassen einer Zeile: ohne Kennung getrennt, ebenso wenn ein Paket beide unterscheidet.
    other = {"fehlerklasse": "datenabfluss"}
    check("Andere Klasse", Store(base / "klassen").run(*pair("offen", "offen", changes=[other])),
          [("a.php", 1, "verworfen"), ("a.php", 5, "offen"), ("a.php", 5, "offen")])
    both = ({"k2": 1}, [(["k2"], 1, "verworfen", "c"), (["k2"], 5, "offen", "b", {**other, "stelle": "k1"}),
                        (["k2"], 5, "verworfen", "b", {"stelle": "k1"})])
    check("Beide Klassen in einem Paket", sorted((item["fehlerklasse"], item["status"]) for item in judged(
        ({"k1": 5}, [(["k1"], 5, "verworfen", "a")]), both)),
        [("datenabfluss", "offen"), ("xss", "verworfen"), ("xss", "verworfen")])

    # Derselbe Ablauf mit dem ganzen Script und zwei Paketen: andere Klasse, anderer Name, wechselnde Urteile.
    root, place = base / "laeufe", (row(3), 2)
    renamed = {"fehlerklasse": "Ungeschützte Ausgabe", "symbol": "Reihe03::speichern"}
    workspace, *_ = run(root, files=files, verdicts={"1": {}, "2": {f"{row(3)}:2": renamed}})
    lines = (root / "docs/security/findings.jsonl").read_text().splitlines()
    first = [item for item in map(json.loads, lines) if (item["datei"], item["zeile"]) == place]
    check("Ganzer Lauf", [(item["fehlerklasse"], item["status"]) for item in first], [("xss", "offen")])
    kinds = ("xss", renamed["fehlerklasse"])
    for number, (verdicts, expected) in enumerate((
            ({"1": {f"{row(3)}:2": rejected}, "2": {f"{row(3)}:2": {**rejected, **renamed}}}, ["verworfen"]),
            ({"1": {f"{row(3)}:2": rejected}, "2": {f"{row(3)}:2": renamed}}, ["verworfen"]),
            # Ein nie gesehener Name steht offen daneben.
            ({"1": {f"{row(3)}:2": rejected}, "2": {f"{row(3)}:2": {**renamed, "symbol": "Reihe03::laden"}}},
             ["verworfen", "offen"])), 2):
        subprocess.run([sys.executable, str(SKILL / "bin/guard-security-audit"), "--project", str(root)], check=True,
                       env={**os.environ, "GUARD_SECURITY_AGENT_STUB": str(base / "agent"), "OHNE_REGELN": "[]",
                            "URTEILE": json.dumps(verdicts)}, capture_output=True)
        lines = (root / "docs/security/findings.jsonl").read_text().splitlines()
        check(f"Ganzer Lauf {number}", [(item["fehlerklasse"], item["status"]) for item in map(json.loads, lines)
                                        if (item["datei"], item["zeile"]) == place], list(zip(kinds, expected)))
        check(f"Ganzer Lauf {number}, Zahl der Funde", len(lines), len(places) + len(expected) - 1)
        check(f"Ganzer Lauf {number}, geschlossen", closures((root / "docs/quality-report.md").read_text()), [
            f"- {first[0]['fingerabdruck']}: vorher offen, Schwere MEDIUM ({row(3)}:2), jetzt verworfen ({row(3)}:2)"
            if number == 2 else "- keine"])

assert not problems, "\n".join(["", *problems])
print("OK: Schreibstellen gemeinsamer Senken und Grenze der Widerspruchsfrage")
