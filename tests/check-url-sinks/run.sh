#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
BIN="$HERE/../../claude/skills/code-quality/bin"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# A1: Jede erwartete Stelle, auch mehrzeilige Aufrufe und falsche Allowlisten.
"$BIN/check-url-sinks" "$HERE/fixtures/hinweise" > "$TMP/hinweise.log"
sed -nE "s/^Hinweis  \[url-sinks\/unvalidated-target\] '([^']+)':([0-9]+): ([^ ]+).*/\1:\2 \3/p" \
    "$TMP/hinweise.log" > "$TMP/fundstellen"
diff -u - "$TMP/fundstellen" <<'EOF'
templates/links.html.twig:1 href
templates/links.html.twig:3 src
templates/links.html.twig:5 href
templates/links.html.twig:6 href
templates/links.html.twig:7 href
assets/Preview.vue:2 :href
assets/Preview.vue:3 v-bind:src
assets/Preview.vue:4 :src
assets/Preview.vue:5 :src
src/Controller/Links.php:7 redirect
src/Controller/Links.php:15 RedirectResponse
src/Controller/Links.php:20 redirectToRoute
src/Controller/Links.php:25 RedirectResponse
EOF

# A2: Relative Pfade, feste Routen und validierte Ziele bleiben ohne Hinweis.
"$BIN/check-url-sinks" "$HERE/fixtures/gut" > "$TMP/gut.log"
test "$(cat "$TMP/gut.log")" = '0 Hinweis(e) zu URL-Zielen.'

mkdir -p "$TMP/leer/templates"
code=0
"$BIN/check-url-sinks" "$TMP/leer" > "$TMP/leer.log" || code=$?
test "$code" -eq 77
printf '\xffsynthetic-secret-marker' > "$TMP/leer/templates/invalid.twig"
code=0
"$BIN/check-url-sinks" "$TMP/leer" > "$TMP/fehler.log" 2>&1 || code=$?
test "$code" -eq 77
grep -Fq 'Datei nicht lesbar' "$TMP/fehler.log"

# Der Guard übernimmt die Hinweise und bleibt im regulären Erfolgsstatus.
cp -R "$HERE/fixtures/hinweise" "$TMP/projekt"
printf '# Lokales Fixture-Projekt\n' > "$TMP/projekt/Makefile"
env -u GUARD_WEB_URL "$BIN/code-guard" --project "$TMP/projekt" \
    --only url-sinks --no-color > "$TMP/guard.log" 2>&1
grep -q '13 Hinweis(e) zu URL-Zielen.' "$TMP/guard.log"
cmp "$TMP/hinweise.log" "$TMP/projekt/docs/.guard/logs/url-sinks.log"
if grep -rE 'synthetic-secret-marker|Traceback' "$TMP" --include='*.log'; then
    exit 1
fi
