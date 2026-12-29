"""Gegenprüfung in Paketen: Formfehler, fehlende Kandidaten, Fingerabdrücke und Ablage."""
import importlib.machinery
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
SKILL = HERE.parents[1] / "claude/skills/code-quality"
os.umask(0o022)
os.environ.update(GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1", PYTHONDONTWRITEBYTECODE="1")
for variable in ("OPENCODE_CONFIG_CONTENT", "GUARD_SECURITY_OPENCODE_MODEL", "GUARD_SECURITY_OPENCODE_CONTEXT",
                 "GUARD_SECURITY_OPENCODE_OUTPUT"):
    os.environ.pop(variable, None)
sys.dont_write_bytecode = True
audit = importlib.machinery.SourceFileLoader("audit", str(SKILL / "bin/guard-security-audit")).load_module()


def candidates(count):
    return [{"datei": "app.py", "zeile": 1, "codepfad": f"Weg {number}"} for number in range(1, count + 1)]


class Project:
    def __init__(self, root, ignore="docs/security/\n"):
        self.root = Path(root)
        self.workspace = self.root / "docs/.guard/security-audit"
        self.store = self.root / "docs/security/findings.jsonl"
        self.report_file = self.root / "docs/quality-report.md"
        self.root.mkdir()
        (self.root / "app.py").write_text("eins\nzwei\n")
        (self.root / ".gitignore").write_text(ignore)
        for command in (["init", "-q"], ["add", "."],
                        ["-c", "user.name=Test", "-c", "user.email=test@example.org", "commit", "-qm", "init"]):
            subprocess.run(["git", *command], cwd=self.root, check=True)

    def run(self, scenario="", found=3, groups=(), agent="opencode", expected=0, change=None):
        (self.workspace / "calls").unlink(missing_ok=True)
        stub = self.root.parent / "agent"
        stub.write_text((HERE / "agent.py").read_text())
        stub.chmod(0o755)
        environment = {**os.environ, "GUARD_SECURITY_AGENT_STUB": str(stub), "SZENARIO": scenario,
                       "KANDIDATEN": json.dumps(candidates(found)), "GRUPPEN": json.dumps(list(groups)),
                       "URTEIL": json.dumps(change or {})}
        done = subprocess.run([sys.executable, str(SKILL / "bin/guard-security-audit"), "--project", str(self.root),
                               "--agent", agent], env=environment, capture_output=True, text=True)
        self.output = done.stdout + done.stderr
        assert done.returncode == expected, (scenario, done.returncode, self.output)
        assert "Traceback" not in self.output and "geheim" not in self.output, self.output
        calls = self.workspace / "calls"
        self.calls = [line.split(":")[1] for line in calls.read_text().splitlines()] if calls.exists() else []
        self.report = self.report_file.read_text() if self.report_file.exists() else ""
        assert "Vertrauliches Detail" not in self.report and "geheim" not in self.report
        return self

    def verdict(self, colour):
        assert f"**Verdikt:** {colour}\n" in self.report, self.report

    def packet(self, number, total, size, valid, unusable=0, missing="keine"):
        line = (f"- Paket {number} von {total}: {size} Kandidat(en), {valid} gültige Urteile, "
                f"nicht auswertbar: {unusable}, ohne gültiges Urteil: {missing}")
        assert line in self.report and line in self.output, (line, self.report)

    def findings(self):
        return [json.loads(line) for line in self.store.read_text().split("\n") if line]


with tempfile.TemporaryDirectory() as directory:
    base = Path(directory)

    # 60 Kandidaten laufen bei jedem Agenten durch vier Pakete; Zielordner fehlen anfangs.
    for agent in ("opencode", "claude", "codex"):
        project = Project(base / agent)
        assert not (project.root / "docs").exists()
        project.run(found=60, agent=agent).verdict("GREEN")
        assert project.calls[-4:] == [f"gegenpruefung-paket-{number}" for number in range(1, 5)], project.calls
        for number in range(1, 5):
            project.packet(number, 4, 15, 15)
            assert f"- gegenpruefung-paket-{number}, Versuch 1: Exit 0\n" in project.report
            assert f"- gegenpruefung-paket-{number}: keine Antwort" in project.report
        stored = project.findings()
        assert len(stored) == 60 == len({item["fingerabdruck"] for item in stored})
        assert not any("kandidaten" in item for item in stored)
        # Nur der eigene Benutzer kann Stufendateien und Fundspeicher lesen.
        assert project.workspace.stat().st_mode & 0o777 == 0o700
        for path in (*project.workspace.glob("0*"), project.workspace / "agentenaufrufe.md", project.store):
            assert path.stat().st_mode & 0o077 == 0, path
        assert project.report_file.stat().st_mode & 0o777 == 0o644
        assert not list(project.workspace.glob("*.tmp"))
    # Ein zweiter Lauf erkennt dieselben Funde wieder.
    before = project.store.read_bytes()
    project.run(found=60, agent="codex")
    assert project.store.read_bytes() == before

    # Gruppen kommen mit Originaltext ins Paket und bleiben zusammen, wenn sie hineinpassen.
    project = Project(base / "gruppen").run(found=20, groups=[{"kandidaten": [f"k{n}" for n in range(7, 21)]}])
    project.packet(1, 2, 15, 15)
    project.packet(2, 2, 5, 5)
    first = json.loads((project.workspace / "06-gegenpruefung-paket-1-kandidaten.json").read_text())
    assert first[0]["einzelkandidaten"][0] == {**candidates(7)[6], "kandidat_id": "k7"}, first
    names = [f"k{n}" for n in range(1, 41)]
    group = {"kandidaten": names, "einzelkandidaten": [{"kandidat_id": name} for name in names]}
    packets = audit.build_packets([{"kandidat_id": "k0", "kandidaten": "vom Modell"}, group])
    assert [len(ids) for _, ids in packets] == [1, 15, 15, 10] and sum((ids for _, ids in packets), []) == ["k0", *names]

    # Ohne Kandidaten gibt es keine Aufrufe für Dubletten und Gegenprüfung.
    project = Project(base / "ohne").run(found=0)
    project.verdict("GREEN")
    assert project.calls == ["historie", "bedrohungsmodell", "plan", "suche"], project.calls
    assert "Stufe dubletten: vorhanden" in project.output and "Stufe gegenpruefung: vorhanden" in project.output
    assert "- keine Kandidaten, kein Agentenaufruf" in project.report
    assert "- gegenpruefung: kein Agentenaufruf" in project.report

    # Eindeutige Abweichungen bereinigt das Script ohne Korrekturaufruf.
    project = Project(base / "normal").run("normalisieren")
    assert project.calls.count("gegenpruefung-paket-1") == 1
    item = next(item for item in project.findings() if item["status"] == "offen")
    assert item["zeile"] == 2 and item["belege"] == ["app.py:1"] and item["fingerabdruck"] != "sha256:" + "0" * 64
    item = next(item for item in project.findings() if item["symbol"] == "funktion_k2")
    assert item["begründung"] == "Widerlegt" and not {"severity", "belege", "begruendung"} & set(item)

    # Ein ungültiger Eintrag: Nur er geht zur Korrektur, die übrigen behält das Script.
    for agent in ("opencode", "claude"):
        project = Project(base / f"korrigiert-{agent}").run("korrigiert", agent=agent)
        project.verdict("GREEN")
        project.packet(1, 1, 3, 3)
        assert project.calls.count("gegenpruefung-paket-1") == 2
        assert "- gegenpruefung-paket-1, Versuch 1, JSON-Korrektur: Exit 0" in project.report
        assert len(json.loads((project.workspace / "06-gegenpruefung-paket-1-vor-korrektur.json").read_text())) == 3

    # Was unvollständig bleibt, beendet den Lauf nicht, steht im Report und verhindert GREEN.
    for scenario, calls, valid, unusable, missing in (
            ("bleibt", 2, 2, 1, "k3"),
            ("falsche-ids", 2, 2, 1, "k3"),
            ("weggelassen", 1, 2, 0, "k3"),
            ("leer", 1, 0, 0, "k1, k2, k3"),
            ("korrektur-kuerzt", 2, 1, 2, "k2, k3"),
            ("syntax-kuerzt", 2, 1, 0, "k2, k3"),
            ("unlesbar", 2, 0, 1, "k1, k2, k3")):
        project = Project(base / scenario).run(scenario)
        project.verdict("YELLOW")
        project.packet(1, 1, 3, valid, unusable, missing)
        assert project.calls.count("gegenpruefung-paket-1") == calls, (scenario, project.calls)
        assert len(project.findings()) == valid, scenario

    # Auch abgeschlossene Urteile müssen eine vorhandene Datei nennen: Freier Text gelangt nicht in Report und
    # Fundspeicher. Gespeicherte Funde zu inzwischen gelöschten Dateien bleiben gültig.
    project = Project(base / "text-als-datei")
    project.store.parent.mkdir(parents=True)
    deleted = [{"fingerabdruck": "sha256:" + str(number) * 64, "status": status, "datei": "geloescht.py", "zeile": 3,
                "beschreibung": "Alt", **extra} for number, (status, extra) in enumerate((
                    ("offen", {"severity": "LOW"}), ("bedingt", {"offene_voraussetzung": "Konfiguration"}),
                    ("erledigt", {}), ("verworfen", {})))]
    project.store.write_text("".join(json.dumps(item) + "\n" for item in deleted))
    project.run("text-als-datei", found=16)
    assert "Freier Text" not in project.report + project.output + project.store.read_text(), project.report
    project.verdict("YELLOW")
    project.packet(1, 2, 15, 14, 1, "k1")
    project.packet(2, 2, 3, 0, 1, "k16, k17, k18")
    assert project.findings()[:4] == deleted and "geloescht.py:3" in project.report

    # Ein Fund in einer gelöschten Datei: Nur "erledigt" mit genau dem gespeicherten Pfad und einem Namen, den der
    # Eintrag kennt, schließt ihn. Alles andere bleibt ein Formfehler und ändert den Fundspeicher nicht.
    def named(symbol, file="geloescht.py"):
        return audit.fingerprint_of({"datei": file, "fehlerklasse": "xss", "symbol": symbol})

    project = Project(base / "datei-geloescht")
    project.store.parent.mkdir(parents=True)
    (project.root / "ordner").mkdir()
    facts = {"status": "offen", "severity": "HIGH", "zeile": 3, "fehlerklasse": "xss", "beschreibung": "Alt"}
    entries = [
        {**facts, "fingerabdruck": named("alt"), "datei": "geloescht.py", "symbol": "alt", "aliasse": [named("alias")]},
        # Dieser Eintrag kennt einen Namen aus einer anderen Datei als seiner eigenen.
        {**facts, "fingerabdruck": named("da", "app.py"), "datei": "app.py", "symbol": "da", "aliasse": [named("fremd")]},
        {**facts, "fingerabdruck": named("o", "ordner"), "datei": "ordner", "symbol": "o"}]
    closing = {"status": "erledigt", "datei": "geloescht.py", "zeile": 3, "symbol": "alt"}
    content = "".join(json.dumps(item) + "\n" for item in entries)
    for change in ({"status": "verworfen"}, {"symbol": "unbekannt"}, {"symbol": "fremd"}, {"datei": "./geloescht.py"},
                   {"datei": "Geloescht.py"}, {"datei": "Freier Text des Agenten"}, {"datei": "ordner", "symbol": "o"}):
        project.store.write_text(content)
        project.run("urteil", change={**closing, **change}).verdict("RED")
        project.packet(1, 1, 4, 2, 1, "k1, k4")
        assert project.findings()[:3] == entries and len(project.findings()) == 5, (change, project.findings())
        assert "## In diesem Lauf geschlossene Funde\n\n- keine\n" in project.report, (change, project.report)
        assert "Freier Text" not in project.report + project.output + project.store.read_text(), change
    for agent, symbol in (("opencode", "alt"), ("claude", "alias")):
        project.store.write_text(content)
        project.run("urteil", change={**closing, "symbol": symbol}, agent=agent)
        project.packet(1, 1, 4, 3)
        assert [item["status"] for item in project.findings()[:3]] == ["erledigt", "offen", "offen"], project.findings()
        assert len(project.findings()) == 5 and project.findings()[1:3] == entries[1:]
        assert (f"- {named('alt')}: vorher offen, Schwere HIGH (geloescht.py:3), jetzt erledigt (geloescht.py:3)\n"
                in project.report), project.report
    # Allein im Speicher: Das Verdikt wird wieder GREEN, auch wenn der nächste Lauf das Urteil wiederholt.
    project.store.write_text(json.dumps(entries[0]) + "\n")
    for _ in range(2):
        project.run("urteil", change=closing).verdict("GREEN")

    # Gespeicherte offene und bedingte Funde ohne Datei legt das Script selbst der Gegenprüfung vor, auch wenn die
    # Suche sie nicht nennt. Abgeschlossene Funde und solche mit vorhandener Datei gehören nicht dazu.
    condition = {"status": "bedingt", "offene_voraussetzung": "Konfiguration"}
    stored = [
        {**facts, "fingerabdruck": named("alt"), "datei": "geloescht.py", "symbol": "alt"},
        {**{key: value for key, value in facts.items() if key != "severity"}, **condition, "zeile": 7,
         "fingerabdruck": named("bedingt", "weg/alt.py"), "datei": "weg/alt.py", "symbol": "bedingt"},
        {**facts, "severity": "LOW", "zeile": 1, "fingerabdruck": named("da", "app.py"), "datei": "app.py", "symbol": "da"},
        {**facts, "status": "erledigt", "fingerabdruck": named("fertig"), "datei": "geloescht.py", "symbol": "fertig"}]
    content = "".join(json.dumps(item) + "\n" for item in stored)

    def prepared(name):
        project = Project(base / name)
        project.store.parent.mkdir(parents=True)
        project.store.write_text(content)
        return project

    def packet_input(project, number=1):
        return json.loads((project.workspace / f"06-gegenpruefung-paket-{number}-kandidaten.json").read_text())

    project = prepared("ohne-urteil")
    for agent in ("opencode", "claude"):
        # Ohne Urteil bleibt alles offen, und der Report nennt die fehlende Datei.
        project.run(agent=agent).verdict("RED")
        project.packet(1, 1, 5, 3, 0, "k4, k5")
        assert packet_input(project)[3:] == [
            {"datei": "geloescht.py", "zeile": 3, "fehlerklasse": "xss", "symbol": "alt", "beschreibung": "Alt",
             "datei_fehlt": True, "kandidat_id": "k4"},
            {"datei": "weg/alt.py", "zeile": 7, "fehlerklasse": "xss", "symbol": "bedingt", "beschreibung": "Alt",
             "offene_voraussetzung": "Konfiguration", "datei_fehlt": True, "kandidat_id": "k5"}], packet_input(project)
        text = (project.workspace / "prompt-gegenpruefung-paket-1").read_text()
        assert audit.GONE_RULES in text and len(text.encode()) <= audit.EMBEDDED_PROMPT_LIMIT, len(text.encode())
        assert project.findings()[:4] == stored, project.findings()
        assert f"| {named('alt')} | HIGH | geloescht.py:3 (Datei fehlt) |" in project.report, project.report
        assert f"| {named('bedingt', 'weg/alt.py')} | weg/alt.py:7 (Datei fehlt) |" in project.report, project.report
        assert f"| {named('da', 'app.py')} | LOW | app.py:1 |" in project.report, project.report
        assert "- Gespeicherte Funde mit fehlender Datei zusätzlich vorgelegt: k4, k5\n" in project.report
        assert "- Kandidaten der Suche: 3\n" in project.report and "geloescht.py" not in project.output
    # Verschobener Code ergibt einen neuen Fund; der gespeicherte schließt sich dadurch nicht.
    project.run("geloescht-verschoben").verdict("RED")
    assert project.findings()[:4] == stored and [item["datei"] for item in project.findings()
                                                 if item["symbol"] in ("alt", "bedingt")][2:] == ["app.py", "app.py"]
    # Das Urteil erledigt schließt sie, auch wenn die Suche gar keinen Kandidaten hat. Danach fällt nichts mehr an.
    project = prepared("mit-urteil").run("geloescht-erledigt", found=0)
    project.verdict("YELLOW")
    project.packet(1, 1, 2, 2)
    assert project.calls == ["historie", "bedrohungsmodell", "plan", "suche", "gegenpruefung-paket-1"], project.calls
    assert "- dubletten: kein Agentenaufruf\n" in project.report and "- gegenpruefung-paket-1: keine Antwort" in project.report
    assert [item["status"] for item in project.findings()] == ["erledigt", "erledigt", "offen", "erledigt"]
    assert "Datei fehlt" not in project.report
    project.run(found=0)
    assert "gegenpruefung-paket-1" not in project.calls and "zusätzlich vorgelegt" not in project.report
    # Sie füllen das letzte Paket auf und überschreiten die Paketgröße nicht.
    for found, sizes in ((13, [15]), (14, [15, 1])):
        project = prepared(f"paket-{found}").run("geloescht-erledigt", found=found)
        for number, size in enumerate(sizes, 1):
            project.packet(number, len(sizes), size, size)
        project.run(found=found)
        assert not any("datei_fehlt" in item for item in packet_input(project))
        assert audit.GONE_RULES not in (project.workspace / "prompt-gegenpruefung-paket-1").read_text()

    # Nur das gescheiterte Paket wird wiederholt.
    project = Project(base / "wiederholung").run("wiederholung", found=40)
    project.verdict("GREEN")
    assert project.calls[-4:] == [f"gegenpruefung-paket-{number}" for number in (1, 2, 2, 3)], project.calls
    assert "- gegenpruefung-paket-2, Versuch 1: Exit 7 (" in project.report

    # Gleicher Fingerabdruck: Funde bleiben getrennt, über Läufe hinweg stabil.
    project = Project(base / "doppelt").run("doppelt", found=2)
    stored = project.findings()
    assert [item["beschreibung"] for item in stored] == ["Erster", "Zweiter", "Teilaspekt"], stored
    assert len({item["fingerabdruck"] for item in stored}) == 3
    project.run("doppelt", found=2)
    assert project.findings() == stored
    # Ein verworfener Fund bleibt verworfen; der Report nennt den neuen Treffer. Auf anderer Zeile ist das
    # Verdikt deshalb YELLOW, auf derselben mit gleicher Schwere bleibt es GREEN.
    legacy = {"fingerabdruck": "sha256:" + "0" * 64, "status": "erledigt", "datei": "alt.py", "zeile": 1,
              "beschreibung": "Trenner \u2028 im Text"}
    dismissed = {**stored[0], "status": "verworfen", "begründung": "geprüft"}
    for entry, colour, reason in (
            ({**dismissed, "zeile": 2}, "GREEN", "\n"),
            (dismissed, "YELLOW", "; Verdikt mindestens YELLOW: andere Zeile als beim Abschluss (app.py:1)\n")):
        project.store.write_text("".join(json.dumps(item, ensure_ascii=False) + "\n" for item in (legacy, entry)))
        project.run("ein-offener", found=1).verdict(colour)
        assert project.findings() == [legacy, entry], project.findings()
        assert (f"- {stored[0]['fingerabdruck']}: bleibt verworfen, in diesem Lauf als offen gemeldet (app.py:2), "
                f"Schwere MEDIUM{reason}") in project.report, project.report
    # Beim Doppelfund ist unklar, welcher der beiden der verworfene ist: Beide bleiben offen sichtbar.
    project.run("doppelt", found=2).verdict("YELLOW")
    assert [(item["status"], item["beschreibung"]) for item in project.findings()[1:]] == [
        ("verworfen", "Erster"), ("offen", "Erster"), ("offen", "Zweiter"), ("verworfen", "Teilaspekt")]

    # Beschädigte Altdaten und unbrauchbare Ziele brechen vor dem ersten Aufruf ab.
    old = {**stored[0]}
    del old["severity"]
    for content, reason in (
            (json.dumps(legacy) + "\n{kaputt\n", "Zeile 2: kein lesbares JSON"),
            (json.dumps(old) + "\n", "Zeile 1: offener Fund ohne gültige severity"),
            (json.dumps({**stored[0], "zeile": "1"}) + "\n", "Zeile 1: datei oder zeile"),
            ("\udcff\n", "Zeile 1: kein lesbares JSON")):
        project.store.write_bytes(content.encode("utf-8", "surrogateescape"))
        before = project.store.read_bytes(), project.report
        project.run(expected=2)
        assert reason in project.output and project.calls == [], (reason, project.output)
        assert (project.store.read_bytes(), project.report) == before
    project.store.unlink()
    project.store.mkdir()
    project.run(expected=2)
    assert "docs/security/findings.jsonl ist nicht beschreibbar" in project.output and project.calls == []

    # Scheitert das Schreiben des Reports, bleibt auch der Fundspeicher unverändert.
    project = Project(base / "ablage").run("doppelt", found=2)
    before = project.store.read_bytes(), project.report_file.read_bytes()
    original = audit.write_private

    def failing(path, content):
        if path.name == "ablage-2.tmp":
            raise OSError("voll")
        original(path, content)

    audit.write_private = failing
    try:
        audit.write_results(project.root, [])
        raise SystemExit("Schreibfehler nicht gemeldet")
    except OSError:
        pass
    finally:
        audit.write_private = original
    assert (project.store.read_bytes(), project.report_file.read_bytes()) == before
    assert not list(project.workspace.glob("*.tmp"))

    # Die Beispiele der Aufträge erfüllen die Formprüfung und stehen im jeweiligen Auftrag.
    for item in json.loads(audit.VERDICT_EXAMPLE):
        assert audit.finding_errors(item, None, ["k1", "k2", "k3", "k4"]) == [], item
    (project.root / "src").mkdir()
    (project.root / "src/Beispiel.php").write_text("<?php\n")
    audit.validate_units(json.loads(audit.UNIT_EXAMPLE), project.root)
    for stage, example in (("suche", audit.CANDIDATE_EXAMPLE), ("dubletten", audit.GROUP_EXAMPLE),
                           ("gegenpruefung-paket-1", audit.VERDICT_EXAMPLE)):
        assert json.loads(example) and example in (project.workspace / f"prompt-{stage}").read_text(), stage
    text = (project.workspace / "prompt-gegenpruefung-paket-1").read_text()
    for part in ("confirmed wird offen", "rejected wird verworfen", "auch verworfene Kandidaten sind Einträge",
                 "Es wird nichts ausgeführt"):
        assert part in text, part
    assert "sha256:0123456789abcdef" not in text

# Formprüfung: Alle Fehler eines Eintrags werden gesammelt, kein Wert führt zu einem Abbruch.
errors = audit.finding_errors({"status": "offen", "zeile": 0, "datei": "../x", "kandidaten": []}, HERE, ["k1"])
assert len(errors) == 10, errors
for value in (None, [], {}, 5, True, "", "x" * 5000, "\udcff", "\0"):
    for key in ("kandidaten", "status", "datei", "zeile", "severity", "symbol", "fehlerklasse", "belege"):
        entry = {**json.loads(audit.VERDICT_EXAMPLE)[0], "datei": "run.py", key: value}
        result = audit.finding_errors(audit.normalize_finding(entry), HERE, ["k1"])
        assert result or (key == "belege" and value in (None, [])) or (key == "zeile" and value == 5) or \
            (key in ("symbol", "fehlerklasse") and isinstance(value, str) and value.startswith("x")), (key, value)
assert audit.slug("Beispiel::laden():12-14") == audit.slug("beispiel::laden") == "beispiel-laden"

print("OK: Gegenprüfung in Paketen, Fingerabdrücke und Ablage")
