"""Validiert einen Lane-Testplan und übergibt Metadaten und argv NUL-getrennt."""

import json
import sys
from pathlib import Path, PurePosixPath


def invalid_constant(_):
    raise ValueError("JSON erwartet")


def read_plan(path):
    try:
        plan = json.loads(path.read_text(encoding="utf-8"), parse_constant=invalid_constant)
    except ValueError:
        raise ValueError("kein gültiges JSON") from None
    if not isinstance(plan, dict):
        raise ValueError("JSON-Objekt erwartet")
    if type(plan.get("schema")) is not int or plan["schema"] != 1:
        raise ValueError("schema muss 1 sein")
    if plan.get("scope") != "lane-staged":
        raise ValueError("scope muss lane-staged sein")
    if plan.get("mode") not in ("voll", "auswahl", "doku"):
        raise ValueError("mode muss voll, auswahl oder doku sein")
    if not isinstance(plan.get("reason"), str):
        raise ValueError("reason muss eine Zeichenkette sein")
    files = plan.get("files")
    if not isinstance(files, dict) or any(
        not path or "\0" in path or PurePosixPath(path).is_absolute()
        or ".." in PurePosixPath(path).parts
        or not isinstance(rules, list) or not all(isinstance(rule, str) for rule in rules)
        for path, rules in files.items()
    ):
        raise ValueError("files muss relative Testpfade auf Listen von Regeln abbilden")
    argv = plan["test_argv"]
    if argv is not None or plan["mode"] != "voll":
        if (not isinstance(argv, list) or not argv or not argv[0]
                or not all(isinstance(arg, str) and "\0" not in arg for arg in argv)):
            raise ValueError("test_argv muss eine nichtleere Argumentliste mit Programm sein")
    metadata = {key: plan[key] for key in ("mode", "reason", "files")}
    return [json.dumps(metadata, ensure_ascii=False), *(argv or [])]


if __name__ == "__main__":
    try:
        payload = ("\0".join(read_plan(Path(sys.argv[1]))) + "\0").encode("utf-8")
    except (OSError, UnicodeError, RecursionError):
        sys.exit("--lane-test-plan: Datei nicht lesbar oder kein gültiges JSON.")
    except KeyError:
        sys.exit("--lane-test-plan: test_argv fehlt.")
    except ValueError as exc:
        # Nur eigene Meldungen ausgeben, auch bei ungültigen Werten.
        sys.exit(f"--lane-test-plan: {exc}.")
    sys.stdout.buffer.write(payload)
