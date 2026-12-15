#!/usr/bin/env bash
# Lockfile-Suche für npm-audit in Git-Projekten: ignorierte Ordner bleiben
# außen vor, nicht lesbare, nicht ignorierte Ordner bleiben ein FAIL.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
GUARD="$HERE/../../claude/skills/code-quality/bin/code-guard"
FIXTURE="$HERE/../check-npm-audit/fixtures/frontend/package-lock.json.fixture"
TMP="$(mktemp -d)"
cleanup() {
    chmod -R u+rwx "$TMP" 2>/dev/null || true
    rm -rf "$TMP"
}
trap cleanup EXIT

# Keine fremde Git-Konfiguration (Hooks, Signaturen) und kein Repo oberhalb
# des Testordners.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$TMP"
export GIT_AUTHOR_NAME=Test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=Test GIT_COMMITTER_EMAIL=test@example.invalid
export PATH="$TMP/bin:$PATH" GUARD_WEB_URL=
export AUDIT_CALLS="$TMP/calls"

mkdir -p "$TMP/bin"
cat > "$TMP/bin/npm" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == --prefix && "$3" == audit ]]
printf '%s\n' "$2" >> "$AUDIT_CALLS"
jq -e '.packages["node_modules/audit-fixture-package"].dev == true' "$2/package-lock.json" >/dev/null
jq -nc '{metadata:{vulnerabilities:{low:0,moderate:0,high:0,critical:0}}}'
STUB
chmod +x "$TMP/bin/npm"

PROJECT="$TMP/projekt"
REPORT="$PROJECT/docs/.guard/results.json"

put_lock() {
    mkdir -p "$1"
    cp "$FIXTURE" "$1/package-lock.json"
}

run_guard() {
    local expected="$1" code=0
    : > "$AUDIT_CALLS"
    "$GUARD" --project "$PROJECT" --only npm-audit --no-color > "$TMP/output" 2>&1 || code=$?
    if [ "$code" -ne "$expected" ]; then
        cat "$TMP/output" >&2
        echo "Exit $code statt $expected" >&2
        exit 1
    fi
}

expect_calls() {
    if ! diff -u <(printf '%s\n' "$@") <(sort "$AUDIT_CALLS"); then
        echo "Falsche Lockfiles geprüft" >&2
        exit 1
    fi
}

# Nicht-lesbar-Fälle greifen als root nicht; sie werden dann sichtbar
# übersprungen statt als bestanden gezählt.
can_lock_out() {
    local probe="$TMP/probe"
    mkdir -p "$probe"
    chmod 000 "$probe"
    local readable=0
    [ -r "$probe" ] && readable=1
    chmod 700 "$probe"
    rmdir "$probe"
    [ "$(id -u)" -ne 0 ] && [ "$readable" -eq 0 ]
}

# Unter-Repo, das als Submodul eingebunden wird.
SUBSRC="$TMP/submodul-quelle"
mkdir -p "$SUBSRC"
git -C "$SUBSRC" init -q
put_lock "$SUBSRC"
git -C "$SUBSRC" add -A
git -C "$SUBSRC" commit -q -m init

mkdir -p "$PROJECT"
cd "$PROJECT"
git init -q
printf 'mysql/\n' > .gitignore
put_lock .
put_lock frontend
put_lock geloescht
put_lock vendor/node_modules/paket
git add -A
git -c protocol.file.allow=always submodule --quiet add "$SUBSRC" sub
git commit -q -m init

# A4: versioniert, im Arbeitsstand gelöscht.
rm -r geloescht
# A3: neu und nicht ignoriert, auch tief in Unterordnern.
put_lock neu/unter
# A3: node_modules bleibt außen vor, auch wenn nicht ignoriert.
put_lock frontend/node_modules/x
# Ignoriertes Lockfile wird nicht geprüft.
put_lock mysql
# Eigenes, nicht eingebundenes Git-Repo im Projekt.
mkdir nested
git -C nested init -q
put_lock nested

ALL=(. ./frontend ./nested ./neu/unter ./sub)

# A3, A4: versionierte, neue, verschachtelte und Submodul-Lockfiles.
run_guard 0
expect_calls "${ALL[@]}"
jq -e '.verdict == "PASS" and (.checks[] | .id == "npm-audit" and .status == "PASS")' "$REPORT" >/dev/null
if grep -qF 'Lockfile-Suche' "$TMP/output"; then
    echo "Gelöschtes Lockfile hat die Suche scheitern lassen" >&2
    exit 1
fi

if can_lock_out; then
    # A1: ignorierter, nicht lesbarer Ordner (wie ein Datenbank-Datenordner).
    chmod 000 mysql
    # Ursache: die bisherige find-Suche scheitert an diesem Ordner.
    if find . \( -name .git -o -name node_modules \) -prune -o \
        -name package-lock.json -type f -print0 >/dev/null 2>&1; then
        echo "find hätte am nicht lesbaren Ordner scheitern müssen" >&2
        exit 1
    fi
    run_guard 0
    expect_calls "${ALL[@]}"
    jq -e '.verdict == "PASS" and (.checks[] | .id == "npm-audit" and .status == "PASS")' "$REPORT" >/dev/null

    # A2: nicht lesbarer, nicht ignorierter Ordner bleibt ein FAIL.
    mkdir offen
    chmod 000 offen
    run_guard 1
    expect_calls "${ALL[@]}"
    jq -e '.verdict == "FAIL" and
        (.checks[] | .id == "npm-audit" and .status == "FAIL" and
            (.note | contains("FAIL Lockfile-Suche")))' "$REPORT" >/dev/null
    chmod 700 offen
    rmdir offen

    # A2 auch innerhalb eines verschachtelten Repos.
    mkdir nested/offen
    chmod 000 nested/offen
    run_guard 1
    grep -qF 'FAIL Lockfile-Suche' "$TMP/output"
    chmod 700 nested/offen
    rmdir nested/offen
    chmod 700 mysql
else
    echo "SKIP: nicht lesbare Ordner lassen sich hier nicht herstellen (root?); A1/A2 nicht geprüft"
fi

# A5: ohne Git-Repo sucht find wie bisher, auch in Ordnern, die eine
# .gitignore nennt.
PROJECT="$TMP/ohne-git"
REPORT="$PROJECT/docs/.guard/results.json"
mkdir -p "$PROJECT"
cd "$PROJECT"
printf 'mysql/\n' > .gitignore
put_lock frontend
put_lock mysql
put_lock frontend/node_modules/x
run_guard 0
expect_calls ./frontend ./mysql
if can_lock_out; then
    chmod 000 mysql
    run_guard 1
    expect_calls ./frontend
    grep -qF 'FAIL Lockfile-Suche' "$TMP/output"
    chmod 700 mysql
fi

echo 'OK: npm-audit lässt git-ignorierte Ordner bei der Lockfile-Suche aus'
