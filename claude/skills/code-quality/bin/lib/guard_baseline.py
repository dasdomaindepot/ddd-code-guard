"""Vergleicht die im Guard-Lauf protokollierten Diagnosen."""

from collections import Counter, defaultdict
from functools import lru_cache
import hashlib
import json
from pathlib import Path
import re
import sys


ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
DIAGNOSTIC = re.compile(r"^(BEFUND|Hinweis|WARN|ERROR)\s+(.+)$")
GUARD_EXCEPTION = re.compile(r" \(Guard-Ausnahme (?:im Commit|in Commit [0-9a-f]{12,64}) begründet\)$")
RULE = re.compile(r"^\[([\w./-]+)]\s+(.*)$")
FILE = re.compile(
    r"""^(?P<file>'[^']+'|"[^"]+"|[^:]+?):"""
    r"(?:(?P<lines>\d+(?:,\d+)*(?:, … und \d+ weitere)?)(?::\d+)?(?::|$))?"
    r"\s*(?P<message>.*)$"
)
COORDINATE = re.compile(r"(?<=\w):\d+(?::\d+)?(?=[:),\s]|$)")
MEASURED = {"PASS", "WARN", "FAIL"}
SEVERITIES = ("Hinweis", "WARN", "FAIL")


def normalized(text):
    return " ".join(text.split())


@lru_cache(maxsize=32)
def source_lines(root, file):
    path = (root / file).resolve()
    if root not in path.parents or not path.is_file() or path.stat().st_size > 2_000_000:
        return []
    return path.read_text(encoding="utf-8", errors="replace").splitlines()


def identify(check, rule, details, root, severity):
    details = GUARD_EXCEPTION.sub("", details.removesuffix(" (Bestand)"))
    file, lines = "", [None]
    match = FILE.match(details)
    if match:
        candidate = match["file"].strip("""'" """).removeprefix("./")
        if candidate.startswith(f"{root}/"):
            candidate = candidate[len(str(root)) + 1:]
        path = Path(candidate)
        # Pfad ohne Zeilennummer nur übernehmen, wenn er wie eine Datei
        # aussieht. Allgemeine Meldungen können ebenfalls Doppelpunkte haben.
        if (candidate and not path.is_absolute() and ".." not in path.parts
                and (match["lines"] or "/" in candidate or path.suffix or (root / path).is_file())
                and not any(char in candidate for char in "?#<>")):
            file, details = path.as_posix(), match["message"]
            if match["lines"]:
                lines = [int(value) for value in match["lines"].split(", …", 1)[0].split(",")]
    location = normalized(COORDINATE.sub("", details.replace(f"{root}/", "")))
    for line in lines:
        anchor = ""
        if file and line and check != "secrets":
            try:
                source = source_lines(root, file)
                if line <= len(source):
                    anchor = normalized(source[line - 1])
            except (OSError, RuntimeError, ValueError):
                pass
        key = json.dumps([check, rule, file, location, anchor], ensure_ascii=False)
        yield {
            "fingerprint": hashlib.sha256(key.encode()).hexdigest(),
            "check": check,
            "rule": rule,
            "file": file or None,
            "line": line,
            "severity": severity,
        }


def extract(report, logs, root):
    findings, checks = defaultdict(list), {}
    for check in report["checks"]:
        check_id, status = check["id"], check["status"]
        checks[check_id] = status
        if status not in MEASURED and status != "MISSING":
            continue
        if not check["log"]:
            if status == "FAIL":
                findings[check_id].extend(identify(check_id, "diagnose", check["note"], root, status))
            continue
        log = (logs / f"{check_id}.log").read_text(encoding="utf-8", errors="replace")
        for line in ANSI.sub("", log).splitlines():
            match = DIAGNOSTIC.match(line)
            if not match:
                # Auch ein Linter mit dem üblichen Datei:Zeile-Format kann
                # einzelne Fehler liefern, ohne Guard-Präfixe zu verwenden.
                details = line.strip()
                position = FILE.match(details)
                if status in {"FAIL", "WARN"} and position and position["lines"]:
                    findings[check_id].extend(identify(check_id, "diagnose", details, root, status))
                continue
            marker, details = match.groups()
            rule = RULE.match(details)
            if rule:
                rule, details = rule.groups()
            if "bewusst ausgenommen:" in details or details.startswith(("… und ", "Ausnahme abgelaufen ")):
                continue
            if marker == "Hinweis" and not rule:
                continue
            severity = {"Hinweis": "Hinweis", "WARN": "WARN", "ERROR": "FAIL"}.get(marker)
            if severity is None:
                severity = "WARN" if status == "WARN" else "FAIL"
            findings[check_id].extend(identify(check_id, rule or "diagnose", details, root, severity))
        if status in {"FAIL", "WARN"} and not any(
            finding["severity"] != "Hinweis" for finding in findings[check_id]
        ):
            # Aus einem freien Werkzeuglog lässt sich kein verlässlicher
            # Einzelbefund ableiten. Sein Fehler bleibt im Gesamtverdikt.
            checks[check_id] = "UNSTRUCTURED"
            findings[check_id].extend(identify(check_id, "tool-output", "", root, status))
        if re.search(r"^MISSING\s", log, re.MULTILINE):
            checks[check_id] = "MISSING"
    return findings, checks


def compare(current, baseline):
    before, after = defaultdict(list), defaultdict(list)
    for findings, groups in ((baseline, before), (current, after)):
        for finding in findings:
            groups[finding["fingerprint"]].append(finding)

    for fingerprint in sorted(before.keys() | after.keys()):
        old, new = before[fingerprint], after[fingerprint]
        # Zuerst gleiche Schweregrade paaren, dann den Rest. Identische
        # Fundstellen dürfen mehrfach vorkommen.
        old_rest, new_rest = [], []
        for severity in reversed(SEVERITIES):
            left = [item for item in old if item["severity"] == severity]
            right = [item for item in new if item["severity"] == severity]
            matched = min(len(left), len(right))
            for previous, item in zip(left[:matched], right[:matched]):
                yield classified(item, "existing", previous)
            old_rest.extend(left[matched:])
            new_rest.extend(right[matched:])

        for previous, item in zip(old_rest, new_rest):
            old_rank = SEVERITIES.index(previous["severity"])
            new_rank = SEVERITIES.index(item["severity"])
            change = "worsened" if new_rank > old_rank else "existing"
            yield classified(item, change, previous)
        for item in new_rest[len(old_rest):]:
            yield classified(item, "new")
        for previous in old_rest[len(new_rest):]:
            yield classified(previous, "resolved", previous)


def classified(item, change, previous=None):
    return {
        **item,
        "change": change,
        "baseline_severity": previous["severity"] if previous else None,
        "baseline_line": previous["line"] if previous else None,
    }


def read_report(path):
    report = json.loads(path.read_text())
    if not isinstance(report, dict) or report.get("scope") == "lane-staged":
        raise ValueError("Vollständiges Guard-Ergebnis erwartet")
    return report


def main(report_file, logs, baseline_project, ref, commit, reason, output):
    report = read_report(report_file)
    current, current_checks = extract(report, logs, Path(report["path"]).resolve())
    baseline, baseline_checks = {}, {}
    if not reason:
        try:
            root = Path(baseline_project).resolve()
            guard_dir = root / "docs" / ".guard"
            baseline_report = read_report(guard_dir / "results.json")
            baseline, baseline_checks = extract(baseline_report, guard_dir / "logs", root)
        except (OSError, ValueError, KeyError, TypeError):
            reason = "Ergebnisse der Basismessung nicht lesbar"

    missing, findings, measured = [], [], 0
    for check in sorted(current_checks.keys() | baseline_checks.keys()):
        now, old = current_checks.get(check), baseline_checks.get(check)
        if not reason and now in MEASURED and old in MEASURED:
            measured += 1
            findings.extend(compare(current.get(check, []), baseline.get(check, [])))
        else:
            has_measurement = now in MEASURED or old in MEASURED
            failed_measurement = now in {"TIMEOUT", "UNSTRUCTURED"} or old in {"TIMEOUT", "UNSTRUCTURED"}
            if has_measurement or failed_measurement:
                missing.append({"check": check, "current": now, "baseline": old})
            findings.extend(classified(item, "uncompared") for item in current.get(check, []))
            findings.extend(classified(item, "baseline_only", item) for item in baseline.get(check, []))
    if not reason and (missing or not measured):
        reason = "Für mindestens einen Check fehlt eine vergleichbare Messung" if missing else "Kein Check in beiden Ständen messbar"
    counts = Counter(item["change"] for item in findings)
    report["baseline"] = {
        "ref": ref,
        "commit": commit or None,
        "status": "MISSING" if reason else "COMPARED",
        "reason": reason or None,
        "matched_checks": measured,
        "missing_checks": missing,
        "counts": {key: counts[key] for key in ("new", "worsened", "existing", "resolved", "uncompared", "baseline_only")},
        "findings": findings,
    }
    output.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    print(report["baseline"]["status"])


if __name__ == "__main__":
    try:
        main(Path(sys.argv[1]), Path(sys.argv[2]), *sys.argv[3:7], Path(sys.argv[7]))
    except (OSError, ValueError, KeyError, TypeError):
        sys.exit("Basisvergleich konnte die Guard-Ergebnisse nicht verarbeiten.")
