"""Statische Nachweise für den gemeinsamen Einstieg über Einladungslinks."""

from pathlib import Path
import re

import yaml


def read_source(root, name):
    if not isinstance(name, str) or not name or Path(name).is_absolute():
        return ""
    try:
        path = (root / name).resolve()
        if root in path.parents and path.is_file():
            return path.read_text(encoding="utf-8")
    except (OSError, UnicodeError, RuntimeError, ValueError):
        pass
    return ""


def php_method(source, method):
    # Literale separat halten, damit Kommentare, Klammern und Beispielcode
    # in Strings weder Methodengrenzen noch Nachweise vortäuschen.
    literals = []

    def replace(match):
        if match[0][0] in "'\"":
            literals.append(match[0][1:-1])
            return f"@{len(literals) - 1}@"
        return " "

    code = re.sub(r"""'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|//[^\n]*|#(?!\[)[^\n]*|/\*.*?\*/""",
                  replace, source, flags=re.S)
    start = re.search(r"\bfunction\s+" + re.escape(method) + r"\s*\([^;{]*\{", code)
    if start:
        depth = 1
        for brace in re.finditer(r"[{}]", code[start.end():]):
            depth += 1 if brace[0] == "{" else -1
            if depth == 0:
                return code, code[start.end():start.end() + brace.start()], literals
    return "", "", []


def valid_pattern(code, body, literals, parameter):
    for get in re.finditer(r"(\$\w+)\s*=\s*\$\w+->(?:query->|attributes->)?get\(\s*@(\d+)@\s*[,)]", body):
        if literals[int(get[2])] != parameter:
            continue
        guard = re.search(
            r"\bif\s*\(\s*!\s*preg_match\s*\(\s*(@\d+@|self::\w+)\s*,\s*"
            r"(?:\(string\)\s*)?" + re.escape(get[1]) +
            r"\s*\)\s*\)\s*\{?\s*(?:return\s+(?:false|null)\s*;|throw\b)",
            body[get.end():].split("->set(", 1)[0])
        if not guard:
            continue
        token = guard[1]
        if token.startswith("self::"):
            const = re.search(r"\bconst\s+" + token[6:] + r"\s*=\s*(@\d+@)\s*;", code)
            if not const:
                continue
            token = const[1]
        pattern = literals[int(token[1:-1])]
        bounds = re.fullmatch(r"([/#~])\^\[(?:[a-zA-Z0-9_-]|\\-)+\]\{([1-9]\d{0,4})(?:,(\d{0,5}))?\}\$\1[Di]*", pattern)
        if bounds and int(bounds[2]) >= 8 and (not bounds[3] or int(bounds[3]) >= int(bounds[2])):
            return True
    return False


def rate_limit(body, nginx):
    # Ablehnung muss vor der Schlüsselübernahme erfolgen.
    before_store = body.split("->set(", 1)[0]
    if re.search(r"\bif\s*\(\s*!\s*\$\w+(?:->\w+)*(?:->create\([^;]*?\))?"
                 r"->consume\(\s*(?:1)?\s*\)->isAccepted\(\)\s*\)\s*\{?\s*(?:throw\b|return\s+(?:false|null)\s*;)",
                 before_store):
        return True
    config = re.sub(r"#[^\n]*", "", nginx)
    return bool(body and "{" not in config and "}" not in config and re.search(r"(?m)^\s*limit_req\s+zone=\w+[^;{}]*;", config)
                and not re.search(r"\blimit_req_dry_run\s+on\s*;", config))


def session_limit(root, loader):
    packages = root / "config/packages"
    settings = {}
    for folder in (packages, packages / "prod"):
        for path in sorted(folder.glob("*.yaml")):
            try:
                doc = yaml.load(read_source(root, str(path.relative_to(root))), Loader=loader)
            except (yaml.YAMLError, ValueError):
                return False
            if not isinstance(doc, dict):
                continue
            for section in (doc, doc.get("when@prod")):
                framework = section.get("framework") if isinstance(section, dict) else None
                if isinstance(framework, dict) and "session" in framework:
                    session = framework["session"]
                    if isinstance(session, dict):
                        settings.update(session)
                    elif session is False:
                        settings.clear()
    if settings.get("enabled") is False:
        return False
    return any(type(settings.get(key)) is int and settings[key] > 0
               for key in ("cookie_lifetime", "gc_maxlifetime"))


def check_invitation(project, config, loader):
    if not isinstance(config, dict) or config.get("modus") != "einladungslink":
        print("auth-policy: Profil erwartet modus: einladungslink.")
        return 1
    root = Path(project).resolve()
    parameter = config.get("parameter")
    method = config.get("methode")
    if not all(isinstance(value, str) and value.strip()
               for value in (parameter, method, config.get("datei"))):
        print("auth-policy: parameter, datei und methode im Profil angeben.")
        return 1
    code, body, literals = php_method(read_source(root, config["datei"]), method)
    pattern = valid_pattern(code, body, literals, parameter)
    limited = rate_limit(body, read_source(root, config.get("nginx")))
    session = session_limit(root, loader)
    print("Schlüsselmuster:", "PASS – mindestens 8 Zeichen." if pattern else
          "FAIL – Fundstelle und verankertes preg_match mit mindestens 8 Zeichen prüfen.")
    print("Rate-Limit:", "PASS – Ablehnung durch RateLimiter oder nginx limit_req erkannt." if limited else
          "FAIL – Symfony RateLimiter am Einstieg oder nginx limit_req einrichten und belegen.")
    print("Sitzungsdauer:", "PASS – positive Lebensdauer konfiguriert." if session else
          "FAIL – framework.session.cookie_lifetime oder gc_maxlifetime positiv setzen.")
    return int(not (pattern and limited and session))
