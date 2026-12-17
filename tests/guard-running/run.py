import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from test_wait import process_group, wait_limit, wait_until


GUARD = Path(__file__).resolve().parents[2] / "claude/skills/code-quality/bin/code-guard"
MARKER = Path("docs/.guard/running")


def guard_command(project):
    return [str(GUARD), "--project", str(project), "--only", "test", "--quiet"]


def run_guard(project, env, expected=0, *options):
    with process_group(
        [*guard_command(project), *options], env=env,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ) as guard:
        stdout, stderr = guard.communicate(timeout=wait_limit())
        assert guard.returncode == expected, (guard.returncode, stdout, stderr)
        return stdout, stderr


def process_start(pid):
    return Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()[19]


def check_signal(project, other_worktree, env, sig):
    marker = project / MARKER
    ready = Path(env["READY_FILE"])
    ready.unlink(missing_ok=True)
    with process_group(
        guard_command(project), env={**env, "BLOCK_COMPOSE": "1"},
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ) as guard:
        # Docker meldet, sobald die frühe Ermittlung des PHP-Containers läuft.
        wait_until(ready.is_file, "Startmarke der Docker-Attrappe", wait_limit(), guard)
        original = marker.read_bytes()
        content = json.loads(original)
        assert content["pid"] == guard.pid and content["start_ticks"] == process_start(guard.pid)
        assert content["boot_id"] == Path("/proc/sys/kernel/random/boot_id").read_text().strip()
        assert "T" in content["started_at"]

        if sig == signal.SIGTERM:
            _, stderr = run_guard(project / "subproject", env, 2)
            assert "läuft bereits" in stderr
            assert marker.read_bytes() == original
            run_guard(other_worktree, env)
            assert not (other_worktree / MARKER).exists()
            assert marker.read_bytes() == original

        os.killpg(guard.pid, sig)
        output = guard.communicate(timeout=wait_limit())
        expected = -sig if sig == signal.SIGKILL else 128 + sig
        assert guard.returncode == expected, (sig, guard.returncode, output)
        if sig == signal.SIGKILL:
            assert marker.read_bytes() == original
            assert not Path(f"/proc/{guard.pid}").exists()
            run_guard(project, env)
        assert not marker.exists()


def main(work):
    project = work / "project"
    other_worktree = work / "other-worktree"
    project.mkdir()
    (project / "subproject").mkdir()
    for subproject in [project, project / "subproject"]:
        (subproject / "Makefile").write_text("test:\n\t@true\n")
    (project / "compose.yaml").touch()
    subprocess.run(["git", "init", "-q", str(project)], check=True)
    subprocess.run(
        ["git", "-C", str(project), "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
         "-c", "commit.gpgSign=false", "-c", "core.hooksPath=/dev/null", "commit", "-qm", "Fixture",
         "--allow-empty"], check=True,
    )
    subprocess.run(
        ["git", "-C", str(project), "worktree", "add", "-qd", str(other_worktree)], check=True
    )
    (other_worktree / "Makefile").write_text("test:\n\t@true\n")

    stub_bin = work / "bin"
    stub_bin.mkdir()
    docker = stub_bin / "docker"
    docker.write_text(
        '#!/bin/sh\n'
        '[ "$*" = "compose ps --services --filter status=running" ] || exit 99\n'
        'if [ "${BLOCK_COMPOSE:-0}" = 1 ]; then\n'
        '    touch "$READY_FILE"\n'
        '    exec sleep infinity\n'
        'fi\n'
    )
    docker.chmod(0o755)
    # Der Test prüft Guard-Signale. Der Check bleibt für den Abbruch in dessen Gruppe.
    timeout = stub_bin / "timeout"
    timeout.write_text('#!/bin/sh\nexec "$SELFTEST_TIMEOUT_BIN" --foreground "$@"\n')
    timeout.chmod(0o755)
    env = {
        **os.environ,
        "PATH": f"{stub_bin}:{os.environ['PATH']}",
        "READY_FILE": str(work / "ready"),
        "SELFTEST_TIMEOUT_BIN": shutil.which("timeout"),
    }
    for name in ("GUARD_WEB_URL", "BLOCK_COMPOSE"):
        env.pop(name, None)

    marker = project / MARKER
    run_guard(project, env, 0, "--list")
    assert not marker.parent.exists()
    run_guard(project, env)
    assert not marker.exists()
    (project / "Makefile").write_text("test:\n\t@false\n")
    run_guard(project, env, 1)
    assert not marker.exists()
    (project / "Makefile").write_text("test:\n\t@true\n")

    for sig in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP, signal.SIGKILL):
        check_signal(project, other_worktree, env, sig)

    # Eine lebende PID mit anderer Startzeit gehört einem anderen Prozess.
    marker.write_text(json.dumps({
        "pid": os.getpid(),
        "boot_id": Path("/proc/sys/kernel/random/boot_id").read_text().strip(),
        "start_ticks": str(int(process_start(os.getpid())) + 1),
        "started_at": "2026-01-01T00:00:00+00:00",
    }))
    run_guard(project, env)
    assert not marker.exists()

    marker.write_text("ungueltiger-testwert")
    stdout, stderr = run_guard(project, env, 2)
    assert marker.read_text() == "ungueltiger-testwert"
    assert "ungueltiger-testwert" not in stdout + stderr


if __name__ == "__main__":
    with TemporaryDirectory() as work:
        main(Path(work))
