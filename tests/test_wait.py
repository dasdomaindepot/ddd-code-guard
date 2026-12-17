"""Gemeinsame Warte- und Aufräumlogik für die Selbsttests."""

from contextlib import contextmanager, suppress
import math
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import time


def wait_limit():
    try:
        seconds = float(os.environ.get("SELFTEST_WAIT_SECONDS", "60"))
        if math.isfinite(seconds) and seconds > 0:
            return seconds
    except ValueError:
        pass
    sys.exit("FEHLER: SELFTEST_WAIT_SECONDS muss eine positive, endliche Sekundenzahl sein")


def wait_until(ready, description, seconds, process=None):
    deadline = time.monotonic() + seconds
    while not ready():
        if process is not None and process.poll() is not None:
            sys.exit(f"FEHLER: {description} fehlt (Prozess beendet mit Exit {process.returncode})")
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            sys.exit(f"FEHLER: {description} fehlt nach {seconds:g} s")
        time.sleep(min(0.05, remaining))


@contextmanager
def process_group(command, **kwargs):
    # Bash kann beim Start ignorierte Signale später nicht per trap fangen.
    command = ["env", "--default-signal=HUP,INT,TERM", "--", *command]
    with subprocess.Popen(command, start_new_session=True, **kwargs) as process:
        try:
            yield process
        except subprocess.TimeoutExpired as error:
            sys.exit(f"FEHLER: Prozess nach {error.timeout:g} s noch nicht beendet")
        finally:
            # TERM lässt EXIT-Traps Kinder einsammeln. Danach verbleibende Prozesse
            # in der eigenen Gruppe auch dann beenden, wenn ihr Leiter schon weg ist.
            with suppress(ProcessLookupError):
                os.killpg(process.pid, signal.SIGTERM)
                with suppress(subprocess.TimeoutExpired):
                    process.wait(timeout=5)
                with suppress(ProcessLookupError):
                    os.killpg(process.pid, signal.SIGKILL)


def port_open(port):
    with socket.socket() as connection:
        connection.settimeout(0.2)
        try:
            return connection.connect_ex(("127.0.0.1", port)) == 0
        except TimeoutError:
            return False


if __name__ == "__main__":
    kind, target = sys.argv[1:]
    if kind == "port":
        wait_until(lambda: port_open(int(target)), f"Antwort auf Fixture-Port {target}", wait_limit())
    elif kind == "file":
        wait_until(Path(target).is_file, "Startmarke des Fixture-Servers", wait_limit())
    else:
        sys.exit("Aufruf: test_wait.py port <Port> | file <Startmarke>")
