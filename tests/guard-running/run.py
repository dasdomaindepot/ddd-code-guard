import json
import os
from pathlib import Path
import signal
import subprocess
from tempfile import TemporaryDirectory
import time


GUARD = Path(__file__).resolve().parents[2] / "claude/skills/code-quality/bin/code-guard"
MARKER = Path("docs/.guard/running")


def guard_command(project):
    return [str(GUARD), "--project", str(project), "--only", "test", "--quiet"]


def run_guard(project, env, expected=0, *options):
    result = subprocess.run(
        [*guard_command(project), *options], env=env, capture_output=True, text=True, timeout=10
    )
    assert result.returncode == expected, (result.returncode, result.stdout, result.stderr)
    return result


def process_start(pid):
    return Path(f"/proc/{pid}/stat").read_text().rsplit(") ", 1)[1].split()[19]


def check_signal(project, other_worktree, env, sig):
    marker = project / MARKER
    ready = Path(env["READY_FILE"])
    ready.unlink(missing_ok=True)
    with subprocess.Popen(
        guard_command(project), env={**env, "BLOCK_COMPOSE": "1"}, start_new_session=True,
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    ) as guard:
        try:
            # Docker meldet, sobald die frühe Ermittlung des PHP-Containers läuft.
            deadline = time.monotonic() + 10
            while not ready.exists() and guard.poll() is None and time.monotonic() < deadline:
                time.sleep(0.01)
            assert ready.exists(), "Docker-Attrappe wurde nicht erreicht"
            original = marker.read_bytes()
            content = json.loads(original)
            assert content["pid"] == guard.pid and content["start_ticks"] == process_start(guard.pid)
            assert content["boot_id"] == Path("/proc/sys/kernel/random/boot_id").read_text().strip()
            assert "T" in content["started_at"]

            if sig == signal.SIGTERM:
                result = run_guard(project / "subproject", env, 2)
                assert "läuft bereits" in result.stderr
                assert marker.read_bytes() == original
                run_guard(other_worktree, env)
                assert not (other_worktree / MARKER).exists()
                assert marker.read_bytes() == original

            os.killpg(guard.pid, sig)
            output = guard.communicate(timeout=10)
            expected = -sig if sig == signal.SIGKILL else 128 + sig
            assert guard.returncode == expected, (sig, guard.returncode, output)
            if sig == signal.SIGKILL:
                assert marker.read_bytes() == original
                assert not Path(f"/proc/{guard.pid}").exists()
                run_guard(project, env)
            assert not marker.exists()
        finally:
            if guard.poll() is None:
                os.killpg(guard.pid, signal.SIGKILL)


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
        '    exec sleep 30\n'
        'fi\n'
    )
    docker.chmod(0o755)
    env = {**os.environ, "PATH": f"{stub_bin}:{os.environ['PATH']}", "READY_FILE": str(work / "ready")}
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
    result = run_guard(project, env, 2)
    assert marker.read_text() == "ungueltiger-testwert"
    assert "ungueltiger-testwert" not in result.stdout + result.stderr


if __name__ == "__main__":
    with TemporaryDirectory() as work:
        main(Path(work))
