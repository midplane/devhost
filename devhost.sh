#!/usr/bin/env bash
# devhost — map *.localhost HTTPS domains to local ports via Caddy.
#
# Requires: caddy
# Usage:
#   devhost                      list active routes
#   devhost <name> <port|addr>   map https://<name>.localhost -> upstream
#   devhost rm <name>            remove a route
#   devhost start                start Caddy with saved routes
#   devhost stop                 stop Caddy
#   devhost trust                trust Caddy's local root CA (one-time)
set -euo pipefail

state="${DEVHOST_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/devhost}"
routes="$state/routes"
caddyfile="$state/Caddyfile"

die() {
    echo "devhost: $*" >&2
    exit 1
}

need_caddy() {
    command -v caddy >/dev/null 2>&1 || die "caddy not found (brew install caddy)"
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

normalize_target() {
    case "$1" in
        *:*) printf '%s\n' "$1" ;;
        *[!0-9]* | "") die "invalid port or address: $1" ;;
        *) printf 'localhost:%s\n' "$1" ;;
    esac
}

render() {
    mkdir -p "$state"
    : >"$caddyfile"
    [ -f "$routes" ] || return 0
    while read -r host target; do
        [ -n "$host" ] || continue
        cat >>"$caddyfile" <<EOF
$host {
    tls internal
    reverse_proxy $target
}
EOF
    done <"$routes"
}

sync_caddy() {
    need_caddy
    render
    if [ ! -s "$routes" ]; then
        caddy stop >/dev/null 2>&1 || true
        return
    fi
    if ! caddy reload --config "$caddyfile" --adapter caddyfile >/dev/null 2>&1; then
        caddy start --config "$caddyfile" --adapter caddyfile >/dev/null 2>&1 ||
            die "failed to start caddy (is port 80/443 in use?)"
    fi
}

list_routes() {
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

case "${1:-}" in
    "")
        list_routes
        ;;
    rm | remove)
        [ $# -eq 2 ] || die "usage: devhost rm <name>"
        rm_route "$2"
        ;;
    start)
        [ -s "$routes" ] || die "no routes to start (try: devhost app 3000)"
        sync_caddy
        list_routes
        ;;
    stop)
        need_caddy
        caddy stop >/dev/null 2>&1 || true
        ;;
    trust)
        need_caddy
        caddy trust
        ;;
    -h | --help | help)
        sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'
        ;;
    *)
        [ $# -eq 2 ] || die "usage: devhost <name> <port|addr>"
        set_route "$1" "$2"
        ;;
esac
