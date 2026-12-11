#!/usr/bin/env bash
#
# Selbsttest für check-web-exposure.
#
# startet für jeden Fall einen lokalen Testserver (server.py <port> <fall>),
# fährt das Script gegen die lokale URL und prüft Exit-Code und Ausgabe.
# Zusätzlich werden die reinen Funktionen cookie_problems() und
# check_redirect() direkt aufgerufen. Am Ende:
#   OK: alle Fälle bestanden   (Exit 0)
# sonst eine Meldung und Exit 1.

set -euo pipefail
python3 "$(dirname "${BASH_SOURCE[0]}")/../profile-exceptions.py" web-exposure

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "$HERE/../.." && pwd)"
SCRIPT="$BASE_DIR/claude/skills/code-quality/bin/check-web-exposure"

if [ ! -x "$SCRIPT" ]; then
    echo "FEHLER: Script nicht gefunden oder nicht ausführbar: $SCRIPT" >&2
    exit 1
fi

source "$HERE/../http-fixture.sh"
WORK="$(mktemp -d)"
fixture_server_setup "$WORK"
fail=0

start_server() {
    port="$(free_port)"
    fixture_server_start python3 "$HERE/server.py" "$port" "$1" >/dev/null 2>&1
    wait_port "$port"
}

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
    case "$exp_rc" in
        ''|*[!0-9]*) echo "FEHLER: expect ohne Exit-Code aufgerufen: $exp_rc" >&2; fail=1; return ;;
    esac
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
    local kw
    for kw in "$@"; do
        if printf '%s' "$OUT" | grep -qF -- "$kw"; then
            echo "FEHLER: Stichwort „$kw” war unerwartet in der Ausgabe" >&2
            fail=1
        fi
    done
}

# --- sauber: alles korrekt, keine Befunde ----------------------------------
start_server "sauber"
run_script "http://127.0.0.1:$port"
expect 0 "Keine Befunde." "keine geheimen Dateien" "liefert 404"

# --- leck: Geheimdateien + 500 + Stacktrace --------------------------------
start_server "leck"
run_script "http://127.0.0.1:$port"
expect 1 "/.env wird ausgeliefert" "/.git/HEAD wird ausgeliefert" "HTTP 500 statt 404" "Stacktrace"

# --- spa: identische Seiten für jeden Pfad ---------------------------------
start_server "spa"
run_script "http://127.0.0.1:$port"
expect 0 "SPA-Fallback"
expect_not "wird ausgeliefert"

# --- debug: X-Debug-Token, kein Stacktrace-Befund --------------------------
start_server "debug"
run_script "http://127.0.0.1:$port"
expect 1 "Debug-Modus"
expect 1 "nur im Dev-Modus, prod zeigt die normale Fehlerseite"
expect_not "BEFUND   Fehlerseite zeigt einen Stacktrace"

# --- cookies: fehlende Flags -----------------------------------------------
start_server "cookies"
run_script "http://127.0.0.1:$port"
expect 1 "ohne HttpOnly" "ohne SameSite"
expect_not "main_deauth_profile_token" "main_auth_profile_token"

# --- cors: offene Credentials ----------------------------------------------
start_server "cors"
run_script "http://127.0.0.1:$port"
expect 1 "jede Herkunft"

# --- ohne Server: nicht messbar --------------------------------------------
dead_port="$(free_port)"
run_script "http://127.0.0.1:$dead_port"
expect 77

# --- Nutzungsfehler: kein Argument -----------------------------------------
run_script
expect 2

# --- reine Funktionen: Cookie-Auswertung und Umleitung ---------------------
if ! python3 - "$SCRIPT" <<'PY'
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("cwe", sys.argv[1]).load_module()
p = m.cookie_problems("PHPSESSID=a; Path=/; HttpOnly; SameSite=Lax", True)
assert any("Secure" in s for s in p), p
k, _ = m.check_redirect(301, "https://x/")
assert k == "ok", k
k, _ = m.check_redirect(302, "https://x/")
assert k == "hint", k
k, _ = m.check_redirect(200, "")
assert k == "finding", k
print("OK: pure-Funktionen")
PY
then
    echo "FEHLER: pure Funktionen haben nicht bestanden" >&2
    fail=1
fi

if [ "$fail" -eq 0 ]; then
    echo "OK: alle Fälle bestanden"
    exit 0
fi
echo "FEHLER: einige Fälle haben nicht bestanden" >&2
exit 1
