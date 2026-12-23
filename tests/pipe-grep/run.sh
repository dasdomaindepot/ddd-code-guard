#!/usr/bin/env bash
#
# Kein Selbsttest darf eine Pipe in „grep -q“ auswerten.
#
# grep -q beendet sich beim ersten Treffer. Schreibt die linke Seite danach
# weiter, stirbt sie an SIGPIPE, und unter pipefail gilt die Pipeline trotz
# Treffer als gescheitert. Ein „enthält“-Test wird so sporadisch rot, ein
# „enthält nicht“-Test bleibt fälschlich grün. Stattdessen direkt vergleichen
# ([[ "$OUT" == *"$kw"* ]]) oder grep aus „<<<“ bzw. einer Datei lesen lassen.

set -euo pipefail

TESTS="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PATTERN='(^|[^|])\|&?[[:space:]]*grep[[:space:]]+(-[^[:space:]]+[[:space:]]+)*(-[[:alnum:]]*q|--quiet|--silent)'
fail=0

# --- Nachbau: Treffer in der ersten Zeile, danach mehr Text, als die Pipe fasst
printf -v rest '%*s' 1000000 ''
text="Treffer"$'\n'"$rest"
rc=0
printf '%s' "$text" 2>/dev/null | grep -qF Treffer || rc=$?
echo "Nachbau: Pipe in grep -q endet trotz Treffer mit Exit $rc"
if [ "$rc" -eq 0 ]; then
    echo "FEHLER: Nachbau zeigt den Abbruch der Pipe nicht" >&2
    fail=1
fi
if [[ "$text" != *Treffer* ]]; then
    echo "FEHLER: direkter Vergleich findet den Treffer nicht" >&2
    fail=1
fi

# --- Das Suchmuster erkennt die Schreibweisen und lässt die sicheren stehen ---
while IFS= read -r line; do
    if ! grep -qE "$PATTERN" <<< "$line"; then
        echo "FEHLER: Muster übersieht: $line" >&2
        fail=1
    fi
done <<'LINES'
printf '%s' "$OUT" | grep -qF -- "$kw"
git show HEAD:datei|grep -q '^x$'
befehl |& grep -F -q x
befehl | grep --quiet x
    | grep -Eq x
LINES
while IFS= read -r line; do
    if grep -qE "$PATTERN" <<< "$line"; then
        echo "FEHLER: Muster meldet zu Unrecht: $line" >&2
        fail=1
    fi
done <<'LINES'
grep -qF -- "$kw" <<< "$OUT"
test -f datei || grep -q x datei
printf '%s' "$OUT" | grep -cF x
printf '%s' "$OUT" | grep '^messenger:'
LINES

# --- Alle Shell-Tests durchsuchen ---------------------------------------------
# Die Suiten security-audit* werden getrennt umgestellt: nur als Hinweis nennen.
hits="$(cd "$TESTS" && grep -rnE --include='*.sh' --exclude-dir=pipe-grep "$PATTERN" . || true)"
while IFS= read -r hit; do
    case "$hit" in
        '') ;;
        ./security-audit*) echo "Hinweis: $hit" ;;
        *) echo "FEHLER: Pipe in grep -q: $hit" >&2; fail=1 ;;
    esac
done <<< "$hits"

if [ "$fail" -eq 0 ]; then
    echo "OK: alle Fälle bestanden"
    exit 0
fi
echo "FEHLER: einige Fälle haben nicht bestanden" >&2
exit 1
