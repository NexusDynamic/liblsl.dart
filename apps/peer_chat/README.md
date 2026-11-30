# peer_coordinator chat

A small multi-device chat app built on
[`peer_coordinator`](../../packages/peer_coordinator/README.md). It exists to show the coordination model at
work: several nodes join a named room, elect a coordinator between themselves,
keep a live roster by heartbeat, and exchange messages — all without a server
that knows anything about the application. In serverless mode there is no
server at all.

Runs on macOS, iOS, Android, Linux, Windows and the web. A serverless-only
build is hosted at <https://nexusdynamic.org/liblsl.dart/chat/>. It is released
on GitHub, not pub.dev, like the other apps here: a `peer_chat-v<version>`
tag builds Linux, Windows, macOS, Android and web, attaches them to the
release, and puts the web build at that URL (see [`release/`](release/)).
For a minimal program using `peer_coordinator`, see the package's own
[example](../../packages/peer_coordinator/example/peer_coordinator_example.dart).

## Running it

For a room with no hub, skip to [Serverless rooms](#serverless-rooms).

**1. Start a hub.** The WebSocket transport relays through one hub process,
which ships with the package:

```sh
cd packages/peer_coordinator
dart run peer_coordinator:hub --generate-secret          # once, note it down
dart run peer_coordinator:hub --session lounge-session --secret '<that secret>'
```

The hub is role-blind — it forwards frames and tracks who is connected, and
knows nothing about election, membership or streams. What it does enforce is
entry: every peer proves knowledge of the shared secret before the hub honours
a single frame, so the session name and secret go in the app's connect form
alongside the hub URL.

`--secret` is fine on your own machine but is visible in the process list; use
`--secret-file` or the `HUB_SECRET` environment variable anywhere else.

**Reaching it from another device.** The hub binds loopback by default. On a
trusted LAN, `--host 0.0.0.0` is enough to let phones reach it. Over the
internet, do not expose the hub's port — it speaks `ws://`, not `wss://`. Put
it behind the reverse proxy in [`packages/peer_coordinator/deploy/`](../../packages/peer_coordinator/deploy/README.md) and connect
to `wss://your-domain`, which is two commands and gets you a real certificate.

**2. Start the app**, once per participant:

```sh
cd apps/peer_chat
flutter run -d macos      # and again with -d chrome, or on a device
```

Enter a display name, the hub URL (`ws://127.0.0.1:8080` on the same machine,
`ws://<hub-machine-ip>:8080` from a phone) and a room name. Everyone using the
same room name lands in the same session.

One person picks **Start a room** and becomes the **coordinator** (the room's
host); everyone else picks **Join a room**. The app bar says which role this
node holds. The choice maps to `ChatRole` in `ChatSession`: a host is
coordinator-only, so it skips the election, and a guest is participant-only,
so it stops at the first coordinator it finds and fails with a plain message
if nobody has started the room. Leaving it to an election (`ChatRole.either`,
both capabilities) also works, but then the first node into an empty room has
to wait out the whole election window, most of `connect()`'s 15 s timeout, to
learn that nobody else is there. Nothing stops two people both pressing Start
in one room, which would give them a room each, so Join is the default.

## Relay or direct

The connect screen offers two hub transports, and `ChatSession` cannot tell
which one it got — it takes an `ITransportConfig` and never asks. Switching
medium changes exactly one expression in the whole app, `_transportConfig` in
[`lib/src/ui/connect_page.dart`](lib/src/ui/connect_page.dart).

| | Relay | Direct |
| --- | --- | --- |
| carries the data | the hub | a WebRTC data channel, peer to peer |
| hops | two | one |
| the hub still does | everything | discovery and signalling only |

Both need the hub running. Two peers that have never met cannot exchange a
WebRTC offer over the connection the offer is for, so direct mode uses the same
socket to carry the offers, answers and candidates — it just stops sending it
the messages.

### STUN, and why the field is empty by default

Direct mode has a **STUN servers** field. Leave it empty on a LAN: with no ICE
servers the peers gather host candidates only, so the connection involves no
third party whatsoever, which is what this mode is for.

Across the internet, two peers behind NATs cannot learn their own public
addresses on their own, and empty means they never connect. A STUN server tells
each peer what its address looks like from outside and then takes no further
part — the data still goes peer to peer. The globe button fills in a public one;
a comma or space separated list works too.

**TURN is refused, deliberately.** A TURN-relayed connection sends the bytes
through someone else's server, so it is peer-to-peer in name only and the halved
hop count direct mode exists for does not survive it. If you want a relay, Relay
mode is the honest way to have one.

## Serverless rooms

The third mode has no hub process. **The host's page is the hub**: it runs
`HubCore` (`package:peer_coordinator/hub_core.dart`, the hub's logic with no
server under it) in the page, and each guest reaches it over a WebRTC data
channel. Above that link everything is the ordinary WebSocket transport.
Authentication, discovery, election and the coordinator relay all work as
they do on a real hub, and `ChatSession` is unchanged. See
[`lib/src/p2p/p2p_room.dart`](lib/src/p2p/p2p_room.dart).

```sh
flutter run -d chrome     # then choose Serverless
```

1. The host leaves the invite field empty and taps **Host a new room**. The
   host's node joins first and takes the coordinator role without an
   election, since the room is its page.
2. The host opens **Invite people** (the person-add button), makes an invite
   and sends the link to one guest.
3. The guest opens the link, enters a name and taps **Join room**. The page
   shows an answer code, which the guest sends back.
4. The host pastes the answer code, the data channel opens, and the guest
   joins.

There is no time limit between steps 3 and 4. The guest's browser starts
connecting as soon as the answer code exists. If the host is behind a NAT,
that fails until the host pastes the code (the host's NAT drops packets from a
guest it has never sent to), and after about fifteen seconds the browser
reports the connection as failed. That report is not final: the host's own
checks start the moment it applies the answer, and the same connection comes
up. So the guest page ignores a failure until the channel has opened. Only the
host's side has a deadline, 20 s from pasting, and the host's page is the one
that reports a connection that could not be made.

Where the guest *can* reach the host straight away (one LAN), ICE connects at
once and something else times out: the DTLS handshake. A browser's answer
normally makes the answerer the DTLS client, which keeps retrying a handshake
the host cannot finish without the answer, and gives up for good after about
three and a half minutes. The guest's answer therefore takes the passive
(server) role, so it waits for the host to start the handshake once it has
applied the answer.

Two peers that have never met need some way to exchange an offer and an
answer. Here people carry them, so no signalling server is needed. Each code
is a whole session description with its ICE candidates in it (non-trickle), so
one round trip is enough. An invite admits one guest, because it holds the
offer of one peer connection. The invite travels in the link's `#fragment`,
which browsers never send to the server, so the page that serves the app never
learns anything about the room.

The topology is a star, the same shape the chat already has: a participant's
line only ever reaches the coordinator, which relays it. Every byte goes
guest → host → guests and never through a third party. **What a serverless
room promises**:

- **No server carries any data.** GitHub Pages serves the app's files. After
  that, the only outside contact is STUN, which tells each device what its own
  address looks like from outside and nothing more.
- **Nothing is stored.** The room lives in the host's page and ends for
  everyone when the host leaves (`CoordinatorLossPolicy.endSession`, as with a
  hub).
- **The invite is the key.** It carries the room's secret. Anyone holding an
  invite whose answer the host accepts is a full member, which is the same
  one-trust-domain model as the hub. The host decides who gets in by choosing
  whose answer to paste.

**STUN by default, TURN if you choose.** The defaults are Google's public STUN
servers. With STUN alone, devices behind a symmetric NAT or a strict firewall
(common on mobile data and corporate networks) cannot connect, and the app
says so instead of hanging. On one network you can clear the STUN field, and
then no third party is involved at all.

**Use a TURN relay** adds a TURN server (URL, username, password) on either
side; one side having one is enough. ICE ranks relayed routes last, so the
relay carries the room's traffic only when no direct route works. When it does,
every message passes through that server. They stay end-to-end encrypted (a
data channel is DTLS between the two browsers, and each checks the other's
certificate against the fingerprint in the invite or answer code, which never
passes through the relay), but the operator sees who talks to whom, when, and
how much. The app says so next to the switch. There is no default server, and
an invite never carries one: the credentials belong to whoever runs the relay,
not to the room.

The hosted copy is built with `--dart-define=CHAT_SERVERLESS_ONLY=true`, which
hides the two hub modes (see [`release/web-defines.json`](release/web-defines.json)).

## How a message travels

The user-message channel is shaped by the coordination topology, not by a mesh:

| Sender | Reaches |
| --- | --- |
| coordinator `sendUserMessage` | every participant, as `UserCoordinationEvent` |
| participant `sendUserMessage` | **only the coordinator**, as `UserParticipantEvent` |

So a chat needs the coordinator to relay: when it receives a participant's line
it re-broadcasts the payload verbatim, which is what keeps the original
author's name on the message instead of the relay's. That is `_relay` in
[`lib/src/chat/chat_session.dart`](lib/src/chat/chat_session.dart), and
[`test/chat_relay_test.dart`](test/chat_relay_test.dart) is the proof — it runs
three whole sessions over the in-memory transport, no hub and no sockets:

```sh
flutter test
```

A consequence of relaying is that a line can reach a node twice — most obviously
the coordinator, which subscribes to its own coordination stream by default and
so hears its own broadcast. Rather than reason about which echoes exist on which
transport, every node renders its own line locally on send and dedupes
everything by message id.

### Why not a `DataStream`?

A data stream would be the obvious choice for a mesh, and `StreamDataType.string`
with `StreamParticipationMode.allNodes` does give every node a direct path to
every other. But late joiners are not wired into an existing stream's inlets, so
the room would be fixed from the moment the stream started. Chat needs people to
come and go, which is exactly what the user-message channel tolerates. Data
streams are the right tool for a known set of nodes sampling at a rate.

## The coordinator is the room's host

A room lasts exactly as long as its coordinator. That is
`CoordinatorLossPolicy.endSession`, which
[`chat_session.dart`](lib/src/chat/chat_session.dart) states explicitly rather
than inheriting: when the coordinator goes, every other node's session ends,
a `SessionEndedEvent` arrives, and everyone lands back on the connect screen
with a line saying why.

It applies whether the host leaves cleanly or its process is killed. A clean
departure broadcasts a `sessionEnd` message, so the others know within a round
trip; a host that vanishes is noticed when it misses `nodeTimeout` (6 s here).
Either way the composer stops accepting lines — a send after the session ends
throws rather than going nowhere.

Reconnecting builds a whole new session, so someone has to start the room
again. Same room name, new room.

The alternative is `CoordinatorLossPolicy.reelect`, where the survivors elect a
new coordinator between themselves and the session carries on. That is the right
choice for a long-running measurement session; it is a worse fit here, where
"who is the host" and "which room is this" are the same question. Pass it to
`ChatSession` to see the difference.

## What to try

- **Start and join.** Start a room in one instance and join it from a second:
  the first shows *coordinator*, the second *participant*. Join a room nobody
  has started and the app says so.
- **Three-way relay.** With three nodes, a message from one participant reaches
  the other participant through the coordinator, still attributed to its author.
- **Heartbeat eviction.** Kill a participant instead of leaving cleanly. The
  others drop it from the roster once it misses `nodeTimeout` (6 s here), and it
  is told it was dropped rather than left to work it out.
- **Kill the coordinator.** Every survivor returns to the connect screen. One
  of them starts the room again and the rest join it.
- **Swap the transport.** Run the same room in Relay and then in Direct. Nothing
  about the chat changes, which is the point; what changes is that in Direct the
  hub stops seeing the messages.
- **Go serverless.** Host a room in one browser and invite a phone on mobile
  data. STUN gets you across the NATs, and the host's page is the only relay.

## Platform notes

- **macOS** needs the `com.apple.security.network.client` entitlement, which is
  set in both `DebugProfile.entitlements` and `Release.entitlements`.
- **Android** needs `INTERNET`, plus `usesCleartextTraffic` for plain `ws://`
  during development. Both are in the manifest.
- **Web**: a page served over `https:` may only open a `wss:` socket. Serving the
  app over plain `http:` (as `flutter run -d chrome` does) works with `ws://`.
- **Chrome and direct mode**: Chrome replaces its host candidates with mDNS
  `.local` names unless a site has been granted media permission. Peers that
  resolve mDNS pair up on them directly; ones that do not still connect, from
  the peer-reflexive candidates Chrome's own connectivity checks create.
