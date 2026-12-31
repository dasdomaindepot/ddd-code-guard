"""Regressionstests mit lokalen Git-Repos und ohne externe Dienste."""

from html import unescape
import json
import shutil
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
from time import time


BIN = Path(__file__).resolve().parents[2] / "claude/skills/code-quality/bin"
sys.path.insert(0, str(BIN))
DIR = 'Änderung mit "Zitat"'
BAD_CATCH = "<?php\ntry { work(); } catch (\\Throwable $e) { echo $e; }\n"
BAD_MIGRATION = "<?php\nuse App\\Entity\\Order;\n"
ENV = dict(PATH=os.environ["PATH"], LANG="C.UTF-8", GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
           GIT_AUTHOR_NAME="Fixture", GIT_COMMITTER_NAME="Fixture",
           GIT_AUTHOR_EMAIL="fixture@example.invalid", GIT_COMMITTER_EMAIL="fixture@example.invalid",
           GIT_ALLOW_PROTOCOL="file")


def run(project, *args, **env):
    return subprocess.run(args, cwd=project, env=ENV | env, capture_output=True, text=True)


def git(project, *args):
    result = run(project, "git", *args)
    result.check_returncode()
    return result.stdout.strip()


def write(project, path, text):
    file = project / path
    file.parent.mkdir(parents=True, exist_ok=True)
    file.write_text(text)


def seed(repo):
    git(repo, "init", "-qb", "main")
    tracked = f"src/{DIR}/Tracked.php"
    write(repo, tracked, "<?php\n")
    write(repo, "Makefile", "test:\n\t@true\n")
    write(repo, ".gitignore", "docs/.guard/\n")
    write(repo, "phpstan.neon", "parameters:\n    level: 8\n")
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "Basis")
    git(repo, "branch", "basis")
    return tracked


def expect(label, result, rc, *needles):
    ok = result.returncode == rc and all(needle in result.stdout + result.stderr for needle in needles)
    print(f"{'OK' if ok else 'FEHLER'} {label} (Exit {result.returncode})")
    if not ok:
        print(result.stdout + result.stderr)
    return ok


def cases(repo):
    tracked = seed(repo)
    untracked = f"src/{DIR}/Untracked.php"
    for path in (tracked, untracked):
        write(repo, path, BAD_CATCH)
    result = run(repo, BIN / "check-error-visibility", repo, "basis")
    yield expect("error-visibility: versioniert und unversioniert", result, 1, tracked, untracked)

    tracked_migration = f"migrations/{DIR}/Tracked.php"
    untracked_migration = f"migrations/{DIR}/Untracked.php"
    for path in (tracked_migration, untracked_migration):
        write(repo, path, BAD_MIGRATION)
    git(repo, "add", "--", tracked_migration)
    result = run(repo, BIN / "check-migrations", repo, "basis")
    yield expect("migrations: neuer Diff-Pfad und unversionierter Pfad", result, 1,
                 tracked_migration, untracked_migration)
    # Der vorgelagerte Test auf Vorhandensein verwendet die Strings nur als Wahrheitswert.
    migrations = repo / "migrations"
    migrations.rename(repo / "saved")
    result = run(repo, BIN / "check-migrations", repo, "basis")
    yield expect("migrations: getrackter Sonderzeichenpfad genügt auch ohne Ordner", result, 0)
    (repo / "saved").rename(migrations)
    git(repo, "commit", "-qm", "Migration angelegt")
    git(repo, "commit", "--allow-empty", "-qm", "Leerer Commit", "-m", "Beschreibung")
    control_path = 'Ordner/mit\nZeilenumbruch "und Umlaut ö".txt'
    write(repo, control_path, "Beispiel\n")
    git(repo, "add", "--", control_path)
    git(repo, "commit", "-qm", "Zeilenumbruch im Dateinamen")
    git_history = runpy.run_path(str(BIN / "guard-security-audit"))["git_history"]
    history = git_history(repo)
    ok = all(text in history for text in (tracked_migration, control_path.replace("\n", r"\n"),
                                           "Leerer Commit", "Beschreibung"))
    print(f"{'OK' if ok else 'FEHLER'} security-audit: Dateiname aus Historie")
    yield ok

    result = run(repo, BIN / "code-guard", "--only", "test", "--base", "basis", "--quiet")
    yield expect("code-guard: Übersicht erzeugt", result, 0)
    report = repo / "docs/.guard/results.json"
    if result.returncode == 0:
        paths = json.loads(report.read_text())["git"]["changed_files"]
        ok = {tracked, untracked, tracked_migration, control_path}.issubset(paths)
        print(f"{'OK' if ok else 'FEHLER'} code-guard: Übersicht mit Originalpfaden")
        yield ok
    write(repo, "Makefile", f'test:\n\t@touch \'{DIR}/neu.txt\'\n')
    (repo / DIR).mkdir()
    result = run(repo, BIN / "code-guard", "--only", "test", "--quiet")
    yield expect("code-guard: Status meldet Seiteneffekt", result, 3, "UNSAFE")
    paths = json.loads(report.read_text())["side_effect"]["files"]
    ok = any(path.endswith(f"{DIR}/neu.txt") for path in paths)
    print(f"{'OK' if ok else 'FEHLER'} code-guard: Status nennt Originalpfad")
    yield ok
    write(repo, "Makefile", "test:\n\t@true\n")

    result = run(repo, BIN / "code-guard", "--only", "test", "--quiet")
    yield expect("guard-ergebnis: frische Basis erzeugt", result, 0)
    # Mtime absichtlich nach dem Bericht, ohne Wartezeit und ohne andere neue Dateien.
    renamed = f"src/{DIR}/Rename -> Ziel.php"
    git(repo, "mv", "--", tracked, renamed)
    mtime = time() + 60
    os.utime(repo / renamed, (mtime, mtime))
    result = run(repo, BIN / "guard-ergebnis", repo)
    yield expect("guard-ergebnis: neueres Änderungsdatum", result, 2, "VERALTET", renamed)


def nested(repo):
    git(repo, "init", "-qb", "main")
    project = repo / 'Projekt mit "Zitat" und Umlaut ö'
    path = f"src/{DIR}/Example.php"
    write(project, path, "<?php\n")
    write(project, "phpstan.neon", "parameters:\n    level: 8\n")
    write(project, "Makefile", "test:\n\t@true\n")
    write(project, ".gitignore", "docs/.guard/\n")
    write(repo, "other/phpstan.neon", "parameters:\n    level: 8\n")
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "Basis")
    git(repo, "branch", "basis")
    write(project, path, "<?php\n// @phpstan-ignore-next-line\nwork();\n")
    result = run(project, BIN / "check-gate-integrity", project, "basis")
    yield expect("gate-integrity: getrackte Änderung im Unterprojekt", result, 1, path, "G5")
    git(repo, "restore", "--", str(project / path))
    write(repo, "other/phpstan.neon", "parameters:\n    level: 0\n")
    result = run(project, BIN / "check-gate-integrity", project, "basis")
    yield expect("gate-integrity: fremde Änderung außerhalb des Unterprojekts", result, 0)
    write(project, "phpstan.neon", "parameters:\n    level: 4\n")
    result = run(project, BIN / "check-gate-integrity", project, "basis")
    yield expect("gate-integrity: Basisinhalt im Unterprojekt", result, 1, "G1", "8 auf 4")
    git(repo, "add", "--", str(project / "phpstan.neon"))
    git(repo, "commit", "-qm", "Konfiguration angepasst", "-m", "Guard-Ausnahme: gewollter Testfall")
    result = run(project, BIN / "check-gate-integrity", project, "basis")
    yield expect("gate-integrity: Commit-Ausnahme im Unterprojekt", result, 0, "Guard-Ausnahme")
    write(project, "CHANGELOG.md", "Änderung\n")
    git(repo, "add", "--", str(project / "CHANGELOG.md"))
    git(repo, "commit", "-qm", "Änderungsprotokoll")
    result = run(project, BIN / "check-gate-integrity", project, "basis")
    yield expect("gate-integrity: verbotener Pfad im Commit des Unterprojekts", result, 1, "G10] CHANGELOG.md:")

    write(project, path, BAD_CATCH)
    result = run(project, BIN / "check-error-visibility", project, "basis")
    yield expect("error-visibility: Diff im Unterprojekt", result, 1, path)
    migration = f"migrations/{DIR}/New.php"
    write(project, migration, BAD_MIGRATION)
    git(repo, "add", "--", str(project / migration))
    result = run(project, BIN / "check-migrations", project, "basis")
    yield expect("migrations: Diff im Unterprojekt", result, 1, migration)
    result = run(project, BIN / "code-guard", "--only", "test", "--base", "basis", "--quiet")
    yield expect("code-guard: Übersicht im Unterprojekt", result, 0)
    changed = json.loads((project / "docs/.guard/results.json").read_text())["git"]["changed_files"]
    ok = set(changed) == {path, migration, "phpstan.neon", "CHANGELOG.md"}
    print(f"{'OK' if ok else 'FEHLER'} code-guard: Übersicht ausschließlich mit Projektpfaden")
    yield ok
    mtime = time() + 60
    os.utime(project / path, (mtime, mtime))
    result = run(project, BIN / "guard-ergebnis", project)
    yield expect("guard-ergebnis: Änderungsdatum im Unterprojekt", result, 2, "VERALTET", path)
    result = run(project, BIN / "guard-weekly", "--status")
    yield expect("weekly: Pfade aus Projekt und Geschwistern", result, 0,
                 "../other/phpstan.neon", migration)


def nested_phpcs(repo):
    git(repo, "init", "-qb", "main")
    project = repo / DIR
    strict = '<ruleset><rule ref="PSR12"/></ruleset>\n'
    weak = "<ruleset></ruleset>\n"
    write(project, "phpcs.xml", strict)
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "Regelwerk im Unterprojekt")

    write(project, "phpcs.xml", weak)
    result = run(project, BIN / "check-gate-integrity", project, "HEAD")
    yield expect("gate-integrity: PHPCS-Abschwächung im Unterprojekt", result, 1,
                 "G3] phpcs.xml: <rule ref>-Eintrag entfernt")

    write(project, "phpcs.xml", '<ruleset><rule ref="PSR12"/><rule ref="Generic"/></ruleset>\n')
    result = run(project, BIN / "check-gate-integrity", project, "HEAD")
    yield expect("gate-integrity: PHPCS-Verschärfung im Unterprojekt", result, 0)
    git(project, "restore", "--", "phpcs.xml")

    write(repo, "phpcs.xml", weak)
    write(project, "phpcs.xml.dist", weak)
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "Abweichende Regelwerke")
    write(project, "phpcs.xml", weak)
    result = run(project, BIN / "check-gate-integrity", project, "HEAD")
    yield expect("gate-integrity: PHPCS-Regelwerk der Repo-Wurzel ohne Einfluss", result, 1,
                 "G3] phpcs.xml: <rule ref>-Eintrag entfernt")
    (project / "phpcs.xml").unlink()
    result = run(project, BIN / "check-gate-integrity", project, "HEAD")
    yield expect("gate-integrity: PHPCS-Wechsel der wirksamen Konfiguration im Unterprojekt", result, 1,
                 "G3] phpcs.xml.dist:", "bisher wirksam: phpcs.xml")


def weekly(repo):
    seed(repo)
    path = f"{DIR}/local.txt"
    second = f"{DIR}/z-local.txt"
    write(repo, path, "basis\n")
    write(repo, second, "basis\n")
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "Datei vorhanden")
    git(repo, "switch", "-qc", "develop")
    write(repo, path, "develop\n")
    git(repo, "commit", "-qam", "Andere Version")
    git(repo, "switch", "-q", "main")
    write(repo, path, "lokal\n")
    result = run(repo, BIN / "guard-weekly", "--status", "--ignore-dirty", path)
    yield expect("weekly: Pfadfilter für geduldete Datei", result, 0, "Worktree:     sauber", path)
    write(repo, second, "auch lokal\n")
    shim = repo.parent / "weekly-bin/git"
    shim.parent.mkdir()
    shim.write_text("""#!/bin/bash
if [[ "$1" == checkout && "${@: -1}" == *z-local.txt ]]; then exit 42; fi
exec "$REAL_GIT" "$@"
""")
    shim.chmod(0o755)
    result = run(repo, BIN / "guard-weekly", "--agent", "none", "--no-commit", "--no-push",
                 "--ignore-dirty", "*local.txt*", PATH=f"{shim.parent}:{ENV['PATH']}", REAL_GIT=shutil.which("git"))
    yield expect("weekly: Fehler beim Zurücksetzen der zweiten Datei", result, 13,
                 "Geduldete Datei konnte nicht zurückgesetzt werden", "Zurueckgeschrieben")
    ok = ((repo / path).read_text() == "lokal\n" and (repo / second).read_text() == "auch lokal\n"
          and git(repo, "branch", "--show-current") == "main")
    print(f"{'OK' if ok else 'FEHLER'} weekly: lokale Inhalte nach vorzeitigem Abbruch wiederhergestellt")
    yield ok
    stub = repo.parent / "guard-stub"
    stub.write_text("""#!/bin/bash
set -eu
cd "$2"
test "$(git branch --show-current)" = develop
mkdir -p docs/.guard
printf '{"verdict":"PASS","counts":{},"checks":[]}\n' > docs/.guard/results.json
""")
    stub.chmod(0o755)
    result = run(repo, BIN / "guard-weekly", "--agent", "none", "--no-commit", "--no-push",
                 "--ignore-dirty", "*local.txt*", GUARD_WEEKLY_CODE_GUARD=str(stub))
    ok = (result.returncode == 0 and "Beiseite gelegt" in result.stdout
          and (repo / path).read_text() == "lokal\n" and git(repo, "branch", "--show-current") == "main")
    print(f"{'OK' if ok else 'FEHLER'} weekly: geduldete Datei gesichert und zurückgeschrieben (Exit {result.returncode})")
    if not ok:
        print(result.stdout + result.stderr)
    yield ok


def weekly_side_effect(repo):
    git(repo, "init", "-qb", "main")
    project = repo / "project"
    affected = f"{DIR}/changed.txt"
    local = f"{DIR}/local.txt"
    outside = f"{DIR}/outside.txt"
    for path in (affected, local):
        write(project, path, "basis\n")
    write(project, ".gitignore", "docs/.guard/\n")
    write(repo, outside, "basis\n")
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "Basis")
    git(repo, "branch", "develop")
    write(project, local, "lokal\n")

    stubs = repo.parent / "side-effect-bin"
    stubs.mkdir()
    guard = stubs / "guard"
    guard.write_text("""#!/bin/bash
set -eu
test "$(git branch --show-current)" = develop
test "$(cat -- "$LOCAL_PATH")" = basis
mkdir -p docs/.guard
printf '{"verdict":"UNSAFE","checks":[]}\n' > docs/.guard/results.json
if [ "${OUTSIDE_ONLY:-0}" = 0 ]; then
    printf 'Seiteneffekt\n' > "$AFFECTED_PATH"
fi
printf 'Fremder Seiteneffekt\n' > "$OUTSIDE_PATH"
exit 3
""")
    curl = stubs / "curl"
    curl.write_text("""#!/bin/bash
set -eu
while [ "$#" -gt 1 ]; do
    case "$1" in
        -o) output="$2"; shift ;;
        -X) method="$2"; shift ;;
        --data-binary) body="$2"; shift ;;
    esac
    shift
done
case "$method $1" in
    "GET http://127.0.0.1/tasks?"*) printf '[]' > "$output" ;;
    "PUT http://127.0.0.1/projects/1/tasks")
        printf '%s' "$body" > "$TASK"
        printf '{}' > "$output" ;;
    *) exit 42 ;;
esac
printf '200'
""")
    for stub in (guard, curl):
        stub.chmod(0o755)
    task = stubs / "task"
    args = (BIN / "guard-weekly", "--no-push", "--vikunja-project", "1",
            "--ignore-dirty", local)
    env = dict(PATH=f"{stubs}:{ENV['PATH']}", GUARD_WEEKLY_CODE_GUARD=str(guard),
               VIKUNJA_BASE_URL="http://127.0.0.1", VIKUNJA_API_TOKEN="fixture-token", TASK=str(task),
               LOCAL_PATH=local, AFFECTED_PATH=affected, OUTSIDE_PATH=f"../{outside}")

    git(project, "add", "--", local)
    result = run(project, *args, "--agent", "none", **env)
    yield expect("weekly: vorgemerkter geduldeter Pfad sperrt", result, 10, local, "nicht sauber")
    yield git(project, "diff", "--cached", "--name-only", "-z", "--relative") == local + "\0"
    git(project, "restore", "--staged", "--", local)

    result = run(project, *args, "--agent", "none", **env)
    yield expect("weekly: fremder Seiteneffekt wird sichtbar, Todo-Modus läuft weiter", result, 0,
                 f"../{outside}", f"Zurückgesetzt: {affected}", "1 Tasks angelegt")
    description = unescape(json.loads(task.read_text())["description"]) if task.exists() else ""
    ok = ("Seiteneffekt" in description and affected in description and f"../{outside}" in description
          and local not in description and (project / affected).read_text() == "basis\n"
          and (repo / outside).read_text() == "Fremder Seiteneffekt\n"
          and (project / local).read_text() == "lokal\n"
          and git(repo, "branch", "--show-current") == "main")
    print(f"{'OK' if ok else 'FEHLER'} weekly: Todo und Dateien nach Seiteneffekt")
    yield ok

    git(repo, "restore", "--", outside)
    task.unlink(missing_ok=True)
    result = run(project, *args, "--security-audit", "--agent", "true", **env, OUTSIDE_ONLY="1")
    yield expect("weekly: Sicherheits-Todo bei rein fremdem Seiteneffekt", result, 15,
                 f"../{outside}", "1 Tasks angelegt")
    description = unescape(json.loads(task.read_text())["description"]) if task.exists() else ""
    yield (f"../{outside}" in description and "nicht zurückgesetzt" in description
           and affected not in description and (repo / outside).read_text() == "Fremder Seiteneffekt\n"
           and (project / local).read_text() == "lokal\n")


def errors(repo):
    seed(repo)
    write(repo, "src/Tracked.php", "<?php\n")
    write(repo, "migrations/Tracked.php", "<?php\n")
    git(repo, "add", ".")
    git(repo, "commit", "-qm", "Prüfpfade vorhanden")
    stub = repo.parent / "bin/git"
    stub.parent.mkdir()
    stub.write_text("""#!/bin/bash
command="$1"
if [[ "$command" == -C ]]; then command="$3"; fi
if [[ "$command" == "$FAIL_GIT" && ( -z "$FAIL_OPTION" || " $* " == *" $FAIL_OPTION "* ) ]]; then
    printf 'Teilpfad\\0'
    echo fixture-secret >&2
    exit 42
fi
exec "$REAL_GIT" "$@"
""")
    stub.chmod(0o755)
    env = dict(PATH=f"{stub.parent}:{ENV['PATH']}", REAL_GIT=shutil.which("git"))
    for script, args, command, option, rc, message in (
        ("check-error-visibility", (repo, "basis"), "diff", "--name-only", 2, "Geänderte Pfade nicht ermittelbar"),
        ("check-error-visibility", (repo, "basis"), "ls-files", "--others", 2, "Geänderte Pfade nicht ermittelbar"),
        ("check-migrations", (repo, "basis"), "ls-files", "", 2, "Migrationspfade nicht ermittelbar"),
        ("check-migrations", (repo, "basis"), "diff", "--name-only", 2, "Migrationspfade nicht ermittelbar"),
        ("check-gate-integrity", (repo, "basis"), "ls-files", "--others", 2, "Geänderte Pfade nicht ermittelbar"),
        ("check-gate-integrity", (repo, "basis"), "diff", "--no-renames", 2, "Geänderte Pfade nicht ermittelbar"),
        ("code-guard", ("--only", "test"), "diff", "--name-only", 2, "Kann geänderte Git-Pfade nicht ermitteln"),
        ("code-guard", ("--only", "test"), "status", "", 2, "Kann Worktree-Zustand"),
        ("guard-weekly", ("--status",), "status", "", 13, "Git-Status kann nicht ermittelt werden"),
        ("guard-weekly", ("--no-push",), "status", "", 13, "Git-Status kann nicht ermittelt werden"),
    ):
        result = run(repo, BIN / script, *args, **env, FAIL_GIT=command, FAIL_OPTION=option)
        yield expect(f"{script}: Fehler in {command} {option}", result, rc, message)
        yield "fixture-secret" not in result.stderr + result.stdout
        yield "Traceback" not in result.stderr + result.stdout

    try:
        runpy.run_path(str(BIN / "guard-security-audit"))["git_history"](repo / "fehlt")
    except ValueError as error:
        yield str(error) == "Git-Historie nicht lesbar; Stufe historie kann nicht laufen"
    else:
        yield False

    result = run(repo, BIN / "code-guard", "--only", "test", "--quiet")
    yield expect("guard-ergebnis: vorhandenes grünes Ergebnis", result, 0)
    (repo / ".git/index").write_text("fixture-secret")
    result = run(repo, BIN / "guard-ergebnis", repo)
    yield expect("guard-ergebnis: defekter Index", result, 2, "UNMESSBAR")
    yield "fixture-secret" not in result.stderr + result.stdout
    yield "Traceback" not in result.stderr + result.stdout


with tempfile.TemporaryDirectory() as work:
    home = Path(work) / "home"
    home.mkdir()
    ENV["HOME"] = str(home)
    outcomes = []
    for exercise in (cases, nested, nested_phpcs, weekly, weekly_side_effect, errors):
        repo = Path(work) / exercise.__name__
        repo.mkdir()
        outcomes.extend(exercise(repo))
    sys.exit(0 if all(outcomes) else 1)
