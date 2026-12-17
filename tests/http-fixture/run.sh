#!/usr/bin/env bash
# Prüft die Bereinigung laufender HTTP-Fixtures bei Erfolg, Fehler und Signal.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Auch beim Start aus einer normalen Shell muss der Kindprozess SIG_IGN überwinden.
env --ignore-signal=HUP,INT,TERM python3 - "$HERE" <<'PY'
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(sys.argv[1]).parent))
from test_wait import process_group, wait_limit, wait_until

helper = Path(sys.argv[1]).parent / "http-fixture.sh"
script = """
    source "$1"
    fixture_server_setup "$2"
    exec 3>"$2/lock3" 8>"$2/lock8" {slot_fd}>"$2/lock-slot"
    flock -n 3
    flock -n 8
    flock -n "$slot_fd"
    start_http_fixture "$2"
    start_http_fixture "$2"
    if flock -n "$2/lock-slot" true; then
        echo "Testshell hat die Slot-Sperre vorzeitig freigegeben" >&2
        exit 1
    fi
    exec 3>&- 8>&- {slot_fd}>&-
    for lock in "$2"/lock*; do
        if ! flock -n "$lock" true; then
            echo "Fixture-Server hält noch die Sperre ${lock##*/}" >&2
            exit 1
        fi
    done
    printf '%s\\n' "${fixture_server_pids[@]}" > "$3.tmp"
    mv -- "$3.tmp" "$3"
    read -r status
    [[ "$status" == ok ]]
"""

limit = wait_limit()
for action, expected in (("ok", 0), ("fail", 1), ("HUP", 129), ("INT", 130), ("TERM", 143)):
    with tempfile.TemporaryDirectory() as tmp:
        fixture = Path(tmp) / "fixture"
        fixture.mkdir()
        ready = Path(tmp) / "pids"
        with process_group(
            ["bash", "-euc", script, "http-fixture-test", helper, fixture, ready],
            stdin=subprocess.PIPE, text=True,
        ) as child:
            wait_until(ready.is_file, f"{action}: Startmarke der HTTP-Fixtures", limit, child)
            if action in ("ok", "fail"):
                child.communicate(action + "\n", timeout=limit)
            else:
                child.send_signal(getattr(signal, "SIG" + action))
                child.wait(timeout=limit)

            pids = [int(pid) for pid in ready.read_text().splitlines()]
            assert len(pids) == 2, f"{action}: HTTP-Fixtures fehlen"
            assert child.returncode == expected, f"{action}: Exit {child.returncode} statt {expected}"
            assert not fixture.exists(), f"{action}: Fixture-Verzeichnis übrig"
            for pid in pids:
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    continue
                raise AssertionError(f"{action}: Fixture-Server {pid} läuft noch")

print("OK: HTTP-Fixtures bei Erfolg, Fehler, HUP, INT und TERM beendet; Sperren freigegeben")
PY
