#!/usr/bin/env bash
# shellcheck disable=SC2016 # assertions are single-quoted on purpose: ok() evals them
# Tests for devhost.sh, run against a fake caddy. Set REAL_CADDY to a caddy
# binary to also check that the generated Caddyfile is valid.
set -uo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
devhost="$root/devhost.sh"
pass=0
fail=0

setup() {
    tmp=$(mktemp -d)
    export DEVHOST_DIR="$tmp/state" FAKE_DIR="$tmp"
    unset FAKE_RELOAD_ERROR FAKE_START_ERROR DEVHOST_ADMIN
    mkdir -p "$tmp/bin"
    ln -s "$root/tests/fake-caddy" "$tmp/bin/caddy"
    PATH="$tmp/bin:$ORIG_PATH"
    : >"$tmp/calls"
}

run() {
    out=$("$devhost" "$@" 2>&1)
    rc=$?
}

ok() {
    if eval "$2"; then
        pass=$((pass + 1))
    else
        fail=$((fail + 1))
        printf 'FAIL: %s\n  rc=%s\n  output: %s\n' "$1" "$rc" "$out"
    fi
}

ORIG_PATH="$PATH"

# --- routes ---------------------------------------------------------------
setup
run app 3000
ok "add route" '[ $rc -eq 0 ] && [ "$(head -1 <<<"$out")" = "https://app.localhost -> localhost:3000" ]'
ok "first add starts caddy" 'grep -q "^start " "$tmp/calls"'
ok "caddyfile has own admin address" 'grep -q "admin localhost:2099" "$DEVHOST_DIR/Caddyfile"'
ok "caddyfile skips automatic trust" 'grep -q skip_install_trust "$DEVHOST_DIR/Caddyfile"'
ok "caddyfile has route" 'grep -q "reverse_proxy localhost:3000" "$DEVHOST_DIR/Caddyfile"'

: >"$tmp/calls"
run app 4000
ok "update reloads, not restarts" 'grep -q -- "--address localhost:2099" "$tmp/calls" && ! grep -q "^start " "$tmp/calls"'
ok "update replaces route" '[ "$(grep -c app.localhost "$DEVHOST_DIR/routes")" -eq 1 ] && grep -q 4000 "$DEVHOST_DIR/routes"'

run Sub.App 5173
ok "nested, lowercased name" '[ "$(head -1 <<<"$out")" = "https://sub.app.localhost -> localhost:5173" ]'

run
ok "list routes" '[ $rc -eq 0 ] && grep -q "app.localhost .*-> localhost:4000" <<<"$out" && grep -q sub.app.localhost <<<"$out"'

run add start 6000
ok "add allows command names" '[ $rc -eq 0 ] && [ "$(head -1 <<<"$out")" = "https://start.localhost -> localhost:6000" ]'

run rm sub.app
ok "remove route" '[ $rc -eq 0 ] && ! grep -q sub.app "$DEVHOST_DIR/routes"'
run rm nope
ok "remove missing route fails" '[ $rc -ne 0 ] && grep -q "no such route" <<<"$out"'

run rm app
run rm start
ok "removing last route stops caddy" '[ ! -f "$tmp/running" ] && grep -q "^stop --address localhost:2099" "$tmp/calls"'

# --- targets --------------------------------------------------------------
setup
for t in 127.0.0.1:8080 "[::1]:8080" http://localhost:8080 https://example.test:8443 my_host:80; do
    run x "$t"
    ok "accepts target $t" '[ $rc -eq 0 ] && grep -qF -- "-> $t" <<<"$out"'
done
for t in 0 65536 99999 abc "localhost:" ":80" "a b:80" "{x}:80" "localhost:80/path" "ftp://h:80"; do
    run x "$t"
    ok "rejects target '$t'" '[ $rc -ne 0 ] && grep -q "invalid" <<<"$out"'
done
ok "rejected targets are not saved" '! grep -q "{" "$DEVHOST_DIR/routes"'

# --- argument checks ------------------------------------------------------
setup
for cmd in start stop trust; do
    run "$cmd" 3000
    ok "$cmd rejects extra args" '[ $rc -ne 0 ] && grep -q "takes no arguments" <<<"$out"'
done
run app
ok "name without target fails" '[ $rc -ne 0 ] && grep -q usage <<<"$out"'
run start
ok "start with no routes fails" '[ $rc -ne 0 ] && grep -q "no routes" <<<"$out"'
run --help
ok "help lists commands" '[ $rc -eq 0 ] && grep -q "devhost add" <<<"$out" && grep -q "devhost env" <<<"$out" && ! grep -q "set -e" <<<"$out"'
for cmd in untrust ca env; do
    run "$cmd" x
    ok "$cmd rejects extra args" '[ $rc -ne 0 ] && grep -q "takes no arguments" <<<"$out"'
done

# --- caddy interaction ----------------------------------------------------
setup
run app 3000
run trust
ok "trust uses own admin address" '[ $rc -eq 0 ] && grep -q "^trust --address localhost:2099" "$tmp/calls"'

run stop
ok "stop uses own admin address" '[ $rc -eq 0 ] && [ ! -f "$tmp/running" ] && grep -q "^stop --address localhost:2099" "$tmp/calls"'

DEVHOST_ADMIN=localhost:2500 run start
ok "DEVHOST_ADMIN is honoured" 'grep -q "admin localhost:2500" "$DEVHOST_DIR/Caddyfile"'

: >"$tmp/calls"
FAKE_RELOAD_ERROR="adapting config: bad directive" run api 8080
ok "reload error is reported, not masked" '[ $rc -ne 0 ] && grep -q "bad directive" <<<"$out" && grep -q "failed to reload" <<<"$out"'
ok "reload error does not fall back to start" '! grep -q "^start " "$tmp/calls"'

setup
FAKE_START_ERROR="listen tcp :443: bind: address already in use" run app 3000
ok "start error is reported" '[ $rc -ne 0 ] && grep -q "address already in use" <<<"$out" && grep -q "failed to start" <<<"$out"'

# --- certificates ---------------------------------------------------------
root_crt() { echo "$FAKE_DIR/data/pki/authorities/local/root.crt"; }

setup
run app 3000
ok "untrusted route add prints hint" 'grep -q "run .devhost trust." <<<"$out"'
run start
ok "start prints hint too" 'grep -q "run .devhost trust." <<<"$out"'
run trust
ok "trust with routes" '[ $rc -eq 0 ] && grep -q "^trust --address localhost:2099" "$tmp/calls" && [ -f "$tmp/running" ]'
run api 8080
ok "no hint once trusted" '[ $rc -eq 0 ] && ! grep -q "devhost trust" <<<"$out"'
echo "NEW ROOT" >"$(root_crt)"
run start
ok "hint returns when root changes" 'grep -q "run .devhost trust." <<<"$out"'

setup
run trust
ok "trust works with no routes" '[ $rc -eq 0 ] && grep -q trusted <<<"$out" && [ -s "$(root_crt)" ]'
ok "temporary instance has no sites" '! grep -q localhost\ \{ "$tmp/started-config" && grep -q "pki" "$tmp/started-config"'
ok "temporary instance is stopped" '[ ! -f "$tmp/running" ] && [ ! -e "$DEVHOST_DIR/.Caddyfile.ca" ]'
run app 3000
ok "trust before routes counts" '! grep -q "devhost trust" <<<"$out"'

setup
run ca
ok "ca creates CA and prints path" '[ $rc -eq 0 ] && [ "$out" = "$(root_crt)" ] && [ -s "$out" ] && [ ! -f "$tmp/running" ]'
: >"$tmp/calls"
run ca
ok "ca reuses existing CA" '[ "$out" = "$(root_crt)" ] && ! grep -q "^start" "$tmp/calls"'

run untrust
ok "untrust uses cert file" '[ $rc -eq 0 ] && grep -qF "untrust --cert $(root_crt)" "$tmp/calls" && [ ! -f "$DEVHOST_DIR/trusted" ]'
rm -rf "$FAKE_DIR/data"
run untrust
ok "untrust without CA fails" '[ $rc -ne 0 ] && grep -q "no root CA" <<<"$out"'

setup
envout=$("$devhost" env 2>/dev/null); rc=$?; out="$envout"
ok "env succeeds" '[ $rc -eq 0 ]'
ok "env exports node var" 'grep -qF "export NODE_EXTRA_CA_CERTS='"'"'$(root_crt)'"'"'" <<<"$out"'
if [ -s /etc/ssl/cert.pem ] || [ -s /etc/ssl/certs/ca-certificates.crt ]; then
    ok "env exports bundle vars" 'grep -q "^export SSL_CERT_FILE=" <<<"$out" && grep -q "^export REQUESTS_CA_BUNDLE=" <<<"$out" && grep -q "^export CURL_CA_BUNDLE=" <<<"$out"'
    ok "bundle has system CAs and root" '[ "$(grep -c "BEGIN CERTIFICATE" "$DEVHOST_DIR/ca-bundle.pem")" -gt 10 ] && grep -q "FAKE ROOT" "$DEVHOST_DIR/ca-bundle.pem"'
fi
ok "env output is evaluable" '(eval "$out" && [ -n "$NODE_EXTRA_CA_CERTS" ])'
mkdir -p "$tmp/q'uote"
ok "shell quoting survives quotes" 'out=$(FAKE_DIR="$tmp/q'"'"'uote" "$devhost" env 2>/dev/null) && (eval "$out" && [ -s "$NODE_EXTRA_CA_CERTS" ])'

# --- optional: validate generated Caddyfile with real caddy ---------------
if [ -n "${REAL_CADDY:-}" ]; then
    setup
    run app 3000
    run api "[::1]:8080"
    run web http://127.0.0.1:5173
    if adapt=$("$REAL_CADDY" adapt --config "$DEVHOST_DIR/Caddyfile" --adapter caddyfile 2>&1); then
        out="$adapt"; rc=0
    else
        out="$adapt"; rc=1
    fi
    ok "real caddy accepts Caddyfile" '[ $rc -eq 0 ] && ! grep -q "not formatted" <<<"$out"'

    # Real caddy, isolated data dir, no routes: creates a CA without binding
    # ports 80/443 and stops the temporary instance again.
    setup
    PATH="$(dirname "$REAL_CADDY"):$ORIG_PATH"
    export XDG_DATA_HOME="$tmp/xdg" DEVHOST_ADMIN=localhost:2097
    run ca
    ok "real caddy: ca creates root" '[ $rc -eq 0 ] && [ "$out" = "$tmp/xdg/caddy/pki/authorities/local/root.crt" ] && grep -q "BEGIN CERTIFICATE" "$out"'
    ok "real caddy: temporary instance stopped" '! curl -s "http://localhost:2097/config/" >/dev/null 2>&1'
    unset XDG_DATA_HOME DEVHOST_ADMIN
fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
