# OmnyShell Protocol

OmnyShell multiplexes many logical channels (sessions today; tunnels and file
transfer later) over a single WebSocket-on-TLS connection, SSH-channel style.

## Frame types

The transport carries two physical WebSocket frame kinds, distinguished for free
by `web_socket_channel` (text → `String`, binary → `List<int>`):

- **Text frame → control message.** A JSON envelope:

  ```json
  { "t": "<type>", "c": <channelId?>, "d": { ... } }
  ```

  `t` is the type discriminator, `c` is the channel id (omitted for
  connection-level messages), and `d` is the payload.

- **Binary frame → stream data.** A fixed 10-byte big-endian header followed by
  the raw bytes:

  | offset | size | field        |
  | ------ | ---- | ------------ |
  | 0      | 1    | version (`0x01`) |
  | 1      | 1    | opcode (`0x01` stdin, `0x02` stdout, `0x03` stderr); the high bit (`0x80`) marks a compressed payload |
  | 2      | 4    | channel id (uint32) |
  | 6      | 4    | payload length (uint32) |
  | 10     | N    | payload bytes |

  Payloads are capped at 64 KiB (`FrameCodec.maxDataPayload`); larger writes are
  split. Stream EOF is an explicit `channel.eof` control message, not a
  zero-length frame, so half-close is unambiguous.

## Channels

A channel id is a `uint32` scoped to one connection; `0` is reserved for
connection-level control. Each side allocates the ids for channels it opens. The
`ChannelMultiplexer` owns the channel table, id allocation and per-hop
pause/resume; per-channel credit windows (`channel.window`, default 256 KiB)
provide end-to-end backpressure.

## Control messages

| Type | Direction | Purpose |
| --- | --- | --- |
| `hello` | both | Handshake; the Hub includes a single-use challenge nonce |
| `auth.request` / `auth.ok` / `auth.fail` | both | Authentication (`auth.ok` carries the Hub's `hubVersion` from 1.66.0) |
| `node.register` / `node.registered` | node ⇄ hub | Register identity & platform |
| `node.capabilities` | node → hub | Advertise capabilities |
| `node.heartbeat` / `node.heartbeat.ack` | node ⇄ hub | Liveness (monotonic `seq`) |
| `ping` / `pong` | both | RTT + half-open detection |
| `node.list.request` / `node.list.response` | client ⇄ hub | Discovery |
| `hub.info.request` / `hub.info.response` | client ⇄ hub | Hub self-description: version, platform, uptime, activity (1.66.0+; authenticated only) |
| `session.open` / `session.opened` / `session.rejected` | client ⇄ hub | Open a session |
| `node.session.open` / `.opened` / `.rejected` | hub ⇄ node | Node-side session |
| `channel.resize` / `channel.signal` / `channel.eof` | client → node | Session control |
| `channel.exit` / `channel.close` | node → client | Termination |
| `channel.window` | both | Backpressure credit |
| `error` | both | Protocol/connection error |

## Session brokering (tunnel relay)

The default, NAT-friendly strategy:

1. Client sends `session.open` on a new client channel `Cc`.
2. The Hub looks up the node, authorizes the principal, allocates a node-side
   channel `Cn`, records a `SessionRoute` bridging `(client, Cc) ↔ (node, Cn)`,
   and sends `node.session.open` to the node.
3. The node starts a `ShellBackend` session and replies `node.session.opened`;
   the Hub forwards `session.opened` to the client.
4. Data and channel control are relayed by **rewriting the channel id** between
   the two ends — the Hub never parses stream payloads.

### Output compression

From 1.73.0 the node can compress a session's stdout and stderr. It is agreed on
per session, with an optional `compression` field:

1. The client asks with `"compression": "deflate"` in `session.open`.
2. The Hub copies it to `node.session.open` only when its own setting allows it
   and the session is a `shell` or `exec`; otherwise it drops the field.
3. The node applies the same rule and confirms with the field in
   `node.session.opened`, which the Hub forwards in `session.opened`.

No field in the answer means the output is sent as is. Older peers ignore the
field or never send it, and an unknown algorithm name counts as none, so any mix
of versions works. Transfers and drives gzip their own data and are always
refused; tunnels never ask.

A compressed payload is marked by the `0x80` bit of its frame. It holds the
uncompressed length (big-endian uint32, at most 64 KiB) followed by an
independent zlib stream (RFC 1950), which ends with a checksum. The sender may
send any payload as is, and does so for small ones and for output that does not
shrink. Credit (`channel.window`) always counts **uncompressed** bytes. A
receiver closes the channel (`reason: error`) on a payload that fails its
checksum or does not expand to exactly the length it states, so a cut-off one is
not taken for shorter output. It does the same on compressed output it did not
ask for, and on any compressed stdin. The Hub relays compressed payloads
untouched, except that it closes a tunnel connection whose exposer sends one.

A future direct-resolution strategy lets a client connect straight to a node
using a Hub-signed grant, reusing the same codec, channels and session classes.

## Versioning

`hello` carries `protocolVersion`/`minVersion`; incompatible peers are rejected
during the handshake. The current version is `1`.
