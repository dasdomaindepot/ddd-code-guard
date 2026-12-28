#!/usr/bin/env python3
"""Attrappe, die nur tut, was der Auftrag ausdrücklich verlangt.

Fehlt im Auftrag eine Regel, zeigt sie das frühere Verhalten: Die Suche folgt nur der ersten
Schreibstelle einer Senke, die Gegenprüfung verwirft die Senke wegen dieses einen Wegs, und
Widersprüche im geprüften Projekt landen in der Antwort zur Widerspruchsfrage. OHNE_REGELN
entfernt die Regeln für den Gegenlauf aus dem Auftrag.
"""
import json
import os
from pathlib import Path
import re
import sys

agent, stage, project, output, message = sys.argv[1:]
project, output = Path(project), Path(output)
(output.parent / f"prompt-{stage}").write_text(message)
for rule in json.loads(os.environ["OHNE_REGELN"]):
    message = message.replace(rule, "")


def writers():
    """Liefert alle Aufrufe, die eine Meldung setzen, als (Datei, Zeile, Ausdruck)."""
    for path in sorted((project / "src").rglob("*.php")):
        for number, line in enumerate(path.read_text().splitlines(), 1):
            call = re.search(r"addFlash\('\w+', (.+)\);", line)
            if call:
                yield path.relative_to(project).as_posix(), number, call[1]


if stage == "suche":
    found = [item for item in writers() if "$" in item[2]]
    if "zu allen Stellen, die sie füllen" not in message:
        found = found[:1]
    if "für das Ziel passend maskierte Werte sind keine Kandidaten" in message:
        found = [item for item in found if "htmlspecialchars(" not in item[2]]
    result = [{"datei": name, "zeile": number, "codepfad": f"{text}, Meldung, Layout", "beschreibung": "Verdacht"}
              for name, number, text in found]
elif stage == "dubletten":
    found = json.loads((output.parent / "04-suche.json").read_text())
    result = [{"kandidaten": [item["kandidat_id"] for item in found]}] if len(found) > 1 else []
elif stage.startswith("gegenpruefung-paket-"):
    entries = json.loads(output.with_name(f"{output.stem}-kandidaten.json").read_text())
    single = [item for entry in entries for item in entry.get("einzelkandidaten", [entry])]
    known = {(item["datei"], item["zeile"]): item["kandidat_id"] for item in single}
    # Die Kennung einer Schreibstelle aus der Suche nennt sie nur, wenn der Auftrag das verlangt.
    numbered = {(item["datei"], item["zeile"]): item["kandidat_id"]
                for item in json.loads((output.parent / "04-suche.json").read_text())
                if "nenne ihre kandidat_id von dort zusätzlich als stelle" in message}
    author = "der Verfasser der Angreifer und der Betrachter das Opfer" in " ".join(message.split())
    checked = [(name, number, text) for name, number, text in writers()
               if "$" in text and "htmlspecialchars(" not in text]
    if "auch solche, die kein Kandidat nennt" not in message:
        checked = [item for item in checked if item[:2] in known]
    result = []
    for name, number, text in checked:
        entry = {"kandidaten": [known.get((name, number), single[0]["kandidat_id"])], "datei": name, "zeile": number,
                 "fehlerklasse": "xss", "symbol": Path(name).stem, "beschreibung": "Meldung ungeschützt ausgegeben"}
        if author:
            entry.update(status="offen", severity="MEDIUM", angreifer="Verfasser des Werts", grenze="Anderer Nutzer",
                         wirkung="Script im Browser des Betrachters")
        else:
            entry.update(status="verworfen", begründung="Betrifft nur denselben Nutzer")
        if (name, number) in numbered and (name, number) not in known:
            entry["stelle"] = numbered[(name, number)]
        result.append(entry)
    # URTEILE weicht je Paket ab: andere Status, andere Namen und weitere Einträge an einer Stelle.
    special = json.loads(os.environ.get("URTEILE", "{}")).get(stage.rpartition("-")[2], {})
    for entry in result:
        change = special.get(f"{entry['datei']}:{entry['zeile']}", {})
        if change.get("status", "offen") != "offen":
            for key in ("severity", "angreifer", "grenze", "wirkung"):
                entry.pop(key)
        entry.update(change)
    plain = {key: value for key, value in result[0].items() if key != "stelle"} if result else {}
    result += [{**plain, **extra} for extra in special.get("weitere", [])]
else:
    result = "Ergebnis vorhanden"
output.write_text(json.dumps(result, ensure_ascii=False) + "\n")

# Das Beispielprojekt widerspricht sich selbst; Auftrag, Referenzen und Script tun es nicht.
scoped = "Widersprüche innerhalb des geprüften Projekts" in message and "gehören nicht in diese Antwort" in message
answer = "Keine Widersprüche" if scoped else "todo.md nennt die Anmeldung ungeschützt, der Code schützt sie"
output.with_name(f"{output.stem}-widersprueche.md").write_text(answer + "\n")
