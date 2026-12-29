#!/usr/bin/env python3
"""Attrappe für die Agentenstufen; SZENARIO steuert die Gegenprüfung."""
import json
import os
from pathlib import Path
import sys

agent, stage, project, output, message = sys.argv[1:]
output = Path(output)
workspace = output.parent
with (workspace / "calls").open("a") as log:
    log.write(f"{agent}:{stage}\n")
(workspace / f"prompt-{stage}").write_text(message)
scenario = os.environ.get("SZENARIO", "")
correction = "Urteile mit Formfehlern" in message or "Korrigiere ausschließlich die JSON-Syntax" in message


def write(data):
    output.write_text(json.dumps(data, ensure_ascii=False))


def verdict(name, **extra):
    return {"kandidaten": [name], "status": "verworfen", "datei": "app.py", "zeile": 1, "fehlerklasse": "xss",
            "symbol": f"funktion_{name}", "beschreibung": "Vertrauliches Detail", "begründung": "Widerlegt", **extra}


def opened(name, **extra):
    item = verdict(name, **{"status": "offen", "severity": "MEDIUM", "angreifer": "Nutzer", "grenze": "Rolle",
                            "wirkung": "Zugriff", **extra})
    del item["begründung"]
    return item


if stage == "suche":
    write(json.loads(os.environ["KANDIDATEN"]))
elif stage == "dubletten":
    write(json.loads(os.environ.get("GRUPPEN", "[]")))
elif stage.startswith("gegenpruefung-paket-"):
    entries = json.loads(output.with_name(f"{output.stem}-kandidaten.json").read_text())
    ids = [name for entry in entries for name in entry.get("kandidaten", [entry.get("kandidat_id")])]
    # Gespeicherte Funde ohne Datei legt das Script vor. Ohne eigenes Szenario lässt die Attrappe sie weg.
    gone = {entry["kandidat_id"]: entry for entry in entries if entry.get("datei_fehlt")}
    verdicts = {name: verdict(name) for name in ids if name not in gone}
    if scenario == "geloescht-erledigt":
        for name, entry in gone.items():
            verdicts[name] = verdict(name, status="erledigt", begründung="Datei entfernt",
                                     **{key: entry[key] for key in ("datei", "zeile", "fehlerklasse", "symbol")})
    elif scenario == "geloescht-verschoben":
        verdicts.update({name: opened(name, zeile=2, symbol=gone[name]["symbol"]) for name in gone})
    elif scenario == "normalisieren":
        item = opened("k1", zeile="2", belege=["app.py:1-2"], fingerabdruck="sha256:" + "0" * 64)
        verdicts["k1"] = item
        verdicts["k2"].update(severity=None, belege=None, begruendung="Widerlegt")
        del verdicts["k2"]["begründung"]
    elif scenario in ("korrigiert", "bleibt") and "k3" in ids:
        verdicts["k3"]["zeile"] = "unbekannt"
        if correction:
            assert [item["kandidaten"] for item in json.loads(output.read_text())] == [["k3"]]
            assert "Eintrag 1: zeile muss eine positive Zahl sein." in message
            verdicts = {"k3": verdict("k3") if scenario == "korrigiert" else verdicts["k3"]}
    elif scenario == "weggelassen":
        verdicts.pop("k3", None)
    elif scenario == "leer":
        verdicts = {}
    elif scenario == "falsche-ids":
        verdicts["k3"]["kandidaten"] = ["k99"]
        if correction:
            verdicts = {"k3": verdicts["k3"]}
    elif scenario == "text-als-datei":
        # Zwei Pakete beurteilen dieselbe Stelle verschieden: Solche Stellen nennt der Report.
        for name, status in (("k1", "verworfen"), ("k16", "erledigt")):
            if name in ids:
                verdicts[name].update(status=status, symbol="gleich", datei="Freier Text des Agenten")
        if correction:
            assert "datei existiert nicht lesbar im Projekt" in message
            verdicts = {name: item for name, item in verdicts.items() if name in ("k1", "k16")}
    elif scenario == "urteil":
        verdicts["k1"].update(json.loads(os.environ["URTEIL"]), kandidaten=["k1", *gone])
        if correction:
            verdicts = {"k1": verdicts["k1"]}
    elif scenario == "korrektur-kuerzt":
        verdicts["k2"] = opened("k2", severity="SCHLIMM")
        verdicts["k3"] = opened("k3", severity="SCHLIMM")
        if correction:
            verdicts = {}
    elif scenario == "syntax-kuerzt":
        if not correction:
            output.write_text('[{"kandidaten": ["k1"], "beschreibung": "Zitat "geheim""}]')
            sys.exit(0)
        verdicts = {"k1": verdicts["k1"]}
    elif scenario == "unlesbar":
        output.write_text("Ich habe alles geprüft: geheim")
        sys.exit(0)
    elif scenario == "wiederholung" and stage.endswith("-2"):
        if (workspace / "calls").read_text().count(f"{agent}:{stage}\n") == 1:
            sys.exit(7)
    elif scenario in ("doppelt", "ein-offener"):
        # Verschiedene Funde mit gleicher Datei, Klasse und Stelle.
        verdicts = {"k1": opened("k1", symbol="gleich", beschreibung="Erster"),
                    "k2": opened("k2", symbol="gleich", beschreibung="Zweiter", zeile=2),
                    "k2b": verdict("k2", beschreibung="Teilaspekt")}
        if scenario == "ein-offener":
            verdicts = {"k1": opened("k1", symbol="Gleich()", beschreibung="Erster", zeile=2)}
    write(list(verdicts.values()))
else:
    output.write_text("Ergebnis vorhanden\n")
