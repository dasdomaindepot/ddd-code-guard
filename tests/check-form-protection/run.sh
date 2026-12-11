#!/usr/bin/env bash
#
# Selbsttest für check-form-protection.
#
# Startet für jeden Fixture-Ordner einen lokalen Server, fährt das Script gegen
# die lokale URL und prüft Exit-Code und Ausgabe. Am Ende:
#   OK: alle Fälle bestanden   (Exit 0)
# sonst eine Meldung und Exit 1.

set -euo pipefail
python3 "$(dirname "${BASH_SOURCE[0]}")/../profile-exceptions.py" form-protection

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "$HERE/../.." && pwd)"
SCRIPT="$BASE_DIR/claude/skills/code-quality/bin/check-form-protection"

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
    local kw="$1"
    if printf '%s' "$OUT" | grep -qF -- "$kw"; then
        echo "FEHLER: Stichwort „$kw” war unerwartet in der Ausgabe" >&2
        fail=1
    fi
}

# --- Regression: Registrierung mit nur E-Mail + einem Passwort, Honeypot mit
# -500px, verstecktes Feld mit "mail" im Login-Formular
start_http_fixture "$HERE/fixtures/regression"
run_script "http://127.0.0.1:$port"
expect 1 "/registrieren" "(Registrierung) ohne Honeypot" "/kontakt" "nur mit Honeypot"
expect_not "Formular /login"

# --- ungeschützt: Kontaktformular ohne Schutz ---------------------------
start_http_fixture "$HERE/fixtures/ungeschuetzt"
run_script "http://127.0.0.1:$port"
expect 1 "ohne Honeypot oder Captcha" "/kontakt"

# --- nur Honeypot: Hinweis plus Block zusätzlichem Schutz --------------
start_http_fixture "$HERE/fixtures/nur-honeypot"
run_script "http://127.0.0.1:$port"
expect 0 "nur mit Honeypot" "ALTCHA"

# --- Honeypot plus Zeitsperre: geschützt, kein „nur mit Honeypot" ------
start_http_fixture "$HERE/fixtures/honeypot-zeit"
run_script "http://127.0.0.1:$port"
expect 0 "geschützt"
expect_not "nur mit Honeypot"

# --- Captcha (ALTCHA) auf Registrierungsformular -----------------------
start_http_fixture "$HERE/fixtures/altcha"
run_script "http://127.0.0.1:$port"
expect 0 "geschützt"

# --- offene Registrierung: Befund --------------------------------------
start_http_fixture "$HERE/fixtures/registrierung-offen"
run_script "http://127.0.0.1:$port"
expect 1 "(Registrierung)"

# --- nur Login- und Suchformular: kein öffentliches Formular ----------
start_http_fixture "$HERE/fixtures/nur-login"
run_script "http://127.0.0.1:$port"
expect 0 "kein öffentliches"

# --- Honeypot über style-Attribut --------------------------------------
start_http_fixture "$HERE/fixtures/style-honeypot"
run_script "http://127.0.0.1:$port"
expect 0 "nur mit Honeypot"

# --- nicht erreichbar: Port ohne Server ----------------------------------
dead_port="$(free_port)"
run_script "http://127.0.0.1:$dead_port"
expect 77

# --- Nutzungsfehler: kein Argument --------------------------------------
run_script
expect 2

if [ "$fail" -eq 0 ]; then
    echo "OK: alle Fälle bestanden"
    exit 0
fi
echo "FEHLER: einige Fälle haben nicht bestanden" >&2
exit 1
