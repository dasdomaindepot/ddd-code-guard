#!/usr/bin/env bash
set -euo pipefail
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/project/docs/security"
cd "$WORK/project"
git init -q
git config user.email test@example.org
git config user.name Test
printf 'print("unverändert")\n' > app.py
mkdir -p src/tief vendor/paket
printf 'a\n' > src/a.py
printf 'b\n' > src/tief/b.py
printf 'v\n' > vendor/paket/v.py
printf 'findings.jsonl\ncoverage-ledger.json\n' > docs/security/.gitignore
git add . && git commit -qm init

cat > "$WORK/agent" <<'STUB'
#!/usr/bin/env python3
import json, os, pathlib, re, sys
agent, stage, project, output, message = sys.argv[1:]
root = pathlib.Path(project)
with (root / 'docs/.guard/security-audit/calls').open('a') as log:
    log.write(f'{agent}:{stage}\n')
if os.environ.get('STUB_QUOTA') == stage:
    print('Usage limit reached', file=sys.stderr)
    sys.exit(9)
path = pathlib.Path(output)
(path.parent / f'prompt-{stage}').write_text(message)
if stage == 'plan':
    path.write_text('Konkreter Plan\n')
    count = int(os.environ.get('STUB_COUNT', '8'))
    units = [{'id': f'unit-{i}', 'oberflaeche': 'Einstieg', 'grenze': 'Rolle',
              'angriffsklasse': 'Autorisierung', 'dateien': ['app.py'], 'prioritaet': 1}
             for i in range(count)]
    if os.environ.get('STUB_FILES'):
        units[0]['dateien'] = json.loads(os.environ['STUB_FILES'])
    if os.environ.get('STUB_DUPLICATE') == 'yes':
        units[-1]['id'] = units[0]['id']
    (path.parent / '03-ledger.json').write_text(json.dumps(units))
elif stage.startswith('suche-'):
    ids = re.findall(r'"id": "(unit-[0-9]+|neu)"', message)
    if os.environ.get('STUB_OMIT') == 'yes' and ids:
        ids = ids[1:]
    path.write_text(json.dumps({'einheiten': [{'id': i, 'status': 'abgedeckt',
        'begründung': 'Quellpfad geprüft'} for i in ids],
        'kandidaten': [{'datei': 'app.py', 'zeile': 1}] if stage == 'suche-1' else []}))
elif stage == 'kritik':
    extra = []
    if os.environ.get('STUB_EXTRA') == 'yes':
        extra = [{'id':'neu','oberflaeche':'Neu','grenze':'Rolle',
                  'angriffsklasse':'Autorisierung','dateien':['app.py'],'prioritaet':1}]
    path.write_text(json.dumps(extra))
elif stage == 'dubletten':
    path.write_text('[]\n')
elif stage == 'gegenpruefung-paket-1':
    assert 'Großer Scan' in message or 'standard' in os.environ.get('STUB_PROFILE', '')
    path.write_text(json.dumps([{'kandidaten': ['k1'], 'status': 'verworfen', 'datei': 'app.py', 'zeile': 1,
        'fehlerklasse': 'xss', 'symbol': 'haupt', 'beschreibung': 'Verdacht', 'begründung': 'Widerlegt'}]))
else:
    path.write_text('Ergebnis vorhanden\n')
# Antwort auf die Widerspruchsfrage, je Suchlauf eine andere; suche-4 antwortet nicht.
conflicts = path.with_name(f'{path.stem}-widersprueche.md')
if str(conflicts.relative_to(root)) in message:
    answer = {'suche-2': 'Vertraulicher Agententext: Auftrag und Script widersprechen sich',
              'suche-3': 'Nicht beantwortet: Vertraulicher Agententext',
              'suche-4': None}.get(stage, 'Keine Widersprüche')
    if answer:
        conflicts.write_text(answer + '\n')
if os.environ.get('STUB_MUTATE') == stage:
    (root / 'app.py').write_text('verändert\n')
STUB
chmod +x "$WORK/agent"

run_audit() {
    set +e
    GUARD_SECURITY_AGENT_STUB="$WORK/agent" STUB_COUNT="$STUB_COUNT" STUB_DUPLICATE="$STUB_DUPLICATE" \
      STUB_OMIT="$STUB_OMIT" STUB_FILES="${STUB_FILES:-}" STUB_EXTRA="$STUB_EXTRA" STUB_QUOTA="$STUB_QUOTA" STUB_MUTATE="$STUB_MUTATE" \
      "$ROOT/claude/skills/code-quality/bin/code-guard" --security-audit --profile deep --project "$WORK/project" "$@" > "$WORK/output" 2>&1
    RC=$?
    set -e
}

# Der Bericht nennt genau die angegebenen Suchläufe, je mit Statuswort und eigener Antwortdatei.
expect_search_answers() {
    local entry label state count
    for entry in "$@"; do
        label="${entry%%=*}"
        state="${entry#*=}"
        if ! grep -Eq -- "^- $label: $state \(\`docs/\.guard/security-audit/[0-9a-f-]{36}-widersprueche\.md\`\)\$" docs/quality-report.md; then
            echo "Bericht nennt für $label nicht die Antwort '$state':" >&2
            grep -- '^- suche.*widersprueche' docs/quality-report.md >&2
            exit 1
        fi
    done
    count="$(grep -c -- '^- suche.*widersprueche' docs/quality-report.md)"
    [ "$count" -eq "$#" ] || { echo "$count statt $# Suchantworten im Bericht" >&2; exit 1; }
    if grep -q 'Vertraulicher Agententext' docs/quality-report.md "$WORK/output"; then
        echo 'Bericht oder Konsole enthält Agententext' >&2
        exit 1
    fi
}

# Der zusammengesetzte Auftrag jedes Suchlaufs nennt einen einzigen Umfang: die Coverage-Einheiten
# samt aller Schreibstellen ihrer Senken. Nichts darin weitet ihn auf Plan oder Projekt aus.
expect_search_scope() {
    local label file text
    for label in "$@"; do
        file="docs/.guard/security-audit/prompt-$label"
        for text in 'Bearbeite ausschließlich diese Coverage-Einheiten: [{"id": ' \
            'Verfolge jede gefährliche Senke rückwärts zu allen Stellen' \
            'Schreibstellen der Senken deiner Einheiten gehören dazu, auch in Dateien außerhalb der Einheiten'; do
            grep -Fq -- "$text" "$file" || { echo "Suchauftrag $label ohne: $text" >&2; exit 1; }
        done
        for text in 'keine Einschränkung' 'Mindestumfang' 'Sicherheitsverdachten im gesamten Projekt' \
            'Sicherheitsprüfung des gesamten Projekts'; do
            if grep -Fq -- "$text" "$file"; then echo "Suchauftrag $label widerspricht sich: $text" >&2; exit 1; fi
        done
    done
    rm -f docs/.guard/security-audit/prompt-suche-*
}

STUB_COUNT=8 STUB_DUPLICATE='' STUB_OMIT='' STUB_EXTRA='' STUB_QUOTA='' STUB_MUTATE=''
run_audit
[ "$RC" -eq 0 ] || { cat "$WORK/output"; exit 1; }
FOUR_ANSWERS=('suche-1=keine' 'suche-2=gemeldet' 'suche-3=nicht beantwortet' 'suche-4=keine Antwort')
expect_search_answers "${FOUR_ANSWERS[@]}"
grep -q '1,4 Mio. Tokens' "$WORK/output"
[ "$(wc -l < docs/.guard/security-audit/calls)" -eq 10 ]
jq -e 'length == 8 and all(.[]; .status == "abgedeckt")' docs/security/coverage-ledger.json >/dev/null
grep -q '## Abdeckung' docs/quality-report.md
grep -Fq '**Verdikt:** GREEN' docs/quality-report.md

run_audit
[ "$RC" -eq 0 ]
jq -e 'all(.[]; .prioritaet == 3)' docs/security/coverage-ledger.json >/dev/null
STUB_OMIT=yes run_audit
[ "$RC" -eq 0 ]
jq -e 'any(.[]; .status == "offen")' docs/security/coverage-ledger.json >/dev/null
STUB_OMIT='' STUB_EXTRA=yes run_audit
[ "$RC" -eq 0 ]
[ "$(grep -c '^claude:suche-5$' docs/.guard/security-audit/calls)" -eq 1 ]
expect_search_answers "${FOUR_ANSWERS[@]}" 'suche-5=keine'
expect_search_scope suche-1 suche-2 suche-3 suche-4 suche-5
STUB_OMIT=yes STUB_EXTRA=yes run_audit
[ "$RC" -eq 0 ]
jq -e 'any(.[]; .id == "neu" and .status == "zurückgestellt")' docs/security/coverage-ledger.json >/dev/null
export STUB_PROFILE=standard
STUB_OMIT='' STUB_EXTRA=yes run_audit --profile standard
unset STUB_PROFILE
[ "$RC" -eq 0 ]
expect_search_answers "${FOUR_ANSWERS[@]}"
expect_search_scope suche-1 suche-2 suche-3 suche-4
jq -e 'any(.[]; .id == "neu" and .status == "zurückgestellt")' docs/security/coverage-ledger.json >/dev/null
[ "$(grep -c '^claude:suche-5$' docs/.guard/security-audit/calls)" -eq 2 ]

STUB_OMIT='' STUB_EXTRA='' STUB_COUNT=7 run_audit
[ "$RC" -eq 2 ]
grep -q 'mindestens 8' "$WORK/output"
STUB_COUNT=8 STUB_DUPLICATE=yes run_audit
[ "$RC" -eq 2 ]
grep -q 'Doppelte Coverage-ID' "$WORK/output"
STUB_DUPLICATE=''
# Tolerante Datei-Behandlung: Verzeichnisse auflösen, ungültige Einträge verwerfen.
STUB_FILES='["src", "app.py", "app.py"]' run_audit
[ "$RC" -eq 0 ] || { cat "$WORK/output"; exit 1; }
grep -q 'Verzeichnis src durch 2 Datei(en) ersetzt' "$WORK/output"
jq -e '.[] | select(.id == "unit-0") | .dateien == ["src/a.py", "src/tief/b.py", "app.py"]' docs/security/coverage-ledger.json >/dev/null
jq -e '.[] | select(.id == "unit-0") | .dateien == ["src/a.py", "src/tief/b.py", "app.py"]' docs/.guard/security-audit/03-ledger.json >/dev/null
STUB_FILES='["fehlt.yaml", "app.py"]' run_audit
[ "$RC" -eq 0 ] || { cat "$WORK/output"; exit 1; }
grep -q "unit-0: ungültiger Eintrag 'fehlt.yaml' verworfen" "$WORK/output"
jq -e '.[] | select(.id == "unit-0") | .dateien == ["app.py"]' docs/security/coverage-ledger.json >/dev/null
STUB_FILES='["../../etc/passwd", "/etc/passwd", ".git", ".git/HEAD", "vendor", "app.py"]' run_audit
[ "$RC" -eq 0 ] || { cat "$WORK/output"; exit 1; }
[ "$(grep -c 'unit-0: ungültiger Eintrag' "$WORK/output")" -eq 5 ]
jq -e '.[] | select(.id == "unit-0") | .dateien == ["app.py"]' docs/security/coverage-ledger.json >/dev/null
STUB_FILES='["fehlt.yaml", "../app.py"]' run_audit
[ "$RC" -eq 2 ]
grep -q 'Coverage-Einheit ohne gültige Datei: unit-0 (verworfen: fehlt.yaml, ../app.py)' "$WORK/output"
STUB_FILES=''
STUB_QUOTA=suche-2 run_audit --agent codex
[ "$RC" -eq 2 ]
grep -qi Kontingent "$WORK/output"
STUB_QUOTA='' STUB_MUTATE=suche-3 run_audit
[ "$RC" -eq 3 ]
grep -q 'UNSAFE SIDE EFFECT' "$WORK/output"
set +e
"$ROOT/claude/skills/code-quality/bin/code-guard" --security-audit --deep --agent opencode --project "$WORK/project" > "$WORK/output" 2>&1
RC=$?
set -e
[ "$RC" -eq 2 ]
echo 'OK: Coverage-Ledger im Deep-Audit'
