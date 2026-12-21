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
ok "add route" '[ $rc -eq 0 ] && [ "$out" = "https://app.localhost -> localhost:3000" ]'
ok "first add starts caddy" 'grep -q "^start " "$tmp/calls"'
ok "caddyfile has own admin address" 'grep -q "admin localhost:2099" "$DEVHOST_DIR/Caddyfile"'
ok "caddyfile skips automatic trust" 'grep -q skip_install_trust "$DEVHOST_DIR/Caddyfile"'
ok "caddyfile has route" 'grep -q "reverse_proxy localhost:3000" "$DEVHOST_DIR/Caddyfile"'

: >"$tmp/calls"
run app 4000
ok "update reloads, not restarts" 'grep -q -- "--address localhost:2099" "$tmp/calls" && ! grep -q "^start " "$tmp/calls"'
ok "update replaces route" '[ "$(grep -c app.localhost "$DEVHOST_DIR/routes")" -eq 1 ] && grep -q 4000 "$DEVHOST_DIR/routes"'

run Sub.App 5173
ok "nested, lowercased name" '[ "$out" = "https://sub.app.localhost -> localhost:5173" ]'

run
ok "list routes" '[ $rc -eq 0 ] && grep -q "app.localhost .*-> localhost:4000" <<<"$out" && grep -q sub.app.localhost <<<"$out"'

run add start 6000
ok "add allows command names" '[ $rc -eq 0 ] && [ "$out" = "https://start.localhost -> localhost:6000" ]'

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
run trust
ok "trust with no routes fails" '[ $rc -ne 0 ] && grep -q "add a route first" <<<"$out"'
run --help
ok "help lists add" '[ $rc -eq 0 ] && grep -q "devhost add" <<<"$out"'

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
fi

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
