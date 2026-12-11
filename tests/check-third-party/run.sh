#!/usr/bin/env bash
#
# Selbsttest für check-third-party.
#
# Startet für jeden Fixture-Ordner einen lokalen Server, fährt das Script gegen
# die lokale URL und prüft Exit-Code und Ausgabe. Am Ende:
#   OK: alle Fälle bestanden   (Exit 0)
# sonst eine Meldung und Exit 1.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "$HERE/../.." && pwd)"
SCRIPT="$BASE_DIR/claude/skills/code-quality/bin/check-third-party"
FIX="$HERE/fixtures"

if [ ! -x "$SCRIPT" ]; then
    echo "FEHLER: Script nicht gefunden oder nicht ausführbar: $SCRIPT" >&2
    exit 1
fi

source "$HERE/../http-fixture.sh"
fixture_server_setup
fail=0

RC=0
OUT=""

run_script() {
    if OUT="$("$SCRIPT" "$@" 2>&1)"; then
        RC=0
    else
        RC=$?
    fi
}

expect() {
    local exp_rc="$1"; shift
    local ok=1 kw
    if [ "$RC" -ne "$exp_rc" ]; then
        echo "FEHLER: erwarteter Exit $exp_rc, aber $RC" >&2
        printf '%s\n' "$OUT" >&2
        ok=0
    fi
    for kw in "$@"; do
        if ! printf '%s' "$OUT" | grep -qF -- "$kw"; then
            echo "FEHLER: Stichwort „$kw” nicht in der Ausgabe" >&2
            ok=0
        fi
    done
    [ "$ok" -eq 1 ] || fail=1
}

expect_not() {
    local exp_rc="$1"; shift
    local ok=1 kw
    if [ "$RC" -ne "$exp_rc" ]; then
        echo "FEHLER: erwarteter Exit $exp_rc, aber $RC" >&2
        printf '%s\n' "$OUT" >&2
        ok=0
    fi
    for kw in "$@"; do
        if printf '%s' "$OUT" | grep -qF -- "$kw"; then
            echo "FEHLER: Stichwort „$kw” nicht erwartet" >&2
            ok=0
        fi
    done
    [ "$ok" -eq 1 ] || fail=1
}

# --- guter Fall: selbst gehosteter Schrift, kein Tracker -----------------------------
start_http_fixture "$FIX/gut"
run_script "http://127.0.0.1:$port"
expect 0 "keine fremden Quellen beim ersten Aufruf"

# --- Google Fonts direkt über <link> ------------------------------------------------
start_http_fixture "$FIX/fonts"
run_script "http://127.0.0.1:$port"
expect 1 "Google Fonts"

# --- Google Fonts über verlinktes Stylesheet (@import) ------------------------------
start_http_fixture "$FIX/fonts-css"
run_script "http://127.0.0.1:$port"
expect 1 "über /app.css"

# --- Tracker ohne Consent: Analytics, Maps, YouTube ---------------------------------
start_http_fixture "$FIX/tracker"
run_script "http://127.0.0.1:$port"
expect 1 \
    "Google Analytics/Tag Manager" \
    "Google Maps" \
    "YouTube"

# --- Consent-Tool mildert NICHT ab: Script + YouTube werden gemeldet -----------------
start_http_fixture "$FIX/consent"
run_script "http://127.0.0.1:$port"
expect 1 \
    "app.usercentrics.eu" \
    "YouTube"

# --- CDN-Bibliothek ohne bekannten Anbieter: Befund, lokal ausliefern ----------------
start_http_fixture "$FIX/cdn"
run_script "http://127.0.0.1:$port"
expect 1 "code.jquery.com"

# --- iframe ohne youtube-nocookie: lädt beim ersten Aufruf, Zwei-Klick --------------
start_http_fixture "$FIX/nocookie"
run_script "http://127.0.0.1:$port"
expect 1 "youtube-nocookie"

# --- srcset: fremde Bild-URL wird gemeldet ------------------------------------------
start_http_fixture "$FIX/srcset"
run_script "http://127.0.0.1:$port"
expect 1 "bilder.fremd.example"

# --- blockiert (data-src / type=text/plain): nichts wird geladen ---------------------
start_http_fixture "$FIX/blockiert"
run_script "http://127.0.0.1:$port"
expect 0

# --- JSON-LD mit Links auf fremde Profile: Strukturdaten laden nichts --------------
start_http_fixture "$FIX/jsonld"
run_script "http://127.0.0.1:$port"
expect 0 "keine fremden Quellen"
expect_not 0 "youtube.com" "instagram.com"

# --- mehrere Seiten über sitemap: Formatierungsregel für >3 Seiten ------------------
start_http_fixture "$FIX/mehrerer-seiten"
run_script "http://127.0.0.1:$port"
expect 1 "und 3 weiteren Seiten"

# --- Freigabe aus dem Projektprofil: statt Befund eine `ok … freigegeben …` ----------
start_http_fixture "$FIX/allowlist"
run_script "http://127.0.0.1:$port" "$FIX/allowlist"
expect 0 "freigegeben"

# --- Freigabe ohne Grund: Hinweis, der Eintrag wird nicht berücksichtigt -------------
start_http_fixture "$FIX/no-grund"
run_script "http://127.0.0.1:$port" "$FIX/no-grund"
expect 1 "ohne Grund"

# --- nicht erreichbar: Port ohne Server ----------------------------------------------
dead_port="$(free_port)"
run_script "http://127.0.0.1:$dead_port"
expect 77

# --- Nutzungsfehler: kein Argument --------------------------------------------------
run_script
expect 2

if [ "$fail" -eq 0 ]; then
    echo "OK: alle Fälle bestanden"
    exit 0
fi
echo "FEHLER: einige Fälle haben nicht bestanden" >&2
exit 1
