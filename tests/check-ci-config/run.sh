#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BIN="$ROOT/claude/skills/code-quality/bin"
PROJECT="$(mktemp -d)"
trap 'rm -rf "$PROJECT"' EXIT
cd "$PROJECT"

run() {
    local expected="$1"
    shift
    local actual=0
    OUT="$("$@" 2>&1)" || actual=$?
    if [[ "$actual" != "$expected" ]]; then
        printf 'Erwarteter Exit %s, erhalten %s\n%s\n' "$expected" "$actual" "$OUT" >&2
        exit 1
    fi
}

expect() {
    local fragment
    for fragment; do
        if ! grep -Fq -- "$fragment" <<< "$OUT"; then
            printf 'Ausgabe fehlt: %s\n%s\n' "$fragment" "$OUT" >&2
            exit 1
        fi
    done
}

forbid() {
    local fragment
    for fragment; do
        if grep -Fq -- "$fragment" <<< "$OUT"; then
            printf 'Unerwartete Ausgabe: %s\n' "$fragment" >&2
            exit 1
        fi
    done
}

run 77 "$BIN/check-ci-config"
expect 'MISSING  .gitlab-ci.yml fehlt'

mkdir -p ci
cat > .gitlab-ci.yml <<'YAML'
include:
  - local: /ci/*.yaml
  - ci/last.yml
default:
  before_script: echo default
variables:
  EXAMPLE: fixture-secret-variable
.no-default:
  inherit: {default: false}
job:
  extends: [.first, .last]
  script: echo main
reference:
  extends: .local
  script: echo main
override:
  extends: .last
  before_script: []
  script: echo main
disabled-default:
  extends: .no-default
  inherit: {variables: false}
  script: echo main
selected-default:
  inherit: {default: [before_script]}
  script: echo main
uses-default:
  script: echo main
trigger-child:
  trigger: example/child
YAML
cat > ci/templates.yaml <<'YAML'
include: ci/base.yml
.first:
  extends: .base
  before_script:
    - echo first
.local:
  before_script:
    - !reference [.base, before_script]
    - echo local
YAML
cat > ci/base.yml <<'YAML'
.steps: &steps
  - echo prepare
.base:
  before_script:
    - *steps
    - echo base
YAML
cat > ci/last.yml <<'YAML'
.last:
  before_script:
    - echo last
YAML

# A2: Includes, Elternreihenfolge, Referenzen, Anker und Default-Vererbung.
run 0 "$BIN/check-ci-config"
expect 'Job "job": before_script = ["echo last"]' \
    'Job "reference": before_script = ["echo prepare", "echo base", "echo local"]' \
    'Job "override": before_script = []' \
    'Job "disabled-default": before_script = []' \
    'Job "selected-default": before_script = ["echo default"]' \
    'Job "uses-default": before_script = ["echo default"]' \
    'Job "trigger-child": before_script = []'
forbid fixture-secret-variable 'echo main' MISSING

# A1: YAML-Fehler im eingebundenen Job ohne Ausgabe des kaputten Quelltexts.
cp ci/templates.yaml ci/templates.save
cat > ci/templates.yaml <<'YAML'
broken-yaml:
  before_script: [fixture-secret-yaml, }
YAML
run 1 "$BIN/check-ci-config"
expect 'ci/templates.yaml:2:' 'Job "broken-yaml": ungültiges YAML'
forbid fixture-secret-yaml Traceback
mv ci/templates.save ci/templates.yaml

# A1: lokale Elternfehler samt Dateiquelle auch nach Zusammenführen eines Jobs.
cat > ci/invalid.yml <<'YAML'
wrong-parent:
  extends: .absent
wrong-type:
  extends: [42]
cycle:
  extends: .cycle
.cycle:
  extends: cycle
.invalid-base: [item]
wrong-base:
  extends: .invalid-base
YAML
cp .gitlab-ci.yml original.yml
{
    printf 'include: [ci/invalid.yml]\n'
    printf 'wrong-type:\n  script: echo override\n'
} > .gitlab-ci.yml
run 1 "$BIN/check-ci-config"
expect 'ci/invalid.yml: Job "wrong-parent": ungültiger oder unbekannter Elternjob ".absent"' \
    'ci/invalid.yml: Job "wrong-type": extends erwartet' \
    'ci/invalid.yml: Job "cycle": Zyklus in extends' \
    'ci/invalid.yml: Job "wrong-base": ungültiger oder unbekannter Elternjob ".invalid-base"'
mv original.yml .gitlab-ci.yml
run 0 "$BIN/check-ci-config"

# Fehlende und zyklische lokale Includes sind Befunde. Der nächste Lauf
# hat nach dem Rücksetzen wieder ein vollständiges Ergebnis.
cp .gitlab-ci.yml original.yml
printf 'include: [ci/missing.yml, ci/cycle.yml]\n' > .gitlab-ci.yml
printf 'include: .gitlab-ci.yml\n' > ci/cycle.yml
run 1 "$BIN/check-ci-config"
expect 'lokales Include "ci/missing.yml" fehlt' 'zyklisches lokales Include'
mv original.yml .gitlab-ci.yml

# Guard-Einstieg in einem Projekt ohne Makefile und Sprachmanifest.
git init -q
mkdir -p bin
for command in curl docker; do
    printf '#!/bin/sh\nexit 99\n' > "bin/$command"
    chmod +x "bin/$command"
done
unset GUARD_WEB_URL
export PATH="$PROJECT/bin:$PATH"
run 0 "$BIN/code-guard" --only ci-config --quiet
jq -e '.checks[] | select(.id == "ci-config") | .status == "PASS"' docs/.guard/results.json >/dev/null

# A2: keine Netzwerkanfragen, Standort der Messlücke und lokale Vorschau.
# Die Datei-URL verweist auf eine vorhandene, absichtlich ungültige Datei.
cat > .gitlab-ci.yml <<YAML
include:
  - project: example/config
    file: /templates.yml
  - remote: file://$PROJECT/remote.yml
  - template: Example.yml
  - ci/last.yml
needs-external:
  extends: .external-template
  script: echo main
local-job:
  extends: .last
  script: echo main
YAML
printf '[fixture-secret-remote\n' > remote.yml
run 77 "$BIN/check-ci-config"
expect '.gitlab-ci.yml: externes Include (project) lokal nicht verfügbar' \
    '.gitlab-ci.yml: externes Include (remote) lokal nicht verfügbar' \
    '.gitlab-ci.yml: externes Include (template) lokal nicht verfügbar' \
    'Job "needs-external": Elternjob ".external-template" lokal nicht verfügbar' \
    'Job "local-job": before_script (lokaler Stand) = ["echo last"]'
forbid 'file://' fixture-secret-remote 'Job "needs-external": before_script' BEFUND Traceback

run 77 python3 -S "$BIN/check-ci-config"
expect 'MISSING  PyYAML fehlt'

# Bei nur einem unmessbaren Check ergibt sich im Guard INCOMPLETE.
run 1 "$BIN/code-guard" --only ci-config --quiet
expect INCOMPLETE
jq -e '.checks[] | select(.id == "ci-config") | .status == "MISSING"' docs/.guard/results.json >/dev/null
grep -Fq 'Job "local-job": before_script (lokaler Stand)' docs/.guard/logs/ci-config.log
forbid fixture-secret-remote Traceback

cat >> .gitlab-ci.yml <<'YAML'
local-cycle:
  extends: local-cycle
YAML
run 1 "$BIN/code-guard" --only ci-config --quiet
jq -e '.checks[] | select(.id == "ci-config") | .status == "FAIL"' docs/.guard/results.json >/dev/null
grep -Fq 'Job "local-cycle": Zyklus in extends' docs/.guard/logs/ci-config.log

echo 'OK: lokale GitLab-CI-Konfiguration'
