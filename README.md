# omnyshell

[![pub package](https://img.shields.io/pub/v/omnyshell.svg?logo=dart&logoColor=00b9fc)](https://pub.dev/packages/omnyshell)
[![Null Safety](https://img.shields.io/badge/null-safety-brightgreen)](https://dart.dev/null-safety)
[![Dart CI](https://github.com/OmnyGrid/omnyshell/actions/workflows/dart.yml/badge.svg?branch=master)](https://github.com/OmnyGrid/omnyshell/actions/workflows/dart.yml)
[![codecov](https://codecov.io/gh/OmnyGrid/omnyshell/branch/master/graph/badge.svg)](https://codecov.io/gh/OmnyGrid/omnyshell)
[![GitHub Tag](https://img.shields.io/github/v/tag/OmnyGrid/omnyshell?logo=git&logoColor=white)](https://github.com/OmnyGrid/omnyshell/releases)
[![New Commits](https://img.shields.io/github/commits-since/OmnyGrid/omnyshell/latest?logo=git&logoColor=white)](https://github.com/OmnyGrid/omnyshell/network)
[![Last Commits](https://img.shields.io/github/last-commit/OmnyGrid/omnyshell?logo=git&logoColor=white)](https://github.com/OmnyGrid/omnyshell/commits/master)
[![Pull Requests](https://img.shields.io/github/issues-pr/OmnyGrid/omnyshell?logo=github&logoColor=white)](https://github.com/OmnyGrid/omnyshell/pulls)
[![Code size](https://img.shields.io/github/languages/code-size/OmnyGrid/omnyshell?logo=github&logoColor=white)](https://github.com/OmnyGrid/omnyshell)
[![License](https://img.shields.io/github/license/OmnyGrid/omnyshell?logo=open-source-initiative&logoColor=green)](https://github.com/OmnyGrid/omnyshell/blob/master/LICENSE)

A **secure, Hub-centric remote shell platform** written in **pure Dart**.
Inspired by SSH, but instead of connecting to a `host:port` you connect to a
**Hub** by **node identity**. The Hub discovers nodes, authenticates and
authorizes principals, and brokers an encrypted session to the right node —
which may be behind NAT, since nodes dial the Hub outbound.

```text
Traditional SSH        OmnyShell
Client ──► Host:Port    Client ──► Hub ──► Node
```

```sh
omnyshell connect worker-prod-01
omnyshell exec database-server "uname -a"
```

All transport is **WebSocket-on-TLS (`wss`)** — there is **no plaintext or raw
TCP mode**. Authentication is pluggable (Ed25519 public keys or bearer tokens),
authorization is enforced by the Hub, and the whole platform is available as
**first-class Dart APIs**, the **`omnyshell` CLI**, and a browser-based
**[web client / PWA][omnyshell_web]**.

The CLI can also run **fully locally** — `omnyshell local` opens the same rich
interactive terminal (line editor, history, TAB completion, `:ai`) on your own
machine, with no Hub or Node, and `omnyshell ide [path]` opens the full-screen
terminal IDE straight on a local directory.

It also has a built-in, **provider-agnostic AI agent**: type `:ai <prompt>` in a
session and an agent (Anthropic, OpenAI or Gemini, with your own API key)
investigates the node, plans, and runs the commands needed to accomplish a
natural-language goal — gated by `command_shield` and running right inside the
live shell.

## API Documentation

See the [API Documentation][api_doc] for the full list of classes and APIs.

[api_doc]: https://pub.dev/documentation/omnyshell/latest/

## Web client (PWA)

OmnyShell also ships a browser-based client — **[omnyshell_web][omnyshell_web]** —
an installable Progressive Web App that connects to a Hub over the same `wss`
protocol and gives you the interactive terminal, local `:commands` and the `:ai`
agent from any browser. Try it live:

- **App:** <https://omnygrid.github.io/omnyshell_web/>
- **Source:** <https://github.com/OmnyGrid/omnyshell_web>

It is built on this package's client core (the `omnyshell_client_web.dart` barrel,
which compiles to JavaScript), so the protocol, interactive controller and AI
agent are shared with the CLI.

[omnyshell_web]: https://github.com/OmnyGrid/omnyshell_web

## Features

- **AI agent.** A provider-agnostic `:ai <prompt>` command drives an AI agent
  that investigates the connected node, plans, and runs commands to accomplish a
  natural-language goal — right inside the live shell session, sharing its PTY,
  cwd, env and cached sudo. Bring your own key for **Anthropic**, **OpenAI** or
  **Gemini**; pick `standard` (confirm each command), `plan` (approve a multi-step
  plan) or `auto` (autonomous). Every command is scored by
  [`command_shield`][command_shield] first, so DENY/critical commands are blocked
  in every mode. The agent core is pure Dart and exported from the web barrel, so
  a browser client can drive it too.
- **Hub-centric.** Connect by node identity, not by network location. The Hub is
  service discovery, authentication, authorization, session broker and tunnel
  coordinator in one.
- **Secure by default.** Every connection is WebSocket-on-TLS. There is no
  insecure mode. Login is replay-resistant (the Hub challenges each connection
  with a single-use nonce that public-key clients must sign).
- **Pluggable authentication.** `Authenticator` contract with
  `PublicKeyAuthenticator` (Ed25519, `authorized_keys`-style) and
  `TokenAuthenticator` (bearer), or compose both.
- **Persisted login.** `omnyshell login` authenticates to a Hub once and saves
  the session to `~/.omnyshell/credentials.json` (mode `600`), so every other
  command runs without credential flags. Sessions are keyed by Hub URL with a
  remembered default, so you can switch between Hubs — `omnyshell login default
  <saved>` moves the default without re-entering credentials, `omnyshell login
  validate` re-checks a saved session against its Hub, and `omnyshell logout`
  clears one or all of them.
- **Role-based authorization.** The Hub authorizes every session open; the
  bundled `RoleBasedAuthorizer` fails closed.
- **NAT-friendly tunnels.** Nodes dial the Hub outbound and hold a persistent
  connection; the Hub multiplexes sessions over it and relays bytes.
- **Real-time interactive shells & exec.** Streaming stdin/stdout/stderr, exit
  code propagation, terminal resize and interrupt signals, plus an extensible
  local `:command` system. The `connect` prompt is a full line editor with
  persistent per-node history, prefix-aware history search, and `ssh`-style TAB
  completion of commands and remote paths.
- **Local shell (no Hub).** `omnyshell local` runs the same interactive terminal
  on the local machine — line editor, history, TAB completion, prompt and the
  `:ai` agent — driving a real PTY directly, with no Hub, Node, protocol or TLS.
- **File transfer.** `:download` / `:upload` move files and directories over a
  separate parallel Hub connection, with GZip-compressed, resumable,
  SHA-256-verified streaming — and optional on-node `--gz`/`--zip`/`--tar.gz`
  archiving.
- **TCP tunnels / port forwarding.** Expose an internal TCP port — a connected
  node's, or your own machine's — on a public port of the Hub, so external
  clients reach e.g. a localhost HTTP server through `hub-host:PUBLIC_PORT`.
  Bytes ride the existing multiplexed `wss` connection (no extra plane); the Hub
  binds the public listener within an operator-configured range
  (`--tunnel-port-range 20000-20100`, fail-closed when unset) and authorizes each
  open with the same `RoleBasedAuthorizer`. Use `omnyshell tunnel open <node>
  <port>` (or `--local <port>`), the in-session `:tunnel <port>` command, and
  `omnyshell tunnel list` / `close`. With `--protocol http` the Hub adds
  `X-Forwarded-*` / `Forwarded` / `Via` and tunnel-context headers to every
  request, so the target sees the real client and whether it used HTTPS, and
  enforces reverse-proxy timeouts (`504`/`502`/`408`); `--cache` adds an
  in-memory, `Cache-Control`-respecting response cache on the Hub. Built on
  [`tcp_tunnel`][tcp_tunnel]'s `PortRange`.
- **Drive mounts (OmnyDrive).** `omnyshell drive` mounts a local directory — or a
  git repository — onto a path on a connected node and keeps the two in sync over
  the same `wss` transport. Built on [OmnyDrive][omnydrive]: content-addressed
  manifests, explicit conflict detection (never a silent merge), one-shot `sync`
  or live `watch`, and per-mount read-only/read-write control. Mount state
  persists in `~/.omnyshell/mounts.json`.
- **IDE mode (`omnyshell ide` / `:ide`).** A full-screen, IntelliJ/VS Code-style
  terminal IDE: a file-tree sidebar, tabs of open files, per-extension syntax
  highlighting (Dart, YAML, JSON, Markdown), a git-change gutter, and a built-in
  editor with `Ctrl-S` save. The mouse wheel / trackpad scrolls the pane under
  the pointer; a click focuses a pane, selects a tree entry (double-click
  opens it), switches tab or places the caret (while the IDE is open, hold Shift —
  Option/Fn on macOS — to select text with a drag or to middle-click paste). Open it standalone on a directory with `omnyshell
  ide [path]`, or as `:ide` inside a session. Operates on the local filesystem
  (the synced OmnyDrive workspace), so it is instant; built on a self-contained,
  dependency-free TUI engine. Works in both `connect` and `local` modes.
- **Reliable.** Heartbeats with a Clock-driven watchdog, automatic node
  reconnect with exponential backoff, and end-to-end backpressure.
- **Observable.** Structured audit log, hub metrics, and a discovery API.
- **Three first-class APIs + a CLI.** Embed a Hub, a Node or a Client, or run
  the `omnyshell` binary — all built on the same shared core.
- **Browser client / PWA.** The client core also compiles to JavaScript, so the
  [omnyshell_web][omnyshell_web] Progressive Web App drives the same protocol,
  interactive terminal and `:ai` agent from any browser.
- **Tested.** Unit, integration and end-to-end coverage over real `wss`
  loopback connections.

## Architecture

```text
                OmnyShell Core (protocol + domain)
                          │
        ┌─────────────────┼─────────────────┐
        │                 │                 │
     Hub API           Node API          Client API
        │                 │                 │
        └─────────────────┼─────────────────┘
                          │
                         CLI
```

Clients and nodes both speak one multiplexed protocol over a single `wss`
connection. Control messages travel as JSON on WebSocket **text** frames; stream
data (stdin/stdout/stderr) travels as binary frames behind a compact 10-byte
header — SSH-channel-style multiplexing. The Hub relays a session by rewriting
the channel id between the client and node ends, never inspecting the bytes.

```text
lib/
├── omnyshell.dart          # shared protocol + domain contracts
├── omnyshell_hub.dart      # Hub composition root
├── omnyshell_node.dart     # Node runtime
├── omnyshell_client.dart   # Client SDK
└── src/
    ├── domain/             # value objects, entities, auth & backend contracts
    ├── protocol/           # frames, control messages, codec, channels, mux
    ├── infrastructure/     # wss transport, process backend, authenticators
    ├── application/        # node runtime, hub broker, client runtime, CLI logic
    └── shared/             # errors, clock, id/bytes helpers, JSON helpers
```

## Getting started

### Install the CLI

One command installs `omnyshell` with everything it needs (the Dart SDK when
missing or too old, git/openssl/`script`, and your `PATH`):

**Linux, macOS, WSL** (with curl):

```sh
curl -fsSL https://raw.githubusercontent.com/OmnyGrid/omnyshell/master/install.sh | sh
```

or with wget:

```sh
wget -qO- https://raw.githubusercontent.com/OmnyGrid/omnyshell/master/install.sh | sh
```

No curl? macOS and Windows 10+ already ship it. On Linux, install it with
your package manager, then run the command above.

Debian / Ubuntu:

```sh
sudo apt-get update && sudo apt-get install -y curl
```

Fedora / RHEL / CentOS:

```sh
sudo dnf install -y curl
```

Arch / Manjaro:

```sh
sudo pacman -S --needed curl
```

openSUSE:

```sh
sudo zypper install -y curl
```

**Windows** (PowerShell):

```powershell
irm https://raw.githubusercontent.com/OmnyGrid/omnyshell/master/install.ps1 | iex
```

See [install.md](install.md) for `cmd.exe`, pinning a version, the installer
options (`--no-tools`, `--dry-run`, `--uninstall`, …) and a manual install.

### Update

```sh
omnyshell update            # latest version, and the hub/node services
omnyshell update --check    # only report what is installed and what is new
omnyshell update --to 1.64.0
```

`update` works out how omnyshell was installed — `dart install` or
`dart pub global activate`, and from where (pub.dev, another repository, git, a
local path) — and updates it the same way. Then it refreshes each installed
`hub`/`node` service, so the service runs the new version. A service that was
running is restarted; one that was stopped stays stopped.

- **System services need administrator rights.** Unless `update` already runs
  as root/Administrator, it asks for them: `sudo` prompts for your password on
  Linux and macOS, and Windows shows its UAC prompt. With `--no-elevate`, or
  where it cannot ask (no terminal, or a remote session on Windows, where the
  prompt would show on the machine's own screen), it prints the command to run
  as administrator. Do not run `sudo omnyshell update` yourself: that would
  update your installation as root.
- **Run inside a node's own session** (`omnyshell connect` to the machine being
  updated), the services are refreshed by a detached process, since restarting
  the node ends the session. Reconnect after a few seconds; progress is logged
  to `~/.omnyshell/update.log`.
- An omnyshell run from a source checkout (`dart run`) or built by hand is not
  an installation `update` can change; it says so and changes nothing.

### Use it as a library

```yaml
dependencies:
  omnyshell: ^1.60.0
```

OmnyShell uses `dart:io` for TLS, sockets and process execution, so it runs on
any non-web Dart target. A TLS server certificate is required to run a Hub.

## Usage

### Local development quick start

The Hub needs a TLS certificate and key (there is no plaintext mode). For local
use, generate a throwaway dev CA + server certificate and start a Hub:

```sh
omnyshell cert gen               # writes certs/{ca,server}.{crt,key} (built-in)
./run-hub.sh                     # generates certs if missing, then starts the Hub
```

`omnyshell cert gen` builds a local CA and a Hub server certificate signed by it
(`--out` directory, `--host` to add SAN entries, `--force` to regenerate). It is
the built-in equivalent of the `tool/gen-dev-certs.sh` script (which remains for
repo checkouts); both shell out to `openssl`.

`run-hub.sh` starts a Hub on `wss://127.0.0.1:8443` with two demo grants
(`alice:s3cr3t:admin` and `noded:nodetok:node`). In other shells, attach a node
and run a command — pass `--ca certs/ca.crt` so the dev certificate is trusted:

```sh
dart run bin/omnyshell.dart node start --hub wss://127.0.0.1:8443 \
  --id local-01 --label allow-roles=admin \
  --principal noded --token nodetok --ca certs/ca.crt

dart run bin/omnyshell.dart exec local-01 "uname -a" --hub wss://127.0.0.1:8443 \
  --principal alice --token s3cr3t --ca certs/ca.crt

dart run bin/omnyshell.dart connect local-01 --hub wss://127.0.0.1:8443 \
  --principal alice --token s3cr3t --ca certs/ca.crt
```

> **Why a CA, not a bare self-signed cert?** A self-signed *leaf* certificate
> used as its own trust anchor is rejected by Dart's TLS stack when a client
> verifies it. `tool/gen-dev-certs.sh` therefore creates a small local CA and a
> server certificate signed by it (with the `keyCertSign`/`serverAuth` usages
> Dart requires). Clients trust the CA via `--ca certs/ca.crt`. For production,
> use a certificate from a real CA.
>
> **`--ca` tolerates hostname mismatches.** The Hub certificate is verified
> against the pinned CA, but the hostname/SAN check is skipped — so a dev hub
> reached by an IP or an alias not listed in the certificate's SANs still
> verifies (the connection is rejected if the certificate isn't issued by your
> CA). This means `--insecure-skip-verify` — which disables *all* verification
> and is vulnerable to MITM — is almost never needed; prefer `--ca`.

If you only need the Hub to **start** (e.g. for embedding tests), a single
self-signed certificate is enough, since the Hub only presents it:

```sh
openssl req -x509 -newkey rsa:2048 -nodes -keyout key.pem -out cert.pem -days 365 \
  -subj "/CN=localhost" -addext "subjectAltName=DNS:localhost,IP:127.0.0.1"
dart run bin/omnyshell.dart hub start --cert cert.pem --key key.pem \
  --grant-token "alice:s3cr3t:admin"
```

### Run a Hub

```sh
omnyshell hub start \
  --host 0.0.0.0 --port 8443 \
  --cert server.crt --key server.key \
  --grant-token "alice:s3cr3t:admin" \
  --authorized-keys ./authorized_keys
```

`authorized_keys` lines are `principal base64-ed25519-key role1,role2 Name`.

#### TLS from a certificate directory (`--tls-dir`)

Instead of `--cert`/`--key`, point the Hub at a directory holding `fullchain.pem`
+ `privkey.pem` (the Let's Encrypt layout) with `--tls-dir`:

```sh
omnyshell hub start \
  --tls-dir ~/.letsencrypt/sites.menuici.com \
  --tunnel-port-range 20000-20100 \
  --grant-token "alice:s3cr3t:admin"
```

`--tls-dir` is mutually exclusive with `--cert`/`--key`. The Hub re-checks the
files periodically and, when a renewal rewrites them, **rebinds the listener with
the new certificate without a restart** — established connections drain on the old
listener while new ones are served the renewed cert. Run the Hub on a hostname the
certificate covers (e.g. `wss://sites.menuici.com:8443`), since clients verify the
name.

When `--tls-dir` is set it also supplies sensible defaults for tunnels:

- `--tunnel-tls-dir` defaults to the same directory (so secure tunnels reuse the
  cert, hot-reloaded the same way), and
- `--tunnel-public-host` defaults to the certificate's DNS name (its SAN, falling
  back to the subject CN).

Pass either flag explicitly to override the derived value.

### Run a Node

```sh
omnyshell node start \
  --hub wss://hub.example.com:8443 \
  --id worker-prod-01 \
  --label env=prod \
  --principal node-account --token "$NODE_TOKEN" \
  --ca server.crt
```

Interactive sessions are served on a **real pseudo-terminal allocated by the
system `script(1)` utility** — no FFI and no native library to install. The
child shell gets a genuine tty at the client's requested geometry, so
full-screen programs such as `nano`, `vim` and `htop` work. Select the backend
with `--pty-backend`:

```sh
omnyshell node start --pty-backend script   # default: system script(1), no native lib
omnyshell node start --pty-backend none     # pipe-based shell, env-var geometry only
```

The `script` backend honours only the **initial** geometry — it cannot
propagate live resize (`SIGWINCH`) to the remote terminal. (A `native` FFI
backend with live-resize support exists but is currently disabled pending a
fix to an upstream crash.) On platforms where `script` is unavailable (e.g.
Windows), the node transparently falls back to a pipe-based shell and conveys
the initial geometry via the `TERM`/`COLUMNS`/`LINES` environment variables.

#### Node environment profile (`~/.omnyshell/profile.yaml`)

Sessions run the node's shell **non-interactively**, so no rc file (`.zshrc`,
`.bashrc`, …) is sourced and `$PATH` starts bare. The node instead applies an
env profile at `~/.omnyshell/profile.yaml` to every shell **and** exec session:

```yaml
# ~/.omnyshell/profile.yaml — managed by `omnyshell node`
env:
  PATH: "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
  EDITOR: vim          # add your own vars; they survive PATH sync
```

Values may reference others with `${VAR}` (expanded against the node's
environment, e.g. `PATH: "/opt/bin:${PATH}"`).

On an **interactive** `node start`, the node derives `PATH` from your shell rc
(it runs your login+interactive shell and reads the resulting `PATH`) and, when
it differs from the stored profile, shows the change and asks before writing:

```
Detected PATH from your shell profile (~/.zshrc):
  + /opt/homebrew/bin
  + ~/.cargo/bin
Update ~/.omnyshell/profile.yaml? [y/N]
```

Disable that prompt with `--no-profile-sync`, or point at a different file with
`--profile <path>`. A **non-interactive** start (e.g. as a service) never
modifies the profile — it loads the existing file and prints a hint. Refresh the
profile on demand with:

```sh
omnyshell node profile sync          # prompts before writing
omnyshell node profile sync --yes    # write without prompting
```

Edit individual entries on the node, or from a session with
`:env … --permanent` / `:path … --permanent`:

```sh
omnyshell node profile env list
omnyshell node profile env set EDITOR vim
omnyshell node profile env remove EDITOR
omnyshell node profile path add /opt/tools/bin      # first; --append for last
omnyshell node profile path remove /opt/tools/bin
```

Independently of the profile, the node appends the **pub cache `bin`
directory** — `$PUB_CACHE/bin`, else `~/.pub-cache/bin`
(`%LOCALAPPDATA%\Pub\Cache\bin` on Windows) — to every session's `PATH` when it
is not already there. That is where `dart pub global activate` installs its
executables, `omnyshell` among them, so a session can run them without an rc
having put the directory on `PATH` first. It is appended, so your own `PATH`
ordering wins, and nothing is added when the directory does not exist.

### Configuration files (`hub.yaml`, `node.yaml`)

Every `hub start` and `node start` flag can live in a YAML file instead, one
per role. A config file:
- keeps long command lines short
- keeps tokens out of shell history and service definitions
- lets a service pick up changes with a restart

```sh
omnyshell config init hub --tls-dir /etc/letsencrypt/live/hub.example.com
omnyshell config init node --hub wss://hub.example.com:8443 --id web-01 --principal node-account
omnyshell config check hub          # keys, tokens and the files it names
omnyshell hub start                 # reads ~/.omnyshell/hub.yaml
```

**Where.** `hub start` reads, in order:
1. `--config <file>`
2. `$OMNYSHELL_HUB_CONFIG`
3. `~/.omnyshell/hub.yaml` (under `$OMNYSHELL_HOME` when set), if it exists

`node start` reads `node.yaml` and `$OMNYSHELL_NODE_CONFIG` the same way. A
file named by `--config` or the variable must exist. With no file, the flags
are used alone, as before. `omnyshell config path <hub|node>` shows the lookup.

**Precedence.** A flag given on the command line, then the file, then the
built-in default. So `node start --id other` overrides the file's `id` for one
run.
- **Choices:** a choice is overridden whole. Any of `--tls-dir`, `--cert` or
  `--key` replaces the file's whole `tls` section, and `--token` or `--key`
  replaces a node's whole credential.
- **Lists:** a list flag (`--label`, `--grant-token`) replaces the file's
  whole list.
- **Undoing a setting of the file:** `--no-insecure-skip-verify`,
  `--profile-sync` and `--compression` override a file that says otherwise.
- **Ignoring the file:** `--no-config` uses the flags alone.

**Relative paths** in the file are relative to the file itself, and `~` is
expanded.

**Mistakes.** Unknown keys and wrong values are errors that name the key, e.g.
`hub.yaml: tunnels.port_rnage: unknown key`.

```yaml
# ~/.omnyshell/hub.yaml
host: 0.0.0.0
port: 8443
tls:
  dir: /etc/letsencrypt/live/hub.example.com   # or cert: + key:
auth:
  authorized_keys: authorized_keys
  tokens:
    - principal: alice
      roles: [admin]
      token_file: alice.token
tunnels:
  port_range: 20000-20100
  public_host: tunnels.example.com
  tls_dir: /etc/letsencrypt/live/tunnels.example.com
  cache: {max_per_tunnel: 32MiB, max_total: 128MiB}
compression: true               # shell and command output
ai_config: ~/.omnyshell/ai.yaml
```

```yaml
# ~/.omnyshell/node.yaml
hub: wss://hub.example.com:8443
id: worker-prod-01
name: Worker 01
labels: {env: prod}
auth:
  principal: node-account
  token_file: node.token        # or token_env, token, key_file
tls:
  ca: server.crt                # insecure_skip_verify: true for dev only
shell: /bin/bash
pty_backend: script
profile: ~/.omnyshell/profile.yaml
profile_sync: true
```

| `hub.yaml` key | `hub start` flag |
|---|---|
| `host`, `port` | `--host`, `--port` |
| `tls.dir`, `tls.cert`, `tls.key` | `--tls-dir`, `--cert`, `--key` |
| `auth.authorized_keys` | `--authorized-keys` |
| `auth.tokens` | `--grant-token` (one entry per grant) |
| `tunnels.port_range`, `tunnels.public_host`, `tunnels.tls_dir` | `--tunnel-port-range`, `--tunnel-public-host`, `--tunnel-tls-dir` |
| `tunnels.cache.max_per_tunnel`, `tunnels.cache.max_total` | `--tunnel-cache-max-per-tunnel`, `--tunnel-cache-max-total` |
| `compression: false` | `--no-compression` |
| `ai_config` | `--ai-config` |

| `node.yaml` key | `node start` flag |
|---|---|
| `hub`, `id`, `name` | `--hub`, `--id`, `--name` |
| `labels` (a map) | `--label key=value` |
| `auth.principal`, `auth.token…`, `auth.key_file` | `--principal`, `--token`, `--key` |
| `tls.ca`, `tls.insecure_skip_verify` | `--ca`, `--insecure-skip-verify` |
| `shell`, `pty_backend`, `profile` | `--shell`, `--pty-backend`, `--profile` |
| `profile_sync: false` | `--no-profile-sync` |

**Output compression.** Nodes compress shell and command output, which saves
bandwidth on slow or metered links. It needs a Hub, node and CLI of 1.73.0 or
newer; any other combination, and the browser client, works uncompressed.
Transfers and drives already gzip their own data, and tunnels are relayed as
they are. `--no-compression` on the Hub turns it off for everyone.

**Tokens.** Give each token in one of three ways:
- **`token_file`** (recommended): a file holding only the token, readable by
  you alone.
- **`token_env`**: an environment variable. A service does not inherit your
  shell's variables, so `service install` warns about it.
- **`token`**: inline. It is warned about when other users can read the file.

`config init` writes the file readable by you alone. For a hub it also
generates a random admin token in `admin.token`, which a later `--force`
never replaces.

**Inspect and check:**
- `omnyshell config show <hub|node>`: every setting and whether it comes from
  the file or a default. It shows where each token comes from, never the
  token.
- `omnyshell config check <hub|node>`: validates the file, reads its tokens and
  checks the certificate, key and CA files exist. It exits non-zero on
  problems.

**Generate one from what runs today.** `omnyshell config generate <hub|node>`
writes the file from the installed service's recorded flags. Give it start
flags instead (`config generate node --hub … --id … --token …`) to write
those.

```sh
omnyshell config generate node --dry-run   # print it first (tokens masked)
omnyshell config generate node             # write ~/.omnyshell/node.yaml
omnyshell config generate node --apply     # …and switch the service to it
```

- **Tokens:** each goes to a private file beside the config (`node.token`,
  `hub-<principal>.token` for a Hub's grants), which the file names with
  `token_file`. Pass `--inline-tokens` to keep them in the file instead.
- **Defaults:** a value equal to its built-in default is left out.
- **As the service applies them:** a repeated `--label` key keeps its last
  value. A node with both a token and a key keeps the token, which is what
  it logs in with. Anything left out is noted.
- **Overwriting:** an existing file, or a token file holding another token,
  is replaced only with `--force`, and the old one is kept as `.bak`. If a
  step fails, the token files are put back as they were.
- **Where:** the file goes to `--config`, else the default location of the
  service's home (`--data-dir`, or `/var/lib/omnyshell` for a system
  service). Your shell's `$OMNYSHELL_<ROLE>_CONFIG` is not the service's, so
  it is not followed.
- **Switching the service:** `--apply` makes the service run
  `<role> start --config <file>`, keeping its scope and environment. It
  restarts if it was running. Without `--apply`, the command prints the
  `service reconfigure` line that does the same.

### Run as a system service

Install the Hub or Node as a native OS service (systemd on Linux, launchd on
macOS, the Service Control Manager on Windows) so it starts at boot and is
restarted on failure. This wraps
[`dart_service_manager`](https://pub.dev/packages/dart_service_manager): the flags
you pass to `service install` are the exact `hub start` / `node start` flags, and
they are captured into the service definition.

```sh
# Install + start (user scope — no elevated privileges needed):
omnyshell service install hub \
  --cert server.crt --key server.key \
  --grant-token "alice:s3cret:admin"

# …or load (and hot-reload) the certificate from a Let's Encrypt directory:
omnyshell service install hub \
  --tls-dir ~/.letsencrypt/sites.menuici.com \
  --grant-token "alice:s3cret:admin"

omnyshell service install node \
  --hub wss://hub.example.com:8443 \
  --id worker-prod-01 --label env=prod \
  --principal node-account --token "$NODE_TOKEN" --ca server.crt

# Inspect what would be installed without touching the system:
omnyshell service install hub --cert server.crt --key server.key \
  --grant-token "alice:s3cret:admin" --dry-run

# Lifecycle (role is hub|node):
omnyshell service status   hub
omnyshell service stop     hub
omnyshell service start    hub
omnyshell service restart  hub
omnyshell service uninstall hub
```

- **Scope.** Installs to the current user by default. Add `--system` to install
  machine-wide (requires `sudo`/Administrator). Under `--system` the service runs
  with `OMNYSHELL_HOME=/var/lib/omnyshell` (override with `--data-dir`) so it has a
  stable home for its UID/state files.
- **Path flags are absolutized** (`--cert`, `--key`, `--ca`, `--authorized-keys`)
  at install time, so relative paths work regardless of the service's working
  directory.
- **With a config file** (`--config`, `$OMNYSHELL_HUB_CONFIG` /
  `$OMNYSHELL_NODE_CONFIG`, or an existing `.omnyshell/hub.yaml` /
  `node.yaml` in the service's home):
  - The service's home is `--data-dir`, `/var/lib/omnyshell` under
    `--system`, else yours.
  - For a system service, create the file with
    `sudo OMNYSHELL_HOME=/var/lib/omnyshell omnyshell config init hub`, or
    pass `--config <file>`.
  - The service runs `<role> start --config <absolute path>`, plus only the
    flags you passed to `service install`.
  - To change a setting, edit the file and run `service restart <role>`.
  - The file's tokens never reach the service definition. Use `token_file`
    for them: a service does not inherit your shell's variables.

  ```sh
  omnyshell config init hub --tls-dir /etc/letsencrypt/live/hub.example.com
  omnyshell service install hub          # runs: hub start --config ~/.omnyshell/hub.yaml
  ```
- **Without a config file, flags are captured at install time.**
  - The service also gets `--no-config`, so a config file created later
    cannot change it.
  - To change the flags later, re-run `service install --force <role> …`, or
    `service reconfigure <role> …` (which keeps the running state).
- **Secrets:** tokens passed as flags are stored in the generated unit/plist.
  Restrict access to that file on shared machines, or move the tokens into a
  config file.
- **Windows runs a private copy.** On Windows the service runs through Task
  Scheduler (not the SCM, which kills a plain console app with error 1053). A
  `dart pub global activate` install runs as `dart <snapshot>`, and Windows
  **locks that pub-cache snapshot while the service runs** — so `service install`
  stages a private copy under `%LOCALAPPDATA%\OmnyShell\bin` (or
  `%OMNYSHELL_HOME%\bin`) and points the task there. This lets you `pub global
  activate` a new version freely; each `service install` then refreshes the copy
  to the currently-installed version (re-run `service install --force <role>` to
  pick up an upgrade).
- **Upgrading.** `omnyshell update` upgrades the CLI and refreshes these
  services in one go (see [Update](#update)); `service reinstall <role>` alone
  re-points a service at whichever version is installed now.

### Log in once

`omnyshell login` authenticates to a Hub (verifying the credentials with a real
handshake) and saves the session locally, so the commands below don't need
`--hub`, `--principal`, `--token`/`--key` or `--ca` every time:

```sh
omnyshell login --hub wss://hub.example.com:8443 \
  --principal alice --token "$TOKEN" --ca server.crt

omnyshell logout                         # forget the current Hub
omnyshell logout --hub wss://...:8443     # forget a specific Hub
omnyshell logout --all                    # forget every saved session
```

The session is written to `~/.omnyshell/credentials.json` (mode `600`). Logins
are keyed by Hub URL with a remembered default, and explicit credential flags
always override the saved session. For key-based login, pass `--key` instead of
`--token`; the saved session references the seed file by path rather than
copying the secret.

### Switch between saved Hubs

With no credential flags, `login` manages the sessions it already saved:

```sh
omnyshell login --list                    # the saved sessions, * marking the default
omnyshell login default foo.example       # make a saved session the default
omnyshell login default                   # or pick one from a numbered list
```

`login default` also takes the Hub as `--hub`, and a bare `omnyshell login`
with nothing to log in with does the same thing.

The Hub may be named loosely: the saved key verbatim, the same URL written
differently (case, default port, trailing slash), or any fragment matching
exactly one key — `default foo.example` finds `wss://foo.example.com:8080`. A
fragment matching several sessions lists them instead of guessing. Only a Hub
you are already logged in to can become the default.

### Check a saved session is still good

```sh
omnyshell login validate                          # the default Hub
omnyshell login validate wss://hub.example.com:8443   # one saved session
omnyshell login validate --all                    # every saved session
```

`validate` replays the real auth handshake for each session, so a revoked
token, a rotated key or an unreachable Hub surfaces here rather than in the
middle of the next command:

```
* wss://hub.example.com:8443  alice  OK (roles: admin)
  wss://dev.example.com:8443  bob    FAILED: AuthException(auth_failed): Invalid token
```

It exits non-zero if any session failed. A `--ca` or `--insecure-skip-verify`
passed on the command line overrides what the session remembers, so a CA that
moved can be checked without logging in again.

The `--ca` passed at login is saved on the session and reused by later commands,
so a self-signed/dev hub keeps verifying (chain checked, hostname tolerated)
without re-passing it.

If you log in with `--insecure-skip-verify` (TLS verification disabled
entirely — prefer `--ca` instead), `login` asks whether to remember it for that
Hub:

```
Store --insecure-skip-verify so future commands to wss://… also skip TLS verification? [y/N]
```

Answer `y` to persist it on the saved session, so later commands reuse the
insecure setting without re-passing the flag; answer `n` (the default, and what
a non-interactive login assumes) to keep it one-off. Re-running `login` without
the flag, or `logout`, clears the remembered setting.

### Connect, exec and discover

After `login`, run any client command with no credential flags:

```sh
omnyshell connect worker-prod-01
omnyshell exec worker-prod-01 "uname -a"
omnyshell exec worker-prod-01 "make build" --cwd /srv/app   # set the working dir
omnyshell nodes list
omnyshell whoami
omnyshell hub info          # the Hub's version, OS, uptime and activity
omnyshell hub info --json   # the same, for scripts and bug reports
```

`hub info` (also the dashboard's **Hub** tab, key `5`, and the `:hub` local
command) needs a Hub on 1.66.0 or later; an older Hub is reported as such.

Or pass credentials explicitly (and target another Hub) on any single command:

```sh
omnyshell connect worker-prod-01 --hub wss://hub.example.com:8443 \
  --principal alice --token "$TOKEN" --ca server.crt
```

### Run against a local directory (`run`)

`omnyshell run` is "edit locally, build remotely, get the results back" in one
command: it mounts a local directory onto the node (pushing the files up), runs
a command **inside** that directory, then syncs whatever the command produced
back down to local. It wraps the [Drive mount](#drive-mounts-omnydrive)
machinery, so it rides the same authenticated `wss` session — no extra ports.

```sh
# Mount the current directory, build remotely, sync the build output back.
omnyshell run worker-prod-01 "make build"

# Use a specific local directory and sync back periodically while it runs.
omnyshell run worker-prod-01 "pytest" --dir ./project --sync-interval 5

# Co-mount a sibling dependency so it stays reachable by its local relative path.
omnyshell run worker-prod-01 "make" --with ../dependency-project

# Throwaway run: tear the mount down and delete the node copy when done.
omnyshell run worker-prod-01 "make" --unmount --clean-remote
```

When the command needs a sibling directory that the project references by a
relative path (e.g. a build that reads `../dependency-project`), add `--with
<dir>` (repeatable). Instead of mounting just `--dir`, `run` mounts the **nearest
common ancestor** of `--dir` and every `--with` — a *wrapper* — and runs with the
remote working directory set to `wrapper/<--dir>`, so the exact same relative
reference (`../dependency-project`) resolves on the node. Only the named
directories are synced (an `--include` whitelist is applied automatically); other
contents of the wrapper are never pushed or pulled.

By default `run` keeps the mount registered after it finishes, so you can re-run,
`omnyshell drive sync <id>`, or `omnyshell drive unmount <id>` later. The remote
mount path is ephemeral unless you pass `--mount-path`, and the command's working
directory defaults to the mount path (override with `--cwd`).

Repeated runs **reuse** a matching mount instead of re-pushing everything: a run
of the same local directory against the same node reuses the previous mount and
only syncs the changed files before running. An explicit `--mount-path` matches
on node + local dir + remote path; an ephemeral run reuses a previous ephemeral
mount for that node + local dir. Pass `--fresh` to force a brand-new mount.

The same lifecycle is available on `exec` via `--mount <local-dir>` (plus
`--mount-path`, `--mount-name`, `--initial-sync`, `--sync-interval`, `--unmount`
and `--clean-remote`); `run` is the convenience form that mounts a directory by
default.

### Drive mounts (OmnyDrive)

`omnyshell drive` mounts a local directory (or a git repository) onto a path on a
connected node and synchronizes the two. It is powered by [OmnyDrive][omnydrive]
and rides the same authenticated `wss` session as everything else — no extra
ports or credentials. Nodes advertise the `drive` capability and accept mounts by
default.

```sh
# Mount a local directory onto a node path (read-only mirror by default).
omnyshell drive mount ./site worker-prod-01:/srv/site

# Read-write mount: edits made on the node can sync back, with conflict detection.
omnyshell drive mount ./site worker-prod-01:/srv/site --rw --name site

# Mount a git repository — the node clones it, so the URL must be reachable
# from the node.
omnyshell drive mount --git https://github.com/acme/app.git \
  worker-prod-01:/srv/app --branch main
```

**Private remotes.** Because the *node* runs the clone/fetch/push, git
credentials live **on the node host**. Manage them with `omnyshell drive
credential`; a credential is picked up automatically for any git mount whose URL
matches that host — no per-mount flags. Choose the target explicitly with
`--local` (this node host) or `--node <node>` (a remote node, over the hub).

**Remote — manage _your own_ credentials on a node (HTTPS only):**

```sh
omnyshell drive credential add github.com --pat <token> --node web-01
omnyshell drive credential add gitlab.com --username me --password <pw> --node web-01
omnyshell drive credential list   --node web-01          # your entries, masked
omnyshell drive credential remove github.com --node web-01
```

Remote management is **scoped to the calling principal**: the hub stamps your
authenticated identity, so you can only ever read or modify your own credentials on
that node — never the global scope or another principal's. It is authorized exactly
like opening a git drive on that node.

**Local — node-host admin (run on the node), full scope control:**

```sh
# On the node host:
omnyshell drive credential add github.com --pat <token> --local              # global (default)
omnyshell drive credential add github.com --pat <t> --local --for-principal alice
omnyshell drive credential add github.com --ssh-key ~/.ssh/id_ed25519 --local
omnyshell drive credential list   --local                                    # secrets masked
omnyshell drive credential remove github.com --local
```

A credential is either **global** (node-wide) or scoped to a **principal**. When a
client opens a git mount, the node resolves the remote's credential
**principal-first, then global**, independently per host: it uses the connecting
(hub-authenticated) principal's credential for that host, falling back to the node's
global credential when the principal has none. One principal never sees another's.

Credentials are stored in `~/.omnyshell/git-credentials.json` (mode `600`),
separate from the client/hub auth store. They live **only** on the node: they are
never sent to the Hub or peers and never serialized onto a mount (`mounts.json`)
or drive. A missing or wrong credential fails fast rather than hanging on an
interactive prompt. (SSH keys with a passphrase require an ssh-agent, and can only
be set with `--local` since the key path is node-side.)

The **dashboard TUI** exposes the same remote, caller-scoped management: open a node
(Nodes → Enter) and press `c` to list, `a` to add, or `x` to remove your own git
credentials on that node.

Restrict which sub-paths a directory mount serves with repeatable `--include`
(whitelist) / `--exclude` (wins over include) globs — the filter is baked into the
mount, so every sync keeps applying it. With **neither** flag given, the directory's
root `.omnyignore` (a gitignore-style file; blank lines and `#` comments skipped,
`!`-negation unsupported) supplies the default exclude set; `--ignore-file <name>`
picks a different file. Explicit `--include`/`--exclude` override the file entirely.

```sh
omnyshell drive mount ./app worker-prod-01:/srv/app --exclude "**/*.tmp" --exclude "build/"
omnyshell drive mount ./app worker-prod-01:/srv/app   # uses ./app/.omnyignore if present
```

The target is `<node>:<remote-path>`. The initial mount populates the node (pass
`--no-initial-sync` to skip). Inspect and synchronize mounts:

```sh
omnyshell drive ls                       # active mounts + sync state (local, no Hub)
omnyshell drive status <mount-id>        # baseline ref, status, last sync, errors
omnyshell drive sync   <mount-id>        # one-shot sync (auto direction)
omnyshell drive sync   <mount-id> --push # force local → node
omnyshell drive sync   <mount-id> --pull # force node → local
omnyshell drive watch  <mount-id>        # live auto-sync on change/interval (Ctrl-C)
```

Direction is automatic: read-only mounts **push**; read-write mounts push, pull,
or no-op based on which side changed. When **both** sides changed (or a forced
push finds the node has drifted), the sync stops with a **conflict** instead of
clobbering work — resolve it explicitly:

```sh
omnyshell drive resolve <mount-id> --accept-local    # local wins
omnyshell drive resolve <mount-id> --accept-origin   # node wins
omnyshell drive resolve <mount-id> --reclone         # re-fetch the node copy
```

Tear down or re-establish a mount:

```sh
omnyshell drive unmount <mount-id>                # forget the mount (node files kept)
omnyshell drive unmount <mount-id> --sync-first   # final sync, then forget
omnyshell drive unmount <mount-id> --no-keep-remote  # also delete node files (dir mounts)
omnyshell drive remount <mount-id>                # re-establish after a node/CLI restart
```

The mount lifecycle is `mount → mounted (clean) → syncing → {clean | conflicted |
error}`, with `watch` driving auto-syncs and `resolve` clearing a conflict. State
is persisted in `~/.omnyshell/mounts.json`, so mounts survive across CLI runs.

[omnydrive]: https://github.com/OmnyGrid/omnydrive
[tcp_tunnel]: https://pub.dev/packages/tcp_tunnel
[command_shield]: https://pub.dev/packages/command_shield

### TCP tunnels / port forwarding

`omnyshell tunnel` exposes an internal TCP port on a **public port of the Hub**,
so external clients reach an otherwise-unreachable service (a NAT'd node's
database, a localhost dev server) through `hub-host:PUBLIC_PORT`. The forwarded
bytes ride the same authenticated, multiplexed `wss` connection — there is no
extra listener on the node or new credential. The Hub binds the public port
within the operator-configured range (`hub start --tunnel-port-range
20000-20100`; tunnels are **disabled** until that range is set) and authorizes
each open with the same `RoleBasedAuthorizer`.

```sh
# Expose a connected node's TCP port (e.g. its local Postgres) on the Hub.
omnyshell tunnel open worker-prod-01 5432
omnyshell tunnel open worker-prod-01 5432 --public-port 20010   # pick the public port

# Expose *your* machine's port instead — the command stays running to serve it.
omnyshell tunnel open --local 3000

omnyshell tunnel list                    # your active tunnels (alias: ls)
omnyshell tunnel close <id>              # close by id or short-id prefix
```

`tunnel open <node> <port>` prints the public endpoint and a `tunnel close` hint;
`--local <port>` forwards in the other direction and serves until `Ctrl-C`. The
same operations are available in a `connect` session via `:tunnel` (the node is
implicit), and from the Client SDK (`openTunnel` / `listTunnels` / `closeTunnel`).

#### HTTP tunnels (`--protocol http`)

A plain tunnel relays bytes untouched, so the target sees every request coming
from its own node and cannot tell HTTP from HTTPS. Mark the tunnel as HTTP and
the Hub — the only hop that sees the consumer's address and terminates its TLS —
adds forwarding headers to **every** request it relays (keep-alive included):

```sh
omnyshell tunnel open worker-prod-01 8080 --protocol http            # http://hub:PORT
omnyshell tunnel open worker-prod-01 8080 --protocol http --secure   # https://hub:PORT
```

| Header | Value |
|---|---|
| `X-Forwarded-For`, `X-Real-IP` | the consumer's IP address |
| `X-Forwarded-Proto` | `http`, or `https` with `--secure` |
| `X-Forwarded-Ssl` | `off`, or `on` with `--secure` |
| `X-Forwarded-Host`, `X-Forwarded-Port` | the `Host` the consumer used, the public port |
| `Forwarded` (RFC 7239) | `for=…;proto=…;host="…"` |
| `Via` | `1.1 omnyshell-hub` |
| `X-Request-Id` | a fresh id per request |
| `X-OmnyShell-Tunnel-Id` / `-Node` / `-Owner` | the tunnel's short id, the exposing node (`@local` for `--local`), the owning principal |

Values a consumer already sent are **kept, and the Hub's appended** (proxy-chain
style: `X-Forwarded-For: 6.6.6.6, 203.0.113.7`), so the target should trust only
the right-most entry. `X-Real-IP`, `X-Forwarded-Ssl` and `X-Request-Id` are
single-valued and set only when absent. Bodies and responses are never touched;
after a WebSocket upgrade, or on anything that is not HTTP/1.x, the stream passes
through unchanged. A Hub that predates HTTP tunnels opens the tunnel as plain
TCP, and the CLI warns. The rewriting is omnyhub's `HttpRelay` with
`ForwardedHeaders`.

#### Caching HTTP tunnels (`--cache`)

An HTTP tunnel can keep a **response cache in the Hub's memory**, so repeated
requests for static files are answered by the Hub without reaching the node:

```sh
omnyshell tunnel open web-01 8080 --protocol http --cache
omnyshell tunnel open web-01 8080 --protocol http --cache --cache-size 16MiB --cache-private
omnyshell tunnel open web-01 8080 --protocol http --cache --cache-default-ttl 5m
```

The cache follows `Cache-Control` (RFC 9111), as a shared proxy cache would:

| Response | Behaviour |
|---|---|
| `public`, `max-age`, `s-maxage` or `Expires` | stored; `s-maxage` wins (the Hub is shared) |
| no `Cache-Control` and no `Expires` | **not stored**, unless `--cache-default-ttl` is given |
| `private` | not stored, unless `--cache-private` |
| `no-store` | never stored |
| `no-cache` | stored, but checked with the target before every use |
| sets a cookie (`Set-Cookie`) | never stored, even with `--cache-private` |
| status other than 200, 203, 204, 301, 308, 404, 410 | not stored |
| `Vary` | one copy per request value; `Vary: *` is never stored |

**What uses the cache:**
- Only `GET` and `HEAD` take part. A `HEAD` is answered from a stored `GET`.
- **Always skip the cache:** requests carrying `Authorization`, `Range` or a
  body, and HTTP/1.0 requests.

**How stored copies are used:**
- A stale copy that has an `ETag` or `Last-Modified` is checked with the
  target first. A `304` refreshes it.
- The consumer's own `Cache-Control` is honoured: a browser hard refresh
  (`no-cache`, `max-age=0`) goes to the target, and `no-store` skips the cache.
- A successful `POST`, `PUT`, `PATCH` or `DELETE` drops the cached copies of
  its path.
- Responses keep their order on keep-alive connections.
- Every response says what happened in `X-Cache`: `HIT`, `MISS`,
  `REVALIDATED`, `BYPASS` or `STALE`. Served copies also carry `Age`.

**Memory.** The cache lives only in the Hub's RAM. It is lost when the tunnel
closes or the Hub restarts. Two Hub limits keep it in check:

| `hub start` flag | Default | Meaning |
|---|---|---|
| `--tunnel-cache-max-per-tunnel` | `32MiB` | Most one tunnel may use. A larger `--cache-size` is lowered to it, and the CLI says so. |
| `--tunnel-cache-max-total` | `128MiB` | Shared by all tunnels. When full, the least recently used entries across every tunnel are evicted. |

`--cache-size` defaults to the per-tunnel limit. `--cache-max-entry` (default
`8MiB`) is the largest response the cache keeps; bigger ones are still
delivered, just not stored. Either Hub flag set to `0` disables tunnel
caching: tunnels then open without a cache, and the CLI warns.
`tunnel list` shows usage, e.g. `cache 1.2 MiB/32 MiB · 340 hit / 41 miss`.

#### HTTP timeouts

The Hub enforces these limits on every HTTP tunnel, with or without `--cache`.
`0` disables one:

| Option | Default | When it fires |
|---|---|---|
| `--http-response-header-timeout` | `60s` | The target has not sent a response head this long after the request: the consumer gets **`504 Gateway Timeout`** and the connection closes. |
| `--http-idle-timeout` | `5m` | A response that started then went silent this long is cut off (its status is already sent). |
| `--http-client-timeout` | `60s` | A consumer took this long to send a request head: **`408 Request Timeout`**. Idle keep-alive time between requests doesn't count. |
| `--http-max-duration` | off | Caps a whole request/response: `504` if nothing was sent yet, otherwise the connection closes. |

If the target closes the connection or refuses it before responding, the
consumer gets **`502 Bad Gateway`**. With `--cache`, a stale copy whose
`Cache-Control` allows `stale-if-error` is served instead of a `502`/`504`,
marked `X-Cache: STALE`.

After any of these failures that consumer connection closes. A late response
from the target would otherwise answer the wrong request. New connections are
unaffected.

### Embed the Client SDK

```dart
import 'package:omnyshell/omnyshell_client.dart';

final client = OmnyShellClient(ClientConfig(
  hubUri: Uri.parse('wss://hub.example.com:8443'),
  credentials: TokenCredentialProvider(principal: 'alice', token: token),
));
await client.connect();

// One-shot command:
final result = await client.execute(nodeId: 'worker-prod-01', command: 'uname -a');
print('exit ${result.exitCode}\n${result.stdoutText}');

// Interactive session:
final session = await client.openSession(
  nodeId: 'worker-prod-01',
  mode: SessionMode.shell,
);
session.stdout.listen(stdout.add);
session.writeStdin(utf8.encode('ls -la\n'));
await session.exitCode;
```

### Embed a Hub or Node

```dart
final hub = OmnyShellHub(HubConfig(
  securityContext: SecurityContext()
    ..useCertificateChain('server.crt')
    ..usePrivateKey('server.key'),
  authenticator: TokenAuthenticator({'tok': TokenGrant(principal: PrincipalId('alice'))}),
));
await hub.start();

final node = OmnyShellNode(NodeConfig(
  hubUri: Uri.parse('wss://localhost:${hub.port}'),
  nodeId: NodeId('local-01'),
  credentials: TokenCredentialProvider(principal: 'node', token: 'node-tok'),
  backend: ProcessShellBackend(),
));
await node.connect();
```

See [`example/`](example/) for a complete mixed-mode (Hub + Node + Client) demo.

## AI agent (`:ai`)

`:ai <prompt>` drives a **provider-agnostic AI agent** that investigates the
connected node, plans, and runs shell commands to accomplish a natural-language
goal — without leaving the session. It is **bring-your-own-key**: you configure a
provider (**Anthropic**, **OpenAI** or **Gemini**) and an API key, and the agent
talks to that provider directly.

The agent runs its commands **in your current interactive shell session**, so they
share the live PTY, working directory, environment and cached `sudo` credentials,
and stream their output exactly as if you had typed them (it falls back to a
one-off `exec` when there is no live session). Every command the agent wants to run
is first scored by the [`command_shield`][command_shield] package; **DENY /
critical commands are auto-blocked in every mode**, independent of the confirmation
flow below.

### Modes

| Mode | Behaviour |
| --- | --- |
| `standard` | The agent proposes **one command at a time**; you confirm each before it runs. |
| `plan` (default) | The agent first investigates, then presents a **full multi-step plan** you approve all-at-once or step-by-step. |
| `auto` | The agent runs **autonomously** with no confirmation (`command_shield` still blocks DENY/critical commands). |

### Configure the agent

Configure once with `omnyshell ai` (stored in `~/.omnyshell/ai.yaml`, mode `600`),
or set the provider's API-key environment variable (`ANTHROPIC_API_KEY`,
`OPENAI_API_KEY`, `GEMINI_API_KEY`):

```sh
# Pick a provider and key (each provider ships sensible default models).
omnyshell ai config --provider anthropic --key sk-ant-...
omnyshell ai config --key -                 # read the key from a hidden prompt

# Optional: a stronger model for planning and a cheaper one for execution.
omnyshell ai config --planner-model claude-sonnet-4-6 --executor-model claude-haiku-4-5
omnyshell ai config --model default         # clear an override, use the default

omnyshell ai config --mode auto             # default mode
omnyshell ai config --language portuguese   # reply language (prose only)

omnyshell ai show                           # resolved config (key masked)
omnyshell ai test                           # validate the key/models with a live request
```

### Use it in a session

Inside `omnyshell connect`, type `:ai` followed by what you want done:

```text
worker-prod-01:~$ :ai why is nginx returning 502 and fix it if you can

ai ▸ investigating…
  $ systemctl is-active nginx
    active
  $ ss -ltnp | grep :8080
    (no output)
ai ▸ Plan:
  1. Confirm the upstream app on :8080 is down       (read-only)
  2. Restart the app service                          systemctl restart app
  3. Re-check nginx responds 200                       curl -sI localhost
Approve plan? [a]ll / [s]tep-by-step / [t]alk / [N]o / [q]=abort: a
  $ systemctl restart app
  $ curl -sI localhost
    HTTP/1.1 200 OK
ai ▸ Done — the app process had exited; restarting it cleared the 502.
```

Other in-session forms:

```text
:ai mode <standard|plan|auto>        # change the default mode for this session
:ai --auto <prompt>                  # one-shot mode override for this run
:ai lang <language|off>              # set/clear the reply language
:ai --lang <language> <prompt>       # one-shot language override
:ai status                           # show provider, model(s), mode, language
:ai -h | --help                      # usage
```

While a run is in progress, **Ctrl-C** requests an abort (confirmed by the loop)
and an `abort`/`q` answer at any prompt aborts immediately. At a command
confirmation, answer `?` to have the agent **explain** the command before you
decide; at plan approval, `t` (talk) sends the agent free-form notes. If a command
fails, the agent replans and re-confirms rather than barrelling ahead.

If no provider/key is configured, `:ai` prints setup instructions instead of
running.

## Interactive shell

`omnyshell connect` runs a managed line editor over the remote shell, much like
`ssh`:

- **History** is persisted per node + user under `~/.omnyshell/history/` (mode
  `600`) and keyed by the node's deterministic UID, so a node that changes
  identity can migrate its history. **Up/Down** walk it; **Left/Right**,
  **Home/End** (`Ctrl-A`/`Ctrl-E`), **Backspace**, **Delete** and `Ctrl-C`
  (discard line) / `Ctrl-D` (EOF on empty line) edit it.
- **Prefix-aware history** — with text already typed, Up/Down walk only the
  entries that start with that prefix (e.g. type `git ` then Up).
- **TAB completion** — completes the command name (first word, resolved from the
  node's `$PATH`) or an argument as a file/directory path, with longest-common-
  prefix completion and a second-Tab listing.
- **Ctrl-C** interrupts the running remote command instead of closing `connect`.

Full-screen programs (`nano`, `vim`, `less`, `top`, REPLs) get raw passthrough
so the terminal behaves as expected.

### Local shell (no Hub)

`omnyshell local` opens the **same** interactive terminal on *this* machine,
running the shell directly — no Hub, no Node, no network:

```sh
omnyshell local                    # uses $SHELL, a script(1) PTY
omnyshell local --shell bash       # pick the shell
omnyshell local --pty-backend none # pipe shell with env-var geometry
```

It is the full experience minus the network: a managed line editor, history
(under `~/.omnyshell/history/`, keyed `local@<host>`), TAB completion, the
prompt with cwd/git/privilege, and the AI agent (`:ai`). The Hub-only local
commands (`:hub`, `:ping`, `:latency`, `:tunnel`, `:detach`, `:tree`) are not shown,
since there is nothing remote to reach. `:ai` works with just an API key (an
`ANTHROPIC_API_KEY`/`OPENAI_API_KEY`/`GEMINI_API_KEY` env var or
`~/.omnyshell/ai.yaml`) and runs its commands in the live local shell.

## Local commands

Inside an interactive session, lines beginning with `:` are **local** OmnyShell
commands and are never sent to the remote shell:

```text
:help  :info  :node  :host  :os  :arch  :session  :capabilities  :clear
:hub  :latency  :ping [count]  :whoami  :tree  :download  :upload  :tunnel
:drive  :ide  :ai  :detach  :exit
:find  :ps  :kill  :ips  :env  :path  :pkg
```

TAB completes `:` command names.

`:hub` describes the Hub you are connected through (version, OS, uptime,
activity); `:info` includes the Hub's version.

`:ping` accepts an optional count (e.g. `:ping 3`) and prints each round-trip
plus a `min · avg · max` summary. `:clear` clears the screen and scrollback.

The same `:command` system powers `omnyshell local`, where the Hub-only commands
(`:hub`, `:latency`, `:ping`, `:tunnel`, `:detach`, `:tree`, `:download`,
`:upload`, `:drive`) are hidden since there is nothing remote to reach. `:ide` works in both
modes (it edits the local filesystem).

### System commands

These commands do everyday system work on the node. They behave the same on
macOS, Linux and Windows nodes: on Windows they always run PowerShell, even
from a `cmd` or Git Bash session. In `omnyshell local` they act on this
machine. Run `:help` to see every option.

```text
:find src --ext dart,yaml          # files by extension below src/
:find conf --type d --depth 2      # directories whose name contains "conf"
:ps node --sort mem                # processes matching "node", biggest first
:ps --mine -n 0                    # all of your own processes
:kill 4182 --force                 # SIGKILL one PID
:kill python3                      # every python3 process (asks to confirm first)
:ips                               # local addresses and the public address
:env list AWS                      # variables matching AWS (secrets hidden)
:env set EDITOR vim --permanent    # this session and every new session
:path add ~/.cargo/bin             # PATH entry for this session
:path add /opt/tools/bin --os      # also for shells outside omnyshell
:pkg install ripgrep               # brew / apt / dnf / … / winget / scoop / choco
:pkg search ripgrep
```

**Where `:env` and `:path` changes apply:**

- **No flag:** the live session.
- **`--permanent`:** the live session, plus the node profile
  (`~/.omnyshell/profile.yaml`; see
  [Node environment profile](#node-environment-profile-omnyshellprofileyaml)),
  which every new omnyshell session on that node reads.
- **`--os`:** everything `--permanent` does, plus shells outside omnyshell:
  - On POSIX it writes a block marked `# >>> omnyshell >>>` in `~/.zshrc`,
    `~/.bashrc` or `~/.profile`.
  - On Windows it writes the user environment.

A session change needs an interactive POSIX or PowerShell session. In `cmd`
sessions and non-interactive runs, use `--permanent`.

**How `:pkg` runs commands:**

- It confirms `install`, `remove` and `upgrade` before running them, unless
  you pass `-y`.
- On Linux it adds `sudo` when you are not root. It runs the command in your
  live shell when it can, so `sudo` can ask for your password.

### The `l` shortcut

Typing `l` (optionally followed by paths or flags) lists a directory with hidden
entries and human-readable sizes, in whatever the session's shell understands:
`ls -alh` on POSIX shells (Linux, macOS, Git Bash, WSL), `Get-ChildItem -Force`
with a 1024-based size column on PowerShell, and `dir /a` on `cmd.exe` (which
has no human-readable size format).

### IDE mode (`omnyshell ide` / `:ide`)

`:ide [path]` (alias `:edit`) opens a full-screen, IntelliJ/VS Code-style
terminal IDE on the **local** filesystem — the synced OmnyDrive workspace or this
machine's project — without leaving the session. Because it works locally,
navigation and editing are instant with no per-keystroke round-trips.

The same IDE is a top-level command, so no session is needed just to edit:

```sh
omnyshell ide                  # the current directory
omnyshell ide /path/to/project # or an explicit root (`~/…` is expanded)
```

```text
:ide [path]   # inside a session; default: the current directory
```

- **File-tree sidebar** — lazy, directories first, dot-files shown by default
  (toggle with `.`) while `.git`/`.hg`/`.svn` are never listed, each file
  coloured by its git status (M/A/?/D). Press `g` for a deep git scan: every
  untracked file is listed and directories holding changes are marked too.
- **Tabs** of open files, with a `●` modified indicator.
- **Syntax highlighting** chosen from the file extension: Dart, YAML, JSON and
  Markdown (multi-line comments, triple-quoted strings and fenced code blocks
  are tracked across lines), with a plain-text fallback for everything else.
- **Git-change gutter** marking added/modified lines and deletions (from
  `git diff`), next to line numbers and a current-line highlight.
- **Editing** — type to edit, `Ctrl-S` to save (with a dirty flag and an
  unsaved-changes guard on quit).

Key bindings: `Ctrl-Q` quit · `Ctrl-S` save · `Ctrl-W` close tab · `Ctrl-B`
focus tree/editor · `Ctrl-N`/`Ctrl-P` next/previous tab · `Tab`/`Esc` move
between panes · arrows/PageUp/Down/Home/End navigate · `Enter`/`→` open or expand
a tree entry · `←` collapse/parent.

Using `:` (rather than `/`) as the prefix keeps local commands from colliding
with real shell input that legitimately starts with `/`, such as absolute paths
like `/bin/bash`.

The local-command system is extensible — third-party packages can register
custom `LocalCommand`s with a `LocalCommandRegistry`.

### File transfer (`:download` / `:upload`)

```text
:download <remotePath> [localDest] [--gz|--zip|--tar.gz]   # remote file/dir → local path or dir (default: .)
:upload   <localPath>  [remoteDest]                        # local file/dir → remote path or dir (default: cwd)
```

`:download` can fetch a remote path as a **compressed archive** built on the
node: `--gz` for a single file, or `--tar.gz` / `--zip` for a directory (so only
the compressed bytes cross the wire). The local file is named `<base>.<ext>` by
default. Invalid combinations (e.g. `--gz` on a directory) and missing remote
tools are reported clearly; plain `:download` is unchanged.

Both move files over a **separate, parallel connection to the Hub**, so the
interactive shell stays responsive during a transfer. The payload is streamed
per-file and compressed with **GZip level 4**; transfers are **resumable** (re-run
to continue a partial copy) and every file's **SHA-256 is verified** end-to-end —
a mismatch drops the bad file so a re-run fetches it cleanly. Relative remote
paths resolve against the current remote working directory.

**The destination may be a directory or an explicit target path** (`cp`/`scp`
semantics, resolved on the receiving side):

- an **existing directory**, or a path ending in `/`, means *write into it* —
  the source keeps its top-level name (`:download /srv/foo ./out` → `./out/foo/…`);
- otherwise the destination **names the result itself** — a single file is
  written to exactly that path (`:upload ./a.txt /srv/g.txt` → `/srv/g.txt`), and
  a directory copied onto a non-existent path makes that path the new root
  (`:upload ./foo /srv/bar` → `/srv/bar/…`);
- copying a directory onto an existing file is refused.

Before transferring, each command prints the resolved destination, the chosen
mode, and the exact target path of each file (tagged `new` / `overwrite` /
`resume`), then asks for confirmation.

### Drive mounts (`:drive`)

`:drive` manages **OmnyDrive mounts** without leaving the session. It is the
in-session counterpart of the top-level `omnyshell drive` command: because the
session is already attached to one node, the node is **implicit** — paths take no
`<node>:` prefix and every operation is scoped to the connected node.

```text
:drive ls                                            # list this node's mounts
:drive mount <local-dir> <remote-path> [--rw] [--no-initial-sync] [--name N]
:drive mount --git <url> <remote-path> [--rw] [--branch B] [--depth N] [--name N]
:drive status  <mount-id>
:drive sync    <mount-id> [--push|--pull]
:drive resolve <mount-id> [--accept-local|--accept-origin|--reclone]
:drive remount <mount-id>
:drive unmount <mount-id> [--sync-first] [--no-keep-remote]
:drive watch   <mount-id> [--interval S] [--debounce MS]   # background auto-sync
:drive unwatch [<mount-id>]                                # stop watcher(s)
```

`:drive watch` runs **in the background** so the shell stays usable; it logs each
sync above the prompt and is stopped with `:drive unwatch` (all teardown also
happens automatically when the session ends). A mount-id belonging to a different
node is refused. Mounts are shared with the `omnyshell drive` CLI (same on-disk
registry), so a mount created in-session is visible to the CLI and vice versa.

### TCP tunnels (`:tunnel`)

`:tunnel` forwards a TCP port through a public Hub port without leaving the
session — the in-session counterpart of `omnyshell tunnel`, scoped to the
connected node (no `<node>:` prefix needed):

```text
:tunnel <port> [--public-port N] [--secure] [--protocol tcp|http]
       [--cache] [--cache-private] [--cache-size N] [--cache-max-entry N]
       [--cache-default-ttl 5m] [--http-response-header-timeout 60s]
       [--http-idle-timeout 5m] [--http-client-timeout 60s] [--http-max-duration 10m]
                                   # expose this node's localhost:<port> on the Hub
:tunnel ls                         # list your active tunnels on this node
:tunnel close <id>                 # close a tunnel by id or prefix
```

Tunnels opened in-session are the same ones `omnyshell tunnel list` reports, and
survive after you detach or exit until explicitly closed.

## Detachable sessions

Leave a node without killing the remote shell, and reconnect later — like
`tmux`/`screen`, but managed by the node. Inside an interactive session,
`:detach` parks it: the PTY, shell and every child process keep running, and you
get a short id to resume with.

```text
:detach            # detach, keep the shell running indefinitely
:detach 30m        # detach with an expiry (units s, m, h, d)
:detach 2h
:detach 1d
```

Manage sessions from the CLI (only your own are ever visible):

```sh
omnyshell sessions list   worker-prod-01            # ID / STATUS / AGE / EXPIRES / COMMAND / PATH
omnyshell sessions peek    worker-prod-01 7ff2caa1   # show its current screen, no attach
omnyshell sessions resume worker-prod-01 7ff2caa1   # full id, short id, or prefix
omnyshell sessions kill   worker-prod-01 7ff2caa1   # running or detached
```

`sessions list` also reports each session's current foreground **command**
(or `-` at the prompt) and working **path**, queried best-effort from the node.

`sessions peek` prints a session's current screen — the same bytes a resume
would repaint — **without attaching** to it or sending any input, so you can
glance at a running or detached session without taking it over. (For a
full-screen program the snapshot carries its alternate-screen frame.)

`sessions kill` works on a **running** session too, not just detached ones — so
you can terminate a stuck session from another window; its attached client is
disconnected.

`sessions list` shows your **active** (attached) sessions as well as detached
ones, so you can detach a session that's busy with a full-screen program from
another terminal — where typing `:detach` is impossible:

```sh
omnyshell sessions detach worker-prod-01            # detach your sole active session
omnyshell sessions detach worker-prod-01 7ff2caa1   # …or name it; optional timeout
```

The attached window drops out of the full-screen app with its terminal restored
and prints a resume hint, while the remote program keeps running.

A resumed shell continues exactly where it left off; output produced while
detached is replayed from a ring buffer. **Full-screen programs are restored
too** — resuming into `nano`, `vim`, `htop` or `less` repaints the screen the
program had drawn before you detached (the node keeps a continuous,
alternate-screen-aware capture), and you reattach straight into the program.
A **dropped connection auto-detaches**
by default (network loss, crash, closed terminal), so an interrupted session is
preserved and resumable rather than lost; a deliberate `:exit` still terminates
the shell.

Detached sessions belong to exactly one authenticated user on one node, and
ownership is enforced by the node — you can never see, resume or kill another
user's session. They live **only in node memory**: nothing is written to disk,
and they are intentionally lost if the node process restarts. The Hub only
authenticates, routes and relays — it never stores detached-session metadata.
The same backend powers the Dart APIs (`RemoteSession.detach`,
`ClientRuntime.resumeSession` / `listDetachedSessions` / `killDetachedSession`)
and the CLI.

## How it works

### Connection flow

1. A **node** dials the Hub over `wss`, authenticates, registers its identity
   and platform, advertises capabilities, then heartbeats.
2. A **client** authenticates, requests a node by identity, and the Hub
   validates permissions and brokers a session.
3. The Hub relays the session over the node's persistent connection (the
   NAT-friendly default), rewriting channel ids between the two ends.

### Security envelope

On top of TLS, the protocol adds replay-resistant login (per-connection nonce +
Ed25519 signature), monotonic heartbeat sequence numbers, per-session authority
bound to the authenticated connection, and Clock-driven keepalive timeouts.
The Hub never ships an allow-all authenticator in its default composition.

See [doc/protocol.md](doc/protocol.md) and [doc/security.md](doc/security.md)
for details.

## Roadmap

The `1.0.0` release ships the secure core, the full Client → Hub → Node vertical
slice, a real `script(1)` PTY shell backend, file transfer (`:download` /
`:upload`, with on-node compression), and a full-featured interactive line
editor. Planned next: deeper authorization (groups, persisted key/token stores,
known-hosts TOFU), the direct-resolution connection strategy, session recording,
richer metrics/tracing, and
promoting the live-resize native PTY backend back to default once its upstream
crash is fixed. The architecture supports these from the start.

## Running the example and tests

```sh
dart pub get
dart analyze
dart test
```

# Author

Graciliano M. Passos: [gmpassos@GitHub][github].

[github]: https://github.com/gmpassos

## License

[Apache License - Version 2.0][apache_license]

[apache_license]: https://www.apache.org/licenses/LICENSE-2.0.txt
