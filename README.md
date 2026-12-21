# devhost

devhost gives each app on your machine its own HTTPS address, like
`https://app.localhost`, backed by [Caddy](https://caddyserver.com/).

```
$ devhost app 3000
https://app.localhost -> localhost:3000

$ devhost api 8080
https://api.localhost -> localhost:8080

$ devhost
https://app.localhost                -> localhost:3000
https://api.localhost                -> localhost:8080
```

Browsers and operating systems resolve `*.localhost` to your own machine
([RFC 6761](https://www.rfc-editor.org/rfc/rfc6761)), so you don't need to edit
`/etc/hosts` or run a DNS server. devhost writes the Caddy configuration for
you and issues certificates from a local certificate authority.

devhost is a single Bash script. Its only dependency is Caddy.

## Install

Install with Homebrew:

```sh
brew install midplane/tap/devhost
```

To install without Homebrew, download the script and make it executable. You
also need [Caddy](https://caddyserver.com/docs/install).

```sh
curl -fsSL https://raw.githubusercontent.com/midplane/devhost/main/devhost.sh -o ~/.local/bin/devhost
chmod +x ~/.local/bin/devhost
```

## Trust local certificates

Run this once so your browser accepts devhost's certificates:

```sh
devhost trust
```

devhost reminds you after you add a route if you haven't done this yet.

Firefox keeps its own certificate store. To include it, install NSS before you
run `devhost trust`:

```sh
brew install nss
```

### Node.js, Python, and curl

Node.js, Python, curl, and other tools built on OpenSSL often ship their own
list of trusted certificates instead of using your system's. For these tools,
set the environment variables that `devhost env` prints:

```sh
eval "$(devhost env)"   # bash, zsh
devhost env | source    # fish
```

`NODE_EXTRA_CA_CERTS` adds devhost's root certificate to the certificates Node.js
already trusts. `SSL_CERT_FILE`, `REQUESTS_CA_BUNDLE`, and `CURL_CA_BUNDLE`
replace the default list rather than extend it, so devhost points them at a
bundle that contains your system's certificates and its own.

## Usage

```
devhost                      # list routes
devhost app 3000             # map https://app.localhost to localhost:3000
devhost sub.app 5173         # map a nested subdomain
devhost api 127.0.0.1:8080   # map to a specific host and port
devhost add start 4000       # map a name that matches a devhost command
devhost rm api               # remove a route
devhost start                # start Caddy with your saved routes
devhost stop                 # stop Caddy
devhost trust                # trust devhost's root certificate
devhost untrust              # stop trusting it
devhost ca                   # print the root certificate's path
devhost env                  # print certificate variables for Node.js, Python, and curl
```

To change a route's port, map the name again. `devhost app 4000` replaces the
existing route for `app`.

A target can be a port, `host:port`, or `[ipv6]:port`, with an optional
`http://` or `https://` prefix.

## Configuration

devhost stores routes, the generated `Caddyfile`, and `caddy.log` in
`${XDG_STATE_HOME:-$HOME/.local/state}/devhost`. To use another directory, set
`DEVHOST_DIR`:

```sh
export DEVHOST_DIR=~/.devhost
```

devhost runs its own Caddy instance, with Caddy's admin API on
`localhost:2099`. Other Caddy instances use `localhost:2019` by default, so
devhost doesn't change or stop them. To use a different address, set
`DEVHOST_ADMIN`.

### Upgrade from the initial release

The initial release ran Caddy on the default admin address. Stop that instance
once, then start devhost again:

```sh
caddy stop
devhost start
```

## Development

Run the tests against a stand-in for Caddy:

```sh
tests/test.sh
```

To also check the generated configuration with a real Caddy binary, set
`REAL_CADDY`:

```sh
REAL_CADDY=$(command -v caddy) tests/test.sh
```

## License

MIT
