#!/usr/bin/env bash
#
# Selbsttest für check-legal.
#
# Startet für jeden Fixture-Ordner einen lokalen Server, fährt das Script gegen
# die lokale URL und prüft Exit-Code und Ausgabe. Am Ende:
#   OK: alle Fälle bestanden   (Exit 0)
# sonst eine Meldung und Exit 1.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$(cd "$HERE/../.." && pwd)"
SCRIPT="$BASE_DIR/claude/skills/code-quality/bin/check-legal"

if [ ! -x "$SCRIPT" ]; then
    echo "FEHLER: Script nicht gefunden oder nicht ausführbar: $SCRIPT" >&2
    exit 1
fi

PIDS=()
fail=0

cleanup() {
    for pid in "${PIDS[@]:-}"; do
        kill "$pid" 2>/dev/null || true
    done
}
trap cleanup EXIT

free_port() {
    python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()'
}

wait_port() {
    local port="$1" i
    for i in $(seq 1 50); do
        if python3 -c "import socket,sys; s=socket.socket(); s.settimeout(0.2); sys.exit(0 if s.connect_ex(('127.0.0.1',$port))==0 else 1)"; then
            return 0
        fi
        sleep 0.1
    done
    return 1
}

start_server() {
    local dir="$1" port pid
    port="$(free_port)"
    python3 -m http.server "$port" --bind 127.0.0.1 --directory "$dir" >/dev/null 2>&1 &
    pid=$!
    PIDS+=("$pid")
    wait_port "$port" || { echo "FEHLER: Server für $dir antwortet nicht" >&2; exit 1; }
    printf '%s' "$port"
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
    local ok=1 kw
    if [ "$RC" -ne "$exp_rc" ]; then
        echo "FEHLER: erwarteter Exit $exp_rc, aber $RC" >&2
        printf '%s\n' "$OUT" >&2
        ok=0
    fi
    for kw in "$@"; do
        if ! printf '%s' "$OUT" | grep -qF -- "$kw"; then
            echo "FEHLER: Stichwort „$kw“ nicht in der Ausgabe" >&2
            ok=0
        fi
    done
    [ "$ok" -eq 1 ] || fail=1
}

expect_absent() {
    local kw
    for kw in "$@"; do
        if printf '%s' "$OUT" | grep -qF -- "$kw"; then
            echo "FEHLER: unerwartetes Stichwort „$kw“ in der Ausgabe" >&2
            fail=1
        fi
    done
}

expect_count() {
    local kw="$1" expected="$2" actual
    actual="$(printf '%s\n' "$OUT" | grep -cF -- "$kw" || true)"
    if [ "$actual" -ne "$expected" ]; then
        echo "FEHLER: „$kw“ $actual-mal statt $expected-mal in der Ausgabe" >&2
        fail=1
    fi
}

# --- guter Fall: Impressum und Datenschutz auf jeder Seite --------------------------
port="$(start_server "$HERE/fixtures/gut")"
run_script "http://127.0.0.1:$port"
expect 0 "Impressum- und Datenschutz-Link auf jeder Seite vorhanden"
expect_absent "Hinweis"

# --- kontakt ohne Footer-Links: Befund auf der Seite --------------------------------
port="$(start_server "$HERE/fixtures/ohne-footer")"
run_script "http://127.0.0.1:$port"
expect 1 "/kontakt: kein Link auf das Impressum"

# --- Shop-Hinweis (Warenkorb), aber keine Barrierefreiheitserklärung ------------------
port="$(start_server "$HERE/fixtures/shop")"
run_script "http://127.0.0.1:$port"
expect 0 "BFSG"
expect 0 "§ 356a BGB"

# --- veraltete und aktuelle Übermittlungsgrundlagen -------------------------------
port="$(start_server "$HERE/fixtures/safe-harbor")"
run_script "http://127.0.0.1:$port"
expect 1 "Safe Harbor" "C-362/14"

port="$(start_server "$HERE/fixtures/safe-harbor-dpf")"
run_script "http://127.0.0.1:$port"
expect 0 "Keine Befunde."
expect_absent "BEFUND"

# --- ODR-Komplex: alte Verordnung und Plattform ergeben nur einen Befund ----------
port="$(start_server "$HERE/fixtures/odr-alt")"
run_script "http://127.0.0.1:$port"
expect 1 "524/2013" "2024/3228"
expect_count "BEFUND" 1

port="$(start_server "$HERE/fixtures/odr-aktuell")"
run_script "http://127.0.0.1:$port"
expect 0 "Keine Befunde."

# --- Overlay nur einmal melden, auch wenn mehrere Seiten betroffen sind ----------
port="$(start_server "$HERE/fixtures/overlay")"
run_script "http://127.0.0.1:$port"
expect 0 "accessiBe" "UserWay" "BFSG/WCAG"
expect_count "Hinweis  Overlay-Widget (" 1

# --- Widerrufsfunktion: Link zählt, Belehrung allein zählt nicht ------------------
port="$(start_server "$HERE/fixtures/widerruf-link")"
run_script "http://127.0.0.1:$port"
expect 0 "Keine Befunde."
expect_absent "§ 356a BGB"

port="$(start_server "$HERE/fixtures/widerrufsbelehrung")"
run_script "http://127.0.0.1:$port"
expect 0 "§ 356a BGB"

# --- nicht erreichbar: Port ohne Server ----------------------------------------------
dead_port="$(free_port)"
run_script "http://127.0.0.1:$dead_port"
expect 77

if [ "$fail" -eq 0 ]; then
    echo "OK: alle Fälle bestanden"
    exit 0
fi
echo "FEHLER: einige Fälle haben nicht bestanden" >&2
exit 1
