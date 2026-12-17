"""Regeln für bereinigte Commit-Nachrichten, ohne Git- oder Konsolenzugriff."""

from pathlib import Path
import re
import unicodedata

from guard_profile import ProfileReadError, load_profile

CHECK_ID = "commit-message"
TICKET_MODES = ("pflicht", "aus", "verboten")
TICKET = re.compile(r"(?<!\w)#[0-9]+\b")
WORD = re.compile(r"\b[^\W\d_]+\b")
CODE_OR_URL = re.compile(r"(?ms)^```[^\n]*\n.*?^```[ \t]*$|`[^`\n]*`|\b[a-z]+://\S+", re.I)
TRAILER = re.compile(r"^(?:Refs|Fixes|Closes|Signed-off-by|Co-authored-by|Reviewed-by|Acked-by|Tested-by): ", re.I)
CONVENTIONAL_PREFIX = re.compile(r"^(?:build|chore|ci|docs|feat|fix|perf|refactor|revert|style|test)(?:\([^\n()]*\))?!?:\s*", re.I)
GERMAN_WORDS = set("aber als auf aus bei bis damit das den der die durch ein eine für im ist mit neu ohne und von vor wird zu zum zur".split())
ENGLISH_WORDS = set("a an and are as by for from in is of on that the this to when with without".split())
ENGLISH_OPENERS = set("add allow bump change correct disable enable ensure fix handle improve prevent reduce remove rename replace support update use".split())


def ticket_mode(project):
    """None steht für ein Projekt ohne aktivierte Commit-Prüfung."""
    profile = load_profile(project)
    if profile is None:
        return None
    if not isinstance(profile, dict):
        raise ProfileReadError(".ai/guard-profile.yml muss eine Zuordnung sein")
    if "commit_ticketnummer" not in profile:
        return None
    mode = profile["commit_ticketnummer"]
    if isinstance(mode, str) and mode.lower() in TICKET_MODES:
        return mode.lower()
    raise ProfileReadError("commit_ticketnummer muss pflicht, aus oder verboten sein")


def umlaut_replacements():
    data = Path(__file__).with_name("commit_message_umlaute.txt")
    return dict(line.split() for line in data.read_text(encoding="utf-8").splitlines()
                if line.strip() and not line.startswith("#"))


def clearly_english(words):
    if not words or set(words) & GERMAN_WORDS or any(re.search(r"[äöüß]", word) for word in words):
        return False
    return words[0] in ENGLISH_OPENERS or len(set(words) & ENGLISH_WORDS) >= 2


def findings(message, mode):
    """Ermittelt Regel-ID und Diagnose, ohne Nachrichtentext auszugeben."""
    if mode not in TICKET_MODES:
        raise ValueError("Unbekannte Ticketnummernregel")
    message = unicodedata.normalize("NFC", message).replace("\r\n", "\n").strip()
    has_ticket = TICKET.search(message) is not None
    if (mode == "pflicht" and not has_ticket) or (mode == "verboten" and has_ticket):
        RULE = "ticketnummer"
        yield RULE, ("Ticketnummer fehlt (Format # gefolgt von Ziffern)" if mode == "pflicht"
                     else "Ticketnummer ist in diesem Projekt verboten")

    # Trailer sind Metadaten. Eine einzelne Betreffzeile mit Doppelpunkt bleibt Prosa.
    prose = CODE_OR_URL.sub(" ", message)
    paragraphs = re.split(r"\n[ \t]*\n", prose)
    if len(paragraphs) > 1 and all(TRAILER.match(line) for line in paragraphs[-1].splitlines()):
        paragraphs.pop()
    subject, _, body_start = paragraphs[0].partition("\n")
    subject_words = WORD.findall(CONVENTIONAL_PREFIX.sub("", subject).lower())
    body = (body_start, *paragraphs[1:])
    if not subject_words or clearly_english(subject_words) or any(
        clearly_english(WORD.findall(paragraph.lower())) for paragraph in body
    ):
        RULE = "sprache"
        yield RULE, ("Betreff fehlt oder enthält keine Wörter" if not subject_words
                     else "Commit-Nachricht auf Deutsch formulieren")

    replacements = umlaut_replacements()
    words = WORD.findall("\n".join(paragraphs).lower())
    corrections = sorted({replacements[word] for word in words if word in replacements})
    if corrections:
        RULE = "umlautersatz"
        yield RULE, f"Echte Umlaute verwenden (Schreibweise: {', '.join(corrections)})"
