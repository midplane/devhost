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
set -euo pipefail

state="${DEVHOST_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/devhost}"
routes="$state/routes"
caddyfile="$state/Caddyfile"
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

render() {
    local host target
    mkdir -p "$state"
    {
        printf '{\n\tadmin %s\n\tskip_install_trust\n}\n' "$admin"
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
    if ! out=$(caddy start --config "$caddyfile" --adapter caddyfile 2>&1); then
        caddy_errors "$out"
        die "failed to start caddy"
    fi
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
        ;;
    stop)
        no_args "$@"
        need_caddy
        stop_caddy
        ;;
    trust)
        no_args "$@"
        # caddy trust fetches the root CA from the running instance.
        [ -s "$routes" ] || die "add a route first (try: devhost app 3000)"
        sync_caddy
        caddy trust --address "$admin"
        ;;
    -h | --help | help)
        sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
        ;;
    *)
        [ $# -eq 2 ] || die "usage: devhost <name> <port|addr>"
        set_route "$1" "$2"
        ;;
esac
