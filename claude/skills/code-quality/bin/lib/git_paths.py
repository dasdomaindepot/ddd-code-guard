"""Verlustfreie Git-Pfadlisten mit eigenem Fehlersignal."""

import os
import subprocess


class GitPathsError(Exception):
    pass


def git_paths(project, command, *args):
    try:
        raw = subprocess.run(
            ["git", command, "-z", *args], cwd=project, capture_output=True, check=True,
        ).stdout
    except OSError:
        raise GitPathsError(f"Git-Fehler bei git {command} (Aufruf fehlgeschlagen)") from None
    except subprocess.CalledProcessError as error:
        raise GitPathsError(f"Git-Fehler bei git {command} (Exit {error.returncode})") from None
    return [os.fsdecode(path) for path in raw.split(b"\0") if path]
