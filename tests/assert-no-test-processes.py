#!/usr/bin/env python3
"""Nach TMPDIR=<Testverzeichnis> make test mit demselben Verzeichnis aufrufen."""

import os
from pathlib import Path
import sys


def main():
    if len(sys.argv) != 2:
        sys.exit(f"Aufruf: {sys.argv[0]} <TMPDIR des Testlaufs>")
    roots = (Path(__file__).resolve().parents[1], Path(sys.argv[1]).resolve())
    procfs = Path("/proc")
    if not (procfs / "self/cmdline").is_file():
        sys.exit("Für die Prozessprüfung wird Linux procfs benötigt")

    # Die aufrufende Shell darf die zu prüfenden Pfade selbst als Argument führen.
    ancestors = {os.getpid()}
    pid = os.getppid()
    while pid > 0:
        ancestors.add(pid)
        try:
            status = (procfs / str(pid) / "status").read_text().splitlines()
        except (FileNotFoundError, ProcessLookupError):
            break
        pid = next(int(line.split()[1]) for line in status if line.startswith("PPid:"))

    found = []
    for proc in procfs.glob("[0-9]*"):
        if int(proc.name) in ancestors:
            continue
        try:
            args = (proc / "cmdline").read_bytes().split(b"\0")
        except (FileNotFoundError, ProcessLookupError, PermissionError):
            continue
        for arg in args:
            value = os.fsdecode(arg)
            if value.startswith("-"):
                value = value.partition("=")[2]
            path = Path(value)
            if path.is_absolute() and any(path == root or root in path.parents for root in roots):
                found.append(proc.name)
                break

    if found:
        sys.exit(f"FEHLER: Verbliebene Prozesse mit Testpfaden (PID): {', '.join(found)}")
    print("OK: Keine verbliebenen Prozesse mit Worktree- oder Test-Temp-Pfad")


if __name__ == "__main__":
    main()
