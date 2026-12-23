#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GUARD_VERSION="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$ROOT/claude/skills/code-quality/bin/code-guard")"
CHECK="$ROOT/claude/skills/code-quality/bin/check-verbraucherschutz"
FIXTURES="$ROOT/tests/check-verbraucherschutz/fixtures"

verify() {
    local fixture="$1" expected="$2" output code=0
    output="$(GUARD_TODAY=2026-11-15 "$CHECK" "$FIXTURES/$fixture" 2>&1)" || code=$?
    if [ "$code" -ne "$expected" ]; then
        printf '%s: exit %s statt %s\n%s\n' "$fixture" "$code" "$expected" "$output" >&2
        exit 1
    fi
    shift 2
    for term in "$@"; do
        grep -qF "$term" <<< "$output" || { printf '%s: fehlt %s\n%s\n' "$fixture" "$term" "$output" >&2; exit 1; }
    done
    printf '%s\n' "$output"
}

verify fehlend 1 '[verbraucherschutz/312k]' '[verbraucherschutz/356a]' '[verbraucherschutz/312j]' 'references/semantic-review.md' >/dev/null
verify vollstaendig 0 'Keine fehlenden Pflichtbeschriftungen' >/dev/null
valid_output="$(verify ausnahme-gueltig 1 'Ausnahme bis 2026-11-30' '[verbraucherschutz/356a]' '[verbraucherschutz/312j]')"
if grep -qF 'BEFUND   [verbraucherschutz/312k]' <<< "$valid_output"; then
    echo 'Gültige Ausnahme unterdrückt den §-312k-Befund nicht' >&2
    exit 1
fi
verify ausnahme-abgelaufen 1 '[verbraucherschutz/312k]' 'Ausnahme abgelaufen' >/dev/null
verify b2b-begruendet 0 'B2B-Abschaltung' >/dev/null
verify b2b-ohne-grund 1 '[verbraucherschutz/312k]' 'Begründung fehlt' >/dev/null
verify keine-bestellung 0 'keine Bestellstrecke' >/dev/null

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp -R "$FIXTURES/fehlend/." "$TMP/"
list_output="$("$ROOT/claude/skills/code-quality/bin/code-guard" --project "$TMP" --list --no-color)"
grep -q 'verbraucherschutz' <<< "$list_output"
"$ROOT/claude/skills/code-quality/bin/code-guard" --project "$TMP" --only verbraucherschutz --no-color --quiet >/dev/null
jq -e --arg v "$GUARD_VERSION" '.guard_version == $v and (.checks[] | select(.id == "verbraucherschutz") | .status == "WARN" and (.note | contains("Verträge hier kündigen") and contains("Widerruf bestätigen") and contains("zahlungspflichtig"))) and .verdict == "PASS"' "$TMP/docs/.guard/results.json" >/dev/null
mkdir -p "$TMP/.ai"
cat > "$TMP/.ai/guard-profile.yml" <<'PROFILE'
checks_aus:
  - check: verbraucherschutz
    grund: Nur die Ausnahmedatei darf diesen Check abschalten.
PROFILE
"$ROOT/claude/skills/code-quality/bin/code-guard" --project "$TMP" --only verbraucherschutz --no-color --quiet >/dev/null
jq -e '.checks[] | select(.id == "verbraucherschutz") | .status == "WARN"' "$TMP/docs/.guard/results.json" >/dev/null
list_output="$("$ROOT/claude/skills/code-quality/bin/code-guard" --project "$TMP" --list --no-color)"
if grep -q 'verbraucherschutz.*abgeschaltet\|abgeschaltet.*verbraucherschutz' <<< "$list_output"; then
    echo 'Inventar meldet den laufenden Check als abgeschaltet' >&2
    exit 1
fi
GUARD_TODAY=ungueltig "$ROOT/claude/skills/code-quality/bin/code-guard" --project "$TMP" --only verbraucherschutz --no-color --quiet >/dev/null
jq -e '.checks[] | select(.id == "verbraucherschutz") | .status == "WARN" and (.note | length > 0)' "$TMP/docs/.guard/results.json" >/dev/null
echo 'OK: Verbraucherschutz-Heuristik und Ergebnis-Integration'
