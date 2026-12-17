"""Statische Oberflächentexte für die Anredeprüfung erfassen."""

import json
import os
import re
from html import unescape
from html.parser import HTMLParser
from pathlib import Path
from xml.parsers import expat


TEMPLATE_SUFFIXES = {".twig", ".vue", ".html", ".htm"}
TRANSLATION_SUFFIXES = {".yaml", ".yml", ".xlf", ".json"}
SKIP_DIRS = {"vendor", "node_modules", "var", "build", "dist", "tests", "test", "docs"}
TEXT_ATTRIBUTES = {"alt", "aria-label", "label", "placeholder", "title"}
INLINE_TAGS = {"a", "b", "em", "i", "small", "span", "strong"}
TEMPLATE_CODE = re.compile(r"{#.*?#}|{%.*?%}|{{.*?}}", re.DOTALL)
LOCALE = r"[a-z]{2,3}(?:[-_][a-z0-9]+)*"
JSON_STRING = re.compile(r'"(?:[^"\\]|\\.)*"')
JSON_KEY_END = re.compile(r"\s*:")
ADDRESS = {
    "formell": re.compile(
        r"\b(?:Ihnen|Ihre[nmrs]?)\b|\b(?:[Kk]licken|[Mm]elden|[Gg]eben|[Ww]ählen|"
        r"[Bb]estätigen|[Öö]ffnen|[Ll]esen|[Bb]eachten|[Pp]rüfen|[Vv]erwenden|"
        r"[Aa]ktualisieren|[Ss]peichern|[Ee]rfahren|[Kk]önnen|[Mm]öchten|"
        r"[Hh]aben|[Ss]ind|[Ss]uchen|[Ss]etzen|[Rr]egistrieren|[Nn]ehmen)\s+Sie\b|"
        r"\bSie\s+(?:können|möchten)\s+(?:hier|jetzt|sich)\b"
    ),
    "informell": re.compile(r"\b(?:du|dich|dir|dein(?:e[nmrs]?)?)\b", re.IGNORECASE),
}


def candidate_paths(project):
    for directory, dirs, names in os.walk(project):
        dirs[:] = sorted(d for d in dirs if d not in SKIP_DIRS and not d.startswith("."))
        for name in sorted(names):
            path = Path(directory) / name
            suffix = path.suffix.lower()
            in_translations = "translations" in path.relative_to(project).parts[:-1]
            if suffix in TEMPLATE_SUFFIXES or (in_translations and suffix in TRANSLATION_SUFFIXES):
                if not path.is_symlink() and path.is_file():
                    yield path


def language_of(locale):
    return re.split(r"[-_]", locale.lower(), maxsplit=1)[0]


def mask_template_code(text):
    return TEMPLATE_CODE.sub(lambda match: re.sub(r"[^\n]", " ", match[0]), text)


class TemplateTexts(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=False)
        self.language = None
        self.hidden = None
        self.texts = []
        self.pending = []
        self.line = 1
        self.last_line = 1

    def flush(self):
        if self.pending:
            self.texts.append((self.line, "".join(self.pending)))
            self.pending.clear()

    def handle_starttag(self, tag, attrs):
        if self.hidden:
            return
        if tag not in INLINE_TAGS:
            self.flush()
        if tag in {"script", "style", "pre", "code", "i18n"}:
            self.hidden = tag
        if tag == "html":
            self.language = dict(attrs).get("lang") or self.language
        if not self.hidden:
            self.texts.extend((self.getpos()[0], value.replace("\n", " ")) for name, value in attrs
                              if name in TEXT_ATTRIBUTES and value)

    def handle_startendtag(self, tag, attrs):
        self.handle_starttag(tag, attrs)
        self.handle_endtag(tag)

    def handle_endtag(self, tag):
        if tag == self.hidden:
            self.hidden = None
        if tag not in INLINE_TAGS:
            self.flush()

    def handle_data(self, data):
        if not self.hidden:
            line = self.getpos()[0]
            if not self.pending:
                self.line = line
            elif line > self.last_line:
                self.pending.append("\n" * (line - self.last_line))
            self.pending.append(data)
            self.last_line = line + data.count("\n")

    def handle_entityref(self, name):
        self.handle_data(unescape(f"&{name};").replace("\n", " "))

    def handle_charref(self, name):
        self.handle_entityref(f"#{name}")


def yaml_texts(text, yaml):
    if yaml is None:
        return
    seen = set()
    for document in yaml.compose_all(text, Loader=yaml.SafeLoader):
        nodes = [document]
        while nodes:
            node = nodes.pop()
            if node is None or node in seen:
                continue
            seen.add(node)
            if isinstance(node, yaml.MappingNode):
                nodes.extend(value for _, value in reversed(node.value))
            elif isinstance(node, yaml.SequenceNode):
                nodes.extend(reversed(node.value))
            elif node.tag == "tag:yaml.org,2002:str":
                yield node.start_mark.line + 1, node.value


def json_texts(text):
    json.loads(text)
    line = 1
    end = 0
    for match in JSON_STRING.finditer(text):
        line += text.count("\n", end, match.start())
        end = match.end()
        if not JSON_KEY_END.match(text, end):
            yield line, json.loads(match[0])


def xliff_texts(text, language):
    parser = expat.ParserCreate(namespace_separator=" ")
    languages = [language]
    texts = []
    target = None

    def start(name, attrs):
        nonlocal target
        tag = name.rsplit(" ", 1)[-1]
        locale = attrs.get("http://www.w3.org/XML/1998/namespace lang")
        if tag in {"xliff", "file"}:
            locale = locale or attrs.get("trgLang") or attrs.get("target-language")
        languages.append(language_of(locale) if locale else languages[-1])
        if tag == "target":
            target = (len(languages), parser.CurrentLineNumber, languages[-1], [])

    def end(_name):
        nonlocal target
        if target and target[0] == len(languages):
            _, line, lang, parts = target
            texts.append((line, lang, "".join(parts)))
            target = None
        languages.pop()

    def data(value):
        if target:
            target[3].append(value)

    def reject_doctype(*_args):
        raise ValueError("DOCTYPE")

    parser.StartElementHandler = start
    parser.EndElementHandler = end
    parser.CharacterDataHandler = data
    parser.StartDoctypeDeclHandler = reject_doctype
    parser.Parse(text, True)
    return texts


def file_texts(path, text, yaml):
    """Liefert Startzeile, Sprache und Text."""
    suffix = path.suffix.lower()
    stem = Path(path.stem).stem if path.stem.endswith((".html", ".htm")) else path.stem
    prefix = r"\." if suffix in TEMPLATE_SUFFIXES else r"(?:^|\.)"
    locale = re.search(rf"{prefix}({LOCALE})$", stem, re.IGNORECASE)
    language = language_of(locale[1]) if locale else "de"
    if suffix in TEMPLATE_SUFFIXES:
        parser = TemplateTexts()
        parser.feed(mask_template_code(text))
        parser.close()
        parser.flush()
        declared = parser.language
        if declared and re.fullmatch(LOCALE, declared, re.IGNORECASE):
            language = language_of(declared)
        for line, value in parser.texts:
            yield line, language, value
    elif suffix == ".xlf":
        yield from xliff_texts(text, language)
    else:
        entries = json_texts(text) if suffix == ".json" else yaml_texts(text, yaml)
        for line, value in entries:
            yield line, language, value
