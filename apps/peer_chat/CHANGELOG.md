## 1.1.0

- Requires `material_ui` ^1.11.0, and so Flutter >=3.47.0 (Dart ^3.13.0).

## 1.0.1

- Serverless rooms work with a Firefox (or Zen, or any Firefox-based) guest
  when the answer code takes more than a few seconds to come back.
  Firefox gives up after about eleven seconds so the connection checks stop
  getting replies.

## 1.0.0

First release as an app of its own. Until now it was the example in
`packages/peer_coordinator/example`; the web build hosted at
<https://nexusdynamic.org/liblsl.dart/chat/> now comes from this app's
releases, alongside Linux, Windows, macOS and Android builds.

- Serverless rooms connect even when the answer code takes minutes to come
  back. A guest used to give up about fifteen seconds after showing its code,
  before anyone could have pasted it, and then the host's attempt failed too,
  with a message blaming the network. On one network, a guest also stopped
  waiting for good after about three and a half minutes; it now waits as the
  DTLS server, for the host to start the handshake.
- A serverless room opens at once. The host no longer holds an election,
  which waited out most of fifteen seconds to find nobody, and invite and
  answer codes are ready in under a second instead of eight.
- Hub rooms have **Start a room** and **Join a room**. Starting is immediate;
  joining stops at the first host it finds, and says so if nobody has started
  the room.
- Optional TURN relay for serverless rooms, for networks a direct connection
  cannot cross. Off by default, with a note on what it means: messages pass
  through the relay, end-to-end encrypted, and its operator can see who talks
  to whom and when.
