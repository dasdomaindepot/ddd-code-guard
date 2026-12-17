import json
import os
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
INSTALL = ROOT / "install.sh"
GUARD = ROOT / "claude/skills/code-quality/bin/code-guard"
VALID = "Dateien prüfen und Änderungen speichern"
FIXTURE_REFERENCE = "#" + str(7)
SECRET_MARKER = "VERTRAULICHER_TESTMARKER"


def run(project, *command, expected=0, input_data=None):
    env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    env.update(GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_EDITOR="true",
               GUARD_WEB_URL="")
    result = subprocess.run(command, cwd=project, env=env, input=input_data,
                            capture_output=True)
    output = (result.stdout + result.stderr).decode("utf-8", errors="replace")
    assert SECRET_MARKER not in output and "Traceback" not in output
    assert result.returncode == expected, (result.returncode, output)
    return output


def init(project):
    project.mkdir()
    run(project, "git", "init", "-q", "--template=")
    run(project, "git", "config", "user.name", "Fixture")
    run(project, "git", "config", "user.email", "fixture@example.test")
    (project / "Makefile").write_text("test:\n\t@true\n", encoding="utf-8")
    (project / ".ai").mkdir()


def profile(project, contents):
    (project / ".ai/guard-profile.yml").write_text(contents, encoding="utf-8")


def commit(project, message, *options, expected=0):
    return run(project, "git", "commit", "-q", "--allow-empty", *options,
               "-F", "-", expected=expected, input_data=message.encode("utf-8"))


def guard(project, expected_code, status):
    run(project, GUARD, "--only", "commit-message,test", "--no-color", expected=expected_code)
    reports = project / "docs/.guard"
    result = json.loads((reports / "results.json").read_text(encoding="utf-8"))
    assert {check["id"]: check["status"] for check in result["checks"]}["commit-message"] == status
    log = (reports / "logs/commit-message.log")
    output = log.read_text(encoding="utf-8") if log.exists() else ""
    assert SECRET_MARKER not in output and "Traceback" not in output
    return output


with tempfile.TemporaryDirectory() as tmp:
    temp = Path(tmp)
    project = temp / "Projekt mit Leerzeichen"
    init(project)
    hooks = project / ".githooks"
    hooks.mkdir()
    run(project, "git", "config", "core.hooksPath", ".githooks")
    pre_commit = hooks / "pre-commit"
    pre_commit.write_text("#!/bin/sh\nprintf 'aufgerufen\\n' >> pre-commit.log\n", encoding="utf-8")
    pre_commit.chmod(0o755)
    original_hook = pre_commit.read_bytes(), pre_commit.stat().st_mode
    original_config = (project / ".git/config").read_bytes()
    destination = hooks / "commit-msg"

    subdir = project / "Unterordner"
    subdir.mkdir()
    run(subdir, INSTALL, "--commit-msg", "--dry-run")
    assert not destination.exists()
    destination.symlink_to("fehlender-fremder-hook")
    assert "Vorhandener commit-msg-Hook bleibt bestehen" in run(
        subdir, INSTALL, "--commit-msg", "--force", expected=1)
    assert os.readlink(destination) == "fehlender-fremder-hook"
    destination.unlink()
    run(subdir, INSTALL, "--commit-msg")
    assert destination.resolve() == ROOT / ".githooks/commit-msg"
    assert "bereits installiert" in run(subdir, INSTALL, "--commit-msg")
    assert (project / ".git/config").read_bytes() == original_config
    assert (pre_commit.read_bytes(), pre_commit.stat().st_mode) == original_hook

    # A2: Der normale Commit-Pfad führt weiterhin pre-commit aus. Nach einem
    # abgelehnten Commit bleiben HEAD und Index für den erneuten Versuch erhalten.
    profile(project, "commit_ticketnummer: verboten\n")
    commit(project, VALID)
    head = run(project, "git", "rev-parse", "HEAD")
    staged = project / "neu.txt"
    staged.write_text("Testinhalt\n", encoding="utf-8")
    run(project, "git", "add", staged.name)
    invalid = f"Dateien pruefen\n\nRefs: {FIXTURE_REFERENCE}\n\n{SECRET_MARKER}"
    rejection = commit(project, invalid, expected=1)
    reasons = ("Ticketnummer ist in diesem Projekt verboten", "Echte Umlaute verwenden")
    assert all(reason in rejection for reason in reasons), rejection
    assert run(project, "git", "rev-parse", "HEAD") == head
    assert run(project, "git", "diff", "--cached", "--name-only") == "neu.txt\n"
    assert (project / "pre-commit.log").read_text(encoding="utf-8").splitlines() == ["aufgerufen"] * 2
    commit(project, VALID)
    assert run(project, "git", "diff", "--cached", "--name-only") == ""

    # A1: Das Guard-Ergebnis für dieselbe Nachricht und dasselbe Projektprofil
    # stimmt mit der Entscheidung des über die README installierten Hooks überein.
    guard(project, 0, "PASS")
    commit(project, invalid, "--no-verify")
    guard_rejection = guard(project, 1, "FAIL")
    findings = [line for line in rejection.splitlines() if line.startswith("BEFUND")]
    assert findings == [line for line in guard_rejection.splitlines() if line.startswith("BEFUND")]

    # Git entfernt Editor-Kommentare, behält sie bei nicht interaktiven Commits
    # im Standardmodus aber als Teil der Nachricht.
    commit(project, f"{VALID}\n\n{FIXTURE_REFERENCE}", "--edit")
    guard(project, 0, "PASS")
    assert reasons[0] in commit(project, f"{VALID}\n\n{FIXTURE_REFERENCE}", expected=1)
    run(project, "git", "config", "commit.cleanup", "strip")
    run(project, "git", "config", "core.commentChar", ";")
    commit(project, f"{VALID}\n\n; {FIXTURE_REFERENCE}")
    guard(project, 0, "PASS")
    staged.write_text(f"{FIXTURE_REFERENCE}\n", encoding="utf-8")
    run(project, "git", "add", staged.name)
    commit(project, VALID, "--edit", "--verbose")
    guard(project, 0, "PASS")
    run(project, "git", "config", "commit.cleanup", "scissors")
    cut = f"{VALID}\n\n; ------------------------ >8 ------------------------\n{FIXTURE_REFERENCE}"
    commit(project, cut, "--edit")
    guard(project, 0, "PASS")
    assert reasons[0] in commit(project, cut, expected=1)

    profile(project, "commit_ticketnummer: pflicht\n")
    assert "Ticketnummer fehlt" in commit(project, VALID, expected=1)
    commit(project, f"{VALID}\n\nRefs: {FIXTURE_REFERENCE}")
    guard(project, 0, "PASS")
    profile(project, "commit_ticketnummer: aus\n")
    assert "auf Deutsch formulieren" in commit(project, "Fix the problem", expected=1)
    profile(project, f"commit_ticketnummer: [{SECRET_MARKER}\n")
    assert "[commit-message/profil]" in commit(project, VALID, expected=1)
    profile(project, "commit_ticketnummer: verboten\nchecks_aus:\n"
                     "  - check: commit-message\n    grund: Prüfung im Test aussetzen.\n")
    commit(project, invalid)
    guard(project, 0, "SKIPPED")

    default_project = temp / "Standard"
    init(default_project)
    run(default_project, INSTALL, "--commit-msg")
    default_hook = default_project / ".git/hooks/commit-msg"
    assert default_hook.resolve() == ROOT / ".githooks/commit-msg"
    commit(default_project, "Fix the problem")
    guard(default_project, 0, "SKIPPED")
    profile(default_project, "commit_ticketnummer: verboten\n")
    assert "auf Deutsch formulieren" in commit(default_project, "Fix the problem", expected=1)
    default_hook.unlink()
    commit(default_project, "Fix the problem")
