#!/usr/bin/env bash
#
# Selbsttest für check-gate-integrity.
#
# Da ein Git-Verlauf nötig ist, wird jeder Fall zur Laufzeit in einem
# mktemp-Verzeichnis aufgebaut: Basis-Commit auf `main`, Branch `feature`,
# danach die Änderung im Arbeitsbaum bzw. zweiter Commit. Das Script wird
# mit <projektverzeichnis> <basis-ref=main> aufgerufen und prüft Exit-Code
# und Ausgabe. Am Ende:
#   OK: alle Fälle bestanden   (Exit 0)
# sonst eine Meldung und Exit 1.

set -euo pipefail
# Auch bei Aufruf durch einen installierten Guard die Vorgaben dieses Checkouts testen.
unset GUARD_ADVISORY_CHECKS GUARD_CHECK_IDS
python3 "$(dirname "${BASH_SOURCE[0]}")/../profile-exceptions.py" gate-integrity

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "$HERE/../.." && pwd)"
SCRIPT="$BASE_DIR/claude/skills/code-quality/bin/check-gate-integrity"

if [ ! -x "$SCRIPT" ]; then
    echo "FEHLER: Script nicht gefunden oder nicht ausführbar: $SCRIPT" >&2
    exit 1
fi

RC=0
OUT=""
fail=0

FIXTURES="$(mktemp -d)"
cleanup() {
    rm -rf "$FIXTURES"
}
trap cleanup EXIT

run_script() {
    if OUT="$("$SCRIPT" "$@" 2>&1)"; then
        RC=0
    else
        RC=$?
    fi
}

expect() {
    local exp_rc="$1"; shift
    case "$exp_rc" in
        ''|*[!0-9]*) echo "FEHLER: ${FUNCNAME[0]} ohne Exit-Code aufgerufen: $exp_rc" >&2; fail=1; return ;;
    esac
    local ok=1 kw
    if [ "$RC" -ne "$exp_rc" ]; then
        echo "FEHLER: erwarteter Exit $exp_rc, aber $RC" >&2
        printf '%s\n' "$OUT" >&2
        ok=0
    fi
    for kw in "$@"; do
        if [[ "$OUT" != *"$kw"* ]]; then
            echo "FEHLER: Stichwort „$kw” nicht in der Ausgabe" >&2
            ok=0
        fi
    done
    [ "$ok" -eq 1 ] || fail=1
}

expect_not() {
    local exp_rc="$1"; shift
    case "$exp_rc" in
        ''|*[!0-9]*) echo "FEHLER: ${FUNCNAME[0]} ohne Exit-Code aufgerufen: $exp_rc" >&2; fail=1; return ;;
    esac
    local ok=1 kw
    if [ "$RC" -ne "$exp_rc" ]; then
        echo "FEHLER: erwarteter Exit $exp_rc, aber $RC" >&2
        printf '%s\n' "$OUT" >&2
        ok=0
    fi
    for kw in "$@"; do
        if [[ "$OUT" == *"$kw"* ]]; then
            echo "FEHLER: Stichwort „$kw” nicht erwartet" >&2
            ok=0
        fi
    done
    [ "$ok" -eq 1 ] || fail=1
}

new_repo() {
    local d
    d="$(mktemp -d "$FIXTURES/repo.XXXXXXXX")"
    git -C "$d" init -q -b main
    git -C "$d" config user.email "t@t"
    git -C "$d" config user.name "t"
    git -C "$d" config commit.gpgsign false
    printf '%s\n' "$d"
}

writef() {  # writef <dir> <path> <content-with-%b-escapes>
    local d="$1" p="$2" c="$3"
    mkdir -p "$d/$(dirname "$p")"
    printf '%b' "$c" > "$d/$p"
}

commit_base() {  # commit_base <dir> <message>
    git -C "$1" add -A
    git -C "$1" commit -q -m "$2"
}

# --- unverändert → keine Änderungen ---
d="$(new_repo)"
writef "$d" "phpstan.neon" "parameters:\n    level: 8\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
run_script "$d" main
expect 0 "keine Änderungen"

# --- Sonderzeichen im Pfad ändern den Befund für keine der Dateioperationen ---
for dir in normal Prüfung 'mit Leerzeichen' 'mit "Zitat"' $' [mit\r\nUmbruch]'; do
    d="$(new_repo)"
    git -C "$d" config core.quotePath true
    git -C "$d" config diff.renames true
    config="$dir/phpstan.neon"
    php="$dir/Beispiel.php"
    original="$dir/Beispiel.txt"
    rules="$dir/phpcs.xml"
    suppression='<?php\n// @psalm-suppress AllIssues\nclass Beispiel {}\n'
    writef "$d" "$config" "parameters:\n    level: 8\n"
    writef "$d" "$php" '<?php\nclass Beispiel {}\n'
    writef "$d" "$original" "$suppression"
    writef "$d" "$rules" '<ruleset><rule ref="PSR12"/></ruleset>'
    commit_base "$d" "Basis"

    writef "$d" "$config" "parameters:\n    level: 4\n"
    run_script "$d" HEAD
    expect 1 "[gate-integrity/G1] $config: PHPStan-Level von 8 auf 4 gesenkt" "1 Befund(e)."
    git -C "$d" restore -- ":(literal)$config"

    writef "$d" "$php" "$suppression"
    run_script "$d" HEAD
    expect 1 "[gate-integrity/G5] $php:" "1 Befund(e)."
    git -C "$d" restore -- ":(literal)$php"

    new="$dir/Neu.php"
    writef "$d" "$new" "$suppression"
    run_script "$d" HEAD
    expect 1 "[gate-integrity/G5] $new:" "1 Befund(e)."
    git -C "$d" add -- ":(literal)$new"
    run_script "$d" HEAD
    expect 1 "[gate-integrity/G5] $new:" "1 Befund(e)."
    git -C "$d" restore --staged --worktree -- ":(literal)$new"

    git -C "$d" mv -- "$original" "$dir/Verschoben.php"
    run_script "$d" HEAD
    expect 1 "[gate-integrity/G5] $dir/Verschoben.php:" "1 Befund(e)."
    git -C "$d" mv -- "$dir/Verschoben.php" "$original"

    rm -- "$d/$rules"
    run_script "$d" HEAD
    expect 1 "[gate-integrity/G3] $rules: <rule ref>-Eintrag entfernt (1 → 0)" "1 Befund(e)."
    git -C "$d" restore -- ":(literal)$rules"
    run_script "$d" HEAD
    expect 0 "keine Änderungen"
done

# Eine fehlerhafte Pfadliste darf auch dann keinen grünen Lauf ergeben,
# wenn Git bereits einen Teil der Liste ausgegeben hat.
d="$(new_repo)"
writef "$d" "phpstan.neon" "parameters:\n    level: 8\n"
commit_base "$d" "Basis"
writef "$d" "phpstan.neon" "parameters:\n    level: 4\n"
writef "$FIXTURES" paths-mock/git '#!/usr/bin/env bash\nif [[ "$1 $2" == "$GATE_FAILED_COMMAND" ]]; then\n    "$GATE_REAL_GIT" "$@"\n    echo Testdiagnose >&2\n    exit 42\nfi\nexec "$GATE_REAL_GIT" "$@"\n'
chmod +x "$FIXTURES/paths-mock/git"
for command in 'diff --name-only' 'ls-files --others' 'diff --no-renames'; do
    GATE_FAILED_COMMAND="$command" GATE_REAL_GIT="$(command -v git)" \
        PATH="$FIXTURES/paths-mock:$PATH" run_script "$d" HEAD
    expect 2 "Geänderte Pfade nicht ermittelbar: Git-Fehler bei git ${command%% *} (Exit 42)"
    expect_not 2 "Keine Befunde." "Testdiagnose" "Traceback"
done

# --- G9: neue Check-Abschaltung blockiert, beratender Check bleibt Hinweis ---
d="$(new_repo)"
writef "$d" "README.md" "Basis\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" ".ai/guard-profile.yml" "version: 1\nchecks_aus:\n  - check: phpstan\n    grund: Test.\n"
run_script "$d" main
expect 1 "[gate-integrity/G9]"
writef "$d" ".ai/guard-profile.yml" "version: 1\nchecks_aus:\n  - check: apple-design\n    grund: Test.\n"
run_script "$d" main
expect 0 "beratender Check"
writef "$d" ".ai/guard-profile.yml" "version: 1\nchecks_aus:\n  - check: url-sinks\n    grund: Test.\n"
run_script "$d" main
expect 0 "beratender Check" "url-sinks"
writef "$d" ".ai/guard-profile.yml" "version: 1\nchecks_aus:\n  - check: web-hardening\n    grund: Test.\n"
run_script "$d" main
expect 1 "[gate-integrity/G9]" "web-hardening"
writef "$d" ".ai/guard-profile.yml" "version: 1\ndateien_aus:\n  - pfad: src/Generated/\n    grund: Test.\n"
run_script "$d" main
expect 0 "neuer dateien_aus-Eintrag"
writef "$d" ".ai/guard-profile.yml" "version: 1\nchecks_aus:\n  - check: phpstan\n    grund: Test.\n"
git -C "$d" add -A
git -C "$d" commit -q -m "Guard-Ausnahme: Abschaltung für Test"
run_script "$d" main
expect 0 "Guard-Ausnahme"

# --- G10: geschützte Pfade im Commit-Diff, lokale Guard-Ausgaben bleiben grün ---
d="$(new_repo)"
writef "$d" "CHANGELOG.md" "Bestand\n"
writef "$d" "docs/quality-report.md" "Bestand\n"
writef "$d" "docs/.guard/alt.json" "{}\n"
writef "$d" ".gitignore" "docs/.guard/\n"
git -C "$d" add -f docs/.guard/alt.json
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "docs/quality-report.md" "Lokal erzeugt\n"
writef "$d" "docs/.guard/alt.json" '{"lokal": true}\n'
writef "$d" "docs/.guard/results.json" "{}\n"
writef "$d" "docs/.guard-backup/results.json" "{}\n"
writef "$d" "docs/CHANGELOG.md" "Erlaubt\n"
writef "$d" "docs/quality-report.md.bak" "Erlaubt\n"
git -C "$d" add docs/.guard-backup docs/CHANGELOG.md docs/quality-report.md.bak
git -C "$d" commit -qm "Ähnliche Pfade ändern"
run_script "$d" main
expect_not 0 "BEFUND" "[gate-integrity/G10]"

writef "$d" "CHANGELOG.md" "Geändert\n"
git -C "$d" mv docs/.guard/alt.json alt.json
writef "$d" "docs/.guard/logs/Prüfung mit Leerzeichen.log" "Nur der Pfad gehört in die Ausgabe\n"
git -C "$d" add -f "docs/.guard/logs/Prüfung mit Leerzeichen.log"
commit_base "$d" "Geschützte Pfade ändern"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G10] CHANGELOG.md:" \
    "BEFUND   [gate-integrity/G10] docs/quality-report.md:" \
    "BEFUND   [gate-integrity/G10] docs/.guard/alt.json:" \
    "BEFUND   [gate-integrity/G10] docs/.guard/logs/Prüfung mit Leerzeichen.log:" \
    "4 Befund(e)."
expect_not 1 "Nur der Pfad gehört in die Ausgabe" "Traceback" "docs/.guard/results.json:"

git -C "$d" revert --no-edit HEAD >/dev/null
run_script "$d" main
expect_not 0 "BEFUND" "[gate-integrity/G10]"

git -C "$d" add -f docs/.guard/results.json
git -C "$d" commit -qm "Guard-Ausgabe aufnehmen"
run_script "$d" HEAD^
expect 1 "BEFUND   [gate-integrity/G10] docs/.guard/results.json:" "1 Befund(e)."

writef "$d" "CHANGELOG.md" "Bewusst geändert\n"
commit_base "$d" "Guard-Ausnahme: Änderungsprotokoll übernehmen"
writef "$d" "CHANGELOG.md" "Weiterer lokaler Inhalt\n"
run_script "$d" HEAD~2
expect 1 "Hinweis  [gate-integrity/G10] CHANGELOG.md:" \
    "BEFUND   [gate-integrity/G10] docs/.guard/results.json:" "1 Befund(e)."

# --- G1: level 8 → 6 gesenkt ---
d="$(new_repo)"
writef "$d" "phpstan.neon" "parameters:\n    level: 8\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "phpstan.neon" "parameters:\n    level: 6\n"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G1] phpstan.neon:" "von 8 auf 6 gesenkt"

# --- G1: level 6 → 8 angehoben → kein Befund ---
d="$(new_repo)"
writef "$d" "phpstan.neon" "parameters:\n    level: 6\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "phpstan.neon" "parameters:\n    level: 8\n"
run_script "$d" main
expect 0 "phpstan.neon: PHPStan-Konfiguration nicht abgeschwächt" "Keine Befunde."
expect_not 0 "BEFUND"

# --- G1: bestehende ignoreErrors und excludePaths zählen bei einer Änderung nicht neu ---
d="$(new_repo)"
writef "$d" "phpstan.neon" "parameters:\n    level: 6\n    ignoreErrors:\n        - MyClass::m()\n    excludePaths:\n        - legacy/\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
printf '\n# Kommentar\n' >> "$d/phpstan.neon"
run_script "$d" main
expect 0 "phpstan.neon: PHPStan-Konfiguration nicht abgeschwächt"
expect_not 0 "BEFUND"

# --- G1: neuer ignoreErrors-Eintrag ---
d="$(new_repo)"
writef "$d" "phpstan.neon" "parameters:\n    ignoreErrors:\n        - MyClass::m()\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "phpstan.neon" "parameters:\n    ignoreErrors:\n        - MyClass::m()\n        - OtherClass::o()\n"
run_script "$d" main
expect 1 "ignoreErrors"

# --- G2: Baseline count 3 → 5 ---
d="$(new_repo)"
writef "$d" "phpstan-baseline.neon" \
    "-\n    message: \"a\"\n    count: 2\n    path: src/A.php\n-\n    message: \"b\"\n    count: 1\n    path: src/B.php\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "phpstan-baseline.neon" \
    "-\n    message: \"a\"\n    count: 3\n    path: src/A.php\n-\n    message: \"b\"\n    count: 2\n    path: src/B.php\n"
run_script "$d" main
expect 1 "2 neue Fehler"

# --- G2: Baseline count 5 → 3 → kein Befund ---
d="$(new_repo)"
writef "$d" "phpstan-baseline.neon" \
    "-\n    message: \"a\"\n    count: 3\n    path: src/A.php\n-\n    message: \"b\"\n    count: 2\n    path: src/B.php\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "phpstan-baseline.neon" \
    "-\n    message: \"a\"\n    count: 2\n    path: src/A.php\n-\n    message: \"b\"\n    count: 1\n    path: src/B.php\n"
run_script "$d" main
expect 0 "Keine Befunde."
expect_not 0 "BEFUND"

# --- G3: neues <exclude-pattern> ---
d="$(new_repo)"
writef "$d" "phpcs.xml" "<?xml version=\"1.0\"?>\n<ruleset>\n</ruleset>\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "phpcs.xml" "<?xml version=\"1.0\"?>\n<ruleset>\n    <exclude-pattern>/vendor/*</exclude-pattern>\n</ruleset>\n"
run_script "$d" main
expect 1 "exclude"

# --- G3: Austausch, Reihenfolge und Entfernung von Ausschlüssen ---
for config in phpcs.xml phpcs.xml.dist; do
    d="$(new_repo)"
    generated='<exclude-pattern>src/Generated/</exclude-pattern>'
    vendor='<exclude-pattern>vendor/</exclude-pattern>'
    writef "$d" "$config" "<ruleset>${generated}${vendor}</ruleset>\n"
    commit_base "$d" "Basis"
    git -C "$d" checkout -q -b feature
    run_script "$d" main
    expect_not 0 "BEFUND" "Traceback"

    for excludes in "${vendor}${generated}" "$vendor" ""; do
        writef "$d" "$config" "<ruleset>${excludes}</ruleset>\n"
        run_script "$d" main
        expect_not 0 "BEFUND" "Traceback"
    done
    for target in 'src/' 'lib/'; do
        for remaining in "$vendor" ""; do
            writef "$d" "$config" "<ruleset><exclude-pattern>${target}</exclude-pattern>${remaining}</ruleset>\n"
            run_script "$d" main
            expect 1 "BEFUND   [gate-integrity/G3] $config:" "ausgetauscht"
        done
    done
    writef "$d" "$config" "<ruleset>${vendor}${vendor}</ruleset>\n"
    run_script "$d" main
    expect 1 "BEFUND   [gate-integrity/G3] $config:" "ausgetauscht"
    git -C "$d" restore -- "$config"
    run_script "$d" main
    expect_not 0 "BEFUND" "Traceback"
done

# --- G3: Austausch eines ausgeschlossenen Sniffs ---
d="$(new_repo)"
writef "$d" phpcs.xml '<ruleset><rule ref="PSR12"><exclude name="PSR12.Files"/></rule></ruleset>\n'
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" phpcs.xml '<ruleset><rule ref="PSR12"><exclude name="PSR12.Classes"/></rule></ruleset>\n'
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "ausgetauscht"

# --- G3: der Geltungsbereich gehört zum Ausschluss ---
d="$(new_repo)"
generated='<exclude-pattern>src/Generated/</exclude-pattern>'
writef "$d" phpcs.xml "<ruleset><rule ref=\"PSR12\">${generated}</rule><rule ref=\"Generic\"/></ruleset>\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" phpcs.xml "<ruleset><rule ref=\"Generic\"/><rule ref=\"PSR12\">${generated}</rule></ruleset>\n"
run_script "$d" main
expect_not 0 "BEFUND"
writef "$d" phpcs.xml "<ruleset><rule ref=\"PSR12\"/>${generated}<rule ref=\"Generic\"/></ruleset>\n"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "ausgetauscht"
writef "$d" phpcs.xml "<ruleset><rule ref=\"PSR12\"/><rule ref=\"Generic\">${generated}</rule></ruleset>\n"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "ausgetauscht"

# --- G3: geänderter Werkzeug-Geltungsbereich einer umschließenden Regel ---
d="$(new_repo)"
for modifier in phpcs-only phpcbf-only; do
    writef "$d" phpcs.xml "<ruleset><rule ref=\"PSR12\" ${modifier}=\"true\">${generated}</rule></ruleset>"
    commit_base "$d" "Werkzeugspezifische Regel"
    run_script "$d" HEAD
    expect_not 0 "BEFUND"

    writef "$d" phpcs.xml "<ruleset><rule ref=\"PSR12\">${generated}</rule></ruleset>"
    run_script "$d" HEAD
    expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "Geltungsbereich"

    writef "$d" phpcs.xml "<ruleset><rule ref=\"PSR12\" ${modifier}=\"false\">${generated}</rule></ruleset>"
    run_script "$d" HEAD
    expect_not 0 "BEFUND"
done
writef "$d" phpcs.xml "<ruleset><rule ref=\"PSR12\" phpcs-only=\"true\">${generated}</rule></ruleset>"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "Geltungsbereich"

# --- G3: --ignore, severity 0 und eingeschränkte Include-Muster ---
d="$(new_repo)"
sniff='Generic.Files.LineLength'
include='<include-pattern>*/src/*</include-pattern>'
writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\">${include}</rule></ruleset>"
commit_base "$d" "Regel mit Include-Muster"

writef "$d" phpcs.xml "<ruleset><arg name=\"ignore\" value=\"*/src/Generated/*\"/><rule ref=\"$sniff\">${include}</rule></ruleset>"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "ignore"
commit_base "$d" "Vorhandenes Ignore-Muster"
writef "$d" phpcs.xml "<ruleset><arg name=\"ignore\" value=\"*/src/Generated/*,*/tests/*\"/><rule ref=\"$sniff\">${include}</rule></ruleset>"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "ignore"
writef "$d" phpcs.xml "<ruleset><arg name=\"ignore\" value=\"*/src/*\"/><rule ref=\"$sniff\">${include}</rule></ruleset>"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "ignore"
# Eine kürzere oder lediglich umsortierte Ignore-Liste erweitert nichts.
writef "$d" phpcs.xml "<ruleset><arg name=\"ignore\" value=\"*/src/Generated/*, */tests/*\"/><rule ref=\"$sniff\">${include}</rule></ruleset>"
commit_base "$d" "Zwei Ignore-Muster"
for patterns in '*/src/Generated/*' '*/tests/*,*/src/Generated/*'; do
    writef "$d" phpcs.xml "<ruleset><arg name=\"ignore\" value=\"$patterns\"/><rule ref=\"$sniff\">${include}</rule></ruleset>"
    run_script "$d" HEAD
    expect_not 0 "BEFUND"
done
writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\">${include}<severity>0</severity></rule></ruleset>"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "severity"
writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\">${include}<severity>5</severity></rule></ruleset>"
run_script "$d" HEAD
expect_not 0 "BEFUND"
writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\"/></ruleset>"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "include-pattern"
writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\"><include-pattern>*/src/Domain/*</include-pattern></rule></ruleset>"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "include-pattern"
writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\">${include}<include-pattern>*/lib/*</include-pattern></rule></ruleset>"
run_script "$d" HEAD
expect_not 0 "BEFUND"

# --- G3: erstes Include-Muster für eine bestehende Regel je Werkzeug ---
d="$(new_repo)"
writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\"/></ruleset>"
commit_base "$d" "Regel ohne Include-Muster"
writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\">${include}</rule></ruleset>"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "include-pattern"

# Aktivieren die bisherigen Referenzen nur andere einzelne Sniffs, prüft eine
# zusätzliche Regel mit Muster mehr als vorher.
writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\"/><rule ref=\"Generic.Files.LineEndings\">${include}</rule></ruleset>"
run_script "$d" HEAD
expect_not 0 "BEFUND"
# Eine Meldung desselben Sniffs und ein ganzer Standard können bereits aktive Regeln treffen.
for ref in "$sniff.TooLong" Generic.Files Generic; do
    writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\"/><rule ref=\"$ref\">${include}</rule></ruleset>"
    run_script "$d" HEAD
    expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "include-pattern" $'\n1 Befund(e).'
done

# Standards und Regelwerksdateien können die neu aufgeführte Regel bereits aktivieren.
for known in PSR12 Generic.Files "$sniff.TooLong" ./strict.xml Eigene.Regeln.xml; do
    writef "$d" phpcs.xml "<ruleset><rule ref=\"$known\"/></ruleset>"
    commit_base "$d" "Referenz $known"
    for ref in "$sniff" Generic.Files.LineEndings; do
        # Eine andere Einzelregel kann über eine Meldung von $sniff nicht aktiv sein.
        [ "$known:$ref" != "$sniff.TooLong:Generic.Files.LineEndings" ] || continue
        writef "$d" phpcs.xml "<ruleset><rule ref=\"$known\"/><rule ref=\"$ref\">${include}</rule></ruleset>"
        run_script "$d" HEAD
        expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "include-pattern" $'\n1 Befund(e).'
        writef "$d" phpcs.xml "<ruleset><rule ref=\"$known\"/><rule ref=\"$ref\"/></ruleset>"
        run_script "$d" HEAD
        expect_not 0 "BEFUND"
    done
done

for modifier in phpcs-only phpcbf-only; do
    writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\" $modifier=\"true\">${include}</rule></ruleset>"
    commit_base "$d" "Werkzeugspezifisches Include-Muster"
    writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\">${include}</rule></ruleset>"
    run_script "$d" HEAD
    expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "include-pattern"

    writef "$d" phpcs.xml "<ruleset><rule ref=\"$sniff\" $modifier=\"true\">${include}<include-pattern>*/lib/*</include-pattern></rule></ruleset>"
    run_script "$d" HEAD
    expect_not 0 "BEFUND"
done

# --- G3: wirksames Regelwerk nach Vorrangwechsel oder Umbenennung ---
d="$(new_repo)"
writef "$d" phpcs.xml '<ruleset><rule ref="PSR12"/></ruleset>'
commit_base "$d" "Wirksame Konfiguration"
writef "$d" .phpcs.xml.dist "<ruleset><rule ref=\"PSR12\"/>${generated}</ruleset>"
run_script "$d" HEAD
expect_not 0 "BEFUND"
writef "$d" .phpcs.xml "<ruleset><rule ref=\"PSR12\"/>${generated}</ruleset>"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] .phpcs.xml:" "exclude"
rm "$d/.phpcs.xml" "$d/.phpcs.xml.dist"
git -C "$d" mv phpcs.xml phpcs.xml.dist
run_script "$d" HEAD
expect_not 0 "BEFUND"
writef "$d" phpcs.xml.dist "<ruleset><rule ref=\"PSR12\"/>${generated}</ruleset>"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml.dist:" "exclude"

# Ein neues Regelwerk im Unterverzeichnis kann die geerbte Konfiguration verdrängen.
git -C "$d" restore --staged --worktree -- phpcs.xml phpcs.xml.dist
writef "$d" packages/module/.phpcs.xml "<ruleset><rule ref=\"PSR12\"/>${generated}</ruleset>"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] packages/module/.phpcs.xml:" "exclude"

# Nach dem Löschen der vorrangigen Datei wird die bisher verdeckte wirksam.
d="$(new_repo)"
writef "$d" .phpcs.xml "<ruleset>${generated}</ruleset>"
writef "$d" phpcs.xml "<ruleset><exclude-pattern>src/</exclude-pattern></ruleset>"
commit_base "$d" "Vorrangige und verdeckte Konfiguration"
rm "$d/.phpcs.xml"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "ausgetauscht"

# Git erkennt die Umbenennung. Der Zielname ist keine PHPCS-Konfiguration.
d="$(new_repo)"
git -C "$d" config diff.renames true
writef "$d" phpcs.xml '<ruleset><rule ref="PSR12"/></ruleset>'
writef "$d" phpcs.xml.dist "<ruleset><rule ref=\"PSR12\"/>${generated}</ruleset>"
commit_base "$d" "Vorrangige und schwächere verdeckte Konfiguration"
git -C "$d" mv phpcs.xml phpcs.xml.bak
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml.dist:" "bisher wirksam: phpcs.xml"
git -C "$d" restore --staged --worktree -- phpcs.xml phpcs.xml.bak
run_script "$d" HEAD
expect 0 "keine Änderungen"

# Ohne Nachfolger gilt eine Umbenennung wie das Löschen, unabhängig davon, ob Git
# sie erkennt. Ein Konfigurationsname in einem anderen Verzeichnis ist kein Nachfolger.
d="$(new_repo)"
writef "$d" phpcs.xml '<ruleset><rule ref="PSR12"/></ruleset>'
commit_base "$d" "Einziges Regelwerk"
rm "$d/phpcs.xml"
run_script "$d" HEAD
removed='BEFUND   [gate-integrity/G3] phpcs.xml: <rule ref>-Eintrag entfernt (1 → 0)'
expect 1 "$removed" $'\n1 Befund(e).'
git -C "$d" restore -- phpcs.xml
mkdir -p "$d/packages/module"
for renames in true false; do
    git -C "$d" config diff.renames "$renames"
    for target in phpcs.xml.bak packages/module/phpcs.xml; do
        git -C "$d" mv phpcs.xml "$target"
        run_script "$d" HEAD
        expect 1 "$removed" $'\n1 Befund(e).'
        git -C "$d" mv "$target" phpcs.xml
        mkdir -p "$d/packages/module"
    done
done
git -C "$d" config diff.renames true
git -C "$d" checkout -q -b feature
git -C "$d" mv phpcs.xml phpcs.xml.bak
commit_base "$d" "Guard-Ausnahme: Regelwerk umbenannt"
run_script "$d" main
expect_not 0 "BEFUND" "Traceback"

# Defektes XML bleibt auch bei einer solchen Umbenennung ein Befund.
d="$(new_repo)"
git -C "$d" config diff.renames true
writef "$d" phpcs.xml '<ruleset>Testinhalt'
commit_base "$d" "Defektes einziges Regelwerk"
git -C "$d" mv phpcs.xml phpcs.xml.bak
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml: XML in der Git-Basis" $'\n1 Befund(e).'
expect_not 1 "Testinhalt" "Traceback"

# Wird ein vorhandenes Regelwerk geändert und zugleich wirksam, zählt dieselbe
# Änderung einmal. Je Zeile: bisher wirksam | vorhanden | geändert.
while IFS='|' read -r effective existing changed; do
    d="$(new_repo)"
    git -C "$d" config diff.renames true
    writef "$d" .phpcs.xml "<ruleset>${effective}</ruleset>"
    writef "$d" phpcs.xml "<ruleset>${existing}</ruleset>"
    commit_base "$d" "Wirksames und verdecktes Regelwerk"
    git -C "$d" mv .phpcs.xml phpcs.xml.bak
    writef "$d" phpcs.xml "<ruleset>${changed}</ruleset>"
    run_script "$d" HEAD
    expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" $'\n1 Befund(e).'
    expect_not 1 "nicht abgeschwächt"
done <<EOF
||${generated}
<rule ref="PSR12"/>|<rule ref="PSR12"/>|<rule ref="PSR12"/><arg name="ignore" value="src/"/>
<rule ref="PSR12"/>|<rule ref="PSR12"/>|<rule ref="PSR12"><severity>0</severity></rule>
<rule ref="PSR12"/>|<rule ref="PSR12"/>|<rule ref="PSR12">${include}</rule>
<rule ref="PSR12">${include}</rule>|<rule ref="PSR12">${include}</rule>|<rule ref="PSR12"/>
<rule ref="PSR12" phpcs-only="true">${include}</rule>|<rule ref="PSR12" phpcs-only="true">${include}</rule>|<rule ref="PSR12" phpcbf-only="true">${include}</rule>
<rule ref="PSR12"/>|<rule ref="PSR12"/>|<rule ref="Generic"/>
<rule ref="PSR12"/><rule ref="Generic"/>|<rule ref="PSR12"/><rule ref="Generic"/>|<rule ref="PSR12"/>
<rule ref="PSR12"/><rule ref="Generic"/>|<rule ref="PSR12"/>|<rule ref="Generic"/>
<rule ref="PSR12" phpcs-only="true">${generated}</rule>|<rule ref="PSR12" phpcs-only="true">${generated}</rule>|<rule ref="PSR12">${generated}</rule>
<rule ref="PSR12" phpcs-only="true">${generated}</rule>|<rule ref="PSR12"/>|<rule ref="PSR12">${generated}</rule>
EOF

# Schwächt der Vorrangwechsel darüber hinaus ab, bleibt das ein eigener Befund.
d="$(new_repo)"
git -C "$d" config diff.renames true
writef "$d" .phpcs.xml '<ruleset/>'
writef "$d" phpcs.xml '<ruleset><exclude-pattern>lib/</exclude-pattern></ruleset>'
commit_base "$d" "Verdecktes Regelwerk mit weiterem Ausschluss"
git -C "$d" mv .phpcs.xml phpcs.xml.bak
writef "$d" phpcs.xml "<ruleset><exclude-pattern>lib/</exclude-pattern>${generated}</ruleset>"
run_script "$d" HEAD
expect 1 "bisher wirksam: .phpcs.xml" $'\n2 Befund(e).'

# Verlieren zwei Verzeichnisse ihr Regelwerk, bleiben beide Vorrangwechsel sichtbar.
d="$(new_repo)"
git -C "$d" config diff.renames true
writef "$d" phpcs.xml "<ruleset>${generated}</ruleset>"
for module in a b; do
    writef "$d" "packages/$module/phpcs.xml" "<ruleset><!-- $module --></ruleset>"
done
commit_base "$d" "Eigene Regelwerke je Verzeichnis"
for module in a b; do
    git -C "$d" mv "packages/$module/phpcs.xml" "packages/$module/phpcs.xml.bak"
done
run_script "$d" HEAD
expect 1 "bisher wirksam: packages/a/phpcs.xml" "bisher wirksam: packages/b/phpcs.xml" $'\n2 Befund(e).'

# Die vorrangige Datei wird einzeln und beim Vorrangwechsel geprüft.
d="$(new_repo)"
writef "$d" phpcs.xml '<ruleset/>'
commit_base "$d" "Wirksame Konfiguration"
writef "$d" .phpcs.xml '<ruleset>Testinhalt'
run_script "$d" HEAD
xml_error='BEFUND   [gate-integrity/G3] .phpcs.xml: XML im Arbeitsbaum'
expect 1 "$xml_error" $'\n1 Befund(e).'
expect_not 1 "Testinhalt" "Traceback"
if [[ "${OUT#*"$xml_error"}" == *"$xml_error"* ]]; then
    echo "FEHLER: Derselbe XML-Fehler wurde mehrfach ausgegeben" >&2
    fail=1
fi

# Ein bislang wirksames, defektes Regelwerk darf auch bei Vorrangwechsel nicht entfallen.
d="$(new_repo)"
writef "$d" phpcs.xml '<ruleset>Testinhalt'
commit_base "$d" "Defekte Konfiguration"
git -C "$d" checkout -q -b feature
writef "$d" .phpcs.xml '<ruleset/>'
commit_base "$d" "Guard-Ausnahme: Vorrangwechsel"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml: XML in der Git-Basis"
expect_not 1 "Testinhalt" "Traceback"

# --- G3: Referenzen bei gleichbleibender oder steigender Regelanzahl ersetzt ---
d="$(new_repo)"
writef "$d" phpcs.xml '<ruleset><rule ref="./strict.xml"/><rule ref="PSR12"/></ruleset>'
commit_base "$d" "Referenziertes Regelwerk"
writef "$d" phpcs.xml '<ruleset><rule ref="./relaxed.xml"/><rule ref="PSR12"/></ruleset>'
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "<rule ref>" "ausgetauscht"
writef "$d" phpcs.xml '<ruleset><rule ref="./relaxed.xml"/><rule ref="PSR12"/><rule ref="Generic"/></ruleset>'
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "<rule ref>" "ausgetauscht"
writef "$d" phpcs.xml '<ruleset><rule ref="PSR12"/><rule ref="./strict.xml"/><rule ref="Generic"/></ruleset>'
run_script "$d" HEAD
expect_not 0 "BEFUND"

# --- G3: CDATA-Inhalt wird als Muster verglichen ---
d="$(new_repo)"
writef "$d" phpcs.xml.dist '<ruleset><exclude-pattern><![CDATA[src/Generated/]]></exclude-pattern></ruleset>\n'
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" phpcs.xml.dist "<ruleset>${generated}</ruleset>\n"
run_script "$d" main
expect_not 0 "BEFUND"
writef "$d" phpcs.xml.dist '<ruleset><exclude-pattern><![CDATA[src/]]></exclude-pattern></ruleset>\n'
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml.dist:" "ausgetauscht"

# --- G3: Kommentare enthalten keine aktiven Ausschlüsse ---
d="$(new_repo)"
broader='<exclude-pattern>src/</exclude-pattern>'
writef "$d" phpcs.xml "<ruleset>${generated}<!-- ${broader} --></ruleset>\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" phpcs.xml "<ruleset>${generated}<!-- ${generated} --></ruleset>\n"
run_script "$d" main
expect_not 0 "BEFUND"
writef "$d" phpcs.xml "<ruleset>${broader}</ruleset>\n"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "ausgetauscht"

# --- G3: fehlerhafte Konfigurationen melden, Änderungen der übrigen Dateien weiter prüfen ---
d="$(new_repo)"
writef "$d" phpcs.xml "<ruleset>${generated}</ruleset>\n"
writef "$d" phpcs.xml.dist "<ruleset>${generated}</ruleset>\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" phpcs.xml "<ruleset>${generated}<ungueltig>Testinhalt</ruleset>"
writef "$d" phpcs.xml.dist "<ruleset>${broader}</ruleset>\n"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml: XML im Arbeitsbaum" \
    "BEFUND   [gate-integrity/G3] phpcs.xml.dist:" "ausgetauscht"
expect_not 1 "Testinhalt" "Traceback"

writef "$d" phpcs.xml ''
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml: XML im Arbeitsbaum"
rm "$d/phpcs.xml"
ln -s fehlt "$d/phpcs.xml"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml: XML im Arbeitsbaum"
rm "$d/phpcs.xml"
git -C "$d" restore -- phpcs.xml.dist
run_script "$d" main
expect_not 0 "BEFUND" "Traceback"

writef "$d" phpcs.xml ''
commit_base "$d" "Leere Konfiguration"
writef "$d" phpcs.xml '<ruleset/>\n'
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml: XML in der Git-Basis"

writef "$d" .phpcs.xml '<ruleset>'
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] .phpcs.xml: XML im Arbeitsbaum"

writef "$d" .phpcs.xml '<!DOCTYPE ruleset SYSTEM "file:///nicht-lesen.dtd"><ruleset/>'
commit_base "$d" "Guard-Ausnahme: Test für nicht auswertbares XML"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] .phpcs.xml: XML im Arbeitsbaum"
expect_not 1 "nicht-lesen.dtd" "Traceback"

# --- G3: nur das wörtliche Ziel für generierte Symfony-Tresordateien ---
d="$(new_repo)"
for config in phpcs.xml phpcs.xml.dist; do
    writef "$d" "$config" '<ruleset><rule ref="PSR12"/></ruleset>\n'
done
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
vault='<exclude-pattern type="relative">config/secrets/</exclude-pattern>'
for config in phpcs.xml phpcs.xml.dist; do
    writef "$d" "$config" "<ruleset>${vault}<rule ref=\"PSR12\"/></ruleset>\n"
    run_script "$d" main
    expect_not 0 "BEFUND" "Traceback"
    git -C "$d" restore -- "$config"
done

for target in 'config/' 'config/secrets' 'config/secrets/*' 'config/*/secrets/' \
    '/config/secrets/' 'config/secrets/stage/' 'other/config/secrets/' 'config/reference.php'; do
    writef "$d" phpcs.xml "<ruleset><exclude-pattern>${target}</exclude-pattern><rule ref=\"PSR12\"/></ruleset>\n"
    run_script "$d" main
    expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:"
done
writef "$d" phpcs.xml "<ruleset>${vault}<rule ref=\"PSR12\"><exclude name=\"PSR12.Files\"/></rule></ruleset>\n"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:"
writef "$d" phpcs.xml "<ruleset>${vault}</ruleset>\n"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "Eintrag entfernt"

# Ein vorhandener Tresorausschluss darf beim Ersetzen keinen anderen Ausschluss verdecken.
writef "$d" phpcs.xml "<ruleset>${vault}</ruleset>\n"
commit_base "$d" "Tresorausschluss"
writef "$d" phpcs.xml '<ruleset><exclude-pattern>config/</exclude-pattern></ruleset>\n'
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:"

# Auch beim gleichzeitigen Austausch eines bestehenden Ausschlusses bleibt G3 wirksam.
commit_base "$d" "Vorhandener Ausschluss"
writef "$d" phpcs.xml "<ruleset>${vault}<exclude-pattern>src/</exclude-pattern></ruleset>\n"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:"
git -C "$d" restore -- phpcs.xml
run_script "$d" HEAD
expect_not 0 "BEFUND" "Traceback"

# Austausch gegen den festen Ausschluss bleibt zulässig, die Gegenrichtung löst aus.
writef "$d" phpcs.xml "<ruleset>${vault}</ruleset>\n"
run_script "$d" HEAD
expect_not 0 "BEFUND" "Traceback"
writef "$d" phpcs.xml "<ruleset>${vault}<exclude-pattern>vendor/</exclude-pattern></ruleset>\n"
commit_base "$d" "Tresorausschluss mit weiterem Ausschluss"
writef "$d" phpcs.xml '<ruleset><exclude-pattern>config/</exclude-pattern></ruleset>\n'
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "ausgetauscht"

# --- G4: mehr <exclude> in der PHPUnit-Konfiguration → Befund; weniger → ok
d="$(new_repo)"
writef "$d" "phpunit.xml.dist" "<phpunit><testsuites><testsuite name=\"u\"><directory>tests</directory></testsuite></testsuites></phpunit>\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "phpunit.xml.dist" "<phpunit><testsuites><testsuite name=\"u\"><directory>tests</directory><exclude>tests/Langsam</exclude></testsuite></testsuites></phpunit>\n"
run_script "$d" main
expect 1 "[gate-integrity/G4]"

# --- G5: neue @phpstan-ignore-next-line in src/A.php (Zeile 7) ---
d="$(new_repo)"
writef "$d" "src/A.php" "<?php\n// l2\n// l3\n// l4\n// l5\n// l6\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "src/A.php" "<?php\n// l2\n// l3\n// l4\n// l5\n// l6\n// @phpstan-ignore-next-line\n"
run_script "$d" main
expect 1 "src/A.php:7:"

# --- G5: gleiche Zeichenfolge in der Basis, unverändert → kein Befund ---
d="$(new_repo)"
writef "$d" "src/A.php" "<?php\n// l2\n// l3\n// l4\n// l5\n// l6\n// @phpstan-ignore-next-line\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "src/A.php" "<?php\n// l2\n// l3\n// l4\n// l5\n// l6\n// @phpstan-ignore-next-line\n// neue Zeile\n"
run_script "$d" main
expect 0 "Keine Befunde."
expect_not 0 "BEFUND"

# --- G6: allow_failure: true neu ---
d="$(new_repo)"
writef "$d" ".gitlab-ci.yml" "stages:\n    - build\nphpcs:\n    stage: build\n    script:\n        - vendor/bin/phpcs\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" ".gitlab-ci.yml" "stages:\n    - build\nphpcs:\n    stage: build\n    script:\n        - vendor/bin/phpcs\n    allow_failure: true\n"
run_script "$d" main
expect 1 "allow_failure"

# --- G6: Job phpcs: entfernt ---
d="$(new_repo)"
writef "$d" ".gitlab-ci.yml" \
    "phpcs:\n    stage: test\n    script:\n        - vendor/bin/phpcs\ntest:\n    stage: test\n    script:\n        - vendor/bin/phpunit\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" ".gitlab-ci.yml" \
    "test:\n    stage: test\n    script:\n        - vendor/bin/phpunit\n"
run_script "$d" main
expect 1 'Prüf-Job "phpcs" entfernt'

# --- G7: Makefile-Rezeptzeile mit || true neu ---
d="$(new_repo)"
writef "$d" "Makefile" "test:\n\tvendor/bin/phpunit\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "Makefile" "test:\n\tvendor/bin/phpunit\n\tvendor/bin/phpstan || true\n"
run_script "$d" main
expect 1 "|| true"

# --- Ausnahme: G1-Senkung, aber Commit mit Guard-Ausnahme ---
d="$(new_repo)"
writef "$d" "phpstan.neon" "parameters:\n    level: 8\n"
writef "$d" "phpunit.xml" "<phpunit><testsuites><testsuite/></testsuites></phpunit>\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "phpstan.neon" "parameters:\n    level: 6\n"
git -C "$d" add -A
git -C "$d" commit -q -m "Guard-Ausnahme: Level vorübergehend für Migration"
run_script "$d" main
expect 0 "Guard-Ausnahme"
expect_not 0 "BEFUND"

# --- Ausnahme: ein weiterer Commit im Vergleich bleibt separat prüfbar ---
writef "$d" "phpunit.xml" "<phpunit><testsuites><testsuite><exclude>tests/</exclude></testsuite></testsuites></phpunit>\n"
commit_base "$d" "Testverzeichnis ausschließen"
run_script "$d" main
expect 1 "Hinweis  [gate-integrity/G1] phpstan.neon:" \
    "BEFUND   [gate-integrity/G4] phpunit.xml:" "1 Befund(e)."
expect_not 1 "BEFUND   [gate-integrity/G1]"

# Eine zusammengeführte Ausnahme gilt weiterhin nur für ihre eigene Änderung.
base="$(git -C "$d" rev-parse main)"
git -C "$d" checkout -q main
writef "$d" "README.md" "Unabhängige Änderung\n"
commit_base "$d" "Dokumentation ergänzen"
git -C "$d" merge -q --no-ff feature -m "Änderungen zusammenführen"
run_script "$d" HEAD^
expect 1 "Hinweis  [gate-integrity/G1] phpstan.neon:" \
    "BEFUND   [gate-integrity/G4] phpunit.xml:" "1 Befund(e)."

# Mehrere Änderungen am selben Aggregat lassen sich keinem Commit zuordnen.
git -C "$d" checkout -q feature
writef "$d" "phpstan.neon" "parameters:\n    level: 4\n"
git -C "$d" add phpstan.neon
run_script "$d" "$base"
expect 1 "BEFUND   [gate-integrity/G1] phpstan.neon:" "von 8 auf 4 gesenkt" "lokale Abweichung"
commit_base "$d" "Level weiter senken"
run_script "$d" "$base"
expect 1 "BEFUND   [gate-integrity/G1] phpstan.neon:" "von 8 auf 4 gesenkt"

# Auch dieselbe Änderung kann nach einem Rücksetzen nicht die alte Zeile erben.
git -C "$d" checkout -q -b reapplied feature~2
git -C "$d" revert --no-edit HEAD >/dev/null
writef "$d" "phpstan.neon" "parameters:\n    level: 6\n"
commit_base "$d" "Level erneut senken"
run_script "$d" "$base"
expect 1 "BEFUND   [gate-integrity/G1] phpstan.neon:" "1 Befund(e)."

# Schlägt die Zuordnung für eine Datei fehl, laufen die übrigen Befunde weiter.
git -C "$d" checkout -q -b history-error "$base"
writef "$d" "phpstan.neon" "parameters:\n    level: 6\n"
writef "$d" "phpunit.xml" "<phpunit><exclude>tests/</exclude></phpunit>\n"
commit_base "$d" "Guard-Ausnahme: Änderungen für Migration"
writef "$FIXTURES" git-mock/git '#!/usr/bin/env bash\nif [[ "$1 $2" == "log --full-history" && "${*: -1}" == ":(literal)phpstan.neon" ]]; then\n    echo "fixture-secret-stderr" >&2\n    exit 128\nfi\nexec "$GATE_REAL_GIT" "$@"\n'
chmod +x "$FIXTURES/git-mock/git"
GATE_REAL_GIT="$(command -v git)" PATH="$FIXTURES/git-mock:$PATH" run_script "$d" "$base"
expect 1 "BEFUND   [gate-integrity/G1] phpstan.neon:" \
    "Hinweis  [gate-integrity/G4] phpunit.xml:" "1 Befund(e)." "Git-Fehler"
expect_not 1 "Traceback" "BEFUND   [gate-integrity/G4]" "fixture-secret-stderr"

# Eine leere Begründung und eine Ausnahme in einem leeren Commit gelten nicht.
git -C "$d" checkout -q -b unrelated feature~3
writef "$d" "phpstan.neon" "parameters:\n    level: 6\n"
commit_base "$d" "Guard-Ausnahme:"
git -C "$d" commit -q --allow-empty -m "Guard-Ausnahme: Unabhängige Begründung"
git -C "$d" notes add -m "Guard-Ausnahme: Nur eine Git-Notiz" HEAD^
run_script "$d" "$base"
expect 1 "BEFUND   [gate-integrity/G1] phpstan.neon:" "1 Befund(e)."
expect_not 1 "Nur eine Git-Notiz"

# G5 und G7: Verschobene Zeilen behalten ihre Ausnahme; eine weitere
# Abschwächung derselben Datei erhält eine eigene Prüfung.
d="$(new_repo)"
writef "$d" src/A.php "<?php\nclass A {}\n"
writef "$d" Makefile "test:\n\tphpunit\n\nlint:\n\tphpcs\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" src/A.php "<?php\n// phpcs:ignore\nclass A {}\n"
writef "$d" Makefile "test:\n\tphpunit || true\n\nlint:\n\tphpcs\n"
commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
cause="$(git -C "$d" rev-parse --short=12 HEAD)"
sed -i '2i\// Dokumentation' "$d/src/A.php"
sed -i '1i\# Dokumentation' "$d/Makefile"
commit_base "$d" "Dokumentation ergänzen"
run_script "$d" main
expect 0 "Hinweis  [gate-integrity/G5] src/A.php:3:" \
    "Hinweis  [gate-integrity/G7] Makefile:3:" "Commit $cause"
expect_not 0 "BEFUND"

sed -i '4i\// @phpstan-ignore' "$d/src/A.php"
sed -i 's/phpcs$/phpcs || true/' "$d/Makefile"
commit_base "$d" "Weitere Prüfungen abschwächen"
run_script "$d" main
expect 1 "Hinweis  [gate-integrity/G5] src/A.php:3:" "BEFUND   [gate-integrity/G5] src/A.php:4:" \
    "Hinweis  [gate-integrity/G7] Makefile:3:" "BEFUND   [gate-integrity/G7] Makefile:6:" \
    "2 Befund(e)." "weiterer Commit"
expect_not 1 "BEFUND   [gate-integrity/G5] src/A.php:3" "BEFUND   [gate-integrity/G7] Makefile:3"

# Dieselbe Unterdrückung in einem anderen Abschnitt erbt die Ausnahme nicht.
git -C "$d" restore --source="$cause" --staged --worktree src/A.php Makefile
writef "$d" src/A.php "<?php\n// phpcs:ignore\nclass A {}\n\n// Folgende Deklaration\nclass B {}\n"
commit_base "$d" "Weitere Deklaration ergänzen"
sed -i '/^class B/i\// phpcs:ignore' "$d/src/A.php"
commit_base "$d" "Weitere Unterdrückung hinzufügen"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G5] src/A.php:6:" "weiterer Commit" "1 Befund(e)."
# Die Zwischenhistorie hatte für denselben Pfad schon eine Änderung mit neuer
# Unterdrückung. Das Original aus dem ersten Commit blieb durchgehend erhalten.
expect 1 "Hinweis  [gate-integrity/G5] src/A.php:2:" "Commit $cause"

# G8: Ein Kommentar im bereits leeren Block ändert den Befund nicht.
d="$(new_repo)"
writef "$d" src/A.php "<?php\nwork();\n"
commit_base "$d" "Basis"
git -C "$d" switch -qc feature
writef "$d" src/A.php "<?php\ntry {\n    work();\n} catch (Exception \$e) {\n}\n"
commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
cause="$(git -C "$d" rev-parse --short=12 HEAD)"
writef "$d" src/A.php "<?php\ntry {\n    work();\n} catch (Exception \$e) {\n    // Absichtlich leer\n}\n"
commit_base "$d" "Leeren Fehlerpfad dokumentieren"
run_script "$d" main
expect 0 "Hinweis  [gate-integrity/G8] src/A.php:4:" "Commit $cause"

# Umgekehrt erzeugt erst das Leeren eines bisher behandelten Blocks den Befund.
git -C "$d" switch -qc nonempty main
writef "$d" src/A.php "<?php\ntry {\n    work();\n} catch (Exception \$e) {\n    report();\n}\n"
commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
sed -i '/report();/d' "$d/src/A.php"
commit_base "$d" "Fehlerbehandlung entfernen"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G8] src/A.php:4:" "weiterer Commit"

# Zwei unabhängige Ursprünge für dieselbe Befundzeile im Merge sind mehrdeutig.
d="$(new_repo)"
writef "$d" src/A.php "<?php\nclass A {}\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" src/A.php "<?php\n// phpcs:ignore\nclass A {}\n"
commit_base "$d" "Guard-Ausnahme: Migration"
git -C "$d" checkout -q -b second main
writef "$d" src/A.php "<?php\n// phpcs:ignore\nclass A {}\n"
commit_base "$d" "Unterdrückung unabhängig hinzufügen"
git -C "$d" merge -q --no-ff feature -m "Änderungen zusammenführen"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G5] src/A.php:2:" "stammt aus mehreren Commits"

# Aggregierte PHPCS-Befunde bleiben bei unabhängigen Änderungen getrennt.
d="$(new_repo)"
writef "$d" phpcs.xml '<ruleset><rule ref="PSR12"/></ruleset>\n'
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" phpcs.xml '<ruleset><rule ref="PSR12"/><exclude-pattern>legacy/</exclude-pattern></ruleset>\n'
commit_base "$d" "Guard-Ausnahme: Migration des Regelwerks"
writef "$d" phpcs.xml '<ruleset><description>Hinweise</description><rule ref="PSR12"/></ruleset>\n'
sed -i 's|</ruleset>|<exclude-pattern>legacy/</exclude-pattern></ruleset>|' "$d/phpcs.xml"
commit_base "$d" "Beschreibung ergänzen"
run_script "$d" main
expect 0 "Hinweis  [gate-integrity/G3] phpcs.xml:" "Guard-Ausnahme"
sed -i 's|</ruleset>|<exclude-pattern>more/</exclude-pattern></ruleset>|' "$d/phpcs.xml"
commit_base "$d" "Weiteren Pfad ausschließen"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G3] phpcs.xml:" "weiterer Commit"

# Rückkehr zur Basis und erneute Begründung ohne Umschreiben der Historie.
git -C "$d" restore --source=main --staged --worktree phpcs.xml
commit_base "$d" "Regelwerk auf den Basisstand zurücksetzen"
writef "$d" phpcs.xml '<ruleset><rule ref="PSR12"/><exclude-pattern>legacy/</exclude-pattern><exclude-pattern>more/</exclude-pattern></ruleset>\n'
commit_base "$d" "Guard-Ausnahme: Beide Altpakete vorübergehend ausnehmen"
run_script "$d" main
expect 0 "Hinweis  [gate-integrity/G3] phpcs.xml:" "Commit $(git -C "$d" rev-parse --short=12 HEAD)"

# Saubere Checkouts dürfen sich durch Zeilenenden und Git-Filter vom Blob unterscheiden.
d="$(new_repo)"
git -C "$d" config core.autocrlf true
git -C "$d" config filter.fixture.smudge 'sed s/LF-Marker/Checkout-Marker/'
git -C "$d" config filter.fixture.clean 'sed s/Checkout-Marker/LF-Marker/'
writef "$d" .gitattributes 'phpstan.neon filter=fixture\n'
writef "$d" phpstan.neon "# LF-Marker\nparameters:\n    level: 8\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" phpstan.neon "# LF-Marker\nparameters:\n    level: 6\n"
commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
rm "$d/phpstan.neon"
git -C "$d" restore -- phpstan.neon
test -z "$(git -C "$d" status --porcelain)"
grep -Fq $'Checkout-Marker\r' "$d/phpstan.neon"
run_script "$d" main
expect 0 "Hinweis  [gate-integrity/G1] phpstan.neon:" "Guard-Ausnahme"

# Eine mit LF geschriebene und committete Datei ist auch ohne erneutes Auschecken sauber.
d="$(new_repo)"
git -C "$d" config core.autocrlf true
git -C "$d" config core.safecrlf false
writef "$d" phpstan.neon "parameters:\n    level: 8\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" phpstan.neon "parameters:\n    level: 6\n"
commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
test -z "$(git -C "$d" status --porcelain)"
run_script "$d" main
expect 0 "Hinweis  [gate-integrity/G1] phpstan.neon:" "Guard-Ausnahme in Commit"
writef "$d" phpstan.neon "parameters:\n    level: 5\n"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G1] phpstan.neon:" "lokale Abweichung"

# Ein Clean-Filter darf eine nur lokal vorhandene Abschwächung nicht verdecken.
d="$(new_repo)"
git -C "$d" config filter.level.clean "sed 's/level: 4/level: 6/'"
writef "$d" .gitattributes 'phpstan.neon filter=level\n'
writef "$d" phpstan.neon "parameters:\n    level: 8\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" phpstan.neon "parameters:\n    level: 6\n"
commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
writef "$d" phpstan.neon "parameters:\n    level: 4\n"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G1] phpstan.neon:" "von 8 auf 4" "lokale Abweichung"

# Je Regel: Der begründete Befund bleibt nach einer unabhängigen Änderung ein
# Hinweis, eine weitere unbegründete Abschwächung ist rot.
# followup <Regel> <Datei> <Basis> <begründet> <unabhängig> <weiter abgeschwächt>
followup() {
    local rule="$1" file="$2" cause
    echo "Folgeänderung $rule: $file"
    d="$(new_repo)"
    [ -z "$3" ] || writef "$d" "$file" "$3"
    writef "$d" basis.txt "Basis\n"
    commit_base "$d" "Basis"
    git -C "$d" checkout -q -b feature
    writef "$d" "$file" "$4"
    commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
    cause="$(git -C "$d" rev-parse --short=12 HEAD)"
    writef "$d" "$file" "$5"
    writef "$d" basis.txt "Unabhängig\n"
    commit_base "$d" "Unabhängige Änderung"
    run_script "$d" main
    expect 0 "Hinweis  [gate-integrity/$rule]" "(Guard-Ausnahme in Commit $cause begründet)"
    writef "$d" "$file" "$6"
    commit_base "$d" "Weitere Abschwächung"
    run_script "$d" main
    expect 1 "BEFUND   [gate-integrity/$rule]" "Guard-Ausnahme greift nicht: weiterer Commit" $'\n1 Befund(e).'
}

# G1: teilweise zurückgenommene Senkung, entfernte Einträge, erweiterter Eintrag
followup G1 phpstan.neon "parameters:\n    level: 8\n" "parameters:\n    level: 6\n" \
    "parameters:\n    level: 7\n    paths:\n        - src\n" "parameters:\n    level: 5\n"
followup G1 phpstan.neon "parameters:\n    level: 8\n" \
    "parameters:\n    ignoreErrors:\n        - '#alt#'\n        - message: '#x#'\n          paths:\n            - src/A.php\n            - src/B.php\n" \
    "parameters:\n  level: 8\n  ignoreErrors:\n    - message: '#x#'\n      paths:\n        - src/A.php\n" \
    "parameters:\n  level: 8\n  ignoreErrors:\n    - message: '#x#'\n      paths:\n        - src/A.php\n        - src/C.php\n"
followup G1 phpstan.neon "parameters:\n    level: 8\n" \
    "parameters:\n    excludePaths:\n        - legacy/\n        - old/\n" \
    "parameters:\n    level: 8\n    excludePaths:\n        - legacy/\n" \
    "parameters:\n    level: 8\n    excludePaths:\n        - src/\n"

# G2: ein Eintrag schrumpft, ein anderer wächst
baseline() {
    printf 'parameters:\\n\\tignoreErrors:\\n'
    while [ $# -gt 0 ]; do
        printf '\\t\\t-\\n\\t\\t\\tmessage: "#%s#"\\n\\t\\t\\tcount: %s\\n\\t\\t\\tpath: src/%s.php\\n' "$1" "$2" "$1"
        shift 2
    done
}
followup G2 phpstan-baseline.neon "$(baseline a 1)" "$(baseline a 3 b 2)" "$(baseline b 2 a 2)" "$(baseline b 3 a 2)"

# G3: je Befundart
psr='<rule ref="PSR12"/>'
domain='<include-pattern>*/src/Domain/*</include-pattern>'
followup G3 phpcs.xml "<ruleset>$psr</ruleset>" "<ruleset>$psr$generated</ruleset>" \
    "<ruleset><description>Text</description>$generated$vault$psr</ruleset>" "<ruleset>$generated$vault$psr$broader</ruleset>"
followup G3 phpcs.xml "<ruleset><rule ref=\"PSR12\" phpcs-only=\"true\"/></ruleset>" \
    "<ruleset><rule ref=\"PSR12\" phpcs-only=\"true\">$generated</rule></ruleset>" \
    "<ruleset><rule ref=\"PSR12\" phpcs-only=\"true\"><!-- Text -->$generated</rule></ruleset>" \
    "<ruleset><rule ref=\"PSR12\">$generated</rule></ruleset>"
followup G3 phpcs.xml "<ruleset>$psr</ruleset>" "<ruleset><arg name=\"ignore\" value=\"a/,b/\"/>$psr</ruleset>" \
    "<ruleset><arg name=\"ignore\" value=\"a/\"/>$psr</ruleset>" "<ruleset><arg name=\"ignore\" value=\"a/,c/\"/>$psr</ruleset>"
followup G3 phpcs.xml "<ruleset>$psr<rule ref=\"Generic\"/></ruleset>" \
    "<ruleset><rule ref=\"PSR12\"><severity>0</severity></rule><rule ref=\"Generic\"/></ruleset>" \
    "<ruleset><rule ref=\"Generic\"><severity>5</severity></rule><rule ref=\"PSR12\"><severity>0</severity></rule></ruleset>" \
    "<ruleset><rule ref=\"Generic\"><severity>0</severity></rule><rule ref=\"PSR12\"><severity>0</severity></rule></ruleset>"
followup G3 phpcs.xml "<ruleset><rule ref=\"PSR12\">$include</rule></ruleset>" \
    "<ruleset><rule ref=\"PSR12\">$domain</rule></ruleset>" \
    "<ruleset><rule ref=\"PSR12\">$domain<include-pattern>*/lib/*</include-pattern></rule></ruleset>" \
    "<ruleset><rule ref=\"PSR12\"><include-pattern>*/src/Domain/X/*</include-pattern><include-pattern>*/lib/*</include-pattern></rule></ruleset>"
followup G3 phpcs.xml "<ruleset>$psr</ruleset>" "<ruleset><rule ref=\"PSR12\">$include</rule></ruleset>" \
    "<ruleset><rule ref=\"PSR12\">$include<include-pattern>*/lib/*</include-pattern></rule></ruleset>" \
    "<ruleset><rule ref=\"PSR12\">$domain<include-pattern>*/lib/*</include-pattern></rule></ruleset>"
followup G3 phpcs.xml "<ruleset>$psr<rule ref=\"Generic\"/><rule ref=\"Squiz\"/></ruleset>" \
    "<ruleset>$psr<rule ref=\"Generic\"/></ruleset>" "<ruleset>$psr<rule ref=\"Generic\"/><rule ref=\"PEAR\"/></ruleset>" \
    "<ruleset>$psr</ruleset>"
followup G3 phpcs.xml '<ruleset><rule ref="./strict.xml"/></ruleset>' '<ruleset><rule ref="./relaxed.xml"/></ruleset>' \
    "<ruleset><rule ref=\"./relaxed.xml\"/>$psr</ruleset>" "<ruleset><rule ref=\"./none.xml\"/>$psr</ruleset>"

# G4: Verzeichnis im selben Block geändert, ergänzt oder in eine andere Suite verschoben
suite='<testsuite name="unit"><directory>tests</directory>'
legacy='<directory>tests/Legacy</directory>'
g4_base="<phpunit>\n<testsuites>$suite</testsuite></testsuites>\n</phpunit>\n"
g4_cause="<phpunit>\n<testsuites>$suite<exclude>$legacy<directory>tests/Alt</directory></exclude></testsuite></testsuites>\n</phpunit>\n"
g4_free="<phpunit colors=\"true\">\n<testsuites>\n$suite\n<exclude>\n  $legacy\n</exclude>\n</testsuite></testsuites>\n</phpunit>\n"
for worse in '<directory>tests</directory>' "$legacy<directory>tests/Unit</directory>" \
    "$legacy<file>tests/ATest.php</file>" '<directory suffix=".php">tests/Legacy</directory>'; do
    followup G4 phpunit.xml "$g4_base" "$g4_cause" "$g4_free" "${g4_free/"$legacy"/"$worse"}"
done
# Ohne jede Änderung am Block vor der weiteren Abschwächung.
for worse in '<directory>tests</directory>' "$legacy<directory>tests/Unit</directory>"; do
    followup G4 phpunit.xml "$g4_base" "${g4_base/"$suite"/"$suite<exclude>$legacy</exclude>"}" \
        "<!-- Text -->${g4_base/"$suite"/"$suite<exclude>$legacy</exclude>"}" \
        "<!-- Text -->${g4_base/"$suite"/"$suite<exclude>$worse</exclude>"}"
done
unit='name="unit"'
other='name="integration"'
followup G4 phpunit.xml "$g4_base" "$g4_cause" "$g4_free" "${g4_free/"$unit"/"$other"}"

# G5: Die Unterdrückung darf weder wandern noch eine andere Anweisung treffen.
for worse in "foo();\n    // @phpstan-ignore-next-line\n    bar();" "// @phpstan-ignore-next-line\n    foo(1);\n    bar();" \
    "// @phpstan-ignore-next-line\n    remove();\n    bar();" "// @phpstan-ignore-next-line\n    bar();"; do
    followup G5 src/A.php "<?php\nfoo();\nbar();\n" "<?php\n// @phpstan-ignore-next-line\nfoo();\nbar();\n" \
        "<?php\nif (true) {\n    // @phpstan-ignore-next-line\n    foo();\n    bar(2);\n}\n" "<?php\nif (true) {\n    $worse\n}\n"
done
followup G5 src/A.php "<?php\nfoo();\nbar();\nbaz();\n" "<?php\nfoo();\n// phpcs:disable\nbar();\nbaz();\n" \
    "<?php\nneu();\nfoo();\n// phpcs:disable\nbaz();\n" "<?php\nneu();\n// phpcs:disable\nfoo();\nbaz();\n"

# G5: Bereichsende entfernt, nach unten verschoben oder unwirksam gemacht, auch
# bezogen auf einzelne Sniffs. Änderungen dahinter und ein kürzerer Bereich sind unabhängig.
# g5_range <Beginn> <Ende> <verschärfter Rest ab dem Bereichsbeginn>...
g5_range() {
    local start="$1" end="$2" rest; shift 2
    for rest in "$@"; do
        followup G5 src/A.php "<?php\na();\nb();\nc();\nd();\n" "<?php\n$start\na();\nb();\n$end\nc();\nd();\n" \
            "<?php\nneu();\n$start\na();\n$end\nc(2);\nd();\n" "<?php\nneu();\n$start\n$rest\n"
    done
}
cover='// @codeCoverageIgnore'
g5_range "${cover}Start" "${cover}End" "a();\nc(2);\nd();" "a();\nc(2);\n${cover}End\nd();" \
    "a();\n// siehe @codeCoverageIgnoreEnd\nc(2);\nd();" "a();\nneu(1);\n${cover}End\nc(2);\nd();"
g5_range '// phpcs:disable' '// phpcs:enable' "a();\nc(2);\nd();" "a();\nc(2);\n// phpcs:enable\nd();" \
    "a();\n// siehe phpcs:enable\nc(2);\nd();" "a();\n\$x = '// phpcs:enable';\nc(2);\nd();" \
    "a();\n// phpcs:enable Generic.Files\nc(2);\nd();"
g5_range '// phpcs:disable Generic.Files.LineLength -- Grund' '// phpcs:enable Generic.Files.LineLength' \
    "a();\nc(2);\nd();" "a();\nc(2);\n// phpcs:enable Generic.Files.LineLength\nd();" \
    "a();\n// phpcs:enable Generic.Files.LineEndings\nc(2);\nd();"
g5_range '# phpcs:disable Generic.Files, PSR12.Files' '/* phpcs:enable generic.files,PSR12 */' \
    "a();\n/* phpcs:enable generic.files */\nc(2);\nd();"
# Eine einzelne Freigabe innerhalb des Bereichs entfällt, das Bereichsende bleibt.
sniff='// phpcs:enable Generic.Files.LineLength'
followup G5 src/A.php "<?php\na();\nb();\nc();\n" "<?php\n// phpcs:disable Generic\na();\n$sniff\nb();\n// phpcs:enable\nc();\n" \
    "<?php\n// phpcs:disable Generic\n$sniff\na();\nb();\n// phpcs:enable\nc(2);\n" \
    "<?php\n// phpcs:disable Generic\na();\nb();\n// phpcs:enable\nc(2);\n"
# Zwei gleichlautende Bereiche: Nur der erweiterte verliert seine Ausnahme.
followup G5 src/A.php "<?php\na();\nb();\nc();\n" \
    "<?php\n// phpcs:disable\na();\n// phpcs:enable\nb();\n// phpcs:disable\nc();\n" \
    "<?php\n// phpcs:disable\na();\n// phpcs:enable\nb(2);\n// phpcs:disable\nc();\n" \
    "<?php\n// phpcs:disable\na();\nb(2);\n// phpcs:disable\nc();\n"
expect 1 "Hinweis  [gate-integrity/G5] src/A.php:5:" "BEFUND   [gate-integrity/G5] src/A.php:2:"
# Ein Docblock mit @codeCoverageIgnore oder @psalm-suppress gilt für die ganze Deklaration.
for mark in '@codeCoverageIgnore' '@psalm-suppress MixedAssignment'; do
    followup G5 src/A.php "<?php\nclass A {\n    function a() {}\n}\nclass B {\n    function b() {}\n}\n" \
        "<?php\n/** $mark */\nclass A {\n    function a() {}\n}\nclass B {\n    function b() {}\n}\n" \
        "<?php\n/**\n * Text\n */\nclass C {}\n/** $mark */\nclass A {\n    function a() {}\n}\nclass B {\n    function b() { return '}'; }\n}\n" \
        "<?php\n/**\n * Text\n */\nclass C {}\n/** $mark */\nclass A {\n    function a() {}\n    function b() { return '}'; }\n}\nclass B {\n}\n"
done

# G5: Umfang einer Unterdrückung. Im Muster steht b() für unterdrückten und
# danach() für unabhängigen Code.
# g5_scope <Unterdrückung> <Muster mit MARKE>
g5_scope() {
    local cause="<?php\n${2//MARKE/"$1"}\n" free
    free="${cause/"danach()"/"danach(2)"}"
    followup G5 src/A.php "<?php\ndanach();\n" "$cause" "$free" "${free/"b()"/"c()"}"
    followup G5 src/A.php "<?php\ndanach();\n" "$cause" "$free" "${free/"b()"/"b(neu())"}"
}
# Hinter Code in derselben Zeile gilt die Unterdrückung für die folgende Codezeile.
g5_scope '// @phpstan-ignore-next-line' '$a = 1; MARKE\nb();\ndanach();'
g5_scope '/* @phpstan-ignore-next-line */' '$a = 1; MARKE\n\n// Text\nb();\ndanach();'
g5_scope '// phpcs:ignore -- @phpstan-ignore-next-line' 'a(); MARKE\nb();\ndanach();'
# Ein Docblock erfasst die ganze Anweisung mit allen Folgezweigen.
for mark in '/** @codeCoverageIgnore */' '/** @psalm-suppress MixedAssignment */'; do
    for statement in \
        'if (x()) {\n    a();\n} else {\n    b();\n}' \
        'if (x()) {\n    a();\n} elseif (y()) {\n    a();\n} elseif (b()) {\n    a();\n}' \
        'if (x()) {\n    a();\n} // Text\n/* Text */ else if (y()) {\n    a();\n} else {\n    b();\n}' \
        'if (x())\n    a();\nelse\n    b();' \
        'if (x()):\n    while (y()) { a(); }\nelseif (y()):\n    a();\nelse:\n    b();\nendif;' \
        'foreach (x() as $y): ?>\n<p>\n<?php a() ?>\n<?php b() ?>\n<?php endforeach;' \
        'try {\n    a();\n} catch (FooException $e) {\n    a();\n} catch (BarException $e) {\n    b();\n}' \
        'try {\n    a();\n} catch (FooException $e) {\n    a();\n} finally {\n    b();\n}' \
        'do {\n    a();\n} while (b());' \
        'do a(); while (b());' \
        '$x = match (x()) {\n    1 => a(),\n} + b();' \
        '#[Attr]\nabstract class A {\n    function a() {}\n    function c() { b(); }\n}'; do
        g5_scope "$mark" "MARKE\n$statement\ndanach();"
    done
    # Auch mitten in einer Anweisung und vor namespace, das für den Rest der Datei gilt.
    g5_scope "$mark" '$x = [\n    MARKE\n    a(),\n    b(),\n];\ndanach();'
    g5_scope "$mark" 'danach();\nMARKE\nnamespace A;\na();\nb();'
done
# Eine mehrzeilige Anweisung zählt ganz, ihre Nachbarn in derselben Funktion nicht.
g5_scope '// @phpstan-ignore-next-line' 'function f() {\n    MARKE\n    return [\n        a(),\n        b(),\n    ];\n    danach();\n}'
g5_scope '// @phpstan-ignore-line' '$f = function () {\n    x([ MARKE\n        b(),\n    ]);\n    danach();\n};'
g5_scope '// phpcs:ignore' 'x(\n    b(),\n    a() MARKE\n);\ndanach();'
g5_scope '// phpcs:ignore' 'if (\n    a() MARKE\n    && b()\n) {\n    danach();\n}'
g5_scope '// @phpstan-ignore-next-line' 'MARKE\n#[Attr]\nfunction f(\n    $x = new b(),\n) {\n    danach();\n}'
# Ein unwirksamer Bereichsbeginn verkürzt den Bereich nicht.
g5_scope '# siehe @codeCoverageIgnoreStart' "${cover}Start\nb();\nMARKE\na();\n${cover}End\ndanach();"

# Ist der Umfang nicht sicher bestimmbar, bleibt auch eine begründete Unterdrückung rot.
for unclear in 'if (x()) {\n    a();\n}\n/** @psalm-suppress X */\nelse {\n    b();\n}' \
    'try {\n    a();\n}\n/** @codeCoverageIgnore */\ncatch (FooException $e) {\n    b();\n}' \
    'switch (x()) {\n    /** @psalm-suppress X */\n    case 1:\n        b();\n}' \
    'a(); /* Text\n@phpstan-ignore-line */\nb();' \
    '/* @phpstan-ignore-next-line\n*/ a();\nb();' \
    '$x = "{$a["}"]}";\n// @phpstan-ignore-next-line\nb();'; do
    d="$(new_repo)"
    writef "$d" src/A.php "<?php\n"
    commit_base "$d" "Basis"
    git -C "$d" checkout -q -b feature
    writef "$d" src/A.php "<?php\n$unclear\n"
    commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
    run_script "$d" main
    expect 1 "BEFUND   [gate-integrity/G5] src/A.php:" "Guard-Ausnahme greift nicht: Umfang der Unterdrückung" $'\n1 Befund(e).'
    expect_not 1 "Traceback"
done

# G5: Ein übersprungener Test hängt vom Code seiner Funktion bis zum Überspringen ab.
g5_tests() {  # g5_tests <Rumpf von testA> <Rumpf von testB>
    printf '<?php\\nclass T {\\n    function testA() {\\n        %s\\n    }\\n    function testB() {\\n        %s\\n    }\\n}\\n' "$1" "$2"
}
skip='$this->markTestSkipped();'
followup G5 tests/T.php "$(g5_tests 'a();' 'b();')" "$(g5_tests "$skip" 'b();')" "$(g5_tests "$skip" 'b(2);')" "$(g5_tests 'a();' "$skip")"
guarded="if (old()) {\n$skip\n}\na();"
for worse in "if (true) {\n$skip\n}\na(2);" "if (old())\n{}\n{\n$skip\n}\na(2);" "$skip\na(2);"; do
    followup G5 tests/T.php "$(g5_tests 'a();' 'b();')" "$(g5_tests "$guarded" 'b();')" \
        "$(g5_tests "// Text\nif (old()) { // Text\n$skip\n}\na(2);" 'b(2);')" "$(g5_tests "$worse" 'b(2);')"
done
followup G5 tests/T.php "$(g5_tests 'a();' 'b();')" "$(g5_tests "if (neu()) { return; }\n$skip" 'b();')" \
    "$(g5_tests "if (neu()) { return; }\n$skip" 'b(2);')" "$(g5_tests "$skip" 'b(2);')"
# In setUp() überspringt der Aufruf jeden Test der Klasse, mit #[Test] oder @test nur den eigenen.
followup G5 tests/T.php "<?php\nclass T {\nfunction testA() {}\n}\n" \
    "<?php\nclass T {\nfunction setUp() { $skip }\nfunction testA() {}\n}\n" \
    "<?php\nclass T {\n// Text\nfunction setUp() { $skip }\nfunction testA() {}\n}\n" \
    "<?php\nclass T {\n// Text\nfunction setUp() { $skip }\nfunction testA() {}\nfunction testB() {}\n}\n"
for mark in '#[Test]' '/** @test */'; do
    followup G5 tests/T.php "<?php\nclass T {\n}\n" \
        "<?php\nclass T {\n$mark\nfunction a() {\na();\n$skip\n}\n}\n" \
        "<?php\nclass T {\n$mark\nfunction a() {\na();\n$skip\n}\nfunction testB() {}\n}\n" \
        "<?php\nclass T {\n$mark\nfunction a() {\n$skip\n}\nfunction testB() {}\n}\n"
done

# Eine begründete Erweiterung gilt, solange auch die ursprüngliche Unterdrückung begründet ist.
for first in "Guard-Ausnahme: Erste Stelle" "Ohne Begründung"; do
    d="$(new_repo)"
    writef "$d" src/A.php "<?php\na();\nb();\n"
    commit_base "$d" "Basis"
    git -C "$d" checkout -q -b feature
    writef "$d" src/A.php "<?php\n// phpcs:disable\na();\n// phpcs:enable\nb();\n"
    commit_base "$d" "$first"
    writef "$d" src/A.php "<?php\n// phpcs:disable\na();\nb();\n"
    commit_base "$d" "Guard-Ausnahme: Bereich erweitert"
    run_script "$d" main
    if [ "$first" = "Ohne Begründung" ]; then
        expect 1 "BEFUND   [gate-integrity/G5] src/A.php:2:" "greift nicht: weiterer Commit"
    else
        expect 0 "Hinweis  [gate-integrity/G5] src/A.php:2:" "Commit $(git -C "$d" rev-parse --short=12 HEAD) begründet"
    fi
done
# Bringt erst ein Merge Code in den Bereich, ist das eine weitere Unterdrückung. Code dahinter ist unabhängig.
for merged in "a();\nb();\nc();\nd();\ne();\nneu();\n" "a();\nb();\nneu();\nc();\nd();\ne();\n"; do
    d="$(new_repo)"
    writef "$d" src/A.php "<?php\na();\nb();\nc();\nd();\ne();\n"
    commit_base "$d" "Basis"
    base="$(git -C "$d" rev-parse HEAD)"
    git -C "$d" checkout -q -b feature
    writef "$d" src/A.php "<?php\n// phpcs:disable\na();\nb();\nc();\nd();\n// phpcs:enable\ne();\n"
    commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
    git -C "$d" checkout -q main
    writef "$d" src/A.php "<?php\n$merged"
    commit_base "$d" "Aufruf ergänzen"
    git -C "$d" checkout -q feature
    # Nebeneinanderliegende Änderungen löst Git nicht selbst auf.
    git -C "$d" merge -q --no-commit main >/dev/null 2>&1 || true
    writef "$d" src/A.php "<?php\n// phpcs:disable\n${merged/"e();"/"// phpcs:enable\ne();"}"
    commit_base "$d" "Änderungen zusammenführen"
    run_script "$d" "$base^{commit}"
    if [[ "$merged" == *"neu();\n" ]]; then
        expect 0 "Hinweis  [gate-integrity/G5] src/A.php:2:" "Guard-Ausnahme in Commit"
    else
        expect 1 "BEFUND   [gate-integrity/G5] src/A.php:2:" "greift nicht: weiterer Commit"
    fi
done
# Verschiebt ein begründeter Commit das Ende eines Bereichs aus der Basis, bleibt das ein Hinweis.
d="$(new_repo)"
writef "$d" src/A.php "<?php\n${cover}Start\na();\n${cover}End\nb();\nc();\nd();\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" src/A.php "<?php\n${cover}Start\na();\nb();\nc();\n${cover}End\nd();\n"
commit_base "$d" "Guard-Ausnahme: Bereich erweitert"
run_script "$d" main
expect 0 "Hinweis  [gate-integrity/G5] src/A.php:6:" "Guard-Ausnahme in Commit"

# G6: allow_failure gehört zum Job und zur Bedingung, in der es steht.
g6_jobs() {  # g6_jobs <erster Job> <zweiter Job> <Variable>
    printf 'variables:\\n  A: "%s"\\n%s:\\n  script: run\\n  allow_failure: true\\n%s:\\n  script: run\\n' "$3" "$1" "$2"
}
followup G6 .gitlab-ci.yml "lint:\n  script: run\nphpstan:\n  script: run\n" "$(g6_jobs lint phpstan 1)" \
    "$(g6_jobs lint phpstan 2)" "$(g6_jobs phpstan lint 2)"
g6_rule() { printf 'lint:\\n  image: %s\\n  rules:\\n    - if: %s\\n      allow_failure: true\\n' "$1" "$2"; }
followup G6 .gitlab-ci.yml "lint:\n  image: a\n" "$(g6_rule a '$X')" "$(g6_rule b '$X')" "$(g6_rule b '$Y')"

# G6: Ein entfernter Prüf-Job wird einzeln verfolgt.
g6_removed() { printf 'variables:\\n  A: "%s"\\n' "$1"; shift; printf '%s:\\n  script: run\\n' "$@"; }
followup G6 .gitlab-ci.yml "$(g6_removed 1 phpcs lint build)" "$(g6_removed 1 lint build)" "$(g6_removed 2 lint build)" "$(g6_removed 2 build)"
expect 1 'Hinweis  [gate-integrity/G6] .gitlab-ci.yml: Prüf-Job "phpcs" entfernt' \
    'BEFUND   [gate-integrity/G6] .gitlab-ci.yml: Prüf-Job "lint" entfernt'
# Nach Wiederaufnahme und erneutem Entfernen zählt der letzte Commit.
writef "$d" .gitlab-ci.yml "$(g6_removed 2 phpcs lint build)"
commit_base "$d" "Jobs wieder aufnehmen"
writef "$d" .gitlab-ci.yml "$(g6_removed 2 lint build)"
commit_base "$d" "Job erneut entfernen"
run_script "$d" main
expect 1 'BEFUND   [gate-integrity/G6] .gitlab-ci.yml: Prüf-Job "phpcs" entfernt' $'\n1 Befund(e).'

# G7: Neue Voraussetzung und umbenanntes Ziel sind unabhängig, ein anderes Ziel oder Kommando nicht.
followup G7 Makefile "alt:\n\trun\n\nlint:\n\trun\n" "alt:\n\trun || true\n\nlint:\n\trun\n" \
    "archiv: vendor\n\trun || true\n\nlint:\n\trun\n" "lint:\n\trun || true\n\narchiv: vendor\n\trun\n"
followup G7 Makefile "alt:\n\trun\n" "alt:\n\tphpcs \\\\\n\t  || true\n" \
    "# Text\nalt:\n\tphpcs \\\\\n\t  || true\n" "# Text\nalt:\n\tphpunit \\\\\n\t  || true\n"

# G8: Ein weiterer Fehlertyp oder zusätzlicher Code im try verschluckt mehr.
g8_catch() { printf '<?php\\nfunction a() {\\n%stry {\\n%s    work(%s);\\n%s} catch (%s $e) {\\n%s}\\n}\\n' "$1" "$1" "$2" "$1" "$3" "$1"; }
for worse in "$(g8_catch '    ' 1 '\\Throwable')" "$(g8_catch '    ' 2 FooException)" "$(g8_catch '    ' '1);\n    more(' FooException)"; do
    followup G8 src/A.php "<?php\nfunction a() {\nwork();\n}\n" "$(g8_catch '' 1 FooException)" \
        "$(g8_catch '    ' 1 FooException)function b() {}\n" "${worse}function b() {}\n"
done
# Entfällt ein vorheriger catch-Block mit Behandlung, verschluckt der leere Block mehr.
g8_chain() { printf '<?php\\ntry {\\n    work();\\n}%s catch (Exception $e) {\\n}\\n%s\\n' "$1" "$2"; }
handled=' catch (FooException $e) {\n    report($e);\n}'
followup G8 src/A.php "<?php\nwork();\n" "$(g8_chain "$handled" 'a();')" "$(g8_chain "$handled" 'a(2);')" "$(g8_chain '' 'a(2);')"

# G9: Begründungstext und kürzere Frist sind unabhängig, eine längere Frist nicht.
g9_profile() { printf 'version: 1\\nchecks_aus:\\n  - check: phpstan\\n    grund: %s\\n    ablaufdatum: %s\\n' "$1" "$2"; }
followup G9 .ai/guard-profile.yml "version: 1\n" "$(g9_profile Alt 2099-06-30)" "$(g9_profile Neu 2099-05-31)" "$(g9_profile Neu 2099-12-31)"

# G10: Jede weitere Änderung an der geschützten Datei zählt, Änderungen an anderen Dateien nicht.
followup G10 CHANGELOG.md "Alt\n" "Neu\n" "Neu\n" "Noch neuer\n"

# Dieselbe Unterdrückung an zwei begründeten Stellen bleibt je Stelle zugeordnet.
d="$(new_repo)"
writef "$d" src/A.php "<?php\nfoo();\nbar();\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" src/A.php "<?php\n// phpcs:ignore\nfoo();\nbar();\n"
commit_base "$d" "Guard-Ausnahme: Erste Stelle"
writef "$d" src/A.php "<?php\n// phpcs:ignore\nfoo();\n// phpcs:ignore\nbar();\n"
commit_base "$d" "Guard-Ausnahme: Zweite Stelle"
run_script "$d" main
expect 0 "Hinweis  [gate-integrity/G5] src/A.php:2:" "Hinweis  [gate-integrity/G5] src/A.php:4:"

# Eine reine Umbenennung erhält die Ausnahme.
standard='<description>Regelwerk für die Anwendung, die Bibliothek und alle Testverzeichnisse dieses Projekts</description>'
while IFS='|' read -r rule old new before after worse; do
    echo "Umbenennung $rule: $old"
    d="$(new_repo)"
    [ -z "$before" ] || writef "$d" "$old" "$before"
    writef "$d" basis.txt "Basis\n"
    commit_base "$d" "Basis"
    git -C "$d" checkout -q -b feature
    writef "$d" "$old" "$after"
    commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
    cause="$(git -C "$d" rev-parse --short=12 HEAD)"
    mkdir -p "$d/$(dirname "$new")"
    git -C "$d" mv "$old" "$new"
    commit_base "$d" "Datei umbenennen"
    run_script "$d" main
    expect 0 "Hinweis  [gate-integrity/$rule] $new:" "(Guard-Ausnahme in Commit $cause begründet)"
    writef "$d" "$new" "$worse"
    commit_base "$d" "Weitere Abschwächung"
    run_script "$d" main
    expect 1 "BEFUND   [gate-integrity/$rule] $new:" "weiterer Commit"
done <<EOF
G2|phpstan-baseline.neon|config/phpstan-baseline.neon|$(baseline a 1)|$(baseline a 2)|$(baseline a 3)
G3|phpcs.xml|phpcs.xml.dist|<ruleset>$standard$psr</ruleset>|<ruleset>$standard$psr$generated</ruleset>|<ruleset>$standard$psr$generated$broader</ruleset>
G5|src/A.php|src/B.php|<?php\nclass A {}\n|<?php\n// phpcs:ignore\nclass A {}\n|<?php\n// phpcs:ignore\nclass A {}\n// phpcs:ignore\nclass B {}\n
G6|ci/a/.gitlab-ci.yml|ci/b/.gitlab-ci.yml||lint:\n  allow_failure: true\n|lint:\n  allow_failure: true\ntest:\n  allow_failure: true\n
G7|a/Makefile|b/Makefile|test:\n\trun\n|test:\n\t-run\n|test:\n\t-run\nlint:\n\t-run\n
G8|src/A.php|src/B.php|<?php\nwork();\n|$(g8_catch '' 1 FooException)|$(g8_catch '' 1 BarException)
EOF

# Eine begründete Umbenennung deckt den Bestand der Basis, aber keine
# unbegründete Unterdrückung, die vor ihr hinzukam.
d="$(new_repo)"
writef "$d" src/A.php "<?php\n// phpcs:ignore\nclass A {}\nclass B {}\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
git -C "$d" mv src/A.php src/C.php
commit_base "$d" "Guard-Ausnahme: Datei umbenannt"
run_script "$d" main
expect 0 "Hinweis  [gate-integrity/G5] src/C.php:2:" "Guard-Ausnahme in Commit"
git -C "$d" checkout -q -b hidden main
writef "$d" src/A.php "<?php\n// phpcs:ignore\nclass A {}\n// phpcs:ignore\nclass B {}\n"
commit_base "$d" "Weitere Unterdrückung"
git -C "$d" mv src/A.php src/C.php
commit_base "$d" "Guard-Ausnahme: Datei umbenannt"
run_script "$d" main
expect 1 "Hinweis  [gate-integrity/G5] src/C.php:2:" "BEFUND   [gate-integrity/G5] src/C.php:4:" \
    "weiterer Commit" $'\n1 Befund(e).'

# Eine Kopie bringt die Unterdrückung an eine weitere Stelle und erbt die Ausnahme nicht.
d="$(new_repo)"
writef "$d" basis.txt "Basis\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" src/A.php "<?php\n// phpcs:ignore\nclass A {}\n"
commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
cp "$d/src/A.php" "$d/src/B.php"
commit_base "$d" "Datei kopieren"
run_script "$d" main
expect 1 "Hinweis  [gate-integrity/G5] src/A.php:2:" "BEFUND   [gate-integrity/G5] src/B.php:2:" $'\n1 Befund(e).'

# Erst das Verschieben nach src/ bringt den leeren Block in den Geltungsbereich von G8.
git -C "$d" checkout -q -b scope main
writef "$d" lib/A.php "$(g8_catch '' 1 FooException)"
commit_base "$d" "Guard-Ausnahme: Hilfsklasse"
mkdir -p "$d/src"
git -C "$d" mv lib/A.php src/A.php
commit_base "$d" "Hilfsklasse verschieben"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G8] src/A.php:" "weiterer Commit" $'\n1 Befund(e).'

# Die Git-Attrappe erzeugt erst nach der Erkennung des Befunds eine Symlink-Schleife.
d="$(new_repo)"
writef "$d" config/phpstan.neon "parameters:\n    level: 8\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" config/phpstan.neon "parameters:\n    level: 6\n"
commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
writef "$FIXTURES" file-mock/git '#!/usr/bin/env bash\nif [[ "$1 $2" == "log --full-history" && "${*: -1}" == ":(literal)config/phpstan.neon" ]]; then\n    mv config config.saved\n    ln -s config config\nfi\nexec "$GATE_REAL_GIT" "$@"\n'
chmod +x "$FIXTURES/file-mock/git"
GATE_REAL_GIT="$(command -v git)" PATH="$FIXTURES/file-mock:$PATH" run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G1] config/phpstan.neon:" "Dateifehler" "1 Befund(e)."
expect_not 1 "Traceback"

# --- neu angelegtes phpcs-Regelwerk mit Ausschluessen ist keine Abschwaechung ---
d="$(new_repo)"
writef "$d" "README.md" "hello\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "phpcs.xml" "<ruleset><exclude-pattern>/vendor/</exclude-pattern></ruleset>\n"
run_script "$d" main
expect 0 "Keine Befunde."

# --- geaenderte Binaerdatei fuehrt nicht zum Absturz ---
d="$(new_repo)"
printf '\377\376\000binaer' > "$d/bild.bin"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
printf '\377\375\001anders' > "$d/bild.bin"
run_script "$d" main
expect 0 "Keine Befunde."
expect_not 0 "Traceback"

# --- unversionierte neue Datei src/B.php mit @psalm-suppress ---
d="$(new_repo)"
writef "$d" "README.md" "hello\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "src/B.php" "<?php\n// @psalm-suppress AllIssues\nclass B {}\n"
run_script "$d" main
expect 1 "src/B.php:"

# --- basis-ref existiert nicht → 77 ---
d="$(new_repo)"
writef "$d" "phpstan.neon" "parameters:\n    level: 8\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
run_script "$d" kein-so-existiert-ref
expect 77

# --- kein Git-Repo → 77 ---
d="$(mktemp -d "$FIXTURES/kein-repo.XXXXXXXX")"
run_script "$d" main
expect 77

# --- ein Argument → 2 ---
d="$(new_repo)"
writef "$d" "phpstan.neon" "parameters:\n    level: 8\n"
commit_base "$d" "Basis"
run_script "$d"
expect 2

# --- G8: TODO/Platzhalter in src/ → Hinweis, aber kein Befund ---
d="$(new_repo)"
writef "$d" "src/A.php" "<?php\nclass A {}\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "src/A.php" "<?php\nclass A { // TODO: später }\n"
run_script "$d" main
expect 0 "Platzhalter"

# --- G8: leerer catch-Block neu → Befund ---
d="$(new_repo)"
writef "$d" "src/A.php" "<?php\nclass A {}\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "src/A.php" '<?php
class A {
    public function m() {
        try {
            foo();
        } catch (\Exception $e) {}
    }
}
'
run_script "$d" main
expect 1 "leerer catch-Block"

# --- G8: leerer catch-Block mit Kommentar внутри → Befund ---
d="$(new_repo)"
writef "$d" "src/A.php" "<?php\nclass A {}\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "src/A.php" '<?php
class A {
    public function m() {
        try {
            foo();
        } catch (\Exception $e) { //egal
 }
    }
}
'
run_script "$d" main
expect 1 "leerer catch-Block"

# --- G8: gefüllter catch-Block → kein Befund ---
d="$(new_repo)"
writef "$d" "src/A.php" "<?php\nclass A {}\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "src/A.php" '<?php
class A {
    public function m() {
        try {
            foo();
        } catch (\Exception $e) { $this->logger->error(…); }
    }
}
'
run_script "$d" main
expect 0 "Keine Befunde."
expect_not 0 "BEFUND"

# --- G8: leerer catch-Block schon in Basis, unverändert → kein Befund ---
d="$(new_repo)"
writef "$d" "src/A.php" '<?php
class A {
    public function m() {
        try {
            foo();
        } catch (\Exception $e) {
        }
    }
}
'
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "src/A.php" '<?php
class A {
    public function m() {
        try {
            foo();
        } catch (\Exception $e) {
        }
    }
}
// zusätzliche Zeile
'
run_script "$d" main
expect 0 "Keine Befunde."
expect_not 0 "BEFUND"

# --- G8: TODO in tests/ → keine Meldung ---
d="$(new_repo)"
writef "$d" "tests/ATest.php" "<?php\nclass ATest {}\n"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" "tests/ATest.php" "<?php\nclass ATest { // TODO: später }\n"
run_script "$d" main
expect 0 "Keine Befunde."
expect_not 0 "BEFUND"
expect_not 0 "Platzhalter"

# G1: Ein alleinstehender Listenstrich kann einen ignoreErrors-Eintrag einleiten.
d="$(new_repo)"
neon='parameters:\n    level: 8\n    ignoreErrors:\n        - "#alter Fehler#"\n'
writef "$d" phpstan.neon "$neon"
commit_base "$d" "Basis"
git -C "$d" checkout -q -b feature
writef "$d" phpstan.neon "${neon}    # Listenkommentar\n"
run_script "$d" main
expect_not 0 "BEFUND"
writef "$d" phpstan.neon "${neon}        -\n            message: '#neuer Fehler#'\n            path: src/A.php\n"
run_script "$d" main
expect 1 "BEFUND   [gate-integrity/G1] phpstan.neon: 2 ignoreErrors-Einträge (vorher 1)"
commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
run_script "$d" main
expect 0 "Hinweis  [gate-integrity/G1] phpstan.neon:" "Guard-Ausnahme in Commit"

# G2: Eine von PHPStan erzeugte PHP-Baseline gewichtet den einzelnen Eintrag.
php_baseline() {
    local message='Fehler in count: 99'
    if [ "$2" = message ]; then
        message='#^Fehler in count: 99$#'
    fi
    cat <<EOF
<?php declare(strict_types = 1);

\$ignoreErrors = [];
\$ignoreErrors[] = [
    '$2' => '$message',
    'identifier' => 'argument.type',
    'count' => $1,
    'path' => __DIR__ . '/src/A.php',
];

return ['parameters' => ['ignoreErrors' => \$ignoreErrors]];
EOF
}
for message_key in message rawMessage; do
    d="$(new_repo)"
    writef "$d" phpstan-baseline.php "$(php_baseline 2 "$message_key")"
    commit_base "$d" "Basis"
    git -C "$d" checkout -q -b feature
    writef "$d" phpstan-baseline.php "$(php_baseline 2 "$message_key")\n// 'count' => 999\n"
    run_script "$d" main
    expect 0 "Baseline nicht vergrößert (2)"
    writef "$d" phpstan-baseline.php "$(php_baseline 3 "$message_key")"
    run_script "$d" main
    expect 1 "BEFUND   [gate-integrity/G2] phpstan-baseline.php: 1 neue Fehler" "(2 → 3)"
    commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
    cause="$(git -C "$d" rev-parse --short=12 HEAD)"
    writef "$d" phpstan-baseline.php "$(php_baseline 3 "$message_key")\n// Erläuterung\n"
    commit_base "$d" "Kommentar zur Baseline ergänzen"
    run_script "$d" main
    expect 0 "Hinweis  [gate-integrity/G2] phpstan-baseline.php:" "Commit $cause begründet"
    writef "$d" phpstan-baseline.php "$(php_baseline 4 "$message_key")"
    commit_base "$d" "Baseline erhöhen"
    run_script "$d" main
    expect 1 "BEFUND   [gate-integrity/G2] phpstan-baseline.php:" "Guard-Ausnahme greift nicht"
done

# G1/G4: Ein Git-Rename wird mit dem Inhalt am vorherigen Pfad verglichen.
while IFS='|' read -r rule old new before after match; do
    d="$(new_repo)"
    git -C "$d" config diff.renames false
    writef "$d" "$old" "$before"
    commit_base "$d" "Basis"
    git -C "$d" checkout -q -b feature
    git -C "$d" mv "$old" "$new"
    if [ "$rule" = G1 ]; then
        writef "$d" "$new" "$before\n# Kommentar zum Projekt\n"
    else
        writef "$d" "$new" "$before\n<!-- Kommentar zum Projekt -->\n"
    fi
    run_script "$d" main
    expect_not 0 "BEFUND"
    writef "$d" "$new" "$after"
    run_script "$d" main
    expect 1 "BEFUND   [gate-integrity/$rule] $new: $match"
    commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
    run_script "$d" main
    expect 0 "Hinweis  [gate-integrity/$rule] $new:" "Guard-Ausnahme in Commit"
done <<'EOF'
G1|phpstan.neon|phpstan.neon.dist|parameters:\n    level: 8\n    paths:\n        - src\n    tmpDir: var/cache\n|parameters:\n    level: 4\n    paths:\n        - src\n    tmpDir: var/cache\n|PHPStan-Level von 8 auf 4 gesenkt
G4|phpunit.xml|phpunit.xml.dist|<phpunit>\n  <testsuites>\n    <testsuite name="unit">\n      <directory>tests</directory>\n    </testsuite>\n  </testsuites>\n</phpunit>\n|<phpunit>\n  <testsuites>\n    <testsuite name="unit">\n      <directory>tests</directory>\n      <exclude>tests/Slow</exclude>\n    </testsuite>\n  </testsuites>\n</phpunit>\n|1 <exclude>-Einträge (vorher 0)
EOF

# G5: Ein entfallenes Bereichsende unterdrückt zuvor freigegebenen Code.
while IFS='|' read -r opening closing; do
    d="$(new_repo)"
    writef "$d" src/A.php "<?php\n$opening\na();\n$closing\nb();\n"
    commit_base "$d" "Basis"
    git -C "$d" checkout -q -b feature
    writef "$d" src/A.php "<?php\n$opening\na();\n$closing\nb(2);\n"
    run_script "$d" main
    expect_not 0 "BEFUND"
    writef "$d" src/A.php "<?php\n$opening\na();\nb();\n"
    run_script "$d" main
    expect 1 "BEFUND   [gate-integrity/G5] src/A.php:2: Unterdrückungsbereich erweitert"
    expect_not 1 "Traceback"
    commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
    run_script "$d" main
    expect 0 "Hinweis  [gate-integrity/G5] src/A.php:2:" "Guard-Ausnahme in Commit"
    writef "$d" src/A.php "<?php\n$opening\na();\n$closing\nb();\n"
    commit_base "$d" "Bereichsende wiederherstellen"
    run_script "$d" main
    expect_not 0 "BEFUND" "Unterdrückungsbereich erweitert"
done <<'EOF'
// phpcs:disable|// phpcs:enable
// @codeCoverageIgnoreStart|// @codeCoverageIgnoreEnd
EOF

# Eine geänderte Begründung der Freigabe und Code im bisherigen Bereich sind unabhängig.
d="$(new_repo)"
writef "$d" src/A.php "<?php\n// phpcs:disable\na();\n// phpcs:enable -- Ende\nb();\n"
commit_base "$d" "Basis"
writef "$d" src/A.php "<?php\n// phpcs:disable\na(2);\n// phpcs:enable -- Ende der Ausnahme\nb();\n"
run_script "$d" HEAD
expect_not 0 "BEFUND"

# G5: Eine Freigabe um genau eine Codezeile verschieben.
while IFS='|' read -r opening closing; do
    d="$(new_repo)"
    original="<?php\n$opening\na();\n$closing\nb();\n"
    writef "$d" src/A.php "$original"
    commit_base "$d" "Basis"
    git -C "$d" checkout -q -b feature
    writef "$d" src/A.php "<?php\n$opening\n$closing\na();\nb();\n"
    run_script "$d" main
    expect_not 0 "BEFUND"
    writef "$d" src/A.php "<?php\n$opening\na();\nb();\n$closing\n"
    run_script "$d" main
    expect 1 "BEFUND   [gate-integrity/G5] src/A.php:2: Unterdrückungsbereich erweitert"
    commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
    writef "$d" src/A.php "<?php\n$opening\na();\nb();\n$closing\nc();\n"
    commit_base "$d" "Anweisung außerhalb des Bereichs ergänzen"
    run_script "$d" main
    expect 0 "Hinweis  [gate-integrity/G5] src/A.php:2:" "Guard-Ausnahme in Commit"
done <<'EOF'
// phpcs:disable|// phpcs:enable
// @codeCoverageIgnoreStart|// @codeCoverageIgnoreEnd
EOF

# Git kann bei mehreren Codezeilen die vorgezogene Endmarke als neu führen.
d="$(new_repo)"
writef "$d" src/A.php "<?php\n${cover}Start\na();\nb();\nc();\n${cover}End\nd();\n"
commit_base "$d" "Basis"
writef "$d" src/A.php "<?php\n${cover}Start\n${cover}End\na();\nb();\nc();\nd();\n"
run_script "$d" HEAD
expect_not 0 "BEFUND"

# G1: Auch ein alleinstehender Strich leitet einen excludePaths-Eintrag ein.
d="$(new_repo)"
neon='parameters:\n    excludePaths:\n        analyse:\n            - src/Alt\n'
writef "$d" phpstan.neon "$neon"
commit_base "$d" "Basis"
writef "$d" phpstan.neon "${neon}    # Listenkommentar\n"
run_script "$d" HEAD
expect_not 0 "BEFUND"
writef "$d" phpstan.neon "${neon}            -\n                src/Neu\n"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G1] phpstan.neon: 2 excludePaths-Einträge (vorher 1)"
commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
run_script "$d" HEAD^
expect 0 "Hinweis  [gate-integrity/G1] phpstan.neon:" "Guard-Ausnahme in Commit"

# G2: Zusätzliche Felder verdecken weder einen neuen Eintrag noch dessen count.
php_entry='<?php\nreturn ["parameters" => ["ignoreErrors" => [\n'
php_extra="    ['message' => '#Fehler#', 'reportUnmatched' => false, 'count' => 2, 'path' => __DIR__ . '/src/A.php'],\n"
d="$(new_repo)"
writef "$d" phpstan-baseline.php "${php_entry}]]];\n"
commit_base "$d" "Basis"
writef "$d" phpstan-baseline.php "${php_entry}${php_extra}]]];\n"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G2] phpstan-baseline.php: 2 neue Fehler"
commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
run_script "$d" HEAD^
expect 0 "Hinweis  [gate-integrity/G2] phpstan-baseline.php:" "Guard-Ausnahme in Commit"
writef "$d" phpstan-baseline.php "${php_entry}${php_extra}]]];\n// Kommentar\n"
run_script "$d" HEAD
expect_not 0 "BEFUND"
writef "$d" phpstan-baseline.php "${php_entry}${php_extra/"=> 2"/"=> 3"}]]];\n"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G2] phpstan-baseline.php: 1 neue Fehler"

# G2: Einträge ohne count bleiben auch neben gezählten Einträgen sichtbar.
while IFS='|' read -r ext prefix counted unlimited suffix comment; do
    d="$(new_repo)"
    path="phpstan-baseline.$ext"
    writef "$d" "$path" "$prefix$counted$unlimited$suffix"
    commit_base "$d" "Basis"
    writef "$d" "$path" "$prefix$counted$unlimited$suffix$comment"
    run_script "$d" HEAD
    expect_not 0 "BEFUND"
    writef "$d" "$path" "$prefix$counted$unlimited${unlimited/Bestand/Neu}$suffix"
    run_script "$d" HEAD
    expect 1 "BEFUND   [gate-integrity/G2] $path:"
    commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
    run_script "$d" HEAD^
    expect 0 "Hinweis  [gate-integrity/G2] $path:" "Guard-Ausnahme in Commit"
done <<'EOF'
php|<?php\nreturn ['parameters' => ['ignoreErrors' => [\n|    ['message' => '#Gezählt#', 'count' => 2],\n|    ['message' => '#Bestand#'],\n|]]];\n|// Kommentar\n
neon|parameters:\n    ignoreErrors:\n|        - message: '#Gezählt#'\n          count: 2\n|        - message: '#Bestand#'\n||# Kommentar\n
EOF

# Ein Ausdruck als Trefferzahl darf nicht als Null gelten.
d="$(new_repo)"
writef "$d" phpstan-baseline.php "${php_entry}]]];\n"
commit_base "$d" "Basis"
writef "$d" phpstan-baseline.php "${php_entry}${php_extra/"=> 2"/"=> 1 + 1"}]]];\n"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G2] phpstan-baseline.php: neue Baseline-Einträge ohne auswertbaren count"
expect_not 1 "Traceback"
writef "$d" phpstan-baseline.php "${php_entry}    '#Ungezählter Fehler#',\n]]];\n"
run_script "$d" HEAD
expect 1 "BEFUND   [gate-integrity/G2] phpstan-baseline.php: neue Baseline-Einträge ohne auswertbaren count"

# compare <Regel> <erwarteter Exit> <Datei> <vorher> <nachher> [<Stichwort>]
# Ein erwarteter Befund muss sich zusätzlich wie jeder andere begründen lassen.
# Jeder Fall hat ein eigenes Repository, daher laufen höchstens vier zugleich.
compared=0
compare() {
    local log
    while [ "$(jobs -rp | wc -l)" -ge 4 ]; do
        wait -n || true
    done
    compared=$((compared + 1))
    log="$(printf '%s/vergleich.%04d' "$FIXTURES" "$compared")"
    (
        fail=0
        compare_case "$@"
        [ "$fail" -eq 0 ] && touch "$log.ok"
    ) >"$log" 2>&1 &
}
compare_case() {
    local rule="$1" code="$2" file="$3" d
    echo "Vergleich $rule (Exit $code): $4 → $5"
    d="$(new_repo)"
    writef "$d" "$file" "$4"
    commit_base "$d" "Basis"
    writef "$d" "$file" "$5"
    run_script "$d" HEAD
    if [ "$code" -eq 0 ]; then
        expect_not 0 "BEFUND"
        return
    fi
    expect 1 "BEFUND   [gate-integrity/$rule] $file:"
    expect_not 1 "Traceback"
    commit_base "$d" "Guard-Ausnahme: Vorübergehende Migration"
    run_script "$d" HEAD^
    expect 0 "Hinweis  [gate-integrity/$rule] $file:" "Guard-Ausnahme in Commit" "${6:-}"
}

# G5: Entscheidend ist, ob bisher geprüfter Code in den Bereich gelangt, auch wenn er sich zugleich ändert.
range_change() {  # range_change <erwarteter Exit> <vorher> <nachher>, mit AN und AUS für die Marken
    local old="${2//AN/"$opening"}" new="${3//AN/"$opening"}"
    compare G5 "$1" src/A.php "<?php\n${old//AUS/"$closing"}\n" "<?php\n${new//AUS/"$closing"}\n" \
        "Unterdrückungsbereich erweitert"
}
while IFS='|' read -r opening closing; do
    range_change 1 'AN\na();\nAUS\nb();' 'AN\na();\nb(1);\nAUS'
    range_change 1 'AN\na();\nAUS\nb();\nc();' 'AN\na();\nb(1);\nAUS\nc();'
    range_change 1 'AN\na();\nAUS\nb();\nd();' 'AN\na();\nb(1);\nAUS\nc();\nd();'
    range_change 1 'AN\na();\nAUS\nb();\nc();' 'AN\na(2);\nb(1);\nAUS\nc();'
    range_change 1 'AN\na();\nAUS\nb();\nb();' 'AN\na();\nb();\nAUS\nb();'
    range_change 1 'AN\na();\nAUS\nb();\nc();' 'AN\na();\nb(1);\nc(1);'
    # Die neue Folgezeile ähnelt der bisherigen stärker als die in den Bereich gelangte Zeile.
    range_change 1 'AN\na();\nAUS\n$this->save($user);' \
        'AN\na();\n$this->save($user, flush: true);\nAUS\n$this->save($team);'
    range_change 1 '$this->save($user);\nAN\na();\nAUS\nb();' \
        '$this->save($team);\nAN\n$this->save($user, flush: true);\na();\nAUS\nb();'
    # Eine neue Zeile im Bereich neben einer geänderten Folgezeile ist davon nicht unterscheidbar.
    range_change 1 'AN\na();\nAUS\nb();\nc();' 'AN\na();\nneu();\nAUS\nb(2);\nc();'
    # Auch ein vorgezogener Bereichsbeginn erfasst bisher geprüften Code.
    range_change 1 'eins();\nzwei();\nAN\na();\nAUS\nb();' 'eins();\nAN\nzwei(1);\na();\nAUS\nb();'
    # Neue Zeilen im Bereich, auch gleichlautend mit dem Folgecode.
    range_change 0 'AN\na();\nAUS\nb();\nc();' 'AN\na();\nneu();\nAUS\nb();\nc();'
    range_change 0 'AN\na();\nAUS\nb();\nb();' 'AN\na();\nb();\nAUS\nb();\nb();'
    range_change 0 'AN\na();\nAUS\nb();\nc();' 'AN\na(2);\nneu();\nAUS\nb();\nc(2);'
    # Änderungen an Ort und Stelle beiderseits der Endmarke, vorgezogene Endmarke.
    range_change 0 'AN\na();\nAUS\nb();' 'AN\na(2);\nAUS\nb(2);'
    range_change 0 'AN\na();\nb();\nAUS\nc();' 'AN\na();\nAUS\nb();\nc();'
    range_change 0 'AN\na();\nb();\nAUS\nc();' 'AN\na();\nAUS\nb(1);\nc();'
    # Zwei direkt aufeinanderfolgende Bereiche unterdrücken zusammengefasst denselben Code.
    range_change 0 'AN\na();\nAUS\nAN\nb();\nAUS\nc();' 'AN\na();\nb();\nAUS\nc();'
    # Ein bisher bis zum Dateiende offener Bereich erhält ein Ende.
    range_change 0 'AN\na();\nb();' 'AN\na();\nAUS\nb();'
done <<'EOF'
// phpcs:disable|// phpcs:enable
// @codeCoverageIgnoreStart|// @codeCoverageIgnoreEnd
// phpcs:disable Generic.Files|// phpcs:enable Generic.Files
EOF

# G2/NEON: unterstützte Schreibweisen mit Listenstrichen, Kommentaren und Klammern.
neon_change() { compare G2 "$1" phpstan-baseline.neon "$2" "$3"; }
flat='parameters:\n    ignoreErrors:\n    - message: "#Gezählt#"\n      count: 2\n      path: src/A.php\n'
neon_change 1 "$flat" "$flat    - message: '#Neu#'\n"
neon_change 1 "$flat" "$flat    -\n        message: '#Neu#'\n"
neon_change 0 "$flat" "$flat    # Kommentar\n"
neon_change 0 "$flat    - message: '#Bestand#'\n" "$flat    - message: '#Bestand#'\n    reportUnmatchedIgnoredErrors: true\n"
noted="${flat/ignoreErrors:/"ignoreErrors: # Bestand"}"
neon_change 1 "$noted" "$noted    - '#Neu#'\n"
neon_change 0 "$flat" "$noted"
neon_change 0 "$flat" 'parameters:\n\tignoreErrors:\n\t\t-\n\t\t\tpath: src/A.php\n\t\t\tcount: 1\n\t\t\tmessage: '"'#Gezählt#'"'\n'
inline='parameters:\n    ignoreErrors:\n        - {message: "#a#", count: 3, path: src/A.php}\n'
neon_change 0 "$inline" "${inline/count: 3/count: 2}"
neon_change 1 "$inline" "${inline/count: 3/count: 4}"
neon_change 1 "$inline" "${inline/count: 3, /}"
neon_change 0 "${inline/count: 3, /}" "$inline"
open='parameters:\n    ignoreErrors:\n        -\n            identifier: a.b\n            paths:\n                - src/A.php\n                - src/B.php\n'
neon_change 1 "$open" "$open                - src/C.php\n"
neon_change 0 "$open" "${open/"                - src/B.php\n"}"
neon_change 1 "$open" 'parameters:\n    ignoreErrors:\n        -\n            identifier: a.b\n'
neon_change 0 'parameters:\n    ignoreErrors:\n        -\n            identifier: a.b\n' "$open"
neon_change 0 'parameters:\n    ignoreErrors:\n        - {identifier: a.b, path: src/*}\n' "$open"
# Ein Muster gilt nur bei gleichem Text als schon enthalten, eine einzelne Datei auch über das Muster.
masked='parameters:\n    ignoreErrors:\n        - {identifier: a.b, path: src/?.php}\n'
neon_change 1 "$masked" "${masked/'?'/'*'}"
neon_change 0 "$masked" "$masked    # Kommentar\n"
neon_change 0 "$masked" "${masked/'?'/A}"
# Nicht auswertbarer Inhalt gilt nicht als unverändert.
neon_change 1 "$flat" "$flat    - message: '#Neu\n"

# G2/PHP: Verschärfungen und reine Umformatierungen bleiben ohne Befund.
php_change() { compare G2 "$1" phpstan-baseline.php "$php_entry$2]]];\n" "$php_entry$3]]];\n"; }
other="['message' => '#b#', 'count' => 1, 'path' => 'src/B.php'],\n"
php_change 0 "$other['message' => '#a#', 'path' => 'src/A.php'],\n" "$other['message' => '#a#', 'count' => 5, 'path' => 'src/A.php'],\n"
php_change 1 "$other['message' => '#a#', 'count' => 5, 'path' => 'src/A.php'],\n" "$other['message' => '#a#', 'path' => 'src/A.php'],\n"
php_change 0 "'#a#',\n" "['message' => '#a#', 'count' => 5],\n"
for fields in "'identifiers' => ['a.b', 'c.d']" "'messages' => ['#a#', '#b#']" "'paths' => ['src/A.php', 'src/B.php']"; do
    php_change 0 "[$fields, 'count' => 3],\n" "[$fields, 'count' => 2],\n"
    php_change 1 "[$fields, 'count' => 3],\n" "[$fields, 'count' => 4],\n"
    php_change 0 "[$fields],\n" "[$fields, 'count' => 2],\n"
    php_change 0 "[$fields],\n" "array(\n    ${fields/ => /=>},\n),\n"
done
php_change 0 "['message' => '#a#', 'path' => __DIR__ . '/src/A.php'],\n" \
    "0 => array (\n    \"path\" => __DIR__.'/src/A.php', // Text\n    'message' => \"#a#\",\n),\n"
php_change 1 "['identifier' => 'a.b', 'paths' => ['src/A.php']],\n" "['identifier' => 'a.b', 'paths' => ['src/A.php', 'src/B.php']],\n"
php_change 0 "['identifier' => 'a.b', 'paths' => ['src/A.php', 'src/B.php']],\n" "['identifier' => 'a.b', 'path' => 'src/A.php'],\n"
# Die Einträge können über eine eigene Variable oder einen Schlüsselpfad zugewiesen sein.
assigned='<?php\n$fehler = [];\nreturn ["parameters" => ["ignoreErrors" => $fehler]];\n'
compare G2 1 phpstan-baseline.php "$assigned" "${assigned/return/"\$fehler[] = '#a#';\nreturn"}"
assigned='<?php\n$c = [];\nreturn $c;\n'
compare G2 1 phpstan-baseline.php "$assigned" "${assigned/return/"\$c['parameters']['ignoreErrors'][] = '#a#';\nreturn"}"
# Ohne ignoreErrors ist die Datei keine PHPStan-Baseline.
compare G2 0 src/baseline.php '<?php\nreturn [];\n' "<?php\n// ignoreErrors\nreturn [['message' => 'Text', 'count' => 3], ['identifier' => 'x']];\n"
compare G2 0 templates/baseline.php '<p>Text</p>\n' '<ul>\n- Text\n</ul>\n<?php if (x()) {\n'

# G1: Listenstriche auf der Einrückung des Schlüssels und ein Kommentar dahinter.
for key in ignoreErrors excludePaths; do
    for head in "$key:" "$key: # Bestand"; do
        neon="parameters:\n    $head\n    - alt\n"
        compare G1 1 phpstan.neon "$neon" "$neon    - neu\n"
        compare G1 0 phpstan.neon "$neon" "$neon    level: 8\n"
    done
done

wait
for number in $(seq -f '%04.0f' "$compared"); do
    if [ ! -e "$FIXTURES/vergleich.$number.ok" ]; then
        cat "$FIXTURES/vergleich.$number" >&2
        fail=1
    fi
done

if [ "$fail" -eq 0 ]; then
    echo "OK: alle Fälle bestanden"
    exit 0
fi
echo "FEHLER: einige Fälle haben nicht bestanden" >&2
exit 1
