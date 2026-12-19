# Wird von run.sh mit run_script und expect geladen.
invite="$(mktemp -d)"
trap 'rm -rf "$invite"' EXIT
mkdir -p "$invite/.ai" "$invite/config/packages"
profile="$invite/.ai/guard-profile.yml"
cat > "$profile" <<'YAML'
auth-policy:
  modus: einladungslink
  parameter: inviteKey
  datei: Invite.php
  methode: resolveKey
  nginx: invite.inc
YAML
cat > "$invite/Invite.php" <<'PHP'
<?php
class Invite {
    private const FORMAT = '/^[a-zA-Z0-9_\-]{8,64}$/';
    function resolveKey($request, $session, $limiter) {
        $key = $request->get('inviteKey', false);
        if ($key !== false) {
            if (!preg_match(self::FORMAT, (string) $key)) { return false; }
            // if (!$limiter->consume(1)->isAccepted()) { throw new Exception(); }
            $session->set('inviteKey', $key);
        }
        return $key;
    }
}
PHP
framework="$invite/config/packages/framework.yaml"
cat > "$framework" <<'YAML'
framework: {session: {cookie_lifetime: 0, gc_maxlifetime: false}}
when@test: {framework: {session: {gc_maxlifetime: 600}}}
YAML
echo '# limit_req zone=invite;' > "$invite/invite.inc"
run_script "$invite"
expect 1 "Schlüsselmuster: PASS" "Rate-Limit: FAIL" "Sitzungsdauer: FAIL"
echo 'framework: {session: {gc_maxlifetime: 600}}' > "$framework"
echo 'limit_req zone=invite burst=5;' > "$invite/invite.inc"
run_script "$invite"
expect 0 "Schlüsselmuster: PASS" "Rate-Limit: PASS" "Sitzungsdauer: PASS"
echo 'limit_req_dry_run on;' >> "$invite/invite.inc"
run_script "$invite"
expect 1 "Rate-Limit: FAIL"
sed -i 's@// if@if@;s/{8,64}/{7,64}/' "$invite/Invite.php"
run_script "$invite"
expect 1 "Schlüsselmuster: FAIL" "Rate-Limit: PASS"
sed -i 's/{7,64}/{8,64}/' "$invite/Invite.php"
run_script "$invite"
expect 0 "Rate-Limit: PASS"
sed -i 's/parameter: inviteKey/parameter: other/' "$profile"
run_script "$invite"
expect 1 "Schlüsselmuster: FAIL"
echo 'auth-policy: {modus: einladungslink, parameter: hiddenMarker}' > "$profile"
run_script "$invite"
expect 1 "datei und methode"
expect_not 1 "hiddenMarker" "Traceback"
cp -R "$HERE/fixtures/gut/." "$invite/"
run_script "$HERE/fixtures/gut"
password_output="$OUT"
echo 'projekt_art: intern' > "$profile"
run_script "$invite"
expect 0 "Keine Befunde."
if [ "$OUT" != "$password_output" ]; then
    echo "FEHLER: Passwortprüfung nach Profilwechsel verändert" >&2
    fail=1
fi
