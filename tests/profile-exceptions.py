#!/usr/bin/env python3
"""Netzwerkfreie Selbsttests der projektbezogenen Check-Ausnahmen."""
import contextlib
import importlib.machinery
import io
import json
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / "claude/skills/code-quality/bin"
CHECK = sys.argv[1]


def load(name):
    return importlib.machinery.SourceFileLoader(name.replace('-', '_'), str(BIN / name)).load_module()


def profile(directory, entries, art=None):
    folder = directory / ".ai"
    folder.mkdir(exist_ok=True)
    (folder / "guard-profile.yml").write_text(yaml.safe_dump({"projekt_art": art, "ausnahmen": entries}, allow_unicode=True), encoding="utf-8")


def captured(func):
    stream = io.StringIO()
    with contextlib.redirect_stdout(stream):
        result = func()
    return result, stream.getvalue()


def run_web(name, key, path, message):
    from guard_profile import Profile
    module = load(name)
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        entry = {"check": name.removeprefix("check-"), "befund": key, "pfad": path, "grund": "Geprüfte Ausnahme"}
        profile(root, [entry])
        module.profile = Profile(root, entry["check"])
        _, out = captured(lambda: module.finding(message, key, path))
        assert "bewusst ausgenommen" in out and "BEFUND" not in out, out
        entry.pop("grund")
        profile(root, [entry])
        module.profile = Profile(root, entry["check"])
        _, out = captured(lambda: module.profile.initial())
        assert "Ausnahme ohne Begründung" in out, out
        entry["grund"] = "Vergangene Ausnahme"
        entry["ablaufdatum"] = "2000-01-01"
        profile(root, [entry])
        module.profile = Profile(root, entry["check"])
        _, out = captured(lambda: module.finding(message, key, path))
        assert "Ausnahme abgelaufen seit" in out and "BEFUND" in out, out
        entry.pop("ablaufdatum")
        entry["nur_umgebung"] = "dev"
        profile(root, [entry])
        module.profile = Profile(root, entry["check"])
        module.page_dev = False if hasattr(module, "page_dev") else None
        module.dev_mode = False if hasattr(module, "dev_mode") else None
        _, out = captured(lambda: module.finding(message, key, path))
        assert "BEFUND" in out, out
        if hasattr(module, "page_dev"):
            module.page_dev = True
        if hasattr(module, "dev_mode"):
            module.dev_mode = True
        _, out = captured(lambda: module.finding(message, key, path))
        assert "bewusst ausgenommen" in out, out
    return module


sys.path.insert(0, str(BIN / "lib"))
from guard_profile import Profile, is_dev
assert is_dev([("X-Debug-Token", "abc")])
assert is_dev([("X-Debug-Exception", "No route")])
assert not is_dev([("Server", "nginx")], body="")
assert is_dev(body="<div class='sf-toolbar'>Debug</div>")
assert not is_dev(body="<main>Produktion</main>")
with tempfile.TemporaryDirectory() as tmp:
    root = Path(tmp)
    profile(root, [{"check": CHECK, "befund": "probe", "muster": "/hilfe/*",
                    "grund": "Dokumentation"}])
    probe = Profile(root, CHECK)
    assert probe.decide("probe", "/hilfe/seite")[0] == "Dokumentation"
    assert probe.decide("probe", "/kontakt")[0] is None
    profile(root, [{"check": CHECK, "befund": "probe", "grund": "Global"}])
    assert Profile(root, CHECK).decide("probe", "/beliebig")[0] == "Global"
if CHECK == "form-protection":
    m = run_web("check-form-protection", "honeypot", "/dev-login", "/dev-login: Formular ohne Honeypot")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        entry = {"check": "form-protection", "befund": "honeypot", "pfad": "/dev-login",
                 "nur_umgebung": "dev", "grund": "Lokales Entwicklungsformular"}
        profile(root, [entry])
        from guard_profile import Profile
        m.profile = Profile(root, "form-protection")
        form = m.FormParser()
        form.feed('<html><body><form method="post" action="/dev-login">'
                  '<input type="email" name="email"><textarea name="text"></textarea>'
                  '</form></body></html>')
        m.page_dev = True
        _, out = captured(lambda: m.check_forms("/dev-login", form))
        assert "bewusst ausgenommen" in out and "BEFUND" not in out, out
        m.page_dev = False
        _, out = captured(lambda: m.check_forms("/dev-login", form))
        assert "BEFUND" in out, out
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        profile(root, [], "intern")
        from guard_profile import Profile
        m.profile = Profile(root, "form-protection")
        _, out = captured(lambda: m.finding("/kontakt: Formular ohne Honeypot", "honeypot", "/kontakt"))
        assert "entfällt bei projekt_art: intern" in out and "BEFUND" not in out, out
        login = m.FormParser()
        login.feed('<html><body><form method="post" action="/login">'
                   '<input name="user"><input type="password" name="password">'
                   '</form></body></html>')
        _, out = captured(lambda: m.check_forms("/login", login))
        assert "entfällt bei projekt_art: intern" in out and "BEFUND" not in out, out
elif CHECK == "web-content":
    m = run_web("check-web-content", "canonical", "/hilfe", "/hilfe: canonical fehlt")
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        profile(root, [], "intern")
        from guard_profile import Profile
        m.profile = Profile(root, "web-content")
        _, seo = captured(lambda: m.finding("/hilfe: canonical fehlt", "canonical", "/hilfe"))
        _, access = captured(lambda: m.finding("/hilfe: lang fehlt", "lang", "/hilfe"))
        assert "entfällt bei projekt_art: intern" in seo and "BEFUND" in access, (seo, access)
elif CHECK == "web-exposure":
    m = run_web("check-web-exposure", "cookie-flags", "/", "Cookie ohne SameSite")
    m.request = lambda url: (404, [("X-Debug-Token", "abc")], b"Stack trace")
    _, out = captured(m.check_unknown_path)
    assert "nur im Dev-Modus" in out and "BEFUND" not in out, out
    m.request = lambda url: (404, [], b"Stack trace")
    _, out = captured(m.check_unknown_path)
    assert "[web-exposure/stacktrace] Fehlerseite zeigt einen Stacktrace" in out, out
elif CHECK == "gate-integrity":
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        def git(*args):
            subprocess.run(["git", "-C", str(root), *args], check=True, stdout=subprocess.DEVNULL)
        git("init", "-q", "-b", "main")
        git("config", "user.email", "test@example.invalid")
        git("config", "user.name", "Test")
        (root / "phpcs.xml").write_text("<ruleset></ruleset>")
        git("add", ".")
        git("commit", "-q", "-m", "Basis")
        git("checkout", "-q", "-b", "feature")
        (root / "phpcs.xml").write_text("<ruleset><exclude-pattern>config/reference.php</exclude-pattern></ruleset>")
        entry = {"check": "gate-integrity", "befund": "G3", "pfad": "config/reference.php", "grund": "Generierte Symfony-Referenz"}
        def check(basis="main"):
            return subprocess.run([str(BIN / "check-gate-integrity"), str(root), basis], capture_output=True, text=True)
        profile(root, [entry])
        result = check()
        assert result.returncode == 0 and "bewusst ausgenommen" in result.stdout, result.stdout
        for other_path in ("config/referenceXphp", "backup/config/reference.php.bak"):
            profile(root, [{**entry, "pfad": other_path}])
            result = check()
            assert result.returncode == 1 and "BEFUND   [gate-integrity/G3]" in result.stdout, result.stdout
            assert "bewusst ausgenommen" not in result.stdout, result.stdout
        pattern = r"(^|/)config/reference\.php$"
        (root / "phpcs.xml").write_text(f"<ruleset><exclude-pattern>{pattern}</exclude-pattern></ruleset>")
        profile(root, [entry])
        result = check()
        assert result.returncode == 1 and "BEFUND   [gate-integrity/G3]" in result.stdout, result.stdout
        profile(root, [{**entry, "pfad": pattern}])
        result = check()
        assert result.returncode == 0 and "bewusst ausgenommen" in result.stdout, result.stdout
        (root / "phpcs.xml").write_text("<ruleset><exclude-pattern>config/reference.php</exclude-pattern></ruleset>")
        del entry["grund"]
        profile(root, [entry])
        result = check()
        assert result.returncode == 1 and "Ausnahme ohne Begründung" in result.stdout, result.stdout
        entry["grund"] = "Zu alt"
        entry["ablaufdatum"] = "2000-01-01"
        profile(root, [entry])
        result = check()
        assert result.returncode == 1 and "Ausnahme abgelaufen seit" in result.stdout, result.stdout

        ruleset = root / "phpcs.xml"
        ruleset.write_text("<ruleset><exclude-pattern>src/Generated/</exclude-pattern><exclude-pattern>vendor/</exclude-pattern></ruleset>")
        git("add", "phpcs.xml")
        git("commit", "-q", "-m", "Vorhandener Ausschluss")
        entry = {"check": "gate-integrity", "befund": "G3", "pfad": "config/reference.php", "grund": "Generierte Symfony-Referenz"}
        profile(root, [entry])
        for targets, code, signal in (
            (("config/reference.php",), 0, "bewusst ausgenommen: [gate-integrity/G3]"),
            (("config/",), 1, "BEFUND   [gate-integrity/G3]"),
            (("config/reference.php", "src/"), 1, "BEFUND   [gate-integrity/G3]"),
        ):
            excludes = "".join(f"<exclude-pattern>{target}</exclude-pattern>" for target in targets)
            ruleset.write_text(f"<ruleset>{excludes}</ruleset>")
            result = check("HEAD")
            assert result.returncode == code and signal in result.stdout and "ausgetauscht" in result.stdout, result.stdout

        git("restore", "--source=main", "phpcs.xml")
        filename = ".ai/guard-profile.yml"
        checks = ["versions", "composer-audit"]
        versions, audit = (f"{filename}#checks_aus.{name}" for name in checks)
        entry = {"check": "gate-integrity", "befund": "G9", "grund": "Vorübergehend freigegeben"}

        def check_g9(entries, findings, waived=()):
            (root / filename).write_text(yaml.safe_dump({
                "version": 1,
                "checks_aus": [{"check": name, "grund": "Test"} for name in checks],
                "ausnahmen": entries,
            }), encoding="utf-8")
            result = check()
            assert result.returncode == int(bool(findings)) and not result.stderr, result
            lines = result.stdout.splitlines()
            assert [line for line in lines if line.startswith("BEFUND")] == [
                f"BEFUND   [gate-integrity/G9] {target}: neuer checks_aus-Eintrag für {name}"
                for target, name in findings
            ], result.stdout
            assert [line for line in lines if "bewusst ausgenommen" in line] == [
                f"Hinweis  bewusst ausgenommen: [gate-integrity/G9] {target}: "
                f"neuer checks_aus-Eintrag für {name} — Grund: {entry['grund']}"
                for target, name in waived
            ], result.stdout
            return result.stdout

        both = [(versions, "versions"), (audit, "composer-audit")]
        check_g9([], both)
        exact = {**entry, "pfad": versions}
        check_g9([exact], both[1:], waived=both[:1])
        check_g9([{**entry, "pfad": filename}], both)
        assert Profile(root, "gate-integrity").decide("G9", filename)[0] == entry["grund"]
        check_g9([{**entry, "pfad": ".ai/guard-profileXyml"}], both)
        assert Profile(root, "gate-integrity").decide("G9", filename)[0] is None
        for broad in ({}, {"pfad": f"{filename}#checks_aus.*"},
                      {"muster": f"{filename}#checks_aus.*"}, {"muster": versions}):
            check_g9([{**entry, **broad}], both)
        out = check_g9([{**exact, "ablaufdatum": "2000-01-01"}], both)
        assert "Ausnahme abgelaufen seit 2000-01-01" in out, out
elif CHECK == "house-rules":
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        docker = root / "docker/php"
        docker.mkdir(parents=True)
        (root / "composer.json").write_text("{}", encoding="utf-8")
        (docker / "Dockerfile").write_text("FROM php:8.3-cli\nENV TZ=Europe/Berlin\n", encoding="utf-8")
        (docker / "timezone.ini").write_text("date.timezone = UTC\n", encoding="utf-8")

        def check(exit_code, *messages, absent=()):
            result = subprocess.run([str(BIN / "check-house-rules"), str(root)], capture_output=True, text=True)
            assert result.returncode == exit_code and not result.stderr, result
            for message in messages:
                assert message in result.stdout, result.stdout
            for message in absent:
                assert message not in result.stdout, result.stdout

        entry = {"regel": "house-rules/R3", "grund": "Zeitstempel werden in UTC gespeichert."}
        finding = "BEFUND   [house-rules/R3] docker/php/timezone.ini:1: date.timezone = UTC"
        waived = "Hinweis  [house-rules/R3] bewusst ausgenommen: docker/php/timezone.ini:1:"
        reason = "Grund: " + entry["grund"]
        guard = [str(BIN / "code-guard"), "--project", str(root), "--only", "house-rules", "--no-color"]
        report_path = root / "docs/.guard/results.json"

        def guard_result(exit_code, status):
            result = subprocess.run(guard, capture_output=True, text=True)
            assert result.returncode == exit_code, result
            report = json.loads(report_path.read_text(encoding="utf-8"))
            house_rules = next(check for check in report["checks"] if check["id"] == "house-rules")
            assert house_rules["status"] == status, house_rules
            return result.stdout, house_rules["note"]

        check(1, finding, absent=("bewusst ausgenommen",))
        profile(root, [entry])
        check(0, waived, reason, absent=("BEFUND", "Container und PHP in Europe/Berlin"))
        output, note = guard_result(0, "PASS")
        for text in (output, note):
            assert "[house-rules/R3] bewusst ausgenommen:" in text and reason in text, text
        profile(root, [{**entry, "ablaufdatum": "2000-01-01"}])
        check(1, finding, "Ausnahme abgelaufen seit 2000-01-01", absent=("bewusst ausgenommen",))
        _, note = guard_result(1, "FAIL")
        log = (report_path.parent / "logs/house-rules.log").read_text(encoding="utf-8")
        assert finding in log and "Ausnahme abgelaufen seit 2000-01-01" in log, log
        assert "bewusst ausgenommen" not in note, note
        profile(root, [{**entry, "ablaufdatum": "ungültig"}])
        check(1, finding, "Ausnahme mit ungültigem Ablaufdatum", absent=("bewusst ausgenommen",))
        for invalid in ({"regel": entry["regel"]}, {**entry, "grund": " "}):
            profile(root, [invalid])
            check(1, finding, "Ausnahme ohne Begründung", absent=("bewusst ausgenommen",))
        for rule in ("house-rules/", "house-rules/R9", "anderer-check/R3"):
            profile(root, [{**entry, "regel": rule}])
            check(1, finding, absent=("bewusst ausgenommen",))
        profile(root, [{**entry, "muster": "docker/php/*.ini"}])
        check(0, waived, reason, absent=("BEFUND",))
        (docker / "Dockerfile").write_text("FROM php:8.3-cli\nENV TZ=UTC\n", encoding="utf-8")
        check(1, waived, "BEFUND   [house-rules/R3] docker/php/Dockerfile: ENV TZ=UTC", absent=(finding,))
        profile(root, [entry])
        secret = "marker-nur-fuer-den-test"
        (root / ".env.prod").write_text(f"DATABASE_URL=mysql://root:{secret}@localhost/db\n", encoding="utf-8")
        check(1, waived, "BEFUND   [house-rules/R9] .env.prod:1:", absent=(finding, secret))
        (root / ".ai/guard-profile.yml").unlink()
        check(1, finding, absent=("bewusst ausgenommen", secret))
else:
    raise SystemExit(f"Unbekannter Check: {CHECK}")
print("OK: Profil-Ausnahmen")
