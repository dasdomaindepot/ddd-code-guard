"""Gemeinsames Projektprofil für deterministische Checks."""

from datetime import date
from fnmatch import fnmatchcase
from pathlib import Path
import os
import sys

KNOWN_CHECKS = set("composer-validate composer-audit versions npm-audit auth-policy app-static url-sinks apple-design first-impression house-rules commit-message secrets symfony-lint gate-integrity error-visibility migrations phpcs phpstan deptrac lint npm-lint npm-typecheck npm-test test coverage infection e2e npm-build web-hardening legal web-exposure web-content form-protection favicon web-resources third-party browser-audit".split())


class ProfileReadError(Exception):
    pass


ADDRESS_STYLES = ("formell", "informell")


def load_profile(project):
    override = os.environ.get("GUARD_PROFILE_OVERRIDE")
    file = Path(override) if override else Path(project) / ".ai" / "guard-profile.yml"
    try:
        content = file.read_text(encoding="utf-8")
    except FileNotFoundError:
        return None
    except (OSError, UnicodeError):
        raise ProfileReadError(".ai/guard-profile.yml nicht lesbar") from None
    try:
        import yaml
    except ImportError:
        raise ProfileReadError("PyYAML fehlt – .ai/guard-profile.yml nicht gelesen") from None
    try:
        return yaml.safe_load(content)
    except yaml.YAMLError:
        raise ProfileReadError(".ai/guard-profile.yml nicht lesbar") from None


def is_dev(headers=(), body=""):
    """Lokale Symfony-Entwicklungsinstanz an Header oder Toolbar erkennen."""
    header_names = {str(k).lower() for k, _ in headers}
    return ("x-debug-token" in header_names or "x-debug-exception" in header_names
            or any(marker in body for marker in ('id="sfwdt', "id='sfwdt", 'id="sfToolbar',
                                                  "id='sfToolbar", 'class="sf-toolbar',
                                                  "class='sf-toolbar")))


class Profile:
    def __init__(self, project, check):
        self.check = check
        self.project_supplied = bool(project)
        self.art = None
        self.angebot = None
        self.anrede = {}
        self.exceptions = []
        self.checks_out = []
        self.files_out = []
        self.generated_files = []
        self.problems = []
        self.hints = []
        if not project:
            return
        try:
            data = load_profile(project)
        except ProfileReadError as error:
            self.hints.append(str(error))
            return
        if not isinstance(data, dict):
            return
        self.art = data.get("projekt_art")
        self.angebot = data.get("angebot") if isinstance(data.get("angebot"), str) and data["angebot"].strip() else None
        self.read_generated_files(data.get("generierte_dateien", []))
        anrede = data.get("anrede")
        if isinstance(anrede, str):
            anrede = {"de": anrede}
        if isinstance(anrede, dict):
            self.anrede = {lang: style for lang, style in anrede.items() if style in ADDRESS_STYLES}
        for field, target in (("checks_aus", self.checks_out), ("dateien_aus", self.files_out)):
            for entry in data.get(field) or []:
                if not isinstance(entry, dict):
                    continue
                if not isinstance(entry.get("grund"), str) or not entry["grund"].strip():
                    self.problems.append(f"{field}-Eintrag ohne Begründung")
                    continue
                until = entry.get("ablaufdatum")
                if until:
                    try:
                        day = until if isinstance(until, date) else date.fromisoformat(str(until))
                    except ValueError:
                        self.hints.append(f"{field}-Eintrag mit ungültigem Ablaufdatum {until}")
                        continue
                    if day < date.today():
                        self.hints.append(f"{field}-Eintrag abgelaufen seit {day.isoformat()}")
                        continue
                if field == "checks_aus":
                    known = set(os.environ.get("GUARD_CHECK_IDS", "").split()) or KNOWN_CHECKS
                    if entry.get("check") not in known:
                        self.hints.append(f"unbekannter Check {entry.get('check')}")
                        continue
                elif not entry.get("pfad") and not entry.get("muster"):
                    self.hints.append("dateien_aus-Eintrag ohne pfad oder muster")
                    continue
                target.append(entry)
        for entry in data.get("ausnahmen") or []:
            if not isinstance(entry, dict):
                continue
            rule = entry.get("regel")
            if check == "house-rules" and isinstance(rule, str):
                namespace, _, key = rule.partition("/")
                if namespace != check or not key:
                    continue
                entry = {**entry, "check": namespace, "befund": key}
            if entry.get("check") != check:
                continue
            if not isinstance(entry.get("grund"), str) or not entry["grund"].strip():
                self.problems.append(f"Ausnahme ohne Begründung ({check}/{entry.get('befund', '*')})")
                continue
            self.exceptions.append(entry)

    def read_generated_files(self, entries):
        if not isinstance(entries, list):
            self.problems.append("generierte_dateien erwartet eine Liste")
            return
        for entry in entries:
            if not isinstance(entry, dict) or set(entry) != {"pfad", "grund"}:
                self.problems.append("generierte_dateien-Eintrag erwartet pfad und grund")
                continue
            path, reason = entry["pfad"], entry["grund"]
            if (not isinstance(path, str) or not path.isprintable()
                    or any(part in {"", ".", ".."} for part in path.split("/"))):
                self.problems.append("generierte_dateien-Eintrag ohne gültigen projektrelativen Dateipfad")
                continue
            if not isinstance(reason, str) or not reason.strip():
                self.problems.append("generierte_dateien-Eintrag ohne Begründung")
                continue
            self.generated_files.append(path)

    def initial(self):
        for message in self.hints:
            print(f"Hinweis  {message}")
        for message in self.problems:
            print(f"BEFUND   [{self.check}/ausnahme] {message}")
        return len(self.problems)

    def disabled_checks(self):
        result = {str(entry["check"]): entry["grund"].strip() for entry in self.checks_out}
        if self.art == "intern" and "apple-design" not in result:
            result["apple-design"] = "projekt_art: intern — kein Design-Anspruch"
        if self.art == "intern" and "first-impression" not in result:
            result["first-impression"] = "projekt_art: intern — kein öffentliches Angebot"
        return result

    def file_excluded(self, rel_path):
        rel_path = str(rel_path).replace("\\", "/")
        if rel_path.startswith("./"):
            rel_path = rel_path[2:]
        for entry in self.files_out:
            prefix = entry.get("pfad")
            pattern = entry.get("muster")
            if prefix and (rel_path == str(prefix).rstrip("/") or rel_path.startswith(str(prefix).rstrip("/") + "/")):
                return entry["grund"].strip()
            if pattern and fnmatchcase(rel_path, str(pattern)):
                return entry["grund"].strip()
        return None

    def decide(self, key, path, dev=False, *, exact_path=False):
        """(Grund, Ablaufhinweise) für einen konkreten Befund."""
        expired = []
        for entry in self.exceptions:
            if entry.get("befund") and entry["befund"] != key:
                continue
            target = entry.get("pfad")
            pattern = entry.get("muster")
            if exact_path or (self.check == "gate-integrity" and target):
                if target != path:
                    continue
            elif target and not (path == target or path.startswith(str(target).rstrip("/") + "/")):
                continue
            if pattern and not fnmatchcase(path, str(pattern)):
                continue
            if entry.get("nur_umgebung") == "dev" and self.check != "gate-integrity" and not dev:
                continue
            until = entry.get("ablaufdatum")
            if until:
                try:
                    day = until if isinstance(until, date) else date.fromisoformat(str(until))
                except ValueError:
                    expired.append(f"Ausnahme mit ungültigem Ablaufdatum {until}")
                    continue
                if day < date.today():
                    expired.append(f"Ausnahme abgelaufen seit {day.isoformat()}")
                    continue
            return entry["grund"].strip(), expired
        return None, expired


class FileExclusions:
    """Pro Lauf ausgeschlossene Projektdateien zählen und einmal melden."""

    def __init__(self, project):
        self.project = Path(project).resolve()
        self.profile = Profile(project, "")
        self.skipped = set()

    def allowed(self, path):
        if not Path(path).is_file():
            return True
        try:
            rel = Path(path).absolute().relative_to(self.project).as_posix()
        except ValueError:
            return True
        if self.profile.file_excluded(rel):
            self.skipped.add(rel)
            return False
        return True

    def announce(self):
        if self.skipped:
            print(f"Hinweis  {len(self.skipped)} Datei(en) per dateien_aus ausgenommen")


if __name__ == "__main__":
    if len(sys.argv) != 3 or sys.argv[1] != "checks-aus":
        print("Verwendung: guard_profile.py checks-aus <projekt>", file=sys.stderr)
        sys.exit(2)
    profile = Profile(sys.argv[2], "")
    for check, reason in profile.disabled_checks().items():
        print(f"{check}\t{reason}")
    for path in profile.generated_files:
        print(f"GENERATED\t{path}")
    for message in profile.problems:
        print(f"PROBLEM\t{message}")
    for message in profile.hints:
        print(f"HINWEIS\t{message}")
