#!/usr/bin/env bash
# devhost — map *.localhost HTTPS domains to local ports via Caddy.
#
# Requires: caddy
# Usage:
#   devhost                      list active routes
#   devhost <name> <port|addr>   map https://<name>.localhost -> upstream
#   devhost add <name> <addr>    same, for names that clash with a command
#   devhost rm <name>            remove a route
#   devhost start                start Caddy with saved routes
#   devhost stop                 stop Caddy
#   devhost trust                trust Caddy's local root CA (one-time)
#   devhost untrust              remove that trust again
#   devhost ca                   print the root CA certificate's path
#   devhost env                  print CA variables for Node, Python, curl...
#                                  eval "$(devhost env)"
set -euo pipefail

state="${DEVHOST_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/devhost}"
routes="$state/routes"
caddyfile="$state/Caddyfile"
log="$state/caddy.log"
trusted="$state/trusted" # checksum of the root CA last trusted
# devhost runs its own Caddy instance on its own admin address, so it never
# reconfigures or stops a Caddy that something else is running.
admin="${DEVHOST_ADMIN:-localhost:2099}"

die() {
    echo "devhost: $*" >&2
    exit 1
}

need_caddy() {
    command -v caddy >/dev/null 2>&1 || die "caddy not found (brew install caddy)"
}

# Caddy logs JSON; keep only the error lines so failures are readable.
caddy_errors() {
    local errs
    errs=$(grep '"level":"error"' <<<"$1" || true)
    printf '%s\n' "${errs:-$1}" >&2
}

normalize_host() {
    local name="$1"
    name="${name#https://}"
    name="${name#http://}"
    name="${name%%/*}"
    name="${name%.localhost}"
    name=$(tr '[:upper:]' '[:lower:]' <<<"$name" |
        sed -E 's/[^a-z0-9.-]+/-/g; s/\.+/./g; s/^[.-]+|[.-]+$//g')
    [ -n "$name" ] || die "invalid name: $1"
    printf '%s.localhost\n' "$name"
}

# Accepts PORT, HOST:PORT, [IPV6]:PORT, optionally prefixed with http(s)://.
normalize_target() {
    local re='^((https?://)?([A-Za-z0-9._-]+|\[[0-9A-Fa-f:.]+\]):)?([0-9]{1,5})$'
    [[ "$1" =~ $re ]] || die "invalid port or address: $1"
    local port=$((10#${BASH_REMATCH[4]}))
    [ "$port" -ge 1 ] && [ "$port" -le 65535 ] || die "invalid port: $port"
    if [ -n "${BASH_REMATCH[1]}" ]; then
        printf '%s%s\n' "${BASH_REMATCH[1]}" "$port"
    else
        printf 'localhost:%s\n' "$port"
    fi
}

globals() {
    printf '{\n\tadmin %s\n\tskip_install_trust\n\tpki {\n\t\tca local\n\t}\n}\n' "$admin"
}

render() {
    local host target
    mkdir -p "$state"
    {
        globals
        if [ -f "$routes" ]; then
            while read -r host target; do
                [ -n "$host" ] || continue
                printf '\n%s {\n\ttls internal\n\treverse_proxy %s\n}\n' "$host" "$target"
            done <"$routes"
        fi
    } >"$caddyfile"
}

stop_caddy() {
    caddy stop --address "$admin" >/dev/null 2>&1 || true
}

start_caddy() {
    # The background process caddy start leaves behind inherits its output,
    # so capturing that with $(...) would wait forever: log to a file instead.
    if ! caddy start --config "$1" --adapter caddyfile >"$log" 2>&1; then
        caddy_errors "$(cat "$log")"
        die "failed to start caddy (log: $log)"
    fi
}

sync_caddy() {
    need_caddy
    render
    if [ ! -s "$routes" ]; then
        stop_caddy
        return
    fi
    local out
    if out=$(caddy reload --config "$caddyfile" --adapter caddyfile --address "$admin" 2>&1); then
        return
    fi
    # Anything other than "not running" is a real error: report it.
    if ! grep -q 'connection refused' <<<"$out"; then
        caddy_errors "$out"
        die "failed to reload caddy"
    fi
    start_caddy "$caddyfile"
}

# Run "$@" while devhost's Caddy is up, so its CA exists and the admin API
# can serve it. With no routes, a temporary instance without sites is used:
# it binds no ports besides the admin API.
with_caddy() {
    need_caddy
    if [ -s "$routes" ]; then
        sync_caddy
        "$@"
        return
    fi
    mkdir -p "$state"
    globals >"$state/.Caddyfile.ca"
    start_caddy "$state/.Caddyfile.ca"
    trap 'stop_caddy; rm -f "$state/.Caddyfile.ca"' EXIT
    "$@"
}

root_cert() {
    local dir
    dir=$(caddy environ | sed -n 's/^caddy\.AppDataDir=//p')
    [ -n "$dir" ] || die "could not find caddy's data directory"
    printf '%s/pki/authorities/local/root.crt\n' "$dir"
}

wait_ca() {
    local root i
    root=$(root_cert)
    for ((i = 0; i < 50; i++)); do
        [ -s "$root" ] && return
        sleep 0.1
    done
    die "caddy did not create its root CA at $root (log: $log)"
}

# Print the root CA's path, creating the CA first if needed.
ensure_ca() {
    need_caddy
    local root
    root=$(root_cert)
    [ -s "$root" ] || (with_caddy wait_ca)
    printf '%s\n' "$root"
}

trust_ca() {
    local root
    wait_ca
    root=$(root_cert)
    caddy trust --address "$admin"
    cksum <"$root" >"$trusted"
}

untrust_ca() {
    need_caddy
    local root
    root=$(root_cert)
    [ -s "$root" ] || die "no root CA to untrust at $root"
    caddy untrust --cert "$root"
    rm -f "$trusted"
}

trust_hint() {
    local root
    root=$(root_cert)
    if [ -s "$root" ] && [ -f "$trusted" ] && [ "$(cksum <"$root")" = "$(cat "$trusted")" ]; then
        return
    fi
    echo "devhost: certificates are not trusted yet; run 'devhost trust' to remove browser warnings" >&2
}

system_bundle() {
    local f
    for f in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt \
        /etc/ssl/cert.pem /etc/ssl/ca-bundle.pem; do
        if [ -s "$f" ]; then
            printf '%s\n' "$f"
            return
        fi
    done
    return 1
}

shell_quote() {
    local q="'\\''"
    printf "'%s'" "${1//\'/$q}"
}

# NODE_EXTRA_CA_CERTS adds to Node's CAs. The others replace the system list,
# so they point at a bundle of the system CAs plus Caddy's root.
print_env() {
    local root sys bundle var
    root=$(ensure_ca)
    printf 'export NODE_EXTRA_CA_CERTS=%s\n' "$(shell_quote "$root")"
    if ! sys=$(system_bundle); then
        echo "devhost: no system CA bundle found; only NODE_EXTRA_CA_CERTS is set" >&2
        return
    fi
    bundle="$state/ca-bundle.pem"
    cat "$sys" "$root" >"$bundle"
    for var in SSL_CERT_FILE REQUESTS_CA_BUNDLE CURL_CA_BUNDLE; do
        printf 'export %s=%s\n' "$var" "$(shell_quote "$bundle")"
    done
}

list_routes() {
    local host target
    if [ ! -s "$routes" ]; then
        echo "no routes (try: devhost app 3000)"
        return
    fi
    while read -r host target; do
        [ -n "$host" ] || continue
        printf 'https://%-28s -> %s\n' "$host" "$target"
    done <"$routes"
}

set_route() {
    local host target tmp
    host=$(normalize_host "$1")
    target=$(normalize_target "$2")
    mkdir -p "$state"
    touch "$routes"
    tmp=$(mktemp "$state/.routes.XXXXXX")
    awk -v h="$host" '$1 != h' "$routes" >"$tmp"
    printf '%s %s\n' "$host" "$target" >>"$tmp"
    mv "$tmp" "$routes"
    sync_caddy
    printf 'https://%s -> %s\n' "$host" "$target"
    trust_hint
}

rm_route() {
    local host tmp
    host=$(normalize_host "$1")
    [ -f "$routes" ] || die "no such route: $host"
    awk -v h="$host" '$1 == h { found = 1 } END { exit !found }' "$routes" ||
        die "no such route: $host"
    tmp=$(mktemp "$state/.routes.XXXXXX")
    awk -v h="$host" '$1 != h' "$routes" >"$tmp"
    mv "$tmp" "$routes"
    sync_caddy
    printf 'removed %s\n' "$host"
}

no_args() {
    [ $# -eq 1 ] || die "usage: devhost $1 (takes no arguments)"
}

case "${1:-}" in
    "")
        list_routes
        ;;
    add)
        [ $# -eq 3 ] || die "usage: devhost add <name> <port|addr>"
        set_route "$2" "$3"
        ;;
    rm | remove)
        [ $# -eq 2 ] || die "usage: devhost rm <name>"
        rm_route "$2"
        ;;
    start)
        no_args "$@"
        [ -s "$routes" ] || die "no routes to start (try: devhost app 3000)"
        sync_caddy
        list_routes
        trust_hint
        ;;
    stop)
        no_args "$@"
        need_caddy
        stop_caddy
        ;;
    trust)
        no_args "$@"
        with_caddy trust_ca
        ;;
    untrust)
        no_args "$@"
        untrust_ca
        ;;
    ca)
        no_args "$@"
        ensure_ca
        ;;
    env)
        no_args "$@"
        print_env
        ;;
    -h | --help | help)
        awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"
        ;;
    *)
        [ $# -eq 2 ] || die "usage: devhost <name> <port|addr>"
        set_route "$1" "$2"
        ;;
esac
