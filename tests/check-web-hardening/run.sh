#!/usr/bin/env bash
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK="$HERE/../../claude/skills/code-quality/bin/check-web-hardening"
GUARD="$HERE/../../claude/skills/code-quality/bin/code-guard"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/curl" <<'SH'
#!/usr/bin/env bash
headers=""; body=""; format=""; url=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        -D|-o|-w|-H) key="$1"; shift; case "$key" in -D) headers="$1";; -o) body="$1";; -w) format="$1";; esac ;;
        -*) ;;
        *) url="$1" ;;
    esac
    shift
done
if [ "${MOCK_UNAVAILABLE:-0}" -eq 1 ]; then
    printf '404 https://example.test/'
    exit 0
fi
if [ -n "$headers" ]; then
    {
        printf 'HTTP/1.1 200 OK\r\nStrict-Transport-Security: max-age=31536000\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: strict-origin\r\nX-Frame-Options: DENY\r\nPermissions-Policy: geolocation=()\r\n'
        [ ! -s "$MOCK_POLICY" ] || printf 'Content-Security-Policy: %s\r\n' "$(cat "$MOCK_POLICY")"
        printf '\r\n'
    } > "$headers"
fi
if [ -n "$body" ] && [ "$body" != /dev/null ]; then
    if [[ "$url" == */robots.txt ]]; then
        printf 'User-agent: *\n%s\n' "${MOCK_ROBOTS_RULE:-Allow: /}" > "$body"
    else
        printf '<html><body>OK</body></html>' > "$body"
    fi
fi
case "$format" in
    *url_effective*) printf '200 https://example.test/' ;;
    *size_download*) printf '200 0' ;;
    *) printf '200' ;;
esac
SH
chmod +x "$TMP/curl"
export MOCK_POLICY="$TMP/policy"
export PATH="$TMP:$PATH"

: > "$MOCK_POLICY"
OUT="$("$CHECK" https://example.test)"
[[ "$OUT" == *"Content-Security-Policy fehlt"* ]]

printf "default-src 'self'; script-src 'unsafe-inline'\n" > "$MOCK_POLICY"
OUT="$("$CHECK" https://example.test)"
[[ "$OUT" == *"erlaubt 'unsafe-inline'"* ]]

printf "img-src 'self'\n" > "$MOCK_POLICY"
OUT="$("$CHECK" https://example.test)"
[[ "$OUT" == *"ohne script-src/default-src"* ]]

printf "default-src 'self'; script-src 'self'\n" > "$MOCK_POLICY"
OUT="$("$CHECK" https://example.test)"
[[ "$OUT" != *"Content-Security-Policy fehlt"* ]]
[[ "$OUT" != *"erlaubt 'unsafe-inline'"* ]]

echo "OK: CSP-Hinweise bestanden"

export REAL_SHA256SUM="$(command -v sha256sum)"
cat > "$TMP/hostname" <<'SH'
#!/usr/bin/env bash
[ "$1" = "-s" ] && [ -n "$MOCK_HOST" ] || exit 1
printf '%s\n' "$MOCK_HOST"
SH
cat > "$TMP/sha256sum" <<'SH'
#!/usr/bin/env bash
name="$(cat)"
if [ "$name" = "exempt-fixture" ]; then
    # Der Testname vertritt einen Eintrag, ohne den internen Namen offenzulegen.
    printf '55ca8b9d7e70161620c229e21ddfb6a3f92464c82fa2cf0e74ad344d37684860  -\n'
else
    printf '%s' "$name" | "$REAL_SHA256SUM"
fi
SH
chmod +x "$TMP/hostname" "$TMP/sha256sum"
mkdir "$TMP/project"
printf 'all:\n' > "$TMP/project/Makefile"

expect_guard() {
    local host="$1" robots="$2" unavailable="$3" expected_status="$4" expected_exit="$5"
    local exit_code=0 output actual_status
    output=$(MOCK_HOST="$host" MOCK_ROBOTS_RULE="$robots" MOCK_UNAVAILABLE="$unavailable" \
        GUARD_WEB_URL=https://example.test "$GUARD" --project "$TMP/project" --only web-hardening 2>&1) || exit_code=$?
    actual_status=$(jq -er '.checks[] | select(.id == "web-hardening") | .status' \
        "$TMP/project/docs/.guard/results.json")
    if [ "$actual_status" != "$expected_status" ] || [ "$exit_code" -ne "$expected_exit" ]; then
        printf 'Erwartet %s/%s, erhalten %s/%s\n%s\n' \
            "$expected_status" "$expected_exit" "$actual_status" "$exit_code" "$output" >&2
        return 1
    fi
}

# Vollständige Header und ein reiner robots.txt-Befund müssen ebenfalls blockieren.
expect_guard Exempt-Fixture 'Disallow: /' 0 WARN 0
expect_guard exempt-fixture-other 'Disallow: /' 0 FAIL 1
expect_guard '' 'Disallow: /' 0 FAIL 1
expect_guard exempt-fixture 'Allow: /' 0 PASS 0
expect_guard exempt-fixture 'Allow: /' 1 MISSING 1
echo "OK: Web-Härtung blockiert, Rechnerausnahme und MISSING bleiben erhalten"
