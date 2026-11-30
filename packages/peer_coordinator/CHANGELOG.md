## Unreleased

- The example is now a short program
  (`example/peer_coordinator_example.dart`): two nodes, an election, and
  messages both ways. The chat app that was the example moved to
  [`apps/peer_chat`](https://github.com/NexusDynamic/liblsl.dart/tree/main/apps/peer_chat)
  in the repository.

## 0.4.6

- The hub's logic is now `HubCore`, which has no server attached and is
  web-safe (`package:peer_coordinator/hub_core.dart`). `CoordinationHub`
  wraps it with the HTTP server and WebSocket upgrades as before, and its
  API and behaviour have not changed. A browser page can now host a room:
  give `HubCore.accept` a `HubLink` for each peer, such as a WebRTC data
  channel, or `HubLink.pair()` for the page's own node.
- New `WebSocketTransportConfig.connector` (and `WsConnection.connector`):
  connects to the hub over any `HubLink` instead of dialling `hubUri`.
  `hubUri` is then used only in logs, and its scheme is not checked.
- The example chat has a serverless mode with invite links. It is hosted at
  <https://nexusdynamic.org/liblsl.dart/chat/>.

## 0.4.5

- Rejoin over peer-to-peer transports: a participant that loses its
  coordinator now releases the coordinator's inlet as part of its role
  teardown, and the later departure event no longer releases an inlet the
  rejoin has already re-added.
- A participant waiting for a join acceptance repeats its request a few
  times within the window (every `min(2 s, budget / 3)`), so an acceptance
  sent before its re-subscription reached the coordinator is no longer lost
  for the whole attempt.
- New `WsLimits.maxInboundBytesPerSecond` (and `inboundBurstBytes`), off by
  default: a per-connection inbound byte budget for the hub. `maxFrameBytes`
  bounds a frame, but `dart:io` buffers a fragmented message until its final
  frame, so a client could stream an unbounded message as small non-final
  frames, unauthenticated too. Set it on hubs reachable by untrusted
  clients.

## 0.4.4

- `pauseAcceptingNodes()` now refuses only nodes that were never members:
  a participant evicted by a transient fault can rejoin a paused
  coordinator under `CoordinatorLossPolicy.rejoin`. Pass
  `admitFormerMembers: false` for the previous behaviour.
- Coordinator: while a member it evicted is still out, discovery is
  re-queried on each liveness sweep. Hub transports report only growth, so
  an evicted node that never left the hub was never rediscovered and could
  not rejoin.
- A coordinator loss reported again while a rejoin or re-election is
  running no longer starts a second, concurrent recovery loop.
- `join()` without a timeout no longer waits zero time when
  `discoveryInterval` is under a second.

## 0.4.3

- `ClockHop`, `ClockChain`, `ClockModel`, `TimestampSmoother`,
  `LatencyWindow` and `ClockOffsetEstimate` moved to `lsl_core` (pure Dart,
  shared with the LSL tools), and are re-exported here unchanged.

## 0.4.2

- Disconnected nodes rejoin faster

## 0.4.1

- `PeerSession.startStream(startAt:)` now schedules the start. Every node
  waits for that instant and starts the stream then. Uses transport clock.
  participants align clocks using the measured offset. Stopping or destroying
  the stream before the time cancels the start.

## 0.4.0

- `test` constraint relaxed to `^1.30.0`, which resolves alongside `flutter_test`
- Participant outlet with no consumers for `nodeTimeout` is considered as dropped.
- `ClockModel.hop` throws a `StateError` before the first estimate
- New `NetworkStream.inletHealth`, a stream of `InletHealth`: a transport
  reports here when its receiving end for one peer stops working by itself,
  and when it works again.
- New `ClockHop`: offset, drift, error bound, latency, jitter per hop, `ClockChain`
  with the totals, similar to `lsl_time_correction_ex`, both have an additional `held` 
  property to report the time between receiving and sending a sample (e.g. polling).
- New `ClockModel` (a drift fit over recent `ClockOffsetEstimate`s),
  `TimestampSmoother` (liblsl's `proc_dejitter`) and `LatencyWindow`.
- `ClockSyncService.onEstimate`: called with each accepted estimate.
- `PeerClockOffsets.estimates`: every accepted estimate as a broadcast stream
  of `ClockSyncSample`. Now WebRTC and WebSocket transports can report offsets
  similar to `liblsl`
- `DataStream.sendDataAt` and `DataStream.upstream` pass a sample on with its
  origin's timestamp and hop chain
- `WsSampleFrame.kindRelayed` marks multi-hop samples, and an unavailable
   chain is reported as unknown.
- Fix: participant devices that were evicted due to something like a device
  sleeping were unable to rejoin
- For participant outlets in LSL, if an outlet does not have consumers for `nodeTimeout` considers
  the coordinator as lost

## 0.3.1

- New `ClockSyncSample`: one clock-offset estimate for one peer — `offset`,
  `uncertainty` (full probe RTT, so the ± bound is `bound`), `remoteTime` (the
  peer's own clock when the estimate was taken), `receivedClock`, and
  `clockReset`. Exposed on `NetworkStream.clockSyncs`, which defaults to an
  empty broadcast stream so transports that estimate no offsets need no change.

  Complements `MessageTiming` rather than duplicating it: `MessageTiming`
  answers "when did *this* message arrive", `ClockSyncSample` answers "how well
  do the two clocks agree right now, and how is that changing". The
  `(remoteTime, offset)` pairs are what make drift fittable; an offset alone is
  not. And because the estimates arrive on their own cadence, a stream that
  carries no traffic for a while no longer leaves a hole in the record.

## 0.3.0

Defines what happens when the coordinator goes away. Previously nothing did: the
liveness sweep ran on the coordinator only, so a participant whose coordinator
had gone kept heartbeating and publishing into a stream with no consumer,
indefinitely and silently, and there was no way for a departing coordinator to
say it was leaving.

### Behaviour changes

- **A session now ends when its coordinator does.** New
  `CoordinationSessionConfig.coordinatorLossPolicy`, defaulting to
  `CoordinatorLossPolicy.endSession`: the node stops its timers, drops the
  topology, and refuses further sends. `CoordinatorLossPolicy.reelect` instead
  has the survivors re-elect between themselves; `CoordinatorLossPolicy.remainOpen`
  is the previous behaviour, for applications that drive their own recovery.

  This is the breaking change in this release. Anything relying on a session
  outliving its coordinator must now say `remainOpen`.

- **Sends after a session ends throw `StateError`.** `sendUserMessage`,
  `createStream` and `startStream` fail loudly rather than publishing into a
  stream nobody is reading.

- **A departing coordinator announces it.** New
  `CoordinationMessageType.sessionEnd` / `SessionEndMessage`, the counterpart to
  the participant-only `nodeLeaving`. Survivors learn within a round trip instead
  of waiting out `nodeTimeout`. It is accepted in any phase — a node still
  handshaking is the one that most needs to hear it — and only from the node that
  actually holds the coordinator role.

- **An evicted node is told it was evicted.** The timeout sweep sends
  `SessionEndMessage(evicted)` to the node it is dropping, best effort.

- **New `SessionEndedEvent` and `events.sessionEnded`**, carrying a
  `SessionEndReason` (`coordinatorLeft`, `coordinatorTimedOut`,
  `coordinatorTransportLost`, `evicted`) and the policy applied. Emitted under
  every policy, so there is one place to listen.

### WebSocket protocol

- **`wsProtocolVersion` is now 2**, adding `WsControl.signal`: an opaque payload
  the hub forwards verbatim to one named endpoint, checking only that the sender
  owns the `from` endpoint. It is the hub's only unicast and the only frame whose
  contents it never inspects.

  This exists so a peer-to-peer transport can use this hub for discovery and
  connection setup — WebRTC offer/answer/candidate exchange — while its data
  never touches the hub. That exchange cannot ride the coordination stream,
  because the coordination stream is what is being established.

  `WsFrame.decode` rejects unknown versions rather than guessing, so **a hub and
  its clients must be deployed together.** Client side: `WsConnection.sendSignal`
  and `WsConnection.signals`, plus the exported `WsSignal`.

### Fixes

- **The node-timeout sweep no longer spins.** Its period was
  `Duration(seconds: nodeTimeout.inSeconds ~/ 2)`, which truncates to zero for
  any timeout under two seconds — a periodic timer firing every event-loop turn.
  Computed in microseconds now.

- **A failed *join* no longer promotes the node to coordinator.** Election
  wrapped both discovery and role setup in one `catch`, so a participant that
  could not reach its coordinator became one instead. In a re-election that is
  how two survivors both take the role and split the session. Only the discovery
  call is caught now.

- **Departure notices reach the wire.** `announceLeaving` enqueued onto the
  handler's outgoing stream, which is drained by a listener on a microtask, and
  the stream was disposed on the next line — `WsStreamMixin.sendMessage` drops
  silently once disposed. Departures are now sent directly and awaited before
  teardown.

- **Heartbeat entries are cleared for nodes that never joined.** The clear sat
  inside the "was it in the topology?" branch, so an entry with no matching node
  survived every removal and was re-reported stale on every tick, re-broadcasting
  the topology each time.

- **`CoordinationSessionConfig.hashCode` and `==` no longer recurse.** `id` is
  derived from `hashCode`, and `hashCode` hashed `id`; either would have
  overflowed the stack. Nothing called them, which is why it went unnoticed.

- **`copyWith` and `fromMap` stopped dropping fields.** `copyWith` reset
  `clockSyncConfig` to the default; `fromMap` dropped `discoveryInterval` and
  `consumeCoordinationStreamAsCoordinator`.

## 0.2.0

Fixes a stream lifecycle race in which a `startStream` command could overtake
the `createStream` it belonged to, leaving a participant holding a stream it
never started while the coordinator believed it was running.

### Behaviour changes

- **A `coordinatorOnly` `createDataStream` now waits for its consumers.**
  Creation previously waited only for *producers*, and a `coordinatorOnly`
  stream has none — so the coordinator returned immediately and callers that
  issue `startStream` next (the normal pattern) broadcast a start command
  milliseconds later, while participants still needed the best part of a second
  to resolve the outlet and build an inlet. Creation now completes only once
  every consumer has acked, which makes create-then-start ordering a guarantee
  rather than a hope.

  This adds roughly one participant's inlet-build time to each `coordinatorOnly`
  stream creation. Unlike the producers wait, a consumer that does not ack
  within the timeout is logged at `severe` and creation continues: the outlet is
  valid regardless, and late consumers can still attach off their own
  `streamReady`.

- **`getDataStream` waits for an in-flight create instead of throwing.** The
  stream lock only covers registration, not the outlet and inlet wiring that
  follows, so a lookup landing in that window was told the stream did not exist.
  It now queues behind the create. It still throws `ArgumentError` for a stream
  nobody is creating.

- **Concurrent `createDataStream` calls for one name share a single setup.**
  The second call used to find nothing registered, fall through, and re-run the
  wiring on the stream the first had just registered — calling `createOutlet()`
  on a stream that already had one.

- **A `startStream` for a stream that does not exist logs `severe`, not
  `warning`.** Nothing retries it, so the failure surfaces here or not at all.

### Internal

- `_waitForParticipantStreamsReady` is replaced by `_StreamReadyAcks`, which
  begins collecting acks when it is constructed rather than when it is awaited.
  The previous wait was built on the forward-only `waitForEvent` and was reached
  only after the outlet existed, so an ack from a fast participant could land in
  the gap and be missed — costing the full timeout for a message already sent.
