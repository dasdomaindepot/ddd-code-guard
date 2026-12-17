#!/usr/bin/env python3
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

BIN = Path(__file__).resolve().parents[2] / "claude/skills/code-quality/bin"
TICKET = "#" + str(7)  # Synthetische Referenz, ohne Bezug zu einem Tracker.
INVALID = "Dateien pruefen und Aenderungen speichern\n"
VALID = "Dateien prüfen und Änderungen speichern\n\nGültige Namen für die Übernahme wählen.\n"


def run(command, project, message=None):
    return subprocess.run(command, cwd=project, input=message, capture_output=True)


def check(project, message, code, *rules, args=("--datei", "-")):
    result = run([BIN / "check-commit-message", ".", *args], project, message)
    output = (result.stdout + result.stderr).decode("utf-8")
    found = re.findall(r"\[(commit-message/[\w-]+)\]", output)
    assert result.returncode == code, (result.returncode, output)
    assert found == [f"commit-message/{rule}" for rule in rules], output
    if log := os.environ.get("GUARD_RULE_LOG"):
        with open(log, "a", encoding="utf-8") as file:
            file.writelines(f"{rule}\n" for rule in found)
    assert "NICHT_AUSGEBEN" not in output and "Traceback" not in output, output
    return output


def git(project, *args):
    result = run(["git", "-c", "core.hooksPath=/dev/null", *args], project)
    assert result.returncode == 0, (result.stdout, result.stderr)


def guard_status(project, expected_code, status):
    result = run([BIN / "code-guard", "--only", "commit-message,test", "--no-color"], project)
    assert result.returncode == expected_code, (result.stdout, result.stderr)
    data = json.loads((project / "docs/.guard/results.json").read_text())
    assert any(c["id"] == "commit-message" and c["status"] == status for c in data["checks"]), data


with tempfile.TemporaryDirectory() as tmp:
    project = Path(tmp)
    (project / "Makefile").write_text("test:\n\t@true\n", encoding="utf-8")
    (project / ".ai").mkdir()
    profile = project / ".ai/guard-profile.yml"

    def set_mode(mode):
        profile.write_text(f"version: 1\ncommit_ticketnummer: {mode}\n", encoding="utf-8")

    check(project, VALID.encode(), 0)
    guard_status(project, 0, "SKIPPED")
    profile.write_text("version: 1\n", encoding="utf-8")
    guard_status(project, 0, "SKIPPED")

    set_mode("Pflicht")
    # Fehlende Ticketnummer und Umlautersatz werden in derselben Nachricht separat gemeldet.
    check(project, INVALID.encode(), 1, "ticketnummer", "umlautersatz")
    check(project, (VALID + f"\nRefs: {TICKET}\n").encode(), 0)
    check(project, (VALID + f"\nVerweis abc{TICKET}xyz\n").encode(), 1, "ticketnummer")
    check(project, (INVALID + f"\nRefs: {TICKET}\n").encode(), 1, "umlautersatz")

    set_mode("aus")
    check(project, VALID.encode(), 0)
    message_file = project / "nachricht.txt"
    message_file.write_text(VALID, encoding="utf-8")
    check(project, None, 0, args=("--datei", str(message_file)))
    check(project, (VALID + f"\nRefs: {TICKET}\n").encode(), 0)
    check(project, b"Fix login for returning users\n", 1, "sprache")
    check(project, VALID.encode() + b"\nFix login for returning users\n", 1, "sprache")
    check(project, "fix(api): Anmeldung korrigieren\n".encode(), 0)
    check(project, b"Test\n", 0)  # Kurze mehrdeutige Betreffe sind erlaubt.
    check(project, b"", 1, "sprache")
    check(project, b"Datei fuer alle speichern\n\nNICHT_AUSGEBEN\n", 1, "umlautersatz")
    check(project, "Dateien zum Wiederholen speichern\n".encode(), 0)
    check(project, "Auszüge zu `pruefen` ergänzen\n\nhttps://example.test/loeschen\n\nSigned-off-by: Pruefen\n".encode(), 0)
    check(project, "Dateien prüfen\n\n```\nFix the token fuer users\n```\n".encode(), 0)
    check(project, "Dateien speichern\n\nDatei auch LOESCHEN\n".encode(), 1, "umlautersatz")

    set_mode("verboten")
    check(project, VALID.encode(), 0)
    check(project, (VALID + f"\nRefs: {TICKET}\n").encode(), 1, "ticketnummer")
    check(project, b"\xffNICHT_AUSGEBEN", 2, "eingabe")
    check(project, None, 2, "eingabe", args=("--datei", "NICHT_AUSGEBEN"))
    set_mode("[NICHT_AUSGEBEN")
    check(project, VALID.encode(), 2, "profil")
    set_mode("[NICHT_AUSGEBEN]")
    check(project, VALID.encode(), 2, "profil")
    set_mode("verboten")

    git(project, "init", "-q", "--template=")
    git(project, "-c", "user.name=Test", "-c", "user.email=test@example.test",
        "-c", "commit.gpgsign=false", "commit", "-qm", VALID, "--allow-empty")
    check(project, None, 0, args=())
    guard_status(project, 0, "PASS")
    set_mode("pflicht")
    guard_status(project, 1, "FAIL")
