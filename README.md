# devhost

A tiny shell script for mapping `*.localhost` HTTPS domains to local ports
using [Caddy](https://caddyserver.com/).

No `/etc/hosts` edits, no `dnsmasq`, no manual `Caddyfile` editing. Just map a
name to a port and open `https://<name>.localhost`.

```
$ devhost app 3000
https://app.localhost -> localhost:3000

$ devhost api 8080
https://api.localhost -> localhost:8080

$ devhost
https://app.localhost                -> localhost:3000
https://api.localhost                -> localhost:8080
```

## Why simpler

- **One concept.** Map `*.localhost` domains to local ports with HTTPS.
- **One file, one dependency.** `devhost.sh`, plus `caddy`. No daemon wrapper,
  no build step, no config language to remember.
- **Zero DNS setup.** Modern OSes and browsers resolve `*.localhost` to
  `127.0.0.1` automatically (RFC 6761).

## Requirements

- `bash`
- [`caddy`](https://caddyserver.com/)

## Install

```sh
brew install midplane/tap/devhost
```

Or with a plain `curl`:

```sh
curl -fsSL https://raw.githubusercontent.com/midplane/devhost/main/devhost.sh -o ~/.local/bin/devhost
chmod +x ~/.local/bin/devhost
```

Install Caddy's local root CA once so browsers trust `*.localhost` certs:

```sh
devhost trust
```

Until you do, devhost reminds you after adding a route. For Firefox, install
NSS's `certutil` first (`brew install nss`), because Firefox keeps its own
certificate store.

## Usage

```
devhost                      # list active routes
devhost app 3000             # map https://app.localhost -> localhost:3000
devhost sub.app 5173         # nested subdomains work too
devhost api 127.0.0.1:8080   # explicit host:port upstream
devhost add start 4000       # use `add` for names that clash with a command
devhost rm api               # remove a route and reload Caddy
devhost start                # start Caddy with saved routes
devhost stop                 # stop Caddy
devhost trust                # trust Caddy's local root CA (one-time)
devhost untrust              # remove that trust again
devhost ca                   # print the root CA certificate's path
devhost env                  # print CA variables for Node, Python, curl...
```

Re-running `devhost app 4000` updates the existing route in place.

The upstream can be a port, `host:port`, `[ipv6]:port`, or any of those
prefixed with `http://` or `https://`.

## Configuration

Routes and the generated `Caddyfile` live in
`${XDG_STATE_HOME:-$HOME/.local/state}/devhost`. Set `DEVHOST_DIR` to move
them:

```sh
export DEVHOST_DIR=~/.devhost
```

devhost runs its own Caddy instance with its admin API on `localhost:2099`, so
it never touches another Caddy you run (which uses `localhost:2019` by
default). Set `DEVHOST_ADMIN` to use a different address.

Upgrading from a version before this change? That version used the default
admin address, so stop its instance once with `caddy stop`, then run
`devhost start`.

## Development

```sh
tests/test.sh                          # runs against a fake caddy
REAL_CADDY=$(command -v caddy) tests/test.sh   # also validates the Caddyfile
```

## Node / Python / CLI trust

Browsers use the system trust store, so `devhost trust` is enough for them.
Runtimes that ship their own CA list (Node.js, Python, curl and other
OpenSSL-based tools) need environment variables; `devhost env` prints them:

```sh
eval "$(devhost env)"   # bash / zsh
devhost env | source   # fish
```

`NODE_EXTRA_CA_CERTS` points at Caddy's root certificate. `SSL_CERT_FILE`,
`REQUESTS_CA_BUNDLE` and `CURL_CA_BUNDLE` replace the system list rather than
adding to it, so they point at a bundle of the system CAs plus Caddy's root,
written to devhost's state directory.

Caddy's output goes to `caddy.log` in the same directory.

## License

MIT.
