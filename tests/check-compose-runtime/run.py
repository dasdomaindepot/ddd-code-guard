"""Regressionstests mit lokalem Git und einer Docker-Attrappe."""

import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent
BIN = HERE.parents[1] / "claude" / "skills" / "code-quality" / "bin"


def exercise(work):
    root = work / "project"
    root.mkdir()
    mock = work / "bin"
    mock.mkdir()
    shutil.copyfile(HERE / "docker", mock / "docker").chmod(0o755)
    env = {
        **os.environ,
        "PATH": f"{mock}:{os.environ['PATH']}",
        "COMPOSE_PROJECT_NAME": "foreign",
        "MOCK_DIR": str(work),
        "GUARD_WEB_URL": "",
        "DOCKER_CONFIG": str(work / "empty-docker-config"),
        "GIT_AUTHOR_NAME": "Fixture", "GIT_AUTHOR_EMAIL": "fixture@example.invalid",
        "GIT_COMMITTER_NAME": "Fixture", "GIT_COMMITTER_EMAIL": "fixture@example.invalid",
    }
    for key in ("DOCKER_HOST", "DOCKER_CONTEXT", "GUARD_COMPOSE_RUNTIME_TIMEOUT",
                "GIT_DIR", "GIT_COMMON_DIR", "GIT_INDEX_FILE", "GIT_WORK_TREE"):
        env.pop(key, None)

    def git(*args):
        return subprocess.check_output(
            ["git", "-c", "core.hooksPath=/dev/null", *args], env=env, cwd=root,
        ).decode().strip()

    def commit(*files):
        git("add", "--", *files)
        git("commit", "-qm", "Lokaler Prüfstand")
        return git("rev-parse", "HEAD")

    (work / "foreign").write_text("fremder Container und fremdes Netz")
    (root / "compose.yaml").write_text("services: {}\n")
    (root / "Makefile").write_text("build:\n\t@exit 91\n")
    (root / "Dockerfile").write_text("FROM scratch\n")
    (root / "app").mkdir()
    (root / "app" / "payload").write_text("Test")
    (root / "docker" / "php" / "cron.d").mkdir(parents=True)
    job = Path("docker/php/cron.d/tasks")
    executables = work / "executables"
    executables.mkdir()
    for name in ("app-job", "next-job"):
        (executables / name).write_text("#!/bin/sh\nexit 88\n")
        (executables / name).chmod(0o755)
    (root / job).write_text(
        f'PATH="{executables}"\n*/5 * * * * worker app-job fixture-secret\n'
        f"PATH={executables}\n@hourly worker next-job\n",
    )
    git("init", "-q")
    base = commit(".")
    phase_log = work / "phases"
    sequence = ["context", "info", "config", "build", "up", "exec", "exec",
                "down", "check-container", "check-network"]

    def invoke(exit_code, phases, mode="", expected="", *, via_guard=None, limit="15", ref=base):
        phase_log.unlink(missing_ok=True)
        args = [BIN / "check-compose-runtime", root, "--base", ref]
        if via_guard is not None:
            args = [BIN / "code-guard", "--project", root, "--base", ref,
                    "--quiet", "--only", "compose-runtime", *via_guard]
        result = subprocess.run(
            args, env={**env, "MOCK_MODE": mode, "GUARD_COMPOSE_RUNTIME_TIMEOUT": limit},
            capture_output=True, text=True, timeout=30, check=False,
        )
        output = result.stdout + result.stderr
        assert result.returncode == exit_code, (result.returncode, output)
        log = phase_log.read_text().splitlines() if phase_log.exists() else []
        assert log == phases, (log, phases, output)
        assert expected in output, output
        assert "fixture-secret" not in output and "Traceback" not in output
        assert (work / "own").exists() == (mode == "cleanup-failure")
        assert (work / "foreign").read_text() == "fremder Container und fremdes Netz"
        if via_guard is not None:
            check = json.loads((root / "docs/.guard/results.json").read_text())["checks"][0]
            assert "fixture-secret" not in json.dumps(check)
            return check["status"]

    # Ohne passenden Diff und ohne --full findet kein Build statt.
    (root / "readme.md").write_text("Unbeteiligte Änderung")
    invoke(78, [], expected="Keine Compose-, Make-, Dockerfile- oder Cron-Änderung")
    (root / "Makefile").write_text("build:\n\t@exit 90\n")
    assert invoke(1, [], via_guard=[]) == "SKIPPED"
    assert invoke(0, sequence, via_guard=["--full"]) == "PASS"

    # Compose-Änderung im Commit, Cron-Änderung unversioniert, Make-Datei gelöscht.
    git("restore", "Makefile")
    (root / "compose.yaml").write_text("services: {} # geänderter Stand\n")
    compose_commit = commit("compose.yaml")
    invoke(0, sequence)
    (root / "addon.cron").write_text("# neuer Zeitplan\n")
    invoke(0, sequence, ref=compose_commit)
    (root / "addon.cron").unlink()
    (root / "Makefile").unlink()
    invoke(0, sequence, ref=compose_commit)
    git("restore", "Makefile")

    # Nur der erste Job hat einen falschen PATH. Der zweite wird weiter geprüft.
    good = (root / job).read_text()
    (root / job).write_text(good.replace(str(executables), "/nicht-vorhanden", 1))
    invoke(1, sequence, ref=compose_commit,
           expected=f'"{job}":2: Cron-Job findet einen Befehl über seinen PATH nicht')
    (root / job).write_text(good)

    assert invoke(1, ["context", "info"], "offline", via_guard=["--full"]) == "MISSING"
    invoke(77, ["context", "info"], "old")
    invoke(77, ["context"], "remote")
    for mode in ("external", "namespace", "outside-bind", "driver-volume"):
        invoke(77, sequence[:3], mode)
    invoke(1, sequence[:3], "config-failure", "Compose-Konfiguration fehlgeschlagen")
    invoke(77, sequence[:4] + sequence[-3:], "network", "Netzwerkzugriff nicht verfügbar")
    invoke(1, sequence[:4] + sequence[-3:], "build-failure", "Compose-Build fehlgeschlagen")
    invoke(1, sequence[:5] + sequence[-3:], "start-failure", "Dienststart fehlgeschlagen")
    invoke(1, sequence[:5] + sequence[-3:], "timeout", "Zeitlimit überschritten", limit="2")
    invoke(0, sequence[:-2] + ["check-container"] + sequence[-3:], "cleanup-retry")
    invoke(1, sequence[:-2] + ["check-container", "down", "check-container"],
           "cleanup-failure", "konnte nicht vollständig abgebaut werden")
    (work / "own").unlink()
    invoke(1, [], expected="erwartet 1 bis 3500 Sekunden", limit="0")

    # SIGTERM trifft den Checker, während 'up' bereits Testressourcen hält.
    (work / "started").unlink()
    phase_log.unlink(missing_ok=True)
    with subprocess.Popen(
        [BIN / "check-compose-runtime", root, "--base", base],
        env={**env, "MOCK_MODE": "interrupt"}, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True,
    ) as process:
        deadline = time.monotonic() + 10
        while not (work / "started").exists() and process.poll() is None and time.monotonic() < deadline:
            time.sleep(0.02)
        started = (work / "started").is_file()
        if process.poll() is None:
            process.send_signal(signal.SIGTERM)
        output, _ = process.communicate(timeout=25)
        assert started and process.returncode == 1, output
        assert "Compose-Testlauf abgebrochen" in output, output
        assert not (work / "own").exists()
        assert phase_log.read_text().splitlines() == sequence[:5] + sequence[-3:]


with tempfile.TemporaryDirectory(prefix="guard-compose-test-") as directory:
    exercise(Path(directory))
